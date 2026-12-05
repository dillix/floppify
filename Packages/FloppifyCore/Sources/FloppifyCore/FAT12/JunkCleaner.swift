import Foundation

/// Removes macOS junk from a volume image.
///
/// Only the long name of a valid long name set can match; an entry with just a
/// short name never does. Hidden does not protect a match, System does, and so
/// does a DOS system file name in the root. A junk directory with a System entry
/// inside is kept whole.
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
            scan(volume.root, path: "", inRoot: true, &bytes, volume.geometry, &findings)
            return findings
        }
        return JunkCleanReport(
            removed: result.value.removed, skipped: result.value.skipped, modification: result.modification
        )
    }

    private static func scan(
        _ entries: [Fat12Entry], path: String, inRoot: Bool, _ bytes: inout [UInt8],
        _ geometry: Fat12Geometry, _ findings: inout Findings
    ) {
        for entry in entries {
            let fullPath = join(path, entry.name)
            guard let longName = entry.longName, MacJunk.matches(longName: longName) else {
                scan(entry.children, path: fullPath, inRoot: false, &bytes, geometry, &findings)
                continue
            }
            if Fat12Protection.isRootSystemFile(shortName: entry.shortName, longName: longName, inRoot: inRoot) {
                findings.skipped.append(JunkSkip(path: fullPath, reason: .systemFileName))
            } else if entry.attributes.contains(.system) {
                findings.skipped.append(JunkSkip(path: fullPath, reason: .systemAttribute))
            } else if Fat12Removal.holdsEntry(entry, in: bytes, geometry, where: { slot, _ in slot.attributes.contains(.system) }) {
                findings.skipped.append(JunkSkip(path: fullPath, reason: .containsSystemEntry))
            } else {
                findings.removed += Fat12Removal.remove(entry, path: fullPath, from: &bytes, geometry)
            }
        }
    }

    private static func join(_ path: String, _ name: String) -> String {
        path.isEmpty ? name : "\(path)/\(name)"
    }
}
