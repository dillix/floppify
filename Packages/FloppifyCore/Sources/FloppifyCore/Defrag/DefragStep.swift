import Foundation

/// A move with everything needed to carry it out sector by sector.
public struct DefragStep: Equatable, Sendable {
    public let move: DefragMove
    /// Sectors of `move.source`.
    public let sourceSectors: Range<Int>
    /// What these sectors must hold before the step. Not what the original image
    /// has there: earlier moves may have changed it. A swap overwrites `destination`
    /// first; what that must hold is in `before` of the first data phase.
    public let expectedSource: Data
    public let phases: [DefragStepPhase]
}
