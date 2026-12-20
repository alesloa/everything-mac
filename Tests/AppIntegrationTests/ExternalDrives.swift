import Foundation
import IndexCore

private final class TestDisk: @unchecked Sendable {
    let name = "external-test-\(UUID())"
    var path: String { "/Volumes/" + name }
    private let lock = NSLock()
    private var identity: String? = "first"
    func mount(_ value: String?) { lock.withLock { identity = value } }
    func mounts() -> [String: String] { lock.withLock { identity.map { [path: $0] } ?? [:] } }

    private var ejectOnScan = false
    func ejectDuringNextScan() { lock.withLock { ejectOnScan = true } }

    func scan() -> FileStore {
        lock.withLock {
            if ejectOnScan { identity = nil; ejectOnScan = false }
        }
        var tree = FileStore()
        let volumes = tree.append(name: "/Volumes", parent: FileStore.noParent, size: 0, mtime: 0, isDir: true, volID: 1)
        if let id = mounts()[path] {
            let root = tree.append(name: name, parent: volumes, size: 0, mtime: 0, isDir: true, volID: 1)
            let folder = tree.append(name: "Projects", parent: root, size: 0, mtime: 0, isDir: true, volID: 1)
            tree.append(name: id + ".txt", parent: folder, size: 2, mtime: 3, isDir: false, volID: 1)
        }
        return tree
    }
}

@main struct ExternalDrives {
    static func main() async throws {
        let disk = TestDisk()
        let suite = disk.name
        let cache = FileManager.default.temporaryDirectory.appendingPathComponent(suite + ".idx")
        defer {
            UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: cache)
        }
        var rules = ExcludeRules.defaults
        rules.excludeBootVolume = true
        // Never enumerate a real drive as part of this synthetic test.
        rules.pathPrefixes.append("/Volumes")
        let index = IndexActor(rules: rules, preferencesSuiteName: suite, cacheURL: cache,
            diskScanner: { _, _, _ in disk.scan() }, localMounts: { disk.mounts() },
            networkMounts: { [] })
        func checkFile(_ count: Int) async {
            let hits = await index.search("first.txt", matchPath: false, sort: .name, ascending: true)
            precondition(hits.count == count)
            if count == 1 { precondition(hits[0].path == disk.path + "/Projects/first.txt") }
        }
        _ = await index.rescanAll()
        await checkFile(1)
        disk.ejectDuringNextScan()
        let accepted = await index.rescanAll()
        precondition(accepted)
        await checkFile(1)
        await index.checkExternalVolumes()
        let offline = await index.offlineVolumes
        precondition(offline.containsVolume(of: disk.path + "/Projects/first.txt"))
        precondition(!offline.containsVolume(of: disk.path + " 2/Projects/first.txt"))
        await index.enqueueChanges([.init(path: "/Volumes", mustScanSubtree: false),
                                    .init(path: disk.path + "/Projects", mustScanSubtree: true)])
        try await Task.sleep(for: .seconds(1))
        await checkFile(1)
        _ = await index.rescanAll()
        await checkFile(1)
        await index.flush()
        let (saved, event, fingerprint) = try IndexCache.load(from: cache)
        precondition(saved.externalVolumes[disk.path] == "first")
        let pinned = await index.search("first.txt", matchPath: false, sort: .name, ascending: true)
        let expected = ExternalVolumes.requirements(for: pinned)
        precondition(expected == [disk.path: "first"])
        precondition(!ExternalVolumes.matches(expected, current: disk.mounts))
        precondition(saved.idForDirPath(disk.path + "/Projects") != nil)
        disk.mount("first")
        precondition(ExternalVolumes.matches(expected, current: disk.mounts))
        await index.checkExternalVolumes()
        let online = await index.offlineVolumes
        precondition(online.isEmpty)
        await checkFile(1)
        disk.mount("different")
        await index.checkExternalVolumes()
        await checkFile(0)
        precondition(!ExternalVolumes.matches(expected, current: disk.mounts))
        // 0.7.0 caches carry no identity. The very first query after an upgrade
        // must not expose disk A's files as belonging to a same-named disk B.
        var legacy = saved
        legacy.externalVolumes = [:]
        try IndexCache.save(legacy, to: cache, lastEventID: event, rulesFingerprint: fingerprint)
        let migrated = IndexActor(rules: rules, preferencesSuiteName: suite, cacheURL: cache,
            diskScanner: { _, _, _ in disk.scan() }, localMounts: { disk.mounts() }, networkMounts: { [] })
        let usable = await migrated.hasUsableCache()
        precondition(usable)
        await migrated.startUp(onLiveChange: {}, onProgress: { _, _ in }, onShareStatus: { _ in })
        let stale = await migrated.search("first.txt", matchPath: false, sort: .name, ascending: true)
        precondition(stale.isEmpty)
        print("PASS: cached external files survive eject, late events, rebuild and same-disk reconnect. A different disk cannot inherit them.")
    }
}
