import Foundation
import IndexCore

// Issue #34: a huge folder that changes all the time, like a browser cache, was
// listed again every half second and kept a core busy.
@main struct BusyFolders {
    private static func check(_ condition: Bool, _ message: String) {
        guard condition else { print("FAIL: \(message)"); exit(1) }
    }
    private static func wait(_ message: String, until done: @Sendable () async -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(20)
        while !(await done()) {
            check(ContinuousClock.now < deadline, message)
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    static func main() async throws {
        let suite = "busy-folders-\(UUID().uuidString)", fm = FileManager.default
        let tree = fm.temporaryDirectory.appendingPathComponent(suite)
        try fm.createDirectory(at: tree, withIntermediateDirectories: true)
        defer { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite); try? fm.removeItem(at: tree) }
        let index = IndexActor(rules: .defaults, preferencesSuiteName: suite, cacheURL: tree.appendingPathComponent("index.idx"),
            diskScanner: { ParallelScanner.scan(root: tree.path, rules: $0, volID: 1, workers: 2,
                                                isCancelled: $1, progress: $2) }, networkMounts: { [] })
        let scanned = await index.rescanAll()
        check(scanned, "Scan failed")

        // A scan queues one drain when it ends. Let it finish before setting rests here.
        let initial = await index.restUntil
        await index.enqueueChanges([])
        try await wait("The drain after a scan did not run") { await index.restUntil != initial }

        // Fixed times: the result must not depend on how fast this Mac is.
        let start = ContinuousClock.now
        for (cost, rest) in [(Duration.milliseconds(2), Duration.milliseconds(20)), (.milliseconds(100), .seconds(1)),
                             (.milliseconds(300), .seconds(3)), (.seconds(30), .seconds(3))] {
            let ended = start + cost
            await index.rest(afterDrainFrom: start, to: ended)
            let until = await index.restUntil
            check(until == ended + rest, "A drain of \(cost) rested \(until - ended)")
            let next = await index.nextDrain(after: ended)
            check(next == ended + max(.milliseconds(500), rest), "The next drain ignored the rest")
            let later = until + .seconds(20), afterRest = await index.nextDrain(after: later)
            check(afterRest == later + .milliseconds(500), "A rest that is over delayed an unrelated change")
        }

        // The real queue waits for the rest, keeps the change, then records its own cost.
        let now = ContinuousClock.now
        await index.rest(afterDrainFrom: now - .milliseconds(150), to: now)
        let until = await index.restUntil
        fm.createFile(atPath: tree.appendingPathComponent("late.txt").path, contents: nil)
        await index.enqueueChanges([.init(path: tree.path, mustScanSubtree: false)])
        try await wait("A change made during the rest was lost") {
            await index.searchIndex.search(Query(text: "late.txt")).count == 1
        }
        check(ContinuousClock.now >= until, "The rest was cut short")
        try await wait("A drain did not record its cost") { await index.restUntil != until }
        print("PASS: busy folders are listed at a pace set by their own cost")
    }
}
