import Foundation
import Testing
@testable import FloppifyCore

let utc = TimeZone(identifier: "UTC")!
/// 1995-06-15 12:30:10 UTC.
let sampleDate = Date(timeIntervalSince1970: 803_219_410)

func fileNode(_ name: String, _ size: Int = 100, modified: Date? = sampleDate) -> FileTreeNode {
    let data = Data((0 ..< size).map { UInt8(truncatingIfNeeded: $0 &* 7 &+ name.utf8.count) })
    return FileTreeNode(name: name, modified: modified, content: .file(data))
}

func folderNode(_ name: String, _ children: [FileTreeNode] = [], modified: Date? = sampleDate) -> FileTreeNode {
    FileTreeNode(name: name, modified: modified, content: .directory(children))
}

/// Adds and checks what must hold after any successful add.
@discardableResult
func addChecked(
    _ nodes: [FileTreeNode], to directory: String = "", _ image: inout Data,
    naming: Fat12NamingMode = .long, overwrite: Bool = false, sourceLocation: SourceLocation = #_sourceLocation
) throws -> Fat12AddReport {
    let before = image
    let report = try Fat12FileAdder.add(
        nodes, to: directory, in: &image, naming: naming, overwrite: overwrite, timeZone: utc
    )
    #expect(report.modification.modifiedSectors == differingSectors(before, image), sourceLocation: sourceLocation)
    try expectSound(image, sourceLocation: sourceLocation)
    return report
}

/// No problems, both FATs equal, and no cluster that is neither free nor owned.
func expectSound(_ image: Data, sourceLocation: SourceLocation = #_sourceLocation) throws {
    let parsed = try volume(image, sourceLocation: sourceLocation)
    #expect(parsed.problems == [], sourceLocation: sourceLocation)
    func owned(_ entries: [Fat12Entry]) -> Int {
        entries.reduce(0) { $0 + $1.clusters.count + owned($1.children) }
    }
    let used = owned(parsed.root) + parsed.badClusters.count
    #expect(parsed.freeClusterCount == parsed.geometry.clusterCount - used, sourceLocation: sourceLocation)
}

/// An add that must fail with `error` and leave the image alone.
func expectAddRefused(
    _ nodes: [FileTreeNode], to directory: String = "", _ image: Data, _ error: Fat12EditError,
    naming: Fat12NamingMode = .long, overwrite: Bool = false, sourceLocation: SourceLocation = #_sourceLocation
) {
    var copy = image
    #expect(throws: error, sourceLocation: sourceLocation) {
        try Fat12FileAdder.add(nodes, to: directory, in: &copy, naming: naming, overwrite: overwrite, timeZone: utc)
    }
    #expect(copy == image, sourceLocation: sourceLocation)
}

func extractAll(_ image: Data) throws -> [FileTreeNode] {
    try Fat12Extractor.extract([""], from: image, timeZone: utc).nodes
}
