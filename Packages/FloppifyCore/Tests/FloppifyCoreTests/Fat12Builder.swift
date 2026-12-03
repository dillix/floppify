import Foundation
import Testing
@testable import FloppifyCore

/// Builds FAT12 volumes for tests, independently of the code under test.
struct Fat12Builder {
    /// Where an added entry ended up.
    struct Item {
        let slot: Int
        let longNameSlots: [Int]
        let clusters: [Int]
    }

    let format: FloppyFormat
    var bytes: [UInt8]
    private var nextCluster = 2

    var spc: Int { format == .hd1440 ? 1 : 2 }
    var spf: Int { format == .hd1440 ? 9 : 3 }
    var rootEntries: Int { format == .hd1440 ? 224 : 112 }
    var clusterSize: Int { spc * 512 }
    var rootStart: Int { 1 + 2 * spf }
    var dataStart: Int { rootStart + rootEntries / 16 }
    var clusterCount: Int { (format.sectorCount - dataStart) / spc }
    var data: Data { Data(bytes) }

    init(_ format: FloppyFormat = .hd1440) {
        self.format = format
        bytes = [UInt8](repeating: 0, count: format.byteCount)
        bytes.replaceSubrange(0 ..< 11, with: [0xEB, 0x3C, 0x90] + Array("TESTOEM ".utf8))
        put16(512, 0x0B)
        bytes[0x0D] = UInt8(spc)
        put16(1, 0x0E)
        bytes[0x10] = 2
        put16(rootEntries, 0x11)
        put16(format.sectorCount, 0x13)
        bytes[0x15] = format == .hd1440 ? 0xF0 : 0xF9
        put16(spf, 0x16)
        put16(format.sectorsPerTrack, 0x18)
        put16(2, 0x1A)
        bytes[0x26] = 0x29
        put16(0x5678, 0x27)
        put16(0x1234, 0x29)
        bytes.replaceSubrange(0x2B ..< 0x3E, with: Array("NO NAME    FAT12   ".utf8))
        bytes[510] = 0x55
        bytes[511] = 0xAA
        setFAT(0, 0xF00 | Int(bytes[0x15]))
        setFAT(1, 0xFFF)
    }

    mutating func put16(_ value: Int, _ offset: Int) {
        bytes[offset] = UInt8(value & 0xFF)
        bytes[offset + 1] = UInt8(value >> 8 & 0xFF)
    }

    func fat(_ cluster: Int, copy: Int = 0) -> Int {
        let at = (1 + copy * spf) * 512 + cluster * 3 / 2
        let pair = Int(bytes[at]) | Int(bytes[at + 1]) << 8
        return cluster % 2 == 0 ? pair & 0xFFF : pair >> 4
    }

    /// Sets an entry in one copy, or in both.
    mutating func setFAT(_ cluster: Int, _ value: Int, copy: Int? = nil) {
        for index in copy.map({ [$0] }) ?? [0, 1] {
            let at = (1 + index * spf) * 512 + cluster * 3 / 2
            var pair = Int(bytes[at]) | Int(bytes[at + 1]) << 8
            pair = cluster % 2 == 0 ? (pair & 0xF000) | value : (pair & 0x000F) | value << 4
            put16(pair, at)
        }
    }

    func clusterRange(_ cluster: Int) -> Range<Int> {
        let start = dataStart * 512 + (cluster - 2) * clusterSize
        return start ..< start + clusterSize
    }

    var rootSlots: [Int] { (0 ..< rootEntries).map { rootStart * 512 + $0 * 32 } }

    private func slots(of directory: Item?) -> [Int] {
        guard let directory else { return rootSlots }
        return directory.clusters.flatMap { Array(stride(from: clusterRange($0).lowerBound,
                                                         to: clusterRange($0).upperBound, by: 32)) }
    }

    private mutating func allocate(_ count: Int) -> [Int] {
        let clusters = Array(nextCluster ..< nextCluster + count)
        nextCluster += count
        for (index, cluster) in clusters.enumerated() {
            setFAT(cluster, index == count - 1 ? 0xFFF : cluster + 1)
        }
        return clusters
    }

    /// An 11-byte short name from `BASE.EXT`.
    static func short(_ name: String) -> [UInt8] {
        if name == "." || name == ".." { return Array(name.utf8) + [UInt8](repeating: 0x20, count: 11 - name.count) }
        let parts = name.split(separator: ".", maxSplits: 1, omittingEmptySubsequences: false)
        let base = Array(parts[0].utf8) + [UInt8](repeating: 0x20, count: 8 - parts[0].utf8.count)
        let ext = parts.count > 1 ? Array(parts[1].utf8) : []
        return base + ext + [UInt8](repeating: 0x20, count: 3 - ext.count)
    }

    static func longEntries(_ units: [UInt16], short: [UInt8]) -> [[UInt8]] {
        let checksum = short.reduce(UInt8(0)) { ($0 >> 1 | $0 << 7) &+ $1 }
        var padded = units
        if padded.count % 13 != 0 { padded.append(0) }
        while padded.count % 13 != 0 { padded.append(0xFFFF) }
        let count = padded.count / 13
        return (1 ... count).reversed().map { sequence in
            var raw = [UInt8](repeating: 0, count: 32)
            raw[0] = UInt8(sequence) | (sequence == count ? 0x40 : 0)
            raw[11] = 0x0F
            raw[13] = checksum
            for (index, position) in [1, 3, 5, 7, 9, 14, 16, 18, 20, 22, 24, 28, 30].enumerated() {
                let unit = padded[(sequence - 1) * 13 + index]
                raw[position] = UInt8(unit & 0xFF)
                raw[position + 1] = UInt8(unit >> 8)
            }
            return raw
        }
    }

