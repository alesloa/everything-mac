import Foundation

extension QueryEngine {
    /// The complete order of `ids`, starting from an earlier finished order of the
    /// same search. Records never change after they are appended, so rows still
    /// matching keep their relative order. Only new rows need name comparisons.
    /// Both ID lists must address the same store slots.
    func refreshedOrder(_ previous: [UInt32], matching ids: [UInt32], by key: SortKey, ascending: Bool,
                        in store: FileStore, isCancelled: @Sendable () -> Bool) -> [UInt32]? {
        var pending = [UInt64](repeating: 0, count: (store.count + 63) / 64)
        for (offset, id) in ids.enumerated() {
            if offset & 1023 == 0 && isCancelled() { return nil }
            pending[Int(id >> 6)] |= UInt64(1) << UInt64(id & 63)
        }
        var kept: [UInt32] = []; kept.reserveCapacity(ids.count)
        for (offset, id) in previous.enumerated() {
            if offset & 1023 == 0 && isCancelled() { return nil }
            let word = Int(id >> 6), bit = UInt64(1) << UInt64(id & 63)
            guard word < pending.count, pending[word] & bit != 0 else { continue }
            kept.append(id)
            pending[word] &= ~bit
        }
        guard kept.count < ids.count else { return kept }
        let earlier = sortLess(key, ascending: ascending, in: store)
        let added = cancellableSorted(ids.filter { pending[Int($0 >> 6)] & (UInt64(1) << UInt64($0 & 63)) != 0 },
                                      isCancelled: isCancelled, by: earlier)
        var result: [UInt32] = []; result.reserveCapacity(ids.count)
        var start = 0
        for (offset, id) in added.enumerated() {
            if offset & 1023 == 0 && isCancelled() { return nil }
            var low = start, high = kept.count
            while low < high {
                let middle = (low + high) / 2
                if earlier(kept[middle], id) { low = middle + 1 } else { high = middle }
            }
            result.append(contentsOf: kept[start..<low])
            result.append(id)
            start = low
        }
        result.append(contentsOf: kept[start...])
        return isCancelled() ? nil : result
    }
}
