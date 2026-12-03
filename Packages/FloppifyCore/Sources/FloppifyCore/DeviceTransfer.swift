import Foundation

/// The media or drive went away at `lba`.
struct DeviceGone: Error {
    let lba: Int
}

/// Retried transfers shared by the disk operations.
enum DeviceTransfer {
    /// Reads with up to `retries` retries. `data` is nil if every attempt failed.
    static func read(
        _ device: any BlockDevice, lba: Int, count: Int, retries: Int
    ) throws(DeviceGone) -> (data: Data?, retried: Bool) {
        for attempt in 0 ... retries {
            do {
                let data = try device.read(lba: lba, count: count)
                // A short transfer is a failed transfer.
                if data.count == count * device.blockSize {
                    return (Data(data), attempt > 0)
                }
            } catch BlockDeviceError.deviceUnavailable {
                throw DeviceGone(lba: lba)
            } catch {
                continue
            }
        }
        return (nil, true)
    }

    /// Writes with up to `retries` retries.
    static func write(
        _ device: any BlockDevice, lba: Int, data: Data, retries: Int
    ) throws(DeviceGone) -> (succeeded: Bool, retried: Bool) {
        for attempt in 0 ... retries {
            do {
                try device.write(lba: lba, data: data)
                return (true, attempt > 0)
            } catch BlockDeviceError.deviceUnavailable {
                throw DeviceGone(lba: lba)
            } catch {
                continue
            }
        }
        return (false, true)
    }

    /// The catalog format of the media in `device`, if it is supported.
    static func format(of device: any BlockDevice) -> FloppyFormat? {
        guard device.blockSize == FloppyFormat.bytesPerSector else { return nil }
        return FloppyFormat.allCases.first { $0.sectorCount == device.blockCount }
    }

    /// Media size in bytes, for error messages; saturates instead of overflowing.
    static func byteCount(of device: any BlockDevice) -> Int {
        let (size, overflow) = device.blockSize.multipliedReportingOverflow(by: device.blockCount)
        return overflow ? Int.max : size
    }
}
