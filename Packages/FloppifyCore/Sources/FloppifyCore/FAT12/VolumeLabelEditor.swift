import Foundation

/// Changes the volume label in place.
///
/// Only the 11 label bytes of the extended BPB (if there is one) and the root
/// label entry are touched. Without a label entry one is created in the first
/// free root slot. Works on volumes with FAT damage, as the FAT is not used.
public enum VolumeLabelEditor {
    /// `timestamp` dates a newly created entry.
    public static func setLabel(
        _ label: VolumeLabel, in image: inout Data, timestamp: DosDateTime = .now()
    ) throws(Fat12EditError) -> ImageModification {
        try Fat12Edit.apply(to: &image) { bytes, volume throws(Fat12EditError) in
            let offsets = volume.geometry.rootSlotOffsets
            if let offset = labelOffset(bytes, offsets) {
                bytes.replaceSubrange(offset ..< offset + VolumeLabel.length, with: label.bytes)
            } else {
                try createEntry(label, timestamp: timestamp, in: &bytes, offsets)
            }
            if bytes[0x26] == 0x29 {
                bytes.replaceSubrange(0x2B ..< 0x2B + VolumeLabel.length, with: label.bytes)
            }
        }.modification
    }

    private static func labelOffset(_ bytes: [UInt8], _ offsets: [Int]) -> Int? {
        for offset in offsets {
            let slot = Fat12DirectorySlot(bytes, at: offset)
            if slot.isEnd { break }
            if slot.isVolumeLabel { return offset }
        }
        return nil
    }

    private static func createEntry(
        _ label: VolumeLabel, timestamp: DosDateTime, in bytes: inout [UInt8], _ offsets: [Int]
    ) throws(Fat12EditError) {
        guard let index = offsets.firstIndex(where: { Fat12DirectorySlot(bytes, at: $0).isFree }) else {
            throw .rootDirectoryFull
        }
        let offset = offsets[index]
        // Taking the end marker must not bring stale slots behind it to life.
        if Fat12DirectorySlot(bytes, at: offset).isEnd, index + 1 < offsets.count {
            bytes[offsets[index + 1]] = 0
        }
        bytes.replaceSubrange(
            offset ..< offset + Fat12Geometry.directoryEntrySize,
            with: Fat12DirectorySlot.labelEntry(label, timestamp: timestamp)
        )
    }
}
