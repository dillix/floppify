/// Turns relocations into moves with ordered phases, and keeps track of where
/// everything is.
///
/// The order of the phases makes an ordinary move safe at any point: nothing leads
/// to the destination before its contents and its link are complete, and nothing
/// leads to the source any more when it is freed. One FAT copy is finished before
/// the other is touched, because an entry can cross a sector boundary, and the same
/// half-written entry in both copies cannot be repaired.
struct DefragMoveBuilder {
    let map: Fat12ClusterMap
    let layout: DefragLayout
    private let geometry: Fat12Geometry
    /// The end-of-chain value of every owner; there are eight, and all are kept.
    private let endMarks: [Int]
    /// The current chain of every owner.
    private(set) var chains: [[Int]]
    /// By cluster number; nil if the cluster is free or fixed.
    private var occupants: [(owner: Int, position: Int)?]
    /// By cluster number.
    private(set) var isFree: [Bool]
    private(set) var moves: [DefragMove] = []

    init(_ bytes: [UInt8], _ map: Fat12ClusterMap, _ layout: DefragLayout, _ geometry: Fat12Geometry) {
        self.map = map
        self.layout = layout
        self.geometry = geometry
        let table = Fat12Table(geometry)
        chains = map.owners.map(\.clusters)
        endMarks = chains.map { $0.last.map { table.entry($0, in: bytes) } ?? Fat12Table.endOfChain }
        // Indices 0 and 1 are the reserved entries.
        isFree = [false, false] + map.clusters.map { map[$0] == .free }
        occupants = [nil, nil] + map.clusters.map {
            if case .used(let owner, let position, nil) = map[$0] { (owner, position) } else { nil }
        }
    }

    func occupant(of cluster: Int) -> (owner: Int, position: Int)? { occupants[cluster] }

    /// The FAT entry of a cluster of a chain.
    private func link(_ owner: Int, _ position: Int) -> Int {
        position + 1 < chains[owner].count ? chains[owner][position + 1] : endMarks[owner]
    }

    // MARK: Ordinary moves

    /// Moves `count` clusters, consecutive in the chain and on the disk, to free
    /// consecutive ones.
    mutating func relocate(_ kind: DefragMoveKind, _ owner: Int, _ position: Int, count: Int, to first: Int) {
        let start = chains[owner][position]
        let (source, destination) = (start ..< start + count, first ..< first + count)
        let copies = 0 ..< geometry.fatCount
        let isDirectoryStart = position == 0 && map.owners[owner].isDirectory

        let links = destination.map { cluster in
            DefragChange.fatEntry(cluster: cluster, from: Fat12Table.free, to: cluster + 1 < destination.upperBound
                ? cluster + 1 : link(owner, position + count - 1))
        }
        let releases = source.map { cluster in
            DefragChange.fatEntry(cluster: cluster, from: link(owner, position + cluster - start), to: Fat12Table.free)
        }
        var phases = [DefragPhase(kind: .data, dataTarget: destination, changes: isDirectoryStart
            ? [.dot(.current, owner: owner, slot: geometry.byteRange(ofCluster: first).lowerBound, from: start, to: first)]
            : [])]
        phases += copies.map { DefragPhase(kind: .link(fatCopy: $0), dataTarget: nil, changes: links) }
        if position > 0 {
            let change = DefragChange.fatEntry(cluster: chains[owner][position - 1], from: start, to: first)
            phases += copies.map { DefragPhase(kind: .switchChain(fatCopy: $0), dataTarget: nil, changes: [change]) }
        } else {
            phases.append(DefragPhase(kind: .switchEntry, dataTarget: nil, changes: [
                .firstCluster(owner: owner, slot: layout.entrySlot(of: owner, in: chains), from: start, to: first),
            ]))
        }
        if isDirectoryStart, !layout.subdirectories[owner].isEmpty {
            phases.append(DefragPhase(kind: .updateParents, dataTarget: nil, changes: layout.subdirectories[owner].map {
                .dot(.parent, owner: $0, slot: layout.slot(of: .parent, in: $0, chains), from: start, to: first)
            }))
        }
        phases += copies.map { DefragPhase(kind: .release(fatCopy: $0), dataTarget: nil, changes: releases) }
        moves.append(DefragMove(
            kind: kind, owner: owner, position: position, source: source, destination: destination,
            originalClusters: Array(map.owners[owner].clusters[position ..< position + count]), phases: phases
        ))

        for index in 0 ..< count {
            chains[owner][position + index] = first + index
            occupants[first + index] = (owner, position + index)
            occupants[start + index] = nil
            isFree[first + index] = false
            isFree[start + index] = true
        }
    }

