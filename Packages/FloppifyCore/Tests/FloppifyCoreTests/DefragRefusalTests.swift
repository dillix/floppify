import Foundation
import Testing
@testable import FloppifyCore

@Suite struct DefragRefusalTests {
    private func plan(_ builder: Fat12Builder, stepSize: Int = 1) throws -> DefragPlan {
        try Defragmenter.plan(for: builder.data, stepSize: stepSize)
    }

    // MARK: Preconditions

    @Test func unreadableImages() {
        #expect(throws: DefragError.notFAT12(.tooShort)) { try Defragmenter.plan(for: Data(count: 100)) }
        let half = Fat12Builder().data.prefix(FloppyFormat.dd720.byteCount)
        #expect(throws: DefragError.truncated(expectedBytes: 1_474_560, actualBytes: 737_280)) {
            try Defragmenter.plan(for: Data(half))
        }
    }

    @Test(arguments: [0, -1])
    func invalidStepSizes(size: Int) {
        #expect(throws: DefragError.invalidStepSize(size)) { try plan(Fat12Builder(), stepSize: size) }
    }

    @Test(arguments: FloppyFormat.allCases)
    func damagedVolumes(format: FloppyFormat) throws {
        var builder = Fat12Builder(format)
        builder.place("A", [20, 10])
        builder.link([50, 51])
        // A notice, which is not reported as a reason.
        builder.bytes[builder.rootSlots[0] + 11] |= 0x40
        #expect(throws: DefragError.damaged([.lostChain(chain([50, 51]))])) { try plan(builder) }

        var differing = Fat12Builder(format)
        differing.setFAT(9, 0xFF7, copy: 1)
        #expect(throws: DefragError.damaged([.fatCopiesDiffer(entries: [9], unusedBytesDiffer: false)])) { try plan(differing) }
    }

    /// No image is known that gets this far with a gap but without an error.
    @Test func incompleteOwnership() throws {
        let report = try scan(Fat12Builder().data)
        let gap = ScanDiskOwnershipGap(entry: named("SUB", 0), reason: .tooDeep)
        let analysis = ScanDiskAnalysis(fatCopies: [0, 1], findings: [], owners: [], ownershipGaps: [gap])
        #expect(throws: DefragError.ownershipIncomplete([gap])) {
            try Defragmenter.requireSound(ScanDiskReport(
                geometry: report.geometry, format: report.format, volumeFindings: [], analyses: [analysis]
            ))
        }
        #expect(throws: Never.self) { try Defragmenter.requireSound(report) }
    }

    @Test func singleFAT() throws {
        var builder = Fat12Builder()
        builder.bytes[0x10] = 1
        // The root directory begins where the second copy was.
        builder.bytes.replaceSubrange(10 * 512 ..< 19 * 512, with: repeatElement(0, count: 9 * 512))
        #expect(try !scan(builder.data).hasErrors)
        #expect(throws: DefragError.singleFAT) { try plan(builder) }
    }

    /// Readable, but not a floppy: 0xE00 is a cluster number here. While a link is
    /// written, it passes through such values because no floppy has these clusters.
    @Test func otherVolumeSizes() throws {
        var bytes = Fat12Builder().bytes
        // 11 sectors per FAT, so the data area starts at 1 + 22 + 14.
        let sectors = 37 + 0xE00 - 1
        bytes.replaceSubrange(512..., with: repeatElement(0, count: sectors * 512 - 512))
        bytes[0x13] = UInt8(sectors & 0xFF)
        bytes[0x14] = UInt8(sectors >> 8)
        bytes[0x16] = 11
        for fat in [512, 12 * 512] { bytes.replaceSubrange(fat ..< fat + 3, with: [0xF0, 0xFF, 0xFF]) }
        #expect(try scan(Data(bytes)).geometry.clusters.contains(DefragSteps.outOfRangeLink))
        #expect(throws: DefragError.damaged([.unsupportedFormat(actualBytes: sectors * 512)])) {
            try Defragmenter.plan(for: Data(bytes))
        }
    }

    @Test(arguments: FloppyFormat.allCases)
    func noticesDoNotBlock(format: FloppyFormat) throws {
        var builder = Fat12Builder(format)
        let sub = builder.placeDirectory("SUB", [30])
        builder.setSize(77, at: sub.slot)
        let file = builder.place("A", [20, 10], to: sub)
        builder.setAttributes(0x60, of: file)
        let odd = builder.place("B", [40], to: sub)
        builder.bytes[odd.slot + 1] = 0x2A
        builder.put16(0x0001, odd.slot + 24)
        for copy in 0 ... 1 { builder.bytes[(1 + copy * builder.spf) * 512] = 0xF8 }
        let notices = try scan(builder.data).findings
        #expect(notices.count == 5)
        #expect(notices.allSatisfy { $0.severity == .notice })
        #expect(try defrag(builder).moves.count == 4)
    }

    // MARK: Applying

    @Test func onlyThePlannedImageIsReplaced() throws {
        let builder = Fat12Builder.scattered(.dd720, seed: 1, pool: Fat12Builder.crossingPool, free: 3)
        let plan = try defrag(builder)
        for offset in [0, 0x1FF, builder.bytes.count - 1] {
            var other = builder
            other.bytes[offset] ^= 1
            var image = other.data
            #expect(throws: DefragError.imageChanged) { try plan.apply(to: &image) }
            #expect(image == other.data)
        }
        var image = builder.data
        try plan.apply(to: &image)
        #expect(image == plan.optimizedImage)
        #expect(throws: DefragError.imageChanged) { try plan.apply(to: &image) }
    }

    // MARK: Check of the result

    private struct Fixture {
        var before = Fat12Builder()
        let after: Fat12Builder
        let sub: Fat12Builder.Item
        let system: Fat12Builder.Item
        let long: Fat12Builder.Item
        let gone: Fat12Builder.Item

        /// SUB goes to 2, A to 3 and 4, B to 5, LONG to 6.
        init() throws {
            before.addVolumeLabel()
            system = before.place("SYS", [30, 31], attributes: 0x04)
            sub = before.placeDirectory("SUB", [20])
            before.place("A", [22, 21], to: sub)
            before.place("B", [24], to: sub)
            long = before.placeLong("a long name", short: "ALONGN~1", [25])
            gone = before.place("GONE", [], size: 0)
            before.bytes[gone.slot] = 0xE5
            before.setFAT(40, 0xFF7)
            before.setFAT(21, 0xFF8)
            after = before.reading(try defrag(before).optimizedImage)
        }

        func fault(_ change: (inout Fat12Builder) -> Void) throws -> DefragFault? {
            var changed = after
            change(&changed)
            do {
                _ = try DefragVerifier.verify(changed.bytes, against: before.bytes, try scan(before.data))
                return nil
            } catch let fault as DefragFault {
                return fault
            }
        }
    }

    @Test func correctResultIsAccepted() throws {
        let fixture = try Fixture()
        #expect(fixture.after.rawOwners().map(\.clusters) == [[30, 31], [2], [3, 4], [5], [6]])
        #expect(try fixture.fault { _ in } == nil)
        // Remains in free clusters do not matter.
        #expect(try fixture.fault { $0.bytes[$0.clusterRange(100).lowerBound] = 9 } == nil)
    }

    @Test func wrongPlacesAreNoticed() throws {
        let fixture = try Fixture()
        let a = named("SUB/A", fixture.before.rawOwners()[2].slot)
        #expect(try fixture.fault { $0 = fixture.before } == .misplaced(named("SUB", fixture.sub)))
        // A valid cluster number, but not the expected one.
        #expect(try fixture.fault { builder in
            let entry = builder.clusterRange(2).lowerBound + 64
            builder.link([4, 3], end: 0xFF8)
            builder.put16(4, entry + 26)
        } == .misplaced(a))
        #expect(try fixture.fault { builder in
            builder.link([31, 30])
            builder.put16(31, fixture.system.slot + 26)
        } == .unmovableMoved(named("SYS", fixture.system)))
    }

    @Test func damageAndNewNoticesAreNoticed() throws {
        let fixture = try Fixture()
        let long = named("a long name", fixture.long)
        #expect(try fixture.fault { $0.bytes[0x0C] = 0 } == .unreadable)
        #expect(try fixture.fault { $0.link([60]) } == .damaged([.lostChain(chain([60]))]))
        for (slot, dot) in [(0, ScanDiskDot.current), (1, .parent)] {
            #expect(try fixture.fault { $0.put16(20, $0.clusterRange(2).lowerBound + slot * 32 + 26) } == .damaged([
                .dotWrongCluster(directory: named("SUB", fixture.sub), dot: dot, slot: fixture.after.clusterRange(2).lowerBound + slot * 32,
                                 actual: 20, expected: slot == 0 ? 2 : 0),
            ]))
        }
        #expect(try fixture.fault { $0.setAttributes(0xA0, of: fixture.long) }
            == .newNotice(.reservedAttributes(entry: long, attributes: 0xA0)))
    }

    @Test func changedEntriesAreNoticed() throws {
        let fixture = try Fixture()
        #expect(try fixture.fault { $0.bytes[fixture.system.slot] = 0x58 } == .entryChanged(named("SYS", fixture.system)))
        let added = try fixture.fault { _ = $0.place("NEW", [], size: 0) }
        guard case .entryChanged(let entry) = added else {
            Issue.record("a new file is not noticed: \(String(describing: added))")
            return
        }
        #expect(entry.name == "NEW")
    }

    /// Every byte that must not change, in turn.
    @Test func changedBytesAreNoticed() throws {
        let fixture = try Fixture()
        let after = fixture.after
        let slack = after.clusterRange(6).upperBound - 1
        let entry = after.clusterRange(2).lowerBound + 64
        for (what, offset) in [
            ("boot sector", 0x3E), ("reserved FAT entry", 513), ("label", after.rootSlots[0] + 22),
            ("deleted slot", fixture.gone.slot + 26), ("long name slot", fixture.long.longNameSlots[0] + 31),
            ("time", entry + 22), ("dot slot", after.clusterRange(2).lowerBound + 22), ("file contents", after.clusterRange(3).lowerBound),
            ("slack", slack), ("system file", after.clusterRange(31).lowerBound),
            ("slot behind the end", after.clusterRange(2).upperBound - 1), ("bad cluster", after.clusterRange(40).lowerBound),
            ("rest of the FAT", 10 * 512 - 1),
        ] {
            let fault = try fixture.fault { builder in
                builder.bytes[offset] ^= 0x10
                // Both copies alike, or ScanDisk finds it.
                if (512 ..< 10 * 512).contains(offset) { builder.bytes[offset + 9 * 512] ^= 0x10 }
            }
            #expect(fault == .unexpectedContents(lba: offset / 512), "\(what)")
        }
        for (what, cluster, value) in [("end mark", 4, 0xFFF), ("bad mark", 40, 0), ("new bad mark", 50, 0xFF7)] {
            #expect(try fixture.fault { $0.setFAT(cluster, value) } == .unexpectedContents(lba: 1), "\(what)")
        }
    }

    @Test func unsafeMovesAreNoticed() throws {
        var builder = Fat12Builder()
        builder.place("A", [20])
        let geometry = try scan(builder.data).geometry
        func fault(_ kind: DefragMoveKind, _ destination: Range<Int>, _ builder: Fat12Builder) -> DefragFault? {
            let move = DefragMove(kind: kind, owner: 0, position: 0, source: 20 ..< 21, destination: destination,
                                  originalClusters: [20], phases: [])
            do throws(DefragFault) {
                try DefragVerifier.verify(move, on: builder.bytes, geometry)
                return nil
            } catch {
                return error
            }
        }
        #expect(fault(.move, 2 ..< 5, builder) == nil)
        #expect(fault(.move, 18 ..< 21, builder) == .destinationInUse(cluster: 20))
        #expect(fault(.evacuation, 1 ..< 3, builder) == .destinationInUse(cluster: 1))
        for copy in 0 ... 1 {
            var differing = builder
            differing.setFAT(3, 0xFF7, copy: copy)
            #expect(fault(.move, 2 ..< 5, differing) == .destinationInUse(cluster: 3))
        }
        let swap = DefragMoveKind.swap(owner: 0, position: 0, originalCluster: 20)
        #expect(fault(swap, 21 ..< 22, builder) == .needlessSwap(freeCluster: 2))
        builder.confine(to: [])
        #expect(fault(swap, 21 ..< 22, builder) == nil)
    }
}
