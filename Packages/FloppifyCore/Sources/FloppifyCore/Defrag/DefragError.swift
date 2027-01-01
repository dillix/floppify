import Foundation

/// Why an optimization could not be planned or applied. The image is left unchanged.
public enum DefragError: Error, LocalizedError, Equatable, Sendable {
    /// Less than one cluster per move.
    case invalidStepSize(Int)
    case notFAT12(Fat12Rejection)
    /// The image is shorter than the volume its boot sector declares.
    case truncated(expectedBytes: Int, actualBytes: Int)
    /// The volume must be repaired first. Holds the errors only.
    case damaged([ScanDiskFinding])
    /// Clusters may have owners the check does not know.
    case ownershipIncomplete([ScanDiskOwnershipGap])
    /// Without a second FAT copy an interrupted move cannot be repaired.
    case singleFAT
    /// The image is not the one the plan was made for.
    case imageChanged
    /// The planned result failed its check, so there is no plan.
    case resultInvalid(DefragFault)

    public var errorDescription: String? {
        switch self {
        case .invalidStepSize(let size): "\(size) is not a valid number of clusters per move."
        case .notFAT12: "This is not a FAT12 disk."
        case .truncated: "The image is shorter than its file system."
        case .damaged: "The file system is damaged and must be repaired first. Nothing was changed."
        case .ownershipIncomplete: "Part of the directory tree cannot be read. Nothing was changed."
        case .singleFAT: "The disk has only one file allocation table. Nothing was changed."
        case .imageChanged: "The image has changed since the optimization was planned. Nothing was changed."
        case .resultInvalid(let fault): "The planned result is not correct: \(fault). Nothing was changed."
        }
    }
}
