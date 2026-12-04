import Foundation

/// Why an in-place operation was refused. The image is left unchanged.
public enum Fat12EditError: Error, LocalizedError, Equatable, Sendable {
    case notFAT12(Fat12Rejection)
    case truncated(Fat12Damage)
    case rootDirectoryFull
    /// The volume is too damaged to be changed safely.
    case damaged([Fat12Problem])
    case systemAreaSector(lba: Int)
    case sectorOutsideVolume(lba: Int)
    case clusterInUse(cluster: Int)
    case notFound(path: String)
    case notADirectory(path: String)
    /// The path names more than one entry.
    case ambiguousPath(path: String)
    /// The operation cannot be applied to the root directory.
    case rootDirectory
    /// Entries that need explicit permission to be destroyed.
    case protected(paths: [String])
    case nameExists(path: String)
    /// A file where a directory is wanted, or the other way round.
    case typeConflict(path: String)
    /// Two inputs ask for the same name. `path` is the input path.
    case duplicateInput(path: String)
    /// `name` is the input path.
    case invalidName(name: String, reason: Fat12NameIssue)
    case directoryTooDeep(path: String)
    case insufficientCapacity(Fat12Shortfall)

    public var errorDescription: String? {
        switch self {
        case .notFAT12: "This is not a FAT12 disk."
        case .truncated: "The image is shorter than its file system."
        case .rootDirectoryFull: "The root directory is full, so no label entry can be added."
        case .damaged: "The file system is damaged. Nothing was changed."
        case .systemAreaSector(let lba): "Sector \(lba) is in the system area, so the disk cannot be used."
        case .sectorOutsideVolume(let lba): "Sector \(lba) is not part of the data area."
        case .clusterInUse(let cluster): "Cluster \(cluster) belongs to a file."
        case .notFound(let path): "\(path) was not found."
        case .notADirectory(let path): "\(path) is not a directory."
        case .ambiguousPath(let path): "\(path) matches more than one entry."
        case .rootDirectory: "This cannot be done to the root directory."
        case .protected(let paths): "Protected: \(paths.joined(separator: ", "))."
        case .nameExists(let path): "\(path) already exists."
        case .typeConflict(let path): "\(path) exists with a different type."
        case .duplicateInput(let path): "\(path) is given twice."
        case .invalidName(let name, let reason): "\(name) cannot be used as a name: \(reason)."
        case .directoryTooDeep(let path): "\(path) is nested too deeply."
        case .insufficientCapacity(let shortfall): "Not enough room: \(shortfall.summary)."
        }
    }
}
