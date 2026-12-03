import Foundation

/// Writes a raw image to a floppy and verifies it.
///
/// The image must be exactly the size of the media. Each track is written whole,
/// with up to 2 retries; a track that still fails aborts the operation. Then every
/// track is read back, with up to 3 retries, and compared byte for byte.
public struct ImageWriter: Sendable {
    static let writeRetries = 2
    static let verifyReadRetries = 3

    private let device: any BlockDevice

    public init(device: any BlockDevice) {
        self.device = device
    }

    /// Writes and verifies `image`. Cancellation of the calling task is honored
    /// between tracks.
    public func write(_ image: Data, progress: ProgressSink? = nil) async throws(ImageWriteError) -> WriteReport {
        let device = self.device
        // Rebases slice indices so offsets below start at zero.
        let image = Data(image)
        return try await runBlockingOperation { (flag: CancellationFlag) throws(ImageWriteError) -> WriteReport in
            defer { progress?.finish() }
            let format = try Self.check(image, fits: device)
            var retried = Set<Int>()
            try Self.writePhase(image, format, device, progress, flag, &retried)
            try Self.verifyPhase(image, format, device, progress, flag, &retried)
            return WriteReport(format: format, retriedSectors: retried.sorted())
        }
    }

    /// Everything that can be refused before the first write.
    private static func check(_ image: Data, fits device: any BlockDevice) throws(ImageWriteError) -> FloppyFormat {
        guard let format = DeviceTransfer.format(of: device) else {
            throw .unsupportedMedia(byteCount: DeviceTransfer.byteCount(of: device))
        }
        guard image.count == format.byteCount else {
            throw .imageSizeMismatch(expected: format.byteCount, actual: image.count)
        }
        guard device.isWritable else { throw .writeProtected }
        return format
    }

    private static func writePhase(
        _ image: Data, _ format: FloppyFormat, _ device: any BlockDevice,
        _ progress: ProgressSink?, _ flag: CancellationFlag, _ retried: inout Set<Int>
    ) throws(ImageWriteError) {
        progress?.yield(.phaseStarted(.write, totalBytes: format.byteCount))
        var completed = 0
        for track in 0 ..< format.trackCount {
            if flag.isCancelled { throw .cancelled(phase: .write, nextTrack: track) }
            let position = TrackPosition(track: track, format: format)
            let sectors = format.sectors(inTrack: track)
            let data = bytes(of: sectors, in: image)
            progress?.yield(.trackStarted(.write, position))

            let outcome: (succeeded: Bool, retried: Bool)
            do {
                outcome = try DeviceTransfer.write(
                    device, lba: sectors.lowerBound, data: data, retries: writeRetries
                )
            } catch {
                throw .deviceUnavailable(phase: .write, lba: error.lba)
            }
            guard outcome.succeeded else {
                report(.write, position, sectors.map { SectorResult(lba: $0, status: .bad) },
                       completed, format, progress)
                throw .writeFailed(position)
            }
            if outcome.retried { retried.formUnion(sectors) }
            completed += data.count
            let status: SectorStatus = outcome.retried ? .retried : .ok
            report(.write, position, sectors.map { SectorResult(lba: $0, status: status) },
                   completed, format, progress)
        }
        progress?.yield(.phaseFinished(.write))
    }

    private static func verifyPhase(
        _ image: Data, _ format: FloppyFormat, _ device: any BlockDevice,
        _ progress: ProgressSink?, _ flag: CancellationFlag, _ retried: inout Set<Int>
    ) throws(ImageWriteError) {
        progress?.yield(.phaseStarted(.verify, totalBytes: format.byteCount))
        var completed = 0
        for track in 0 ..< format.trackCount {
            if flag.isCancelled { throw .cancelled(phase: .verify, nextTrack: track) }
            let position = TrackPosition(track: track, format: format)
            let sectors = format.sectors(inTrack: track)
            progress?.yield(.trackStarted(.verify, position))

            let outcome: (data: Data?, retried: Bool)
            do {
                outcome = try DeviceTransfer.read(
                    device, lba: sectors.lowerBound, count: sectors.count, retries: verifyReadRetries
                )
            } catch {
                throw .deviceUnavailable(phase: .verify, lba: error.lba)
            }
            guard let readBack = outcome.data else {
                report(.verify, position, sectors.map { SectorResult(lba: $0, status: .bad) },
                       completed, format, progress)
                throw .verifyReadFailed(position)
            }
            if outcome.retried { retried.formUnion(sectors) }

            let matched: SectorStatus = outcome.retried ? .retried : .ok
            let results = sectors.map { lba in
                let sector = lba - sectors.lowerBound ..< lba - sectors.lowerBound + 1
                let same = bytes(of: sector, in: readBack) == bytes(of: lba ..< lba + 1, in: image)
                return SectorResult(lba: lba, status: same ? matched : .mismatch)
            }
            completed += readBack.count
            report(.verify, position, results, completed, format, progress)
            if let first = results.first(where: { $0.status == .mismatch }) {
                throw .verifyMismatch(lba: first.lba)
            }
        }
        progress?.yield(.phaseFinished(.verify))
    }

    private static func bytes(of sectors: Range<Int>, in data: Data) -> Data {
        let size = FloppyFormat.bytesPerSector
        return data.subdata(in: sectors.lowerBound * size ..< sectors.upperBound * size)
    }

    private static func report(
        _ phase: OperationPhase, _ position: TrackPosition, _ sectors: [SectorResult],
        _ completed: Int, _ format: FloppyFormat, _ progress: ProgressSink?
    ) {
        progress?.yield(.trackFinished(
            phase, position, sectors: sectors, completedBytes: completed, totalBytes: format.byteCount
        ))
    }
}
