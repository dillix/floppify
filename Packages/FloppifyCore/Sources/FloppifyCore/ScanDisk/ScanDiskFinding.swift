/// How much a finding matters.
public enum ScanDiskSeverity: Equatable, Sendable {
    /// The file system is damaged; it must not be defragmented.
    case error
    /// Unusual, but harmless to the files and to moving them.
    case notice
}

/// A boot sector field that depends on the format.
public enum ScanDiskBootField: Equatable, Sendable {
    case sectorsPerTrack
    case heads
}

/// One thing the check found, with the facts needed to show or repair it.
///
/// Every finding states only what the volume proves. One cause can lead to
/// several findings: a broken chain is an `invalidLink`, and its unreachable
/// remainder is a `lostChain`, but nothing on the disk shows that they belong
/// together. `slot` and `slots` are byte offsets in the volume. A `directory` of
/// nil is the root.
public enum ScanDiskFinding: Equatable, Sendable {
    // MARK: Boot sector

    /// The boot sector declares a size other than that of the image.
    case imageSizeMismatch(declaredBytes: Int, actualBytes: Int)
    /// The image does not have the size of a supported format.
    case unsupportedFormat(actualBytes: Int)
    /// `expected` belongs to the format given by the image size.
    case bootGeometryMismatch(field: ScanDiskBootField, declared: Int, expected: Int)
    /// `expected` belongs to the format given by the image size.
    case bootMediaMismatch(declared: UInt8, expected: UInt8)

    // MARK: FAT copies

    /// `entries` are the numbers of the differing FAT entries; 0 and 1 are
    /// reserved, all others are clusters. `unusedBytesDiffer` tells whether the
    /// space behind the last entry differs.
    case fatCopiesDiffer(entries: [Int], unusedBytesDiffer: Bool)
    /// The first byte of a FAT is not the media byte. `copies` has the byte of
    /// every FAT copy.
    case fatMediaMismatch(boot: UInt8, copies: [UInt8])

    // MARK: Chains

    /// `from` is nil if the entry itself holds the invalid number.
    case invalidLink(entry: ScanDiskEntry, from: Int?, target: Int, fault: ScanDiskLinkFault)
    /// The chain returns to its own cluster `to`.
    case chainLoop(entry: ScanDiskEntry, from: Int, to: Int)
    /// Chains that share clusters. Chains that meet stay together from there on, so
    /// every owner shares at least one cluster with all the others. `clusters` are
    /// those used by two owners or more, ascending.
    case crossLink(owners: [ScanDiskSharedOwner], clusters: [Int])
    /// The chain has more clusters than the file size needs.
    case chainTooLong(entry: ScanDiskEntry, size: Int, neededClusters: Int, actualClusters: Int)
    /// The chain has fewer clusters than the file size needs.
    case chainTooShort(entry: ScanDiskEntry, size: Int, neededClusters: Int, actualClusters: Int)
    /// Clusters in use that belong to no file or directory.
    case lostChain(ScanDiskChain)
    /// Like `lostChain`, but ownership is incomplete, so the clusters may belong
    /// to something the check could not read.
    case unattributedChain(ScanDiskChain)

    // MARK: Directory entries

    /// `rawName` are the 11 name bytes as stored.
    case invalidName(entry: ScanDiskEntry, rawName: [UInt8])
    /// Both a volume label and a directory. Its chain is not followed.
    case labelDirectory(entry: ScanDiskEntry, firstCluster: Int)
    /// A volume label with a first cluster or a size. Its chain is not followed.
    case labelWithData(entry: ScanDiskEntry, firstCluster: Int, size: Int)
    /// Attribute bits 6 or 7 are set.
    case reservedAttributes(entry: ScanDiskEntry, attributes: UInt8)
    case directoryWithSize(entry: ScanDiskEntry, size: Int)
    case directoryTooDeep(entry: ScanDiskEntry)
    /// Dates no calendar has; nil for a field that is valid or absent.
    case invalidDate(entry: ScanDiskEntry, created: DosDateTime?, modified: DosDateTime?)

    /// A `.` or `..` without the directory attribute.
    case dotNotDirectory(directory: ScanDiskEntry, dot: ScanDiskDot, slot: Int)
    case dotMissing(directory: ScanDiskEntry, dot: ScanDiskDot)
    /// A `.` or `..` where none belongs, including any in the root.
    case dotMisplaced(directory: ScanDiskEntry?, dot: ScanDiskDot, slot: Int)
    /// `expected` is 0 for the `..` of a directory in the root.
    case dotWrongCluster(directory: ScanDiskEntry, dot: ScanDiskDot, slot: Int, actual: Int, expected: Int)

    /// A run of long name entries that form no valid name.
    case orphanLongName(directory: ScanDiskEntry?, slots: [Int])
    /// A complete long name whose checksum does not match the entry behind it.
    case longNameChecksumMismatch(entry: ScanDiskEntry, slots: [Int])

    public var severity: ScanDiskSeverity {
        switch self {
        case .bootMediaMismatch, .fatMediaMismatch, .reservedAttributes, .directoryWithSize, .invalidDate,
             .invalidName:
            .notice
        case .imageSizeMismatch, .unsupportedFormat, .bootGeometryMismatch, .fatCopiesDiffer,
             .invalidLink, .chainLoop, .crossLink, .chainTooLong, .chainTooShort, .lostChain,
             .unattributedChain, .labelDirectory, .labelWithData, .directoryTooDeep,
             .dotNotDirectory, .dotMissing, .dotMisplaced, .dotWrongCluster,
             .orphanLongName, .longNameChecksumMismatch:
            .error
        }
    }

    /// The data clusters the finding is about, for showing it on a map.
    public var clusters: [Int] {
        switch self {
        case .fatCopiesDiffer(let entries, _): entries.filter { $0 >= 2 }
        case .invalidLink(_, let from, let target, let fault):
            (from.map { [$0] } ?? []) + (fault == .outOfRange ? [] : [target])
        case .chainLoop(_, let from, let to): from == to ? [from] : [from, to]
        case .crossLink(_, let clusters): clusters
        case .lostChain(let chain), .unattributedChain(let chain): chain.clusters
        default: []
        }
    }

    /// Whether the finding speaks against the FAT copy it was made with; see
    /// `ScanDiskAnalysis.isFATConsistent`.
    var concernsFAT: Bool {
        switch self {
        case .invalidLink, .chainLoop, .crossLink, .lostChain, .unattributedChain, .chainTooLong, .chainTooShort:
            true
        default:
            false
        }
    }
}
