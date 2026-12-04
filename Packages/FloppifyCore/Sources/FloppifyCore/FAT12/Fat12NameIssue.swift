/// Why a name cannot be stored.
public enum Fat12NameIssue: Error, Equatable, Sendable {
    case empty
    /// `.` or `..`.
    case dotName
    case forbiddenCharacter(Character)
    /// Longer than 255 UTF-16 units.
    case tooLong(units: Int)
    /// A DOS device name such as `CON`.
    case reservedDeviceName
    case trailingDotOrSpace
    /// Every numbered short name is taken.
    case aliasesExhausted
}
