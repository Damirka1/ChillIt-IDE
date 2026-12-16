import Foundation

/// The Android SDK on this machine: adb, the emulator and what Gradle needs to build with them.
public struct AndroidSDK: Sendable, Equatable {
    public let root: URL

    public var adb: URL { root.appendingPathComponent("platform-tools/adb" + Toolchain.exeSuffix) }
    public var emulator: URL { root.appendingPathComponent("emulator/emulator" + Toolchain.exeSuffix) }
    public var hasEmulator: Bool { FileManager.default.fileExists(atPath: emulator.path) }

    public static let notFound = L("Android SDK not found. Install it with Android Studio or set its folder in Settings → SDKs.")

    /// The folder from Settings, then the project's `local.properties`, the environment and the
    /// place Android Studio installs to. Only a folder with adb counts.
    public static func locate(project: URL? = nil, settings: SDKSettings = Toolchain.sdks,
                              environment: [String: String] = ProcessInfo.processInfo.environment,
                              home: URL = FileManager.default.homeDirectoryForCurrentUser) -> AndroidSDK? {
        var candidates: [String] = [(settings.android as NSString).expandingTildeInPath]
        if let project, let text = try? String(contentsOf: project.appendingPathComponent("local.properties"), encoding: .utf8),
           let path = sdkPath(inLocalProperties: text) { candidates.append(path) }
        candidates += ["ANDROID_HOME", "ANDROID_SDK_ROOT"].compactMap { environment[$0] }
        #if os(macOS)
        candidates.append(home.appendingPathComponent("Library/Android/sdk").path)
        #elseif os(Windows)
        if let local = environment["LOCALAPPDATA"] { candidates.append(local + "\\Android\\Sdk") }
        #else
        candidates.append(home.appendingPathComponent("Android/Sdk").path)
        #endif
        return candidates.lazy.filter { !$0.isEmpty }
            .map { AndroidSDK(root: URL(fileURLWithPath: $0, isDirectory: true)) }
            .first { FileManager.default.fileExists(atPath: $0.adb.path) }
    }

    /// `sdk.dir` of a Java properties file, where `:` and `\` are escaped.
    static func sdkPath(inLocalProperties text: String) -> String? {
        for line in text.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard parts.count == 2, parts[0] == "sdk.dir" else { continue }
            var path = "", escaped = false
            for character in parts[1] {
                if character == "\\", !escaped { escaped = true; continue }
                path.append(character)
                escaped = false
            }
            return path.isEmpty ? nil : path
        }
        return nil
    }

    /// The environment for Gradle, adb and the emulator. Without a JDK from Settings or JAVA_HOME,
    /// Android Studio's own runtime is used: the newest JDK on PATH is often too new for Gradle.
    public func environment(base: [String: String] = Toolchain.environment(), studioJDK: URL? = AndroidSDK.studioJDK()) -> [String: String] {
        var env = base
        env["ANDROID_HOME"] = WorkspacePaths.display(root)
        env["ANDROID_SDK_ROOT"] = WorkspacePaths.display(root)
        if (env["JAVA_HOME"] ?? "").isEmpty, let studioJDK { env["JAVA_HOME"] = WorkspacePaths.display(studioJDK) }
        return env
    }

    public static func studioJDK() -> URL? {
        #if os(macOS)
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let candidates = ["/Applications", home + "/Applications"].map { $0 + "/Android Studio.app/Contents/jbr/Contents/Home" }
        #elseif os(Windows)
        let candidates = [(ProcessInfo.processInfo.environment["ProgramFiles"] ?? "C:\\Program Files") + "\\Android\\Android Studio\\jbr"]
        #else
        let candidates = ["/opt/android-studio/jbr"]
        #endif
        return candidates.map { URL(fileURLWithPath: $0, isDirectory: true) }
            .first { FileManager.default.fileExists(atPath: $0.appendingPathComponent("bin/java" + Toolchain.exeSuffix).path) }
    }
}
