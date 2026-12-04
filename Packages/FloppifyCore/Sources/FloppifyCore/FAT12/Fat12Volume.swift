import Foundation

/// A read-only view of a FAT12 volume.
public struct Fat12Volume: Sendable {
    public let geometry: Fat12Geometry
    public let oemName: String
    /// Label in the extended BPB; nil if there is no extended BPB.
    public let bpbLabel: String?
    /// Label of the root directory entry.
    public let rootLabel: String?
    /// Serial number from the extended BPB.
    public let serial: UInt32?
    /// Root directory contents.
    public let root: [Fat12Entry]
    /// Clusters marked `0xFF7`, ascending.
    public let badClusters: [Int]
    public let freeClusterCount: Int
    public let problems: [Fat12Problem]

    public let bootability: Fat12Bootability
    /// True if the boot sector ends with 0x55AA.
    public let hasBootSignature: Bool
    /// DOS system files found in the root, in uppercase.
    public let systemFileNames: [String]

    /// The root entry wins, as in DOS. `NO NAME` in the BPB means no label.
    public var label: String? {
        rootLabel ?? (bpbLabel == "NO NAME" || bpbLabel == "" ? nil : bpbLabel)
    }

    /// Size of the data area.
    public var totalBytes: Int { geometry.clusterCount * geometry.clusterSize }
    public var freeBytes: Int { freeClusterCount * geometry.clusterSize }
    public var badByteCount: Int { badClusters.count * geometry.clusterSize }
    /// Files stored in more than one piece, in tree order.
    public var fragmentedFiles: [Fat12Fragmentation] { Fat12Fragmentation.files(in: root, path: "") }

    /// Parses a raw volume image. Safe on arbitrary bytes.
    public static func parse(_ image: Data) -> Fat12ParseResult {
        parse([UInt8](image))
    }

    static func parse(_ bytes: [UInt8]) -> Fat12ParseResult {
        let geometry: Fat12Geometry
        do {
            geometry = try Fat12Geometry(bootSector: bytes)
        } catch {
            return .notFAT12(error)
        }
        let (size, overflow) = geometry.totalSectors.multipliedReportingOverflow(by: Fat12Geometry.bytesPerSector)
        guard !overflow, bytes.count >= size else {
            return .damaged(.truncated(expectedBytes: overflow ? Int.max : size, actualBytes: bytes.count))
        }
        return .volume(Fat12Volume(bytes: bytes, geometry: geometry))
    }

    private init(bytes: [UInt8], geometry: Fat12Geometry) {
        self.geometry = geometry
        oemName = CP437.trimmed(bytes[3 ..< 11])
        let extended = bytes[0x26] == 0x29
        bpbLabel = extended ? CP437.trimmed(bytes[0x2B ..< 0x36]) : nil
        serial = extended ? UInt32(bytes.uint32(at: 0x27)) : nil

        var found: [Fat12Problem] = []
        let table = Fat12Table(geometry)
        let fatBytes = geometry.sectorsPerFAT * Fat12Geometry.bytesPerSector
        let first = bytes[table.offset ..< table.offset + fatBytes]
        for copy in 1 ..< geometry.fatCount {
            let offset = geometry.fatOffset(copy: copy)
            if !first.elementsEqual(bytes[offset ..< offset + fatBytes]) { found.append(.fatCopiesDiffer) }
        }
        if bytes[table.offset] != geometry.mediaByte { found.append(.fatMediaMismatch) }

        var bad: [Int] = []
        var free = 0
        for cluster in geometry.clusters {
            switch table.entry(cluster, in: bytes) {
            case Fat12Table.free: free += 1
            case Fat12Table.bad: bad.append(cluster)
            default: break
            }
        }
        badClusters = bad
        freeClusterCount = free

        var reader = Fat12DirectoryReader(bytes: bytes, geometry: geometry)
        root = reader.readTree()
        problems = found + reader.problems

        var label: String?
        for offset in geometry.rootSlotOffsets {
            let slot = Fat12DirectorySlot(bytes, at: offset)
            if slot.isEnd { break }
            if slot.isVolumeLabel {
                label = CP437.trimmed(slot.nameBytes)
                break
            }
        }
        rootLabel = label

        hasBootSignature = bytes[510] == 0x55 && bytes[511] == 0xAA
        let names = Set(root.filter { !$0.isDirectory }.map { $0.shortName.uppercased() })
        let sets = [["IO.SYS", "MSDOS.SYS"], ["IBMBIO.COM", "IBMDOS.COM"], ["KERNEL.SYS"]]
        systemFileNames = sets.joined().filter(names.contains)
        // Our stub cannot boot, whatever files are on the disk.
        bootability = if !hasBootSignature || BootStub.matches(bytes) {
            .notBootable
        } else if sets.contains(where: { $0.allSatisfy(names.contains) }) {
            .systemDisk
        } else {
            .unknownBootCode
        }
    }
}
