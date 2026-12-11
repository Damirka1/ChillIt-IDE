import Foundation

extension Bundle {
    /// The target's resource bundle. SwiftPM's `Bundle.module` looks only next to the
    /// executable's bundle and in the build folder, so a packaged ChillIt.app (resources in
    /// Contents/Resources) built on another machine would stop with a fatal error.
    static let chillItResources: Bundle = {
        let name = "ChillItIDE_ChillItIDE.bundle"
        #if os(macOS)
        if let url = Bundle.main.resourceURL?.appendingPathComponent(name),
           let bundle = Bundle(url: url) {
            return bundle
        }
        #endif
        return Bundle.module
    }()
}
