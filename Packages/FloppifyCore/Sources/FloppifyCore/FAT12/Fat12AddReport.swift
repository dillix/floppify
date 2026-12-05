/// The result of adding. Image paths are `/`-separated.
public struct Fat12AddReport: Equatable, Sendable {
    /// New entries, each directory before its contents. Merged directories are
    /// not listed.
    public let added: [Fat12AddedEntry]
    /// Files that were overwritten.
    public let replaced: [String]
    /// Entries whose date was forced into 1980 to 2107.
    public let clamped: [String]
    /// New files, and new or grown directories, stored in more than one piece.
    public let fragmented: [Fat12Fragmentation]
    public let modification: ImageModification
}
