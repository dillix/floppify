import Foundation
import Testing
@testable import FloppifyCore

/// Writes optimized images for checking with other tools. Runs only when
/// `FLOPPIFY_FSCK_DIR` names a directory.
@Suite struct DefragFsckImageTests {
    private static let directory = ProcessInfo.processInfo.environment["FLOPPIFY_FSCK_DIR"]

    @Test(.enabled(if: directory != nil), arguments: FloppyFormat.allCases)
    func writeImages(format: FloppyFormat) throws {
        let output = URL(fileURLWithPath: try #require(Self.directory))
        for (index, free) in [0, 1, 7, 20].enumerated() {
            for stepSize in [1, 8] {
                var builder = Fat12Builder.scattered(format, seed: UInt64(index) + 500, pool: Array(2 ..< 90), free: free, bad: index)
                // The label of the root directory, or fsck.fat reports the difference.
                builder.bytes.replaceSubrange(0x2B ..< 0x36, with: Array("DEFRAG TEST".utf8))
                let name = "defrag-\(format == .hd1440 ? "1440" : "720")-\(free)-\(stepSize)"
                try defrag(builder, stepSize: stepSize).optimizedImage
                    .write(to: output.appendingPathComponent(name).appendingPathExtension("img"))
            }
        }
    }
}
