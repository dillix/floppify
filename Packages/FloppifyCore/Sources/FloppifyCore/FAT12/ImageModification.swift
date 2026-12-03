import Foundation

/// What an in-place operation changed.
public struct ImageModification: Equatable, Sendable {
    /// Sectors whose contents differ from before, ascending.
    public let modifiedSectors: [Int]

    /// Compares two buffers of equal length.
    init(from before: [UInt8], to after: [UInt8]) {
        let size = Fat12Geometry.bytesPerSector
        // `Data` compares much faster than array slices in unoptimized builds.
        let (old, new) = (Data(before), Data(after))
        modifiedSectors = stride(from: 0, to: old.count, by: size).compactMap { start in
            let range = start ..< min(start + size, old.count)
            return old.subdata(in: range) == new.subdata(in: range) ? nil : start / size
        }
    }
}
