import Foundation
import Synchronization

/// SDK locations chosen in Settings, one per project type. An empty value means "use PATH".
public struct SDKSettings: Codable, Equatable, Sendable {
    /// Python interpreter file (or a folder that contains it).
    public var python: String
    /// The `dotnet` executable or the .NET SDK folder.
    public var dotnet: String
    /// JDK home (the folder that contains `bin/java`).
    public var jdk: String
    /// The `cmake` executable or its folder.
    public var cmake: String
    /// Swift or LLVM toolchain folder with swift, lldb-dap and sourcekit-lsp.
    public var swift: String
    /// The Android SDK folder (the one with platform-tools).
    public var android: String

    public init(python: String = "", dotnet: String = "", jdk: String = "", cmake: String = "", swift: String = "",
                android: String = "") {
        self.python = python
        self.dotnet = dotnet
        self.jdk = jdk
        self.cmake = cmake
        self.swift = swift
        self.android = android
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func value(_ key: CodingKeys) -> String {
            ((try? c.decodeIfPresent(String.self, forKey: key)) ?? nil)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        }
        self.init(python: value(.python), dotnet: value(.dotnet), jdk: value(.jdk), cmake: value(.cmake), swift: value(.swift),
                  android: value(.android))
    }

    public static func load(from data: Data?) -> SDKSettings {
        guard let data, let settings = try? JSONDecoder().decode(SDKSettings.self, from: data) else { return SDKSettings() }
        return settings
    }

    public func encoded() -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return (try? encoder.encode(self)) ?? Data()
    }
}

/// Where tools come from: SDKs the user configured, the tools bundled with the IDE, then PATH.
public enum Toolchain {
    private static let configured = Mutex(SDKSettings())
    /// PATH from the user's login shell; apps started from Finder get only a minimal one.
    private static let shellPath = Mutex<String?>(nil)

    public static var sdks: SDKSettings { configured.withLock { $0 } }

    public static func configure(_ settings: SDKSettings) {
        configured.withLock { $0 = settings }
    }

    // MARK: SDKs

    /// The environment for every process the IDE starts: configured SDK folders first on PATH,
    /// plus JAVA_HOME and DOTNET_ROOT when those SDKs are set.
    public static func environment(base: [String: String] = ProcessInfo.processInfo.environment) -> [String: String] {
        var env = environment(base: base, sdks: sdks, shellPath: shellPath.withLock { $0 })
        if let node = bundledNode() {
            let key = env.keys.first { $0.caseInsensitiveCompare("PATH") == .orderedSame } ?? "PATH"
            env[key] = mergePath(primary: env[key] ?? "", fallback: WorkspacePaths.display(node.deletingLastPathComponent()))
        }
        return env
    }

    /// The environment without the configured SDKs: what auto-detection sees.
    public static func detectionEnvironment() -> [String: String] {
        environment(base: ProcessInfo.processInfo.environment, sdks: SDKSettings(), shellPath: shellPath.withLock { $0 })
    }

    static func environment(base: [String: String], sdks: SDKSettings, shellPath: String? = nil) -> [String: String] {
        var env = base
        // Set when the IDE itself was started with `swift run`: swiftly takes a `swift` that inherits it for a loop.
        env["SWIFTLY_PROXY_IN_PROGRESS"] = nil
        if let shellPath, !shellPath.isEmpty {
            let key = env.keys.first { $0.caseInsensitiveCompare("PATH") == .orderedSame } ?? "PATH"
            env[key] = mergePath(primary: shellPath, fallback: env[key] ?? "")
        }
        let folders = binFolders(sdks)
        if !folders.isEmpty {
            let key = env.keys.first { $0.caseInsensitiveCompare("PATH") == .orderedSame } ?? "PATH"
            let existing = env[key].map { [$0] } ?? []
            env[key] = (folders.map(WorkspacePaths.display) + existing).joined(separator: pathSeparator)
        }
        if let home = jdkHome(sdks) { env["JAVA_HOME"] = WorkspacePaths.display(home) }
        if let dotnet = existingPath(sdks.dotnet) {
            env["DOTNET_ROOT"] = WorkspacePaths.display(isDirectory(dotnet) ? dotnet : dotnet.deletingLastPathComponent())
        }
        return env
    }

