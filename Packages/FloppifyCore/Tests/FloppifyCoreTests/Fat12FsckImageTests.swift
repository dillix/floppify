import Foundation
import Testing
@testable import FloppifyCore

/// Writes images produced by the file operations, for checking with other
/// tools. Runs only when `FLOPPIFY_FSCK_DIR` names a directory.
@Suite struct Fat12FsckImageTests {
    private static let directory = ProcessInfo.processInfo.environment["FLOPPIFY_FSCK_DIR"]

    @Test(.enabled(if: directory != nil), arguments: FloppyFormat.allCases, [Fat12NamingMode.dos83, .long])
    func writeImages(format: FloppyFormat, naming: Fat12NamingMode) throws {
        let output = URL(fileURLWithPath: try #require(Self.directory))
        let prefix = "\(format == .hd1440 ? "1440" : "720")-\(naming == .long ? "long" : "dos83")"
        func save(_ image: Data, _ step: String) throws {
            try image.write(to: output.appendingPathComponent("\(prefix)-\(step).img"))
        }

        var image = BlankImage.make(format: format)
        try addChecked((0 ..< 20).map { fileNode("A rather long file name \($0).text", 700 * $0) }, &image,
                       naming: naming)
        try addChecked([folderNode("Sub Folder", (0 ..< 40).map { fileNode("inner file \($0)", 100) }),
                        fileNode("gen.py", 3000), fileNode("EMPTY", 0), fileNode("😀.txt", 10)],
                       &image, naming: naming)
        try save(image, "add")
        _ = try Fat12FileAdder.makeDirectory("New Folder", in: &image, naming: naming)
        let inner = naming == .long ? "New Folder/Deeper One" : "NEWFOLDE/Deeper One"
        _ = try Fat12FileAdder.makeDirectory(inner, in: &image, naming: naming)
        try expectSound(image)
        try save(image, "mkdir")
        let parsed = try volume(image)
        let victims = parsed.root.enumerated().filter { $0.offset % 3 == 0 }.map(\.element.name)
        _ = try Fat12FileDeleter.delete(victims, in: &image)
        try expectSound(image)
        try save(image, "delete")
        // Into the holes left behind, so that some files are fragmented.
        try addChecked([fileNode("after delete.bin", 60_000), fileNode("one more", 5)], &image, naming: naming)
        try save(image, "readd")
    }
}
