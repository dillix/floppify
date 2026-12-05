import Foundation

/// An input name as the chosen naming mode will store it, before collisions are
/// resolved.
struct Fat12RequestedName {
    static let maxUnits = 255
    private static let forbidden = Set<Unicode.Scalar>("\\/:*?\"<>|".unicodeScalars)

    let mode: Fat12NamingMode
    /// The name this input asks for: the long name, or the 8.3 name in `dos83`.
    let text: String
    /// The short name to try first.
    let short: Fat12ShortName
    /// False if `short` differs from the input in more than case, so it must not
    /// be taken as the input's own name.
    let isFaithful: Bool

    /// True if no long name entries are needed.
    var isShortOnly: Bool { mode == .dos83 || Fat12ShortName(exactly: text) != nil }

    init(_ name: String, mode: Fat12NamingMode) throws(Fat12NameIssue) {
        // macOS hands out decomposed names.
        let composed = name.precomposedStringWithCanonicalMapping
        self.mode = mode
        let upper = String(decoding: composed.utf8.map(Fat12ShortName.uppercaseASCII), as: UTF8.self)
        let caseOnly = Fat12ShortName(exactly: upper)
        switch mode {
        case .dos83:
            if let caseOnly, !Fat12ShortName.isDeviceName(upper) {
                short = caseOnly
                isFaithful = true
            } else {
                guard let approximation = Fat12ShortName.approximating(composed) else { throw .empty }
                short = approximation.escapingDevice
                isFaithful = false
            }
            text = short.text
        case .long:
            try Self.validate(composed)
            text = composed
            if let caseOnly {
                short = caseOnly
                isFaithful = true
            } else {
                // Fails only for names made of dots and spaces.
                guard let approximation = Fat12ShortName.approximating(composed) else { throw .empty }
                short = approximation
                isFaithful = false
            }
        }
    }

    private static func validate(_ name: String) throws(Fat12NameIssue) {
        guard !name.isEmpty else { throw .empty }
        guard name != ".", name != ".." else { throw .dotName }
        for scalar in name.unicodeScalars {
            // U+FFFF is padding on disk; U+FFFD is how the parser shows damaged names.
            if scalar.value < 0x20 || scalar.value == 0x7F || scalar.value == 0xFFFF
                || scalar.value == 0xFFFD || forbidden.contains(scalar) {
                throw .forbiddenCharacter(Character(scalar))
            }
        }
        if name.unicodeScalars.last == "." || name.unicodeScalars.last == " " { throw .trailingDotOrSpace }
        guard name.utf16.count <= maxUnits else { throw .tooLong(units: name.utf16.count) }
        guard !Fat12ShortName.isDeviceName(name) else { throw .reservedDeviceName }
    }
}
