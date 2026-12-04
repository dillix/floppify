import Foundation
import Testing
@testable import FloppifyCore

@Suite struct ImageFileTests {
    private struct Failure: Error {}

    private func withImage(_ body: (URL, URL, Data) throws -> Void) throws {
        try withScratchDirectory { directory in
            let url = directory.appendingPathComponent("disk.img")
            let original = Fat12Builder().data
            try original.write(to: url)
            try body(url, directory, original)
        }
    }

    private func expectUntouched(_ url: URL, _ directory: URL, _ original: Data) throws {
        let contents = try Data(contentsOf: url)
        #expect(contents == original)
        let names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        #expect(names == ["disk.img"])
    }

    private func permissions(_ url: URL) throws -> Int {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        return (attributes[.posixPermissions] as? NSNumber)?.intValue ?? -1
    }

    @Test func replacesTheFileAndKeepsPermissions() throws {
        try withImage { url, directory, _ in
            try FileManager.default.setAttributes([.posixPermissions: 0o640], ofItemAtPath: url.path)
            let report = try ImageFile.edit(at: url) { image in
                try Fat12FileAdder.add([fileNode("A")], to: "", in: &image, naming: .long)
            }
            #expect(report.added.map(\.stored) == ["A"])
            let contents = try Data(contentsOf: url)
            #expect(try volume(contents).root.map(\.name) == ["A"])
            let mode = try permissions(url)
            #expect(mode == 0o640)
            let names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
            #expect(names == ["disk.img"])
        }
    }

    @Test func failingOperationLeavesTheOriginal() throws {
        try withImage { url, directory, original in
            #expect(throws: Failure.self) {
                try ImageFile.edit(at: url) { image in
                    image[0] = 0
                    throw Failure()
                }
            }
            #expect(throws: Fat12EditError.notFound(path: "NO")) {
                try ImageFile.edit(at: url) { try Fat12FileDeleter.delete(["NO"], in: &$0) }
            }
            try expectUntouched(url, directory, original)
        }
    }

    @Test func failingReplacementLeavesTheOriginalAndNoTemporaryFile() throws {
        try withImage { url, directory, original in
            #expect(throws: ImageFileError.writeFailed(path: url.path)) {
                try ImageFile.edit(at: url, replace: { _, _ in throw Failure() }) { $0[0] = 0 }
            }
            try expectUntouched(url, directory, original)
        }
    }

    @Test func readOnlyImageIsRefused() throws {
        try withImage { url, directory, original in
            try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: url.path)
            var ran = false
            #expect(throws: ImageFileError.notWritable(path: url.path)) {
                try ImageFile.edit(at: url) { _ in ran = true }
            }
            #expect(!ran)
            try expectUntouched(url, directory, original)
        }
    }

    @Test func symlinkStaysASymlink() throws {
        try withImage { url, directory, _ in
            let link = directory.appendingPathComponent("link.img")
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: url)
            try ImageFile.edit(at: link) { $0[0] = 0 }
            #expect(HostFileKind.attributes(of: link).kind == .symlink)
            let contents = try Data(contentsOf: url)
            #expect(contents.first == 0)
        }
    }

    @Test func missingFileAndDirectoryAreRefused() throws {
        try withScratchDirectory { directory in
            for url in [directory, directory.appendingPathComponent("none")] {
                #expect(throws: ImageFileError.unreadable(path: url.path)) {
                    try ImageFile.edit(at: url) { _ in }
                }
            }
        }
    }
}
