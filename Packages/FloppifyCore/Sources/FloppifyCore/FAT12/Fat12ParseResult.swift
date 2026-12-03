/// Outcome of parsing a buffer. Parsing never fails with an error.
public enum Fat12ParseResult: Sendable {
    case notFAT12(Fat12Rejection)
    /// It looks like FAT12 but cannot be read.
    case damaged(Fat12Damage)
    /// Readable; see `Fat12Volume.problems` for damage inside it.
    case volume(Fat12Volume)
}
