/// Outcome of a check. Checking never fails with an error.
public enum ScanDiskResult: Equatable, Sendable {
    case notFAT12(Fat12Rejection)
    /// The image is shorter than the volume its boot sector declares.
    case truncated(expectedBytes: Int, actualBytes: Int)
    case checked(ScanDiskReport)
}
