import Foundation

/// Why an image file could not be changed. The file is left as it was.
public enum ImageFileError: Error, LocalizedError, Equatable, Sendable {
    case unreadable(path: String)
    /// Read-only or locked.
    case notWritable(path: String)
    case writeFailed(path: String)

    public var errorDescription: String? {
        switch self {
        case .unreadable(let path): "\(path) cannot be read."
        case .notWritable(let path): "\(path) is read-only."
        case .writeFailed(let path): "\(path) could not be written."
        }
    }
}
