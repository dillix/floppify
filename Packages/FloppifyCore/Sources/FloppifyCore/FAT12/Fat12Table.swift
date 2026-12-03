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

    /// Changes one entry, leaving the half byte shared with its neighbour.
    func setEntry(_ cluster: Int, to value: Int, in bytes: inout [UInt8]) {
        let at = offset + cluster + cluster / 2
        let pair = bytes.uint16(at: at)
        let updated = cluster % 2 == 0 ? pair & 0xF000 | value : pair & 0x000F | value << 4
        bytes.setUInt16(UInt16(truncatingIfNeeded: updated), at: at)
    }

    /// Changes one entry in every FAT copy.
    static func setEntry(_ cluster: Int, to value: Int, in bytes: inout [UInt8], _ geometry: Fat12Geometry) {
        for copy in 0 ..< geometry.fatCount {
            Fat12Table(geometry, copy: copy).setEntry(cluster, to: value, in: &bytes)
        }
    }
}
