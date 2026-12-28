/// Evaluates the directory tree of a volume with one FAT copy.
///
/// Separate from `Fat12DirectoryReader`, whose results decide whether a volume
/// may be written to: this one also needs the second FAT copy, all owners of a
/// cluster and the dot entries. The decoding of slots, long names and FAT entries
/// is shared.
///
/// Directories are traced and read before any file is traced, so a file that
/// shares clusters with a directory cannot keep it from being read. The walk uses
/// its own stack instead of recursion.
struct ScanDiskTreeWalker {
    private struct Node {
        let name: String
        /// Names of the directories above, shared by all entries of a directory.
        let directory: [String]
        /// Nil in the root.
        let parent: Int?
        let depth: Int
        let slotOffset: Int
        let isDirectory: Bool
        let firstCluster: Int
        let size: Int
        /// For a directory being read: `directory` for its own entries.
        var contents: [String] = []
        var children: [Int] = []
        /// Index in `owners.chains`, once traced.
        var chain = -1
    }

    private let bytes: [UInt8]
    private let geometry: Fat12Geometry
    private let table: [Int]
    private var owners: ScanDiskClusterOwners
    private var nodes: [Node] = []
    private var rootChildren: [Int] = []
    private var findings: [ScanDiskFinding] = []
    private var gaps: [ScanDiskOwnershipGap] = []
    /// Damaged slots that name a cluster but are not followed.
    private var unfollowed: [(entry: ScanDiskEntry, cluster: Int)] = []

    static func analyze(_ bytes: [UInt8], _ geometry: Fat12Geometry, copies: [Int]) -> ScanDiskAnalysis {
        var walker = ScanDiskTreeWalker(bytes, geometry, copy: copies[0])
        return walker.run(copies)
    }

    private init(_ bytes: [UInt8], _ geometry: Fat12Geometry, copy: Int) {
        self.bytes = bytes
        self.geometry = geometry
        let fat = Fat12Table(geometry, copy: copy)
        table = (0 ..< geometry.clusters.upperBound).map { fat.entry($0, in: bytes) }
        owners = ScanDiskClusterOwners(table, geometry)
    }

    private mutating func run(_ copies: [Int]) -> ScanDiskAnalysis {
        readDirectories()
        let order = treeOrder()
        for node in order where !nodes[node].isDirectory {
            nodes[node].chain = owners.trace(from: nodes[node].firstCluster, mayBeEmpty: true)
        }

        var nodeOfChain = [Int](repeating: 0, count: owners.chains.count)
        for node in order { nodeOfChain[nodes[node].chain] = node }
        for node in order { reportChain(of: node) }
        reportCrossLinks(order)
        // They matter only if they are the last trace of a chain without owner.
        for (entry, cluster) in unfollowed
        where ScanDiskClusterOwners.fault(of: cluster, in: table, geometry) == nil && !owners.isClaimed(cluster) {
            gaps.append(ScanDiskOwnershipGap(entry: entry, reason: .invalidEntry))
        }
        let lost = ScanDiskLostChains.find(in: table, geometry, owners) { entry(nodeOfChain[$0]) }
        // Below an unread directory anything may be owned, so nothing is
        // certainly lost.
        findings += lost.map { gaps.isEmpty ? .lostChain($0) : .unattributedChain($0) }

        return ScanDiskAnalysis(
            fatCopies: copies, findings: findings,
            owners: order.map { node in
                let chain = owners.chains[nodes[node].chain]
                let end: ScanDiskChainEnd = switch chain.end {
                case .endOfChain: .endOfChain
                case .invalidLink(let target, let fault): .invalidLink(target: target, fault: fault)
                case .loop(let target): .loop(to: target)
                case .joins(let cluster, let other): .joinsOwned(cluster: cluster, owner: entry(nodeOfChain[other]))
                }
                return ScanDiskOwner(entry: entry(node), isDirectory: nodes[node].isDirectory,
                                     clusters: chain.clusters, end: end)
            },
            ownershipGaps: gaps
        )
    }

    // MARK: Tree

    private func entry(_ node: Int) -> ScanDiskEntry {
        ScanDiskEntry(directory: nodes[node].directory, name: nodes[node].name, slotOffset: nodes[node].slotOffset)
    }

    /// An entry that does not become part of the tree.
    private func entry(_ slot: Fat12DirectorySlot, in directory: Int?) -> ScanDiskEntry {
        ScanDiskEntry(directory: directory.map { nodes[$0].contents } ?? [], name: slot.shortName,
                      slotOffset: slot.offset)
    }

    /// Every directory before its contents, entries as stored.
    private func treeOrder() -> [Int] {
        var order: [Int] = []
        var pending = Array(rootChildren.reversed())
        while let node = pending.popLast() {
            order.append(node)
            pending += nodes[node].children.reversed()
        }
        return order
    }

    private mutating func readDirectories() {
        _ = read(slots: geometry.rootSlotOffsets, of: nil)
        var pending = Array(rootChildren.reversed())
        while let node = pending.popLast() {
            guard nodes[node].isDirectory else { continue }
            visit(node)
            pending += nodes[node].children.reversed()
        }
    }

