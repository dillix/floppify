import Foundation

/// Deletes files and directories from a volume image, directories with all
/// their contents. Entries are marked and chains freed; nothing moves.
public enum Fat12FileDeleter {
    private struct Target {
        let chain: [Fat12Entry]
        var path: String { chain.map(\.name).joined(separator: "/") }
    }

    /// Deletes every path or nothing. `includingProtected` permits deleting
    /// System, Read-only, Hidden and DOS system files.
    public static func delete(
        _ paths: [String], in image: inout Data, includingProtected: Bool = false
    ) throws(Fat12EditError) -> Fat12DeleteReport {
        let result = try Fat12Edit.apply(to: &image) { bytes, volume throws(Fat12EditError) in
            let structural = volume.problems.filter(\.isStructural)
            guard structural.isEmpty else { throw .damaged(structural) }
            let targets = try targets(paths, in: volume)
            if !includingProtected {
                let protected = targets.flatMap {
                    protectedPaths($0.chain[$0.chain.count - 1], path: $0.path,
                                   inRoot: $0.chain.count == 1, bytes, volume.geometry)
                }
                guard protected.isEmpty else { throw .protected(paths: protected) }
            }
            var removed: [String] = []
            for target in targets {
                removed += Fat12Removal.remove(
                    target.chain[target.chain.count - 1], path: target.path, from: &bytes, volume.geometry
                )
            }
            return removed
        }
        return Fat12DeleteReport(removed: result.value, modification: result.modification)
    }

    /// Resolves all paths, dropping repeats and anything inside another target.
    private static func targets(_ paths: [String], in volume: Fat12Volume) throws(Fat12EditError) -> [Target] {
        var targets: [Target] = []
        for path in paths {
            let chain = try Fat12PathResolver.resolve(path, in: volume.root)
            guard !chain.isEmpty else { throw .rootDirectory }
            targets.append(Target(chain: chain))
        }
        let chosen = Set(targets.map { $0.chain[$0.chain.count - 1].slotOffset })
        var seen: Set<Int> = []
        return targets.filter { target in
            !target.chain.dropLast().contains { chosen.contains($0.slotOffset) }
                && seen.insert(target.chain[target.chain.count - 1].slotOffset).inserted
        }
    }

    private static func protectedPaths(
        _ entry: Fat12Entry, path: String, inRoot: Bool, _ bytes: [UInt8], _ geometry: Fat12Geometry
    ) -> [String] {
        let isProtected = Fat12Protection.requiresPermissionToDelete(
            attributes: entry.attributes, shortName: entry.shortName, longName: entry.longName, inRoot: inRoot
        )
        let below = entry.children.flatMap {
            protectedPaths($0, path: "\(path)/\($0.name)", inRoot: false, bytes, geometry)
        }
        // Entries the parser does not list count too.
        let hidesOne = below.isEmpty && Fat12Removal.holdsEntry(entry, in: bytes, geometry) { slot, longName in
            Fat12Protection.requiresPermissionToDelete(
                attributes: slot.attributes, shortName: slot.shortName, longName: longName, inRoot: false
            )
        }
        return (isProtected || hidesOne ? [path] : []) + below
    }
}
