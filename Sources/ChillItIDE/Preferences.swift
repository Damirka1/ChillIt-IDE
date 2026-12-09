import Foundation

/// Writes preferences and flushes them at once. On Windows, swift-corelibs
/// Foundation keeps `UserDefaults` changes in memory until `synchronize()`,
/// so without it nothing survives a crash, a kill or an exit that skips teardown.
enum Preferences {
    static func set(_ value: Any?, forKey key: String) {
        UserDefaults.standard.set(value, forKey: key)
        UserDefaults.standard.synchronize()
    }
}
