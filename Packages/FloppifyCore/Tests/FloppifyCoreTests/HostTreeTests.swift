import Foundation
import Testing
@testable import FloppifyCore

/// A scratch directory, removed afterwards.
func withScratchDirectory<T>(_ body: (URL) throws -> T) throws -> T {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("floppify-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: url) }
    return try body(url)
}

@Suite struct HostTreeTests {
    private let date = Date(timeIntervalSince1970: 803_219_410)

    private func file(_ name: String, _ text: String = "x") -> FileTreeNode {
        FileTreeNode(name: name, modified: date, content: .file(Data(text.utf8)))
    }

    private func folder(_ name: String, _ children: [FileTreeNode]) -> FileTreeNode {
        FileTreeNode(name: name, modified: date, content: .directory(children))
    }

    private func names(_ url: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: url.path).sorted()
    }

    @Test func roundTrip() throws {
        try withScratchDirectory { root in
            let tree = [folder("dir", [file("a.txt", "hello"), folder("sub", [])]), file("b")]
            try HostTreeWriter.write(tree, to: root)
            let read = try HostTreeReader.read([root.appendingPathComponent("dir"), root.appendingPathComponent("b")])
            #expect(read.nodes == tree)
        }
    }

    @Test func junkIsSkippedAndReported() throws {
        try withScratchDirectory { root in
            try HostTreeWriter.write([folder("d", [file(".DS_Store"), file("._a"), file("a")])], to: root)
            let url = root.appendingPathComponent("d")
            let read = try HostTreeReader.read([url])
            #expect(read.nodes.first?.content == .directory([file("a")]))
            #expect(read.skippedJunk.map { URL(fileURLWithPath: $0).lastPathComponent } == ["._a", ".DS_Store"].sorted())
            let everything = try HostTreeReader.read([url], skippingMacJunk: false)
            #expect(everything.skippedJunk == [])
            #expect(everything.nodes.first?.content == .directory([file(".DS_Store"), file("._a"), file("a")]))
        }
    }

    @Test func refusesSymlinksMissingFilesAndOversize() throws {
        try withScratchDirectory { root in
            try HostTreeWriter.write([folder("d", [file("a", "12345")])], to: root)
            let directory = root.appendingPathComponent("d")
            #expect(throws: HostTreeError.self) { try HostTreeReader.read([directory], byteLimit: 4) }
            let missing = root.appendingPathComponent("missing")
            #expect(throws: HostTreeError(path: missing.path, reason: .unreadable)) {
                try HostTreeReader.read([missing])
            }
            let link = directory.appendingPathComponent("link")
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: root)
            #expect(throws: HostTreeError.self) { try HostTreeReader.read([directory]) }
            #expect(throws: HostTreeError(path: link.path, reason: .symlink)) { try HostTreeReader.read([link]) }
        }
    }

    @Test(arguments: ["", ".", "..", "a/b", "../x", "/abs", "a\\b", "a\u{0}b"])
    func writerRefusesBadNames(name: String) throws {
        try withScratchDirectory { root in
            #expect(throws: HostTreeError.self) { try HostTreeWriter.write([file("ok"), file(name)], to: root) }
            let found = try names(root)
            #expect(found == [])
        }
    }

    @Test func existingFilesAreKeptUnlessAsked() throws {
        try withScratchDirectory { root in
            try HostTreeWriter.write([folder("d", [file("a", "old")])], to: root)
            let tree = [file("new"), folder("d", [file("a", "new")])]
            #expect(throws: HostTreeError.self) { try HostTreeWriter.write(tree, to: root) }
            let before = try names(root)
            #expect(before == ["d"])
            try HostTreeWriter.write(tree, to: root, overwrite: true)
            let replaced = try Data(contentsOf: root.appendingPathComponent("d/a"))
            #expect(replaced == Data("new".utf8))
            #expect(throws: HostTreeError.self) { try HostTreeWriter.write([file("d")], to: root, overwrite: true) }
        }
    }

    @Test(arguments: [false, true])
    func symlinkAtDestinationIsNeverFollowed(overwrite: Bool) throws {
        try withScratchDirectory { root in
            let outside = root.appendingPathComponent("outside")
            let destination = root.appendingPathComponent("destination")
            for url in [outside, destination] {
                try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
            }
            for name in ["d", "dangling"] {
                try FileManager.default.createSymbolicLink(
                    at: destination.appendingPathComponent(name),
                    withDestinationURL: name == "d" ? outside : outside.appendingPathComponent("target")
                )
            }
            for node in [folder("d", [file("a")]), file("dangling"), file("d")] {
                #expect(throws: HostTreeError.self) {
                    try HostTreeWriter.write([node], to: destination, overwrite: overwrite)
                }
            }
            let escaped = try names(outside)
            #expect(escaped == [])
        }
    }
}
