import Foundation
import Testing
@testable import FloppifyCore

/// 1996-02-03 04:06:08, the date repairs give to new entries in tests.
let repairDate = DosDateTime(rawDate: 16 << 9 | 2 << 5 | 3, rawTime: 4 << 11 | 6 << 5 | 4)

/// Plans a repair and checks what must hold for every plan, using only the raw
/// bytes, the check and the writer.
@discardableResult
func fix(
    _ image: Data, lost: ScanDiskFixChoices.LostChains = .save, long: ScanDiskFixChoices.LongChains = .truncate,
    fat: Int? = nil, sourceLocation: SourceLocation = #_sourceLocation
) throws -> ScanDiskFixPlan {
    let choices = ScanDiskFixChoices(lostChains: lost, longChains: long, fatCopy: fat, timestamp: repairDate)
    let before = [UInt8](image)
    let plan = try ScanDiskFixer.plan(for: image, choices: choices)
    #expect([UInt8](image) == before, "planning changed the input", sourceLocation: sourceLocation)
    expectConsistent(plan, for: image, sourceLocation: sourceLocation)
    if plan.questions.isEmpty, !plan.actions.isEmpty {
        let again = try ScanDiskFixer.plan(for: plan.repairedImage, choices: choices)
        #expect(again.actions == [], "a second plan finds more to do", sourceLocation: sourceLocation)
        #expect(again.questions == [], sourceLocation: sourceLocation)
    }
    return plan
}

/// The preview is what happens, and the result is what the plan announces.
func expectConsistent(
    _ plan: ScanDiskFixPlan, for image: Data, _ comment: Comment? = nil,
    sourceLocation: SourceLocation = #_sourceLocation
) {
    guard case .checked(let report) = ScanDiskChecker.check(plan.repairedImage),
          case .checked(let input) = ScanDiskChecker.check(image) else {
        Issue.record("the repaired image is not readable", sourceLocation: sourceLocation)
        return
    }
    let crossLinked = { (findings: [ScanDiskFinding]) -> Set<Int> in
        var slots: Set<Int> = []
        for case .crossLink(let owners, _) in findings { slots.formUnion(owners.map(\.entry.slotOffset)) }
        return slots
    }
    #expect(crossLinked(report.findings).isSubset(of: crossLinked(input.analyses.flatMap(\.findings))),
            "the repair created a cross-link", sourceLocation: sourceLocation)
    #expect(plan.remainingFindings == report.findings, comment, sourceLocation: sourceLocation)
    #expect(plan.modification.modifiedSectors == differingSectors(image, plan.repairedImage), comment,
            sourceLocation: sourceLocation)
    var replayed = [UInt8](image)
    let writer = ScanDiskActionWriter(geometry: report.geometry)
    for action in plan.actions { writer.apply(action, to: &replayed) }
    #expect(Data(replayed) == plan.repairedImage, "the actions do not lead to the result", sourceLocation: sourceLocation)
    #expect(plan.repairedImage.prefix(512) == image.prefix(512), "the boot sector changed", sourceLocation: sourceLocation)
    if !plan.questions.isEmpty {
        #expect(plan.actions == [], comment, sourceLocation: sourceLocation)
        #expect(plan.repairedImage == image, comment, sourceLocation: sourceLocation)
    }
}

extension ScanDiskFixPlan {
    var repairs: [ScanDiskFileRepair] {
        actions.compactMap { if case .repairFile(let repair) = $0 { repair } else { nil } }
    }

    func repair(_ path: String, sourceLocation: SourceLocation = #_sourceLocation) throws -> ScanDiskFileRepair {
        try #require(repairs.first { $0.before.entry.path == path }, "no repair of \(path)", sourceLocation: sourceLocation)
    }

    /// Chain, path of the new file, and whether freeing was refused.
    var saved: [(chain: [Int], path: String, freeNotApplied: Bool)] {
        actions.compactMap {
            if case .saveLostChain(let chain, let new, let refused) = $0 { (chain.clusters, new.entry.path, refused) } else { nil }
        }
    }

    var freed: [[Int]] {
        actions.compactMap { if case .freeLostChain(let chain) = $0 { chain.clusters } else { nil } }
    }

    var endedDirectories: [String] {
        actions.compactMap { if case .endDirectoryChain(let owner) = $0 { owner.entry.path } else { nil } }
    }
}

/// A file as the raw bytes present it.
struct RawFile: Equatable {
    /// The short entry without its first cluster.
    let entry: [UInt8]
    let clusters: [Int]
    /// Nil if the chain does not hold the size.
    let contents: [UInt8]?
}

extension Fat12Builder {
    /// The same geometry with the bytes of `image`.
    func reading(_ image: Data) -> Fat12Builder {
        var copy = self
        copy.bytes = [UInt8](image)
        return copy
    }

    var maxCluster: Int { clusterCount + 1 }

    /// Clusters from `first` up to the end, a break or a repetition, and whether
    /// the chain ends properly.
    func chain(from first: Int, copy: Int = 0) -> (clusters: [Int], ends: Bool) {
        var clusters: [Int] = []
        var seen: Set<Int> = []
        var cluster = first
        while cluster >= 2, cluster <= maxCluster, ![0, 0xFF7].contains(fat(cluster, copy: copy)),
              seen.insert(cluster).inserted {
            clusters.append(cluster)
            cluster = fat(cluster, copy: copy)
        }
        return (clusters, cluster >= 0xFF8)
    }

