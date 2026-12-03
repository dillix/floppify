import Foundation

/// A successful, verified write.
public struct WriteReport: Equatable, Sendable {
    public let format: FloppyFormat
    /// Sectors that needed retries while writing or verifying, ascending.
    public let retriedSectors: [Int]
}

/// Why a write did not complete. Except for the first three cases, the disk may
/// have been partly written.
public enum ImageWriteError: Error, LocalizedError, Equatable, Sendable {
    case unsupportedMedia(byteCount: Int)
    case imageSizeMismatch(expected: Int, actual: Int)
    case writeProtected
    case writeFailed(TrackPosition)
    case verifyReadFailed(TrackPosition)
    /// The first sector that read back differently.
    case verifyMismatch(lba: Int)
    case deviceUnavailable(phase: OperationPhase, lba: Int)
    case cancelled(phase: OperationPhase, nextTrack: Int)

    public var errorDescription: String? {
        switch self {
        case .unsupportedMedia(let size): "Unsupported disk size: \(size) bytes."
        case .imageSizeMismatch(let expected, let actual):
            "The image is \(actual) bytes but the disk is \(expected) bytes. Nothing was written."
        case .writeProtected: "The disk is write-protected. Nothing was written."
        case .writeFailed(let position):
            "Writing failed at \(Self.name(position)). The disk is incomplete."
        case .verifyReadFailed(let position):
            "The written data could not be read back at \(Self.name(position))."
        case .verifyMismatch(let lba): "Verification failed: sector \(lba) differs from the image."
        case .deviceUnavailable(.verify, let lba):
            "The disk or the drive became unavailable at sector \(lba) during verification. The disk was written but not fully verified."
        case .deviceUnavailable(_, let lba):
            "The disk or the drive became unavailable at sector \(lba) while writing. The disk is incomplete."
        case .cancelled(.verify, _): "Cancelled during verification. The disk was written but not fully verified."
        case .cancelled: "Writing was cancelled. The disk is incomplete."
        }
    }

    private static func name(_ position: TrackPosition) -> String {
        "track \(position.track) (cylinder \(position.cylinder), head \(position.head))"
    }
}
