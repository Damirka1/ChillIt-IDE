import Foundation

/// Something the Run button can start: a command line in a folder.
public struct RunConfiguration: Sendable, Equatable, Hashable {
    public enum Kind: String, Sendable {
        case swiftPackage, dotnet, gradle, cmake, python, swiftScript, xcodeBuild, xcodeRun, npm, node, android, custom
    }

    public let name: String
    public let kind: Kind
    /// Program and arguments; the first element is looked up on PATH.
    public let command: [String]
    public let directory: URL
    /// The script to run, the active Gradle source used for debugger selection, or the Android module's folder.
    public let file: URL?
    /// Optional environment variable overrides for this run configuration.
    public let environment: [String: String]
    /// Identifier of the backing `CustomRunConfiguration`, when `kind == .custom`.
    public let customID: UUID?

    public init(name: String, kind: Kind, command: [String], directory: URL, file: URL? = nil,
                environment: [String: String] = [:], customID: UUID? = nil) {
        self.name = name
        self.kind = kind
        self.command = command
        self.directory = directory
        self.file = file
        self.environment = environment
        self.customID = customID
    }

    /// The command as one Windows command line, quoting arguments with spaces.
    public var commandLine: String {
        Self.windowsCommandLine(command)
    }

    private static func windowsCommandLine(_ arguments: [String]) -> String {
        arguments.map { $0.contains(" ") || $0.isEmpty ? "\"\($0)\"" : $0 }.joined(separator: " ")
    }

    private var terminalCommand: [String] {
        guard kind == .npm, command.first == "npm", let npm = try? Toolchain.npmCommand("npm") else { return command }
        return npm + command.dropFirst()
    }

    public var terminalCommandLine: String {
        #if os(Windows)
        let command = terminalCommand
        let commandLine = Self.windowsCommandLine(command)
        if kind == .npm, let manager = command.first.flatMap({ ProcessRunner.locate($0) }),
           ["cmd", "bat"].contains(manager.pathExtension.lowercased()) {
            let batch = Self.windowsCommandLine([WorkspacePaths.display(manager)] + command.dropFirst())
            if environment.isEmpty { return "cmd.exe /d /s /c \"\(batch)\"" }
        }
        if environment.isEmpty { return commandLine }
        let sets = environment.keys.sorted().map { key -> String in
            let val = environment[key] ?? ""
            return "set \"\(key)=\(val)\""
        }.joined(separator: " && ")
        return "cmd.exe /c \"\(sets) && \(commandLine)\""
        #else
        let quotedCmd = terminalCommand.map { "'" + $0.replacingOccurrences(of: "'", with: "'\\''") + "'" }.joined(separator: " ")
        if environment.isEmpty { return "exec " + quotedCmd }
        let envPairs = environment.keys.sorted().map { key -> String in
            let val = (environment[key] ?? "").replacingOccurrences(of: "'", with: "'\\''")
            return "'\(key)=\(val)'"
        }.joined(separator: " ")
        return "exec env \(envPairs) \(quotedCmd)"
        #endif
    }
}

/// User-defined run configuration stored alongside the project in `.chillit/run-configurations.json`.
public struct CustomRunConfiguration: Codable, Sendable, Equatable, Hashable, Identifiable {
    /// The configuration types of the Run/Debug Configurations dialog.
    public enum Kind: String, Codable, Sendable, CaseIterable {
        case dotnetLaunchProfile, dotnetProject, npm, python, swift, gradle, shell

        public var title: String {
            switch self {
            case .dotnetLaunchProfile: ".NET Launch Settings Profile"
            case .dotnetProject: ".NET Project"
            case .npm: "npm"
            case .python: "Python"
            case .swift: "Swift Package"
            case .gradle: "Gradle (Java / Kotlin)"
            case .shell: "Shell Command"
            }
        }
    }

    public var id: UUID
    public var name: String
    public var kind: Kind
    /// Shell: the program to start.
    public var command: String
    /// Arguments passed to the program.
    public var arguments: [String]
    /// Relative to the project root (empty means the project root), or an absolute path.
    public var workingDirectory: String
    public var environment: [String: String]
    /// .NET: the .csproj; npm: package.json; Python: the script; Swift: the product; Gradle: the task.
    /// Paths are relative to the project root.
    public var target: String
    /// .NET launch profile name, or the npm script.
    public var profile: String
    /// .NET target framework (empty: the project's default).
    public var framework: String
    /// npm, pnpm, yarn or bun (empty: picked from the lock file).
    public var packageManager: String

