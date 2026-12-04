/// A file or directory in a parsed volume.
public struct Fat12Entry: Equatable, Sendable {
    /// The long name if there is a valid one, else the short name.
    public var name: String { longName ?? shortName }
    /// Set only if a complete long name set with a matching checksum precedes the entry.
    public let longName: String?
    public let shortName: String
    /// The 11 name bytes as stored.
    public let rawShortName: [UInt8]
    /// From the short entry, never from long name entries.
    public let attributes: Fat12Attributes
    public let size: Int
    public let modified: DosDateTime?
    public let created: DosDateTime?
    public let firstCluster: Int
    /// The cluster chain, up to the first problem.
    public let clusters: [Int]
    /// Contents of a directory; empty for files.
    public let children: [Fat12Entry]

    public var isDirectory: Bool { attributes.contains(.directory) }
    /// Number of contiguous cluster runs in the chain; 0 for an empty file.
    public var fragmentCount: Int { Fat12Fragmentation.runCount(clusters) }

    /// Byte offset of the short entry in the volume.
    let slotOffset: Int
    /// Byte offsets of the entries that make up `longName`.
    let longNameOffsets: [Int]
}
