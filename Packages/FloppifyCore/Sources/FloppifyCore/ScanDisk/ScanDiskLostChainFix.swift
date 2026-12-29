/// Makes files of lost chains, or frees them.
struct ScanDiskLostChainFix {
    private let bytes: [UInt8]
    private let geometry: Fat12Geometry
    private let timestamp: DosDateTime
    private let freeNotApplied: Bool

    static func free(_ chains: [ScanDiskChain]) -> [ScanDiskAction] { chains.map { .freeLostChain($0) } }

    /// All chains go to the root or, if its slots do not suffice, to one new
    /// directory. Nil if there is no room for that either.
    static func save(
        _ chains: [ScanDiskChain], _ bytes: [UInt8], _ geometry: Fat12Geometry, _ analysis: ScanDiskAnalysis,
        timestamp: DosDateTime, freeNotApplied: Bool, doubtful: Set<Int>
    ) -> [ScanDiskAction]? {
        guard !chains.isEmpty else { return [] }
        let fix = ScanDiskLostChainFix(bytes: bytes, geometry: geometry, timestamp: timestamp, freeNotApplied: freeNotApplied)
        let names = fix.namesInRoot(analysis)
        let space = ScanDiskFreeSpace(bytes, geometry, doubtful: doubtful, forbidden: analysis.freeTargets(ofOwnersExcept: []))
        return fix.saveInRoot(chains, avoiding: names) ?? fix.saveInDirectory(chains, avoiding: names, space)
    }

    private func saveInRoot(_ chains: [ScanDiskChain], avoiding names: Set<[UInt16]>) -> [ScanDiskAction]? {
        var slots = rootSlots()
        var number = 0
        var actions: [ScanDiskAction] = []
        for chain in chains {
            guard let name = Self.freeName(from: &number, avoiding: names, Self.fileName),
                  let new = newEntry(name, in: &slots) else { return nil }
            actions.append(.saveLostChain(chain, as: new, freeNotApplied: freeNotApplied))
        }
        return actions
    }

    private func saveInDirectory(
        _ chains: [ScanDiskChain], avoiding names: Set<[UInt16]>, _ space: ScanDiskFreeSpace
    ) -> [ScanDiskAction]? {
        var slots = rootSlots()
        var number = 0
        let slotsPerCluster = geometry.clusterSize / Fat12Geometry.directoryEntrySize
        // Two slots are `.` and `..`.
        let count = (chains.count + 2 + slotsPerCluster - 1) / slotsPerCluster
        var space = space
        guard let name = Self.freeName(from: &number, avoiding: names, Self.directoryName),
              let new = newEntry(name, in: &slots), let allocated = space.allocate(count) else { return nil }
        let offsets = allocated.clusters.flatMap { cluster in
            let range = geometry.byteRange(ofCluster: cluster)
            return stride(from: range.lowerBound, to: range.upperBound, by: Fat12Geometry.directoryEntrySize)
        }.dropFirst(2)
        return [.createDirectory(new, clusters: allocated.clusters, overwrittenClusters: allocated.overwritten)]
            + zip(chains, offsets).enumerated().map { index, item in
                .saveLostChain(item.0, as: ScanDiskNewEntry(
                    entry: ScanDiskEntry(directory: [name], name: Self.fileName(index), slotOffset: item.1),
                    modified: timestamp, deletedSlot: nil, endSlot: nil
                ), freeNotApplied: freeNotApplied)
            }
    }

    // MARK: Entries

    private func rootSlots() -> Fat12SlotMap {
        Fat12SlotMap(bytes, offsets: geometry.rootSlotOffsets,
                     slotsPerCluster: geometry.clusterSize / Fat12Geometry.directoryEntrySize)
    }

    private func newEntry(_ name: String, in slots: inout Fat12SlotMap) -> ScanDiskNewEntry? {
        guard let raw = Fat12ShortName(exactly: name)?.bytes,
              let place = slots.place(1, shortOnlyChecksum: LongNameAssembler.checksum(of: raw)) else { return nil }
        let offsets = geometry.rootSlotOffsets
        return ScanDiskNewEntry(
            entry: ScanDiskEntry(directory: [], name: name, slotOffset: offsets[place.slots.lowerBound]),
            modified: timestamp, deletedSlot: place.deleted.map { offsets[$0] }, endSlot: place.terminator.map { offsets[$0] }
        )
    }

    // MARK: Names

    /// Short and long names, folded for comparing.
    private func namesInRoot(_ analysis: ScanDiskAnalysis) -> Set<[UInt16]> {
        var names = Set(analysis.owners.filter { $0.entry.directory.isEmpty }.map { Fat12NameFold.fold($0.entry.name) })
        for offset in geometry.rootSlotOffsets {
            let slot = Fat12DirectorySlot(bytes, at: offset)
            if slot.isEnd { break }
            if !slot.isDeleted, !slot.isLongName { names.insert(Fat12NameFold.fold(slot.shortName)) }
        }
        return names
    }

    private static func fileName(_ number: Int) -> String { "FILE\(padded(number, to: 4)).CHK" }
    private static func directoryName(_ number: Int) -> String { "FOUND.\(padded(number, to: 3))" }

    private static func padded(_ number: Int, to length: Int) -> String {
        let digits = String(number)
        return String(repeating: "0", count: max(0, length - digits.count)) + digits
    }

    /// The first name not taken, from `number` on, which is moved behind it. Nil
    /// if the numbers run out.
    private static func freeName(
        from number: inout Int, avoiding names: Set<[UInt16]>, _ name: (Int) -> String
    ) -> String? {
        while Fat12ShortName(exactly: name(number)) != nil {
            let candidate = name(number)
            number += 1
            if !names.contains(Fat12NameFold.fold(candidate)) { return candidate }
        }
        return nil
    }
}