    func firstCluster(at slot: Int) -> Int { Int(bytes[slot + 26]) | Int(bytes[slot + 27]) << 8 }

    func size(at slot: Int) -> Int { (0 ..< 4).reduce(0) { $0 | Int(bytes[slot + 28 + $1]) << (8 * $1) } }

    func file(at slot: Int, copy: Int = 0) -> RawFile {
        let first = firstCluster(at: slot)
        let (clusters, ends) = first == 0 ? ([], true) : chain(from: first, copy: copy)
        let data = clusters.flatMap { bytes[clusterRange($0)] }
        return RawFile(
            entry: Array(bytes[slot ..< slot + 26] + bytes[slot + 28 ..< slot + 32]), clusters: clusters,
            contents: ends && size(at: slot) <= data.count ? Array(data.prefix(size(at: slot))) : nil
        )
    }

    /// Every file and directory by its short path. Directories have the contents
    /// []. Names must be unique.
    func tree(copy: Int = 0) -> [String: RawFile] {
        var result: [String: RawFile] = [:]
        var pending: [(path: String, slots: [Int])] = [("", rootSlots)]
        var read: Set<Int> = []
        while let (path, slots) = pending.popLast() {
            for slot in slots {
                if bytes[slot] == 0 { break }
                let attributes = bytes[slot + 11]
                if bytes[slot] == 0xE5 || bytes[slot] == 0x2E || attributes & 0x08 != 0 { continue }
                let base = String(decoding: bytes[slot ..< slot + 8], as: UTF8.self)
                let ext = String(decoding: bytes[slot + 8 ..< slot + 11], as: UTF8.self)
                let name = (path + "/" + base + "." + ext).replacingOccurrences(of: " ", with: "")
                let file = file(at: slot, copy: copy)
                if attributes & 0x10 == 0 {
                    result[name] = file
                } else {
                    result[name] = RawFile(entry: file.entry, clusters: file.clusters, contents: [])
                    let new = file.clusters.filter { read.insert($0).inserted }
                    pending.append((name, new.flatMap { cluster in
                        Array(stride(from: clusterRange(cluster).lowerBound, to: clusterRange(cluster).upperBound, by: 32))
                    }))
                }
            }
        }
        return result
    }

    /// Fills clusters with a pattern that tells them apart.
    mutating func fill(_ clusters: [Int], seed: Int = 0) {
        for cluster in clusters {
            for (index, offset) in clusterRange(cluster).enumerated() {
                bytes[offset] = UInt8(truncatingIfNeeded: cluster &* 7 &+ cluster >> 8 &+ index &* 3 &+ seed | 1)
            }
        }
    }

    /// A file on the given clusters, filling them unless `size` is given.
    @discardableResult
    mutating func place(
        _ name: String, _ clusters: [Int], size: Int? = nil, attributes: UInt8 = 0x20, to directory: Item? = nil
    ) -> Item {
        link(clusters)
        fill(clusters)
        let item = addEntry(Self.short(name), attributes: attributes, cluster: clusters.first ?? 0, to: directory)
        setSize(size ?? clusters.count * clusterSize, at: item.slot)
        return Item(slot: item.slot, longNameSlots: [], clusters: clusters)
    }

    @discardableResult
    mutating func placeDirectory(_ name: String, _ clusters: [Int], to directory: Item? = nil) -> Item {
        link(clusters)
        for cluster in clusters { bytes.replaceSubrange(clusterRange(cluster), with: repeatElement(0, count: clusterSize)) }
        let item = addEntry(Self.short(name), attributes: 0x10, cluster: clusters[0], to: directory)
        let result = Item(slot: item.slot, longNameSlots: [], clusters: clusters)
        _ = addSlots([
            Self.rawEntry(Self.short("."), attributes: 0x10, cluster: clusters[0], size: 0),
            Self.rawEntry(Self.short(".."), attributes: 0x10, cluster: directory?.clusters.first ?? 0, size: 0),
        ], to: result)
        return result
    }

    mutating func setSize(_ size: Int, at slot: Int) {
        for index in 0 ..< 4 { bytes[slot + 28 + index] = UInt8(size >> (8 * index) & 0xFF) }
    }

    /// Uses up free clusters, from the highest, until `count` are left.
    mutating func leaveFree(_ count: Int) {
        let free = (2 ... maxCluster).filter { fat($0) == 0 }
        if free.count > count { place("FILLER", Array(free.dropFirst(count))) }
    }

    /// Uses up root slots until `count` are left.
    mutating func leaveRootSlots(_ count: Int) {
        let free = rootSlots.filter { bytes[$0] == 0 || bytes[$0] == 0xE5 }.count
        for number in 0 ..< max(0, free - count) { _ = addEntry(Self.short("R\(number)"), attributes: 0x20) }
    }

    /// Fills a directory so that it has no end marker.
    mutating func fillDirectory(_ directory: Item) {
        let slots = (0 ..< directory.clusters.count * clusterSize / 32).map { slot($0, of: directory) }
        for number in 0 ..< slots.count(where: { [0, 0xE5].contains(bytes[$0]) }) {
            _ = addEntry(Self.short("E\(number)"), attributes: 0x20, to: directory)
        }
    }

    func expectEqualFATs(sourceLocation: SourceLocation = #_sourceLocation) {
        let size = spf * 512
        #expect(bytes[512 ..< 512 + size] == bytes[512 + size ..< 512 + 2 * size], sourceLocation: sourceLocation)
    }
}