    public init(id: UUID = UUID(), name: String, kind: Kind = .shell, command: String = "", arguments: [String] = [],
                workingDirectory: String = "", environment: [String: String] = [:], target: String = "",
                profile: String = "", framework: String = "", packageManager: String = "") {
        self.id = id
        self.name = name
        self.kind = kind
        self.command = command
        self.arguments = arguments
        self.workingDirectory = workingDirectory
        self.environment = environment
        self.target = target
        self.profile = profile
        self.framework = framework
        self.packageManager = packageManager
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, kind, command, arguments, workingDirectory, environment, target, profile, framework, packageManager
    }

    /// Files written before configuration types existed are shell commands.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        kind = try c.decodeIfPresent(Kind.self, forKey: .kind) ?? .shell
        command = try c.decodeIfPresent(String.self, forKey: .command) ?? ""
        arguments = try c.decodeIfPresent([String].self, forKey: .arguments) ?? []
        workingDirectory = try c.decodeIfPresent(String.self, forKey: .workingDirectory) ?? ""
        environment = try c.decodeIfPresent([String: String].self, forKey: .environment) ?? [:]
        target = try c.decodeIfPresent(String.self, forKey: .target) ?? ""
        profile = try c.decodeIfPresent(String.self, forKey: .profile) ?? ""
        framework = try c.decodeIfPresent(String.self, forKey: .framework) ?? ""
        packageManager = try c.decodeIfPresent(String.self, forKey: .packageManager) ?? ""
    }

    /// Why this configuration cannot run, or nil when it can.
    public var problem: String? {
        func blank(_ s: String) -> Bool { s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        if blank(name) { return "Enter a name." }
        switch kind {
        case .shell: return blank(command) ? "Enter the command to run." : nil
        case .dotnetProject: return blank(target) ? "Choose a .NET project." : nil
        case .dotnetLaunchProfile:
            if blank(target) { return "Choose a .NET project." }
            return blank(profile) ? "Choose a launch profile." : nil
        case .npm:
            if blank(target) { return "Choose a package.json." }
            return blank(profile) ? "Choose an npm script." : nil
        case .python: return blank(target) ? "Choose a Python script." : nil
        case .swift: return blank(target) ? "Choose a Swift product." : nil
        case .gradle: return blank(target) ? "Enter a Gradle task, for example run." : nil
        }
    }

    private func resolve(_ path: String, in projectRoot: URL) -> URL {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return projectRoot }
        if trimmed.hasPrefix("/") || trimmed.contains(":\\") || trimmed.contains(":/") {
            return URL(fileURLWithPath: trimmed)
        }
        return projectRoot.appendingPathComponent(trimmed)
    }

    /// The package manager for an npm configuration: the chosen one, else the one whose lock file
    /// sits next to package.json, else npm.
    public static func packageManager(for packageFolder: URL) -> String {
        let fm = FileManager.default
        func has(_ name: String) -> Bool { fm.fileExists(atPath: packageFolder.appendingPathComponent(name).path) }
        if has("pnpm-lock.yaml") { return "pnpm" }
        if has("yarn.lock") { return "yarn" }
        if has("bun.lockb") || has("bun.lock") { return "bun" }
        return "npm"
    }

    public func toRunConfiguration(in projectRoot: URL) -> RunConfiguration {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let customDir = workingDirectory.trimmingCharacters(in: .whitespacesAndNewlines)
        let target = self.target.trimmingCharacters(in: .whitespacesAndNewlines)
        func make(_ kind: RunConfiguration.Kind, _ command: [String], _ directory: URL, file: URL? = nil) -> RunConfiguration {
            RunConfiguration(name: trimmedName, kind: kind, command: command,
                             directory: customDir.isEmpty ? directory : resolve(customDir, in: projectRoot),
                             file: file, environment: environment, customID: id)
        }
        // With a custom working directory, paths are passed absolute so they still resolve.
        let targetArgument = customDir.isEmpty ? target : WorkspacePaths.display(resolve(target, in: projectRoot))
        let frameworkArguments = framework.isEmpty ? [] : ["--framework", framework]
        let passThrough = arguments.isEmpty ? [] : ["--"] + arguments
        switch kind {
        case .shell:
            return make(.custom, [command.trimmingCharacters(in: .whitespacesAndNewlines)] + arguments, projectRoot)
        case .dotnetProject:
            return make(.dotnet, ["dotnet", "run", "--project", targetArgument] + frameworkArguments
                        + ["--no-launch-profile"] + passThrough, projectRoot)
        case .dotnetLaunchProfile:
            return make(.dotnet, ["dotnet", "run", "--project", targetArgument, "--launch-profile", profile]
                        + frameworkArguments + passThrough, projectRoot)
        case .npm:
            let packageFolder = resolve(target, in: projectRoot).deletingLastPathComponent()
            let manager = packageManager.isEmpty ? Self.packageManager(for: packageFolder) : packageManager
            return make(.npm, [manager, "run", profile] + passThrough, packageFolder)
        case .python:
            let script = resolve(target, in: projectRoot)
            return make(.python, ["python", targetArgument] + arguments, projectRoot, file: script)
        case .swift:
            return make(.swiftPackage, ["swift", "run", target] + arguments, projectRoot)
        case .gradle:
            #if os(Windows)
            let wrapper = "gradlew.bat"
            #else
            let wrapper = "./gradlew"
            #endif
            let hasWrapper = FileManager.default.fileExists(atPath: projectRoot.appendingPathComponent(
                wrapper.replacingOccurrences(of: "./", with: "")).path)
            return make(.gradle, [hasWrapper ? wrapper : "gradle", target] + arguments, projectRoot)
        }
    }

    /// Splits a shell-like argument string supporting single and double quotes.
    public static func parseArguments(_ raw: String) -> [String] {
        var result: [String] = []
        var current = ""
        var inSingle = false
        var inDouble = false
        var escaped = false
        var hasToken = false

        for ch in raw {
            if escaped {
                current.append(ch)
                escaped = false
                hasToken = true
                continue
            }
            if ch == "\\" && !inSingle {
                escaped = true
                continue
            }
            if ch == "'" && !inDouble {
                inSingle.toggle()
                hasToken = true
                continue
            }
            if ch == "\"" && !inSingle {
                inDouble.toggle()
                hasToken = true
                continue
            }
            if ch.isWhitespace && !inSingle && !inDouble {
                if hasToken {
                    result.append(current)
                    current = ""
                    hasToken = false
                }
                continue
            }
            current.append(ch)
            hasToken = true
        }
        if hasToken { result.append(current) }
        return result
    }

    public static func formatArguments(_ arguments: [String]) -> String {
        arguments.map { arg in
            if arg.isEmpty || arg.contains(where: { $0.isWhitespace || $0 == "\"" }) {
                return "\"" + arg.replacingOccurrences(of: "\"", with: "\\\"") + "\""
            }
            return arg
        }.joined(separator: " ")
    }

    /// Parses `KEY=VALUE` entries separated by newlines or `;`.
    public static func parseEnvironment(_ raw: String) -> [String: String] {
        var env: [String: String] = [:]
        let pieces = raw.components(separatedBy: CharacterSet(charactersIn: "\n;"))
        for piece in pieces {
            let trimmed = piece.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, let eq = trimmed.firstIndex(of: "=") else { continue }
            let key = String(trimmed[..<eq]).trimmingCharacters(in: .whitespaces)
            let value = String(trimmed[trimmed.index(after: eq)...]).trimmingCharacters(in: .whitespaces)
            if !key.isEmpty { env[key] = value }
        }
        return env
    }

    public static func formatEnvironment(_ env: [String: String]) -> String {
        env.keys.sorted().map { "\($0)=\(env[$0] ?? "")" }.joined(separator: "; ")
    }
}

