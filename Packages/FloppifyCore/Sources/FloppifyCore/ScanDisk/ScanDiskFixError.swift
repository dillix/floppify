import Foundation

/// Why a repair could not be planned or applied. The image is left unchanged.
public enum ScanDiskFixError: Error, LocalizedError, Equatable, Sendable {
    case notFAT12(Fat12Rejection)
    /// The image is shorter than the volume its boot sector declares.
    case truncated(expectedBytes: Int, actualBytes: Int)
    /// The image is not the one the plan was made for.
    case imageChanged
    /// The plan has open questions.
    case choiceRequired([ScanDiskQuestion])

    public var errorDescription: String? {
        switch self {
        case .notFAT12: "This is not a FAT12 disk."
        case .truncated: "The image is shorter than its file system."
        case .imageChanged: "The image has changed since the repair was planned. Nothing was changed."
        case .choiceRequired: "The repair needs a decision first. Nothing was changed."
        }
    }
}
