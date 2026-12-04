import Foundation

/// Reads host files and directories into memory. Anything that cannot be read
/// faithfully refuses the whole batch.
public enum HostTreeReader {
    private struct Context {
        let byteLimit: Int
        let skipsMacJunk: Bool
        var bytes = 0
        var skipped: [String] = []
    }

    /// `byteLimit` bounds the total size of all files; nothing larger than a
    /// floppy can be added to one. Directory contents are sorted by name.
    public static func read(
        _ urls: [URL], byteLimit: Int = FloppyFormat.hd1440.byteCount, skippingMacJunk: Bool = true
    ) throws(HostTreeError) -> HostTree {
        var context = Context(byteLimit: byteLimit, skipsMacJunk: skippingMacJunk)
        var nodes: [FileTreeNode] = []
        for url in urls {
            if let node = try node(url, depth: 0, &context) { nodes.append(node) }
        }
        return HostTree(nodes: nodes, skippedJunk: context.skipped)
    }

    private static func node(
        _ url: URL, depth: Int, _ context: inout Context
    ) throws(HostTreeError) -> FileTreeNode? {
        let name = url.lastPathComponent
        if context.skipsMacJunk, MacJunk.matches(longName: name) {
            context.skipped.append(url.path)
            return nil
        }
        let (kind, attributes) = HostFileKind.attributes(of: url)
        let modified = attributes[.modificationDate] as? Date
        switch kind {
        case .file:
            let size = (attributes[.size] as? NSNumber)?.intValue ?? 0
            guard size <= context.byteLimit - context.bytes else {
                throw HostTreeError(path: url.path, reason: .exceedsLimit(bytes: context.byteLimit))
            }
            guard let data = try? Data(contentsOf: url) else {
                throw HostTreeError(path: url.path, reason: .unreadable)
            }
            context.bytes += data.count
            guard context.bytes <= context.byteLimit else {
                throw HostTreeError(path: url.path, reason: .exceedsLimit(bytes: context.byteLimit))
            }
            return FileTreeNode(name: name, modified: modified, content: .file(data))
        case .directory:
            guard depth < Fat12DirectoryReader.maxDepth,
                  let names = try? FileManager.default.contentsOfDirectory(atPath: url.path)
            else { throw HostTreeError(path: url.path, reason: .unreadable) }
            var children: [FileTreeNode] = []
            for child in names.sorted() {
                if let node = try node(url.appendingPathComponent(child), depth: depth + 1, &context) {
                    children.append(node)
                }
            }
            return FileTreeNode(name: name, modified: modified, content: .directory(children))
        case .symlink:
            throw HostTreeError(path: url.path, reason: .symlink)
        case .other:
            throw HostTreeError(path: url.path, reason: .specialFile)
        case .absent, .unknown:
            throw HostTreeError(path: url.path, reason: .unreadable)
        }
    }
}
