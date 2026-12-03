/// The result of junk cleaning. Paths are `/`-separated.
public struct JunkCleanReport: Equatable, Sendable {
    /// Every removed file and directory, including the contents of directories.
    public let removed: [String]
    public let skipped: [JunkSkip]
    public let modification: ImageModification
}
