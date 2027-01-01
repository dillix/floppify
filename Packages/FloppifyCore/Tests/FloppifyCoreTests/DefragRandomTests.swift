import Foundation
import Testing
@testable import FloppifyCore

@Suite struct DefragRandomTests {
    /// All kinds of volumes, judged only by the raw bytes.
    @Test(arguments: FloppyFormat.allCases, Array(0 ..< 8 as Range<UInt64>))
    func randomVolumes(format: FloppyFormat, seed: UInt64) throws {
        var random = SeededGenerator(state: seed &* 7919)
        let limit = Fat12Builder(format).maxCluster
        let size = Int.random(in: 30 ... 250, using: &random)
        let pool = Array((2 ... limit).shuffled(using: &random).prefix(size))
        let free = [0, 1, 2, size / 10, size / 2].randomElement(using: &random) ?? 0
        let builder = Fat12Builder.scattered(format, seed: seed, pool: pool, free: free, bad: Int.random(in: 0 ... 5, using: &random))
        #expect(try !scan(builder.data).hasErrors, "the fixture is damaged")
        try defrag(builder, stepSize: [1, 1, 4, 18].randomElement(using: &random) ?? 1)
    }

    /// The whole volume in the worst order: full, or with one free cluster.
    @Test(.timeLimit(.minutes(1)), arguments: [0, 1])
    func planningTimeIsBounded(free: Int) throws {
        var random = SeededGenerator(state: 3)
        var builder = Fat12Builder()
        var rest = Array(2 ... builder.maxCluster - free).shuffled(using: &random)
        while !rest.isEmpty {
            let count = min(rest.count, 40)
            builder.place("F\(rest.count)", Array(rest.prefix(count)))
            rest.removeFirst(count)
        }
        let plan = try Defragmenter.plan(for: builder.data)
        #expect(plan.moves.count > 2800)
        expectOptimized(plan.optimizedImage, from: builder)
    }
}
