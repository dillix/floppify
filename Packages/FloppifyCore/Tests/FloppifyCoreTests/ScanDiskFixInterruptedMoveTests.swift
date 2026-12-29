import Foundation
import Testing
@testable import FloppifyCore

/// Moving one cluster of a chain p-s-n to the free cluster d takes four steps:
/// copy the data, link d to n, lead p or the directory entry to d, free s. The
/// repair must recover every file from any point in between.
@Suite struct ScanDiskFixInterruptedMoveTests {
    /// What a half-written link leads to.
    enum Stray: CaseIterable { case free, file, directory, ownChain, nothing }
    enum Step: CaseIterable { case link, switchOver, release }

    struct Volume {
        var builder: Fat12Builder
        let victim: Fat12Builder.Item
        let isDirectory: Bool
        /// Nil if s is the first cluster.
        let previous: Int?
        let source: Int
        /// 0xFFF if s is the last cluster.
        let next: Int
        let target: Int
        /// Slots of `..` in the directories below the victim.
        let parents: [Int]
        let original: [String: RawFile]

        /// `next` is nil if the source ends the chain. `stray` puts a cluster into a
        /// certain place.
        init(
            _ format: FloppyFormat, isDirectory: Bool, previous: Int?, source: Int, next: Int? = 21, target: Int,
            stray: (Int, Stray)? = nil
        ) {
            var builder = Fat12Builder(format)
            var used = Set([previous, source, next, target, stray?.0].compactMap { $0 })
            func pick() -> Int {
                let cluster = (30...).first { !used.contains($0) }!
                used.insert(cluster)
                return cluster
            }
            func strays(_ kind: Stray) -> [Int] { stray.map { $0.1 == kind ? [$0.0] : [] } ?? [] }
            // A link back to the front makes a loop, one to the back leaves clusters out.
            let own = strays(.ownChain)
            let isBack = previous == nil || own.first.map { $0 % 2 == 1 } == true
            let head = previous.map { (isBack ? [] : own) + [pick(), $0] } ?? []
            let tail = next.map { [$0] + (isBack ? own : []) + [pick()] } ?? []
            let chain = head + [source] + tail
            var parents: [Int] = []
            if isDirectory {
                victim = builder.placeDirectory("VICTIM", chain)
                let slots = chain.count * builder.clusterSize / 32
                for number in 0 ..< slots - 6 {
                    guard number % 7 == 0 else {
                        _ = builder.addEntry(Fat12Builder.short("E\(number)"), attributes: 0x20, to: victim)
                        continue
                    }
                    let child = builder.placeDirectory("C\(number)", [pick()], to: victim)
                    parents.append(builder.slot(1, of: child))
                    builder.place("INNER", [pick()], size: 77, to: child)
                }
            } else {
                victim = builder.place("VICTIM", chain, size: chain.count * builder.clusterSize - 9)
            }
            builder.place("OTHER", [pick()] + strays(.file) + [pick()])
            let other = builder.placeDirectory("ODIR", strays(.directory) + [pick()])
            builder.place("KEPT", [pick(), pick()], to: other)
            self.builder = builder
            self.isDirectory = isDirectory
            self.previous = previous
            self.source = source
            self.next = next ?? 0xFFF
            self.target = target
            self.parents = parents
            original = builder.tree()
        }

        mutating func copyData() {
            builder.bytes.replaceSubrange(builder.clusterRange(target), with: builder.bytes[builder.clusterRange(source)])
            if isDirectory, previous == nil { builder.put16(target, builder.clusterRange(target).lowerBound + 26) }
        }

        mutating func link(_ copies: [Int] = [0, 1]) { for copy in copies { builder.setFAT(target, next, copy: copy) } }

        mutating func switchOver(_ copies: [Int] = [0, 1]) {
            guard let previous else {
                builder.put16(target, victim.slot + 26)
                return
            }
            for copy in copies { builder.setFAT(previous, target, copy: copy) }
        }

        mutating func updateParents(_ count: Int) {
            for slot in parents.prefix(count) { builder.put16(target, slot + 26) }
        }

        mutating func release(_ copies: [Int] = [0, 1]) { for copy in copies { builder.setFAT(source, 0, copy: copy) } }
    }

    /// Repairs with every choice and expects all files as they were. Returns
    /// whether a FAT copy had to be chosen.
    @discardableResult
    private func expectRecovered(
        _ volume: Volume, lost choices: [ScanDiskFixChoices.LostChains] = [.save, .free], _ comment: Comment? = nil,
        sourceLocation: SourceLocation = #_sourceLocation
    ) throws -> Bool {
        var hasAsked = false
        for lost in choices {
            var plans = [try fix(volume.builder.data, lost: lost, sourceLocation: sourceLocation)]
            if case .fatCopy(let question) = plans[0].questions.first {
                hasAsked = true
                #expect(question.everyFileIntactWithBoth, comment, sourceLocation: sourceLocation)
                plans = try [0, 1].map { try fix(volume.builder.data, lost: lost, fat: $0, sourceLocation: sourceLocation) }
            }
            for plan in plans {
                #expect(plan.questions == [], comment, sourceLocation: sourceLocation)
                #expect(plan.remainingFindings == [], comment, sourceLocation: sourceLocation)
                let tree = volume.builder.reading(plan.repairedImage).tree()
                for (path, file) in volume.original {
                    #expect(tree[path]?.contents == file.contents, "\(path) differs", sourceLocation: sourceLocation)
                    #expect(tree[path]?.entry == file.entry, "\(path) differs", sourceLocation: sourceLocation)
                }
            }
        }
        return hasAsked
    }

