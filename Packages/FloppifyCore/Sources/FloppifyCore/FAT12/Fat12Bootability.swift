/// Whether a disk can be expected to boot.
public enum Fat12Bootability: Equatable, Sendable {
    /// Boot signature and DOS system files in the root.
    case systemDisk
    /// Boot signature, no system files, and boot code that is not Floppify's own.
    case unknownBootCode
    /// No boot signature, or Floppify's blank boot sector.
    case notBootable
}
