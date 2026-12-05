import Foundation

/// A file or directory held in memory: what Core adds to and extracts from images.
public struct FileTreeNode: Equatable, Sendable {
    public enum Content: Equatable, Sendable {
        case file(Data)
        case directory([FileTreeNode])
    }

    public var name: String
    /// Nil if unknown.
    public var modified: Date?
    public var content: Content

    public init(name: String, modified: Date?, content: Content) {
        self.name = name
        self.modified = modified
        self.content = content
    }
}