    private func volume(_ format: FloppyFormat, _ isDirectory: Bool, _ isFirst: Bool, isLast: Bool = false) -> Volume {
        Volume(format, isDirectory: isDirectory, previous: isFirst ? nil : 20, source: 200, next: isLast ? nil : 21, target: 90)
    }

    // MARK: Whole steps

    @Test(arguments: FloppyFormat.allCases, [false, true])
    func onlyTheDataIsCopied(format: FloppyFormat, isDirectory: Bool) throws {
        for isFirst in [false, true] {
            var state = volume(format, isDirectory, isFirst)
            state.copyData()
            #expect(try scan(state.builder.data).findings == [])
            #expect(try fix(state.builder.data).actions == [])
        }
    }

    @Test(arguments: FloppyFormat.allCases, [[0], [1], [0, 1]])
    func linkedButNotUsed(format: FloppyFormat, copies: [Int]) throws {
        for isDirectory in [false, true] {
            for (isFirst, isLast) in [(false, false), (true, false), (false, true), (true, true)] {
                var state = volume(format, isDirectory, isFirst, isLast: isLast)
                state.copyData()
                state.link(copies)
                try expectRecovered(state)
            }
        }
    }

    @Test(arguments: FloppyFormat.allCases, [0, 1])
    func oneCopySwitched(format: FloppyFormat, copy: Int) throws {
        for isDirectory in [false, true] {
            for isLast in [false, true] {
                var state = volume(format, isDirectory, false, isLast: isLast)
                state.copyData()
                state.link()
                state.switchOver([copy])
                #expect(try expectRecovered(state), "no choice was offered")
            }
        }
    }

    /// All steps done in one copy before the other one is touched.
    @Test(arguments: FloppyFormat.allCases, [0, 1])
    func oneCopyIsAhead(format: FloppyFormat, copy: Int) throws {
        for isDirectory in [false, true] {
            var state = volume(format, isDirectory, false)
            state.copyData()
            state.link([copy])
            state.switchOver([copy])
            try expectRecovered(state)
            state.release([copy])
            try expectRecovered(state)
        }
    }

    /// Child directories learn of the move one by one, before or after the entry.
    @Test(arguments: FloppyFormat.allCases, [false, true])
    func sourceNotYetFreed(format: FloppyFormat, isDirectory: Bool) throws {
        for isFirst in [false, true] {
            var state = volume(format, isDirectory, isFirst)
            state.copyData()
            state.link()
            let updates = isDirectory && isFirst ? Array(0 ... state.parents.count) : [0]
            #expect(updates.count > 3 || !(isDirectory && isFirst))
            for count in updates {
                var early = state
                early.updateParents(count)
                try expectRecovered(early)
                early.switchOver()
                try expectRecovered(early)
            }
        }
    }

    @Test(arguments: FloppyFormat.allCases, [0, 1])
    func sourceFreedInOneCopy(format: FloppyFormat, copy: Int) throws {
        for isDirectory in [false, true] {
            for isFirst in [false, true] {
                var state = volume(format, isDirectory, isFirst)
                state.copyData()
                state.link()
                state.switchOver()
                if isFirst { state.updateParents(state.parents.count) }
                state.release([copy])
                let plan = try fix(state.builder.data)
                #expect(plan.questions == [])
                #expect(plan.actions.count == 1)
                try expectRecovered(state)
            }
        }
    }

    /// Nothing can be saved, but the contents are safe and freeing cleans up.
    @Test(arguments: FloppyFormat.allCases, [false, true])
    func fullRoot(format: FloppyFormat, isDirectory: Bool) throws {
        for isFirst in [false, true] {
            var state = volume(format, isDirectory, isFirst)
            state.builder.leaveRootSlots(0)
            state.copyData()
            state.link()
            if isFirst { state.updateParents(state.parents.count) }
            state.switchOver()
            let saving = try fix(state.builder.data)
            #expect(saving.actions == [])
            #expect(saving.remainingFindings.count == 1)
            let freeing = try fix(state.builder.data, lost: .free)
            #expect(freeing.freed == [[200]])
            #expect(freeing.remainingFindings == [])
            let tree = state.builder.reading(freeing.repairedImage).tree()
            #expect(state.original.allSatisfy { tree[$0.key]?.contents == $0.value.contents })
        }
    }

