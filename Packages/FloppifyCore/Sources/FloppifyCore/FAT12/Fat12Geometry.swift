/// Layout of a FAT12 volume, from its BIOS parameter block. Every value has been
/// checked, so arithmetic on them cannot overflow or divide by zero.
public struct Fat12Geometry: Equatable, Sendable {
    static let bytesPerSector = FloppyFormat.bytesPerSector
    static let directoryEntrySize = 32
    /// FAT12 holds fewer clusters than this.
    static let clusterLimit = 4085

    public let sectorsPerCluster: Int
    public let reservedSectors: Int
    public let fatCount: Int
    public let rootEntryCount: Int
    public let totalSectors: Int
    public let mediaByte: UInt8
    public let sectorsPerFAT: Int

    public var clusterSize: Int { sectorsPerCluster * Self.bytesPerSector }
    public var rootDirectoryStart: Int { reservedSectors + fatCount * sectorsPerFAT }
    public var rootDirectorySectors: Int { rootEntryCount * Self.directoryEntrySize / Self.bytesPerSector }
    /// First sector of the data area; everything before it is the system area.
    public var dataStart: Int { rootDirectoryStart + rootDirectorySectors }
    public var clusterCount: Int { (totalSectors - dataStart) / sectorsPerCluster }
    /// Valid data cluster numbers.
    public var clusters: Range<Int> { 2 ..< clusterCount + 2 }

    /// Byte offset of a FAT copy.
    func fatOffset(copy: Int) -> Int {
        (reservedSectors + copy * sectorsPerFAT) * Self.bytesPerSector
    }

    /// Byte offsets of the root directory slots.
    var rootSlotOffsets: [Int] {
        let start = rootDirectoryStart * Self.bytesPerSector
        return (0 ..< rootEntryCount).map { start + $0 * Self.directoryEntrySize }
    }

    /// Byte range of a cluster in `clusters`.
    func byteRange(ofCluster cluster: Int) -> Range<Int> {
        let start = dataStart * Self.bytesPerSector + (cluster - 2) * clusterSize
        return start ..< start + clusterSize
    }

    init(bootSector bytes: [UInt8]) throws(Fat12Rejection) {
        guard bytes.count >= Self.bytesPerSector else { throw .tooShort }
        guard bytes.uint16(at: 0x0B) == Self.bytesPerSector else { throw .unsupportedSectorSize }
        sectorsPerCluster = Int(bytes[0x0D])
        guard sectorsPerCluster.nonzeroBitCount == 1 else { throw .invalidClusterSize }
        reservedSectors = bytes.uint16(at: 0x0E)
        guard reservedSectors > 0 else { throw .noReservedSectors }
        fatCount = Int(bytes[0x10])
        guard fatCount == 1 || fatCount == 2 else { throw .invalidFATCount }
        rootEntryCount = bytes.uint16(at: 0x11)
        guard rootEntryCount > 0, rootEntryCount % 16 == 0 else { throw .invalidRootDirectory }
        sectorsPerFAT = bytes.uint16(at: 0x16)
        guard sectorsPerFAT > 0 else { throw .invalidFATSize }
        let small = bytes.uint16(at: 0x13)
        totalSectors = small != 0 ? small : bytes.uint32(at: 0x20)
        guard totalSectors > 0 else { throw .invalidSectorCount }
        mediaByte = bytes[0x15]
        guard mediaByte == 0xF0 || mediaByte >= 0xF8 else { throw .invalidMediaByte }
        guard totalSectors > dataStart, clusterCount > 0 else { throw .noDataArea }
        guard clusterCount < Self.clusterLimit else { throw .notFAT12ClusterCount }
        // 12 bits for every cluster and the two reserved entries.
        guard ((clusterCount + 2) * 3 + 1) / 2 <= sectorsPerFAT * Self.bytesPerSector else {
            throw .invalidFATSize
        }
    }
}
