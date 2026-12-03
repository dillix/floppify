import Foundation
import Testing
@testable import FloppifyCore

@Suite struct DiskEraserTests {
    private static let time = DosDateTime(year: 2000, month: 1, day: 2, hour: 3, minute: 4, second: 6)!

    private static func blank(_ format: FloppyFormat) -> Data {
        BlankImage.make(format: format, serial: 42, timestamp: time)
    }

    /// A used boot disk, so that leftovers of the old file system would show.
    private static func usedDisk(_ format: FloppyFormat = .hd1440, isWritable: Bool = true) -> FakeBlockDevice {
        FakeBlockDevice(contents: BootDisk(format).builder.data, isWritable: isWritable)
    }

    private static func erase(_ disk: FakeBlockDevice, progress: ProgressSink? = nil) async throws -> EraseOutcome {
        try await DiskEraser(device: disk).erase(serial: 42, timestamp: time, progress: progress)
    }

    private func summary(_ outcome: EraseOutcome) throws -> EraseSummary {
        guard case .formatted(let summary) = outcome else {
            Issue.record("not formatted: \(outcome)")
            throw CancellationError()
        }
        return summary
    }

    private func expectNoFileSystem(_ disk: FakeBlockDevice, sourceLocation: SourceLocation = #_sourceLocation) {
        guard case .notFAT12 = Fat12Volume.parse(disk.contents) else {
            Issue.record("the disk still claims a file system", sourceLocation: sourceLocation)
            return
        }
    }

    @Test(arguments: FloppyFormat.allCases)
    func cleanEraseEqualsBlankImage(format: FloppyFormat) async throws {
        let disk = Self.usedDisk(format)
        let (result, events) = await collecting { try await Self.erase(disk, progress: $0) }
        let summary = try summary(result.get())
        #expect(disk.contents == Self.blank(format))
        #expect(summary.badSectors == [])
        #expect(summary.badBytes == 0)
        #expect(summary.availableBytes == (format == .hd1440 ? 1_457_664 : 730_112))
        for phase in [OperationPhase.write, .verify] {
            #expect(events.sectors(phase).map(\.lba) == Array(0 ..< format.sectorCount))
            #expect(events.sectors(phase).allSatisfy { $0.status == .ok })
            #expect(events.completedBytes(phase).last == format.byteCount)
            #expect(events.filter { $0 == .phaseFinished(phase) }.count == 1)
        }
        // The boot sector is the last thing written.
        #expect(disk.writeCalls.last == FakeBlockDevice.Call(kind: .write, lba: 0, count: 1))
    }

    @Test func labelIsWritten() async throws {
        let disk = Self.usedDisk()
        _ = try await DiskEraser(device: disk).erase(label: try VolumeLabel("fresh"), serial: 42, timestamp: Self.time)
        #expect(try volume(disk.contents).label == "FRESH")
    }

    @Test func badDataSectorsAreMarked() async throws {
        let disk = Self.usedDisk()
        disk.writeFaults[100] = FakeBlockDevice.always
        disk.readFaults[200] = FakeBlockDevice.always
        disk.corruptOnWrite = [2879]
        let (result, events) = await collecting { try await Self.erase(disk, progress: $0) }
        let summary = try summary(result.get())

        #expect(summary.badSectors == [100, 200, 2879])
        #expect(summary.totalBytes == 1_457_664)
        #expect(summary.badBytes == 1536)
        #expect(summary.availableBytes == 1_456_128)
        let parsed = try volume(disk.contents)
        #expect(parsed.badClusters == [69, 169, 2848])
        #expect(parsed.problems == [])
        #expect(parsed.freeBytes == summary.availableBytes)
        #expect(events.status(.write, lba: 100) == .bad)
        #expect(events.status(.verify, lba: 100) == .bad)
        #expect(events.status(.write, lba: 200) == .ok)
        #expect(events.status(.verify, lba: 200) == .bad)
        #expect(events.status(.verify, lba: 2879) == .bad)
        #expect(events.sectors(.verify).count == 2880)

        // Both copies of each changed FAT sector are written and read back.
        let fatSectors = differingSectors(Self.blank(.hd1440).prefix(33 * 512), disk.contents.prefix(33 * 512))
        #expect(fatSectors == [1, 9, 10, 18])
        for lba in fatSectors {
            let write = disk.calls.lastIndex(of: .init(kind: .write, lba: lba, count: 1))
            let read = disk.calls.lastIndex(of: .init(kind: .read, lba: lba, count: 1))
            #expect(write != nil && read != nil && write! < read!)
        }
    }

    @Test func twoBadSectorsInOneClusterOn720K() async throws {
        let disk = Self.usedDisk(.dd720)
        disk.writeFaults[30] = FakeBlockDevice.always
        disk.writeFaults[31] = FakeBlockDevice.always
        let summary = try summary(await Self.erase(disk))
        #expect(summary.badSectors == [30, 31])
        #expect(summary.badBytes == 1024)
        #expect(summary.availableBytes == 730_112 - 1024)
        #expect(try volume(disk.contents).badClusters == [10])
    }

