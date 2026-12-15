import Foundation

/// A Gradle module that builds an Android app.
public struct AndroidModule: Sendable, Equatable {
    /// The module's folder name, or the project name when the app is the root project.
    public let name: String
    public let directory: URL
    /// The folder with `settings.gradle`, where Gradle runs.
    public let gradleRoot: URL
    /// Gradle path such as `:app`; empty for the root project.
    public let path: String

    /// Builds the module's debug APK.
    public var assembleTask: String { path + ":assembleDebug" }

    /// Finds the app modules among the indexed build scripts. Reads files; call it off the main thread.
    public static func find(in index: WorkspaceFileIndex) -> [AndroidModule] {
        find(buildScripts: index.entries.filter { ["build.gradle", "build.gradle.kts"].contains($0.name) }.map(\.url), workspace: index.root)
    }

    static func find(buildScripts: [URL], workspace: URL) -> [AndroidModule] {
        buildScripts.compactMap { script -> AndroidModule? in
            guard let text = try? String(contentsOf: script, encoding: .utf8), isApplication(buildScript: text) else { return nil }
            return AndroidModule(directory: script.deletingLastPathComponent().standardizedFileURL)
        }.sorted { $0.directory.path < $1.directory.path }
    }

    init(directory: URL) {
        self.directory = directory
        // The workspace may be the module itself, so look above it too.
        var root = directory, parts: [String] = []
        while Self.settings(in: root) == nil, root.path != root.deletingLastPathComponent().path {
            parts.insert(root.lastPathComponent, at: 0)
            root = root.deletingLastPathComponent()
        }
        if Self.settings(in: root) == nil { root = directory; parts = [] }
        gradleRoot = root
        path = parts.map { ":" + $0 }.joined()
        name = parts.last ?? Self.settings(in: root).flatMap(Self.projectName) ?? directory.lastPathComponent
    }

    private static func settings(in folder: URL) -> String? {
        ["settings.gradle.kts", "settings.gradle"].lazy
            .compactMap { try? String(contentsOf: folder.appendingPathComponent($0), encoding: .utf8) }.first
    }

    static func projectName(inSettings text: String) -> String? {
        text.firstMatch(of: /rootProject\.name\s*=\s*["']([^"']+)["']/).map { String($0.1) }
    }

    /// True when the script applies the Android application plugin, by id, by version catalog alias
    /// or through a convention plugin named after it.
    static func isApplication(buildScript text: String) -> Bool {
        text.split(whereSeparator: \.isNewline).contains { raw in
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.hasPrefix("//"), !line.hasPrefix("*"), !line.contains(/apply\s*\(?\s*false/) else { return false }
            return line.contains(/\bid\s*\(?\s*["'][\w.\-]*android\.application["']/)
                || line.contains(/alias\s*\(\s*\w+\.plugins\.[\w.]*android\.?application\s*\)/.ignoresCase())
                || line.contains(/apply\s*\(?\s*plugin\s*[:=]\s*["'][\w.\-]*android\.application["']/)
        }
    }

    /// One configuration per module. Configurations are told apart by name, so modules with the
    /// same one, such as `app` of two projects, also get their folder.
    public static func runConfigurations(for modules: [AndroidModule], in workspace: URL) -> [RunConfiguration] {
        let counts = Dictionary(grouping: modules, by: \.name).mapValues(\.count)
        let root = workspace.standardizedFileURL.path
        return modules.map { module in
            guard counts[module.name, default: 0] > 1 else { return module.runConfiguration(named: module.name) }
            let path = module.directory.path
            let folder = path.hasPrefix(root + "/") ? String(path.dropFirst(root.count + 1)) : module.directory.lastPathComponent
            return module.runConfiguration(named: folder)
        }
    }

    func runConfiguration(named name: String) -> RunConfiguration {
        RunConfiguration(name: name + " (Android)", kind: .android,
                         command: RunConfigurations.gradleCommand(in: gradleRoot) + [assembleTask],
                         directory: gradleRoot, file: directory)
    }
}

extension RunConfiguration {
    /// The app this configuration starts on a device: from its last build, else from the build
    /// script. Reads files.
    public var androidApplicationID: String? {
        guard kind == .android, let module = file else { return nil }
        if let built = AndroidPackage.debugPackages(of: module).first { return built.applicationID }
        return ["build.gradle.kts", "build.gradle"].lazy
            .compactMap { try? String(contentsOf: module.appendingPathComponent($0), encoding: .utf8) }.first
            .flatMap(AndroidModule.applicationID)
    }
}

extension AndroidModule {
    static func applicationID(inBuildScript text: String) -> String? {
        for name in [/\bapplicationId\s*[= (]\s*["']([\w.]+)["']/, /\bnamespace\s*[= (]\s*["']([\w.]+)["']/] {
            if let match = text.firstMatch(of: name) { return String(match.1) }
        }
        return nil
    }
}

/// An APK that Gradle built, described by the `output-metadata.json` next to it.
public struct AndroidPackage: Sendable, Equatable {
    public let applicationID: String
    public let variant: String
    /// APK files with the ABI each is limited to; nil means the file runs on every ABI.
    public let files: [(abi: String?, url: URL)]

    public static func == (a: AndroidPackage, b: AndroidPackage) -> Bool {
        a.applicationID == b.applicationID && a.variant == b.variant
            && a.files.map(\.url) == b.files.map(\.url) && a.files.map(\.abi) == b.files.map(\.abi)
    }

    init?(metadata: Data, folder: URL) {
        guard let json = JSONValue.decode(metadata), let id = json["applicationId"]?.stringValue,
              let variant = json["variantName"]?.stringValue else { return nil }
        applicationID = id
        self.variant = variant
        files = (json["elements"]?.arrayValue ?? []).compactMap { element in
            guard let name = element["outputFile"]?.stringValue else { return nil }
            let abi = element["filters"]?.arrayValue?.first { $0["filterType"]?.stringValue == "ABI" }?["value"]?.stringValue
            return (abi, folder.appendingPathComponent(name))
        }
    }

    /// The module's debug packages, one per product flavor, sorted by variant name.
    static func debugPackages(of module: URL) -> [AndroidPackage] {
        let outputs = module.appendingPathComponent("build/outputs/apk", isDirectory: true)
        let files = FileManager.default.enumerator(at: outputs, includingPropertiesForKeys: nil)
        var result: [AndroidPackage] = []
        while let file = files?.nextObject() as? URL {
            guard file.lastPathComponent == "output-metadata.json", let data = try? FileIOGate.read(file),
                  let package = AndroidPackage(metadata: data, folder: file.deletingLastPathComponent()),
                  package.variant.lowercased().hasSuffix("debug") else { continue }
            result.append(package)
        }
        return result.sorted { $0.variant < $1.variant }
    }

    /// The file for a device that supports `abis`, best one first.
    func file(for abis: [String]) -> URL? {
        for abi in abis { if let match = files.first(where: { $0.abi == abi }) { return match.url } }
        return files.first { $0.abi == nil }?.url
    }
}
