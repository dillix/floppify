import Foundation

/// Changes an image file without ever leaving it half written: the result goes
/// to a temporary file beside it, which then replaces it in one step.
///
/// Extended attributes of the original are not carried over.
public enum ImageFile {
    /// Runs `body` on the contents of the file at `url` and stores the result.
    /// Nothing is written if `body` throws or changes nothing. A symlink is
    /// followed; a read-only file is refused.
    public static func edit<Value>(at url: URL, _ body: (inout Data) throws -> Value) throws -> Value {
        try edit(at: url, replace: replace, body)
    }

    /// `replace` moves the temporary file over the original; tests make it fail.
    static func edit<Value>(
        at url: URL, replace: (URL, URL) throws -> Void, _ body: (inout Data) throws -> Value
    ) throws -> Value {
        let target = url.resolvingSymlinksInPath()
        let (kind, attributes) = HostFileKind.attributes(of: target)
        guard kind == .file, let original = try? Data(contentsOf: target),
              let permissions = (attributes[.posixPermissions] as? NSNumber)?.intValue
        else { throw ImageFileError.unreadable(path: url.path) }
        // Renaming over a file needs no right to write it, so this must be checked.
        // The permission bits are looked at because root may write regardless.
        guard permissions & 0o222 != 0, (attributes[.immutable] as? NSNumber)?.boolValue != true,
              FileManager.default.isWritableFile(atPath: target.path)
        else { throw ImageFileError.notWritable(path: url.path) }

        var data = original
        let value = try body(&data)
        guard data != original else { return value }

        let temporary = target.deletingLastPathComponent()
            .appendingPathComponent(".floppify-\(UUID().uuidString).tmp")
        // Gone already if the replacement succeeded.
        defer { try? FileManager.default.removeItem(at: temporary) }
        do {
            try data.write(to: temporary, options: .withoutOverwriting)
            try FileManager.default.setAttributes([.posixPermissions: permissions], ofItemAtPath: temporary.path)
            let handle = try FileHandle(forWritingTo: temporary)
            defer { try? handle.close() }
            try handle.synchronize()
            try replace(temporary, target)
        } catch {
            throw ImageFileError.writeFailed(path: url.path)
        }
        return value
    }

    private static func replace(_ temporary: URL, _ target: URL) throws {
        guard rename(temporary.path, target.path) == 0 else {
            throw ImageFileError.writeFailed(path: target.path)
        }
    }
}
