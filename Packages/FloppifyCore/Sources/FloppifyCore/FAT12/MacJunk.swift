/// Files and directories macOS leaves on FAT volumes. Nothing else is ever
/// removed by junk cleaning.
public enum MacJunk {
    /// Exact long names, matched without regard to ASCII case.
    public static let names = [
        ".DS_Store", ".Trashes", ".fseventsd", ".Spotlight-V100", ".TemporaryItems",
        ".DocumentRevisions-V100", ".apdisk", ".VolumeIcon.icns", ".metadata_never_index",
        ".com.apple.timemachine.donotpresent",
    ]
    /// AppleDouble files: any long name with this prefix.
    public static let appleDoublePrefix = "._"

    private static let folded = Set(names.map { fold($0) })

    /// Whether a long file name is junk. Short names must not be passed here.
    public static func matches(longName: String) -> Bool {
        longName.utf8.starts(with: appleDoublePrefix.utf8) || folded.contains(fold(longName))
    }

    /// Lowercases ASCII only, so no other character can fold into a listed name.
    private static func fold(_ name: String) -> [UInt8] {
        name.utf8.map { (0x41 ... 0x5A).contains($0) ? $0 + 0x20 : $0 }
    }
}
