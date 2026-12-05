/// What a batch needs that the volume does not have.
public struct Fat12Shortfall: Equatable, Sendable {
    /// Free space in the data area, counting what the batch itself frees.
    public struct Space: Equatable, Sendable {
        /// Whole clusters for files, new directories and directory growth.
        public let neededBytes: Int
        public let freeBytes: Int

        public init(neededBytes: Int, freeBytes: Int) {
            self.neededBytes = neededBytes
            self.freeBytes = freeBytes
        }
    }

    /// Root directory slots. An entry set needs contiguous ones, so `freeEntries`
    /// can reach `neededEntries` while `largestRun` is too small.
    public struct Root: Equatable, Sendable {
        public let neededEntries: Int
        public let freeEntries: Int
        public let largestRun: Int

        public init(neededEntries: Int, freeEntries: Int, largestRun: Int) {
            self.neededEntries = neededEntries
            self.freeEntries = freeEntries
            self.largestRun = largestRun
        }
    }

    public let space: Space?
    public let root: Root?

    public init(space: Space?, root: Root?) {
        self.space = space
        self.root = root
    }

    var summary: String {
        var parts: [String] = []
        if let space {
            parts.append("needs \((space.neededBytes + 1023) / 1024) KB, free \(space.freeBytes / 1024) KB")
        }
        if let root {
            var text = "root directory full: needs \(root.neededEntries) entries, \(root.freeEntries) free"
            if root.freeEntries >= root.neededEntries { text += ", largest run \(root.largestRun)" }
            parts.append(text)
        }
        return parts.joined(separator: "; ")
    }
}
