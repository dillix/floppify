import Foundation

/// Why host files could not be read or written. `path` is the host path.
public struct HostTreeError: Error, LocalizedError, Equatable, Sendable {
    public enum Reason: Equatable, Sendable {
        case symlink
        /// Neither a regular file nor a directory.
        case specialFile
        case unreadable
        case exceedsLimit(bytes: Int)
        case alreadyExists
        /// A file where a directory is wanted, or the other way round.
        case typeConflict
        /// Not usable as a single path component.
        case invalidName
        /// Two nodes would be written to the same place.
        case duplicateName
        case writeFailed
    }

    public let path: String
    public let reason: Reason

    public var errorDescription: String? { "\(path): \(reason)" }
}
