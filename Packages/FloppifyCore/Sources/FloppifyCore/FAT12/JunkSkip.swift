/// A junk name that was deliberately kept.
public struct JunkSkip: Equatable, Sendable {
    public enum Reason: Equatable, Sendable {
        /// The entry itself has the System attribute.
        case systemAttribute
        /// A directory with a System entry somewhere inside it.
        case containsSystemEntry
        /// A root entry named like a DOS system file.
        case systemFileName
    }

    public let path: String
    public let reason: Reason
}
