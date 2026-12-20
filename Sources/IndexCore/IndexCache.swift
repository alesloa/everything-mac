import Foundation
import Darwin

public enum IndexCache {
    struct CacheError: Error, LocalizedError {
        let message: String
        // Source: a failing cache operation; specific load guards supply detail.
        init(_ message: String = "The index cache operation failed.") { self.message = message }
        var errorDescription: String? { message }
    }
    // [EMC2][event checkpoint][rules fingerprint][EMS1/EMS2 column blob].
    // Cache replacement is atomic: readers retain their old mapping's inode.
    private static let magic = Array("EMC2".utf8)

    // Attach optional drive identities to the same inode as the rows. The
    // binary format stays readable by older clients. On filesystems without
    // xattrs, missing metadata takes the conservative legacy-cache path.
    private static let volumeAttribute = "io.alesloas.everythingmac.external-volumes"

    static func readVolumes(_ fd: Int32) -> [String: String] {
        let length = fgetxattr(fd, volumeAttribute, nil, 0, 0, 0)
        guard length > 0, length <= 65536 else { return [:] }
        var data = Data(count: length)
        let read = data.withUnsafeMutableBytes { fgetxattr(fd, volumeAttribute, $0.baseAddress, length, 0, 0) }
        guard read == length else { return [:] }
        return (try? JSONDecoder().decode([String: String].self, from: data)) ?? [:]
    }

    public static func save(_ store: FileStore, to url: URL, lastEventID: UInt64,
                            rulesFingerprint: UInt64) throws {
        let temporary = url.deletingLastPathComponent().appendingPathComponent(".index-\(UUID().uuidString).tmp")
        defer { try? FileManager.default.removeItem(at: temporary) }
        guard FileManager.default.createFile(atPath: temporary.path, contents: nil) else { throw CacheError() }
        let handle = try FileHandle(forWritingTo: temporary)
        do {
            func write(_ bytes: UnsafeRawBufferPointer) throws {
                guard let address = bytes.baseAddress, bytes.count > 0 else { return }
                try handle.write(contentsOf: Data(bytesNoCopy: UnsafeMutableRawPointer(mutating: address), count: bytes.count, deallocator: .none))
            }
            try magic.withUnsafeBytes(write)
            var event = lastEventID, fingerprint = rulesFingerprint
            try withUnsafeBytes(of: &event, write)
            try withUnsafeBytes(of: &fingerprint, write)
            try store.writeBinary(write)
            if !store.externalVolumes.isEmpty, let data = try? JSONEncoder().encode(store.externalVolumes) {
                _ = data.withUnsafeBytes {
                    fsetxattr(handle.fileDescriptor, volumeAttribute, $0.baseAddress, $0.count, 0, 0)
                }
            }
            try handle.synchronize()
            try handle.close()
            guard rename(temporary.path, url.path) == 0 else { throw CacheError() }
        } catch {
            try? handle.close()
            throw error
        }
    }

    public static func load(from url: URL) throws -> (FileStore, UInt64, UInt64) {
        try load(from: url, buildWriterIndex: true)
    }
    /// Read-only clients can omit the app writer's derived children index.
    public static func load(from url: URL, buildWriterIndex: Bool) throws -> (FileStore, UInt64, UInt64) {
        let bytes = try StoreBytes(file: url)
        let header = magic.count + 16
        // These diagnostics report the actual binary-header/schema checks below.
        guard bytes.count >= header, Array(bytes.buffer(in: 0..<magic.count)) == magic else {
            throw CacheError("The saved index header is invalid.")
        }
        let event = bytes.value(at: magic.count, as: UInt64.self)
        let fingerprint = bytes.value(at: magic.count + 8, as: UInt64.self)
        guard var store = FileStore(storage: bytes, offset: header, buildWriterIndex: buildWriterIndex) else {
            throw CacheError("The saved index data is invalid.")
        }
        store.externalVolumes = bytes.externalVolumes
        return (store, event, fingerprint)
    }
}