    /// The entries of `primary`, then those of `fallback` that it lacks.
    static func mergePath(primary: String, fallback: String) -> String {
        var seen: Set<String> = []
        let entries = (primary.split(separator: Character(pathSeparator)) + fallback.split(separator: Character(pathSeparator)))
            .map(String.init).filter { !$0.isEmpty && seen.insert($0).inserted }
        return entries.joined(separator: pathSeparator)
    }

    /// Reads PATH from the user's login shell in the background, as a terminal would see it.
    /// Processes started before it finishes use the inherited PATH.
    public static func loadLoginShellPath() {
        #if os(macOS)
        DispatchQueue.global(qos: .utility).async {
            let shell = ProcessInfo.processInfo.environment["SHELL"].flatMap { $0.isEmpty ? nil : $0 } ?? "/bin/zsh"
            let process = Process()
            process.executableURL = URL(fileURLWithPath: shell)
            process.arguments = ["-ilc", "printf '\\n__CHILLIT_PATH__%s__CHILLIT_END__' \"$PATH\""]
            process.environment = ProcessInfo.processInfo.environment
            guard let pipes = try? FileIOGate.launch(process, input: false, captureError: false) else { return }
            // A slow or interactive shell profile must not hold the IDE up.
            let timeout = DispatchWorkItem { if process.isRunning { process.terminate() } }
            DispatchQueue.global().asyncAfter(deadline: .now() + 5, execute: timeout)
            let output = String(decoding: pipes.output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            process.waitUntilExit()
            timeout.cancel()
            if let path = parseShellPath(output) { shellPath.withLock { $0 = path } }
        }
        #endif
    }

    static func parseShellPath(_ output: String) -> String? {
        guard let start = output.range(of: "__CHILLIT_PATH__", options: .backwards),
              let end = output.range(of: "__CHILLIT_END__", range: start.upperBound..<output.endIndex) else { return nil }
        let path = String(output[start.upperBound..<end.lowerBound])
        return path.isEmpty ? nil : path
    }

    /// Folders holding the configured SDK executables, in priority order.
    static func binFolders(_ sdks: SDKSettings) -> [URL] {
        var result: [URL] = []
        func add(_ url: URL?) {
            guard let url, !result.contains(url) else { return }
            result.append(url)
        }
        if let python = existingPath(sdks.python) { add(isDirectory(python) ? python : python.deletingLastPathComponent()) }
        if let dotnet = existingPath(sdks.dotnet) { add(isDirectory(dotnet) ? dotnet : dotnet.deletingLastPathComponent()) }
        if let home = jdkHome(sdks) { add(home.appendingPathComponent("bin", isDirectory: true)) }
        if let cmake = existingPath(sdks.cmake) {
            add(isDirectory(cmake) ? firstExisting(cmake, ["bin"]) : cmake.deletingLastPathComponent())
        }
        if let swift = existingPath(sdks.swift), isDirectory(swift) { add(firstExisting(swift, ["usr/bin", "bin"])) }
        return result
    }

    /// An exact executable for `name` chosen in Settings; nil means look it up on PATH.
    static func override(for name: String, sdks: SDKSettings) -> URL? {
        switch name.lowercased() {
        case "python", "python3", "py", "python.exe":
            guard let python = existingPath(sdks.python) else { return nil }
            if !isDirectory(python) { return python }
            return executable(in: python, names: ["python3", "python"])
        default:
            return nil
        }
    }

    static func override(for name: String) -> URL? { override(for: name, sdks: sdks) }

    /// The Python interpreter to run scripts with: the configured one, else the first one on PATH.
    public static func python() -> String {
        if let configured = override(for: "python") { return WorkspacePaths.display(configured) }
        #if os(Windows)
        return ProcessRunner.locate("python") != nil ? "python" : "py"
        #else
        return ProcessRunner.locate("python3") != nil ? "python3" : "python"
        #endif
    }

    /// The interpreter of the project's virtual environment, or the usual one.
    static func python(for project: URL) -> String {
        #if os(Windows)
        let candidates = [".venv/Scripts/python.exe", "venv/Scripts/python.exe"]
        #else
        let candidates = [".venv/bin/python", "venv/bin/python"]
        #endif
        return candidates.map { WorkspacePaths.display(project.appendingPathComponent($0)) }
            .first(where: FileManager.default.isExecutableFile(atPath:)) ?? python()
    }

    /// The JDK's `java` used to run Gradle tooling and the debug relay.
    public static func javaCommand() -> String {
        let env = environment()
        guard let home = env["JAVA_HOME"], !home.isEmpty else { return "java" }
        return WorkspacePaths.display(URL(fileURLWithPath: home).appendingPathComponent("bin/java" + exeSuffix))
    }

    private static func jdkHome(_ sdks: SDKSettings) -> URL? {
        guard let home = existingPath(sdks.jdk), isDirectory(home) else { return nil }
        // Accept a macOS JDK bundle folder as well as its Contents/Home.
        let bundled = home.appendingPathComponent("Contents/Home", isDirectory: true)
        return FileManager.default.fileExists(atPath: bundled.appendingPathComponent("bin").path) ? bundled : home
    }

    // MARK: Bundled tools

    /// The `Tools/<platform>` folder name this build looks for.
    public static var platformID: String {
        #if os(macOS)
        let os = "macos"
        #elseif os(Windows)
        let os = "windows"
        #else
        let os = "linux"
        #endif
        #if arch(arm64)
        return os + "-arm64"
        #else
        return os + "-x64"
        #endif
    }

    /// The marker file the fetch script writes when a bundle is complete.
    public static let manifestName = "tools.json"

    /// The folder with bundled language servers and debug adapters, or nil when none is installed.
    public static let bundledRoot: URL? = {
        let env = ProcessInfo.processInfo.environment
        var candidates: [URL] = []
        if let custom = env["CHILLIT_TOOLS"], !custom.isEmpty { candidates.append(URL(fileURLWithPath: custom, isDirectory: true)) }
        if let executable = Bundle.main.executableURL?.resolvingSymlinksInPath() {
            candidates += searchLocations(executableFolder: executable.deletingLastPathComponent())
        }
        return candidates.first { FileManager.default.fileExists(atPath: $0.appendingPathComponent(manifestName).path) }
    }()

    /// Next to the executable, inside an app bundle's Resources, or in `Tools/<platform>` of a
    /// source checkout above it (for `swift run`).
    static func searchLocations(executableFolder: URL) -> [URL] {
        var result = [
            executableFolder.appendingPathComponent("ChillItTools", isDirectory: true),
            executableFolder.deletingLastPathComponent().appendingPathComponent("Resources/ChillItTools", isDirectory: true)
        ]
        var folder = executableFolder
        for _ in 0..<8 {
            result.append(folder.appendingPathComponent("Tools/" + platformID, isDirectory: true))
            let parent = folder.deletingLastPathComponent()
            if parent.path == folder.path { break }
            folder = parent
        }
        return result
    }

    /// A bundled file, or nil when it is missing.
    public static func bundled(_ relativePath: String, in root: URL? = bundledRoot) -> URL? {
        guard let root else { return nil }
        let url = root.appendingPathComponent(relativePath)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// A bundled JRE that runs JVM-based tools, else the configured JDK. JDT LS needs Java 25;
    /// the Kotlin tools need an older runtime (`jre-kotlin`) because their compiler rejects Java 25.
    static func toolJava(_ folder: String = "jre", in root: URL? = bundledRoot) -> String? {
        if let java = bundled(folder + "/bin/java" + exeSuffix, in: root) { return WorkspacePaths.display(java) }
        if let home = jdkHome(sdks) {
            let java = home.appendingPathComponent("bin/java" + exeSuffix)
            if FileManager.default.fileExists(atPath: java.path) { return WorkspacePaths.display(java) }
        }
        return ProcessRunner.locate("java").map(WorkspacePaths.display)
    }

    public static func pyrightCommand(in root: URL? = bundledRoot) -> [String]? {
        #if os(Windows)
        let node = bundled("node/node.exe", in: root)
        #else
        let node = bundled("node/bin/node", in: root)
        #endif
        guard let node, let server = bundled("pyright/langserver.index.js", in: root) else { return nil }
        return [WorkspacePaths.display(node), WorkspacePaths.display(server), "--stdio"]
    }

    /// The bundled Node.js, which runs Pyright, the web language servers and js-debug.
    public static func bundledNode(in root: URL? = bundledRoot) -> URL? {
        #if os(Windows)
        bundled("node/node.exe", in: root)
        #else
        bundled("node/bin/node", in: root)
        #endif
    }

    /// `node <script> --stdio` for a server installed in the bundle's `web/node_modules`.
    static func webServerCommand(_ script: String, in root: URL? = bundledRoot) -> [String]? {
        guard let node = bundledNode(in: root), let server = bundled("web/node_modules/" + script, in: root) else { return nil }
        return [WorkspacePaths.display(node), WorkspacePaths.display(server), "--stdio"]
    }

    public static func typescriptServerCommand(in root: URL? = bundledRoot) -> [String]? {
        webServerCommand("typescript-language-server/lib/cli.mjs", in: root)
    }

    public static func htmlServerCommand(in root: URL? = bundledRoot) -> [String]? {
        webServerCommand("vscode-langservers-extracted/bin/vscode-html-language-server", in: root)
    }

    public static func cssServerCommand(in root: URL? = bundledRoot) -> [String]? {
        webServerCommand("vscode-langservers-extracted/bin/vscode-css-language-server", in: root)
    }

    public static func tailwindServerCommand(in root: URL? = bundledRoot) -> [String]? {
        webServerCommand("@tailwindcss/language-server/bin/tailwindcss-language-server", in: root)
    }

    static func npmCommand(_ tool: String) throws -> [String] {
        let cli = "node_modules/npm/bin/" + tool + "-cli.js"
        if let installed = ProcessRunner.locate(tool) {
            #if os(Windows)
            let script = installed.deletingLastPathComponent().appendingPathComponent(cli)
            if let node = ProcessRunner.locate("node"), FileManager.default.fileExists(atPath: script.path) {
                return [WorkspacePaths.display(node), WorkspacePaths.display(script)]
            }
            #else
            return [WorkspacePaths.display(installed)]
            #endif
        }
        #if os(Windows)
        let path = "node/" + cli
        #else
        let path = "node/lib/" + cli
        #endif
        guard let node = Toolchain.bundledNode(), let script = Toolchain.bundled(path) else {
            throw ProcessRunner.Failure.toolNotFound(tool)
        }
        return [WorkspacePaths.display(node), WorkspacePaths.display(script)]
    }

    /// vscode-js-debug's DAP server script (run with Node and a port).
    public static var jsDebugServer: URL? { bundled("js-debug/src/dapDebugServer.js") }

    public static func clangdCommand(in root: URL? = bundledRoot) -> [String]? {
        bundled("clangd/bin/clangd" + exeSuffix, in: root).map { [WorkspacePaths.display($0)] }
    }

    /// csharp-ls runs on the configured .NET; roll-forward lets a newer runtime host it.
    public static func csharpCommand(in root: URL? = bundledRoot) -> [String]? {
        guard let tools = bundled("csharp-ls/tools", in: root),
              let dotnet = ProcessRunner.locate("dotnet") else { return nil }
        let frameworks = (try? FileManager.default.contentsOfDirectory(atPath: tools.path)) ?? []
        guard let dll = frameworks.sorted().reversed().lazy
            .map({ tools.appendingPathComponent($0).appendingPathComponent("any/CSharpLanguageServer.dll") })
            .first(where: { FileManager.default.fileExists(atPath: $0.path) }) else { return nil }
        return [WorkspacePaths.display(dotnet), "exec", "--roll-forward", "Major", WorkspacePaths.display(dll),
                "--features", "metadata-uris"]
    }

    public static func kotlinServerCommand(in root: URL? = bundledRoot) -> [String]? {
        jvmCommand(library: "kotlin-language-server/lib", main: "org.javacs.kt.MainKt", in: root)
    }

    public static func kotlinDebugCommand(in root: URL? = bundledRoot) -> [String]? {
        jvmCommand(library: "kotlin-debug-adapter/lib", main: "org.javacs.ktda.KDAMainKt", in: root)
    }

    private static func jvmCommand(library: String, main: String, in root: URL?) -> [String]? {
        guard let lib = bundled(library, in: root), let java = toolJava("jre-kotlin", in: root) else { return nil }
        return [java, "-Xss2m", "-classpath", WorkspacePaths.display(lib) + (pathSeparator == ";" ? "\\*" : "/*"), main]
    }

    /// Eclipse JDT LS started directly with the bundled JRE. Its shared OSGi configuration stays
    /// read-only inside the bundle; each workspace keeps its own data and configuration in the caches.
    public static func jdtlsCommand(data: URL, in root: URL? = bundledRoot) -> [String]? {
        guard let home = bundled("jdtls", in: root), let java = toolJava(in: root) else { return nil }
        let plugins = home.appendingPathComponent("plugins", isDirectory: true)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: plugins.path)) ?? []
        guard let launcher = names.filter({ $0.hasPrefix("org.eclipse.equinox.launcher_") && $0.hasSuffix(".jar") }).sorted().last else {
            return nil
        }
        #if os(macOS)
        let configs = platformID.hasSuffix("arm64") ? ["config_mac_arm", "config_mac"] : ["config_mac"]
        #elseif os(Windows)
        let configs = ["config_win"]
        #else
        let configs = platformID.hasSuffix("arm64") ? ["config_linux_arm", "config_linux"] : ["config_linux"]
        #endif
        guard let shared = configs.map({ home.appendingPathComponent($0, isDirectory: true) })
            .first(where: { FileManager.default.fileExists(atPath: $0.path) }) else { return nil }
        return [java,
                "-Declipse.application=org.eclipse.jdt.ls.core.id1",
                "-Dosgi.bundles.defaultStartLevel=4",
                "-Declipse.product=org.eclipse.jdt.ls.core.product",
                "-Dosgi.checkConfiguration=true",
                "-Dosgi.sharedConfiguration.area=" + WorkspacePaths.display(shared),
                "-Dosgi.sharedConfiguration.area.readOnly=true",
                "-Dosgi.configuration.cascaded=true",
                "-Xms256m", "-Xmx2G",
                "--add-modules=ALL-SYSTEM",
                "--add-opens", "java.base/java.util=ALL-UNNAMED",
                "--add-opens", "java.base/java.lang=ALL-UNNAMED",
                "-jar", WorkspacePaths.display(plugins.appendingPathComponent(launcher)),
                "-configuration", WorkspacePaths.display(data.appendingPathComponent("config", isDirectory: true)),
                "-data", WorkspacePaths.display(data.appendingPathComponent("workspace", isDirectory: true))]
    }

