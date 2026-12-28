/// Names a directory entry in a finding.
///
/// Holds components instead of a joined path, since a damaged long name may
/// contain a slash. All entries of a directory share the storage of `directory`,
/// so a crafted deep tree cannot make a report grow out of proportion.
public struct ScanDiskEntry: Equatable, Sendable {
    /// Names from the root down to the directory the entry is in.
    public let directory: [String]
    public let name: String
    /// Byte offset of the short entry in the volume.
    public let slotOffset: Int

    /// Names from the root down to the entry.
    public var components: [String] { directory + [name] }
    /// `/`-separated.
    public var path: String { components.joined(separator: "/") }
}

/// The two entries that start every subdirectory.
public enum ScanDiskDot: Equatable, Sendable {
    /// `.`
    case current
    /// `..`
    case parent
}
