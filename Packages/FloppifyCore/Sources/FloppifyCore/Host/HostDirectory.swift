import Foundation

/// Lists a host directory completely. `FileManager` is not used because on
/// macOS it appears to leave AppleDouble (`._*`) files out of its listings.
enum HostDirectory {
    /// Every entry but `.` and `..`, sorted; nil if the directory cannot be read.
    static func names(in url: URL) -> [String]? {
        guard let stream = opendir(url.path) else { return nil }
        defer { closedir(stream) }
        guard let offset = MemoryLayout<dirent>.offset(of: \dirent.d_name) else { return nil }
        var names: [String] = []
        while true {
            // Tells the end of the directory from a failure.
            errno = 0
            guard let entry = readdir(stream) else { return errno == 0 ? names.sorted() : nil }
            let start = UnsafeRawPointer(entry).advanced(by: offset)
            let name = String(cString: start.assumingMemoryBound(to: CChar.self))
            if name != ".", name != ".." { names.append(name) }
        }
    }
}