    public static var javaDebugPlugin: URL? { bundled("java-debug/com.microsoft.java.debug.plugin.jar") }

    /// The debugpy adapter folder; `python <folder>` starts the adapter without installing debugpy.
    public static var debugpyAdapter: URL? { bundled("debugpy/debugpy/adapter") }

    public static var netcoredbg: URL? { bundled("netcoredbg/netcoredbg" + exeSuffix) }

    /// A per-workspace folder for a tool's caches, stable across launches.
    public static func workspaceData(tool: String, root: URL) -> URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let key = WorkspacePaths.display(root.standardizedFileURL).lowercased()
        let name = root.lastPathComponent.filter { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
        return caches.appendingPathComponent("ChillItIDE/\(tool)/\(name)-\(stableHash(key))", isDirectory: true)
    }

    /// FNV-1a: `Hasher` is seeded per launch, so it cannot name folders.
    static func stableHash(_ text: String) -> String {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01b3
        }
        return String(hash, radix: 16)
    }

    // MARK: Helpers

    #if os(Windows)
    static let exeSuffix = ".exe"
    static let pathSeparator = ";"
    #else
    static let exeSuffix = ""
    static let pathSeparator = ":"
    #endif

    private static func existingPath(_ text: String) -> URL? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let expanded = trimmed.hasPrefix("~/")
            ? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(String(trimmed.dropFirst(2))).path
            : trimmed
        return FileManager.default.fileExists(atPath: expanded) ? URL(fileURLWithPath: expanded) : nil
    }

    private static func isDirectory(_ url: URL) -> Bool {
        var directory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &directory) && directory.boolValue
    }

    private static func firstExisting(_ base: URL, _ children: [String]) -> URL {
        children.map { base.appendingPathComponent($0, isDirectory: true) }
            .first { isDirectory($0) } ?? base
    }

    private static func executable(in folder: URL, names: [String]) -> URL? {
        let folders = [folder, folder.appendingPathComponent("bin"), folder.appendingPathComponent("Scripts")]
        for base in folders {
            for name in names {
                let url = base.appendingPathComponent(name + exeSuffix)
                if FileManager.default.fileExists(atPath: url.path) { return url }
            }
        }
        return nil
    }
}
