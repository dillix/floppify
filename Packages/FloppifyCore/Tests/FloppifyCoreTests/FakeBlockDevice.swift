import Foundation
@testable import FloppifyCore

/// In-memory block device with injectable faults.
final class FakeBlockDevice: BlockDevice, @unchecked Sendable {
    struct Call: Equatable {
        enum Kind { case read, write }
        let kind: Kind
        let lba: Int
        let count: Int
    }

    /// Fault count for a sector that never succeeds.
    static let always = Int.max

    let blockSize: Int
    let blockCount: Int
    let isWritable: Bool

    private let lock = NSLock()
    private var storage: Data
    private var log: [Call] = []
    /// Remaining failures per LBA. Each call touching the sector consumes one.
    var readFaults: [Int: Int] = [:]
    var writeFaults: [Int: Int] = [:]
    /// Sectors stored with a flipped byte although the write reports success.
    var corruptOnWrite: Set<Int> = []
    /// The device disappears when a call touches this sector.
    var goneOnRead: Int?
    var goneOnWrite: Int?
    /// Sectors whose reads return too few bytes.
    var shortReads: Set<Int> = []
    /// Runs before each call, outside the lock.
    var onCall: (@Sendable (Call) -> Void)?

    init(contents: Data, blockSize: Int = 512, isWritable: Bool = true) {
        self.storage = Data(contents)
        self.blockSize = blockSize
        self.blockCount = contents.count / blockSize
        self.isWritable = isWritable
    }

    convenience init(format: FloppyFormat, isWritable: Bool = true) {
        self.init(contents: Data(count: format.byteCount), isWritable: isWritable)
    }

    /// Image whose every sector differs from its neighbours.
    static func pattern(_ format: FloppyFormat, seed: Int = 0) -> Data {
        Data((0 ..< format.byteCount).map { UInt8(truncatingIfNeeded: $0 / 512 &* 7 &+ $0 &+ seed) })
    }

    var contents: Data { locked { storage } }
    var calls: [Call] { locked { log } }
    var writeCalls: [Call] { calls.filter { $0.kind == .write } }

    func read(lba: Int, count: Int) throws -> Data {
        let call = Call(kind: .read, lba: lba, count: count)
        onCall?(call)
        return try locked {
            log.append(call)
            let range = lba ..< lba + count
            try check(range)
            if let goneOnRead, range.contains(goneOnRead) { throw BlockDeviceError.deviceUnavailable }
            if let failed = consume(&readFaults, in: range) {
                throw BlockDeviceError.ioFailure(lba: failed, code: 5)
            }
            let data = storage.subdata(in: lba * blockSize ..< (lba + count) * blockSize)
            return range.contains(where: shortReads.contains) ? data.dropLast() : data
        }
    }

    func write(lba: Int, data: Data) throws {
        let call = Call(kind: .write, lba: lba, count: data.count / blockSize)
        onCall?(call)
        try locked {
            log.append(call)
            guard isWritable else { throw BlockDeviceError.writeProtected }
            guard data.count % blockSize == 0 else { throw BlockDeviceError.misaligned }
            let range = lba ..< lba + data.count / blockSize
            try check(range)
            if let goneOnWrite, range.contains(goneOnWrite) { throw BlockDeviceError.deviceUnavailable }
            if let failed = consume(&writeFaults, in: range) {
                throw BlockDeviceError.ioFailure(lba: failed, code: 5)
            }
            storage.replaceSubrange(lba * blockSize ..< range.upperBound * blockSize, with: data)
            for sector in range where corruptOnWrite.contains(sector) {
                storage[sector * blockSize] ^= 0xFF
            }
        }
    }

    private func check(_ range: Range<Int>) throws {
        guard range.lowerBound >= 0, range.upperBound <= blockCount else { throw BlockDeviceError.outOfRange }
    }

    private func consume(_ faults: inout [Int: Int], in range: Range<Int>) -> Int? {
        var first: Int?
        for lba in range {
            guard let left = faults[lba], left > 0 else { continue }
            if left != Self.always { faults[lba] = left - 1 }
            first = first ?? lba
        }
        return first
    }

    private func locked<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }
}