    /// First FAT, second FAT, root directory.
    @Test(arguments: [3, 12, 25], ["write", "read"])
    func badSystemSectorMakesDiskUnusable(lba: Int, kind: String) async throws {
        let disk = Self.usedDisk()
        if kind == "write" { disk.writeFaults[lba] = FakeBlockDevice.always }
        if kind == "read" { disk.readFaults[lba] = FakeBlockDevice.always }
        let outcome = try await Self.erase(disk)
        #expect(outcome == .unusable(badSystemSectors: [lba], bootSectorMayRemain: false))
        // The phase that found it stops after that track.
        let phase: FakeBlockDevice.Call.Kind = kind == "write" ? .write : .read
        #expect(disk.calls.filter { $0.kind == phase }.allSatisfy { $0.lba < 36 })
        expectNoFileSystem(disk)
    }

    @Test func unwritableBootSectorLeavesTheRestAlone() async throws {
        let disk = Self.usedDisk()
        disk.writeFaults[0] = FakeBlockDevice.always
        #expect(try await Self.erase(disk) == .unusable(badSystemSectors: [0], bootSectorMayRemain: true))
        #expect(disk.calls == Array(repeating: .init(kind: .write, lba: 0, count: 1), count: 3))
        #expect(disk.contents == BootDisk(.hd1440).builder.data)
    }

    @Test(arguments: ["read", "corrupt"])
    func uncheckableBootSectorStopsAtOnce(kind: String) async throws {
        let disk = Self.usedDisk()
        if kind == "read" { disk.readFaults[0] = FakeBlockDevice.always }
        if kind == "corrupt" { disk.corruptOnWrite = [0] }
        #expect(try await Self.erase(disk) == .unusable(badSystemSectors: [0], bootSectorMayRemain: true))
        #expect(disk.calls.allSatisfy { $0.lba == 0 && $0.count == 1 })
    }

    /// Runs `action` before the `number`th single-sector write of `lba`. Sector 0's
    /// first one clears it; the following ones happen at the end.
    private static func onSingleWrite(
        _ number: Int, of lba: Int, _ disk: FakeBlockDevice, _ action: @escaping @Sendable (FakeBlockDevice) -> Void
    ) {
        let counter = Counter()
        disk.onCall = { [unowned disk] call in
            guard call == .init(kind: .write, lba: lba, count: 1) else { return }
            counter.value += 1
            if counter.value == number { action(disk) }
        }
    }

    @Test func failedFATWriteLeavesNoFileSystem() async throws {
        let disk = Self.usedDisk()
        disk.writeFaults[100] = FakeBlockDevice.always
        Self.onSingleWrite(1, of: 1, disk) { $0.writeFaults[1] = FakeBlockDevice.always }
        let (result, events) = await collecting { try await Self.erase(disk, progress: $0) }
        #expect(try result.get() == .unusable(badSystemSectors: [1], bootSectorMayRemain: false))
        #expect(!events.contains(.phaseFinished(.verify)))
        expectNoFileSystem(disk)
    }

    @Test func unwritableFinalBootSectorStaysZeroed() async throws {
        let disk = Self.usedDisk()
        // Fails the three attempts of the final write, then works again.
        Self.onSingleWrite(2, of: 0, disk) { $0.writeFaults[0] = 3 }
        #expect(try await Self.erase(disk) == .unusable(badSystemSectors: [0], bootSectorMayRemain: false))
        expectNoFileSystem(disk)
    }

    @Test func bootSectorThatReadsBackWrongIsZeroed() async throws {
        let disk = Self.usedDisk()
        let counter = Counter()
        disk.onCall = { [unowned disk] call in
            guard call == .init(kind: .write, lba: 0, count: 1) else { return }
            counter.value += 1
            // Writes 2 to 4 are the final boot sector, 5 clears it.
            disk.corruptOnWrite = (2 ... 4).contains(counter.value) ? [0] : []
        }
        #expect(try await Self.erase(disk) == .unusable(badSystemSectors: [0], bootSectorMayRemain: false))
        expectNoFileSystem(disk)
    }

    @Test func bootSectorThatCannotBeClearedIsReported() async throws {
        let disk = Self.usedDisk()
        Self.onSingleWrite(2, of: 0, disk) { $0.corruptOnWrite = [0] }
        #expect(try await Self.erase(disk) == .unusable(badSystemSectors: [0], bootSectorMayRemain: true))
    }

    @Test func transientMismatchWhileCommittingIsRewritten() async throws {
        let disk = Self.usedDisk()
        let counter = Counter()
        disk.onCall = { [unowned disk] call in
            guard call == .init(kind: .write, lba: 0, count: 1) else { return }
            counter.value += 1
            disk.corruptOnWrite = counter.value == 2 ? [0] : []
        }
        #expect(try summary(await Self.erase(disk)).retriedSectors == [0])
        #expect(disk.contents == Self.blank(.hd1440))
    }

    @Test func deviceGoneAfterTheBootSectorIsReportedAsUnverified() async {
        let disk = Self.usedDisk()
        Self.onSingleWrite(2, of: 0, disk) { $0.goneOnRead = 0 }
        await #expect(throws: EraseError.unverifiedBootSector(lba: 0)) { try await Self.erase(disk) }
        #expect(EraseError.unverifiedBootSector(lba: 0).filesystemDestroyed == true)
    }

