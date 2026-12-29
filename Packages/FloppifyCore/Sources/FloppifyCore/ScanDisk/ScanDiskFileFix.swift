/// Gives every damaged file a chain of its own that ends properly and fits its
/// size.
///
/// A file's path are its clusters up to the end, a break or a repetition. It needs
/// as much of the path as its size takes, or all of it where nothing may be cut.
/// Of files that share clusters, the first keeps them and the others get copies.
struct ScanDiskFileFix {
    private struct File {
        let owner: ScanDiskOwner
        let firstCluster: Int
        let size: Int
        /// How much of the path the file needs.
        var needed = 0
        /// Where the part it does not need begins; nil if it needs all.
        var excess: Int?
        var copyCount = 0

        var slot: Int { owner.entry.slotOffset }
    }

    private let geometry: Fat12Geometry
    private let trust: ScanDiskTrust
    private let choice: ScanDiskFixChoices.LongChains
    private let freesExcess: Bool
    private let table: [Int]
    private var files: [File] = []
    /// By cluster: the index of the file that keeps it.
    private var keeper: [Int?]
    /// By cluster: whether a lost chain leads there. It may be the rest of that
    /// chain as well as of a file.
    private var isLeftToLostChain: [Bool]
    /// By cluster: the file whose path was last seen to contain it.
    private var lastVisit: [Int]
    /// Negative numbers are for paths looked at before `files` is complete.
    private var lastProbe = -1

    /// `freesExcess` is false if clusters behind the end of a file may belong to
    /// something else; they are cut off then, but stay in use. Without
    /// `repairsCrossLinks`, files that share clusters stay as they are.
    static func actions(
        _ bytes: [UInt8], _ geometry: Fat12Geometry, _ analysis: ScanDiskAnalysis, _ trust: ScanDiskTrust,
        choice: ScanDiskFixChoices.LongChains, freesExcess: Bool, repairsCrossLinks: Bool, doubtful: Set<Int>
    ) -> [ScanDiskAction] {
        var fix = ScanDiskFileFix(bytes, geometry, trust, choice, freesExcess)
        fix.collect(bytes, analysis, repairsCrossLinks: repairsCrossLinks)
        guard !fix.files.isEmpty else { return [] }
        fix.assignClusters()
        let forbidden = analysis.freeTargets(ofOwnersExcept: Set(fix.files.map(\.slot)))
        return fix.plan(ScanDiskFreeSpace(bytes, geometry, doubtful: doubtful, forbidden: forbidden))
    }

    private init(
        _ bytes: [UInt8], _ geometry: Fat12Geometry, _ trust: ScanDiskTrust, _ choice: ScanDiskFixChoices.LongChains,
        _ freesExcess: Bool
    ) {
        self.geometry = geometry
        self.trust = trust
        self.choice = choice
        self.freesExcess = freesExcess
        let fat = Fat12Table(geometry)
        table = (0 ..< geometry.clusters.upperBound).map { fat.entry($0, in: bytes) }
        keeper = Array(repeating: nil, count: table.count)
        isLeftToLostChain = Array(repeating: false, count: table.count)
        lastVisit = Array(repeating: -1, count: table.count)
    }

    /// Files with damage of their own in tree order, then those that share
    /// clusters, group by group. Within a group the first file has precedence.
    private mutating func collect(_ bytes: [UInt8], _ analysis: ScanDiskAnalysis, repairsCrossLinks: Bool) {
        let owners = Dictionary(analysis.owners.map { ($0.entry.slotOffset, $0) }, uniquingKeysWith: { first, _ in first })
        func file(_ owner: ScanDiskOwner) -> File {
            let slot = Fat12DirectorySlot(bytes, at: owner.entry.slotOffset)
            return File(owner: owner, firstCluster: slot.firstCluster, size: slot.size)
        }
        for case .lostChain(let chain) in analysis.findings {
            guard case .joinsOwned(var cluster, _) = chain.end else { continue }
            while ScanDiskClusterOwners.fault(of: cluster, in: table, geometry) == nil, !isLeftToLostChain[cluster] {
                isLeftToLostChain[cluster] = true
                cluster = table[cluster]
            }
        }
        var shared: Set<Int> = []
        var groups: [[File]] = []
        for case .crossLink(let sharing, _) in analysis.findings {
            shared.formUnion(sharing.map(\.entry.slotOffset))
            let isProtected = sharing.map { trust.isProtected($0.entry) }
            // Two files that must keep their clusters cannot both do so.
            guard repairsCrossLinks, sharing.allSatisfy({ !$0.isDirectory && trust.mayRepairChain(slot: $0.entry.slotOffset) }),
                  isProtected.count(where: { $0 }) <= 1 else { continue }
            let members = sharing.compactMap { owners[$0.entry.slotOffset].map(file) }
            guard !members.contains(where: { isKeptLongByAName($0) }) else { continue }
            groups.append(zip(members, isProtected).filter(\.1).map(\.0) + zip(members, isProtected).filter { !$0.1 }.map(\.0))
        }
        files = analysis.owners.filter {
            let slot = $0.entry.slotOffset
            return !$0.isDirectory && trust.damagedSlots.contains(slot) && !shared.contains(slot)
                && trust.mayRepairChain(slot: slot)
        }.map(file) + groups.joined()
    }

