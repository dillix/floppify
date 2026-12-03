/// A valid DOS volume label: 1 to 11 characters, uppercase.
public struct VolumeLabel: Equatable, Sendable {
    static let length = 11
    private static let punctuation = Set<Character>(" !#$%&'()-@^_`{}~")

    /// The 11 bytes stored on disk, space-padded.
    public let bytes: [UInt8]
    public var text: String { CP437.trimmed(bytes) }

    /// Uppercases ASCII letters. Other non-ASCII text is rejected.
    public init(_ text: String) throws(VolumeLabelError) {
        var stored: [UInt8] = []
        for character in text {
            guard let ascii = character.asciiValue,
                  character.isLetter || character.isNumber || Self.punctuation.contains(character)
            else { throw .invalidCharacter(character) }
            stored.append(ascii >= 0x61 && ascii <= 0x7A ? ascii - 0x20 : ascii)
        }
        guard !stored.isEmpty else { throw .empty }
        guard stored.count <= Self.length else { throw .tooLong }
        guard stored[0] != 0x20 else { throw .leadingSpace }
        bytes = stored + [UInt8](repeating: 0x20, count: Self.length - stored.count)
    }
}
