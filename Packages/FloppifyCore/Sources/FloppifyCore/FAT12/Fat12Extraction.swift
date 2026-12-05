/// The result of extracting from an image. Paths are `/`-separated.
public struct Fat12Extraction: Equatable, Sendable {
    public internal(set) var nodes: [FileTreeNode] = []
    public internal(set) var renamed: [Fat12ExtractRename] = []
    public internal(set) var skipped: [Fat12ExtractSkip] = []
    /// Entries without a valid modification date.
    public internal(set) var undated: [String] = []
}
