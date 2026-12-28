import Foundation

/// Checks a FAT12 volume image for damage. Never changes anything.
public enum ScanDiskChecker {
    /// Safe on arbitrary bytes.
    public static func check(_ image: Data) -> ScanDiskResult {
        let bytes = [UInt8](image)
        // The parser decides what is a readable volume, so that the check accepts
        // exactly what the file operations accept.
        switch Fat12Volume.parse(bytes) {
        case .notFAT12(let rejection): return .notFAT12(rejection)
        case .damaged(.truncated(let expected, let actual)):
            return .truncated(expectedBytes: expected, actualBytes: actual)
        case .volume(let volume): return .checked(report(bytes, volume.geometry))
        }
    }

    private static func report(_ bytes: [UInt8], _ geometry: Fat12Geometry) -> ScanDiskReport {
        let format = FloppyFormat(byteCount: bytes.count)
        let difference = fatDifference(bytes, geometry)
        var findings = bootFindings(bytes, geometry, format)
        if let difference { findings.append(difference) }
        let media = (0 ..< geometry.fatCount).map { bytes[geometry.fatOffset(copy: $0)] }
        if media.contains(where: { $0 != geometry.mediaByte }) {
            findings.append(.fatMediaMismatch(boot: geometry.mediaByte, copies: media))
        }
        let copies = Array(0 ..< geometry.fatCount)
        return ScanDiskReport(
            geometry: geometry, format: format, volumeFindings: findings,
            analyses: (difference == nil ? [copies] : copies.map { [$0] }).map {
                ScanDiskTreeWalker.analyze(bytes, geometry, copies: $0)
            }
        )
    }

    /// Only what contradicts the image is reported. Unusual cluster, FAT or root
    /// directory sizes are legal as long as they are consistent, which
    /// `Fat12Geometry` has checked.
    private static func bootFindings(
        _ bytes: [UInt8], _ geometry: Fat12Geometry, _ format: FloppyFormat?
    ) -> [ScanDiskFinding] {
        var findings: [ScanDiskFinding] = []
        let declared = geometry.totalSectors * Fat12Geometry.bytesPerSector
        if declared != bytes.count {
            findings.append(.imageSizeMismatch(declaredBytes: declared, actualBytes: bytes.count))
        }
        guard let format else { return findings + [.unsupportedFormat(actualBytes: bytes.count)] }
        for (field, offset, expected) in [
            (ScanDiskBootField.sectorsPerTrack, 0x18, format.sectorsPerTrack), (.heads, 0x1A, format.heads),
        ] where bytes.uint16(at: offset) != expected {
            findings.append(.bootGeometryMismatch(field: field, declared: bytes.uint16(at: offset), expected: expected))
        }
        let media: UInt8 = switch format {
        case .dd720: 0xF9
        case .hd1440: 0xF0
        }
        if geometry.mediaByte != media {
            findings.append(.bootMediaMismatch(declared: geometry.mediaByte, expected: media))
        }
        return findings
    }

    /// Nil if there is one FAT or both are byte-identical, unused space included:
    /// the file operations refuse any difference.
    private static func fatDifference(_ bytes: [UInt8], _ geometry: Fat12Geometry) -> ScanDiskFinding? {
        guard geometry.fatCount == 2 else { return nil }
        let size = geometry.sectorsPerFAT * Fat12Geometry.bytesPerSector
        let (first, second) = (geometry.fatOffset(copy: 0), geometry.fatOffset(copy: 1))
        guard bytes[first ..< first + size] != bytes[second ..< second + size] else { return nil }

        let (one, other) = (Fat12Table(geometry, copy: 0), Fat12Table(geometry, copy: 1))
        let count = geometry.clusters.upperBound
        let entries = (0 ..< count).filter { one.entry($0, in: bytes) != other.entry($0, in: bytes) }
        // An odd number of entries leaves half of its last byte unused.
        let used = count * 3 / 2
        let halfDiffers = count % 2 == 1 && (bytes[first + used] ^ bytes[second + used]) & 0xF0 != 0
        let rest = (used + count % 2) ..< size
        let restDiffers = rest.contains { bytes[first + $0] != bytes[second + $0] }
        return .fatCopiesDiffer(entries: entries, unusedBytesDiffer: halfDiffers || restDiffers)
    }
}
