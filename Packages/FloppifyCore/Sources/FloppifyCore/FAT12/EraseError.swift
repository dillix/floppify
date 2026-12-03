import Foundation

/// Why an erase did not run to its end.
///
/// `filesystemDestroyed` is true once any write was attempted. The boot sector
/// is zeroed first and written for real last, so a disk interrupted in between
/// has no valid file system and has to be erased again. Two exceptions: if the
/// very first write is what failed, nothing on the disk can be relied on; and
/// `unverifiedBootSector` may leave a new file system that was not checked.
public enum EraseError: Error, LocalizedError, Equatable, Sendable {
    case unsupportedMedia(byteCount: Int)
    case writeProtected
    case deviceUnavailable(phase: OperationPhase, lba: Int, filesystemDestroyed: Bool)
    case cancelled(phase: OperationPhase, nextTrack: Int, filesystemDestroyed: Bool)
    /// The device went away while the final boot sector was being written or
    /// checked. The disk may or may not show a file system.
    case unverifiedBootSector(lba: Int)

    public var filesystemDestroyed: Bool {
        switch self {
        case .unsupportedMedia, .writeProtected: false
        case .unverifiedBootSector: true
        case .deviceUnavailable(_, _, let destroyed), .cancelled(_, _, let destroyed): destroyed
        }
    }

    public var errorDescription: String? {
        let state = filesystemDestroyed
            ? "The disk no longer has a file system; erase it again."
            : "Nothing was written."
        return switch self {
        case .unsupportedMedia(let size): "Unsupported disk size: \(size) bytes."
        case .writeProtected: "The disk is write-protected. Nothing was written."
        case .deviceUnavailable(_, let lba, _):
            "The disk or the drive became unavailable at sector \(lba). \(state)"
        case .cancelled: "Erasing was cancelled. \(state)"
        case .unverifiedBootSector:
            "The disk or the drive became unavailable before the erase was verified. Erase the disk again."
        }
    }
}