    /// Writes raw 32-byte slots into the first free run of a directory.
    mutating func addSlots(_ raws: [[UInt8]], to directory: Item? = nil) -> [Int] {
        let all = slots(of: directory)
        guard let start = all.indices.first(where: { index in
            index + raws.count <= all.count
                && all[index ..< index + raws.count].allSatisfy { bytes[$0] == 0 || bytes[$0] == 0xE5 }
        }) else {
            Issue.record("fixture directory is full")
            return []
        }
        let used = Array(all[start ..< start + raws.count])
        for (offset, raw) in zip(used, raws) { bytes.replaceSubrange(offset ..< offset + 32, with: raw) }
        return used
    }

    static func rawEntry(_ name: [UInt8], attributes: UInt8, cluster: Int, size: Int) -> [UInt8] {
        var raw = name + [UInt8](repeating: 0, count: 21)
        raw[11] = attributes
        // 1995-06-15 12:30:10
        raw.replaceSubrange(22 ..< 26, with: [0xC5, 0x63, 0xCF, 0x1E])
        raw[26] = UInt8(cluster & 0xFF)
        raw[27] = UInt8(cluster >> 8)
        for index in 0 ..< 4 { raw[28 + index] = UInt8(size >> (8 * index) & 0xFF) }
        return raw
    }

    @discardableResult
    mutating func addFile(
        _ name: String, long: String? = nil, attributes: UInt8 = 0x20, size: Int = 100, to directory: Item? = nil
    ) -> Item {
        let clusters = allocate((size + clusterSize - 1) / clusterSize)
        for (index, cluster) in clusters.enumerated() {
            let fill = UInt8(truncatingIfNeeded: cluster &* 31 &+ index &+ 1)
            bytes.replaceSubrange(clusterRange(cluster), with: repeatElement(fill, count: clusterSize))
        }
        return add(name, long: long, attributes: attributes, clusters: clusters, size: size, to: directory)
    }

    @discardableResult
    mutating func addDirectory(
        _ name: String, long: String? = nil, attributes: UInt8 = 0x10, to directory: Item? = nil
    ) -> Item {
        let clusters = allocate(1)
        let item = add(name, long: long, attributes: attributes, clusters: clusters, size: 0, to: directory)
        _ = addSlots([
            Self.rawEntry(Self.short("."), attributes: 0x10, cluster: clusters[0], size: 0),
            Self.rawEntry(Self.short(".."), attributes: 0x10, cluster: directory?.clusters.first ?? 0, size: 0),
        ], to: item)
        return item
    }

    private mutating func add(
        _ name: String, long: String?, attributes: UInt8, clusters: [Int], size: Int, to directory: Item?
    ) -> Item {
        let short = Self.short(name)
        let longRaw = long.map { Self.longEntries(Array($0.utf16), short: short) } ?? []
        let raw = Self.rawEntry(short, attributes: attributes, cluster: clusters.first ?? 0, size: size)
        let used = addSlots(longRaw + [raw], to: directory)
        return Item(slot: used.last ?? 0, longNameSlots: Array(used.dropLast()), clusters: clusters)
    }
}

/// The volume of an image that must parse.
func volume(_ data: Data, sourceLocation: SourceLocation = #_sourceLocation) throws -> Fat12Volume {
    guard case .volume(let volume) = Fat12Volume.parse(data) else {
        Issue.record("not a readable FAT12 volume", sourceLocation: sourceLocation)
        throw CancellationError()
    }
    return volume
}

/// Deterministic random numbers (SplitMix64).
struct SeededGenerator: RandomNumberGenerator {
    var state: UInt64

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

/// A valid volume with random damage in the boot sector, FATs and directories.
func mutatedVolume(seed: UInt64) -> Data {
    var random = SeededGenerator(state: seed)
    var builder = Fat12Builder(seed % 2 == 0 ? .hd1440 : .dd720)
    builder.addFile("IO.SYS", attributes: 0x07, size: 3000)
    let trash = builder.addDirectory("TRASHE~1", long: ".Trashes")
    builder.addFile("DS_STO~1", long: ".DS_Store", size: 2000, to: trash)
    let sub = builder.addDirectory("SUB")
    builder.addFile("_A~1", long: "._a file with a rather long name.txt", size: 5000, to: sub)
    builder.addDirectory("DEEPER", to: sub)
    let fats = 512 ..< builder.rootStart * 512
    let directories = [builder.rootStart * 512 ..< builder.rootStart * 512 + 512]
        + (trash.clusters + sub.clusters).map(builder.clusterRange)
    for _ in 0 ..< Int.random(in: 1 ... 12, using: &random) {
        let region: Range<Int> = switch Int.random(in: 0 ..< 10, using: &random) {
        case 0: 0 ..< 64
        case 1 ... 3: fats.lowerBound ..< fats.lowerBound + 64
        default: directories.randomElement(using: &random) ?? fats
        }
        builder.bytes[Int.random(in: region, using: &random)] = UInt8.random(in: .min ... .max, using: &random)
    }
    return builder.data
}
