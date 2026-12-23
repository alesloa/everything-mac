import SwiftUI
import AppKit
import IndexCore
import Combine
import IOKit.ps
import notify

// A power change adjusts the interval measured from the last check. Restarting
// the full delay on each change could keep the CLI and MCP cache stale forever.
@MainActor
private final class MaintenanceTimer {
    private var lastCheck: ContinuousClock.Instant?
    private var interval = Duration.zero
    private var running = false
    private var task: Task<Void, Never>?

    deinit { task?.cancel() }

    func schedule(every interval: Duration,
                  now: @escaping @MainActor () -> ContinuousClock.Instant,
                  sleep: @escaping @MainActor (ContinuousClock.Instant) async throws -> Void,
                  check: @escaping @Sendable () async -> Void) {
        self.interval = interval
        // A check already in flight will pick up the new interval when it finishes.
        guard !running else { return }
        task?.cancel()
        if lastCheck == nil { lastCheck = now() }
        task = Task { [weak self] in
            while !Task.isCancelled, let last = self?.lastCheck, let period = self?.interval {
                let deadline = last + period
                if deadline > now() {
                    do { try await sleep(deadline) } catch { return }
                }
                guard !Task.isCancelled else { return }
                self?.running = true
                await check()
                self?.lastCheck = now()
                self?.running = false
            }
        }
    }
}

