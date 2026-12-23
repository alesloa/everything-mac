import AppKit
import IndexCore

@main struct WindowIsolation {
    @MainActor private static func check(_ condition: @autoclosure () -> Bool,
                                        _ message: String = "Window state assertion", line: UInt = #line) {
        guard condition() else { print("FAIL at line \(line): \(message)"); exit(1) }
    }
    @MainActor static func main() async throws {
        _ = NSApplication.shared
        let suite = "window-isolation-\(UUID().uuidString)"
        let preferences = UserDefaults(suiteName: suite)!
        let temporary = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
        defer {
            preferences.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: temporary)
        }
        let index = IndexActor(rules: .defaults, preferencesSuiteName: suite,
            cacheURL: temporary.appendingPathComponent("index.idx"), diskScanner: { _, _, _ in
                var store = FileStore()
                let root = store.append(name: "/", parent: FileStore.noParent, size: 0,
                                        mtime: 0, isDir: true, volID: 1)
                store.append(name: "first.txt", parent: root, size: 1, mtime: 1, isDir: false, volID: 1)
                store.append(name: "second.txt", parent: root, size: 2, mtime: 2, isDir: false, volID: 1)
                return store
            })
        let completed = await index.rescanAll()
        check(completed)
        let background = AppModel(index: index, preferences: preferences)
        let first = AppModel(index: index, preferences: preferences,
            workspace: SearchWorkspaceController(library: background.workspace.library))
        let second = AppModel(index: index, preferences: preferences,
            workspace: SearchWorkspaceController(library: background.workspace.library))
        first.prepareWindow(with: background)
        second.prepareWindow(with: background)
        first.restoreWorkspace(); second.restoreWorkspace()
        first.fuzzy = false; second.fuzzy = false
        first.query = "first"; second.query = "second"
        await first.runSearch(); await second.runSearch()
        check(first.results.map(\.name) == ["first.txt"])
        check(first.totalMatches == 1 && first.resultSnapshotID != nil)
        check(second.results.map(\.name) == ["second.txt"])
        first.caseSensitive = true; first.sortKey = .size
        check(second.query == "second" && !second.caseSensitive && second.sortKey != .size,
                     "A window changed another window's search options")

        background.rules.names = ["changed-rules"]
        background.shares = []
        background.total = index.totalCount
        background.scanning = true
        check(first.scanning && second.scanning)
        check(first.rules.names == ["changed-rules"] && second.total == 3)
        background.scanning = false
        background.indexRevision &+= 1
        try await Task.sleep(for: .milliseconds(100))
        check(first.results.map(\.name) == ["first.txt"] && second.results.map(\.name) == ["second.txt"])
        first.query = "first"
        let saved = try first.saveCurrentSearch(name: "First files", macroName: "firstfiles")
        check(second.workspace.library.archive.savedSearches.contains { $0.id == saved.id })
        first.query = "macro:firstfiles"
        await first.runSearch()
        check(first.searchError == nil && first.results.map(\.name) == ["first.txt"])
        first.query = "macro:missing"
        await first.runSearch()
        check(first.searchError != nil && first.results.isEmpty, "Invalid macros widened the query")
        first.query = "first"; first.searchError = nil
        first.workspaceStateChanged()
        let originalTab = first.workspace.window.selectedTabID
        first.newSearchTab()
        check(first.totalMatches == nil && first.resultSnapshotID == nil && first.searchError == nil,
              "A fresh tab kept the previous tab's count, snapshot, or error")
        first.query = "second"; first.workspaceStateChanged()
        first.selectSearchTab(originalTab)
        await first.runSearch()
        check(first.query == "first", "Tab restored query \(first.query)")
        // Tab selection enqueues a search; await its accepted publication rather
        // than the separately awaited worker which may have been superseded.
        for _ in 0..<100 where first.results.map(\.name) != ["first.txt"] {
            try await Task.sleep(for: .milliseconds(10))
        }
        check(first.results.map(\.name) == ["first.txt"], "Restored results \(first.results.map(\.name))")
        check(second.query == "second" && second.workspace.window.tabs.count == 1)
        first.setFolderScope(FolderScope(path: "/"))
        first.indexedFolderTotals = true
        first.folderSidebarVisible = true
        first.persistWorkspace(); second.persistWorkspace()
        let restored = WorkspaceLibrary(preferences: preferences)
        check(restored.archive.windows.count == 2)
        check(restored.archive.windows.contains { $0.tabs.count == 2 })
        check(restored.archive.windows.contains {
            $0.selectedTab.state.folderScopePath == "/" && $0.selectedTab.state.indexedFolderTotals == true
        })

        let legacy = SavedSearch(name: "Old search", state: SearchWorkspaceState(query: "first"))
        let duplicate = SavedSearch(name: "Same query", state: legacy.state)
        let matches = [legacy, duplicate]
        first.openSavedSearch(duplicate)
        check(first.selectedBookmarkID(in: matches) == duplicate.id, "Highlighted the wrong legacy bookmark")
        check(first.selectedBookmarkID(in: [legacy]) == nil, "Highlighted a filtered-out bookmark")
        first.query = "second"
        check(first.selectedBookmarkID(in: matches) == nil, "Editing the query left a stale bookmark selected")
        first.query = "first"

