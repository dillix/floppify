/// Repairs `.` and `..`, removes long name entries that belong to nothing, and ends
/// broken directory chains. None of this changes which entries can be read.
enum ScanDiskDirectoryFix {
    /// Without `endsChains`, broken directory chains stay as they are.
    static func actions(_ analysis: ScanDiskAnalysis, _ trust: ScanDiskTrust, endsChains: Bool) -> [ScanDiskAction] {
        var actions: [ScanDiskAction] = []
        for finding in analysis.findings {
            switch finding {
            case .dotNotDirectory(let directory, let dot, let slot) where trust.mayWrite(slot: slot):
                actions.append(.setDotAttribute(directory: directory, dot: dot, slot: slot))
            case .dotWrongCluster(let directory, let dot, let slot, let actual, let expected) where trust.mayWrite(slot: slot):
                actions.append(.setDotCluster(directory: directory, dot: dot, slot: slot, before: actual, after: expected))
            case .orphanLongName(let directory, let slots) where trust.mayRemove(longNameSlots: slots):
                actions.append(.removeLongName(directory: directory?.components ?? [], entry: nil, slots: slots))
            case .longNameChecksumMismatch(let entry, let slots) where trust.mayRemove(longNameSlots: slots):
                actions.append(.removeLongName(directory: entry.directory, entry: entry, slots: slots))
            default: break
            }
        }
        guard endsChains else { return actions }
        // Without any valid cluster there is nothing to end.
        return actions + analysis.owners.filter {
            $0.isBrokenDirectory && !$0.clusters.isEmpty && trust.mayRepairChain(slot: $0.entry.slotOffset)
        }.map { .endDirectoryChain(owner: $0) }
    }
}

extension ScanDiskOwner {
    /// A directory of which a part may be missing.
    var isBrokenDirectory: Bool {
        guard isDirectory else { return false }
        switch end {
        case .invalidLink, .loop: return true
        case .endOfChain, .joinsOwned, .joinsLost: return false
        }
    }
}
