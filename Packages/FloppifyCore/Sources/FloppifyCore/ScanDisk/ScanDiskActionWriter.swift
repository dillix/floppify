/// Carries out repair actions on a volume buffer. The only code of the repair
/// that writes, so the listed actions are exactly what happens.
///
/// Entries of the FAT change in every copy, and only if their meaning does: an
/// unusual end mark that already ends a chain stays.
struct ScanDiskActionWriter {
    let geometry: Fat12Geometry

    func apply(_ action: ScanDiskAction, to bytes: inout [UInt8]) {
        switch action {
        case .copyFAT(let copy):
            copyFAT(copy, in: &bytes)
        case .setDotAttribute(_, _, let slot):
            bytes[slot + 11] |= Fat12Attributes.directory.rawValue
        case .setDotCluster(_, _, let slot, _, let cluster):
            setFirstCluster(cluster, at: slot, in: &bytes)
        case .removeLongName(_, _, let slots):
            for slot in slots { bytes[slot] = Fat12DirectorySlot.deletedMarker }
        case .endDirectoryChain(let owner):
            link(owner.clusters.suffix(1), in: &bytes)
        case .repairFile(let repair):
            for copy in repair.copies {
                let data = Array(bytes[geometry.byteRange(ofCluster: copy.from)])
                bytes.replaceSubrange(geometry.byteRange(ofCluster: copy.to), with: data)
            }
            link(repair.clustersAfter[...], in: &bytes)
            free(repair.freedClusters, in: &bytes)
            let slot = repair.before.entry.slotOffset
            setFirstCluster(repair.clustersAfter.first ?? 0, at: slot, in: &bytes)
            bytes.setUInt32(UInt32(truncatingIfNeeded: repair.sizeAfter), at: slot + 28)
        case .createDirectory(let new, let clusters, _):
            for cluster in clusters {
                bytes.replaceSubrange(geometry.byteRange(ofCluster: cluster),
                                      with: repeatElement(0, count: geometry.clusterSize))
            }
            link(clusters[...], in: &bytes)
            add(new, attributes: .directory, cluster: clusters[0], size: 0, in: &bytes)
            let start = geometry.byteRange(ofCluster: clusters[0]).lowerBound
            for (index, cluster) in [clusters[0], 0].enumerated() {
                let name = [UInt8](repeating: 0x2E, count: index + 1) + [UInt8](repeating: 0x20, count: 10 - index)
                put(Fat12DirectorySlot.entry(name, attributes: .directory, cluster: cluster, size: 0, modified: new.modified),
                    at: start + index * Fat12Geometry.directoryEntrySize, in: &bytes)
            }
        case .saveLostChain(let chain, let new, _):
            link(chain.clusters.suffix(1), in: &bytes)
            add(new, attributes: .archive, cluster: chain.clusters[0], size: chain.clusters.count * geometry.clusterSize,
                in: &bytes)
        case .freeLostChain(let chain):
            free(chain.clusters, in: &bytes)
        }
    }

    private func copyFAT(_ copy: ScanDiskFATCopy, in bytes: inout [UInt8]) {
        let size = geometry.sectorsPerFAT * Fat12Geometry.bytesPerSector
        let source = geometry.fatOffset(copy: copy.source)
        let fat = Array(bytes[source ..< source + size])
        for other in 0 ..< geometry.fatCount where other != copy.source {
            let offset = geometry.fatOffset(copy: other)
            bytes.replaceSubrange(offset ..< offset + size, with: fat)
        }
        for cluster in copy.keptBadMarks { Fat12Table.setEntry(cluster, to: Fat12Table.bad, in: &bytes, geometry) }
    }

    /// Links the clusters and ends the chain behind the last one.
    private func link(_ chain: ArraySlice<Int>, in bytes: inout [UInt8]) {
        let table = Fat12Table(geometry)
        for (cluster, next) in zip(chain, chain.dropFirst()) where table.entry(cluster, in: bytes) != next {
            Fat12Table.setEntry(cluster, to: next, in: &bytes, geometry)
        }
        if let last = chain.last, table.entry(last, in: bytes) < Fat12Table.endOfChain {
            Fat12Table.setEntry(last, to: 0xFFF, in: &bytes, geometry)
        }
    }

    private func free(_ clusters: [Int], in bytes: inout [UInt8]) {
        for cluster in clusters { Fat12Table.setEntry(cluster, to: Fat12Table.free, in: &bytes, geometry) }
    }

    private func setFirstCluster(_ cluster: Int, at slot: Int, in bytes: inout [UInt8]) {
        bytes.setUInt16(UInt16(truncatingIfNeeded: cluster), at: slot + 26)
    }

    private func add(
        _ new: ScanDiskNewEntry, attributes: Fat12Attributes, cluster: Int, size: Int, in bytes: inout [UInt8]
    ) {
        // The planner only gives names that are valid 8.3 names.
        guard let name = Fat12ShortName(exactly: new.entry.name)?.bytes else { return }
        if let deleted = new.deletedSlot { bytes[deleted] = Fat12DirectorySlot.deletedMarker }
        if let end = new.endSlot { bytes[end] = 0 }
        put(Fat12DirectorySlot.entry(name, attributes: attributes, cluster: cluster, size: size, modified: new.modified),
            at: new.entry.slotOffset, in: &bytes)
    }

    private func put(_ raw: [UInt8], at offset: Int, in bytes: inout [UInt8]) {
        bytes.replaceSubrange(offset ..< offset + Fat12Geometry.directoryEntrySize, with: raw)
    }
}