@MainActor
final class AppModel: ObservableObject {
    @Published var query = ""
    @Published var results: [FileRecord] = [] {
        didSet {
            guard resultList == nil else { return }
            let recordsByID = Dictionary(results.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            selectedRecords = selectedRecords.compactMap { selected in
                guard let current = recordsByID[selected.id],
                      current.path.utf8.elementsEqual(selected.path.utf8) else { return nil }
                return current
            }
            if selectedID != nil && selected == nil {
                selectedID = selectedRecords.first?.id
            }
        }
    }
    @Published var resultList: SearchResultList? {
        didSet {
            if oldValue !== resultList { oldValue?.cancel(); resultOrdering = false }
        }
    }
    @Published var rowSelection: SearchRowSelection?
    @Published var selectionLoading = false
    var selectionGeneration = 0
    var selectionResolution: Task<Void, Never>?
    private var pendingResultList: SearchResultList?
    private var indexRefreshTask: Task<Void, Never>?
    private var indexRefreshPending = false
    private var explicitSearches = 0
    private struct DisplayedSearch: Equatable {
        let query: Query
        let sort: QueryEngine.SortKey
        let ascending: Bool
        let scope: FolderSearchScope?
    }
    private var displayedSearch: DisplayedSearch?
    var panelRecords: [FileRecord]?
    @Published var visibleResults: [FileRecord] = []
    @Published var resultOrdering = false
    @Published var total = 0
    @Published var indexRevision: UInt64 = 0
    @Published var totalMatches: Int?
    @Published var resultSnapshotID: UUID?
    @Published var sortKey: QueryEngine.SortKey = .name
    @Published var ascending = true
    @Published var matchPath = false
    // Live search modifiers (Everything's Match Case / Match Whole Word). Persisted
    // and threaded into every search; not part of ExcludeRules, so changing them
    // re-runs the query instantly without re-indexing.
    @Published var caseSensitive = false
    @Published var wholeWord = false
    @Published var fuzzy = false
    @Published var regex = false
    @Published var diacriticInsensitive = false
    @Published var matchPrefix = false
    @Published var matchSuffix = false
    @Published var ignorePunctuation = false
    @Published var ignoreWhitespace = false
    @Published var searchFilters = SearchFilters()
    // Compatibility for older single-filter preferences and advanced-search forms.
    var searchFilter: SearchFilter {
        get { searchFilters.selectedTypes.count == 1 ? searchFilters.selectedTypes.first ?? .all : .all }
        set { searchFilters = SearchFilters(types: newValue == .all ? SearchFilters.allTypes : [newValue],
            over: searchFilters.over, under: searchFilters.under) }
    }
    @Published var searchError: String?
    @Published var activePanel: AppFeaturePanel?
    // Older bookmarks may omit options that applyWorkspace fills in on opening.
    var openedBookmark: (saved: SavedSearch, applied: SearchWorkspaceState)?
    @Published var previewVisible = false
    @Published var thumbnailView = false
    @Published var previewAllowsNetwork = false
    @Published var folderSearchScope: FolderSearchScope?
    // Legacy callers can still read/set one included folder. Multi-folder and
    // excluded-folder restrictions must use folderSearchScope in full.
    var folderScope: FolderScope? {
        get {
            guard let scope = folderSearchScope, scope.included.count == 1, scope.excluded.isEmpty else { return nil }
            return scope.included.first
        }
        set { folderSearchScope = newValue.map { FolderSearchScope(included: [$0]) } }
    }
    @Published var folderSidebarVisible = false
    @Published var indexedFolderTotals = false
    @Published var indexedTotalsColumnOverride: Bool?
    lazy var folderDetails = FolderDetailsModel(index: index.searchIndex)
    @Published var selectedRecords: [FileRecord] = []
    // Retained for archived workspace/catalog compatibility; native rows are virtual.
    @Published var resultLimit = 5000
    @Published var rules: ExcludeRules = .defaults
    @Published var scanning = false
    @Published var shares: [NetworkShareStatus] = []
    @Published var offlineVolumes: Set<String> = []
    @Published var selectedID: UInt32? {
        didSet {
            selectedPath = selectedID.flatMap { id in
                (selectedRecords.first { $0.id == id } ?? results.first { $0.id == id })?.path
            }
        }
    }
    private var selectedPath: String?
    // Bumped to ask the focused window to put the cursor in the search field (⌘F /
    // File ▸ Find). A counter, not a Bool, so repeated requests always fire onChange.
    @Published var focusSearchSignal = 0
    @Published var fdaGranted = true
    // True while the first-launch onboarding is shown instead of the search UI.
    @Published var awaitingFullDiskAccess = false

    // IDs are stable within one store, but a rebuild can reuse them. Resolve both
    // ID and path so selection-dependent commands retain the same file target.
    var selected: FileRecord? {
        guard let id = selectedID, let path = selectedPath else { return nil }
        return selectedRecords.first { $0.id == id && $0.path.utf8.elementsEqual(path.utf8) }
            ?? results.first { $0.id == id && $0.path.utf8.elementsEqual(path.utf8) }
    }

    var actionRecords: [FileRecord] {
        selectedRecords.isEmpty ? selected.map { [$0] } ?? [] : selectedRecords
    }
    var selectionCount: Int { rowSelection?.count ?? actionRecords.count }

    let index: IndexActor
    let preferences: UserDefaults
    let workspace: SearchWorkspaceController
    private var task: Task<Void, Never>?
    private var liveTask: Task<Void, Never>?
    private var lastLiveRefresh: ContinuousClock.Instant?
    private let flushTimer = MaintenanceTimer()
    private let cloudSweepTimer = MaintenanceTimer()
    private var powerToken: Int32 = -1
    private var onACPower: Bool?
    private var fdaPollTask: Task<Void, Never>?
    private var shareCheckTimer: Task<Void, Never>?
    private var bootstrapped = false
    private var indexStarted = false
    private var searchSeq = 0
    private var searchTask: Task<SearchReport, Never>?
    private var rebuildTask: Task<Void, Never>?
    private var activeScanID: UUID?
    private weak var backgroundOwner: AppModel?
    // The model that runs the index for search windows has no results of its own
    // to show. Searching there too would repeat an all-files query per refresh.
    private var servesWindows = false
    // A covered, minimized or closed window skips live refreshes and catches up once.
    private var windowVisible = true
    private var missedRefresh = false
    // Bookmark and settings changes still reach the model of a closed window.
    private var windowIsClosed = false
    private var backgroundSubscriptions: Set<AnyCancellable> = []
    private var loadedCatalogStore: CatalogStore?

    var catalogStore: CatalogStore {
        if let backgroundOwner { return backgroundOwner.catalogStore }
        if let loadedCatalogStore { return loadedCatalogStore }
        let store = CatalogStore(nativeIndex: index.searchIndex)
        loadedCatalogStore = store
        return store
    }

    init(index: IndexActor = IndexActor(), preferences: UserDefaults = .standard,
         workspace: SearchWorkspaceController? = nil) {
        self.index = index
        self.preferences = preferences
        self.workspace = workspace ?? SearchWorkspaceController(library:
            preferences === UserDefaults.standard ? .shared : WorkspaceLibrary(preferences: preferences))
    }

    func bootstrap() {
        guard !bootstrapped else { return }
        bootstrapped = true
        loadPrefs()   // before the first runSearch so the initial query uses saved options
        fdaGranted = FullDiskAccess.isGranted()
        // Scanning without Full Disk Access makes macOS prompt for every protected
        // folder, and those modal dialogs get in the way of granting it. On a fresh
        // install, hold the scan until the user decides.
        if !fdaGranted {
            Task {
                if await index.hasUsableCache() {
                    startIndex()
                } else {
                    awaitingFullDiskAccess = true
                    pollFullDiskAccess()
                }
            }
            return
        }
        startIndex()
    }

    // Windows have independent search state while one owner starts and updates
    // the shared index. Only the owner runs filesystem timers and rebuilds.
    func prepareWindow(with background: AppModel) {
        guard !bootstrapped else { return }
        bootstrapped = true
        backgroundOwner = background
        background.servesWindows = true
        loadPrefs()
        total = background.total; scanning = background.scanning; shares = background.shares
        rules = background.rules; fdaGranted = background.fdaGranted
        awaitingFullDiskAccess = background.awaitingFullDiskAccess
        background.$total.sink { [weak self] value in self?.total = value }
            .store(in: &backgroundSubscriptions)
        background.$scanning.sink { [weak self] value in self?.scanning = value }
            .store(in: &backgroundSubscriptions)
        background.$shares.sink { [weak self] value in self?.shares = value }
            .store(in: &backgroundSubscriptions)
        background.$offlineVolumes.sink { [weak self] value in self?.offlineVolumes = value }
            .store(in: &backgroundSubscriptions)
        background.$rules.sink { [weak self] value in self?.rules = value }
            .store(in: &backgroundSubscriptions)
        background.$fdaGranted.sink { [weak self] value in self?.fdaGranted = value }
            .store(in: &backgroundSubscriptions)
        background.$awaitingFullDiskAccess.sink { [weak self] value in self?.awaitingFullDiskAccess = value }
            .store(in: &backgroundSubscriptions)
        background.$indexRevision.sink { [weak self] revision in
            guard let self else { return }
            indexRevision = revision
            // Old results keep the whole index file they came from. A rebuild or a
            // compaction replaces that file, so then a covered window refreshes once.
            let holdsOldFile = resultList.map(index.searchIndex.hasReplacedStorage) ?? false
            guard windowVisible || holdsOldFile else { missedRefresh = true; return }
            missedRefresh = false
            refreshFolderDetailsIfNeeded()
            refreshResultsFromIndex()
        }.store(in: &backgroundSubscriptions)
    }

    func setWindowVisible(_ visible: Bool) {
        windowVisible = visible
        if visible { windowIsClosed = false }
        guard visible, missedRefresh else { return }
        missedRefresh = false
        refreshFolderDetailsIfNeeded()
        refreshResultsFromIndex()
    }

    // SwiftUI keeps the model of a closed window. Its results and folder tree each
    // hold the index as it was, so let go of them. They return if it is shown again.
    func windowClosed() {
        windowIsClosed = true
        windowVisible = false
        missedRefresh = true
        indexRefreshPending = false
        searchTask?.cancel(); searchTask = nil; searchSeq &+= 1
        pendingResultList?.cancel(); pendingResultList = nil
        resultList = nil; results = []; visibleResults = []
        rowSelection = nil; selectionGeneration &+= 1
        folderDetails.clear()
    }

    func continueWithoutFullDiskAccess() {
        if let backgroundOwner { backgroundOwner.continueWithoutFullDiskAccess(); return }
        fdaPollTask?.cancel()
        awaitingFullDiskAccess = false
        startIndex()
    }

    private func pollFullDiskAccess() {
        fdaPollTask = Task {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                if Task.isCancelled { return }
                if FullDiskAccess.isGranted() {
                    fdaGranted = true
                    awaitingFullDiskAccess = false
                    startIndex()
                    return
                }
            }
        }
    }

