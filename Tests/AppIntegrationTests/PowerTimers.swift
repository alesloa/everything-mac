import AppKit
import Foundation
import IndexCore

private extension IndexCacheWriter {
    func hold(_ entered: DispatchSemaphore, until release: DispatchSemaphore) {
        entered.signal()
        precondition(release.wait(timeout: .now() + 10) == .success)
    }
}

@MainActor private final class TestClock {
    var now = Duration.zero
    var waits: [(Duration, CheckedContinuation<Void, Never>)] = []
    func sleep(_ interval: Duration) async {
        await withCheckedContinuation { waits.append((now + interval, $0)) }
    }
    func advance(_ seconds: Int, releaseCancelled: Bool = false) {
        now += .seconds(seconds)
        waits.removeAll { deadline, waiter in
            guard releaseCancelled || deadline <= now else { return false }
            waiter.resume()
            return true
        }
    }
    func ready() async throws -> [Duration] {
        let timeout = ContinuousClock.now + .seconds(5)
        while waits.count < 2 {
            precondition(ContinuousClock.now < timeout)
            try await Task.sleep(for: .milliseconds(5))
        }
        return waits.map { $0.0 - now }.sorted()
    }
}

@main struct PowerTimers {
    @MainActor static func main() async throws {
        let suite = "power-\(UUID())", fm = FileManager.default
        let prefs = UserDefaults(suiteName: suite)!
        let base = fm.temporaryDirectory.appendingPathComponent(suite)
        let tree = base.appendingPathComponent("tree"), cache = tree.appendingPathComponent("index.idx")
        try fm.createDirectory(at: tree, withIntermediateDirectories: true)
        defer { prefs.removePersistentDomain(forName: suite); try? fm.removeItem(at: base) }
        try Data().write(to: cache) // include the saved cache itself in the scanned tree
        let writer = IndexCacheWriter()
        let index = IndexActor(rules: .defaults, preferencesSuiteName: suite, cacheURL: cache, cacheWriter: writer,
            diskScanner: { ParallelScanner.scan(root: tree.path, rules: $0, volID: 1, workers: 2,
                                               isCancelled: $1, progress: $2) }, networkMounts: { [] })
        let model = AppModel(index: index, preferences: prefs)
        _ = NSApplication.shared
        let delegate = AppDelegate()
        delegate.model = model
        let clock = TestClock()
        func power(_ ac: Bool) {
            model.updatePowerTimers(onAC: ac) { await clock.sleep($0) }
        }
        var passed = true
        func saved() -> Int { index.activitySnapshot().events.filter { $0.kind == .cacheSaved }.count }
        func tick(_ label: String, by seconds: Int, writes: Int) async throws {
            let before = saved()
            clock.advance(seconds)
            let waits = try await clock.ready()
            print(label, waits, "writes", saved() - before)
            if saved() - before != writes { passed = false }
        }
        func switchPower(ac: Bool) async throws {
            let before = saved()
            power(ac)
            clock.advance(0, releaseCancelled: true)
            let waits = try await clock.ready()
            print(ac ? "AC" : "battery", waits)
            if saved() != before || waits != (ac ? [.seconds(2), .seconds(600)] : [.seconds(60), .seconds(3600)]) {
                passed = false
            }
        }
        func event(_ id: UInt64, add name: String? = nil) async throws {
            if let name { try Data([1]).write(to: tree.appendingPathComponent(name)) }
            await index.enqueueChanges([.init(path: tree.path, mustScanSubtree: false, eventID: id)])
            try await Task.sleep(for: .milliseconds(700))
            if let name {
                let hits = await index.search(name, matchPath: false, sort: .name, ascending: true)
                precondition(hits.count == 1)
            }
        }
        let built = await index.rescanAll()
        precondition(built)
        await index.flush()
        let id = try IndexCache.load(from: cache).1
        power(true)
        let initial = try await clock.ready()
        precondition(initial == [.seconds(2), .seconds(600)])
        try await event(id + 1)
        try await tick("AC unchanged", by: 600, writes: 0)
        try await event(id + 2, add: "first.txt")
        try await tick("AC before deadline", by: 599, writes: 0)
        power(true) // a repeated notification must not postpone the deadline
        try await tick("AC changed", by: 1, writes: 1)
        try await switchPower(ac: false)
        try await event(id + 3, add: "second.txt")
        try await tick("battery before deadline", by: 3599, writes: 0)
        power(false)
        try await tick("battery changed", by: 1, writes: 1)
        try await tick("battery unchanged", by: 3600, writes: 0)
        try await event(id + 4, add: "retry.txt")
        try await switchPower(ac: true)
        try fm.removeItem(at: cache)
        try fm.createDirectory(at: cache, withIntermediateDirectories: false)
        try await tick("write failure", by: 600, writes: 0)
        precondition(index.activitySnapshot().cache.lastOperation == .cacheSaveFailed)
        try fm.removeItem(at: cache)
        try await tick("retry", by: 600, writes: 1)
        try await tick("after retry", by: 600, writes: 0)
        let temporary = tree.appendingPathComponent(".index-\(UUID()).tmp")
        try Data().write(to: temporary)
        try await event(id + 4)
        try await tick("cache temporary file", by: 600, writes: 0)
        try fm.removeItem(at: temporary)
        for offset in 5...6 {
            if offset == 6 { try await switchPower(ac: false) }
            try await event(id + UInt64(offset), add: "exit-\(offset).txt")
            delegate.applicationWillTerminate(Notification(name: .init("exit")))
            let (loaded, checkpoint, _) = try IndexCache.load(from: cache)
            precondition(loaded.liveCount(volID: 1) == offset + 1 && checkpoint == id + UInt64(offset))
            print("exit + reload", offset, checkpoint - id)
        }
        try await event(id + 7)
        delegate.applicationWillTerminate(Notification(name: .init("exit")))
        let checkpoint = try IndexCache.load(from: cache).1
        precondition(checkpoint == id + 7)

        let entered = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
        Task.detached { await writer.hold(entered, until: release) }
        precondition(entered.wait(timeout: .now() + 5) == .success)
        let pending = Task { await index.flush() }
        let deadline = ContinuousClock.now + .seconds(5)
        while index.activitySnapshot().cache.lastOperation != .cacheSaveStarted {
            precondition(ContinuousClock.now < deadline)
            try await Task.sleep(for: .milliseconds(5))
        }
        try await event(id + 8, add: "during-save.txt")
        release.signal()
        await pending.value
        let previous = try IndexCache.load(from: cache)
        precondition(previous.1 == id + 7 && previous.0.liveCount(volID: 1) == 7)
        try await switchPower(ac: true)
        try await tick("edit during save", by: 600, writes: 1)
        let current = try IndexCache.load(from: cache)
        precondition(current.1 == id + 8 && current.0.liveCount(volID: 1) == 8)
        // A rebuild can reuse the previous revision number with different files.
        try fm.moveItem(at: tree.appendingPathComponent("first.txt"), to: tree.appendingPathComponent("renamed.txt"))
        let rebuilt = await index.rescanAll()
        precondition(rebuilt)
        try await tick("replacement store", by: 600, writes: 1)
        try await tick("after rebuild", by: 600, writes: 0)
        if !passed { print("Power policy mismatch"); exit(1) }
        print("PASS: power timers")
    }
}
