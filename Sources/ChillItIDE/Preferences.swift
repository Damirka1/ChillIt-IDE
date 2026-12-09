import Foundation

/// Writes preferences and flushes them at once. On Windows, swift-corelibs
/// Foundation keeps `UserDefaults` changes in memory until `synchronize()`,
/// so without it nothing survives a crash, a kill or an exit that skips teardown.
enum Preferences {
    /// Benchmark runs read preferences but never change them (recent projects, session).
    nonisolated(unsafe) static var isReadOnly = false

    static func set(_ value: Any?, forKey key: String) {
        guard !isReadOnly else { return }
        UserDefaults.standard.set(value, forKey: key)
        UserDefaults.standard.synchronize()
    }
}
