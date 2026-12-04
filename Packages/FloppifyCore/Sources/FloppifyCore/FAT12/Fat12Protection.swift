/// Which entries file operations must not destroy on their own authority.
///
/// System and Read-only entries, and the DOS system file names in the root
/// whatever their attributes, are always protected. Hidden entries are too,
/// except that deleting a Hidden macOS junk entry needs no permission.
enum Fat12Protection {
    private static let rootNames = Set(
        ["IO.SYS", "MSDOS.SYS", "IBMBIO.COM", "IBMDOS.COM", "KERNEL.SYS"].map(Fat12NameFold.fold)
    )

    /// Whether add may never replace this entry.
    static func forbidsOverwrite(
        attributes: Fat12Attributes, shortName: String, longName: String?, inRoot: Bool
    ) -> Bool {
        !attributes.isDisjoint(with: [.system, .readOnly, .hidden])
            || isRootSystemFile(shortName: shortName, longName: longName, inRoot: inRoot)
    }

    /// Either name counts, as the two need not be related.
    private static func isRootSystemFile(shortName: String, longName: String?, inRoot: Bool) -> Bool {
        inRoot && [shortName, longName].compactMap { $0 }.map(Fat12NameFold.fold).contains(where: rootNames.contains)
    }

    /// Whether deleting this entry needs the caller's explicit permission.
    static func requiresPermissionToDelete(
        attributes: Fat12Attributes, shortName: String, longName: String?, inRoot: Bool
    ) -> Bool {
        guard forbidsOverwrite(attributes: attributes, shortName: shortName, longName: longName, inRoot: inRoot)
        else { return false }
        // Checked first: a junk long name must not exempt a system short name.
        if isRootSystemFile(shortName: shortName, longName: longName, inRoot: inRoot) { return true }
        // The junk cleaning rule: only a valid long name can be junk.
        let isHiddenJunk = attributes.contains(.hidden)
            && attributes.isDisjoint(with: [.system, .readOnly])
            && longName.map(MacJunk.matches) == true
        return !isHiddenJunk
    }
}
