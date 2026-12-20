import Foundation

public extension Set where Element == String {
    // Compare mount boundaries, so "/Volumes/Work" never matches "Work 2".
    func containsVolume(of path: String) -> Bool {
        guard !isEmpty, let root = ExternalVolumes.root(of: path) else { return false }
        return contains(root)
    }
}

public enum ExternalVolumes {
    public static func root(of path: String) -> String? {
        guard path.hasPrefix("/Volumes/") else { return nil }
        let rest = path.dropFirst("/Volumes/".count)
        guard let slash = rest.firstIndex(of: "/") else { return path }
        return String(path[..<slash])
    }

    /// Pinned results can outlive a menu, dialog or mount. Check the entire
    /// selection before acting, including rows outside the UI preview.
    public static func requirements(for records: [FileRecord]) -> [String: String] {
        var result: [String: String] = [:]
        for record in records {
            guard let identity = record.externalVolumeID, let path = root(of: record.path) else { continue }
            if let other = result[path], other != identity { result[path] = "" }
            else { result[path] = identity }
        }
        return result
    }

    public static func matches(_ expected: [String: String],
                               current: () -> [String: String] = mounted) -> Bool {
        guard !expected.isEmpty else { return true }
        let mounts = current()
        return expected.allSatisfy { !$0.value.isEmpty && mounts[$0.key] == $0.value }
    }

    /// Restrict resource lookups to local mount points. Network mounts have
    /// their own offline cache and must never be stat'ed on this path.
    public static func mounted() -> [String: String] {
        var result: [String: String] = [:]
        for mount in MountTable.mounts() where mount.isLocal && mount.path.hasPrefix("/Volumes/") {
            guard !mount.path.dropFirst("/Volumes/".count).contains("/") else { continue }
            let url = URL(fileURLWithPath: mount.path, isDirectory: true)
            let values = try? url.resourceValues(forKeys: [.volumeUUIDStringKey])
            // Device names can be reused. An unknown UUID never authorizes a file action.
            result[mount.path] = values?.volumeUUIDString ?? ""
        }
        return result
    }

    /// A rebuild cannot read an ejected disk. Copy only indexed local children,
    /// using the old writer's child index instead of walking the entire database.
    public static func retain(_ paths: Set<String>, from old: FileStore, in replacement: inout FileStore,
                              isCancelled: @Sendable () -> Bool) {
        guard !paths.isEmpty, let volumes = replacement.idForDirPath("/Volumes") else { return }
        for path in paths.sorted() {
            guard let root = old.idForDirPath(path), old.volID(of: root) == 1 else { continue }
            // A disk can disappear partway through the walk. Prefer its last
            // accepted tree to an incomplete directory listing.
            if let partial = replacement.childID(named: old.name(of: root), under: volumes) {
                guard replacement.volID(of: partial) == 1 else { continue }
                replacement.markSubtreeDeleted(partial)
            }
            var stack = [(root, volumes)]
            while let (id, parent) = stack.popLast() {
                if isCancelled() { return }
                guard old.volID(of: id) == 1 else { continue }
                let copy = replacement.append(name: old.name(of: id), parent: parent, size: old.size(of: id),
                                              mtime: old.mtime(of: id), isDir: old.isDir(of: id), volID: 1)
                if old.isDir(of: id) {
                    for child in old.childIDs(of: id).reversed() { stack.append((child, copy)) }
                }
            }
        }
    }
}
