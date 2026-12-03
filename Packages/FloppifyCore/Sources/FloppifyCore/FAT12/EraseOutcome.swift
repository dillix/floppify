/// How an erase that ran to its end turned out.
public enum EraseOutcome: Equatable, Sendable {
    /// The disk holds a verified, empty file system.
    case formatted(EraseSummary)
    /// The disk cannot be used: these sectors of the system area failed.
    ///
    /// `bootSectorMayRemain` is false when sector 0 is known not to claim a file
    /// system. It is true if sector 0 could not be cleared and checked: either
    /// at the start, where nothing else has been touched and the old file system
    /// may be intact, or after the new boot sector failed to read back.
    ///
    /// Progress events do not cover the initial clearing of sector 0 or the
    /// final FAT and boot sector writes, so a sector map must overlay
    /// `badSystemSectors` after the run.
    case unusable(badSystemSectors: [Int], bootSectorMayRemain: Bool)
}
