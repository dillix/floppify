/// What an analysis allows a repair to touch.
struct ScanDiskTrust {
    /// False if clusters may have an owner the analysis does not know: part of the
    /// tree was not read, or a file may be a directory that lost its attribute.
    let ownershipIsCertain: Bool
    /// Clusters some damaged slot names. The slot may be all that is left of a file.
    let namedClusters: Set<Int>
    /// Slots of the entries an error of their chain was found for.
    let damagedSlots: Set<Int>
    /// Slots of files that may be directories.
    private let suspects: Set<Int>
    /// Slots of directories that share clusters.
    private let crossLinkedDirectories: Set<Int>
    /// Clusters of these directories and of all below. What looks like entries
    /// there may be the data of a file.
    private let untouchableClusters: Set<Int>
    private let bytes: [UInt8]
    private let geometry: Fat12Geometry

    init(_ bytes: [UInt8], _ geometry: Fat12Geometry, _ analysis: ScanDiskAnalysis) {
        self.bytes = bytes
        self.geometry = geometry
        damagedSlots = Set(analysis.findings.flatMap(\.chainSlots))

        var crossLinked: Set<Int> = []
        var named: Set<Int> = []
        for finding in analysis.findings {
            switch finding {
            case .crossLink(let owners, _):
                crossLinked.formUnion(owners.filter(\.isDirectory).map(\.entry.slotOffset))
            case .orphanLongName(_, let slots), .longNameChecksumMismatch(_, let slots):
                named.formUnion(slots.map { bytes.uint16(at: $0 + 26) })
            case .dotMisplaced(_, _, let slot):
                named.insert(bytes.uint16(at: slot + 26))
            case .labelDirectory(_, let cluster), .labelWithData(_, let cluster, _):
                named.insert(cluster)
            default: break
            }
        }
        crossLinkedDirectories = crossLinked
        namedClusters = named.filter(geometry.clusters.contains)

        // Owners are in tree order, so a directory comes before its contents.
        var untouchable: Set<Int> = []
        var suspects: Set<Int> = []
        for owner in analysis.owners {
            let slot = owner.entry.slotOffset
            if owner.isDirectory {
                if crossLinked.contains(slot) || Self.cluster(at: slot, geometry).map(untouchable.contains) == true {
                    untouchable.formUnion(owner.clusters)
                }
            } else if damagedSlots.contains(slot) {
                // One of the two is enough, as for the check. An undamaged file
                // is what it claims to be, such as a saved lost directory. Being
                // marked free or bad does not remove the entries from a cluster.
                let first = bytes.uint16(at: slot + 26)
                guard geometry.clusters.contains(first) else { continue }
                let start = geometry.byteRange(ofCluster: first).lowerBound
                let looksLikeDirectory = [start, start + Fat12Geometry.directoryEntrySize].contains {
                    Fat12DirectorySlot(bytes, at: $0).isDotEntry
                }
                if looksLikeDirectory { suspects.insert(slot) }
            }
        }
        untouchableClusters = untouchable
        self.suspects = suspects
        ownershipIsCertain = analysis.ownershipIsComplete && suspects.isEmpty
    }

    /// Whether the repair may write to this slot.
    func mayWrite(slot: Int) -> Bool {
        Self.cluster(at: slot, geometry).map(untouchableClusters.contains) != true
    }

    /// Whether the entry is a file that may be a directory.
    func mayBeDirectory(slot: Int) -> Bool { suspects.contains(slot) }

    /// Whether the chain of this entry may be repaired.
    func mayRepairChain(slot: Int) -> Bool {
        mayWrite(slot: slot) && !suspects.contains(slot) && !crossLinkedDirectories.contains(slot)
    }

    /// Whether long name entries may be deleted.
    func mayRemove(longNameSlots slots: [Int]) -> Bool {
        slots.allSatisfy { mayWrite(slot: $0) && !geometry.clusters.contains(bytes.uint16(at: $0 + 26)) }
    }

    /// Whether a file must keep all its clusters.
    func isProtected(_ entry: ScanDiskEntry) -> Bool {
        let slot = Fat12DirectorySlot(bytes, at: entry.slotOffset)
        return slot.attributes.contains(.system) || Fat12Protection.isRootSystemFile(
            shortName: slot.shortName, longName: entry.name, inRoot: entry.directory.isEmpty
        )
    }

    /// The data cluster a slot lies in; nil for the root.
    private static func cluster(at slot: Int, _ geometry: Fat12Geometry) -> Int? {
        let start = geometry.dataStart * Fat12Geometry.bytesPerSector
        return slot < start ? nil : (slot - start) / geometry.clusterSize + 2
    }
}

extension ScanDiskFinding {
    /// Slots of the entries whose chain the finding is about.
    var chainSlots: [Int] {
        switch self {
        case .invalidLink(let entry, _, _, _), .chainLoop(let entry, _, _),
             .chainTooLong(let entry, _, _, _), .chainTooShort(let entry, _, _, _): [entry.slotOffset]
        case .crossLink(let owners, _): owners.map(\.entry.slotOffset)
        default: []
        }
    }
}
