import Foundation

/// Writes an in-memory tree into a host directory.
///
/// Every destination is checked before anything is written. Symlinks below the
/// destination are never followed or replaced, and existing files are replaced
/// only on request. A failure while writing can leave a partial result.
public enum HostTreeWriter {
    public static func write(
        _ nodes: [FileTreeNode], to directory: URL, overwrite: Bool = false
    ) throws(HostTreeError) {
        try check(nodes, in: directory, overwrite: overwrite)
        try create(nodes, in: directory, overwrite: overwrite)
    }

    private static func check(
        _ nodes: [FileTreeNode], in directory: URL, overwrite: Bool
    ) throws(HostTreeError) {
        var names: Set<String> = []
        for node in nodes {
            let name = node.name
            guard !name.isEmpty, name != ".", name != "..",
                  !name.unicodeScalars.contains(where: { $0 == "/" || $0 == "\\" || $0.value == 0 })
            else { throw HostTreeError(path: directory.path + "/" + name, reason: .invalidName) }
            let url = directory.appendingPathComponent(name)
            guard names.insert(ExtractedName.collisionKey(name)).inserted else {
                throw HostTreeError(path: url.path, reason: .duplicateName)
            }
            let kind = HostFileKind.attributes(of: url).kind
            let reason: HostTreeError.Reason? = switch (kind, node.content) {
            case (.absent, _), (.directory, .directory): nil
            case (.symlink, _): .symlink
            case (.other, _): .specialFile
            case (.unknown, _): .unreadable
            case (.file, .file): overwrite ? nil : .alreadyExists
            case (.file, .directory), (.directory, .file): .typeConflict
            }
            if let reason { throw HostTreeError(path: url.path, reason: reason) }
            if case .directory(let children) = node.content {
                try check(children, in: url, overwrite: overwrite)
            }
        }
    }

    private static func create(
        _ nodes: [FileTreeNode], in directory: URL, overwrite: Bool
    ) throws(HostTreeError) {
        for node in nodes {
            let url = directory.appendingPathComponent(node.name)
            let exists = HostFileKind.attributes(of: url).kind != .absent
            do {
                switch node.content {
                case .file(let data):
                    // An atomic write replaces whatever is there instead of following it.
                    try data.write(to: url, options: overwrite ? .atomic : .withoutOverwriting)
                case .directory(let children):
                    if !exists {
                        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
                    }
                    try create(children, in: url, overwrite: overwrite)
                }
                // After the contents, which would change a directory's date.
                if let modified = node.modified {
                    try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: url.path)
                }
            } catch let error as HostTreeError {
                throw error
            } catch {
                throw HostTreeError(path: url.path, reason: .writeFailed)
            }
        }
    }
}
