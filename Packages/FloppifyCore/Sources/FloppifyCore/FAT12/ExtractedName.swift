import Foundation

/// Turns names from an untrusted image into safe host file names.
enum ExtractedName {
    static let maxBytes = 255

    /// A single path component: no separators or control characters, never
    /// empty, `.` or `..`, at most 255 UTF-8 bytes.
    static func sanitize(_ name: String) -> String {
        var scalars = String.UnicodeScalarView()
        for scalar in name.unicodeScalars {
            let isControl = scalar.value < 0x20 || (0x7F ... 0x9F).contains(scalar.value)
            scalars.append(isControl || scalar == "/" || scalar == "\\" ? "_" : scalar)
        }
        let result = String(scalars)
        switch result {
        case "", ".": return "_"
        case "..": return "__"
        default: return fit(result, suffix: "")
        }
    }

    /// `name`, numbered if needed so that it differs from every name in `taken`
    /// on a case-insensitive volume. The result is added to `taken`.
    static func unique(_ name: String, taken: inout Set<String>) -> String {
        var candidate = name
        var number = 2
        while !taken.insert(collisionKey(candidate)).inserted {
            candidate = fit(name, suffix: " (\(number))")
            number += 1
        }
        return candidate
    }

    static func collisionKey(_ name: String) -> String {
        name.precomposedStringWithCanonicalMapping.lowercased()
    }

    /// Inserts `suffix` before the extension, shortening the stem to the limit.
    private static func fit(_ name: String, suffix: String) -> String {
        var stem = Substring(name)
        var ext = Substring()
        if let dot = name.lastIndex(of: "."), dot != name.startIndex, name[dot...].utf8.count <= 32 {
            stem = name[..<dot]
            ext = name[dot...]
        }
        var scalars = stem.unicodeScalars
        while !scalars.isEmpty, String(scalars).utf8.count + suffix.utf8.count + ext.utf8.count > maxBytes {
            scalars.removeLast()
        }
        return String(scalars) + suffix + ext
    }
}
