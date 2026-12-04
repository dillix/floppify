/// The result of deleting. Paths are `/`-separated.
public struct Fat12DeleteReport: Equatable, Sendable {
    /// Every removed file and directory, including the contents of directories.
    public let removed: [String]
    public let modification: ImageModification
}
