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
        case .rootDirectory: "The root directory cannot be deleted."
        case .protected(let paths): "Protected: \(paths.joined(separator: ", "))."
        }
    }
}
