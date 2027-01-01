import Foundation

/// Checks what a plan leads to. Knows the original and the result, not the moves: it
/// rebuilds from the original what the result must be. What may move and where it
/// belongs comes from the same map and layout as in the planner.
struct DefragVerifier {
    private let geometry: Fat12Geometry
    private let before: [UInt8]
    private let after: [UInt8]
    private let map: Fat12ClusterMap
    private let layout: DefragLayout

    /// Returns the check of the result. `report` is the one of `before`.
    static func verify(
        _ after: [UInt8], against before: [UInt8], _ report: ScanDiskReport
    ) throws(DefragFault) -> ScanDiskReport {
        guard case .checked(let result) = ScanDiskChecker.check(Data(after)),
              after.count == before.count, result.geometry == report.geometry else { throw .unreadable }
        let errors = result.findings.filter { $0.severity == .error }
        guard errors.isEmpty else { throw .damaged(errors) }
        // Both trees are read in the same order.
        let known = report.findings.filter { $0.severity == .notice }.map(\.withoutSlot)
        for (index, notice) in result.findings.enumerated() where !known.indices.contains(index) || notice.withoutSlot != known[index] {
            throw .newNotice(notice)
        }

        let map = Fat12ClusterMap(before, report.geometry, report.analyses[0])
        let verifier = DefragVerifier(geometry: report.geometry, before: before, after: after, map: map,
                                      layout: DefragLayout(map, report.geometry))
        try verifier.checkOwners(result.analyses[0].owners)
        try verifier.checkContents()
        return result
    }

    /// Checks a move against the FAT copies it is about to change.
    static func verify(_ move: DefragMove, on bytes: [UInt8], _ geometry: Fat12Geometry) throws(DefragFault) {
        let tables = (0 ..< geometry.fatCount).map { Fat12Table(geometry, copy: $0) }
        if move.kind.isSwap {
            for cluster in geometry.clusters where tables.contains(where: { $0.entry(cluster, in: bytes) == Fat12Table.free }) {
                throw .needlessSwap(freeCluster: cluster)
            }
        } else {
            for cluster in move.destination where !geometry.clusters.contains(cluster)
                || tables.contains(where: { $0.entry(cluster, in: bytes) != Fat12Table.free }) {
                throw .destinationInUse(cluster: cluster)
            }
        }
    }

    private func checkOwners(_ owners: [ScanDiskOwner]) throws(DefragFault) {
        for (index, old) in map.owners.enumerated() {
            guard owners.indices.contains(index), owners[index].entry.components == old.entry.components,
                  owners[index].isDirectory == old.isDirectory else { throw .entryChanged(old.entry) }
            let clusters = owners[index].clusters
            guard old.unmovable == nil || clusters == old.clusters else { throw .unmovableMoved(old.entry) }
            guard clusters == layout.targets[index] else { throw .misplaced(old.entry) }
        }
        if owners.count > map.owners.count { throw .entryChanged(owners[map.owners.count].entry) }
    }

    /// Everything but the contents of free clusters is determined.
    private func checkContents() throws(DefragFault) {
        let size = Fat12Geometry.bytesPerSector
        let (expected, actual) = (Data(expectedImage()), Data(after))
        var isFree = [Bool](repeating: false, count: after.count / size)
        let used = Set(layout.targets.joined())
        for cluster in geometry.clusters where map[cluster] != .bad && !used.contains(cluster) {
            let range = geometry.byteRange(ofCluster: cluster)
            for sector in range.lowerBound / size ..< range.upperBound / size { isFree[sector] = true }
        }
        for sector in isFree.indices where !isFree[sector] {
            let range = sector * size ..< (sector + 1) * size
            guard expected.subdata(in: range) == actual.subdata(in: range) else { throw .unexpectedContents(lba: sector) }
        }
    }

    /// The original with every cluster in its place and every reference adjusted.
    private func expectedImage() -> [UInt8] {
        var bytes = before
        let table = Fat12Table(geometry)
        let movable = map.owners.indices.filter { map.owners[$0].unmovable == nil }
        for cluster in movable.flatMap({ map.owners[$0].clusters }) {
            Fat12Table.setEntry(cluster, to: Fat12Table.free, in: &bytes, geometry)
        }
        for index in movable {
            let (old, new) = (map.owners[index].clusters, layout.targets[index])
            for position in old.indices {
                bytes.replaceSubrange(geometry.byteRange(ofCluster: new[position]),
                                      with: before[geometry.byteRange(ofCluster: old[position])])
                let link = position + 1 < new.count ? new[position + 1] : table.entry(old[position], in: before)
                Fat12Table.setEntry(new[position], to: link, in: &bytes, geometry)
            }
        }
        let chains = layout.targets
        for (index, chain) in chains.enumerated() {
            guard let first = chain.first, first != map.owners[index].clusters[0] else { continue }
            let value = UInt16(truncatingIfNeeded: first)
            bytes.setUInt16(value, at: layout.entrySlot(of: index, in: chains) + 26)
            guard map.owners[index].isDirectory else { continue }
            bytes.setUInt16(value, at: layout.slot(of: .current, in: index, chains) + 26)
            for child in layout.subdirectories[index] {
                bytes.setUInt16(value, at: layout.slot(of: .parent, in: child, chains) + 26)
            }
        }
        return bytes
    }
}

private extension ScanDiskFinding {
    /// For comparing notices: the slot of an entry changes when its directory moves.
    var withoutSlot: ScanDiskFinding {
        func plain(_ entry: ScanDiskEntry) -> ScanDiskEntry {
            ScanDiskEntry(directory: entry.directory, name: entry.name, slotOffset: 0)
        }
        return switch self {
        case .invalidName(let entry, let name): .invalidName(entry: plain(entry), rawName: name)
        case .reservedAttributes(let entry, let value): .reservedAttributes(entry: plain(entry), attributes: value)
        case .directoryWithSize(let entry, let size): .directoryWithSize(entry: plain(entry), size: size)
        case .invalidDate(let entry, let created, let modified):
            .invalidDate(entry: plain(entry), created: created, modified: modified)
        default: self
        }
    }
}
