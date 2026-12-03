import Foundation

/// A finished disk read.
public struct ReadResult: Sendable {
    public let format: FloppyFormat
    /// Raw image, exactly `format.byteCount` bytes. Unreadable sectors are zeros.
    public let data: Data
    public let report: ReadReport
}

/// What went less than perfectly during a read.
public struct ReadReport: Equatable, Sendable {
    /// Unreadable sectors, ascending.
    public let badSectors: [Int]
    /// Sectors read successfully only after retries, ascending.
    public let retriedSectors: [Int]

    /// Bytes lost to unreadable sectors.
    public var badByteCount: Int { badSectors.count * FloppyFormat.bytesPerSector }
}

/// Why a read produced no image.
public enum ImageReadError: Error, LocalizedError, Equatable, Sendable {
    case unsupportedMedia(byteCount: Int)
    case deviceUnavailable(lba: Int)
    case cancelled

    public var errorDescription: String? {
        switch self {
        case .unsupportedMedia(let size): "Unsupported disk size: \(size) bytes."
        case .deviceUnavailable(let lba):
            "The disk or the drive became unavailable at sector \(lba). No image was produced."
        case .cancelled: "Reading was cancelled."
        }
    }
}
