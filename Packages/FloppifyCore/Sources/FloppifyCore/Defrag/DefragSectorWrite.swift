import Foundation

/// One sector to be written.
public struct DefragSectorWrite: Equatable, Sendable {
    public let lba: Int
    /// What the sector holds until then, after all earlier writes, also those of the
    /// same phase.
    public let before: Data
    public let after: Data
}
