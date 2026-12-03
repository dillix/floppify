import Testing
@testable import FloppifyCore

/// Made-up descriptors modeled on what DiskArbitration reports.
enum DiskFixtures {
    static let teac144 = DiskDescriptor(
        bsdName: "disk4", isWholeDisk: true, isInternal: false, isRemovable: true, isEjectable: true,
        deviceProtocol: "USB", vendor: "TEAC", model: "USB UF000x", mediaSize: 1_474_560, blockSize: 512,
        isWritable: true, isVirtual: false, isRootDisk: false, hasAPFSContainers: false
    )

    static var teac720: DiskDescriptor { with { $0.mediaSize = 737_280 } }
    static var teacNoMedia: DiskDescriptor { with { $0.mediaSize = 0 } }
    static var teacUnsupportedSize: DiskDescriptor { with { $0.mediaSize = 1_228_800 } }

    static let internalSSD = DiskDescriptor(
        bsdName: "disk0", isWholeDisk: true, isInternal: true, isRemovable: false, isEjectable: false,
        deviceProtocol: "Apple Fabric", vendor: "Apple", model: "APPLE SSD", mediaSize: 500_277_790_720,
        blockSize: 4096, isWritable: true, isVirtual: false, isRootDisk: false, hasAPFSContainers: true
    )

    static let apfsBootDisk = DiskDescriptor(
        bsdName: "disk3", isWholeDisk: true, isInternal: true, isRemovable: false, isEjectable: false,
        deviceProtocol: "Apple Fabric", vendor: "Apple", model: "APPLE SSD", mediaSize: 494_384_795_648,
        blockSize: 4096, isWritable: true, isVirtual: false, isRootDisk: true, hasAPFSContainers: true
    )

    static let externalUSBHDD = DiskDescriptor(
        bsdName: "disk5", isWholeDisk: true, isInternal: false, isRemovable: false, isEjectable: false,
        deviceProtocol: "USB", vendor: "WD", model: "Elements", mediaSize: 2_000_398_934_016,
        blockSize: 512, isWritable: true, isVirtual: false, isRootDisk: false, hasAPFSContainers: false
    )

    static let usbStick = DiskDescriptor(
        bsdName: "disk6", isWholeDisk: true, isInternal: false, isRemovable: true, isEjectable: true,
        deviceProtocol: "USB", vendor: "SanDisk", model: "Ultra", mediaSize: 30_752_636_928,
        blockSize: 512, isWritable: true, isVirtual: false, isRootDisk: false, hasAPFSContainers: false
    )

    static let hdiutilImage = DiskDescriptor(
        bsdName: "disk7", isWholeDisk: true, isInternal: false, isRemovable: true, isEjectable: true,
        deviceProtocol: "Virtual Interface", vendor: "Apple", model: "Disk Image", mediaSize: 1_474_560,
        blockSize: 512, isWritable: true, isVirtual: true, isRootDisk: false, hasAPFSContainers: false
    )

    static func with(_ change: (inout DiskDescriptor) -> Void) -> DiskDescriptor {
        var disk = teac144
        change(&disk)
        return disk
    }

    static func removing(_ field: DiskDescriptor.Field) -> DiskDescriptor {
        with { disk in
            switch field {
            case .bsdName: disk.bsdName = nil
            case .isWholeDisk: disk.isWholeDisk = nil
            case .isInternal: disk.isInternal = nil
            case .isRemovable: disk.isRemovable = nil
            case .isEjectable: disk.isEjectable = nil
            case .deviceProtocol: disk.deviceProtocol = nil
            case .vendor: disk.vendor = nil
            case .model: disk.model = nil
            case .mediaSize: disk.mediaSize = nil
            case .blockSize: disk.blockSize = nil
            case .isWritable: disk.isWritable = nil
            case .isVirtual: disk.isVirtual = nil
            case .isRootDisk: disk.isRootDisk = nil
            case .hasAPFSContainers: disk.hasAPFSContainers = nil
            }
        }
    }
}

@Suite struct DriveGuardTests {
    private func reasons(_ disk: DiskDescriptor) -> [DriveGuard.DenyReason] {
        if case .deny(let reasons) = DriveGuard.evaluate(disk) { return reasons }
        return []
    }

    @Test func allowsFloppies() {
        #expect(DriveGuard.evaluate(DiskFixtures.teac144) == .allow(.hd1440))
        #expect(DriveGuard.evaluate(DiskFixtures.teac720) == .allow(.dd720))
    }

