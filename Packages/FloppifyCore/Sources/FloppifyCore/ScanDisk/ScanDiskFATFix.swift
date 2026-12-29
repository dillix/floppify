/// Decides which of two differing FAT copies is right.
struct ScanDiskFATFix {
    enum Decision {
        case nothingToDo
        case copy(ScanDiskAction)
        case ask(ScanDiskQuestion)
    }

    /// What one copy makes of the volume.
    private struct View {
        let analysis: ScanDiskAnalysis
        let trust: ScanDiskTrust
        /// Chain findings by the slot of their first entry.
        let findings: [Int: [ScanDiskFinding]]
        /// Clusters in use whose owner is unknown or not to be believed.
        let unowned: Set<Int>
        let owners: [Int: ScanDiskOwner]
        let table: [Int]

        init(_ bytes: [UInt8], _ geometry: Fat12Geometry, _ analysis: ScanDiskAnalysis, copy: Int) {
            self.analysis = analysis
            let fat = Fat12Table(geometry, copy: copy)
            table = (0 ..< geometry.clusters.upperBound).map { fat.entry($0, in: bytes) }
            let trust = ScanDiskTrust(bytes, geometry, analysis)
            self.trust = trust
            var findings: [Int: [ScanDiskFinding]] = [:]
            var unowned: Set<Int> = []
            for finding in analysis.findings {
                switch finding {
                case .lostChain(let chain), .unattributedChain(let chain): unowned.formUnion(chain.clusters)
                default: if let slot = finding.chainSlots.first { findings[slot, default: []].append(finding) }
                }
            }
            for owner in analysis.owners where !trust.mayWrite(slot: owner.entry.slotOffset) {
                unowned.formUnion(owner.clusters)
            }
            self.findings = findings
            self.unowned = unowned
            owners = Dictionary(analysis.owners.map { ($0.entry.slotOffset, $0) }, uniquingKeysWith: { first, _ in first })
        }

        /// Files and directories without damage, except those that may be the
        /// data of a file.
        var intact: [ScanDiskOwner] {
            analysis.owners.filter {
                !trust.damagedSlots.contains($0.entry.slotOffset) && trust.mayWrite(slot: $0.entry.slotOffset)
            }
        }
    }

    private let bytes: [UInt8]
    private let geometry: Fat12Geometry
    private let views: [View]

    static func decide(
        _ bytes: [UInt8], _ report: ScanDiskReport, answer: Int?
    ) -> Decision {
        guard report.analyses.count == 2 else { return .nothingToDo }
        let fix = ScanDiskFATFix(
            bytes: bytes, geometry: report.geometry,
            views: report.analyses.enumerated().map { View(bytes, report.geometry, $0.element, copy: $0.offset) }
        )
        for source in 0 ... 1 where fix.isClearlyRight(source) { return .copy(.copyFAT(fix.copy(from: source))) }
        if let answer, (0 ... 1).contains(answer) { return .copy(.copyFAT(fix.copy(from: answer))) }
        return .ask(.fatCopy(fix.question()))
    }

    /// Whether this copy can be taken without asking: its findings are a real part
    /// of those of the other copy, and everything undamaged with the other copy is
    /// the same with this one. Damaged entries and lost chains that only the other
    /// copy has still go; the action names them.
    private func isClearlyRight(_ number: Int) -> Bool {
        let (view, other) = (views[number], views[1 - number])
        guard view.trust.ownershipIsCertain, changes(from: number).droppedBadMarks.isEmpty,
              view.unowned.isSubset(of: other.unowned),
              view.findings.allSatisfy({ slot, found in found.allSatisfy { other.findings[slot]?.contains($0) == true } })
        else { return false }
        let count = { (view: View) in view.findings.reduce(0) { $0 + $1.value.count } }
        guard view.unowned.count < other.unowned.count || count(view) < count(other) else { return false }
        return other.intact.allSatisfy { owner in
            let slot = owner.entry.slotOffset
            guard let same = view.owners[slot], same.entry == owner.entry, same.isDirectory == owner.isDirectory,
                  !view.trust.damagedSlots.contains(slot) else { return false }
            return owner.isDirectory ? Self.holds(same.clusters, all: owner.clusters) : same.clusters == owner.clusters
        }
    }

