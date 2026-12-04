import Foundation

/// What is at a host path, without following a final symlink.
enum HostFileKind: Equatable {
    case absent, file, directory, symlink, other, unknown

    static func attributes(of url: URL) -> (kind: HostFileKind, attributes: [FileAttributeKey: Any]) {
        do {
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            let kind: HostFileKind = switch attributes[.type] as? FileAttributeType {
            case .typeRegular: .file
            case .typeDirectory: .directory
            case .typeSymbolicLink: .symlink
            default: .other
            }
            return (kind, attributes)
        } catch CocoaError.fileReadNoSuchFile, CocoaError.fileNoSuchFile {
            return (.absent, [:])
        } catch {
            return (.unknown, [:])
        }
    }
}
