import Foundation

/// Common frame of the in-place operations.
enum Fat12Edit {
    /// Runs `body` on a copy of a readable volume. `image` is replaced only if
    /// `body` succeeds.
    static func apply<Value>(
        to image: inout Data,
        _ body: (inout [UInt8], Fat12Volume) throws(Fat12EditError) -> Value
    ) throws(Fat12EditError) -> (value: Value, modification: ImageModification) {
        let before = [UInt8](image)
        let volume: Fat12Volume
        switch Fat12Volume.parse(before) {
        case .notFAT12(let rejection): throw .notFAT12(rejection)
        case .damaged(let damage): throw .truncated(damage)
        case .volume(let parsed): volume = parsed
        }
        var after = before
        let value = try body(&after, volume)
        let modification = ImageModification(from: before, to: after)
        if !modification.modifiedSectors.isEmpty { image = Data(after) }
        return (value, modification)
    }
}