    /// Whether cutting this file is put off because a damaged slot names a cluster
    /// of its path. With copies of its own the file would lose that sign, and the
    /// next run would cut it.
    private mutating func isKeptLongByAName(_ file: File) -> Bool {
        guard choice == .truncate, !trust.namedClusters.isEmpty, !trust.isProtected(file.owner.entry) else { return false }
        var length = 0
        var isNamed = false
        lastProbe -= 1
        walk(from: file.firstCluster, visit: lastProbe) { fix, cluster, _ in
            length += 1
            isNamed = isNamed || fix.trust.namedClusters.contains(cluster)
            return true
        }
        return isNamed && length > clusterCount(of: file.size)
    }

    /// Calls `body` for every cluster of a path, with its position. Stops early if
    /// `body` returns false. `visit` must be new for each call.
    private mutating func walk(from first: Int, visit: Int, _ body: (inout Self, Int, Int) -> Bool) {
        var cluster = first
        var position = 0
        while ScanDiskClusterOwners.fault(of: cluster, in: table, geometry) == nil, lastVisit[cluster] != visit {
            lastVisit[cluster] = visit
            guard body(&self, cluster, position) else { return }
            position += 1
            cluster = table[cluster]
        }
    }

    /// Decides how much every file needs and which file keeps a cluster.
    private mutating func assignClusters() {
        for index in files.indices {
            var length = 0
            var isNamed = false
            walk(from: files[index].firstCluster, visit: 2 * index) { fix, cluster, _ in
                length += 1
                isNamed = isNamed || fix.trust.namedClusters.contains(cluster)
                return true
            }
            // Cutting takes clusters away, so their owner must be beyond doubt.
            let mayCut = choice == .truncate && trust.ownershipIsCertain && !isNamed
                && !trust.isProtected(files[index].owner.entry)
            let needed = mayCut ? min(length, clusterCount(of: files[index].size)) : length
            files[index].needed = needed
            walk(from: files[index].firstCluster, visit: 2 * index + 1) { fix, cluster, position in
                guard position < needed else {
                    fix.files[index].excess = cluster
                    return false
                }
                if fix.keeper[cluster] == nil { fix.keeper[cluster] = index } else { fix.files[index].copyCount += 1 }
                return true
            }
        }
    }

    private func clusterCount(of size: Int) -> Int { (size + geometry.clusterSize - 1) / geometry.clusterSize }

    private mutating func plan(_ space: ScanDiskFreeSpace) -> [ScanDiskAction] {
        // What no file needs, listed for the first file that leads there.
        var isListed = [Bool](repeating: false, count: table.count)
        let excess = files.map { file -> [Int] in
            var clusters: [Int] = []
            var next = file.excess
            while let cluster = next, ScanDiskClusterOwners.fault(of: cluster, in: table, geometry) == nil, !isListed[cluster] {
                isListed[cluster] = true
                if keeper[cluster] == nil { clusters.append(cluster) }
                next = table[cluster]
            }
            return clusters
        }

        var space = space
        var actions: [ScanDiskAction] = []
        // Files that need no copies first: they can only give space back.
        for index in files.indices.filter({ files[$0].copyCount == 0 }) + files.indices.filter({ files[$0].copyCount > 0 }) {
            guard let repair = repair(index, excess: excess[index], &space) else { continue }
            space.release(repair.freedClusters)
            actions.append(.repairFile(repair))
        }
        return actions
    }

    /// Nil if the file is fine as it is.
    private mutating func repair(_ index: Int, excess: [Int], _ space: inout ScanDiskFreeSpace) -> ScanDiskFileRepair? {
        let file = files[index]
        let allocated = file.copyCount > 0 ? space.allocate(file.copyCount) : ([], [])
        var unused = (allocated?.clusters ?? [])[...]
        var chain: [Int] = []
        var copies: [ScanDiskFileRepair.Copy] = []
        var detached: [Int] = []
        var isCut = false
        walk(from: file.firstCluster, visit: 2 * files.count + index) { fix, cluster, position in
            guard position < file.needed else { return false }
            let isKept = fix.keeper[cluster] == index
            if isKept, !isCut {
                chain.append(cluster)
            } else if isKept {
                detached.append(cluster)
            } else if let copy = unused.popFirst() {
                chain.append(copy)
                copies.append(.init(from: cluster, to: copy))
            } else {
                // No room: the file ends before the first cluster it cannot have.
                isCut = true
            }
            return true
        }

        let capacity = chain.count * geometry.clusterSize
        let isTooLong = chain.count > clusterCount(of: file.size)
        let size = file.size > capacity || (choice == .adjustSize && isTooLong) ? capacity : file.size
        guard size != file.size || (chain.first ?? 0) != file.firstCluster || !isLinked(chain) else { return nil }
        let isFreed = freesExcess && !excess.contains { isLeftToLostChain[$0] }
        return ScanDiskFileRepair(
            before: file.owner, clustersAfter: chain, copies: copies, freedClusters: isFreed ? excess : [],
            detachedClusters: detached + (isFreed ? [] : excess), overwrittenClusters: allocated?.overwritten ?? [],
            sizeBefore: file.size, sizeAfter: size, ranOutOfSpace: isCut
        )
    }

    /// Whether the FAT already holds this chain.
    private func isLinked(_ chain: [Int]) -> Bool {
        zip(chain, chain.dropFirst()).allSatisfy { table[$0] == $1 }
            && chain.last.map { table[$0] >= Fat12Table.endOfChain } != false
    }
}
