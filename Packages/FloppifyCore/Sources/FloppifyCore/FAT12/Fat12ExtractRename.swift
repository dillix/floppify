/// An entry extracted under a name that differs from the one in the image.
public struct Fat12ExtractRename: Equatable, Sendable {
    /// Path in the image.
    public let path: String
    public let name: String
}