    private mutating func visit(_ node: Int) {
        nodes[node].chain = owners.trace(from: nodes[node].firstCluster, mayBeEmpty: false)
        let chain = owners.chains[nodes[node].chain]
        if nodes[node].depth >= Fat12DirectoryReader.maxDepth {
            findings.append(.directoryTooDeep(entry: entry(node)))
            addGap(node, .tooDeep)
            return
        }
        let slots = chain.clusters.flatMap { cluster in
            let range = geometry.byteRange(ofCluster: cluster)
            return stride(from: range.lowerBound, to: range.upperBound, by: Fat12Geometry.directoryEntrySize)
        }
        if !slots.isEmpty {
            // Without either entry this may be the data of a file.
            guard slots.prefix(2).contains(where: { Fat12DirectorySlot(bytes, at: $0).isDotEntry }) else {
                findings += [.dotMissing(directory: entry(node), dot: .current),
                             .dotMissing(directory: entry(node), dot: .parent)]
                addGap(node, .noDotEntries)
                return
            }
            nodes[node].contents = nodes[node].directory + [nodes[node].name]
            // Behind the end marker a broken chain hides nothing.
            if read(slots: slots, of: node) { return }
        }
        switch chain.end {
        case .endOfChain: break
        case .invalidLink, .loop: addGap(node, .damagedChain)
        // Even if the other directory has been read as a whole: two entries for one
        // directory mean that one of them should lead to another, unknown one.
        case .joins: addGap(node, .crossLinked)
        }
    }

    private mutating func addGap(_ node: Int, _ reason: ScanDiskOwnershipGap.Reason) {
        gaps.append(ScanDiskOwnershipGap(entry: entry(node), reason: reason))
    }

    // MARK: Slots

    /// Reads the entries of `directory`, nil for the root. Returns whether an end
    /// marker was reached.
    private mutating func read(slots: [Int], of directory: Int?) -> Bool {
        var longName = LongNameAssembler()
        /// Long name slots directly before the current one.
        var run: [Int] = []
        var dots: [ScanDiskDot] = []
        var reachedEnd = false
        for (index, offset) in slots.enumerated() {
            let slot = Fat12DirectorySlot(bytes, at: offset)
            if !slot.isFree, slot.isLongName {
                longName.add(slot)
                run.append(offset)
                continue
            }
            let isEntry = !slot.isFree && !slot.isLabelDirectory && !slot.isVolumeLabel && !slot.isDotEntry
            let pending = longName.offsets
            let name = isEntry ? longName.take(for: slot) : nil
            longName.discard()
            // A complete set ends with sequence number 1.
            let isMismatch = isEntry && name == nil && pending.last.map {
                bytes[$0] & 0x1F == 1 && bytes[$0 + 13] != LongNameAssembler.checksum(of: slot.nameBytes)
            } == true
            let orphans = Array(run.dropLast(name != nil || isMismatch ? pending.count : 0))
            reportOrphans(orphans, in: directory)
            run = []

            if slot.isEnd {
                reachedEnd = true
                break
            } else if slot.isDeleted {
                continue
            } else if slot.isDotEntry, !slot.isLabelDirectory, !slot.isVolumeLabel {
                dots.append(readDot(slot, index: index, of: directory))
            } else if !isEntry {
                readLabel(slot, in: directory)
            } else {
                add(slot, longName: name?.name, mismatch: isMismatch ? pending : [], to: directory)
            }
        }
        reportOrphans(run, in: directory)
        if let directory {
            for dot in [ScanDiskDot.current, .parent] where !dots.contains(dot) {
                findings.append(.dotMissing(directory: entry(directory), dot: dot))
            }
        }
        return reachedEnd
    }

    private mutating func reportOrphans(_ slots: [Int], in directory: Int?) {
        guard !slots.isEmpty else { return }
        findings.append(.orphanLongName(directory: directory.map(entry), slots: slots))
        for offset in slots {
            // The cluster field of a real long name entry is 0. Anything else may
            // be a file whose attributes were damaged.
            let slot = Fat12DirectorySlot(bytes, at: offset)
            if slot.firstCluster != 0 { unfollowed.append((entry(slot, in: directory), slot.firstCluster)) }
        }
    }

    private mutating func readDot(_ slot: Fat12DirectorySlot, index: Int, of directory: Int?) -> ScanDiskDot {
        let dot: ScanDiskDot = slot.raw[1] == 0x2E ? .parent : .current
        guard let directory, index == (dot == .current ? 0 : 1) else {
            findings.append(.dotMisplaced(directory: directory.map(entry), dot: dot, slot: slot.offset))
            // It may be an ordinary entry whose name was damaged.
            unfollowed.append((entry(slot, in: directory), slot.firstCluster))
            return dot
        }
        if !slot.attributes.contains(.directory) {
            findings.append(.dotNotDirectory(directory: entry(directory), dot: dot, slot: slot.offset))
        }
        let expected = switch dot {
        case .current: nodes[directory].firstCluster
        case .parent: nodes[directory].parent.map { nodes[$0].firstCluster } ?? 0
        }
        if slot.firstCluster != expected {
            findings.append(.dotWrongCluster(directory: entry(directory), dot: dot, slot: slot.offset,
                                             actual: slot.firstCluster, expected: expected))
        }
        return dot
    }

