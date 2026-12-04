/// Finds entries of a parsed volume by `/`-separated paths.
///
/// A component matches the names entries are listed under (the long name, else
/// the short name) and, failing that, short aliases, without regard to case. A
/// component that matches several entries is refused, never guessed.
enum Fat12PathResolver {
    /// The chain of entries from the root to `path`. Empty for the root.
    static func resolve(_ path: String, in root: [Fat12Entry]) throws(Fat12EditError) -> [Fat12Entry] {
        let components = path.split(separator: "/").map(String.init)
        var entries = root
        var found: [Fat12Entry] = []
        for (index, component) in components.enumerated() {
            if let last = found.last, !last.isDirectory {
                throw .notADirectory(path: components[..<index].joined(separator: "/"))
            }
            // A damaged name containing `/` could be meant instead of a nested path.
            let rest = Fat12NameFold.fold(components[index...].joined(separator: "/")) + [0x2F]
            let isShadowed = entries.contains { entry in
                entry.name.utf8.contains(0x2F) && rest.starts(with: Fat12NameFold.fold(entry.name) + [0x2F])
            }
            let matches = matches(component, in: entries)
            guard !isShadowed, matches.count <= 1 else { throw .ambiguousPath(path: path) }
            guard let match = matches.first else { throw .notFound(path: path) }
            found.append(match)
            entries = match.children
        }
        return found
    }

    /// Entries listed as `name`; failing that, those with that short alias.
    static func matches(_ name: String, in entries: [Fat12Entry]) -> [Fat12Entry] {
        let folded = Fat12NameFold.fold(name)
        let listed = entries.filter { Fat12NameFold.fold($0.name) == folded }
        return listed.isEmpty ? entries.filter { Fat12NameFold.fold($0.shortName) == folded } : listed
    }
}
