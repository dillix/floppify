/// How names of added files are stored.
public enum Fat12NamingMode: Sendable {
    /// DOS 8.3 names only: uppercased, invalid characters replaced.
    case dos83
    /// Long (VFAT) names kept, with a generated short alias.
    case long
}
