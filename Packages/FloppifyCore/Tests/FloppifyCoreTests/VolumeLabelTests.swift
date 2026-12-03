import Testing
@testable import FloppifyCore

@Suite struct VolumeLabelTests {
    @Test(arguments: [
        ("games", "GAMES      "), ("A", "A          "), ("MY DISK #1", "MY DISK #1 "),
        ("abcdefghijk", "ABCDEFGHIJK"), ("!#$%&'()-@^", "!#$%&'()-@^"), ("_`{}~", "_`{}~      "),
    ])
    func valid(text: String, stored: String) throws {
        #expect(try VolumeLabel(text).bytes == Array(stored.utf8))
    }

    @Test(arguments: [
        ("", VolumeLabelError.empty), ("TWELVE CHARS", .tooLong), (" X", .leadingSpace),
        ("A.B", .invalidCharacter(".")), ("A*", .invalidCharacter("*")), ("A?", .invalidCharacter("?")),
        ("A/B", .invalidCharacter("/")), ("A\\B", .invalidCharacter("\\")), ("A\"", .invalidCharacter("\"")),
        ("A\tB", .invalidCharacter("\t")), ("ДИСК", .invalidCharacter("Д")), ("é", .invalidCharacter("é")),
    ])
    func invalid(text: String, error: VolumeLabelError) {
        #expect(throws: error) { try VolumeLabel(text) }
    }
}
