import Foundation
import Testing
@testable import FloppifyCore

private final class Outcome: @unchecked Sendable {
    var result: ScanDiskResult?
}

@Suite struct ScanDiskRobustnessTests {
    /// What must hold for any volume, however damaged.
    /// Returns the report, if there is one.
    @discardableResult
    private func expectInvariants(_ image: Data, _ comment: Comment) -> ScanDiskReport? {
        let result = ScanDiskChecker.check(image)
        #expect(ScanDiskChecker.check(image) == result, comment)
        guard case .volume(let parsed) = Fat12Volume.parse(image) else {
            if case .checked = result { Issue.record("checked a volume the parser rejects") }
            return nil
        }
        guard case .checked(let report) = result else {
            Issue.record("did not check a volume the parser accepts")
            return nil
        }
        if parsed.problems.contains(where: \.isStructural) {
            #expect(report.hasErrors, "more lenient than the file operations: \(comment)")
        }
        let bytes = [UInt8](image)
        for analysis in report.analyses {
            let table = Fat12Table(report.geometry, copy: analysis.fatCopies[0])
            let unused = report.geometry.clusters.filter {
                [Fat12Table.free, Fat12Table.bad].contains(table.entry($0, in: bytes))
            }
            let all = unused + analysis.owners.flatMap(\.clusters) + unownedClusters(analysis)
            #expect(all.sorted() == Array(report.geometry.clusters), comment)
            expectCrossLinks(analysis, report.geometry, table, bytes, comment)
        }
        if !report.analyses[0].ownershipIsComplete {
            #expect(report.hasErrors, "incomplete ownership without an error: \(comment)")
        }
        return report
    }

    /// Follows every chain to its end on its own and compares what is shared.
    private func expectCrossLinks(
        _ analysis: ScanDiskAnalysis, _ geometry: Fat12Geometry, _ table: Fat12Table, _ bytes: [UInt8],
        _ comment: Comment
    ) {
        var paths: [Int: [Int]] = [:]
        var users: [Int: Int] = [:]
        for owner in analysis.owners {
            var next = owner.clusters.first
            if next == nil, case .joinsOwned(let cluster, _) = owner.end { next = cluster }
            var path: [Int] = []
            var seen: Set<Int> = []
            while let cluster = next, geometry.clusters.contains(cluster),
                  ![Fat12Table.free, Fat12Table.bad].contains(table.entry(cluster, in: bytes)),
                  seen.insert(cluster).inserted {
                path.append(cluster)
                next = table.entry(cluster, in: bytes)
            }
            paths[owner.entry.slotOffset] = path
            for cluster in path { users[cluster, default: 0] += 1 }
        }
        let expected = paths.compactMapValues { path in path.first { users[$0]! > 1 } }
        var actual: [Int: Int] = [:]
        var clusters: [Int] = []
        for finding in analysis.findings {
            switch finding {
            case .crossLink(let owners, let shared):
                clusters += shared
                for owner in owners { actual[owner.entry.slotOffset] = owner.firstSharedCluster }
            case .chainTooLong(let entry, _, _, let length), .chainTooShort(let entry, _, _, let length):
                #expect(paths[entry.slotOffset]?.count == length, comment)
            default: break
            }
        }
        #expect(actual == expected, comment)
        #expect(clusters.sorted() == users.filter { $0.value > 1 }.keys.sorted(), comment)
    }

    private func unownedClusters(_ analysis: ScanDiskAnalysis) -> [Int] {
        analysis.findings.flatMap { finding in
            switch finding {
            case .lostChain(let chain):
                #expect(analysis.ownershipIsComplete)
                return chain.clusters
            case .unattributedChain(let chain):
                #expect(!analysis.ownershipIsComplete)
                return chain.clusters
            default: return []
            }
        }
    }

    @Test func randomBuffers() {
        var random = SeededGenerator(state: 7)
        var volumes = 0
        for round in 0 ..< 300 {
            var bytes = (0 ..< Int.random(in: 0 ... 4096, using: &random)).map { _ in
                UInt8.random(in: .min ... .max, using: &random)
            }
            // Half of the rounds are small volumes with random contents.
            if round % 2 == 0, bytes.count >= 4 * 512 {
                let sectors = UInt8(bytes.count / 512)
                bytes.replaceSubrange(0x0B ..< 0x18, with: [0, 2, 1, 1, 0, 1, 16, 0, sectors, 0, 0xF0, 1, 0])
                volumes += 1
            }
            expectInvariants(Data(bytes), "round \(round)")
        }
        #expect(volumes > 50)
    }

    @Test(arguments: 0 ..< 4 as Range<UInt64>)
    func mutatedVolumes(part: UInt64) {
        var incomplete = 0
        for seed in part * 60 ..< (part + 1) * 60 {
            let report = expectInvariants(mutatedVolume(seed: seed), "seed \(seed)")
            if report?.analyses[0].ownershipIsComplete == false { incomplete += 1 }
        }
        // Otherwise the rule for incomplete ownership was not put to the test.
        #expect(incomplete > 0)
    }

