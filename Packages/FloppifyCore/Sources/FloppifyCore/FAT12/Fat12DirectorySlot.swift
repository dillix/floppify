/// One raw 32-byte directory slot.
struct Fat12DirectorySlot {
    static let deletedMarker: UInt8 = 0xE5

    /// Byte offset in the volume.
    let offset: Int
    let raw: [UInt8]

    init(_ bytes: [UInt8], at offset: Int) {
        self.offset = offset
        raw = Array(bytes[offset ..< offset + Fat12Geometry.directoryEntrySize])
    }

    /// No entry here or anywhere after.
    var isEnd: Bool { raw[0] == 0 }
    var isDeleted: Bool { raw[0] == Self.deletedMarker }
    var isFree: Bool { isEnd || isDeleted }
    var attributes: Fat12Attributes { Fat12Attributes(rawValue: raw[11]) }
    /// The FAT test: directory and archive bits clear, bits 6 and 7 ignored.
    var isLongName: Bool { raw[11] & 0x3F == 0x0F }

    /// The only test for a volume label entry. Long name entries (0x0F) have the
    /// volume bit set too and must not match, nor may a directory.
    var isVolumeLabel: Bool {
        !isFree && !isLongName && attributes.contains(.volumeLabel) && !attributes.contains(.directory)
    }

    /// An entry claiming to be both a volume label and a directory.
    var isLabelDirectory: Bool {
        !isFree && !isLongName && attributes.isSuperset(of: [.volumeLabel, .directory])
    }

    var isDotEntry: Bool {
        raw[0] == 0x2E && (raw[1] == 0x20 || raw[1] == 0x2E) && raw[2 ..< 11].allSatisfy { $0 == 0x20 }
    }

    var nameBytes: [UInt8] { Array(raw[0 ..< 11]) }
    var firstCluster: Int { raw.uint16(at: 26) }
    var size: Int { raw.uint32(at: 28) }

    /// `BASE.EXT`, honoring the lowercase flags Windows NT stores at offset 12.
    var shortName: String {
        var base = Array(raw[0 ..< 8])
        if base[0] == 0x05 { base[0] = Self.deletedMarker }
        var name = CP437.trimmed(base)
        var ext = CP437.trimmed(raw[8 ..< 11])
        if raw[12] & 0x08 != 0 { name = name.lowercased() }
        if raw[12] & 0x10 != 0 { ext = ext.lowercased() }
        return ext.isEmpty ? name : "\(name).\(ext)"
    }

    /// A new volume label entry; every field but name, attribute and time is zero.
    static func labelEntry(_ label: VolumeLabel, timestamp: DosDateTime) -> [UInt8] {
        var raw = label.bytes + [UInt8](repeating: 0, count: Fat12Geometry.directoryEntrySize - label.bytes.count)
        raw[11] = Fat12Attributes.volumeLabel.rawValue
        raw.setUInt16(timestamp.rawTime, at: 22)
        raw.setUInt16(timestamp.rawDate, at: 24)
        return raw
    }

    /// A new short entry. Creation and access fields stay zero, as in DOS, and
    /// so do the lowercase flags.
    static func entry(
        _ name: [UInt8], attributes: Fat12Attributes, cluster: Int, size: Int, modified: DosDateTime
    ) -> [UInt8] {
        var raw = name + [UInt8](repeating: 0, count: Fat12Geometry.directoryEntrySize - name.count)
        raw[11] = attributes.rawValue
        raw.setUInt16(modified.rawTime, at: 22)
        raw.setUInt16(modified.rawDate, at: 24)
        raw.setUInt16(UInt16(truncatingIfNeeded: cluster), at: 26)
        raw.setUInt32(UInt32(truncatingIfNeeded: size), at: 28)
        return raw
    }

    var modified: DosDateTime? { timestamp(date: 24, time: 22) }
    var created: DosDateTime? { timestamp(date: 16, time: 14) }

    private func timestamp(date: Int, time: Int) -> DosDateTime? {
        let rawDate = UInt16(raw.uint16(at: date))
        guard rawDate != 0 else { return nil }
        return DosDateTime(rawDate: rawDate, rawTime: UInt16(raw.uint16(at: time)))
    }
}
