import Foundation

/// Why an erase did not run to its end.
///
/// The boot sector is zeroed first and written for real last, so a disk
/// interrupted in between has no valid file system and has to be erased again.
/// `filesystemDestroyed` is then true. It is nil, meaning unknown, if the device
/// vanished while sector 0 was first being cleared: the old file system may or
/// may not be intact. `unverifiedBootSector` may leave a new file system that
/// was not checked.
public enum EraseError: Error, LocalizedError, Equatable, Sendable {
    case unsupportedMedia(byteCount: Int)
    case writeProtected
    case deviceUnavailable(phase: OperationPhase, lba: Int, filesystemDestroyed: Bool)
    case cancelled(phase: OperationPhase, nextTrack: Int, filesystemDestroyed: Bool)
    /// The device went away while sector 0 was being cleared or that was being
    /// checked, before anything else was written.
    case deviceUnavailableWhileClearing(lba: Int)
    /// The device went away while the final boot sector was being written or
    /// checked. The disk may or may not show a file system.
    case unverifiedBootSector(lba: Int)

    /// Whether the old file system is gone; nil if that is unknown.
    public var filesystemDestroyed: Bool? {
        switch self {
        case .unsupportedMedia, .writeProtected: false
        case .unverifiedBootSector: true
        case .deviceUnavailableWhileClearing: nil
        case .deviceUnavailable(_, _, let destroyed), .cancelled(_, _, let destroyed): destroyed
        }
    }

    public var errorDescription: String? {
        let state = filesystemDestroyed == true
            ? "The disk no longer has a file system; erase it again."
            : "Nothing was written."
        return switch self {
        case .unsupportedMedia(let size): "Unsupported disk size: \(size) bytes."
        case .writeProtected: "The disk is write-protected. Nothing was written."
        case .deviceUnavailable(_, let lba, _):
            "The disk or the drive became unavailable at sector \(lba). \(state)"
        case .cancelled: "Erasing was cancelled. \(state)"
        case .deviceUnavailableWhileClearing(let lba):
            "The disk or the drive became unavailable at sector \(lba). The disk may no longer have a file system; erase it again."
        case .unverifiedBootSector:
            "The disk or the drive became unavailable before the erase was verified. Erase the disk again."
        }
    }
}