    /// Random links everywhere, so that chains meet, loop and break.
    @Test func randomFATs() {
        var random = SeededGenerator(state: 11)
        var incomplete = 0
        for round in 0 ..< 30 {
            var builder = Fat12Builder(round % 2 == 0 ? .hd1440 : .dd720)
            for number in 0 ..< 40 { builder.addFile("F\(number)", size: 3 * builder.clusterSize) }
            let directory = builder.addDirectory("SUB")
            builder.addFile("INNER", size: 2 * builder.clusterSize, to: directory)
            for cluster in 2 ..< 200 where Int.random(in: 0 ..< 3, using: &random) == 0 {
                builder.setFAT(cluster, Int.random(in: 0 ..< 220, using: &random))
            }
            let report = expectInvariants(builder.data, "round \(round)")
            if report?.analyses[0].ownershipIsComplete == false { incomplete += 1 }
        }
        #expect((1 ..< 30).contains(incomplete))
    }

    @Test func deepestTreeNeedsLittleStack() throws {
        var builder = Fat12Builder()
        var directory = builder.addDirectory("D")
        for _ in 1 ..< Fat12DirectoryReader.maxDepth { directory = builder.addDirectory("D", to: directory) }
        builder.addFile("F", to: directory)
        let image = builder.data
        // Expectations only count on the test's own task, not on this thread.
        let outcome = Outcome()
        let done = DispatchSemaphore(value: 0)
        let thread = Thread {
            outcome.result = ScanDiskChecker.check(image)
            done.signal()
        }
        thread.stackSize = 256 * 1024
        thread.start()
        done.wait()
        guard case .checked(let report) = outcome.result else {
            Issue.record("not checked")
            return
        }
        #expect(report.findings == [])
        #expect(report.analyses[0].owners.count == Fat12DirectoryReader.maxDepth + 1)
    }

    /// Sixty directories full of entries that all lead into one long chain. The limit only stops a hang; the output size is the real test.
    @Test(.timeLimit(.minutes(5))) func workAndOutputStayBounded() throws {
        var builder = Fat12Builder()
        let count = builder.clusterCount
        let directories = 60
        let tail = Array(2 + directories ..< count + 2)
        builder.link(tail)
        for number in 0 ..< directories {
            let cluster = 2 + number
            builder.setFAT(cluster, 0xFFF)
            let start = builder.clusterRange(cluster).lowerBound
            var raws = [
                Fat12Builder.rawEntry(Fat12Builder.short("."), attributes: 0x10, cluster: cluster, size: 0),
                Fat12Builder.rawEntry(Fat12Builder.short(".."), attributes: 0x10, cluster: 0, size: 0),
            ]
            for index in 0 ..< 14 {
                raws.append(Fat12Builder.rawEntry(
                    Fat12Builder.short("F\(index)"), attributes: 0x20, cluster: tail[(number * 14 + index) * 3], size: 1
                ))
            }
            for (index, raw) in raws.enumerated() {
                builder.bytes.replaceSubrange(start + index * 32 ..< start + index * 32 + 32, with: raw)
            }
            _ = builder.addEntry(Fat12Builder.short("D\(number)"), attributes: 0x10, cluster: cluster)
        }
        let analysis = try scan(builder.data).analyses[0]
        let slots = builder.rootEntries + directories * 16
        #expect(analysis.owners.count == directories * 15)
        #expect(analysis.owners.count <= slots)
        #expect(analysis.owners.reduce(0) { $0 + $1.clusters.count } + unownedClusters(analysis).count == count)
        let links = analysis.findings.compactMap { finding -> Int? in
            guard case .crossLink(let owners, _) = finding else { return nil }
            return owners.count
        }
        #expect(links == [directories * 14])
        #expect(analysis.findings.count <= 2 * slots)
    }

    /// Thousands of damaged files at the greatest depth must not each carry a
    /// copy of the long path to them.
    @Test(.timeLimit(.minutes(5))) func pathsShareStorage() throws {
        var builder = Fat12Builder()
        var directory = builder.addDirectory("D")
        for _ in 1 ..< Fat12DirectoryReader.maxDepth { directory = builder.addDirectory("D", to: directory) }
        let clusters = directory.clusters + Array(100 ..< 300)
        builder.link(clusters)
        let raw = Fat12Builder.rawEntry(Fat12Builder.short("a"), attributes: 0xE0, cluster: 1, size: 1)
        for cluster in clusters.dropFirst() {
            let start = builder.clusterRange(cluster).lowerBound
            for offset in stride(from: start, to: start + 512, by: 32) {
                builder.bytes.replaceSubrange(offset ..< offset + 32, with: raw)
            }
        }
        for index in 2 ..< 16 {
            let slot = builder.slot(index, of: directory)
            builder.bytes.replaceSubrange(slot ..< slot + 32, with: raw)
        }
        let findings = try scan(builder.data).findings
        let entries = findings.compactMap { finding -> ScanDiskEntry? in
            switch finding {
            case .invalidName(let entry, _), .reservedAttributes(let entry, _), .invalidLink(let entry, _, _, _): entry
            default: nil
            }
        }
        #expect(entries.count == 3 * (200 * 16 + 14))
        #expect(entries.allSatisfy { $0.components.count == Fat12DirectoryReader.maxDepth + 1 })
        let storage = Set(entries.map { $0.directory.withUnsafeBufferPointer { Int(bitPattern: $0.baseAddress) } })
        #expect(storage.count == 1)
    }
}
