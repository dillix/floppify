import Foundation

/// An optimization, ready to be shown and applied.
public struct DefragPlan: Equatable, Sendable {
    /// In the order they must be made. Empty if the volume is optimized already.
    public let moves: [DefragMove]
    /// An owner has the same index in both maps, and in the moves.
    public let before: Fat12ClusterMap
    public let after: Fat12ClusterMap
    public let summary: DefragSummary
    /// The most clusters one move covers.
    public let stepSize: Int
    /// The image after all moves.
    public let optimizedImage: Data
    public let modification: ImageModification
    let geometry: Fat12Geometry
    /// The image the plan was made for.
    let originalImage: Data

    /// The moves with the sectors to write, for carrying them out on a disk that
    /// holds exactly the image the plan was made for.
    public var steps: DefragSteps { DefragSteps(moves, [UInt8](originalImage), geometry) }

    /// Replaces `image` by the optimized one. Throws, without a change, if it is not
    /// exactly the image the plan was made for.
    public func apply(to image: inout Data) throws(DefragError) {
        guard image == originalImage else { throw .imageChanged }
        image = optimizedImage
    }
}
