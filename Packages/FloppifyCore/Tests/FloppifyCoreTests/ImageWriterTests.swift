import Foundation
import Testing
@testable import FloppifyCore

@Suite struct ImageWriterTests {
    private let image = FakeBlockDevice.pattern(.hd1440, seed: 3)

    private func position(_ track: Int) -> TrackPosition {
        TrackPosition(track: track, format: .hd1440)
    }

    @Test(arguments: FloppyFormat.allCases)
    func writesAndVerifies(format: FloppyFormat) async throws {
        let disk = FakeBlockDevice(format: format)
        let image = FakeBlockDevice.pattern(format, seed: 3)
        let report = try await ImageWriter(device: disk).write(image)
        #expect(report == WriteReport(format: format, retriedSectors: []))
        #expect(disk.contents == image)
        // Every track is written before the first one is read back.
        #expect(disk.calls.prefix(format.trackCount).allSatisfy { $0.kind == .write })
        #expect(disk.calls.dropFirst(format.trackCount).allSatisfy { $0.kind == .read })
        #expect(disk.calls.count == 2 * format.trackCount)
    }

    @Test func acceptsSliceOfLargerBuffer() async throws {
        let disk = FakeBlockDevice(format: .hd1440)
        let padded = Data(count: 100) + image
        _ = try await ImageWriter(device: disk).write(padded.dropFirst(100))
        #expect(disk.contents == image)
    }