    // MARK: Half-written entries

    /// The value of the FAT entry of `cluster`, which crosses a sector boundary,
    /// when only one of its two sectors has been written.
    private static func half(of cluster: Int, old: Int, new: Int, first: Bool) -> Int {
        let mask = cluster % 2 == 1 ? 0x00F : 0x0FF
        return first ? new & mask | old & ~mask : new & ~mask | old & mask
    }

    /// Odd and even: the entries start at the last byte of a sector.
    private static let crossing = [341, 682]

    @Test func theChosenEntriesCrossASectorBoundary() {
        #expect(Self.crossing.allSatisfy { ($0 + $0 / 2) % 512 == 511 })
    }

    /// Finds clusters for which the half-written value leads to the wanted place.
    private func strayVolume(
        _ format: FloppyFormat, _ isDirectory: Bool, _ isFirst: Bool, _ step: Step, _ cluster: Int, _ first: Bool,
        _ kind: Stray, _ random: inout SeededGenerator
    ) -> (Volume, half: Int)? {
        let limit = Fat12Builder(format).maxCluster
        for _ in 0 ..< 20_000 {
            func any() -> Int { Int.random(in: 20 ... limit, using: &random) }
            let previous = isFirst ? nil : step == .switchOver ? cluster : any()
            let source = step == .release ? cluster : any()
            let target = step == .link ? cluster : any()
            let next = any()
            guard Set([previous, source, target, next]).count == 4 else { continue }
            let half = switch step {
            case .link: Self.half(of: cluster, old: 0, new: next, first: first)
            case .switchOver: Self.half(of: cluster, old: source, new: target, first: first)
            case .release: Self.half(of: cluster, old: next, new: 0, first: first)
            }
            guard ![previous, source, target, next, 0].contains(half) else { continue }
            guard (2 ... limit).contains(half) == (kind != .nothing) else { continue }
            return (Volume(format, isDirectory: isDirectory, previous: previous, source: source, next: next, target: target,
                           stray: (half, kind)), half)
        }
        return nil
    }

    @Test(arguments: FloppyFormat.allCases, Step.allCases)
    func halfWrittenEntry(format: FloppyFormat, step: Step) throws {
        var random = SeededGenerator(state: 5)
        var cases = 0
        var questions = 0
        for kind in Stray.allCases {
            for isDirectory in [false, true] {
                for isFirst in step == .switchOver ? [false] : [false, true] {
                    for cluster in Self.crossing {
                        for (copy, first) in [(0, true), (0, false), (1, true), (1, false)] {
                            guard let (volume, half) = strayVolume(
                                format, isDirectory, isFirst, step, cluster, first, kind, &random
                            ) else { continue }
                            var state = volume
                            cases += 1
                            // Copy 0 is written first: it is half done, or done.
                            let done = copy == 0 ? [] : [0]
                            state.copyData()
                            switch step {
                            case .link: state.link(done)
                            case .switchOver:
                                state.link()
                                state.switchOver(done)
                            case .release:
                                state.link()
                                state.switchOver()
                                state.updateParents(isFirst ? state.parents.count : 0)
                                state.release(done)
                            }
                            state.builder.setFAT(cluster, half, copy: copy)
                            let hasAsked = try expectRecovered(
                                // Every kind of link gets both choices in turn.
                                state, lost: (cases + cases / 4) % 2 == 0 ? [.save] : [.free],
                                "\(step) \(kind) \(isDirectory) \(isFirst) \(cluster) \(copy) \(first) \(half)"
                            )
                            if hasAsked { questions += 1 }
                        }
                    }
                }
            }
        }
        // A link that breaks a file is never left to the user.
        if step == .switchOver { #expect(questions == 0) }
        #expect(cases >= (step == .switchOver ? 60 : 100))
    }

    /// The end mark is half-written, or the source ended the chain.
    @Test(arguments: FloppyFormat.allCases, [Step.link, .release])
    func halfWrittenEndMark(format: FloppyFormat, step: Step) throws {
        for cluster in Self.crossing {
            for (copy, first) in [(0, true), (0, false), (1, true), (1, false)] {
                for isDirectory in [false, true] {
                    var state = Volume(format, isDirectory: isDirectory, previous: 20,
                                       source: step == .release ? cluster : 200, next: nil,
                                       target: step == .link ? cluster : 90)
                    let done = copy == 0 ? [] : [0]
                    state.copyData()
                    if step == .link {
                        state.link(done)
                        state.builder.setFAT(cluster, Self.half(of: cluster, old: 0, new: 0xFFF, first: first), copy: copy)
                    } else {
                        state.link()
                        state.switchOver()
                        state.release(done)
                        state.builder.setFAT(cluster, Self.half(of: cluster, old: 0xFFF, new: 0, first: first), copy: copy)
                    }
                    try expectRecovered(state)
                }
            }
        }
    }
}
