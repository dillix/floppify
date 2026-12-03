/// A buffer with a sane FAT12 boot sector that cannot be read at all.
public enum Fat12Damage: Equatable, Sendable {
    /// The buffer is shorter than the volume its boot sector declares.
    case truncated(expectedBytes: Int, actualBytes: Int)
}
