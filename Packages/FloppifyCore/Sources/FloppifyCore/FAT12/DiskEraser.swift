import Foundation

/// Quick erase: writes an empty file system with DOS FORMAT semantics.
///
/// A failing sector does not stop the erase. Bad sectors in the data area are
/// marked in the FATs; one in the system area makes the disk unusable.
///
/// Sector 0 is zeroed and checked on its own before anything else is touched,
/// and the real boot sector is written only after everything else is written,
/// verified and marked. An erase interrupted or failing in between leaves no
/// file system claim; `EraseError` and `EraseOutcome` name the exceptions.
///
/// Progress events do not cover the initial clearing of sector 0 or the final
/// FAT and boot sector writes. A sector reported good during the run can still
/// fail there, so a sector map must overlay `badSystemSectors` from an
/// `EraseOutcome.unusable` result after the run.
public struct DiskEraser: Sendable {
    static let writeRetries = 2
    static let verifyReadRetries = 3
    /// Rewrite and read-back attempts for one sector that failed verification.
    static let recoveryAttempts = 2

    private let device: any BlockDevice

    public init(device: any BlockDevice) {
        self.device = device
    }

    /// Erases the disk. Cancellation of the calling task is honored between
    /// tracks and before the final writes. See `EraseError` and `EraseOutcome`
    /// for the state of a disk that was not formatted.
    public func erase(
        label: VolumeLabel? = nil,
        serial: UInt32 = .random(in: .min ... .max),
        timestamp: DosDateTime = .now(),
        progress: ProgressSink? = nil
    ) async throws(EraseError) -> EraseOutcome {
        let device = self.device
        return try await runBlockingOperation { (flag: CancellationFlag) throws(EraseError) -> EraseOutcome in
            defer { progress?.finish() }
            guard let format = DeviceTransfer.format(of: device) else {
                throw .unsupportedMedia(byteCount: DeviceTransfer.byteCount(of: device))
            }
            guard device.isWritable else { throw .writeProtected }
            let image = BlankImage.make(format: format, label: label, serial: serial, timestamp: timestamp)
            var run = Run(device: device, format: format, image: image, progress: progress, flag: flag)
            return try run.perform()
        }
    }

    private struct Run {
        let device: any BlockDevice
        let format: FloppyFormat
        /// The finished blank image.
        let image: Data
        let progress: ProgressSink?
        let flag: CancellationFlag

        private var phase = OperationPhase.write
        private var unwritable: Set<Int> = []
        private var bad: Set<Int> = []
        private var retried: Set<Int> = []

        init(device: any BlockDevice, format: FloppyFormat, image: Data,
             progress: ProgressSink?, flag: CancellationFlag) {
            self.device = device
            self.format = format
            self.image = image
            self.progress = progress
            self.flag = flag
        }

        mutating func perform() throws(EraseError) -> EraseOutcome {
            // The blank image just generated always has a valid layout.
            guard case .volume(let volume) = Fat12Volume.parse(image) else {
                throw .unsupportedMedia(byteCount: format.byteCount)
            }
            let geometry = volume.geometry

            // Sector 0 is zeros until `commit`.
            var staged = image
            staged.replaceSubrange(0 ..< FloppyFormat.bytesPerSector, with: Data(count: FloppyFormat.bytesPerSector))

            try checkCancellation(nextTrack: 0, destroyed: false)
            // Without a boot sector that can be cleared, leave the rest alone.
            let zeros = Data(count: FloppyFormat.bytesPerSector)
            do {
                guard try writeVerified(0, expected: zeros) else {
                    return .unusable(badSystemSectors: [0], bootSectorMayRemain: true)
                }
            } catch {
                throw .deviceUnavailableWhileClearing(lba: error.lba)
            }

            for pass in [OperationPhase.write, .verify] {
                phase = pass
                progress?.yield(.phaseStarted(pass, totalBytes: format.byteCount))
                for track in 0 ..< format.trackCount {
                    try checkCancellation(nextTrack: track, destroyed: true)
                    let position = TrackPosition(track: track, format: format)
                    progress?.yield(.trackStarted(pass, position))
                    let results: [SectorResult]
                    do {
                        results = pass == .write
                            ? try write(track: track, of: staged)
                            : try verify(track: track, against: staged)
                    } catch {
                        throw unavailable(error)
                    }
                    progress?.yield(.trackFinished(
                        pass, position, sectors: results,
                        completedBytes: format.sectors(inTrack: track).upperBound * FloppyFormat.bytesPerSector,
                        totalBytes: format.byteCount
                    ))
                    let system = bad.filter { $0 < geometry.dataStart }
                    if !system.isEmpty {
                        return .unusable(badSystemSectors: system.sorted(), bootSectorMayRemain: false)
                    }
                }
                if pass == .write { progress?.yield(.phaseFinished(pass)) }
            }

            try checkCancellation(nextTrack: format.trackCount, destroyed: true)
            let outcome = try commit(geometry)
            // Verification is complete only once the final sectors have passed.
            if case .formatted = outcome { progress?.yield(.phaseFinished(.verify)) }
            return outcome
        }

        private func checkCancellation(nextTrack: Int, destroyed: Bool) throws(EraseError) {
            if flag.isCancelled {
                throw .cancelled(phase: phase, nextTrack: nextTrack, filesystemDestroyed: destroyed)
            }
        }

