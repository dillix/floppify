/// A finished erase, in the terms DOS FORMAT reports.
public struct EraseSummary: Equatable, Sendable {
    public let format: FloppyFormat
    /// Size of the data area.
    public let totalBytes: Int
    /// Bytes in clusters marked bad.
    public let badBytes: Int
    /// Unusable sectors, ascending. All are in the data area.
    public let badSectors: [Int]
    /// Sectors that succeeded only after retries, ascending.
    public let retriedSectors: [Int]

    public var availableBytes: Int { totalBytes - badBytes }
}
