import Foundation

/// A block-addressed device: the only seam between Core and hardware.
///
/// Calls are blocking and may take seconds on a failing disk. A Core operation
/// issues one call at a time, from its own dispatch queue, so implementations
/// must be callable from any thread (hence `Sendable`). Running two operations
/// on one device at the same time is the caller's error.
public protocol BlockDevice: Sendable {
    /// Bytes per block.
    var blockSize: Int { get }
    /// Number of blocks on the media.
    var blockCount: Int { get }
    /// False for write-protected media or a device opened read-only.
    var isWritable: Bool { get }

    /// Reads `count` blocks starting at `lba`.
    /// Returns exactly `count * blockSize` bytes or throws.
    func read(lba: Int, count: Int) throws -> Data

    /// Writes `data`, a whole number of blocks, starting at `lba`.
    /// Writes everything or throws.
    func write(lba: Int, data: Data) throws
}

/// Errors a `BlockDevice` reports.
///
/// Core treats `deviceUnavailable` as final and every other error as retryable.
public enum BlockDeviceError: Error, LocalizedError, Equatable, Sendable {
    case outOfRange
    case misaligned
    case writeProtected
    /// A transfer failed; `code` is the system error code, when there is one.
    case ioFailure(lba: Int, code: Int32?)
    /// The media or the drive is gone. Never retried.
    case deviceUnavailable

    public var errorDescription: String? {
        switch self {
        case .outOfRange: "The request is outside the disk."
        case .misaligned: "The request is not a whole number of sectors."
        case .writeProtected: "The disk is write-protected."
        case .ioFailure(let lba, _): "The drive reported an error at sector \(lba)."
        case .deviceUnavailable: "The disk or the drive is no longer available."
        }
    }
}
