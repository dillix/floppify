/// The floppy formats Floppify supports. Anything else is unsupported.
public enum FloppyFormat: String, CaseIterable, Sendable {
    /// 3.5" double density, 737280 bytes.
    case dd720
    /// 3.5" high density, 1474560 bytes.
    case hd1440

    /// Sector size shared by every supported format.
    public static let bytesPerSector = 512

    /// Number of cylinders.
    public var cylinders: Int { 80 }

    /// Number of heads (sides).
    public var heads: Int { 2 }

    /// Sectors on one track.
    public var sectorsPerTrack: Int {
        switch self {
        case .dd720: 9
        case .hd1440: 18
        }
    }

    /// Total number of tracks; a track is one head of one cylinder.
    public var trackCount: Int { cylinders * heads }

    /// Total number of sectors.
    public var sectorCount: Int { trackCount * sectorsPerTrack }

    /// Exact size of the media, and of a raw image of it.
    public var byteCount: Int { sectorCount * Self.bytesPerSector }

    /// Short name for the UI.
    public var displayName: String {
        switch self {
        case .dd720: "720K"
        case .hd1440: "1.44M"
        }
    }

    /// The format whose size is exactly `byteCount`, if any.
    public init?(byteCount: Int) {
        guard let match = Self.allCases.first(where: { $0.byteCount == byteCount }) else { return nil }
        self = match
    }

    /// Track index for a cylinder and head. Tracks are numbered in image order.
    public func track(cylinder: Int, head: Int) -> Int {
        cylinder * heads + head
    }

    /// Cylinder and head of a track index.
    public func cylinderHead(ofTrack track: Int) -> (cylinder: Int, head: Int) {
        (track / heads, track % heads)
    }

    /// Track that contains a logical block address.
    public func track(containingLBA lba: Int) -> Int {
        lba / sectorsPerTrack
    }

    /// Logical block addresses on a track.
    public func sectors(inTrack track: Int) -> Range<Int> {
        let first = track * sectorsPerTrack
        return first ..< first + sectorsPerTrack
    }
}
