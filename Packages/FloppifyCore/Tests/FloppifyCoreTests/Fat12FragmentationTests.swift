import Foundation
import Testing
@testable import FloppifyCore

@Suite struct Fat12FragmentationTests {
    @Test func countsRuns() {
        #expect(Fat12Fragmentation.runCount([]) == 0)
        #expect(Fat12Fragmentation.runCount([5]) == 1)
        #expect(Fat12Fragmentation.runCount([2, 3, 4]) == 1)
        #expect(Fat12Fragmentation.runCount([2, 4, 5, 3]) == 3)
    }

    @Test func reportsFragmentedFilesOnly() throws {
        var builder = Fat12Builder()
        let directory = builder.addDirectory("DIR")
        let file = builder.addFile("SPLIT", size: 1500, to: directory)
        builder.addFile("WHOLE", size: 1500)
        // Move the middle cluster of SPLIT far away.
        builder.setFAT(file.clusters[0], 100)
        builder.setFAT(100, file.clusters[2])
        builder.setFAT(file.clusters[1], 0)
        let parsed = try volume(builder.data)
        #expect(parsed.problems == [])
        #expect(parsed.fragmentedFiles == [Fat12Fragmentation(path: "DIR/SPLIT", fragments: 3)])
    }
}
