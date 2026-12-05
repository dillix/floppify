/// An 8.3 name as base and extension of ASCII characters.
struct Fat12ShortName: Equatable {
    private static let punctuation = Set<Unicode.Scalar>("!#$%&'()-@^_`{}~".unicodeScalars)
    private static let devices: Set<String> = [
        "CON", "PRN", "AUX", "NUL", "COM1", "COM2", "COM3", "COM4", "LPT1", "LPT2", "LPT3", "LPT4",
    ]
    /// Highest `~N` suffix.
    static let suffixLimit = 999_999

    let base: [UInt8]
    let ext: [UInt8]

    /// The 11 bytes stored in a directory entry.
    var bytes: [UInt8] {
        base + [UInt8](repeating: 0x20, count: 8 - base.count)
            + ext + [UInt8](repeating: 0x20, count: 3 - ext.count)
    }

    /// `BASE.EXT`.
    var text: String {
        let name = String(decoding: base, as: UTF8.self)
        return ext.isEmpty ? name : "\(name).\(String(decoding: ext, as: UTF8.self))"
    }

    private init(base: [UInt8], ext: [UInt8]) {
        self.base = base
        self.ext = ext
    }

    /// Nil unless `name` is already a valid uppercase 8.3 name.
    init?(exactly name: String) {
        let parts = name.unicodeScalars.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count <= 2, (1 ... 8).contains(parts[0].count),
              parts.count == 1 || (1 ... 3).contains(parts[1].count),
              parts.allSatisfy({ $0.allSatisfy(Self.isAllowed) })
        else { return nil }
        base = parts[0].map { UInt8($0.value) }
        ext = parts.count == 2 ? parts[1].map { UInt8($0.value) } : []
    }

    /// The closest 8.3 name: spaces and extra dots dropped, other invalid
    /// characters replaced by `_`, parts truncated. Nil if nothing remains.
    static func approximating(_ name: String) -> Fat12ShortName? {
        var scalars = Array(name.unicodeScalars)
        while let first = scalars.first, first == "." || first == " " { scalars.removeFirst() }
        while let last = scalars.last, last == "." || last == " " { scalars.removeLast() }
        let dot = scalars.lastIndex(of: ".")
        func map(_ part: ArraySlice<Unicode.Scalar>, limit: Int) -> [UInt8] {
            Array(part.filter { $0 != "." && $0 != " " }.prefix(limit).map { scalar -> UInt8 in
                // Non-ASCII is replaced before uppercasing, so nothing folds into ASCII.
                guard scalar.isASCII else { return 0x5F }
                let byte = uppercaseASCII(UInt8(scalar.value))
                return isAllowed(Unicode.Scalar(byte)) ? byte : 0x5F
            })
        }
        let base = map(scalars[..<(dot ?? scalars.endIndex)], limit: 8)
        guard !base.isEmpty else { return nil }
        let ext = dot.map { map(scalars[($0 + 1)...], limit: 3) } ?? []
        return Fat12ShortName(base: base, ext: ext)
    }

    /// `BASE~N.EXT`, the base shortened to fit.
    func numbered(_ number: Int) -> Fat12ShortName {
        let suffix = Array("~\(number)".utf8)
        return Fat12ShortName(base: base.prefix(8 - suffix.count) + suffix, ext: ext)
    }

    /// The first numbered form that is free.
    func firstFreeNumbered(isTaken: (Fat12ShortName) -> Bool) -> Fat12ShortName? {
        for number in 1 ... Self.suffixLimit {
            let candidate = numbered(number)
            if !isTaken(candidate) { return candidate }
        }
        return nil
    }

    /// A base with `_` appended, to escape a device name.
    var escapingDevice: Fat12ShortName {
        Self.isDeviceName(text) ? Fat12ShortName(base: base + [0x5F], ext: ext) : self
    }

    /// Whether DOS would open a device instead of a file of this name.
    static func isDeviceName(_ name: String) -> Bool {
        var stem = name.unicodeScalars.prefix { $0 != "." }.map { $0 }
        while stem.last == " " { stem.removeLast() }
        guard stem.allSatisfy(\.isASCII) else { return false }
        return devices.contains(String(decoding: stem.map { uppercaseASCII(UInt8($0.value)) }, as: UTF8.self))
    }

    static func uppercaseASCII(_ byte: UInt8) -> UInt8 {
        (0x61 ... 0x7A).contains(byte) ? byte - 0x20 : byte
    }

    private static func isAllowed(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar {
        case "A" ... "Z", "0" ... "9": true
        default: punctuation.contains(scalar)
        }
    }
}
