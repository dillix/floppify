import Foundation

/// Plans the optimization of a FAT12 volume image. Never changes the image itself.
///
/// Every movable file and directory ends up in one piece, packed from the start of
/// the data area, directories first. System files and bad clusters stay in place, and
/// everything else flows around them.
public enum Defragmenter {
    /// `stepSize` is the most clusters one move may cover. A plan is returned only if
    /// its result has passed `DefragVerifier`.
    public static func plan(for image: Data, stepSize: Int = 1) throws(DefragError) -> DefragPlan {
        guard stepSize >= 1 else { throw .invalidStepSize(stepSize) }
        let report: ScanDiskReport
        switch ScanDiskChecker.check(image) {
        case .notFAT12(let rejection): throw .notFAT12(rejection)
        case .truncated(let expected, let actual): throw .truncated(expectedBytes: expected, actualBytes: actual)
        case .checked(let checked): report = checked
        }
        try requireSound(report)

        let (bytes, geometry) = ([UInt8](image), report.geometry)
        let before = Fat12ClusterMap(bytes, geometry, report.analyses[0])
        let builder = DefragMoveBuilder(bytes, before, DefragLayout(before, geometry), geometry)
        let moves = DefragScheduler.moves(builder, stepSize: stepSize)

        // The result comes from the same steps a disk would be written with.
        var steps = DefragSteps(moves, bytes, geometry)
        var sectorWrites: [DefragPhaseKind: Int] = [:]
        let result: ScanDiskReport
        do {
            for move in moves {
                try DefragVerifier.verify(move, on: steps.bytes, geometry)
                for phase in steps.next()?.phases ?? [] { sectorWrites[phase.kind, default: 0] += phase.writes.count }
            }
            result = try DefragVerifier.verify(steps.bytes, against: bytes, report)
        } catch {
            throw .resultInvalid(error)
        }
        let after = Fat12ClusterMap(steps.bytes, geometry, result.analyses[0])
        return DefragPlan(
            moves: moves, before: before, after: after,
            summary: DefragSummary(before, after, moves, sectorWrites: sectorWrites), stepSize: stepSize,
            optimizedImage: moves.isEmpty ? image : Data(steps.bytes),
            modification: ImageModification(from: bytes, to: steps.bytes), geometry: geometry, originalImage: image
        )
    }

    /// Everything that must hold before a cluster may be moved.
    static func requireSound(_ report: ScanDiskReport) throws(DefragError) {
        let errors = report.findings.filter { $0.severity == .error }
        guard errors.isEmpty else { throw .damaged(errors) }
        let gaps = report.analyses.flatMap(\.ownershipGaps)
        guard gaps.isEmpty else { throw .ownershipIncomplete(gaps) }
        guard report.geometry.fatCount == 2 else { throw .singleFAT }
    }
}
