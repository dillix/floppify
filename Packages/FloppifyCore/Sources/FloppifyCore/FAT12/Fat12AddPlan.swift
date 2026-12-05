/// Everything an add will do, decided before a byte changes.
struct Fat12AddPlan {
    enum Target {
        /// Index into `files`.
        case file(Int)
        /// Index into `directories`.
        case directory(Int)
    }

    /// A write into one directory slot, applied in order.
    enum SlotWrite {
        /// Only the first byte: an end marker or a deletion mark.
        case marker(slot: Int, value: UInt8)
        case longName(slot: Int, raw: [UInt8])
        case entry(slot: Int, name: [UInt8], modified: DosDateTime, target: Target)
    }

    struct Directory {
        var map: Fat12SlotMap
        /// Slot offsets it already has.
        let offsets: [Int]
        /// Clusters it already has; empty for the root and new directories.
        let chain: [Int]
        let isRoot: Bool
        let isNew: Bool
        /// Index of the parent, for new directories.
        let parent: Int?
        /// Date of `.` and `..`, for new directories.
        let modified: DosDateTime?
        let path: String
        var writes: [SlotWrite] = []
    }

    struct File {
        let contents: [UInt8]
        let path: String
    }

    struct Removal {
        let entry: Fat12Entry
        let path: String
    }

    var directories: [Directory] = []
    var files: [File] = []
    var removals: [Removal] = []
    var added: [Fat12AddedEntry] = []
    var clamped: [String] = []
}
