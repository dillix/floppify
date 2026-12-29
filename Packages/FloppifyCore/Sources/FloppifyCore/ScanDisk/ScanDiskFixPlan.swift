import Foundation

/// A repair, ready to be shown and applied.
public struct ScanDiskFixPlan: Equatable, Sendable {
    /// Every change, in the order it is made. Empty if there is nothing to repair
    /// or a question is open.
    public let actions: [ScanDiskAction]
    /// To be answered in the choices of a new plan.
    public let questions: [ScanDiskQuestion]
    /// What a check of the repaired image finds.
    public let remainingFindings: [ScanDiskFinding]
    /// The image with all actions carried out.
    public let repairedImage: Data
    public let modification: ImageModification
    /// The image the plan was made for.
    let originalImage: Data

    /// Replaces `image` by the repaired one. Throws, without a change, if it is not
    /// exactly the image the plan was made for, or if a question is open.
    public func apply(to image: inout Data) throws(ScanDiskFixError) {
        guard questions.isEmpty else { throw .choiceRequired(questions) }
        guard image == originalImage else { throw .imageChanged }
        image = repairedImage
    }
}