    @Test func transientErrorsAreRecovered() async throws {
        let disk = Self.usedDisk()
        disk.writeFaults[100] = 1
        disk.readFaults[200] = 1
        let (result, events) = await collecting { try await Self.erase(disk, progress: $0) }
        let summary = try summary(result.get())
        #expect(summary.badSectors == [])
        #expect(summary.retriedSectors == Array(90 ..< 108) + Array(198 ..< 216))
        #expect(events.status(.write, lba: 100) == .retried)
        #expect(events.status(.verify, lba: 200) == .retried)
        #expect(disk.contents == Self.blank(.hd1440))
    }

    @Test func refusalsDoNoIO() async {
        let protected = Self.usedDisk(isWritable: false)
        await #expect(throws: EraseError.writeProtected) { try await Self.erase(protected) }
        #expect(protected.calls.isEmpty)
        let odd = FakeBlockDevice(contents: Data(count: 1_228_800))
        await #expect(throws: EraseError.unsupportedMedia(byteCount: 1_228_800)) { try await Self.erase(odd) }
        #expect(odd.calls.isEmpty)
    }

    @Test func cancelBeforeFirstWriteLeavesDiskUntouched() async {
        let disk = Self.usedDisk()
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await Self.erase(disk)
        }
        let result = await task.result
        #expect(throws: EraseError.cancelled(phase: .write, nextTrack: 0, filesystemDestroyed: false)) {
            try result.get()
        }
        #expect(disk.calls.isEmpty)
        #expect(disk.contents == BootDisk(.hd1440).builder.data)
    }

    @Test(arguments: [
        (FakeBlockDevice.Call.Kind.write, 180, OperationPhase.write, 11),
        (.read, 180, .verify, 11),
        (.read, 2862, .verify, 160),
    ])
    func cancellationLeavesNoFileSystem(
        kind: FakeBlockDevice.Call.Kind, lba: Int, phase: OperationPhase, next: Int
    ) async {
        let disk = Self.usedDisk()
        let result = await cancelling(disk, when: { $0.kind == kind && $0.lba == lba }) {
            try await Self.erase(disk)
        }
        #expect(throws: EraseError.cancelled(phase: phase, nextTrack: next, filesystemDestroyed: true)) {
            try result.get()
        }
        expectNoFileSystem(disk)
    }

    @Test(arguments: ["write", "read"])
    func deviceGoneWhileClearingSectorZero(kind: String) async {
        let disk = Self.usedDisk()
        if kind == "write" { disk.goneOnWrite = 0 }
        if kind == "read" { disk.goneOnRead = 0 }
        let error = EraseError.deviceUnavailableWhileClearing(lba: 0)
        await #expect(throws: error) { try await Self.erase(disk) }
        #expect(disk.calls.count == (kind == "write" ? 1 : 2))
        #expect(error.filesystemDestroyed == nil)
        #expect(error.errorDescription?.hasSuffix(
            "The disk may no longer have a file system; erase it again."
        ) == true)
        // A write that never landed leaves the old disk as it was.
        if kind == "write" { #expect(disk.contents == BootDisk(.hd1440).builder.data) }
    }

    @Test func laterInterruptionsStayDefinite() {
        let errors: [EraseError] = [
            .deviceUnavailable(phase: .write, lba: 90, filesystemDestroyed: true),
            .cancelled(phase: .verify, nextTrack: 1, filesystemDestroyed: true),
        ]
        for error in errors {
            #expect(error.errorDescription?.hasSuffix("The disk no longer has a file system; erase it again.") == true)
        }
    }

    @Test func deviceGoneWhileWriting() async {
        let disk = Self.usedDisk()
        disk.goneOnWrite = 100
        await #expect(throws: EraseError.deviceUnavailable(phase: .write, lba: 90, filesystemDestroyed: true)) {
            try await Self.erase(disk)
        }
        #expect(disk.calls.count == 8)
        expectNoFileSystem(disk)
    }

    @Test func deviceGoneWhileVerifying() async {
        let disk = Self.usedDisk()
        disk.goneOnRead = 100
        await #expect(throws: EraseError.deviceUnavailable(phase: .verify, lba: 90, filesystemDestroyed: true)) {
            try await Self.erase(disk)
        }
        #expect(disk.calls.filter { $0.kind == .read }.count == 7)
        expectNoFileSystem(disk)
    }

    @Test func deviceGoneWhileMarking() async {
        let disk = Self.usedDisk()
        disk.writeFaults[100] = FakeBlockDevice.always
        disk.onCall = { [unowned disk] call in
            if call == .init(kind: .write, lba: 1, count: 1) { disk.goneOnWrite = 1 }
        }
        await #expect(throws: EraseError.deviceUnavailable(phase: .write, lba: 1, filesystemDestroyed: true)) {
            try await Self.erase(disk)
        }
        expectNoFileSystem(disk)
    }
}

private final class Counter: @unchecked Sendable {
    var value = 0
}
