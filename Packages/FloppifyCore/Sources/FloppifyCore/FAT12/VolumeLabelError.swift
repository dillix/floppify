import Foundation

/// Why text cannot be a volume label.
public enum VolumeLabelError: Error, LocalizedError, Equatable, Sendable {
    case empty
    case tooLong
    case leadingSpace
    case invalidCharacter(Character)

    public var errorDescription: String? {
        switch self {
        case .empty: "Enter a label."
        case .tooLong: "A label has at most 11 characters."
        case .leadingSpace: "A label cannot start with a space."
        case .invalidCharacter(let character): "\"\(character)\" cannot be used in a label."
        }
    }
}
