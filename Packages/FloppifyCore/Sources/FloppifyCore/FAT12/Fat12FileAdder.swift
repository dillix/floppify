import Foundation

/// Adds files and directories to a volume image.
///
/// The whole batch is resolved and costed first; if anything does not fit or is
/// refused, nothing changes. New entries go into free slots, existing clusters
/// never move.
public enum Fat12FileAdder {
    /// Adds `nodes` to `directory` (`""` for the root). With `overwrite`, files
    /// replace unprotected files of the same name and directories are merged
    /// into existing ones. `timeZone` is the one dates are stored in.
    public static func add(
        _ nodes: [FileTreeNode], to directory: String, in image: inout Data,
        naming: Fat12NamingMode, overwrite: Bool = false, timeZone: TimeZone = .current
    ) throws(Fat12EditError) -> Fat12AddReport {
        let result = try Fat12Edit.apply(to: &image) { bytes, volume throws(Fat12EditError) in
            let structural = volume.problems.filter(\.isStructural)
            guard structural.isEmpty else { throw .damaged(structural) }
            let chain = try Fat12PathResolver.resolve(directory, in: volume.root)
            if let last = chain.last, !last.isDirectory { throw .notADirectory(path: directory) }
            var planner = Fat12AddPlanner(
                bytes, volume.geometry, naming: naming, overwrite: overwrite, timeZone: timeZone
            )
            let plan = try planner.plan(nodes, into: chain, volume: volume)
            let fragmented = try Fat12AddWriter(plan, volume.geometry).write(to: &bytes)
            return (plan: plan, fragmented: fragmented)
        }
        let plan = result.value.plan
        return Fat12AddReport(
            added: plan.added, replaced: plan.removals.map(\.path), clamped: plan.clamped,
            fragmented: result.value.fragmented, modification: result.modification
        )
    }

    /// Creates one empty directory. Its parent must exist.
    public static func makeDirectory(
        _ path: String, in image: inout Data, naming: Fat12NamingMode,
        modified: Date = Date(), timeZone: TimeZone = .current
    ) throws(Fat12EditError) -> Fat12AddReport {
        var components = path.split(separator: "/").map(String.init)
        guard let name = components.popLast() else { throw .rootDirectory }
        return try add(
            [FileTreeNode(name: name, modified: modified, content: .directory([]))],
            to: components.joined(separator: "/"), in: &image, naming: naming, timeZone: timeZone
        )
    }
}
