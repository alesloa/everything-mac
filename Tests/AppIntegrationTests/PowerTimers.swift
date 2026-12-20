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
    var now = ContinuousClock.now
    var waits: [(ContinuousClock.Instant, CheckedContinuation<Void, Never>)] = []
    func sleep(until deadline: ContinuousClock.Instant) async {
        await withCheckedContinuation { waits.append((deadline, $0)) }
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
            model.updatePowerTimers(onAC: ac, now: { clock.now }) { await clock.sleep(until: $0) }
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
        func switchPower(ac: Bool, sweepIn: Int? = nil, saveIn: Int? = nil, writes: Int = 0) async throws {
            let before = saved()
            power(ac)
            clock.advance(0, releaseCancelled: true)
            let waits = try await clock.ready()
            print(ac ? "AC" : "battery", waits)
            let expected: [Duration] = [.seconds(sweepIn ?? (ac ? 2 : 60)), .seconds(saveIn ?? (ac ? 600 : 3600))]
            if saved() - before != writes || waits != expected.sorted() {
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
        try await switchPower(ac: false, sweepIn: 59)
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

        // Unplugging must count time already spent on AC toward the hour.
        let rebuiltID = try IndexCache.load(from: cache).1
        try await event(rebuiltID + 1, add: "unplugged.txt")
        try await tick("AC elapsed", by: 300, writes: 0)
        try await switchPower(ac: false, saveIn: 3300)
        try await tick("before battery limit", by: 3299, writes: 0)
        try await tick("battery limit", by: 1, writes: 1)

        // Neither leg alone reaches its interval. Previously these cycles could
        // leave the on-disk snapshot used by the CLI and MCP stale indefinitely.
        try await event(rebuiltID + 2, add: "pending.txt")
        for cycle in 1...3 {
            try await tick("45 minutes on battery", by: 2700, writes: 0)
            try await switchPower(ac: true, writes: cycle == 1 ? 1 : 0)
            let (snapshot, checkpoint, _) = try IndexCache.load(from: cache)
            precondition(checkpoint == rebuiltID + 2)
            precondition(snapshot.childID(named: "pending.txt", under: snapshot.rootID) != nil)
            try await tick("5 minutes on AC", by: 300, writes: 0)
            try await switchPower(ac: false, saveIn: 3300)
        }

        // A switch while the writer is busy must not start a second save.
        try await event(rebuiltID + 3, add: "in-flight.txt")
        let beforeSwitch = saved()
        Task.detached { await writer.hold(entered, until: release) }
        precondition(entered.wait(timeout: .now() + 5) == .success)
        clock.advance(3300)
        let startedBy = ContinuousClock.now + .seconds(5)
        while index.activitySnapshot().cache.lastOperation != .cacheSaveStarted {
            precondition(ContinuousClock.now < startedBy)
            try await Task.sleep(for: .milliseconds(5))
        }
        power(true)
        clock.advance(0, releaseCancelled: true)
        release.signal()
        let resumed = try await clock.ready()
        precondition(resumed == [.seconds(2), .seconds(600)])
        precondition(saved() == beforeSwitch + 1)
        if !passed { print("Power policy mismatch"); exit(1) }
        print("PASS: power timers")
    }
}