    /// A volume label, or an entry that is a label and a directory. Neither is
    /// followed: a label owns no data.
    private mutating func readLabel(_ slot: Fat12DirectorySlot, in directory: Int?) {
        let entry = entry(slot, in: directory)
        reportReservedAttributes(slot, entry)
        if slot.isLabelDirectory {
            findings.append(.labelDirectory(entry: entry, firstCluster: slot.firstCluster))
        } else if slot.firstCluster != 0 || slot.size != 0 {
            findings.append(.labelWithData(entry: entry, firstCluster: slot.firstCluster, size: slot.size))
        } else {
            return
        }
        if geometry.clusters.contains(slot.firstCluster) {
            gaps.append(ScanDiskOwnershipGap(entry: entry, reason: .invalidEntry))
        }
    }

    private mutating func add(_ slot: Fat12DirectorySlot, longName: String?, mismatch: [Int], to directory: Int?) {
        let node = nodes.count
        nodes.append(Node(
            name: longName ?? slot.shortName, directory: directory.map { nodes[$0].contents } ?? [], parent: directory, depth: directory.map { nodes[$0].depth + 1 } ?? 0,
            slotOffset: slot.offset, isDirectory: slot.attributes.contains(.directory),
            firstCluster: slot.firstCluster, size: slot.size
        ))
        if let directory { nodes[directory].children.append(node) } else { rootChildren.append(node) }

        if !mismatch.isEmpty { findings.append(.longNameChecksumMismatch(entry: entry(node), slots: mismatch)) }
        if !ScanDiskNameRule.isValid(slot.nameBytes) {
            findings.append(.invalidName(entry: entry(node), rawName: slot.nameBytes))
        }
        if slot.raw[11] & 0xC0 != 0 { reportReservedAttributes(slot, entry(node)) }
        if nodes[node].isDirectory, slot.size != 0 {
            findings.append(.directoryWithSize(entry: entry(node), size: slot.size))
        }
        let created = slot.created.flatMap { $0.isValid ? nil : $0 }
        let modified = slot.modified.flatMap { $0.isValid ? nil : $0 }
        if created != nil || modified != nil {
            findings.append(.invalidDate(entry: entry(node), created: created, modified: modified))
        }
    }

    private mutating func reportReservedAttributes(_ slot: Fat12DirectorySlot, _ entry: ScanDiskEntry) {
        if slot.raw[11] & 0xC0 != 0 {
            findings.append(.reservedAttributes(entry: entry, attributes: slot.raw[11]))
        }
    }

    // MARK: Chains

    /// Damage of the chain itself. A chain that joins another one does not repeat
    /// the damage found there.
    private mutating func reportChain(of node: Int) {
        let chain = owners.chains[nodes[node].chain]
        switch chain.end {
        case .invalidLink(let target, let fault):
            findings.append(.invalidLink(entry: entry(node), from: chain.clusters.last, target: target, fault: fault))
        case .loop(let target):
            findings.append(.chainLoop(entry: entry(node), from: chain.clusters.last ?? target, to: target))
        case .endOfChain, .joins: break
        }
        guard !nodes[node].isDirectory, let length = chain.length else { return }
        let size = nodes[node].size
        let needed = (size + geometry.clusterSize - 1) / geometry.clusterSize
        if length > needed {
            findings.append(.chainTooLong(entry: entry(node), size: size, neededClusters: needed, actualClusters: length))
        } else if length < needed {
            findings.append(.chainTooShort(entry: entry(node), size: size, neededClusters: needed, actualClusters: length))
        }
    }

    private mutating func reportCrossLinks(_ order: [Int]) {
        var groups: [Int: [Int]] = [:]
        for node in order { groups[owners.chains[nodes[node].chain].group, default: []].append(node) }
        var links: [(owners: [ScanDiskSharedOwner], clusters: [Int])] = []
        var uncertain: [Int] = []
        for members in groups.values where members.count > 1 {
            var shared: [ScanDiskSharedOwner] = []
            var clusters: [Int] = []
            for node in members {
                guard let sharing = owners.sharing(of: nodes[node].chain) else { continue }
                shared.append(ScanDiskSharedOwner(
                    entry: entry(node), isDirectory: nodes[node].isDirectory, firstSharedCluster: sharing.first
                ))
                clusters += sharing.own
            }
            links.append((shared, clusters.sorted()))
            // A file may have overwritten the entries of a directory.
            if members.contains(where: { !nodes[$0].isDirectory }) {
                uncertain += members.filter { nodes[$0].isDirectory }
            }
        }
        // Groups share no clusters, so this order is unambiguous.
        links.sort { $0.clusters[0] < $1.clusters[0] }
        findings += links.map { .crossLink(owners: $0.owners, clusters: $0.clusters) }
        let known = Set(gaps.map(\.entry.slotOffset))
        for node in uncertain.sorted() where !known.contains(nodes[node].slotOffset) { addGap(node, .crossLinked) }
    }
}
