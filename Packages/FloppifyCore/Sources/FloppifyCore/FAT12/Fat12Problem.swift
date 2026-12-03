/// Something wrong inside a readable volume. Paths are `/`-separated.
public enum Fat12Problem: Equatable, Sendable {
    case fatCopiesDiffer
    case fatMediaMismatch
    /// A chain returns to one of its own clusters.
    case chainLoop(path: String)
    case clusterOutOfRange(path: String)
    /// A chain runs into a cluster marked free.
    case brokenChain(path: String)
    /// A chain runs into a cluster marked bad.
    case badClusterInChain(path: String)
    case crossLink(path: String)
    /// A directory shares clusters with another directory.
    case directoryLoop(path: String)
    case directoryTooDeep(path: String)
    /// An entry with both the volume label and the directory attribute.
    case invalidEntry(path: String)
    /// A volume label entry with a first cluster or a size.
    case volumeLabelWithData(path: String)
    case sizeMismatch(path: String)
    /// Long name entries that do not belong to any file. `directory` is empty for the root.
    case orphanLongName(directory: String)
    case invalidDate(path: String)

    /// True if cluster ownership cannot be trusted, so freeing clusters is unsafe.
    public var isStructural: Bool {
        switch self {
        case .fatCopiesDiffer, .chainLoop, .clusterOutOfRange, .brokenChain,
             .badClusterInChain, .crossLink, .directoryLoop, .directoryTooDeep,
             .invalidEntry, .volumeLabelWithData:
            true
        case .fatMediaMismatch, .sizeMismatch, .orphanLongName, .invalidDate:
            false
        }
    }
}