    /// Nothing tells the length of a directory, so a wrong link that skips some of
    /// its clusters looks fine. The longer chain has all entries.
    private static func holds(_ directory: [Int], all other: [Int]) -> Bool {
        var rest = directory[...]
        return other.allSatisfy { cluster in
            guard let index = rest.firstIndex(of: cluster) else { return false }
            rest = rest[(index + 1)...]
            return true
        }
    }

    /// What only the discarded copy shows. Entries that may be the data of a file
    /// do not count.
    private func entriesLost(with source: Int) -> [ScanDiskEntry] {
        let (view, other) = (views[source], views[1 - source])
        return differences().compactMap { difference in
            guard let owner = difference.owners[1 - source],
                  other.trust.mayWrite(slot: owner.entry.slotOffset) else { return nil }
            guard let same = difference.owners[source], same.isDirectory == owner.isDirectory else { return owner.entry }
            let isRepaired = other.trust.damagedSlots.contains(owner.entry.slotOffset)
                && !view.trust.damagedSlots.contains(same.entry.slotOffset)
            if isRepaired {
                let wasComplete = !owner.isDirectory && holdsItsSize(owner, with: 1 - source)
                return wasComplete && !readsTheSame(same, with: source, as: owner, with: 1 - source) ? owner.entry : nil
            }
            let hasEntries = owner.isDirectory || other.trust.mayBeDirectory(slot: owner.entry.slotOffset)
            let isKept = hasEntries
                ? Self.holds(path(of: same, with: source), all: path(of: owner, with: 1 - source))
                : readsTheSame(same, with: source, as: owner, with: 1 - source)
            return isKept ? nil : owner.entry
        }
    }

    private func copy(from source: Int) -> ScanDiskFATCopy {
        let (kept, dropped, discarded) = changes(from: source)
        return ScanDiskFATCopy(source: source, keptBadMarks: kept, droppedBadMarks: dropped,
                               discardedClusters: discarded, entriesOfOtherFAT: entriesLost(with: source))
    }

    /// What replacing the other copy does to single clusters.
    private func changes(
        from source: Int
    ) -> (keptBadMarks: [Int], droppedBadMarks: [Int], discardedClusters: [Int]) {
        let (table, other) = (Fat12Table(geometry, copy: source), Fat12Table(geometry, copy: 1 - source))
        var kept: [Int] = []
        var dropped: [Int] = []
        var discarded: [Int] = []
        for cluster in geometry.clusters {
            let (entry, lost) = (table.entry(cluster, in: bytes), other.entry(cluster, in: bytes))
            let isUsed = entry != Fat12Table.free && entry != Fat12Table.bad
            if lost == Fat12Table.bad {
                if entry == Fat12Table.free { kept.append(cluster) } else if isUsed { dropped.append(cluster) }
            } else if lost != Fat12Table.free, !isUsed {
                discarded.append(cluster)
            }
        }
        return (kept, dropped, discarded)
    }

    // MARK: Question

    private func question() -> ScanDiskFATQuestion {
        ScanDiskFATQuestion(
            copies: views.enumerated().map { .init(number: $0.offset, findings: $0.element.analysis.findings) },
            differences: differences(), everyFileIntactWithBoth: everyFileIsIntact()
        )
    }

    /// Entries are matched by path, since the clusters of a directory, and with
    /// them the slots, may differ.
    private func differences() -> [ScanDiskFATQuestion.Difference] {
        var others: [[String]: [ScanDiskOwner]] = [:]
        for owner in views[1].analysis.owners.reversed() { others[owner.entry.components, default: []].append(owner) }
        var result: [ScanDiskFATQuestion.Difference] = []
        for owner in views[0].analysis.owners {
            let other = others[owner.entry.components]?.popLast()
            if let other, other.isDirectory == owner.isDirectory, other.clusters == owner.clusters,
               Self.hasSameEnd(owner.end, other.end), sharedPartIsTheSame(owner, other) { continue }
            result.append(.init(owners: [owner, other]))
        }
        let unmatched = Set(others.values.joined().map(\.entry.slotOffset))
        for owner in views[1].analysis.owners where unmatched.contains(owner.entry.slotOffset) {
            result.append(.init(owners: [nil, owner]))
        }
        return result
    }

