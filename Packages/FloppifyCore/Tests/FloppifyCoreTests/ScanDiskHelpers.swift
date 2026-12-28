import Foundation
import Testing
@testable import FloppifyCore

/// The report on an image that must be readable. Also checks that the image
/// stays as it was.
func scan(_ image: Data, sourceLocation: SourceLocation = #_sourceLocation) throws -> ScanDiskReport {
    let before = [UInt8](image)
    let result = ScanDiskChecker.check(image)
    #expect([UInt8](image) == before, sourceLocation: sourceLocation)
    guard case .checked(let report) = result else {
        Issue.record("not checked: \(result)", sourceLocation: sourceLocation)
        throw CancellationError()
    }
    return report
}

/// Checks that exactly these findings and ownership gaps are reported.
@discardableResult
func expectScan(
    _ image: Data, _ findings: [ScanDiskFinding], gaps: [ScanDiskOwnershipGap] = [],
    sourceLocation: SourceLocation = #_sourceLocation
) throws -> ScanDiskReport {
    let report = try scan(image, sourceLocation: sourceLocation)
    #expect(report.findings == findings, sourceLocation: sourceLocation)
    #expect(report.analyses[0].ownershipGaps == gaps, sourceLocation: sourceLocation)
    #expect(report.analyses[0].ownershipIsComplete == gaps.isEmpty, sourceLocation: sourceLocation)
    return report
}

func named(_ path: String, _ item: Fat12Builder.Item) -> ScanDiskEntry { named(path, item.slot) }

func named(_ path: String, _ slot: Int) -> ScanDiskEntry {
    let components = path.split(separator: "/").map(String.init)
    return ScanDiskEntry(directory: components.dropLast(), name: components.last ?? "", slotOffset: slot)
}

func shared(_ path: String, _ item: Fat12Builder.Item, at cluster: Int, isDirectory: Bool = false) -> ScanDiskSharedOwner {
    ScanDiskSharedOwner(entry: named(path, item), isDirectory: isDirectory, firstSharedCluster: cluster)
}

func chain(_ clusters: [Int], _ end: ScanDiskChainEnd = .endOfChain) -> ScanDiskChain {
    ScanDiskChain(clusters: clusters, end: end)
}

extension Fat12Builder {
    /// Links clusters in the given order, without any directory entry.
    mutating func link(_ clusters: [Int], end: Int = 0xFFF, copy: Int? = nil) {
        for (index, cluster) in clusters.enumerated() {
            setFAT(cluster, index + 1 < clusters.count ? clusters[index + 1] : end, copy: copy)
        }
    }

    /// Adds a bare entry and returns it as an item without clusters.
    mutating func addEntry(
        _ name: [UInt8], attributes: UInt8, cluster: Int = 0, size: Int = 0, to directory: Item? = nil
    ) -> Item {
        let slot = addSlots([Self.rawEntry(name, attributes: attributes, cluster: cluster, size: size)], to: directory)
        return Item(slot: slot.first ?? 0, longNameSlots: [], clusters: [])
    }

    /// Offset of a slot in a one-cluster directory.
    func slot(_ index: Int, of directory: Item) -> Int {
        clusterRange(directory.clusters[0]).lowerBound + index * 32
    }
}
