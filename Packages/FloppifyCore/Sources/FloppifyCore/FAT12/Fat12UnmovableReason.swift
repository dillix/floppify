/// Why the clusters of a file or directory must keep their place. Clusters marked
/// bad never move either; they have a state of their own.
public enum Fat12UnmovableReason: CaseIterable, Equatable, Sendable {
    /// A DOS system file in the root, known by its name. Boot code expects it in
    /// place whatever its attributes.
    case bootFile
    /// The System attribute.
    case system
    /// The Hidden attribute.
    case hidden

    /// Nil if the entry may move. Attributes come from the short entry.
    init?(_ owner: ScanDiskOwner, in bytes: [UInt8]) {
        let slot = Fat12DirectorySlot(bytes, at: owner.entry.slotOffset)
        if !owner.isDirectory, Fat12Protection.isRootSystemFile(
            shortName: slot.shortName, longName: owner.entry.name, inRoot: owner.entry.directory.isEmpty
        ) {
            self = .bootFile
        } else if slot.attributes.contains(.system) {
            self = .system
        } else if slot.attributes.contains(.hidden) {
            self = .hidden
        } else {
            return nil
        }
    }
}