    private static func hasSameEnd(_ one: ScanDiskChainEnd, _ other: ScanDiskChainEnd) -> Bool {
        // The slot of the other owner may differ for the reason above.
        if case .joinsOwned(let cluster, _) = one, case .joinsOwned(let same, _) = other { return cluster == same }
        return one == other
    }

    /// An owner that joins another one does not list the clusters from there on.
    private func sharedPartIsTheSame(_ first: ScanDiskOwner, _ second: ScanDiskOwner) -> Bool {
        guard case .joinsOwned(let cluster, _) = first.end else { return true }
        return path(from: cluster, with: 0, limit: geometry.clusters.count)
            == path(from: cluster, with: 1, limit: geometry.clusters.count)
    }

    /// Whether the chain has a different cluster for every part of the file.
    private func holdsItsSize(_ file: ScanDiskOwner, with copy: Int) -> Bool {
        let size = raw(file.entry).uint32(at: 28)
        let count = (size + geometry.clusterSize - 1) / geometry.clusterSize
        guard count <= geometry.clusters.count else { return false }
        return Set(path(from: raw(file.entry).uint16(at: 26), with: copy, limit: count)).count == count
    }

    /// Whether a file has the same readable contents with both copies.
    private func readsTheSame(
        _ file: ScanDiskOwner, with copy: Int, as other: ScanDiskOwner, with otherCopy: Int
    ) -> Bool {
        let (slot, otherSlot) = (raw(file.entry), raw(other.entry))
        let size = slot.uint32(at: 28)
        guard size == otherSlot.uint32(at: 28) else { return false }
        let limit = min((size + geometry.clusterSize - 1) / geometry.clusterSize, geometry.clusters.count)
        let one = path(from: slot.uint16(at: 26), with: copy, limit: limit)
        let two = path(from: otherSlot.uint16(at: 26), with: otherCopy, limit: limit)
        return one.count == two.count && zip(one, two).enumerated().allSatisfy { position, pair in
            let length = min(geometry.clusterSize, size - position * geometry.clusterSize)
            return pair.0 == pair.1
                || bytes[geometry.byteRange(ofCluster: pair.0)].prefix(length)
                == bytes[geometry.byteRange(ofCluster: pair.1)].prefix(length)
        }
    }

    /// The whole chain, including what the owner shares with another one.
    private func path(of owner: ScanDiskOwner, with copy: Int) -> [Int] {
        path(from: raw(owner.entry).uint16(at: 26), with: copy, limit: geometry.clusters.count)
    }

    /// Clusters a FAT copy links from `first` on, up to a break or `limit`. A loop
    /// repeats.
    private func path(from first: Int, with copy: Int, limit: Int) -> [Int] {
        let table = views[copy].table
        var path: [Int] = []
        var cluster = first
        while path.count < limit, ScanDiskClusterOwners.fault(of: cluster, in: table, geometry) == nil {
            path.append(cluster)
            cluster = table[cluster]
        }
        return path
    }

    private func everyFileIsIntact() -> Bool {
        let (one, other) = (views[0], views[1])
        guard one.trust.ownershipIsCertain, other.trust.ownershipIsCertain,
              one.trust.damagedSlots.isEmpty, other.trust.damagedSlots.isEmpty,
              one.analysis.owners.count == other.analysis.owners.count else { return false }
        return zip(one.analysis.owners, other.analysis.owners).allSatisfy { first, second in
            guard first.entry.components == second.entry.components,
                  raw(first.entry) == raw(second.entry) else { return false }
            return first.isDirectory || readsTheSame(first, with: 0, as: second, with: 1)
        }
    }

    private func raw(_ entry: ScanDiskEntry) -> [UInt8] { Fat12DirectorySlot(bytes, at: entry.slotOffset).raw }
}
