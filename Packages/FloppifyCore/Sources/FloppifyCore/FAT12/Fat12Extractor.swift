import Foundation

/// Reads files and directories out of a volume image. Damaged volumes are
/// accepted: whatever is sound is returned and the rest reported.
public enum Fat12Extractor {
    private struct Context {
        let bytes: [UInt8]
        let geometry: Fat12Geometry
        let timeZone: TimeZone
        let damagedPaths: Set<String>
        var result = Fat12Extraction()
    }

    /// Extracts each path; directories come with everything below them. The
    /// path `""` stands for the contents of the root directory.
    public static func extract(
        _ paths: [String], from image: Data, timeZone: TimeZone = .current
    ) throws(Fat12EditError) -> Fat12Extraction {
        let bytes = [UInt8](image)
        let volume: Fat12Volume
        switch Fat12Volume.parse(bytes) {
        case .notFAT12(let rejection): throw .notFAT12(rejection)
        case .damaged(let damage): throw .truncated(damage)
        case .volume(let parsed): volume = parsed
        }
        var context = Context(
            bytes: bytes, geometry: volume.geometry, timeZone: timeZone,
            damagedPaths: Set(volume.problems.compactMap(damagedPath))
        )
        var taken: Set<String> = []
        for path in paths {
            let chain = try Fat12PathResolver.resolve(path, in: volume.root)
            let parent = chain.dropLast().map(\.name).joined(separator: "/")
            for entry in chain.last.map({ [$0] }) ?? volume.root {
                if let node = node(entry, parent: parent, &taken, &context) {
                    context.result.nodes.append(node)
                }
            }
        }
        return context.result
    }

    private static func node(
        _ entry: Fat12Entry, parent: String, _ taken: inout Set<String>, _ context: inout Context
    ) -> FileTreeNode? {
        let path = parent.isEmpty ? entry.name : "\(parent)/\(entry.name)"
        let content: FileTreeNode.Content
        if entry.isDirectory {
            if context.damagedPaths.contains(path) {
                context.result.skipped.append(Fat12ExtractSkip(path: path, reason: .damagedDirectory))
            }
            var names: Set<String> = []
            content = .directory(entry.children.compactMap { node($0, parent: path, &names, &context) })
        } else {
            guard entry.size <= entry.clusters.count * context.geometry.clusterSize else {
                context.result.skipped.append(Fat12ExtractSkip(path: path, reason: .incompleteChain))
                return nil
            }
            var data = Data(capacity: entry.size)
            for cluster in entry.clusters where data.count < entry.size {
                let range = context.geometry.byteRange(ofCluster: cluster)
                data.append(contentsOf: context.bytes[range].prefix(entry.size - data.count))
            }
            content = .file(data)
        }
        let name = ExtractedName.unique(ExtractedName.sanitize(entry.name), taken: &taken)
        if !name.utf8.elementsEqual(entry.name.utf8) {
            context.result.renamed.append(Fat12ExtractRename(path: path, name: name))
        }
        let modified = entry.modified?.date(in: context.timeZone)
        if modified == nil { context.result.undated.append(path) }
        return FileTreeNode(name: name, modified: modified, content: content)
    }

    /// The path of a directory or file whose chain the parser could not follow.
    private static func damagedPath(_ problem: Fat12Problem) -> String? {
        switch problem {
        case .chainLoop(let path), .clusterOutOfRange(let path), .brokenChain(let path),
             .badClusterInChain(let path), .crossLink(let path), .directoryLoop(let path),
             .directoryTooDeep(let path):
            path
        default: nil
        }
    }
}