    // MARK: Swaps

    /// Exchanges a cluster with the one in `destination`, which belongs to `other`.
    ///
    /// A swap renames two clusters. So every field is read from the tree as it is
    /// afterwards, which covers neighbours in one chain and a directory that changes
    /// places with its own parent or child.
    mutating func exchange(_ owner: Int, _ position: Int, with other: (owner: Int, position: Int)) {
        let (source, destination) = (chains[owner][position], chains[other.owner][other.position])
        let old = chains
        var affected: Set = [source, destination]
        for (owner, position) in [(owner, position), other] where position > 0 { affected.insert(old[owner][position - 1]) }
        let before = affected.sorted().map { ($0, link(at: $0)) }

        chains[owner][position] = destination
        chains[other.owner][other.position] = source
        occupants[destination] = (owner, position)
        occupants[source] = other

        let links = before.compactMap { cluster, value -> DefragChange? in
            let new = link(at: cluster)
            return new == value ? nil : .fatEntry(cluster: cluster, from: value, to: new)
        }
        var entries: [(slot: Int, change: DefragChange)] = []
        var parents: [(slot: Int, change: DefragChange)] = []
        for (owner, position, from, to) in [
            (owner, position, source, destination), (other.owner, other.position, destination, source),
        ] where position == 0 {
            let slot = layout.entrySlot(of: owner, in: chains)
            entries.append((slot, .firstCluster(owner: owner, slot: slot, from: from, to: to)))
            guard map.owners[owner].isDirectory else { continue }
            let dot = layout.slot(of: .current, in: owner, chains)
            parents.append((dot, .dot(.current, owner: owner, slot: dot, from: from, to: to)))
            for child in layout.subdirectories[owner] {
                let slot = layout.slot(of: .parent, in: child, chains)
                parents.append((slot, .dot(.parent, owner: child, slot: slot, from: from, to: to)))
            }
        }

        // Fields inside the two clusters are written together with the contents.
        func isInside(_ slot: Int, _ cluster: Int) -> Bool { geometry.byteRange(ofCluster: cluster).contains(slot) }
        var phases = [destination, source].map { cluster in
            DefragPhase(kind: .data, dataTarget: cluster ..< cluster + 1,
                        changes: (entries + parents).filter { isInside($0.slot, cluster) }.map(\.change))
        }
        // Two files of one cluster with the same end mark leave the FAT as it is.
        if !links.isEmpty {
            phases += (0 ..< geometry.fatCount).map { DefragPhase(kind: .exchange(fatCopy: $0), dataTarget: nil, changes: links) }
        }
        for (kind, changes) in [(DefragPhaseKind.switchEntry, entries), (.updateParents, parents)] {
            let outside = changes.filter { !isInside($0.slot, source) && !isInside($0.slot, destination) }
            if !outside.isEmpty { phases.append(DefragPhase(kind: kind, dataTarget: nil, changes: outside.map(\.change))) }
        }
        moves.append(DefragMove(
            kind: .swap(owner: other.owner, position: other.position,
                        originalCluster: map.owners[other.owner].clusters[other.position]),
            owner: owner, position: position, source: source ..< source + 1, destination: destination ..< destination + 1,
            originalClusters: [map.owners[owner].clusters[position]], phases: phases
        ))
    }

    /// The FAT entry of a movable cluster in use.
    private func link(at cluster: Int) -> Int {
        occupants[cluster].map { link($0.owner, $0.position) } ?? Fat12Table.free
    }
}
