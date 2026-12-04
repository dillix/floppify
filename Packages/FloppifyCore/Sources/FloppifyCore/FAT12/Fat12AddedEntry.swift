/// One file or directory an add created. Paths are `/`-separated.
public struct Fat12AddedEntry: Equatable, Sendable {
    /// Path of the input, relative to the target directory, as given.
    public let source: String
    /// Path in the image, as stored.
    public let stored: String
    public let isDirectory: Bool
}
