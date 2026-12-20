import IndexCore

struct SelectionIdentity: Sendable, Hashable {
    let id: UInt32
    let path: [UInt8]
    let externalVolumeID: String?
    init(_ record: FileRecord) {
        id = record.id
        externalVolumeID = record.externalVolumeID
        path = Array(record.path.utf8)
    }
}
