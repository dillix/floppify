import Foundation

/// Plans the repair of a FAT12 volume image. Never changes the image itself.
///
/// The repair has four stages, each based on a fresh check of what the previous
/// one left: FAT copies, directories, files, lost chains. The order makes sure that
/// no stage undoes an earlier one: files and lost chains never touch the clusters or
/// links of a directory, and a lost chain shares nothing with a file any more.
public enum ScanDiskFixer {
    public static func plan(
        for image: Data, choices: ScanDiskFixChoices
    ) throws(ScanDiskFixError) -> ScanDiskFixPlan {
        let report: ScanDiskReport
        switch ScanDiskChecker.check(image) {
        case .notFAT12(let rejection): throw .notFAT12(rejection)
        case .truncated(let expected, let actual): throw .truncated(expectedBytes: expected, actualBytes: actual)
        case .checked(let checked): report = checked
        }

        var pass = Pass([UInt8](image), report, choices)
        if let question = pass.run(endsDirectoryChains: true) {
            return ScanDiskFixPlan(
                actions: [], questions: [question], remainingFindings: report.findings, repairedImage: image,
                modification: ImageModification(from: [], to: []), originalImage: image
            )
        }
        // A broken directory is the only sign that its lost chains may not be
        // freed. If they could not be saved, the sign has to stay as well. So do
        // cross-links: their repair takes or leaves free clusters, and another run
        // could then come to a different result.
        if pass.hidesUnsavedClusters {
            pass = Pass([UInt8](image), report, choices)
            _ = pass.run(endsDirectoryChains: false)
        }
        return ScanDiskFixPlan(
            actions: pass.actions, questions: [], remainingFindings: pass.report.findings,
            repairedImage: pass.actions.isEmpty ? image : Data(pass.bytes),
            modification: ImageModification(from: [UInt8](image), to: pass.bytes), originalImage: image
        )
    }

    /// One run through all stages.
    private struct Pass {
        private(set) var bytes: [UInt8]
        /// The check of `bytes`.
        private(set) var report: ScanDiskReport
        private(set) var actions: [ScanDiskAction] = []
        private let choices: ScanDiskFixChoices
        private var endedDirectory = false

        init(_ bytes: [UInt8], _ report: ScanDiskReport, _ choices: ScanDiskFixChoices) {
            self.bytes = bytes
            self.report = report
            self.choices = choices
        }

        /// Whether the end of a directory was repaired although clusters without an
        /// owner are left.
        var hidesUnsavedClusters: Bool {
            endedDirectory && report.findings.contains {
                switch $0 {
                case .lostChain, .unattributedChain: true
                default: false
                }
            }
        }

        private var trust: ScanDiskTrust { ScanDiskTrust(bytes, report.geometry, report.analyses[0]) }

        /// Carries out what a stage has planned, then checks the result. This is the
        /// only way `bytes` changes, so `actions` is always complete.
        private mutating func perform(_ planned: [ScanDiskAction]) {
            guard !planned.isEmpty else { return }
            let writer = ScanDiskActionWriter(geometry: report.geometry)
            for action in planned { writer.apply(action, to: &bytes) }
            actions += planned
            // The boot sector is untouched, so the volume stays readable.
            if case .checked(let checked) = ScanDiskChecker.check(Data(bytes)) { report = checked }
        }

        /// Returns a question if the repair cannot go on without an answer.
        mutating func run(endsDirectoryChains: Bool) -> ScanDiskQuestion? {
            let geometry = report.geometry
            var doubtful: Set<Int> = []

            switch ScanDiskFATFix.decide(bytes, report, answer: choices.fatCopy) {
            case .nothingToDo: break
            case .ask(let question): return question
            case .copy(let action):
                doubtful.formUnion(action.loss.discardedClusters)
                perform([action])
            }

            let first = trust
            var wasAlwaysCertain = first.ownershipIsCertain
            let directoryWasBroken = report.analyses[0].owners.contains(where: \.isBrokenDirectory)
            doubtful.formUnion(first.namedClusters)
            doubtful.formUnion(report.analyses[0].brokenLinkTargets)

            let directoryActions = ScanDiskDirectoryFix.actions(report.analyses[0], first, endsChains: endsDirectoryChains)
            endedDirectory = directoryActions.contains { if case .endDirectoryChain = $0 { true } else { false } }
            perform(directoryActions)

            let second = trust
            wasAlwaysCertain = wasAlwaysCertain && second.ownershipIsCertain
            let fileActions = ScanDiskFileFix.actions(
                bytes, geometry, report.analyses[0], second, choice: choices.longChains,
                freesExcess: first.ownershipIsCertain, repairsCrossLinks: endsDirectoryChains, doubtful: doubtful
            )
            doubtful.formUnion(fileActions.flatMap(\.loss.discardedClusters))
            perform(fileActions)

            // Without `endsDirectoryChains` it is known that the lost chains cannot be
            // saved together with all other repairs, so they stay as well.
            guard endsDirectoryChains, trust.ownershipIsCertain else { return nil }
            let chains = report.analyses[0].findings.compactMap { if case .lostChain(let chain) = $0 { chain } else { nil } }
            // Nothing shows which lost chain was the rest of a broken directory or
            // was named there, so none of them may be freed.
            let mayFree = wasAlwaysCertain && !directoryWasBroken
            if choices.lostChains == .free, mayFree {
                perform(ScanDiskLostChainFix.free(chains))
            } else {
                perform(ScanDiskLostChainFix.save(
                    chains, bytes, geometry, report.analyses[0],
                    timestamp: choices.timestamp.isValid ? choices.timestamp : DosDateTime(rawDate: 0x0021, rawTime: 0),
                    freeNotApplied: choices.lostChains == .free, doubtful: doubtful
                ) ?? [])
            }
            return nil
        }
    }
}

extension ScanDiskAnalysis {
    /// Free clusters that broken links lead to. They may hold data that is missing
    /// where the link comes from.
    var brokenLinkTargets: [Int] {
        findings.compactMap { finding in
            switch finding {
            case .invalidLink(_, _, let target, .free): return target
            case .lostChain(let chain), .unattributedChain(let chain):
                if case .invalidLink(let target, .free) = chain.end { return target }
                return nil
            default: return nil
            }
        }
    }

    /// Free clusters that files and directories lead to, except those whose chain
    /// is repaired.
    func freeTargets(ofOwnersExcept repaired: Set<Int>) -> Set<Int> {
        Set(owners.compactMap { owner in
            guard case .invalidLink(let target, .free) = owner.end,
                  !repaired.contains(owner.entry.slotOffset) else { return nil }
            return target
        })
    }
}
