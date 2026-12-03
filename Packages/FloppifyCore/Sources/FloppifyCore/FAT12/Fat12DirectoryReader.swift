/// Walks the directory tree of a volume that is fully present in `bytes`.
///
/// Every cluster can be claimed once. A walk stops at the first cluster already
/// claimed, so the total work is linear in the size of the volume and no loop,
/// in a chain or between directories, can make it run forever.
struct Fat12DirectoryReader {
    static let maxDepth = 64

    private struct Owner {
        let entry: Int
        let isDirectory: Bool
    }

    private let bytes: [UInt8]
    private let geometry: Fat12Geometry
    private let table: Fat12Table
    private var owners: [Int: Owner] = [:]
    private var entryCount = 0
    private(set) var problems: [Fat12Problem] = []

    init(bytes: [UInt8], geometry: Fat12Geometry) {
        self.bytes = bytes
        self.geometry = geometry
        table = Fat12Table(geometry)
    }

    mutating func readTree() -> [Fat12Entry] {
        read(slots: geometry.rootSlotOffsets, path: "", depth: 0)
    }

    private mutating func read(slots: [Int], path: String, depth: Int) -> [Fat12Entry] {
        var entries: [Fat12Entry] = []
        var longName = LongNameAssembler()
        for offset in slots {
            let slot = Fat12DirectorySlot(bytes, at: offset)
            if slot.isEnd { break }
            if slot.isDeleted {
                longName.discard()
            } else if slot.isLongName {
                longName.add(slot)
            } else if slot.isLabelDirectory {
                // Neither a label nor a directory that can be followed.
                longName.discard()
                problems.append(.invalidEntry(path: Self.join(path, slot.shortName)))
            } else if slot.isVolumeLabel {
                longName.discard()
                // A label owns no data; one that claims some may share it with a file.
                if slot.firstCluster != 0 || slot.size != 0 {
                    problems.append(.volumeLabelWithData(path: Self.join(path, slot.shortName)))
                }
            } else if slot.isDotEntry {
                longName.discard()
            } else {
                entries.append(entry(slot, longName: longName.take(for: slot), path: path, depth: depth))
            }
        }
        longName.discard()
        if longName.foundOrphans { problems.append(.orphanLongName(directory: path)) }
        return entries
    }

    private mutating func entry(
        _ slot: Fat12DirectorySlot, longName: (name: String, offsets: [Int])?, path: String, depth: Int
    ) -> Fat12Entry {
        let name = longName?.name ?? slot.shortName
        let fullPath = Self.join(path, name)
        let isDirectory = slot.attributes.contains(.directory)
        if [slot.modified, slot.created].contains(where: { $0?.isValid == false }) {
            problems.append(.invalidDate(path: fullPath))
        }

        let (clusters, complete) = chain(from: slot.firstCluster, path: fullPath, isDirectory: isDirectory)
        var children: [Fat12Entry] = []
        if isDirectory {
            if depth >= Self.maxDepth {
                problems.append(.directoryTooDeep(path: fullPath))
            } else {
                let size = Fat12Geometry.directoryEntrySize
                let offsets = clusters.flatMap { stride(from: geometry.byteRange(ofCluster: $0).lowerBound,
                                                        to: geometry.byteRange(ofCluster: $0).upperBound,
                                                        by: size) }
                children = read(slots: offsets, path: fullPath, depth: depth + 1)
            }
        } else if complete, clusters.count != (slot.size + geometry.clusterSize - 1) / geometry.clusterSize {
            problems.append(.sizeMismatch(path: fullPath))
        }

        return Fat12Entry(
            longName: longName?.name, shortName: slot.shortName, rawShortName: slot.nameBytes,
            attributes: slot.attributes, size: slot.size, modified: slot.modified, created: slot.created,
            firstCluster: slot.firstCluster, clusters: clusters, children: children,
            slotOffset: slot.offset, longNameOffsets: longName?.offsets ?? []
        )
    }

    private static func join(_ path: String, _ name: String) -> String {
        path.isEmpty ? name : "\(path)/\(name)"
    }

    /// `complete` is true if the chain ended properly. Clusters returned are all
    /// valid and belong to no earlier chain.
    private mutating func chain(
        from first: Int, path: String, isDirectory: Bool
    ) -> (clusters: [Int], complete: Bool) {
        entryCount += 1
        // An empty file has no chain; a directory always has one.
        if first == 0, !isDirectory { return ([], true) }
        var clusters: [Int] = []
        var cluster = first
        while true {
            guard geometry.clusters.contains(cluster) else {
                problems.append(.clusterOutOfRange(path: path))
                return (clusters, false)
            }
            if let owner = owners[cluster] {
                if owner.entry == entryCount {
                    problems.append(.chainLoop(path: path))
                } else if isDirectory, owner.isDirectory {
                    problems.append(.directoryLoop(path: path))
                } else {
                    problems.append(.crossLink(path: path))
                }
                return (clusters, false)
            }
            let next = table.entry(cluster, in: bytes)
            if next == Fat12Table.bad {
                problems.append(.badClusterInChain(path: path))
                return (clusters, false)
            }
            owners[cluster] = Owner(entry: entryCount, isDirectory: isDirectory)
            clusters.append(cluster)
            if next >= Fat12Table.endOfChain { return (clusters, true) }
            if next == Fat12Table.free {
                problems.append(.brokenChain(path: path))
                return (clusters, false)
            }
            cluster = next
        }
    }
}