        // Each refresh rebuilds folder totals and repeats every window's search,
        // so steady disk churn refreshes at most every 3 seconds.
        let revision = background.indexRevision
        background.liveRefresh()
        try await Task.sleep(for: .milliseconds(400))
        check(background.indexRevision == revision + 1 && first.indexRevision == revision + 1,
              "A live change after a quiet period was not shown")
        let firstRefresh = ContinuousClock.now
        background.liveRefresh()
        try await Task.sleep(for: .seconds(1))
        background.liveRefresh()
        check(background.indexRevision == revision + 1, "Live churn refreshed again within 3 seconds")
        for _ in 0..<400 where background.indexRevision == revision + 1 {
            try await Task.sleep(for: .milliseconds(10))
        }
        check(background.indexRevision == revision + 2 && second.indexRevision == revision + 2,
              "Changes during the wait were not shown in one refresh")
        check(ContinuousClock.now - firstRefresh >= .milliseconds(2600), "Live refresh came early")
        try await hiddenWindowsStayIdle(background: background, hidden: first, visible: second)
        print("PASS: windows keep independent searches and receive shared index updates")
    }

    // Tests set what macOS reports for this window.
    private final class CoverableWindow: NSWindow {
        var covered = true
        override var occlusionState: NSWindow.OcclusionState { covered ? [] : .visible }
        func setCovered(_ covered: Bool) {
            self.covered = covered
            NotificationCenter.default.post(name: NSWindow.didChangeOcclusionStateNotification, object: self)
        }
    }

    // Issue #34: covered, minimized and closed windows, and the model that only runs
    // the index, searched and sorted everything again on every live refresh.
    @MainActor private static func hiddenWindowsStayIdle(background: AppModel, hidden: AppModel,
                                                         visible: AppModel) async throws {
        func newResults(_ model: AppModel, after old: UUID?) async throws -> Bool {
            for _ in 0..<500 where model.resultList == nil || model.resultList?.id == old {
                try await Task.sleep(for: .milliseconds(10))
            }
            return model.resultList != nil && model.resultList?.id != old
        }
        // The visible window shows that each refresh really ran.
        func refresh(_ message: String) async throws {
            let shown = visible.resultList?.id
            background.indexRevision &+= 1
            let refreshed = try await newResults(visible, after: shown)
            check(refreshed, "A visible window missed a live refresh")
            check(visible.resultList?.reusedOrder == true, "A live refresh sorted every result again")
            try await Task.sleep(for: .milliseconds(200))
            check(hidden.indexRevision == background.indexRevision, message)
        }
        await hidden.runSearch(); await visible.runSearch()
        try await Task.sleep(for: .milliseconds(200))
        let window = CoverableWindow(contentRect: .init(x: 0, y: 0, width: 200, height: 100), styleMask: .titled,
                                     backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        // It opens covered, so macOS has no change to report.
        window.contentView = GlobalAccessWindowRegistration.RegistrationView(model: hidden)
        let opened = hidden.resultList?.id
        check(opened != nil)
        try await refresh("covered from the start"); try await refresh("still covered")
        check(hidden.resultList?.id == opened, "A window that opened covered searched again")

        window.setCovered(false)
        let caughtUp = try await newResults(hidden, after: opened)
        check(caughtUp, "A window shown again kept its old results")
        let current = hidden.resultList?.id
        window.setCovered(true); window.setCovered(false)
        try await Task.sleep(for: .milliseconds(200))
        check(hidden.resultList?.id == current, "Showing an up-to-date window searched again")
        window.setCovered(true)
        try await refresh("covered again")
        check(hidden.resultList?.id == current, "A covered window searched again")

        // A rebuild replaces the index file. Old results would keep it on disk.
        let rebuilt = await background.index.rescanAll()
        check(rebuilt)
        background.indexRevision &+= 1
        let moved = try await newResults(hidden, after: current)
        check(moved, "A covered window kept a replaced index file")
        try await Task.sleep(for: .milliseconds(200))
        let latest = hidden.resultList?.id
        try await refresh("covered after a rebuild")
        check(hidden.resultList?.id == latest, "A covered window kept refreshing after a rebuild")

        background.refreshResultsFromIndex()
        await background.runSearch()
        try await Task.sleep(for: .milliseconds(200))
        check(background.resultList == nil && background.totalMatches == nil, "The index owner ran its own search")

        // SwiftUI keeps the model of a closed window, so the model must not keep
        // the results: they hold the whole index as it was.
        hidden.folderDetails.refresh()
        for _ in 0..<500 where hidden.folderDetails.snapshot == nil { try await Task.sleep(for: .milliseconds(10)) }
        check(hidden.folderDetails.snapshot != nil)
        weak var closedResults = hidden.resultList
        NotificationCenter.default.post(name: NSWindow.willCloseNotification, object: window)
        for _ in 0..<100 where closedResults != nil { try await Task.sleep(for: .milliseconds(10)) }
        check(closedResults == nil && hidden.folderDetails.snapshot == nil, "A closed window kept its old index")
        try await refresh("closed")
        check(hidden.resultList == nil, "A closed window searched again")
        // A bookmark change reaches every model, also the one of a closed window.
        _ = try visible.saveCurrentSearch(name: "Saved after closing", macroName: "afterclosing")
        hidden.indexedFolderTotals = true
        hidden.refreshFolderDetailsIfNeeded()
        try await Task.sleep(for: .milliseconds(500))
        check(hidden.resultList == nil, "A bookmark made a closed window search again")
        check(hidden.folderDetails.snapshot == nil, "A closed window loaded its folder tree again")
        window.setCovered(false)
        let reopened = try await newResults(hidden, after: nil)
        check(reopened, "A window shown after closing stayed empty")
        window.contentView = nil
    }
}
