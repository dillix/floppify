/// Builds the long name entries that precede a short entry.
enum Fat12LongName {
    static let unitsPerEntry = 13
    private static let positions = [1, 3, 5, 7, 9, 14, 16, 18, 20, 22, 24, 28, 30]

    static func entryCount(units: Int) -> Int {
        (units + unitsPerEntry - 1) / unitsPerEntry
    }

    /// The entries in the order they are stored. `name` has 1 to 255 units.
    static func entries(_ name: String, shortName: [UInt8]) -> [[UInt8]] {
        var units = Array(name.utf16)
        let count = entryCount(units: units.count)
        // Terminator and padding only if the name does not fill the last entry.
        if units.count < count * unitsPerEntry { units.append(0) }
        units += repeatElement(0xFFFF, count: count * unitsPerEntry - units.count)
        let checksum = LongNameAssembler.checksum(of: shortName)
        return (1 ... count).reversed().map { sequence in
            var raw = [UInt8](repeating: 0, count: Fat12Geometry.directoryEntrySize)
            raw[0] = UInt8(sequence) | (sequence == count ? 0x40 : 0)
            raw[11] = 0x0F
            raw[13] = checksum
            for (index, position) in positions.enumerated() {
                raw.setUInt16(units[(sequence - 1) * unitsPerEntry + index], at: position)
            }
            return raw
        }
    }
}
