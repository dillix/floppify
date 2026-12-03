import Foundation
import Testing
@testable import FloppifyCore

@Suite struct ImageReaderTests {
    private func device(_ format: FloppyFormat = .hd1440) -> FakeBlockDevice {
        FakeBlockDevice(contents: FakeBlockDevice.pattern(format))
    }

    private func attempts(_ device: FakeBlockDevice, lba: Int, count: Int) -> Int {
        device.calls.filter { $0 == .init(kind: .read, lba: lba, count: count) }.count
    }

    @Test(arguments: FloppyFormat.allCases)
    func readsByteExact(format: FloppyFormat) async throws {
        let disk = device(format)
        let result = try await ImageReader(device: disk).read()
        #expect(result.format == format)
        #expect(result.data == disk.contents)
        #expect(result.report == ReadReport(badSectors: [], retriedSectors: []))
        #expect(disk.calls.count == format.trackCount)
        #expect(disk.writeCalls.isEmpty)
    }

    @Test func transientTrackErrorIsRetried() async throws {
        let disk = device()
        disk.readFaults[20] = 2
        let (result, events) = await collecting { try await ImageReader(device: disk).read(progress: $0) }
        let read = try result.get()
        #expect(read.data == disk.contents)
        #expect(read.report.badSectors.isEmpty)
        #expect(read.report.retriedSectors == Array(18 ..< 36))
        #expect(events.status(.read, lba: 20) == .retried)
        #expect(events.status(.read, lba: 0) == .ok)
        #expect(attempts(disk, lba: 18, count: 18) == 3)
    }

    // 4 track attempts and 6 sector attempts; the last one still counts.
    @Test(arguments: [(4, false), (9, false), (10, true)])
    func retryLimits(faults: Int, isBad: Bool) async throws {
        let disk = device()
        disk.readFaults[5] = faults
        let read = try await ImageReader(device: disk).read()
        #expect(read.report.badSectors == (isBad ? [5] : []))
        #expect(read.report.retriedSectors.contains(5) == !isBad)
    }

    @Test func permanentBadSectorIsZeroFilledAndReported() async throws {
        let disk = device()
        disk.readFaults[5] = FakeBlockDevice.always
        let (result, events) = await collecting { try await ImageReader(device: disk).read(progress: $0) }
        let read = try result.get()

        var expected = disk.contents
        expected.replaceSubrange(5 * 512 ..< 6 * 512, with: Data(count: 512))
        #expect(read.data == expected)
        #expect(read.report.badSectors == [5])
        #expect(read.report.badByteCount == 512)
        #expect(read.report.retriedSectors == Array(0 ..< 18).filter { $0 != 5 })
        #expect(events.status(.read, lba: 5) == .bad)
        #expect(attempts(disk, lba: 0, count: 18) == 4)
        #expect(attempts(disk, lba: 5, count: 1) == 6)
        #expect(attempts(disk, lba: 6, count: 1) == 1)
    }

    @Test func shortReadCountsAsFailure() async throws {
        let disk = device()
        disk.shortReads = [7]
        let read = try await ImageReader(device: disk).read()
        #expect(read.report.badSectors == [7])
        #expect(read.data.count == FloppyFormat.hd1440.byteCount)
    }

    @Test func rejectsUnsupportedMedia() async {
        let disk = FakeBlockDevice(contents: Data(count: 1_228_800))
        await #expect(throws: ImageReadError.unsupportedMedia(byteCount: 1_228_800)) {
            try await ImageReader(device: disk).read()
        }
        #expect(disk.calls.isEmpty)
    }

    @Test func rejectsUnsupportedBlockSize() async {
        let disk = FakeBlockDevice(contents: Data(count: 1_474_560), blockSize: 1024)
        await #expect(throws: ImageReadError.unsupportedMedia(byteCount: 1_474_560)) {
            try await ImageReader(device: disk).read()
        }
    }

    @Test func vanishedDeviceAbortsWithoutRetry() async {
        let disk = device()
        disk.goneOnRead = 40
        let (result, events) = await collecting { try await ImageReader(device: disk).read(progress: $0) }
        #expect(throws: ImageReadError.deviceUnavailable(lba: 36)) { try result.get() }
        #expect(attempts(disk, lba: 36, count: 18) == 1)
        #expect(disk.calls.count == 3)
        #expect(!events.contains(.phaseFinished(.read)))
    }

    @Test func progressReachesTheEndExactlyOnce() async {
        let disk = device()
        disk.readFaults[100] = FakeBlockDevice.always
        let (_, events) = await collecting { try await ImageReader(device: disk).read(progress: $0) }
        let total = FloppyFormat.hd1440.byteCount
        let completed = events.completedBytes(.read)
        #expect(completed == completed.sorted())
        #expect(completed.filter { $0 == total }.count == 1)
        #expect(events.sectors(.read).map(\.lba) == Array(0 ..< 2880))
        #expect(events.first == .phaseStarted(.read, totalBytes: total))
        #expect(events.last == .phaseFinished(.read))
    }

    @Test func cancellationStopsBetweenTracks() async {
        let disk = device()
        let result = await cancelling(disk, when: { $0.lba == 10 * 18 }) {
            try await ImageReader(device: disk).read()
        }
        #expect(throws: ImageReadError.cancelled) { try result.get() }
        // The track in flight completes; no further one starts.
        #expect(disk.calls.count == 11)
    }
}