public enum CustomRunConfigurations {
    public static func storeURL(in projectRoot: URL) -> URL {
        projectRoot.appendingPathComponent(".chillit/run-configurations.json")
    }

    public static func load(in projectRoot: URL) -> [CustomRunConfiguration] {
        let url = storeURL(in: projectRoot)
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode([CustomRunConfiguration].self, from: data) else {
            return []
        }
        return decoded.filter { $0.problem == nil }
    }

    public static func save(_ configurations: [CustomRunConfiguration], in projectRoot: URL) throws {
        let url = storeURL(in: projectRoot)
        let dir = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(configurations)
        try FileIOGate.write(data, to: url)
    }

    /// Merges user configurations with auto-detected ones. Custom configurations appear first
    /// and override any auto-detected configuration with the same name.
    public static func merge(custom: [CustomRunConfiguration], detected: [RunConfiguration],
                             in projectRoot: URL) -> [RunConfiguration] {
        let converted = custom.map { $0.toRunConfiguration(in: projectRoot) }
        let customNames = Set(converted.map(\.name))
        return converted + detected.filter { !customNames.contains($0.name) }
    }
}

public enum RunConfigurations {
    /// Configurations for a project folder, plus one for `activeFile` when it is a script.
    /// `swiftExecutables` lets callers pass products already read from `swift package describe`.
    public static func detect(in folder: URL, activeFile: URL? = nil,
                              swiftExecutables: [String]? = nil, dotnetProjects: [String]? = nil,
                              packageManifests: [String]? = nil) -> [RunConfiguration] {
        let fm = FileManager.default
        func exists(_ name: String) -> Bool { fm.fileExists(atPath: folder.appendingPathComponent(name).path) }
        var result: [RunConfiguration] = []

        let manifests = (packageManifests ?? ["package.json"]).sorted()
        for path in manifests {
            let manifest = folder.appendingPathComponent(path)
            guard !manifest.pathComponents.contains("node_modules"), let info = NpmPackage.info(at: manifest) else { continue }
            let directory = manifest.deletingLastPathComponent()
            let manager = CustomRunConfiguration.packageManager(for: directory)
            for script in info.scripts {
                let label = path == "package.json" ? "" : " (\(path))"
                result.append(RunConfiguration(name: "npm run \(script)" + label, kind: .npm,
                                               command: [manager, "run", script], directory: directory))
            }
        }

        if exists("Package.swift") {
            let products = swiftExecutables ?? []
            if products.isEmpty {
                result.append(RunConfiguration(name: "swift run", kind: .swiftPackage, command: ["swift", "run"], directory: folder))
            } else {
                for product in products {
                    result.append(RunConfiguration(name: product, kind: .swiftPackage,
                                                   command: ["swift", "run", product], directory: folder))
                }
            }
            result.append(RunConfiguration(name: "swift build", kind: .swiftPackage, command: ["swift", "build"], directory: folder))
            result.append(RunConfiguration(name: "swift test", kind: .swiftPackage, command: ["swift", "test"], directory: folder))
        }

        let entries = ((try? fm.contentsOfDirectory(atPath: folder.path)) ?? []).sorted()
        let projects = dotnetProjects ?? entries.filter { $0.hasSuffix(".csproj") }
        for project in projects {
            let name = projects.count == 1 ? "dotnet run" : "dotnet run \(project)"
            result.append(RunConfiguration(name: name, kind: .dotnet, command: ["dotnet", "run", "--project", project],
                                           directory: folder))
        }
        let solution = entries.first { $0.hasSuffix(".sln") || $0.hasSuffix(".slnx") }
        if let project = solution ?? projects.first {
            result.append(RunConfiguration(name: "dotnet build \(project)", kind: .dotnet,
                                           command: ["dotnet", "build", project], directory: folder))
        }

        if ["build.gradle", "build.gradle.kts", "settings.gradle", "settings.gradle.kts", "gradlew", "gradlew.bat"]
            .contains(where: exists) {
            let command = gradleCommand(in: folder)
            let source = activeFile.flatMap { file -> URL? in
                switch SourceLanguage(fileName: file.lastPathComponent) {
                case .java, .kotlin: file
                default: nil
                }
            }
            result.append(RunConfiguration(name: "gradle run", kind: .gradle,
                                           command: command + ["run"], directory: folder, file: source))
            result.append(RunConfiguration(name: "gradle build", kind: .gradle, command: command + ["build"], directory: folder))
        }

        if exists("CMakeLists.txt") {
            result.append(RunConfiguration(name: "cmake run", kind: .cmake,
                                           command: ["cmake", "--build", "build"], directory: folder))
            result.append(RunConfiguration(name: "cmake build", kind: .cmake,
                                           command: ["cmake", "-S", ".", "-B", "build"], directory: folder))
        }

        if let file = activeFile {
            switch SourceLanguage(fileName: file.lastPathComponent) {
            case .python:
                let python = Toolchain.python()
                result.insert(RunConfiguration(name: file.lastPathComponent, kind: .python,
                                               command: [python, "-u", file.path], directory: file.deletingLastPathComponent(),
                                               file: file), at: 0)
            case .javascript where ["js", "cjs", "mjs"].contains(file.pathExtension.lowercased()):
                let node = ProcessRunner.locate("node") ?? Toolchain.bundledNode()
                result.insert(RunConfiguration(name: file.lastPathComponent, kind: .node,
                                               command: [node.map(WorkspacePaths.display) ?? "node", WorkspacePaths.display(file)],
                                               directory: file.deletingLastPathComponent(), file: file), at: 0)
            case .swift where !exists("Package.swift"):
                result.insert(RunConfiguration(name: file.lastPathComponent, kind: .swiftScript,
                                               command: ["swift", file.path], directory: file.deletingLastPathComponent(),
                                               file: file), at: 0)
            default:
                break
            }
        }
        return result
    }