    @Test(arguments: [0, 737_280, 1_474_559, 1_474_561])
    func rejectsSizeMismatchWithoutWriting(size: Int) async {
        let disk = FakeBlockDevice(format: .hd1440)
        await #expect(throws: ImageWriteError.imageSizeMismatch(expected: 1_474_560, actual: size)) {
            try await ImageWriter(device: disk).write(Data(count: size))
        }
        #expect(disk.calls.isEmpty)
    }

    @Test func rejectsWriteProtectedWithoutWriting() async {
        let disk = FakeBlockDevice(format: .hd1440, isWritable: false)
        await #expect(throws: ImageWriteError.writeProtected) {
            try await ImageWriter(device: disk).write(image)
        }
        #expect(disk.calls.isEmpty)
    }

    @Test func rejectsUnsupportedMediaWithoutWriting() async {
        let disk = FakeBlockDevice(contents: Data(count: 1_228_800))
        await #expect(throws: ImageWriteError.unsupportedMedia(byteCount: 1_228_800)) {
            try await ImageWriter(device: disk).write(Data(count: 1_228_800))
        }
        #expect(disk.calls.isEmpty)
    }

    @Test func transientErrorsAreRetried() async throws {
        let disk = FakeBlockDevice(format: .hd1440)
        disk.writeFaults[20] = 2
        disk.readFaults[40] = 3
        let (result, events) = await collecting { try await ImageWriter(device: disk).write(image, progress: $0) }
        #expect(try result.get().retriedSectors == Array(18 ..< 54))
        #expect(disk.contents == image)
        #expect(events.status(.write, lba: 20) == .retried)
        #expect(events.status(.verify, lba: 20) == .ok)
        #expect(events.status(.write, lba: 40) == .ok)
        #expect(events.status(.verify, lba: 40) == .retried)
    }

    @Test func permanentWriteErrorAbortsAfterThreeAttempts() async {
        let disk = FakeBlockDevice(format: .hd1440)
        disk.writeFaults[40] = FakeBlockDevice.always
        let (result, events) = await collecting { try await ImageWriter(device: disk).write(image, progress: $0) }
        #expect(throws: ImageWriteError.writeFailed(position(2))) { try result.get() }
        #expect(disk.writeCalls.map(\.lba) == [0, 18, 36, 36, 36])
        #expect(disk.calls.allSatisfy { $0.kind == .write })
        #expect(events.status(.write, lba: 36) == .bad)
        #expect(events.sectors(.write).map(\.lba) == Array(0 ..< 54))
        #expect(!events.contains(.phaseFinished(.write)))
    }

    @Test func verifyMismatchNamesFirstSector() async {
        let disk = FakeBlockDevice(format: .hd1440)
        disk.corruptOnWrite = [41, 43, 100]
        let (result, events) = await collecting { try await ImageWriter(device: disk).write(image, progress: $0) }
        #expect(throws: ImageWriteError.verifyMismatch(lba: 41)) { try result.get() }
        #expect(events.status(.verify, lba: 40) == .ok)
        #expect(events.status(.verify, lba: 41) == .mismatch)
        #expect(events.status(.verify, lba: 43) == .mismatch)
        #expect(events.sectors(.verify).count == 54)
    }

    @Test func unreadableTrackFailsVerifyAfterFourAttempts() async {
        let disk = FakeBlockDevice(format: .hd1440)
        disk.readFaults[40] = FakeBlockDevice.always
        let (result, events) = await collecting { try await ImageWriter(device: disk).write(image, progress: $0) }
        #expect(throws: ImageWriteError.verifyReadFailed(position(2))) { try result.get() }
        #expect(disk.calls.filter { $0.kind == .read && $0.lba == 36 }.count == 4)
        #expect(events.status(.verify, lba: 40) == .bad)
    }

    @Test func shortReadBackFailsVerify() async {
        let disk = FakeBlockDevice(format: .hd1440)
        disk.shortReads = [0]
        await #expect(throws: ImageWriteError.verifyReadFailed(position(0))) {
            try await ImageWriter(device: disk).write(image)
        }
    }

    @Test func vanishedDeviceAbortsWriteWithoutRetry() async {
        let disk = FakeBlockDevice(format: .hd1440)
        disk.goneOnWrite = 20
        await #expect(throws: ImageWriteError.deviceUnavailable(phase: .write, lba: 18)) {
            try await ImageWriter(device: disk).write(image)
        }
        #expect(disk.calls.count == 2)
    }

    @Test func vanishedDeviceAbortsVerifyWithoutRetry() async {
        let disk = FakeBlockDevice(format: .hd1440)
        disk.goneOnRead = 20
        await #expect(throws: ImageWriteError.deviceUnavailable(phase: .verify, lba: 18)) {
            try await ImageWriter(device: disk).write(image)
        }
        #expect(disk.calls.filter { $0.kind == .read }.count == 2)
    }

    @Test func bothPhasesCoverEverySectorOnceAndFinishOnce() async {
        let disk = FakeBlockDevice(format: .hd1440)
        let (_, events) = await collecting { try await ImageWriter(device: disk).write(image, progress: $0) }
        let total = FloppyFormat.hd1440.byteCount
        for phase in [OperationPhase.write, .verify] {
            #expect(events.sectors(phase).map(\.lba) == Array(0 ..< 2880))
            #expect(events.completedBytes(phase).filter { $0 == total }.count == 1)
            #expect(events.filter { $0 == .phaseFinished(phase) }.count == 1)
        }
    }

    @Test func cancellationStopsWriting() async {
        let disk = FakeBlockDevice(format: .hd1440)
        let image = image
        let result = await cancelling(disk, when: { $0.kind == .write && $0.lba == 180 }) {
            try await ImageWriter(device: disk).write(image)
        }
        #expect(throws: ImageWriteError.cancelled(phase: .write, nextTrack: 11)) { try result.get() }
        #expect(disk.calls.count == 11)
    }

    @Test func cancellationStopsVerifying() async {
        let disk = FakeBlockDevice(format: .hd1440)
        let image = image
        let result = await cancelling(disk, when: { $0.kind == .read && $0.lba == 180 }) {
            try await ImageWriter(device: disk).write(image)
        }
        #expect(throws: ImageWriteError.cancelled(phase: .verify, nextTrack: 11)) { try result.get() }
        #expect(disk.calls.count == 160 + 11)
    }

    @Test func cancellationBetweenPhasesSkipsVerify() async {
        let disk = FakeBlockDevice(format: .hd1440)
        let image = image
        let result = await cancelling(disk, when: { $0.kind == .write && $0.lba == 2862 }) {
            try await ImageWriter(device: disk).write(image)
        }
        #expect(throws: ImageWriteError.cancelled(phase: .verify, nextTrack: 0)) { try result.get() }
        #expect(disk.contents == image)
    }
}
