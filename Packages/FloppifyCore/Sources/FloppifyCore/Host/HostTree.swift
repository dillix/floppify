/// Host files read into memory.
public struct HostTree: Equatable, Sendable {
    public let nodes: [FileTreeNode]
    /// Host paths of macOS junk that was left out.
    public let skippedJunk: [String]
}
