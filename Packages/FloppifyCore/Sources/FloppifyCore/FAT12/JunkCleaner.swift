import Foundation

/// Removes macOS junk from a volume image.
///
/// Only the long name of a valid long name set can match; an entry with just a
/// short name never does. Hidden does not protect a match, System does. A junk
/// directory with a System entry inside is kept whole.
///
/// If cluster ownership cannot be trusted anywhere on the volume (loops,
/// cross-links, bad links, differing FATs), nothing is changed: freeing a junk
/// chain could destroy another file.
public enum JunkCleaner {
    private struct Findings {
        var removed: [String] = []
        var skipped: [JunkSkip] = []
    }

    public static func clean(_ image: inout Data) throws(Fat12EditError) -> JunkCleanReport {
        let result = try Fat12Edit.apply(to: &image) { bytes, volume throws(Fat12EditError) in
            let structural = volume.problems.filter(\.isStructural)
            guard structural.isEmpty else { throw .damaged(structural) }
            var findings = Findings()
            scan(volume.root, path: "", &bytes, volume.geometry, &findings)
            return findings
        }
        return JunkCleanReport(
            removed: result.value.removed, skipped: result.value.skipped, modification: result.modification
        )
    }

    private static func scan(
        _ entries: [Fat12Entry], path: String, _ bytes: inout [UInt8],
        _ geometry: Fat12Geometry, _ findings: inout Findings
    ) {
        for entry in entries {
            let fullPath = join(path, entry.name)
            guard let longName = entry.longName, MacJunk.matches(longName: longName) else {
                scan(entry.children, path: fullPath, &bytes, geometry, &findings)
                continue
            }
            if entry.attributes.contains(.system) {
                findings.skipped.append(JunkSkip(path: fullPath, reason: .systemAttribute))
            } else if holdsSystemEntry(entry, bytes, geometry) {
                findings.skipped.append(JunkSkip(path: fullPath, reason: .containsSystemEntry))
            } else {
                remove(entry, path: fullPath, &bytes, geometry, &findings)
            }
        }
    }

    /// Looks at the raw slots, so that entries the parser does not list count too.
    private static func holdsSystemEntry(
        _ directory: Fat12Entry, _ bytes: [UInt8], _ geometry: Fat12Geometry
    ) -> Bool {
        guard directory.isDirectory else { return false }
        for cluster in directory.clusters {
            let range = geometry.byteRange(ofCluster: cluster)
            for offset in stride(from: range.lowerBound, to: range.upperBound, by: Fat12Geometry.directoryEntrySize) {
                let slot = Fat12DirectorySlot(bytes, at: offset)
                if !slot.isFree, !slot.isLongName, !slot.isDotEntry, slot.attributes.contains(.system) {
                    return true
                }
            }
        }
        return directory.children.contains { holdsSystemEntry($0, bytes, geometry) }
    }

    /// Deletes an entry and everything below it, as DOS does: slots are marked,
    /// chains are freed, nothing moves.
    private static func remove(
        _ entry: Fat12Entry, path: String, _ bytes: inout [UInt8],
        _ geometry: Fat12Geometry, _ findings: inout Findings
    ) {
        for child in entry.children {
            remove(child, path: join(path, child.name), &bytes, geometry, &findings)
        }
        for offset in entry.longNameOffsets + [entry.slotOffset] {
            bytes[offset] = Fat12DirectorySlot.deletedMarker
        }
        for cluster in entry.clusters {
            Fat12Table.setEntry(cluster, to: Fat12Table.free, in: &bytes, geometry)
        }
        findings.removed.append(path)
    }

    private static func join(_ path: String, _ name: String) -> String {
        path.isEmpty ? name : "\(path)/\(name)"
    }
}
