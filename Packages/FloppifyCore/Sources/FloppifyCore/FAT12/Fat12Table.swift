/// Access to the packed 12-bit entries of one FAT copy inside a volume buffer.
/// `Fat12Geometry` guarantees that entries `0 ..< clusterCount + 2` are in bounds
/// once the buffer holds the whole volume.
struct Fat12Table {
    static let free = 0
    static let bad = 0xFF7
    /// Values from here on end a chain.
    static let endOfChain = 0xFF8

    /// Byte offset of this copy.
    let offset: Int

    init(_ geometry: Fat12Geometry, copy: Int = 0) {
        offset = geometry.fatOffset(copy: copy)
    }

    func entry(_ cluster: Int, in bytes: [UInt8]) -> Int {
        let pair = bytes.uint16(at: offset + cluster + cluster / 2)
        return cluster % 2 == 0 ? pair & 0xFFF : pair >> 4
    }
}
