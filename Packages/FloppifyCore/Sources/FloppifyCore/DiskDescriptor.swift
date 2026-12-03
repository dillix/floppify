/// Facts about a disk, as reported by the system.
///
/// Every property is optional: `nil` means unknown, and `DriveGuard` denies a
/// disk with any unknown fact.
public struct DiskDescriptor: Equatable, Sendable {
    /// Name of a field, for reporting which one is missing.
    public enum Field: String, CaseIterable, Sendable {
        case bsdName, isWholeDisk, isInternal, isRemovable, isEjectable
        case deviceProtocol, vendor, model, mediaSize, blockSize
        case isWritable, isVirtual, isRootDisk, hasAPFSContainers
    }

    /// BSD name without a path, such as `disk4`.
    public var bsdName: String?
    public var isWholeDisk: Bool?
    public var isInternal: Bool?
    public var isRemovable: Bool?
    public var isEjectable: Bool?
    /// Bus protocol, such as `USB`.
    public var deviceProtocol: String?
    public var vendor: String?
    public var model: String?
    /// Size of the inserted media in bytes; 0 when there is none.
    public var mediaSize: Int?
    public var blockSize: Int?
    public var isWritable: Bool?
    /// True for disk images and other virtual devices.
    public var isVirtual: Bool?
    /// True for the disk that holds `/`.
    public var isRootDisk: Bool?
    /// True if the disk is an APFS physical store or carries an APFS container.
    public var hasAPFSContainers: Bool?

    public init(
        bsdName: String? = nil,
        isWholeDisk: Bool? = nil,
        isInternal: Bool? = nil,
        isRemovable: Bool? = nil,
        isEjectable: Bool? = nil,
        deviceProtocol: String? = nil,
        vendor: String? = nil,
        model: String? = nil,
        mediaSize: Int? = nil,
        blockSize: Int? = nil,
        isWritable: Bool? = nil,
        isVirtual: Bool? = nil,
        isRootDisk: Bool? = nil,
        hasAPFSContainers: Bool? = nil
    ) {
        self.bsdName = bsdName
        self.isWholeDisk = isWholeDisk
        self.isInternal = isInternal
        self.isRemovable = isRemovable
        self.isEjectable = isEjectable
        self.deviceProtocol = deviceProtocol
        self.vendor = vendor
        self.model = model
        self.mediaSize = mediaSize
        self.blockSize = blockSize
        self.isWritable = isWritable
        self.isVirtual = isVirtual
        self.isRootDisk = isRootDisk
        self.hasAPFSContainers = hasAPFSContainers
    }
}
