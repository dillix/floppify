import Foundation
import Testing
@testable import FloppifyCore

private final class Outcome: @unchecked Sendable {
    var error: (any Error)?
}

/// Runs `body` on a thread with half the stack secondary threads get on macOS,
/// so that running out crashes here too.
private func onSmallStack(_ body: @escaping @Sendable () throws -> Void) throws {
    let outcome = Outcome()
    let done = DispatchSemaphore(value: 0)
    let thread = Thread {
        do { try body() } catch { outcome.error = error }
        done.signal()
    }
    thread.stackSize = 256 * 1024
    thread.start()
    done.wait()
    if let error = outcome.error { throw error }
}

@Suite struct Fat12SmallStackTests {
    /// The deepest tree the parser accepts, through every operation on trees.
    @Test func deepestTreeNeedsLittleStack() throws {
        try withScratchDirectory { scratch in
            var node = folderNode("D", [fileNode("F"), fileNode("._F")])
            for _ in 1 ..< Fat12DirectoryReader.maxDepth { node = folderNode("D", [node]) }
            let tree = node
            try onSmallStack {
                var image = Fat12Builder().data
                _ = try Fat12FileAdder.add([tree], to: "", in: &image, naming: .long, timeZone: utc)
                _ = try Fat12FileAdder.add([tree], to: "", in: &image, naming: .long, overwrite: true, timeZone: utc)
                _ = Fat12Volume.parse(image)
                let extracted = try Fat12Extractor.extract([""], from: image, timeZone: utc)
                try HostTreeWriter.write(extracted.nodes, to: scratch)
                _ = try HostTreeReader.read([scratch.appendingPathComponent("D")], skippingMacJunk: false)
                _ = try JunkCleaner.clean(&image)
                _ = try Fat12FileDeleter.delete(["D"], in: &image)
            }
        }
    }
}
