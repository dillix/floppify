/// Something that could not be extracted completely.
public struct Fat12ExtractSkip: Equatable, Sendable {
    public enum Reason: Equatable, Sendable {
        /// The cluster chain is shorter than the file, so the file was left out.
        case incompleteChain
        /// The directory is damaged; only its readable entries were extracted.
        case damagedDirectory
    }

    /// Path in the image.
    public let path: String
    public let reason: Reason
}
