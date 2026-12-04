import Foundation
import Testing
@testable import FloppifyCore

@Suite struct Fat12NamingTests {
    @Test(arguments: [
        ("readme.txt", "README.TXT", true), ("GEN.PY", "GEN.PY", true),
        ("long file name.text", "LONGFILE.TEX", false), ("a.b.c", "AB.C", false),
        (".profile", "PROFILE", false), ("файл.txt", "____.TXT", false),
        ("a+b=c.[x]", "A_B_C._X_", false), ("con.txt", "CON_.TXT", false),
        ("trail. . ", "TRAIL", false), ("ſys.com", "_YS.COM", false), ("straße", "STRA_E", false),
        ("a/b", "A_B", false),
    ])
    func dos83(input: String, stored: String, faithful: Bool) throws {
        let name = try Fat12RequestedName(input, mode: .dos83)
        #expect(name.text == stored)
        #expect(name.short.text == stored)
        #expect(name.isFaithful == faithful)
        #expect(name.isShortOnly)
    }

    @Test(arguments: ["", ".", "..", "...", " . "])
    func dos83NothingLeft(input: String) {
        #expect(throws: Fat12NameIssue.empty) { try Fat12RequestedName(input, mode: .dos83) }
    }

    @Test(arguments: [
        ("", Fat12NameIssue.empty), (".", .dotName), ("..", .dotName),
        ("a\\b", .forbiddenCharacter("\\")), ("a/b", .forbiddenCharacter("/")),
        ("a:b", .forbiddenCharacter(":")), ("a*b", .forbiddenCharacter("*")),
        ("a?b", .forbiddenCharacter("?")), ("a\"b", .forbiddenCharacter("\"")),
        ("a<b", .forbiddenCharacter("<")), ("a>b", .forbiddenCharacter(">")),
        ("a|b", .forbiddenCharacter("|")), ("a\u{1}", .forbiddenCharacter("\u{1}")),
        ("a\u{0}", .forbiddenCharacter("\u{0}")),
        ("name.", .trailingDotOrSpace), ("name ", .trailingDotOrSpace),
        ("aux", .reservedDeviceName), ("Com1.log", .reservedDeviceName),
        (String(repeating: "x", count: 256), .tooLong(units: 256)),
        (String(repeating: "😀", count: 128), .tooLong(units: 256)),
    ])
    func longRejects(input: String, issue: Fat12NameIssue) {
        #expect(throws: issue) { try Fat12RequestedName(input, mode: .long) }
    }

    @Test func longKeepsNameAndNeedsEntriesUnlessExactly83() throws {
        #expect(try Fat12RequestedName("GEN.PY", mode: .long).isShortOnly)
        let lower = try Fat12RequestedName("gen.py", mode: .long)
        #expect(!lower.isShortOnly && lower.isFaithful && lower.short.text == "GEN.PY")
        let long = try Fat12RequestedName("My Document.text", mode: .long)
        #expect(!long.isFaithful && long.short.numbered(1).text == "MYDOCU~1.TEX")
        #expect(try Fat12RequestedName("😀.txt", mode: .long).text == "😀.txt")
        // Decomposed input is stored composed.
        #expect(try Fat12RequestedName("e\u{301}", mode: .long).text.utf16.count == 1)
    }

    @Test func numberedSuffixShortensTheBase() throws {
        let short = try #require(Fat12ShortName(exactly: "ABCDEFGH.TXT"))
        #expect(short.numbered(1).text == "ABCDEF~1.TXT")
        #expect(short.numbered(10).text == "ABCDE~10.TXT")
        #expect(short.numbered(999_999).text == "A~999999.TXT")
        #expect(short.firstFreeNumbered { $0.text < "ABCDEF~3.TXT" }?.text == "ABCDEF~3.TXT")
    }

    @Test func foldingKeepsDistinctNamesApart() {
        let fold = Fat12NameFold.fold
        #expect(fold("Straße.TXT") == fold("straße.txt"))
        #expect(fold("straße") != fold("STRASSE"))
        #expect(fold("ſ") != fold("s"))
        #expect(fold("ı") != fold("i"))
        #expect(fold("\u{212A}") != fold("k"))
        #expect(fold("é") != fold("e\u{301}"))
        #expect(fold("é") == fold("É"))
    }

    @Test(arguments: [1, 12, 13, 14, 26, 255])
    func longEntriesMatchTheIndependentBuilder(length: Int) {
        let name = String(repeating: "n", count: length)
        let short = Fat12Builder.short("NNNNNN~1")
        #expect(Fat12LongName.entries(name, shortName: short)
            == Fat12Builder.longEntries(Array(name.utf16), short: short))
    }
}
