/// Phase of a disk operation.
public enum OperationPhase: Equatable, Sendable {
    case read
    case write
    case verify
    case scan
}

/// Final status of a sector within one phase.
public enum SectorStatus: Equatable, Sendable {
    /// Succeeded at the first attempt.
    case ok
    /// Succeeded after one or more retries.
    case retried
    /// Could not be transferred.
    case bad
    /// Read back with different contents (verify).
    case mismatch
}

/// Status of one sector.
public struct SectorResult: Equatable, Sendable {
    public let lba: Int
    public let status: SectorStatus

    public init(lba: Int, status: SectorStatus) {
        self.lba = lba
        self.status = status
    }
}

/// A track and its physical position.
public struct TrackPosition: Equatable, Sendable {
    public let track: Int
    public let cylinder: Int
    public let head: Int

    public init(track: Int, format: FloppyFormat) {
        self.track = track
        (cylinder, head) = format.cylinderHead(ofTrack: track)
    }
}

/// Progress of a disk operation, reported once per track.
///
/// In a completed phase every sector appears in exactly one `trackFinished`.
/// If an operation aborts, tracks it did not finish have no status.
public enum OperationEvent: Equatable, Sendable {
    case phaseStarted(OperationPhase, totalBytes: Int)
    /// The drive is about to work on this track.
    case trackStarted(OperationPhase, TrackPosition)
    case trackFinished(
        OperationPhase,
        TrackPosition,
        sectors: [SectorResult],
        completedBytes: Int,
        totalBytes: Int
    )
    case phaseFinished(OperationPhase)
}

/// Where an operation sends its events. The operation finishes the stream when it
/// ends, whether it succeeds, fails or is cancelled. Create the pair with
/// `AsyncStream.makeStream(of: OperationEvent.self)` and keep the default
/// unbounded buffering so no sector status is dropped.
public typealias ProgressSink = AsyncStream<OperationEvent>.Continuation
