import Foundation

extension URL {
    /// The temporary folder without links in its path. On macOS it is given as `/var/…`, but folder listings
    /// and language servers name its files by the real path, `/private/var/…`.
    static var physicalTemporaryFolder: URL {
        #if !os(Windows)
        if let real = realpath(NSTemporaryDirectory(), nil) {
            defer { free(real) }
            return URL(fileURLWithPath: String(cString: real), isDirectory: true)
        }
        #endif
        return URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
    }
}
