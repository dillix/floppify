/// Case folding for comparing FAT names.
///
/// Swift string comparison is not used: it equates names FAT keeps apart, such
/// as `ß` and `SS` or composed and decomposed accents.
enum Fat12NameFold {
    /// UTF-16 units, uppercased only where one scalar maps to one scalar and back.
    static func fold(_ name: String) -> [UInt16] {
        var result: [UInt16] = []
        for scalar in name.unicodeScalars {
            result.append(contentsOf: Character(uppercase(scalar)).utf16)
        }
        return result
    }

    private static func uppercase(_ scalar: Unicode.Scalar) -> Unicode.Scalar {
        let upper = Array(scalar.properties.uppercaseMapping.unicodeScalars)
        guard upper.count == 1, upper[0] != scalar,
              Array(upper[0].properties.lowercaseMapping.unicodeScalars) == [scalar]
        else { return scalar }
        return upper[0]
    }
}
