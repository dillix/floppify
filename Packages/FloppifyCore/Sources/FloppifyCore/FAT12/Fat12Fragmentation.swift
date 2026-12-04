/// How many pieces a file is stored in.
public struct Fat12Fragmentation: Equatable, Sendable {
    /// `/`-separated.
    public let path: String
    public let fragments: Int

    public init(path: String, fragments: Int) {
        self.path = path
        self.fragments = fragments
    }

    static func runCount(_ chain: [Int]) -> Int {
        guard !chain.isEmpty else { return 0 }
        return 1 + zip(chain, chain.dropFirst()).count { $1 != $0 + 1 }
    }

    /// Fragmented files below `entries`. Directories are not counted themselves.
    static func files(in entries: [Fat12Entry], path: String) -> [Fat12Fragmentation] {
        entries.flatMap { entry -> [Fat12Fragmentation] in
            let full = path.isEmpty ? entry.name : "\(path)/\(entry.name)"
            if entry.isDirectory { return files(in: entry.children, path: full) }
            return entry.fragmentCount > 1 ? [Fat12Fragmentation(path: full, fragments: entry.fragmentCount)] : []
        }
    }
}
