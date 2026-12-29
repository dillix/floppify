import Foundation
import Testing
@testable import FloppifyCore

/// Reads a volume by its geometry alone, to judge a repair without its code.
private struct RawVolume {
    let bytes: [UInt8]
    let geometry: Fat12Geometry

    func fat(_ cluster: Int, copy: Int = 0) -> Int {
        let at = (geometry.reservedSectors + copy * geometry.sectorsPerFAT) * 512 + cluster * 3 / 2
        let pair = Int(bytes[at]) | Int(bytes[at + 1]) << 8
        return cluster % 2 == 0 ? pair & 0xFFF : pair >> 4
    }

    func isUsed(_ cluster: Int, copy: Int = 0) -> Bool { ![0, 0xFF7].contains(fat(cluster, copy: copy)) }

    func range(_ cluster: Int) -> Range<Int> {
        let size = geometry.sectorsPerCluster * 512
        let start = geometry.dataStart * 512 + (cluster - 2) * size
        return start ..< start + size
    }

    func first(_ slot: Int) -> Int { Int(bytes[slot + 26]) | Int(bytes[slot + 27]) << 8 }
    func size(_ slot: Int) -> Int { (0 ..< 4).reduce(0) { $0 | Int(bytes[slot + 28 + $1]) << (8 * $1) } }

    func path(_ slot: Int, copy: Int = 0) -> [Int] {
        var path: [Int] = []
        var seen: Set<Int> = []
        var cluster = first(slot)
        while geometry.clusters.contains(cluster), isUsed(cluster, copy: copy), seen.insert(cluster).inserted {
            path.append(cluster)
            cluster = fat(cluster, copy: copy)
        }
        return path
    }

    func looksLikeDirectory(_ cluster: Int) -> Bool {
        [0, 32].contains { offset in
            let name = bytes[range(cluster).lowerBound + offset ..< range(cluster).lowerBound + offset + 11]
            let text = String(decoding: name, as: UTF8.self)
            return text == ".          " || text == "..         "
        }
    }
}

@Suite struct ScanDiskFixRobustnessTests {
    /// Which rules a set of volumes has put to the test.
    private struct Coverage {
        var uncertain = 0
        var suspects = 0
        var slotsWithClusters = 0
        var copies = 0
        var cuts = 0
        var freed = 0
        var reused = 0
        var saved = 0
        var refused = 0
        var questions = 0
    }

