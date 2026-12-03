import Foundation

/// Reads a whole floppy into a raw image.
///
/// Each track is read whole, with up to 3 retries. A track that still fails is
/// read sector by sector, each with up to 5 retries. A sector that never reads
/// is filled with zeros and reported; that is a warning, not a failure.
public struct ImageReader: Sendable {
    static let trackRetries = 3
    static let sectorRetries = 5

    private let device: any BlockDevice

    public init(device: any BlockDevice) {
        self.device = device
    }

    /// Reads the media. Cancellation of the calling task is honored between tracks.
    public func read(progress: ProgressSink? = nil) async throws(ImageReadError) -> ReadResult {
        let device = self.device
        return try await runBlockingOperation { (flag: CancellationFlag) throws(ImageReadError) -> ReadResult in
            defer { progress?.finish() }
            return try Self.readDisk(device, progress: progress, flag: flag)
        }
    }

    private static func readDisk(
        _ device: any BlockDevice, progress: ProgressSink?, flag: CancellationFlag
    ) throws(ImageReadError) -> ReadResult {
        guard let format = DeviceTransfer.format(of: device) else {
            throw .unsupportedMedia(byteCount: DeviceTransfer.byteCount(of: device))
        }
        var image = Data(capacity: format.byteCount)
        var bad: [Int] = []
        var retried: [Int] = []

        progress?.yield(.phaseStarted(.read, totalBytes: format.byteCount))
        for track in 0 ..< format.trackCount {
            if flag.isCancelled { throw .cancelled }
            let position = TrackPosition(track: track, format: format)
            progress?.yield(.trackStarted(.read, position))

            let (data, results): (Data, [SectorResult])
            do {
                (data, results) = try readTrack(device, sectors: format.sectors(inTrack: track))
            } catch {
                throw .deviceUnavailable(lba: error.lba)
            }
            image.append(data)
            bad += results.filter { $0.status == .bad }.map(\.lba)
            retried += results.filter { $0.status == .retried }.map(\.lba)

            progress?.yield(.trackFinished(
                .read, position, sectors: results,
                completedBytes: image.count, totalBytes: format.byteCount
            ))
        }
        progress?.yield(.phaseFinished(.read))
        return ReadResult(format: format, data: image, report: ReadReport(badSectors: bad, retriedSectors: retried))
    }

    private static func readTrack(
        _ device: any BlockDevice, sectors: Range<Int>
    ) throws(DeviceGone) -> (Data, [SectorResult]) {
        let whole = try DeviceTransfer.read(
            device, lba: sectors.lowerBound, count: sectors.count, retries: trackRetries
        )
        if let data = whole.data {
            let status: SectorStatus = whole.retried ? .retried : .ok
            return (data, sectors.map { SectorResult(lba: $0, status: status) })
        }

        var data = Data()
        var results: [SectorResult] = []
        for lba in sectors {
            let sector = try DeviceTransfer.read(device, lba: lba, count: 1, retries: sectorRetries)
            data.append(sector.data ?? Data(count: FloppyFormat.bytesPerSector))
            // The track already needed retries, so a success here is never `ok`.
            results.append(SectorResult(lba: lba, status: sector.data == nil ? .bad : .retried))
        }
        return (data, results)
    }
}
