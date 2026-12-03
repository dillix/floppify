/// Collects the long name entries that precede a short entry.
struct LongNameAssembler {
    private static let maxEntries = 20

    private var units: [UInt16] = []
    private var checksum: UInt8 = 0
    /// Sequence number the next long name entry must have.
    private var next = 0
    private(set) var offsets: [Int] = []
    /// Set once entries had to be dropped because they do not form a valid set.
    private(set) var foundOrphans = false

    mutating func add(_ slot: Fat12DirectorySlot) {
        let raw = slot.raw
        let sequence = Int(raw[0] & 0x1F)
        if raw[0] & 0x40 != 0 {
            discard()
            guard (1 ... Self.maxEntries).contains(sequence), raw[0] & 0xA0 == 0, raw[12] == 0 else {
                foundOrphans = true
                return
            }
            checksum = raw[13]
        } else if offsets.isEmpty || raw[0] != next || raw[13] != checksum || raw[12] != 0 {
            discard()
            foundOrphans = true
            return
        }
        let positions = [1, 3, 5, 7, 9, 14, 16, 18, 20, 22, 24, 28, 30]
        units.insert(contentsOf: positions.map { UInt16(raw.uint16(at: $0)) }, at: 0)
        offsets.append(slot.offset)
        next = sequence - 1
    }

    /// Drops any pending entries.
    mutating func discard() {
        if !offsets.isEmpty { foundOrphans = true }
        units = []
        offsets = []
        next = 0
    }

    /// The long name belonging to the short entry `slot`, with the offsets of its
    /// entries. Nil if the set is incomplete, its checksum differs or the name is
    /// malformed.
    mutating func take(for slot: Fat12DirectorySlot) -> (name: String, offsets: [Int])? {
        guard !offsets.isEmpty, next == 0, checksum == Self.checksum(of: slot.nameBytes) else {
            discard()
            return nil
        }
        let name = units.prefix { $0 != 0 }
        guard !name.isEmpty, !name.contains(0xFFFF) else {
            discard()
            return nil
        }
        // Unpaired surrogates become U+FFFD.
        let result = (String(decoding: name, as: UTF16.self), offsets)
        units = []
        offsets = []
        return result
    }

    static func checksum(of shortName: [UInt8]) -> UInt8 {
        shortName.reduce(0) { sum, byte in (sum >> 1 | sum << 7) &+ byte }
    }
}