    @Test func allowsWriteProtectedFloppyForReading() {
        #expect(DriveGuard.evaluate(DiskFixtures.with { $0.isWritable = false }) == .allow(.hd1440))
    }

    @Test func deniesInternalSSD() {
        let found = reasons(DiskFixtures.internalSSD)
        for expected: DriveGuard.DenyReason in [
            .internalDisk, .notRemovable, .notEjectable, .notUSB("Apple Fabric"), .apfsStore,
            .unsupportedBlockSize(4096), .unsupportedMediaSize(500_277_790_720),
        ] {
            #expect(found.contains(expected))
        }
    }

    @Test func deniesAPFSBootDisk() {
        let found = reasons(DiskFixtures.apfsBootDisk)
        #expect(found.contains(.rootDisk))
        #expect(found.contains(.apfsStore))
        #expect(found.contains(.internalDisk))
    }

    @Test func deniesExternalUSBHardDisk() {
        #expect(reasons(DiskFixtures.externalUSBHDD) == [
            .notRemovable, .notEjectable, .unsupportedMediaSize(2_000_398_934_016),
        ])
    }

    @Test func deniesUSBStick() {
        #expect(reasons(DiskFixtures.usbStick) == [.unsupportedMediaSize(30_752_636_928)])
    }

    @Test func deniesAttachedDiskImage() {
        #expect(reasons(DiskFixtures.hdiutilImage) == [.notUSB("Virtual Interface"), .virtualDisk])
    }

    @Test func deniesDriveWithoutMedia() {
        #expect(reasons(DiskFixtures.teacNoMedia) == [.noMedia])
    }

    @Test func deniesUnsupportedMediaSize() {
        #expect(reasons(DiskFixtures.teacUnsupportedSize) == [.unsupportedMediaSize(1_228_800)])
    }

    @Test(arguments: DiskDescriptor.Field.allCases)
    func deniesAnyMissingField(field: DiskDescriptor.Field) {
        #expect(reasons(DiskFixtures.removing(field)) == [.missingField(field)])
    }

    @Test func deniesEmptyDescriptor() {
        let found = reasons(DiskDescriptor())
        #expect(found.count == DiskDescriptor.Field.allCases.count)
        for field in DiskDescriptor.Field.allCases {
            #expect(found.contains(.missingField(field)))
        }
    }

    @Test func deniesBlankStrings() {
        #expect(reasons(DiskFixtures.with { $0.vendor = "  " }) == [.missingField(.vendor)])
        #expect(reasons(DiskFixtures.with { $0.model = "" }) == [.missingField(.model)])
    }

    // Each layer must hold on its own: break exactly one fact of a good floppy.
    @Test func eachRuleDeniesOnItsOwn() {
        let cases: [(DiskDescriptor, DriveGuard.DenyReason)] = [
            (DiskFixtures.with { $0.isWholeDisk = false }, .notWholeDisk),
            (DiskFixtures.with { $0.isInternal = true }, .internalDisk),
            (DiskFixtures.with { $0.isRemovable = false }, .notRemovable),
            (DiskFixtures.with { $0.isEjectable = false }, .notEjectable),
            (DiskFixtures.with { $0.deviceProtocol = "SATA" }, .notUSB("SATA")),
            (DiskFixtures.with { $0.isVirtual = true }, .virtualDisk),
            (DiskFixtures.with { $0.model = "disk image" }, .virtualDisk),
            (DiskFixtures.with { $0.isRootDisk = true }, .rootDisk),
            (DiskFixtures.with { $0.hasAPFSContainers = true }, .apfsStore),
            (DiskFixtures.with { $0.blockSize = 1024 }, .unsupportedBlockSize(1024)),
            (DiskFixtures.with { $0.mediaSize = 1_474_561 }, .unsupportedMediaSize(1_474_561)),
        ]
        for (disk, reason) in cases {
            #expect(reasons(disk) == [reason])
        }
    }

    @Test(arguments: ["disk4s1", "rdisk4", "/dev/disk4", "disk", "disk4 ", " disk4", "disk4/..", "disk٤", "sda"])
    func deniesOtherDeviceNames(name: String) {
        #expect(reasons(DiskFixtures.with { $0.bsdName = name }) == [.invalidBSDName])
    }
}
