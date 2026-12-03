import Foundation

/// Generates empty, non-bootable FAT12 images with standard DOS values.
public enum BlankImage {
    static let oemName = "FLOPPIFY"

    /// A blank image of exactly `format.byteCount` bytes. `timestamp` dates the
    /// label entry and is unused without a label.
    public static func make(
        format: FloppyFormat,
        label: VolumeLabel? = nil,
        serial: UInt32 = .random(in: .min ... .max),
        timestamp: DosDateTime = .now()
    ) -> Data {
        let layout = Layout(format)
        let sector = FloppyFormat.bytesPerSector
        var bytes = [UInt8](repeating: 0, count: format.byteCount)

        bytes.replaceSubrange(0 ..< 3, with: BootStub.jump)
        bytes.replaceSubrange(3 ..< 11, with: Array(oemName.utf8))
        bytes.setUInt16(UInt16(sector), at: 0x0B)
        bytes[0x0D] = layout.sectorsPerCluster
        bytes.setUInt16(1, at: 0x0E) // reserved sectors
        bytes[0x10] = 2 // FAT copies
        bytes.setUInt16(layout.rootEntries, at: 0x11)
        bytes.setUInt16(UInt16(format.sectorCount), at: 0x13)
        bytes[0x15] = layout.media
        bytes.setUInt16(layout.sectorsPerFAT, at: 0x16)
        bytes.setUInt16(UInt16(format.sectorsPerTrack), at: 0x18)
        bytes.setUInt16(UInt16(format.heads), at: 0x1A)
        bytes[0x26] = 0x29 // the next three fields are present
        bytes.setUInt32(serial, at: 0x27)
        bytes.replaceSubrange(0x2B ..< 0x36, with: label?.bytes ?? Array("NO NAME    ".utf8))
        bytes.replaceSubrange(0x36 ..< 0x3E, with: Array("FAT12   ".utf8))
        bytes.replaceSubrange(BootStub.codeOffset ..< BootStub.signatureOffset, with: BootStub.codeArea)
        bytes[510] = 0x55
        bytes[511] = 0xAA

        // Both FATs start with the media byte and an end-of-chain mark.
        for copy in 0 ..< 2 {
            let fat = (1 + copy * Int(layout.sectorsPerFAT)) * sector
            bytes.replaceSubrange(fat ..< fat + 3, with: [layout.media, 0xFF, 0xFF])
        }

        if let label {
            let root = (1 + 2 * Int(layout.sectorsPerFAT)) * sector
            bytes.replaceSubrange(root ..< root + 32, with: Fat12DirectorySlot.labelEntry(label, timestamp: timestamp))
        }
        return Data(bytes)
    }

    private struct Layout {
        let sectorsPerCluster: UInt8
        let rootEntries: UInt16
        let media: UInt8
        let sectorsPerFAT: UInt16

        init(_ format: FloppyFormat) {
            switch format {
            case .dd720: (sectorsPerCluster, rootEntries, media, sectorsPerFAT) = (2, 112, 0xF9, 3)
            case .hd1440: (sectorsPerCluster, rootEntries, media, sectorsPerFAT) = (1, 224, 0xF0, 9)
            }
        }
    }
}