    private func startIndex() {
        guard !indexStarted else { return }
        indexStarted = true
        let scanID = UUID()
        activeScanID = scanID
        scanning = true
        Task { [self] in
            await index.startUp(
                scanID: scanID,
                onLiveChange: { [weak self] in
                    Task { @MainActor in self?.liveRefresh() }
                },
                onProgress: { [weak self] count, id in
                    Task { @MainActor in self?.onScanProgress(count, scanID: id) }
                },
                onOfflineVolumes: { [weak self] paths in
                    Task { @MainActor in self?.offlineVolumes = paths }
                },
                onShareStatus: { [weak self] status in
                    Task { @MainActor in self?.shares = status }
                }
            )
            let currentRules = await index.currentRules()
            if activeScanID == scanID {
                activeScanID = nil
                scanning = false
                total = index.totalCount
                rules = currentRules
                indexDidChange()
                await runSearch()
            }
            let status = notify_register_dispatch(kIOPSNotifyPowerSource, &powerToken, .main) { [weak self] _ in
                Task { @MainActor in self?.refreshPowerSource() }
            }
            if status != NOTIFY_STATUS_OK { powerToken = -1 }
            refreshPowerSource()
            startShareCheck()
        }
        let notifications = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification,
                     NSWorkspace.didRenameVolumeNotification] {
            notifications.publisher(for: name).sink { [weak self] _ in
                Task { await self?.index.checkExternalVolumes() }
            }.store(in: &backgroundSubscriptions)
        }
        // A sleep is when a NAS connection is most likely lost: reconnect on wake.
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            Task { @MainActor in
                if self.onACPower != nil { self.refreshPowerSource() }
                await self.index.checkExternalVolumes()
                await self.index.reconnectShares()
            }
        }
    }

    func reconnectShares() { Task { await index.reconnectShares() } }
    func reconnectShare(_ share: NetworkShare) { Task { await index.reconnectShare(share) } }

    // FSEvents never fire for network shares, and a mount can come and go without
    // touching /Volumes in a way we see, so poll the mount table as a safety net.
    private func startShareCheck() {
        shareCheckTimer = Task { [weak self, index] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 30_000_000_000) // 30s
                if Task.isCancelled { return }
                if let self, self.powerToken < 0 { self.refreshPowerSource() }
                await index.checkExternalVolumes()
                await index.checkNetworkShares()
            }
        }
    }

    deinit {
        if powerToken >= 0 { notify_cancel(powerToken) }
        shareCheckTimer?.cancel()
    }

    private func refreshPowerSource() {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let source = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() else {
            updatePowerTimers(onAC: false)
            return
        }
        updatePowerTimers(onAC: source as String == kIOPMACPowerKey)
    }

    func updatePowerTimers(onAC: Bool,
                           now: @escaping @MainActor () -> ContinuousClock.Instant = { .now },
                           sleep: @escaping @MainActor (ContinuousClock.Instant) async throws -> Void = {
                               try await Task.sleep(until: $0, clock: .continuous)
                           }) {
        guard onACPower != onAC else { return }
        onACPower = onAC
        // FileProvider can miss FSEvents, so keep checking the user folders.
        cloudSweepTimer.schedule(every: .seconds(onAC ? 2 : 60), now: now, sleep: sleep) { [index] in
            await index.sweepUserFolders()
        }
        flushTimer.schedule(every: .seconds(onAC ? 600 : 3600), now: now, sleep: sleep) { [index] in
            await index.flush(ifChanged: true)
        }
    }

    // Progress belongs to a particular rebuild. Main-actor callbacks already in
    // flight may arrive after that rebuild finished or was superseded.
    func onScanProgress(_ count: Int, scanID: UUID) {
        guard scanning, activeScanID == scanID else { return }
        total = count
        // Searchable scan batches notify liveRefresh separately. Count-only ticks
        // do not repeat a query against an unchanged publication.
    }

    func queryChanged() {
        rowSelection = nil; selectedRecords = []; selectedID = nil; selectionGeneration &+= 1
        savePrefs()   // also captures a Match-path toggle (shares this entry point)
        workspaceStateChanged()
        task?.cancel()
        searchTask?.cancel()
        resultList?.cancel()
        pendingResultList?.cancel()
        searchSeq &+= 1
        task = Task {
            try? await Task.sleep(nanoseconds: 40_000_000) // debounce 40ms
            if Task.isCancelled { return }
            await runSearch()
        }
    }

    // A live search option (case / whole-word / result limit) changed: persist it and
    // re-run immediately (no debounce — these come from a deliberate click, not typing).
    func searchOptionsChanged() { savePrefs(); Task { await runSearch() } }

    // Persisted sort change from a column header or the View menu.
    func setSort(_ key: QueryEngine.SortKey, ascending asc: Bool) {
        sortKey = key; ascending = asc; savePrefs(); Task { await runSearch() }
    }

    func runSearch(preservingOrder: Bool = false) async {
        guard !Task.isCancelled, !servesWindows, !windowIsClosed else { return }
        if !preservingOrder { explicitSearches += 1 }
        defer { if !preservingOrder { explicitSearches -= 1 } }
        searchTask?.cancel()
        pendingResultList?.cancel(); pendingResultList = nil
        searchSeq &+= 1
        let mySeq = searchSeq
        let query: Query
        do { query = try resolvedWorkspaceQuery() }
        catch {
            // Source: the saved-query expansion's actual error for this workspace.
            searchError = error.localizedDescription; rowSelection = nil; resultList = nil; results = []
            totalMatches = 0; resultSnapshotID = nil; return
        }
        if let error = query.validationError {
            // Source: the parser's validation error for the owner's entered query.
            searchError = error.localizedDescription
            rowSelection = nil
            resultList = nil
            results = []
            totalMatches = 0; resultSnapshotID = nil
            return
        }
        searchError = nil
        let sort = sortKey, ascending = ascending, scope = folderSearchScope
        let presentation = DisplayedSearch(query: query, sort: sort, ascending: ascending, scope: scope)
        // A live refresh of the same search only merges changed rows into the order on screen.
        let shown = preservingOrder && displayedSearch == presentation && resultList?.hasStartedOrdering == true
            ? resultList : nil
        let worker = Task {
            await index.searchIndex.searchReport(query, sort: sort, ascending: ascending, limit: 5000,
                                                 folderSelection: scope, includeAllResults: true, reusing: shown)
        }
        searchTask = worker
        let r = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
        // Only the most recently started search may publish — stops a slower
        // in-flight search (e.g. from a live-refresh tick) clobbering newer
        // results with a stale sort order.
        if mySeq == searchSeq && !Task.isCancelled && !worker.isCancelled {
            pendingResultList = r.resultList
            if preservingOrder, displayedSearch == presentation, resultList?.hasStartedOrdering == true, let next = r.resultList {
                guard await next.prepare(), mySeq == searchSeq, !Task.isCancelled else { next.cancel(); return }
            }
            var mapped: SearchRowSelection?
            var selection: [FileRecord] = []
            while true {
                let generation = selectionGeneration
                mapped = nil
                if let previous = rowSelection, let next = r.resultList {
                    mapped = await previous.retaining(in: next)
                    selection = mapped?.preview ?? []
                } else { selection = await r.resultList?.retaining(actionRecords) ?? [] }
                guard mySeq == searchSeq, !Task.isCancelled else { r.resultList?.cancel(); return }
                if generation == selectionGeneration { break }
            }
            resultList = r.resultList
            displayedSearch = presentation
            pendingResultList = nil
            rowSelection = mapped
            results = r.records
            visibleResults = []
            resultOrdering = false
            selectedRecords = selection; selectedID = selection.first?.id
            totalMatches = r.totalMatches
            resultSnapshotID = r.snapshotID
            recordCompletedWorkspaceSearch()
        } else { r.resultList?.cancel() }
    }

    // Coalesce bursts of FSEvents for 200ms, and refresh at most every 3s. Each
    // refresh rebuilds folder totals and repeats every window's search over the
    // whole index, so steady disk churn must not pay that per change.
    func liveRefresh() {
        // The scheduled refresh reads the index as it is when it runs.
        guard liveTask == nil else { return }
        let now = ContinuousClock.now
        let due = max(now + .milliseconds(200), lastLiveRefresh.map { $0 + .seconds(3) } ?? now)
        liveTask = Task {
            try? await Task.sleep(until: due, clock: .continuous)
            liveTask = nil
            lastLiveRefresh = .now
            if !scanning { total = index.totalCount }
            indexDidChange()
            refreshResultsFromIndex()
        }
    }

    func refreshResultsFromIndex() {
        indexRefreshPending = true
        guard indexRefreshTask == nil else { return }
        indexRefreshTask = Task { [weak self] in
            while self?.indexRefreshPending == true && !Task.isCancelled {
                if (self?.explicitSearches ?? 0) > 0 {
                    try? await Task.sleep(for: .milliseconds(10)); continue
                }
                self?.indexRefreshPending = false
                await self?.runSearch(preservingOrder: true)
            }
            self?.indexRefreshTask = nil
        }
    }

    private func indexDidChange() {
        indexRevision &+= 1
        loadedCatalogStore?.refreshNative()
    }

    func focusSearch() { focusSearchSignal &+= 1 }

    func setVisibleResults(_ records: [FileRecord]) {
        if visibleResults != records { visibleResults = records }
    }

    func setResultOrdering(_ listID: UUID, _ loading: Bool) {
        guard resultList?.id == listID, resultOrdering != loading else { return }
        resultOrdering = loading
    }

    func setFolderScope(_ scope: FolderScope?) {
        setFolderSearchScope(scope.map { FolderSearchScope(included: [$0]) })
    }

    func setFolderSearchScope(_ scope: FolderSearchScope?, revealSidebar: Bool = true) {
        folderSearchScope = scope.flatMap {
            $0.included.isEmpty && $0.excluded.isEmpty ? nil
                : FolderSearchScope(included: $0.included, excluded: $0.excluded)
        }
        if folderSearchScope != nil && revealSidebar { folderSidebarVisible = true; refreshFolderDetailsIfNeeded() }
        workspaceStateChanged()
        Task { await runSearch() }
    }

    func setFolderSidebarVisible(_ visible: Bool) {
        folderSidebarVisible = visible
        savePrefs()
        workspace.library.flush()
        refreshFolderDetailsIfNeeded()
    }

    func setFolderTotals(_ visible: Bool) {
        indexedFolderTotals = visible
        indexedTotalsColumnOverride = visible
        savePrefs()
        refreshFolderDetailsIfNeeded()
    }

    func indexedColumnsChanged(_ visible: Bool) {
        indexedTotalsColumnOverride = nil
        guard indexedFolderTotals != visible else { return }
        indexedFolderTotals = visible
        savePrefs()
        refreshFolderDetailsIfNeeded()
    }

    func refreshFolderDetailsIfNeeded() {
        guard !windowIsClosed else { return }
        if indexedFolderTotals || folderSidebarVisible { folderDetails.refresh() }
        else { folderDetails.cancel() }
    }

    func selectRecords(_ records: [FileRecord]) {
        rowSelection = nil; selectionGeneration &+= 1
        if resultList != nil {
            // Source: the active table/collection decodes these picks from its immutable result list.
            selectedRecords = records
            selectedID = records.first?.id
            updateQuickLookSelection()
            return
        }
        let recordsByID = Dictionary(results.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        selectedRecords = records.filter { selected in
            recordsByID[selected.id]?.path.utf8.elementsEqual(selected.path.utf8) == true
        }
        selectedID = selectedRecords.first?.id
        updateQuickLookSelection()
    }

    func updateQuickLookSelection() {
        guard let window = NSApp.mainWindow ?? NSApp.keyWindow,
              SearchWindowRegistry.shared.model(for: window) === self else { return }
        QuickLookController.shared.updateSelection(actionRecords, allowsNetwork: previewAllowsNetwork)
    }

    var currentQuery: Query {
        let base = Query(text: query, matchPath: matchPath,
              caseInsensitive: !caseSensitive, wholeWord: wholeWord, fuzzy: fuzzy,
              regex: regex, diacriticInsensitive: diacriticInsensitive,
              matchPrefix: matchPrefix, matchSuffix: matchSuffix,
              ignorePunctuation: ignorePunctuation, ignoreWhitespace: ignoreWhitespace)
        return searchFilters.applying(to: base)
    }

    var featureQueryResult: Result<Query, Error> {
        do {
            let resolved = try resolvedWorkspaceQuery()
            if let error = resolved.validationError { throw error }
            return .success(resolved)
        } catch { return .failure(error) }
    }

    // MARK: - Search preference persistence (UserDefaults)

    func loadPrefs() {
        let d = preferences
        matchPath = d.bool(forKey: "pref.matchPath")
        caseSensitive = d.bool(forKey: "pref.caseSensitive")
        wholeWord = d.bool(forKey: "pref.wholeWord")
        let hasFuzzyPref = d.object(forKey: "pref.fuzzy") != nil
        fuzzy = hasFuzzyPref ? d.bool(forKey: "pref.fuzzy") : false
        regex = d.bool(forKey: "pref.regex")
        diacriticInsensitive = d.bool(forKey: "pref.diacriticInsensitive")
        matchPrefix = d.bool(forKey: "pref.matchPrefix")
        matchSuffix = d.bool(forKey: "pref.matchSuffix")
        ignorePunctuation = d.bool(forKey: "pref.ignorePunctuation")
        ignoreWhitespace = d.bool(forKey: "pref.ignoreWhitespace")
        if let name = d.string(forKey: "pref.searchFilter"), let filter = SearchFilter(rawValue: name) {
            searchFilter = filter
        }
        if let data = d.data(forKey: "pref.searchFilters"),
           let filters = try? JSONDecoder().decode(SearchFilters.self, from: data) { searchFilters = filters }
        previewVisible = d.bool(forKey: "pref.previewVisible")
        thumbnailView = d.bool(forKey: "pref.thumbnailView")
        previewAllowsNetwork = d.bool(forKey: "pref.previewAllowsNetwork")
        folderSidebarVisible = d.bool(forKey: "pref.folderSidebarVisible")
        indexedFolderTotals = d.bool(forKey: "pref.indexedFolderTotals")
        let lim = d.integer(forKey: "pref.resultLimit")
        resultLimit = lim > 0 ? lim : 5000
        if hasFuzzyPref {
            if let sk = d.string(forKey: "pref.sortKey") { sortKey = Self.sortKey(from: sk) }
            if d.object(forKey: "pref.ascending") != nil { ascending = d.bool(forKey: "pref.ascending") }
        }
    }

    func savePrefs() {
        let d = preferences
        d.set(matchPath, forKey: "pref.matchPath")
        d.set(caseSensitive, forKey: "pref.caseSensitive")
        d.set(wholeWord, forKey: "pref.wholeWord")
        d.set(fuzzy, forKey: "pref.fuzzy")
        d.set(regex, forKey: "pref.regex")
        d.set(diacriticInsensitive, forKey: "pref.diacriticInsensitive")
        d.set(matchPrefix, forKey: "pref.matchPrefix")
        d.set(matchSuffix, forKey: "pref.matchSuffix")
        d.set(ignorePunctuation, forKey: "pref.ignorePunctuation")
        d.set(ignoreWhitespace, forKey: "pref.ignoreWhitespace")
        d.set(searchFilter.rawValue, forKey: "pref.searchFilter")
        if let data = try? JSONEncoder().encode(searchFilters) { d.set(data, forKey: "pref.searchFilters") }
        d.set(previewVisible, forKey: "pref.previewVisible")
        d.set(thumbnailView, forKey: "pref.thumbnailView")
        d.set(previewAllowsNetwork, forKey: "pref.previewAllowsNetwork")
        d.set(folderSidebarVisible, forKey: "pref.folderSidebarVisible")
        d.set(indexedFolderTotals, forKey: "pref.indexedFolderTotals")
        d.set(resultLimit, forKey: "pref.resultLimit")
        d.set(Self.sortKeyName(sortKey), forKey: "pref.sortKey")
        d.set(ascending, forKey: "pref.ascending")
        workspaceStateChanged()
    }

    // SortKey has no rawValue (the byte comparators don't need one); map it by hand
    // for persistence.
    static func sortKeyName(_ k: QueryEngine.SortKey) -> String {
        switch k {
        case .relevance: return "relevance"
        case .name:  return "name"
        case .path:  return "path"
        case .size:  return "size"
        case .mtime: return "mtime"
        case .kind:  return "kind"
        }
    }
    static func sortKey(from s: String) -> QueryEngine.SortKey {
        switch s {
        case "relevance": return .relevance
        case "path":  return .path
        case "size":  return .size
        case "mtime": return .mtime
        case "kind":  return .kind
        default:      return .name
        }
    }

    // Force a full whole-disk rescan (File ▸ Rebuild Index). Same shape as applyRules
    // but without changing the exclude rules — for when the index drifts or the user
    // wants to be sure it's fresh. Persists the result so the next launch matches.
    func rebuildIndex() {
        if let backgroundOwner { backgroundOwner.rebuildIndex(); return }
        guard !scanning else { return }
        beginRebuild(rules: nil)
    }

    func applyRules(_ newRules: ExcludeRules) {
        if let backgroundOwner { backgroundOwner.applyRules(newRules); return }
        beginRebuild(rules: newRules)
    }

    private func beginRebuild(rules newRules: ExcludeRules?) {
        let scanID = UUID()
        activeScanID = scanID
        rebuildTask?.cancel()
        // Disable Rebuild synchronously: two commands in one main-actor turn must
        // not enqueue two complete walks before either task sets this flag.
        scanning = true
        if let newRules { rules = newRules }
        rebuildTask = Task {
            guard !Task.isCancelled, activeScanID == scanID else { return }
            if let newRules { await index.setRules(newRules) }
            guard !Task.isCancelled, activeScanID == scanID else { return }
            let completed = await index.rescanAll(scanID: scanID)
            guard !Task.isCancelled, activeScanID == scanID else { return }
            // Persist the freshly-rebuilt index with the new rules' fingerprint, so the
            // next launch sees a matching cache instead of rescanning again.
            if completed { await index.flush() }
            guard !Task.isCancelled, activeScanID == scanID else { return }
            activeScanID = nil
            rebuildTask = nil
            scanning = false
            total = index.totalCount
            indexDidChange()
            await runSearch()
        }
    }
}
