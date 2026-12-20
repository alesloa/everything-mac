import Foundation

public extension Set where Element == String {
    // Compare mount boundaries, so "/Volumes/Work" never matches "Work 2".
    func containsVolume(of path: String) -> Bool {
        guard !isEmpty, path.hasPrefix("/Volumes/") else { return false }
        let rest = path.dropFirst("/Volumes/".count)
        guard let slash = rest.firstIndex(of: "/") else { return contains(path) }
        return contains(String(path[..<slash]))
    }
}

public enum ExternalVolumes {
    /// Restrict resource lookups to local mount points. Network mounts have
    /// their own offline cache and must never be stat'ed on this path.
    public static func mounted() -> [String: String] {
        var result: [String: String] = [:]
        for mount in MountTable.mounts() where mount.isLocal && mount.path.hasPrefix("/Volumes/") {
            guard !mount.path.dropFirst("/Volumes/".count).contains("/") else { continue }
            let url = URL(fileURLWithPath: mount.path, isDirectory: true)
            let values = try? url.resourceValues(forKeys: [.volumeUUIDStringKey])
            result[mount.path] = values?.volumeUUIDString ?? mount.source
        }
        return result
    }

    /// A rebuild cannot read an ejected disk. Copy only indexed local children,
    /// using the old writer's child index instead of walking the entire database.
    public static func retain(_ paths: Set<String>, from old: FileStore, in replacement: inout FileStore,
                              isCancelled: @Sendable () -> Bool) {
        guard !paths.isEmpty, let volumes = replacement.idForDirPath("/Volumes") else { return }
        for path in paths.sorted() {
            guard let root = old.idForDirPath(path), old.volID(of: root) == 1,
                  replacement.childID(named: old.name(of: root), under: volumes) == nil else { continue }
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
