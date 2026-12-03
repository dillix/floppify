import Foundation

/// Why an in-place operation was refused. The image is left unchanged.
public enum Fat12EditError: Error, LocalizedError, Equatable, Sendable {
    case notFAT12(Fat12Rejection)
    case truncated(Fat12Damage)
    case rootDirectoryFull

    public var errorDescription: String? {
        switch self {
        case .notFAT12: "This is not a FAT12 disk."
        case .truncated: "The image is shorter than its file system."
        case .rootDirectoryFull: "The root directory is full, so no label entry can be added."
        }
    }
}
