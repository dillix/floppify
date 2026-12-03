/// Why a buffer is not a FAT12 volume. A normal result, not a failure.
public enum Fat12Rejection: Error, Equatable, Sendable {
    case tooShort
    case unsupportedSectorSize
    case invalidClusterSize
    case noReservedSectors
    case invalidFATCount
    case invalidRootDirectory
    case invalidFATSize
    case invalidSectorCount
    case invalidMediaByte
    case noDataArea
    /// Too many clusters for FAT12.
    case notFAT12ClusterCount
}
