/// Deleting entries from a volume buffer, shared by every operation that does.
enum Fat12Removal {
    /// Deletes an entry and everything below it, as DOS does: slots are marked,
    /// chains are freed, nothing moves. Returns the removed paths, contents
    /// before their directory.
    static func remove(
        _ entry: Fat12Entry, path: String, from bytes: inout [UInt8], _ geometry: Fat12Geometry
    ) -> [String] {
        var removed: [String] = []
        for child in entry.children {
            removed += remove(child, path: "\(path)/\(child.name)", from: &bytes, geometry)
        }
        for offset in entry.longNameOffsets + [entry.slotOffset] {
            bytes[offset] = Fat12DirectorySlot.deletedMarker
        }
        for cluster in entry.clusters {
            Fat12Table.setEntry(cluster, to: Fat12Table.free, in: &bytes, geometry)
        }
        removed.append(path)
        return removed
    }

    /// Whether any entry below `directory` matches. Looks at the raw slots, so
    /// that entries the parser does not list count too. `matches` is given each
    /// slot with its long name, if it has a valid one.
    static func holdsEntry(
        _ directory: Fat12Entry, in bytes: [UInt8], _ geometry: Fat12Geometry,
        where matches: (Fat12DirectorySlot, String?) -> Bool
    ) -> Bool {
        guard directory.isDirectory else { return false }
        var longName = LongNameAssembler()
        for cluster in directory.clusters {
            let range = geometry.byteRange(ofCluster: cluster)
            for offset in stride(from: range.lowerBound, to: range.upperBound, by: Fat12Geometry.directoryEntrySize) {
                let slot = Fat12DirectorySlot(bytes, at: offset)
                if slot.isFree || slot.isDotEntry {
                    longName.discard()
                } else if slot.isLongName {
                    longName.add(slot)
                } else if matches(slot, longName.take(for: slot)?.name) {
                    return true
                }
            }
        }
        return directory.children.contains { holdsEntry($0, in: bytes, geometry, where: matches) }
    }
}
