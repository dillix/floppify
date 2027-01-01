/// Where every cluster belongs, and how the directory tree refers to clusters.
///
/// Movable directories in tree order, then movable files in tree order, fill the
/// places from the start of the data area. Fixed clusters are left out, so whatever
/// reaches one continues behind it, and all free space ends up at the end.
struct DefragLayout {
    /// The place of a directory entry.
    private enum Home {
        /// In the root directory.
        case root(slot: Int)
        /// In a cluster that may move.
        case directory(owner: Int, position: Int, offset: Int)
    }

    /// The wanted chain of every owner. Unmovable owners keep theirs.
    let targets: [[Int]]
    /// Movable owners in the order of their places.
    let order: [Int]
    /// The directories directly below each owner.
    let subdirectories: [[Int]]
    private let homes: [Home]
    private let geometry: Fat12Geometry

    init(_ map: Fat12ClusterMap, _ geometry: Fat12Geometry) {
        self.geometry = geometry
        let movable = map.owners.indices.filter { map.owners[$0].unmovable == nil }
        order = movable.filter { map.owners[$0].isDirectory } + movable.filter { !map.owners[$0].isDirectory }
        var targets = map.owners.map(\.clusters)
        var places = map.clusters.lazy.filter { !map[$0].isFixed }.makeIterator()
        for owner in order {
            targets[owner] = targets[owner].compactMap { _ in places.next() }
        }
        self.targets = targets

        let dataStart = geometry.dataStart * Fat12Geometry.bytesPerSector
        homes = map.owners.map { owner in
            let slot = owner.entry.slotOffset
            guard slot >= dataStart,
                  case .used(let parent, let position, _) = map[(slot - dataStart) / geometry.clusterSize + 2]
            else { return .root(slot: slot) }
            return .directory(owner: parent, position: position, offset: (slot - dataStart) % geometry.clusterSize)
        }
        var subdirectories = [[Int]](repeating: [], count: map.owners.count)
        for index in map.owners.indices where map.owners[index].isDirectory {
            if case .directory(let parent, _, _) = homes[index] { subdirectories[parent].append(index) }
        }
        self.subdirectories = subdirectories
    }

    /// Byte offset of the entry of `owner` while the owners have these chains.
    func entrySlot(of owner: Int, in chains: [[Int]]) -> Int {
        switch homes[owner] {
        case .root(let slot): slot
        case .directory(let parent, let position, let offset):
            geometry.byteRange(ofCluster: chains[parent][position]).lowerBound + offset
        }
    }

    /// Byte offset of the `.` or `..` of a directory while the owners have these
    /// chains.
    func slot(of dot: ScanDiskDot, in directory: Int, _ chains: [[Int]]) -> Int {
        geometry.byteRange(ofCluster: chains[directory][0]).lowerBound
            + (dot == .current ? 0 : Fat12Geometry.directoryEntrySize)
    }

    /// Whether anything but fixed clusters lies between the parts of a chain, or
    /// they are out of order.
    static func isFragmented(_ chain: [Int], in map: Fat12ClusterMap) -> Bool {
        zip(chain, chain.dropFirst()).contains { cluster, next in
            next <= cluster || !(cluster + 1 ..< next).allSatisfy { map[$0].isFixed }
        }
    }
}