    /// Puts Android apps among the detected configurations. When the folder is the Android project
    /// itself they come first and replace `gradle run`, which such a project does not have.
    public static func merge(android: [RunConfiguration], detected: [RunConfiguration], in folder: URL) -> [RunConfiguration] {
        let root = folder.standardizedFileURL.path
        guard android.contains(where: { $0.directory.standardizedFileURL.path == root }) else { return detected + android }
        return android + detected.filter { !($0.kind == .gradle && $0.command.last == "run") }
    }

    static func javaCommand() -> String { Toolchain.javaCommand() }

    /// Launch the wrapper directly when possible. On Windows, Java can invoke the wrapper without cmd.exe.
    static func gradleCommand(in folder: URL) -> [String] {
        let wrapper = WorkspacePaths.display(folder.appendingPathComponent("gradlew"))
        #if !os(Windows)
        if FileManager.default.isExecutableFile(atPath: wrapper) { return [wrapper] }
        #endif
        let jar = WorkspacePaths.display(folder.appendingPathComponent("gradle/wrapper/gradle-wrapper.jar"))
        if FileManager.default.fileExists(atPath: jar) {
            return [javaCommand(), "-classpath", jar, "org.gradle.wrapper.GradleWrapperMain"]
        }
        #if os(Windows)
        if let executable = ProcessRunner.locate("gradle"), executable.pathExtension.lowercased() == "bat" {
            let lib = executable.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("lib")
            let installed = (try? FileManager.default.contentsOfDirectory(at: lib, includingPropertiesForKeys: nil)) ?? []
            let jars = installed.filter { $0.pathExtension == "jar" }
            if let launcher = jars.first(where: { $0.lastPathComponent.hasPrefix("gradle-gradle-cli-main-") }) {
                return [javaCommand(), "-jar", WorkspacePaths.display(launcher)]
            }
            if let launcher = jars.first(where: { $0.lastPathComponent.hasPrefix("gradle-launcher-") }) {
                return [javaCommand(), "-classpath", WorkspacePaths.display(launcher), "org.gradle.launcher.GradleMain"]
            }
        }
        #endif
        let batch = WorkspacePaths.display(folder.appendingPathComponent("gradlew.bat"))
        if FileManager.default.fileExists(atPath: batch) { return [batch] }
        return ["gradle"]
    }

    /// Executable product names of a Swift package (runs `swift package describe`; slow, call off the main thread).
    public static func swiftExecutables(in folder: URL) -> [String] {
        guard let output = try? ProcessRunner.run("swift", ["package", "describe", "--type", "json"], in: folder),
              output.succeeded,
              let start = output.stdout.firstIndex(of: UInt8(ascii: "{")),
              let json = JSONValue.decode(output.stdout[start...]) else { return [] }
        return (json["products"]?.arrayValue ?? []).compactMap { product in
            guard product["type"]?["executable"] != nil else { return nil }
            return product["name"]?.stringValue
        }
    }
}