        private func unavailable(_ gone: DeviceGone) -> EraseError {
            .deviceUnavailable(phase: phase, lba: gone.lba, filesystemDestroyed: true)
        }

        private mutating func write(track: Int, of staged: Data) throws(DeviceGone) -> [SectorResult] {
            let sectors = format.sectors(inTrack: track)
            let whole = try DeviceTransfer.write(
                device, lba: sectors.lowerBound, data: bytes(sectors, of: staged), retries: writeRetries
            )
            var results: [SectorResult] = []
            for lba in sectors {
                var status: SectorStatus = whole.retried ? .retried : .ok
                if !whole.succeeded {
                    let single = try DeviceTransfer.write(
                        device, lba: lba, data: bytes(lba ..< lba + 1, of: staged), retries: writeRetries
                    )
                    if !single.succeeded {
                        status = .bad
                        unwritable.insert(lba)
                        bad.insert(lba)
                    }
                }
                if status == .retried { retried.insert(lba) }
                results.append(SectorResult(lba: lba, status: status))
            }
            return results
        }

        private mutating func verify(track: Int, against staged: Data) throws(DeviceGone) -> [SectorResult] {
            let sectors = format.sectors(inTrack: track)
            let whole = try DeviceTransfer.read(
                device, lba: sectors.lowerBound, count: sectors.count, retries: verifyReadRetries
            )
            var results: [SectorResult] = []
            for lba in sectors {
                var status: SectorStatus = whole.retried ? .retried : .ok
                if unwritable.contains(lba) {
                    status = .bad
                } else {
                    let expected = bytes(lba ..< lba + 1, of: staged)
                    let index = lba - sectors.lowerBound
                    let actual = whole.data.map { bytes(index ..< index + 1, of: $0) }
                    if actual != expected {
                        status = try recover(lba, expected) ? .retried : .bad
                    }
                }
                if status == .bad { bad.insert(lba) }
                if status == .retried { retried.insert(lba) }
                results.append(SectorResult(lba: lba, status: status))
            }
            return results
        }

        /// Reads the sector on its own, then rewrites and reads it back.
        private func recover(_ lba: Int, _ expected: Data) throws(DeviceGone) -> Bool {
            if try DeviceTransfer.read(device, lba: lba, count: 1, retries: 0).data == expected { return true }
            for _ in 0 ..< recoveryAttempts {
                _ = try DeviceTransfer.write(device, lba: lba, data: expected, retries: 0)
                if try DeviceTransfer.read(device, lba: lba, count: 1, retries: 0).data == expected { return true }
            }
            return false
        }

        /// Marks bad clusters, then writes the boot sector. No cancellation here.
        private mutating func commit(_ geometry: Fat12Geometry) throws(EraseError) -> EraseOutcome {
            var final = image
            let badSectors = bad.sorted()
            if !badSectors.isEmpty {
                // Cannot be refused: a blank image and data sectors only.
                guard let marked = try? BadClusterMarker.mark(badSectors: badSectors, in: &final) else {
                    return .unusable(badSystemSectors: [], bootSectorMayRemain: false)
                }
                do {
                    for lba in marked.modifiedSectors {
                        guard try writeVerified(lba, expected: bytes(lba ..< lba + 1, of: final)) else {
                            return .unusable(badSystemSectors: [lba], bootSectorMayRemain: false)
                        }
                    }
                } catch {
                    throw unavailable(error)
                }
            }

            do {
                guard try writeVerified(0, expected: bytes(0 ..< 1, of: final)) else {
                    // A boot sector that does not read back must not stay behind.
                    let cleared = try writeVerified(0, expected: Data(count: FloppyFormat.bytesPerSector))
                    return .unusable(badSystemSectors: [0], bootSectorMayRemain: !cleared)
                }
            } catch {
                throw .unverifiedBootSector(lba: error.lba)
            }

            let badClusters = Set(badSectors.map { ($0 - geometry.dataStart) / geometry.sectorsPerCluster })
            return .formatted(EraseSummary(
                format: format,
                totalBytes: geometry.clusterCount * geometry.clusterSize,
                badBytes: badClusters.count * geometry.clusterSize,
                badSectors: badSectors,
                retriedSectors: retried.subtracting(bad).sorted()
            ))
        }

        /// Writes one sector and reads it back, rewriting it if it differs.
        private mutating func writeVerified(_ lba: Int, expected: Data) throws(DeviceGone) -> Bool {
            for attempt in 0 ... recoveryAttempts {
                phase = .write
                let written = try DeviceTransfer.write(device, lba: lba, data: expected, retries: writeRetries)
                guard written.succeeded else { return false }
                phase = .verify
                let readBack = try DeviceTransfer.read(device, lba: lba, count: 1, retries: verifyReadRetries)
                if readBack.data == expected {
                    if attempt > 0 || written.retried || readBack.retried { retried.insert(lba) }
                    return true
                }
            }
            return false
        }

        private func bytes(_ sectors: Range<Int>, of data: Data) -> Data {
            let size = FloppyFormat.bytesPerSector
            return data.subdata(in: sectors.lowerBound * size ..< sectors.upperBound * size)
        }
    }
}