    /// Plans with every combination of choices and judges the results.
    private func expectSafe(_ image: Data, _ comment: Comment, _ coverage: inout Coverage) throws {
        guard case .checked(let report) = ScanDiskChecker.check(image) else {
            #expect(throws: ScanDiskFixError.self) {
                try ScanDiskFixer.plan(for: image, choices: ScanDiskFixChoices(timestamp: repairDate))
            }
            return
        }
        for (lost, long) in [(.save, .truncate), (.free, .truncate), (.save, .adjustSize), (.free, .adjustSize)]
            as [(ScanDiskFixChoices.LostChains, ScanDiskFixChoices.LongChains)] {
            var plan = try fix(image, lost: lost, long: long)
            var answers: [Int?] = [nil]
            if !plan.questions.isEmpty {
                coverage.questions += 1
                answers = [0, 1]
            }
            for answer in answers {
                if let answer { plan = try fix(image, lost: lost, long: long, fat: answer) }
                #expect(plan.questions == [], comment)
                judge(plan, image, report, frees: lost == .free, comment, &coverage)
            }
        }
    }

    private func judge(
        _ plan: ScanDiskFixPlan, _ image: Data, _ report: ScanDiskReport, frees: Bool, _ comment: Comment,
        _ coverage: inout Coverage
    ) {
        let before = RawVolume(bytes: [UInt8](image), geometry: report.geometry)
        let after = RawVolume(bytes: [UInt8](plan.repairedImage), geometry: report.geometry)
        var source = 0
        var marks: Set<Int> = []
        if case .copyFAT(let copy) = plan.actions.first {
            source = copy.source
            marks = Set(copy.keptBadMarks)
        }
        let analysis = report.analyses.first { $0.fatCopies.contains(source) } ?? report.analyses[0]
        let clusters = report.geometry.clusters
        coverage.copies += plan.repairs.reduce(0) { $0 + $1.copies.count }
        coverage.cuts += plan.repairs.filter(\.ranOutOfSpace).count
        coverage.saved += plan.saved.count

        if !plan.actions.isEmpty, report.geometry.fatCount == 2 {
            #expect(clusters.allSatisfy { after.fat($0) == after.fat($0, copy: 1) }, comment)
        }
        // Bad marks stay and none are added.
        #expect(clusters.allSatisfy { (after.fat($0) == 0xFF7) == (before.fat($0, copy: source) == 0xFF7 || marks.contains($0)) }, comment)

        // Only listed clusters are freed, and none while an owner is uncertain.
        let freed = clusters.filter { before.isUsed($0, copy: source) && after.fat($0) == 0 }
        // A cluster one file gives up may take a copy for another, but only as a
        // last resort and announced as such.
        let listed = Set(plan.repairs.flatMap(\.freedClusters) + plan.freed.flatMap { $0 })
        let reused = listed.intersection(plan.actions.flatMap(\.loss.overwrittenClusters))
        #expect(Set(freed) == listed.subtracting(reused), comment)
        coverage.reused += reused.count
        coverage.freed += freed.count
        if !analysis.ownershipIsComplete {
            coverage.uncertain += 1
            #expect(freed == [], comment)
        }
        #expect(frees || plan.freed.isEmpty, comment)
        coverage.refused += plan.saved.filter(\.freeNotApplied).count
        #expect(plan.saved.allSatisfy { $0.freeNotApplied == frees }, comment)

        // Data is written only to free clusters and into directories.
        let directories = Set(analysis.owners.filter(\.isDirectory).flatMap(\.clusters))
        for cluster in clusters where before.bytes[before.range(cluster)] != after.bytes[after.range(cluster)] {
            #expect(!before.isUsed(cluster, copy: source) || directories.contains(cluster) || reused.contains(cluster), comment)
        }

        let named = Dictionary(plan.repairs.map { ($0.before.entry.slotOffset, $0) }, uniquingKeysWith: { first, _ in first })
        #expect(named.count == plan.repairs.count, comment)
        let chainFindings = Set(analysis.findings.flatMap { finding -> [Int] in
            switch finding {
            case .invalidLink(let entry, _, _, _), .chainLoop(let entry, _, _),
                 .chainTooLong(let entry, _, _, _), .chainTooShort(let entry, _, _, _): [entry.slotOffset]
            case .crossLink(let owners, _): owners.map(\.entry.slotOffset)
            default: []
            }
        })
        let ended = Set(plan.endedDirectories)
        for owner in analysis.owners {
            let slot = owner.entry.slotOffset
            let path = before.path(slot, copy: source)
            let isSuspect = !owner.isDirectory && chainFindings.contains(slot) && clusters.contains(before.first(slot))
                && before.looksLikeDirectory(before.first(slot))
            if isSuspect {
                coverage.suspects += 1
                #expect(freed == [], comment)
                #expect(plan.saved.isEmpty, comment)
                #expect(named[slot] == nil, comment)
            }
            guard let repair = named[slot] else {
                // Not named, not changed.
                #expect(before.bytes[slot ..< slot + 32] == after.bytes[slot ..< slot + 32], comment)
                #expect(after.path(slot) == path, comment)
                if !owner.isDirectory {
                    #expect(path.allSatisfy { before.bytes[before.range($0)] == after.bytes[after.range($0)] }, comment)
                } else if !ended.contains(owner.entry.path) {
                    #expect(path.allSatisfy { before.fat($0, copy: source) == after.fat($0) }, comment)
                }
                continue
            }
            #expect(!owner.isDirectory, comment)
            #expect(repair.clustersAfter == after.path(slot), comment)
            #expect(repair.sizeBefore == before.size(slot) && repair.sizeAfter == after.size(slot), comment)
            // Name, attributes and dates.
            #expect(before.bytes[slot ..< slot + 26] == after.bytes[slot ..< slot + 26], comment)
            // What is left of the file is its beginning.
            let old = path.flatMap { before.bytes[before.range($0)] }
            let new = after.path(slot).flatMap { after.bytes[after.range($0)] }
            #expect(old.starts(with: new), comment)
            #expect(repair.ranOutOfSpace || new.count >= min(before.size(slot), old.count), comment)
            #expect(repair.loss.fileBytes == max(0, before.size(slot) - after.size(slot)), comment)
        }

        // Long name slots that name a cluster stay.
        for finding in analysis.findings {
            let slots: [Int]
            switch finding {
            case .orphanLongName(_, let found), .longNameChecksumMismatch(_, let found): slots = found
            default: continue
            }
            if slots.contains(where: { clusters.contains(before.first($0)) }) {
                coverage.slotsWithClusters += 1
                #expect(slots.allSatisfy { before.bytes[$0 ..< $0 + 32] == after.bytes[$0 ..< $0 + 32] }, comment)
            }
        }
    }

    /// Files, nested directories and system files with every kind of damage, on
    /// volumes that may be nearly full.
    private func damagedVolume(seed: UInt64) -> Data {
        var random = SeededGenerator(state: seed &* 977)
        var builder = Fat12Builder(seed % 7 < 2 ? .hd1440 : .dd720)
        var directories: [Fat12Builder.Item?] = [nil]
        var slots: [Int] = []
        builder.addFile("IO.SYS", attributes: 0x07, size: 3000)
        for number in 0 ..< 14 {
            let parent = directories.randomElement(using: &random)!
            if number % 4 == 0 {
                let item = builder.addDirectory("D\(number)", to: parent)
                directories.append(item)
                slots.append(item.slot)
            } else {
                let size = Int.random(in: 0 ... 4 * builder.clusterSize, using: &random)
                let item = builder.addFile("F\(number)", long: number % 3 == 0 ? "long name \(number)" : nil,
                                           attributes: number == 7 ? 0x04 : 0x20, size: size, to: parent)
                slots += [item.slot] + item.longNameSlots
            }
        }
        if seed % 3 == 0 { builder.leaveFree(Int.random(in: 0 ... 4, using: &random)) }
        if seed % 5 == 0 { builder.leaveRootSlots(Int.random(in: 0 ... 2, using: &random)) }
        let copy = seed % 4 == 0 ? Int.random(in: 0 ... 1, using: &random) : nil
        for _ in 0 ..< Int.random(in: 1 ... 6, using: &random) {
            let cluster = Int.random(in: 2 ... 45, using: &random)
            let slot = slots.randomElement(using: &random)!
            switch Int.random(in: 0 ..< 13, using: &random) {
            case 0 ... 4: builder.setFAT(cluster, Int.random(in: 2 ... 50, using: &random), copy: copy)
            case 5: builder.setFAT(cluster, [0, 1, 0xFF0, 0xFF7, 0xFFF, 3000].randomElement(using: &random)!, copy: copy)
            case 6: builder.put16(Int.random(in: 0 ... 50, using: &random), slot + 26)
            case 7: builder.setSize(Int.random(in: 0 ... 5000, using: &random), at: slot)
            case 8: builder.bytes[slot + 11] = [0x08, 0x0F, 0x10, 0x20, 0x04].randomElement(using: &random)!
            case 9: builder.bytes[slot] = [0xE5, 0x4D].randomElement(using: &random)!
            case 10: builder.link(Array(cluster + 100 ..< cluster + 103), copy: copy)
            case 11:
                guard let directory = directories.compactMap({ $0 }).randomElement(using: &random) else { continue }
                builder.setFAT(directory.clusters[0], [1, 0xFF0, 600].randomElement(using: &random)!, copy: copy)
            default:
                guard let directory = directories.compactMap({ $0 }).randomElement(using: &random) else { continue }
                builder.bytes[builder.slot(Int.random(in: 0 ... 1, using: &random), of: directory)
                    + [0, 11, 26].randomElement(using: &random)!] = UInt8.random(in: 0 ... 60, using: &random)
            }
        }
        return builder.data
    }

    @Test(arguments: 0 ..< 8 as Range<UInt64>)
    func damagedVolumes(part: UInt64) throws {
        var coverage = Coverage()
        for seed in part * 14 ..< (part + 1) * 14 { try expectSafe(damagedVolume(seed: seed), "seed \(seed)", &coverage) }
        // Otherwise the rules were not put to the test.
        #expect(coverage.uncertain > 0 && coverage.saved > 0 && coverage.freed > 0)
    }

    /// Seeds picked because they reach the rules that few volumes put to the test.
    @Test func rareRulesAreReached() throws {
        var coverage = Coverage()
        for seed in [2096, 2284, 2358, 2439, 2441, 2580] as [UInt64] {
            try expectSafe(damagedVolume(seed: seed), "seed \(seed)", &coverage)
        }
        #expect(coverage.suspects > 0)
        #expect(coverage.slotsWithClusters > 0)
        #expect(coverage.refused > 0)
        #expect(coverage.cuts > 0)
        #expect(coverage.reused > 0)
        #expect(coverage.questions > 0)
        #expect(coverage.copies > 0)
    }

    /// Broken directories, cross-links and lost chains that compete for a few free
    /// clusters and root slots.
    private func tightVolume(seed: UInt64) -> Data {
        var random = SeededGenerator(state: seed &* 1009 &+ 5)
        func pick(_ range: ClosedRange<Int>) -> Int { Int.random(in: range, using: &random) }
        var builder = Fat12Builder(seed % 8 == 0 ? .hd1440 : .dd720)
        let size = builder.clusterSize
        // The first clusters stay free, and some broken links lead there.
        let free = pick(0 ... 4)
        var next = 2 + free
        func target() -> Int { free == 0 ? 1 : pick(1 ... 1 + free) }
        func take(_ count: Int) -> [Int] { defer { next += count }; return Array(next ..< next + count) }
        for number in 0 ..< pick(1 ... 2) {
            let directory = builder.placeDirectory("D\(number)", take(pick(1 ... 2)))
            if pick(0 ... 2) > 0 { builder.fillDirectory(directory) }
            builder.setFAT(directory.clusters.last!, [1, target(), directory.clusters[0], 0xFFF].randomElement(using: &random)!)
        }
        for number in 0 ..< pick(1 ... 3) {
            let shared = take(pick(1 ... 3))
            builder.place("A\(number)", shared, size: pick(1 ... shared.count + 1) * size, attributes: pick(0 ... 5) == 0 ? 0x04 : 0x20)
            let own = take(pick(1 ... 2))
            builder.place("B\(number)", own, size: pick(1 ... own.count + shared.count + 1) * size)
            builder.setFAT(own.last!, shared.randomElement(using: &random)!)
            if pick(0 ... 2) == 0 { builder.setFAT(shared.last!, target()) }
        }
        if pick(0 ... 1) == 0 { builder.place("LONG", take(3), size: 1) }
        for _ in 0 ..< pick(0 ... 3) {
            builder.link(take(pick(1 ... 2)), end: [0xFFF, 1, pick(2 ... next - 1)].randomElement(using: &random)!)
        }
        if pick(0 ... 3) == 0 {
            let long = builder.addFile("LONGNA~1", long: "long name", size: 0)
            builder.bytes[long.slot] = 0xE5
            if pick(0 ... 1) == 0 { builder.put16(pick(2 ... next), long.longNameSlots[0] + 26) }
        }
        builder.link(Array(next ... builder.maxCluster))
        let filler = builder.addEntry(Fat12Builder.short("FILLER"), attributes: 0x20, cluster: next)
        builder.setSize((builder.maxCluster - next + 1) * size, at: filler.slot)
        let slots = builder.rootSlots.filter { builder.bytes[$0] == 0 }.count - pick(0 ... 3)
        _ = builder.addSlots((0 ..< slots).map {
            Fat12Builder.rawEntry(Fat12Builder.short("R\($0)"), attributes: 0x20, cluster: 0, size: 0)
        })
        return builder.data
    }

    /// `fix` checks that a second run finds nothing more to do. The seeds of their
    /// own are volumes for which it once did.
    @Test(arguments: 0 ..< 4 as Range<UInt64>)
    func tightVolumes(part: UInt64) throws {
        var coverage = Coverage()
        for seed in Array(part * 15 ..< (part + 1) * 15) + [[101, 169, 302, 377][Int(part)]] { try expectSafe(tightVolume(seed: seed), "tight seed \(seed)", &coverage) }
        #expect(coverage.cuts > 0 && coverage.refused > 0 && coverage.saved > 0 && coverage.copies > 0)
    }

    @Test(arguments: 0 ..< 4 as Range<UInt64>)
    func mutatedVolumes(part: UInt64) throws {
        var coverage = Coverage()
        for index in part * 30 ..< (part + 1) * 30 {
            // Even seeds are 1.44M volumes, which take four times as long.
            let seed = 2 * index + (index % 4 == 0 ? 0 : 1)
            try expectSafe(mutatedVolume(seed: seed), "seed \(seed)", &coverage)
        }
        #expect(coverage.uncertain > 0)
    }

    @Test func randomBuffers() throws {
        var random = SeededGenerator(state: 7)
        var coverage = Coverage()
        for round in 0 ..< 150 {
            var bytes = (0 ..< Int.random(in: 0 ... 4096, using: &random)).map { _ in
                UInt8.random(in: .min ... .max, using: &random)
            }
            // Half of the rounds are small volumes with random contents.
            if round % 2 == 0, bytes.count >= 4 * 512 {
                let sectors = UInt8(bytes.count / 512)
                bytes.replaceSubrange(0x0B ..< 0x18, with: [0, 2, 1, 1, 0, 1, 16, 0, sectors, 0, 0xF0, 1, 0])
            }
            try expectSafe(Data(bytes), "round \(round)", &coverage)
        }
    }

    /// Random links everywhere, in one FAT copy or both.
    @Test(arguments: 0 ..< 4)
    func randomFATs(part: Int) throws {
        var random = SeededGenerator(state: UInt64(11 + part))
        var coverage = Coverage()
        for round in 0 ..< 5 {
            var builder = Fat12Builder((round + part) % 4 == 0 ? .hd1440 : .dd720)
            for number in 0 ..< 40 { builder.addFile("F\(number)", size: 3 * builder.clusterSize) }
            let directory = builder.addDirectory("SUB")
            builder.addFile("INNER", size: 2 * builder.clusterSize, to: directory)
            // The last directory cluster stays intact in some rounds.
            for cluster in 2 ..< (round % 2 == 0 ? 122 : 200) where Int.random(in: 0 ..< 3, using: &random) == 0 {
                builder.setFAT(cluster, Int.random(in: 0 ..< 220, using: &random), copy: round == 4 ? 1 : nil)
            }
            try expectSafe(builder.data, "part \(part) round \(round)", &coverage)
        }
        #expect(coverage.copies > 0)
    }

    /// Hundreds of files lead into one long chain. The limit only stops a hang.
    @Test(.timeLimit(.minutes(3)), arguments: [ScanDiskFixChoices.LongChains.truncate, .adjustSize])
    func workStaysBounded(choice: ScanDiskFixChoices.LongChains) throws {
        var builder = Fat12Builder()
        let directories = 40
        let tail = Array(100 ..< 2000)
        for number in 0 ..< directories {
            let directory = builder.placeDirectory("D\(number)", [2 + number])
            for index in 0 ..< 14 {
                let cluster = tail[(number * 14 + index) * 3]
                let item = builder.addEntry(Fat12Builder.short("F\(index)"), attributes: 0x20, cluster: cluster, to: directory)
                builder.setSize(tail.count * 512, at: item.slot)
            }
        }
        builder.link(tail)
        let plan = try fix(builder.data, long: choice)
        #expect(plan.remainingFindings == [])
        #expect(plan.repairs.count >= directories * 14 - 1)
        #expect(plan.repairs.reduce(0) { $0 + $1.clustersAfter.count } <= builder.clusterCount)
    }
}
