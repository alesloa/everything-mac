import Foundation
import IndexCore

// Share scans are replacement snapshots, so a partial or failed scan cannot
// safely tell us which previously known files were actually removed.
enum ShareIndexMutation {
    // Called when the share's rules are unchanged, including local-root toggles.
    // Copy last-known share records without consulting an offline
    // server. A local tree now occupying the old path wins over stale metadata.
    static func retainKnownShares(_ shares: [NetworkShare], from previous: FileStore,
                                  in replacement: inout FileStore,
                                  isCancelled: @Sendable () -> Bool) {
        guard !shares.isEmpty else { return }
        let volumes = Set(shares.map(\.volID))
        var parents: [UInt32: UInt32] = [:]
        for offset in 0..<previous.count {
            if offset & 1023 == 0 && isCancelled() { return }
            let id = UInt32(offset), volume = previous.volID(of: id)
            guard previous.isLive(id), volumes.contains(volume) else { continue }
            let oldParent = previous.parent(of: id)
            let newParent: UInt32
            var name = previous.name(of: id)
            if oldParent != FileStore.noParent, previous.volID(of: oldParent) == volume {
                guard let mapped = parents[oldParent] else { continue }
                newParent = mapped
            } else {
                let oldPath = previous.path(of: id)
                let parentPath = (oldPath as NSString).deletingLastPathComponent
                if let parent = replacement.idForDirPath(parentPath) {
                    name = (oldPath as NSString).lastPathComponent
                    guard !replacement.childIDs(of: parent).contains(where: {
                        replacement.name(of: $0).utf8.elementsEqual(name.utf8)
                    }) else { continue }
                    newParent = parent
                } else {
                    guard replacement.idForDirPath(oldPath) == nil else { continue }
                    newParent = FileStore.noParent
                    name = oldPath
                }
            }
            parents[id] = replacement.append(name: name, parent: newParent,
                                              size: previous.size(of: id), mtime: previous.mtime(of: id),
                                              isDir: previous.isDir(of: id), volID: volume)
        }
    }

    // Parallel walks can enumerate the same files in different orders. Compare
    // siblings by raw name so an unchanged refresh leaves the store revision alone.
    private static func matches(_ sub: FileStore, in store: FileStore, at root: UInt32, volume: UInt32) -> Bool {
        var stack = [(root, sub.rootID)]
        var visited = 0
        while let (old, new) = stack.popLast() {
            guard store.volID(of: old) == volume, store.isDir(of: old) == sub.isDir(of: new),
                  store.size(of: old) == sub.size(of: new), store.mtime(of: old) == sub.mtime(of: new)
            else { return false }
            visited += 1
            guard sub.isDir(of: new) else { continue }
            let children = store.childIDs(of: old)
            var byName: [ArraySlice<UInt8>: UInt32] = [:]
            for id in children { byName[store.nameBytesSlice(of: id)] = id }
            guard byName.count == children.count else { return false }
            for id in sub.childIDs(of: new) {
                guard let prior = byName.removeValue(forKey: sub.nameBytesSlice(of: id)) else { return false }
                stack.append((prior, id))
            }
            guard byName.isEmpty else { return false }
        }
        return visited == sub.count
    }

    static func replace(_ share: NetworkShare, at mountPath: String, with sub: FileStore,
                        in store: inout FileStore) -> Bool {
        guard sub.count > 0, sub.scanCompleted,
              sub.rootID != FileStore.noParent, sub.isLive(sub.rootID), sub.isDir(of: sub.rootID),
              sub.path(of: sub.rootID).utf8.elementsEqual(mountPath.utf8) else { return false }
        let parentPath = (mountPath as NSString).deletingLastPathComponent
        let parent = store.idForDirPath(parentPath) ?? FileStore.noParent
        // The caller verified this source is mounted here. Its complete snapshot
        // replaces any cached subtree at that path, including an old local node.
        let rootName = (mountPath as NSString).lastPathComponent
        let roots = parent == FileStore.noParent
            ? [store.idForDirPath(mountPath)].compactMap { $0 }
            : store.childIDs(of: parent).filter { store.name(of: $0).utf8.elementsEqual(rootName.utf8) }
        if roots.count == 1, matches(sub, in: store, at: roots[0], volume: share.volID) { return true }
        for id in roots { store.markSubtreeDeleted(id) }
        store.markDeleted(volID: share.volID)
        store.merge(sub, asChildOf: parent, volID: share.volID)
        return true
    }
}
