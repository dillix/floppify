import Foundation

/// Decides whether a disk may be touched at all.
///
/// Only a whole, external, removable, ejectable, physical USB disk whose media
/// size is in the format catalog is allowed. Anything unknown is denied.
/// Write protection does not deny: such a disk may still be read.
public enum DriveGuard {
    /// Result of an evaluation.
    public enum Verdict: Equatable, Sendable {
        case allow(FloppyFormat)
        /// Every reason that applies, never empty.
        case deny([DenyReason])
    }

    /// Why a disk was denied.
    public enum DenyReason: Equatable, Sendable, CustomStringConvertible {
        case missingField(DiskDescriptor.Field)
        case invalidBSDName
        case notWholeDisk
        case internalDisk
        case notRemovable
        case notEjectable
        case notUSB(String)
        case virtualDisk
        case rootDisk
        case apfsStore
        case noMedia
        case unsupportedBlockSize(Int)
        case unsupportedMediaSize(Int)

        public var description: String {
            switch self {
            case .missingField(let field): "unknown or missing field: \(field.rawValue)"
            case .invalidBSDName: "not a whole-disk device name"
            case .notWholeDisk: "not a whole disk"
            case .internalDisk: "internal disk"
            case .notRemovable: "media is not removable"
            case .notEjectable: "media is not ejectable"
            case .notUSB(let name): "not a USB device (\(name))"
            case .virtualDisk: "virtual disk or disk image"
            case .rootDisk: "holds the running system"
            case .apfsStore: "holds an APFS container"
            case .noMedia: "no disk in the drive"
            case .unsupportedBlockSize(let size): "unsupported sector size: \(size) bytes"
            case .unsupportedMediaSize(let size): "unsupported media size: \(size) bytes"
            }
        }
    }

    /// Evaluates every rule and reports all failures.
    public static func evaluate(_ disk: DiskDescriptor) -> Verdict {
        var reasons: [DenyReason] = []

        func require<T>(_ value: T?, _ field: DiskDescriptor.Field) -> T? {
            if value == nil { reasons.append(.missingField(field)) }
            return value
        }
        func text(_ value: String?, _ field: DiskDescriptor.Field) -> String? {
            let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines)
            return require(trimmed?.isEmpty == false ? trimmed : nil, field)
        }

        if let name = text(disk.bsdName, .bsdName), !isWholeDiskName(disk.bsdName ?? name) {
            reasons.append(.invalidBSDName)
        }
        if require(disk.isWholeDisk, .isWholeDisk) == false { reasons.append(.notWholeDisk) }
        if require(disk.isInternal, .isInternal) == true { reasons.append(.internalDisk) }
        if require(disk.isRemovable, .isRemovable) == false { reasons.append(.notRemovable) }
        if require(disk.isEjectable, .isEjectable) == false { reasons.append(.notEjectable) }

        let bus = text(disk.deviceProtocol, .deviceProtocol)
        if let bus, bus != "USB" { reasons.append(.notUSB(bus)) }

        _ = text(disk.vendor, .vendor)
        let model = text(disk.model, .model)
        let virtual = require(disk.isVirtual, .isVirtual)
        if virtual == true
            || model?.caseInsensitiveCompare("Disk Image") == .orderedSame
            || bus?.caseInsensitiveCompare("Virtual Interface") == .orderedSame {
            reasons.append(.virtualDisk)
        }

        _ = require(disk.isWritable, .isWritable)
        if require(disk.isRootDisk, .isRootDisk) == true { reasons.append(.rootDisk) }
        if require(disk.hasAPFSContainers, .hasAPFSContainers) == true { reasons.append(.apfsStore) }

        let blockSize = require(disk.blockSize, .blockSize)
        let mediaSize = require(disk.mediaSize, .mediaSize)
        var format: FloppyFormat?
        if mediaSize == 0 {
            reasons.append(.noMedia)
        } else {
            if let blockSize, blockSize != FloppyFormat.bytesPerSector {
                reasons.append(.unsupportedBlockSize(blockSize))
            }
            if let mediaSize {
                format = FloppyFormat(byteCount: mediaSize)
                if format == nil { reasons.append(.unsupportedMediaSize(mediaSize)) }
            }
        }

        guard reasons.isEmpty, let format else { return .deny(reasons) }
        return .allow(format)
    }

    /// `disk` followed by ASCII digits only: no paths, slices or raw-device names.
    private static func isWholeDiskName(_ name: String) -> Bool {
        guard name.hasPrefix("disk") else { return false }
        let number = name.utf8.dropFirst(4)
        return !number.isEmpty && number.allSatisfy { (UInt8(ascii: "0") ... UInt8(ascii: "9")).contains($0) }
    }
}
