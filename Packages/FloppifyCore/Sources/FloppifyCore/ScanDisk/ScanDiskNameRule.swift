/// Which stored 8.3 names a file or directory may have.
///
/// Looser than `Fat12ShortName`, which decides what we create: spaces inside a
/// name and high bytes occur on real disks (Windows NT writes `EA DATA. SF`).
/// Not for volume labels, where other systems store almost anything.
enum ScanDiskNameRule {
    private static let forbidden = Set("\"*+,./:;<=>?[\\]|".utf8)

    /// `name` are the 11 bytes as stored.
    static func isValid(_ name: [UInt8]) -> Bool {
        guard name[0] != 0x20 else { return false }
        return name.indices.allSatisfy { index in
            let byte = name[index]
            // A leading 0x05 stands for 0xE5, which would mark a deleted entry.
            if index == 0, byte == 0x05 { return true }
            return byte >= 0x20 && !(0x61 ... 0x7A).contains(byte) && !forbidden.contains(byte)
        }
    }
}
