/// Code page 437, used to show short names and labels.
enum CP437 {
    private static let high = Array(
        "ÇüéâäàåçêëèïîìÄÅÉæÆôöòûùÿÖÜ¢£¥₧ƒáíóúñÑªº¿⌐¬½¼¡«»░▒▓│┤╡╢╖╕╣║╗╝╜╛┐└┴┬├─┼╞╟╚╔╩╦╠═╬╧╨╤╥╙╘╒╓╫╪┘┌█▄▌▐▀αßΓπΣσµτΦΘΩδ∞φε∩≡±≥≤⌠⌡÷≈°∙·√ⁿ²■\u{A0}"
    )

    /// Control bytes become U+FFFD.
    static func string(_ bytes: some Sequence<UInt8>) -> String {
        String(bytes.map { byte -> Character in
            switch byte {
            case 0x20 ..< 0x7F: Character(UnicodeScalar(byte))
            case 0x80...: high[Int(byte) - 0x80]
            default: "\u{FFFD}"
            }
        })
    }

    /// `string` without trailing spaces.
    static func trimmed(_ bytes: some Sequence<UInt8>) -> String {
        var text = string(bytes)
        while text.hasSuffix(" ") { text.removeLast() }
        return text
    }
}
