import Foundation

public enum DebugPreparation {
    public struct Failure: LocalizedError, Sendable {
        public let message: String
        public init(_ message: String) { self.message = message }
        public var errorDescription: String? { message }
    }

    public static func supports(_ config: RunConfiguration) -> Bool {
        switch config.kind {
        case .npm: config.command.count >= 3
        case .node, .python: config.file != nil
        case .swiftPackage: config.command.count > 2 && config.command[1] == "run"
        case .dotnet: config.command.count > 3 && config.command[1] == "run"
        case .cmake: config.command.dropFirst().first == "--build"
        case .gradle: config.command.last == "run"
        case .xcodeRun:
            #if os(macOS)
            true
            #else
            false
            #endif
        case .android: config.file != nil
        case .swiftScript, .xcodeBuild, .custom: false
        }
    }

    /// Test tools whose tests run under the debugger.
    public static func supports(_ target: TestTarget) -> Bool { target.kind == .pytest }

    /// The tests that `filter` matches, run under the debugger: a name as the test tool filters by it, or the full id of one test.
    public static func prepareTest(_ filter: String, in target: TestTarget) throws -> DebugLaunch {
        guard supports(target) else { throw Failure(L("Only pytest tests can be debugged so far.")) }
        let selection = filter.contains("::") || filter.hasSuffix(".py") ? ["--", filter] : ["-k", filter]
        return DebugLaunch(pythonModule: "pytest", arguments: selection, directory: target.directory,
                           interpreter: Toolchain.python(for: target.directory))
    }

    /// Builds or resolves the debuggee. Call from a background thread. `onStart` gets every program the preparation
    /// starts, to end it from another thread.
    public static func prepare(_ config: RunConfiguration, onStart: ((Process) -> Void)? = nil) throws -> DebugLaunch {
        guard supports(config) else { throw Failure(L("Select a runnable configuration to debug.")) }
        let root = config.directory
        switch config.kind {
        case .node, .npm:
            let executable = config.command[0]
            if let file = config.file {
                return DebugLaunch(adapter: .node, program: file, directory: root, environment: config.environment)
            }
            let command: [String]
            if executable == "npm" {
                command = try Toolchain.npmCommand("npm")
            } else if let runtime = ProcessRunner.locate(executable) {
                command = [WorkspacePaths.display(runtime)]
            } else {
                throw ProcessRunner.Failure.toolNotFound(executable)
            }
            return DebugLaunch(adapter: .node, program: URL(fileURLWithPath: command[0]),
                               arguments: Array(command.dropFirst()) + config.command.dropFirst(),
                               directory: root, environment: config.environment, runtimeLaunch: true)
        case .python:
            guard let file = config.file else { throw Failure(L("Select a Python script to debug.")) }
            return DebugLaunch(adapter: .debugpy, program: file, directory: root)
        case .swiftPackage:
            let product = config.command[2]
            try command("swift", ["build", "--product", product], in: root, onStart: onStart)
            let output = try command("swift", ["build", "--show-bin-path"], in: root)
            var executable = URL(fileURLWithPath: output.stdoutText.trimmingCharacters(in: .whitespacesAndNewlines))
                .appendingPathComponent(product)
            #if os(Windows)
            executable.appendPathExtension("exe")
            #endif
            return DebugLaunch(adapter: .lldb, program: try existing(executable), directory: root)
        case .cmake:
            return DebugLaunch(adapter: .lldb, program: try cmakeExecutable(in: root, onStart: onStart), directory: root)
        case .dotnet:
            return try dotnetLaunch(config, in: root, onStart: onStart)
        case .gradle:
            let kotlin = config.file.map { SourceLanguage(fileName: $0.lastPathComponent) == .kotlin }
                ?? FileManager.default.fileExists(atPath: root.appendingPathComponent("src/main/kotlin").path)
            return DebugLaunch(adapter: kotlin ? .kotlin : .java, program: root, directory: root)
        case .xcodeRun:
            #if os(macOS)
            return DebugLaunch(adapter: .lldb, program: try XcodeProject.executable(for: config), directory: root)
            #else
            throw Failure(L("Xcode run configurations require macOS."))
            #endif
        case .android: return DebugLaunch(android: config, deviceID: nil, hidesEmulator: false)
        case .swiftScript, .xcodeBuild, .custom:
            throw Failure(L("Select a runnable configuration to debug."))
        }
    }

    @discardableResult
    static func command(_ tool: String, _ args: [String], in directory: URL, onStart: ((Process) -> Void)? = nil) throws -> ProcessRunner.Output {
        let result = try ProcessRunner.run(tool, args, in: directory, onStart: onStart)
        guard result.succeeded else {
            let output = result.stdoutText + "\n" + result.stderrText
            throw Failure("\(tool) \(args.first ?? "") failed (\(result.status)).\n" + output.suffix(6_000))
        }
        return result
    }

    public static func cmakeExecutable(in root: URL, onStart: ((Process) -> Void)? = nil) throws -> URL {
        let build = root.appendingPathComponent("build", isDirectory: true)
        let api = build.appendingPathComponent(".cmake/api/v1", isDirectory: true)
        let query = api.appendingPathComponent("query", isDirectory: true)
        try FileManager.default.createDirectory(at: query, withIntermediateDirectories: true)
        try FileIOGate.write(Data(), to: query.appendingPathComponent("codemodel-v2"))
        try command("cmake", ["-S", WorkspacePaths.display(root), "-B", WorkspacePaths.display(build), "-DCMAKE_BUILD_TYPE=Debug"], in: root, onStart: onStart)
        try command("cmake", ["--build", WorkspacePaths.display(build), "--config", "Debug"], in: root, onStart: onStart)
        return try cmakeArtifact(in: build, preferredName: root.lastPathComponent)
    }

    static func cmakeArtifact(in build: URL, preferredName: String) throws -> URL {
        let reply = build.appendingPathComponent(".cmake/api/v1/reply", isDirectory: true)
        let indexes = try FileManager.default.contentsOfDirectory(at: reply, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix("index-") && $0.pathExtension == "json" }
        guard let index = indexes.max(by: { $0.lastPathComponent < $1.lastPathComponent }),
              let codemodel = try json(index)?["reply"]?["codemodel-v2"]?["jsonFile"]?.stringValue,
              let configurations = try json(reply.appendingPathComponent(codemodel))?["configurations"]?.arrayValue,
              let configuration = configurations.first(where: { $0["name"]?.stringValue == "Debug" }) ?? configurations.first
        else { throw Failure(L("Could not read the CMake codemodel for build/.")) }

        let executables: [(name: String, url: URL)] = try (configuration["targets"]?.arrayValue ?? []).compactMap { item in
            guard let filename = item["jsonFile"]?.stringValue,
                  let target = try json(reply.appendingPathComponent(filename)),
                  target["type"]?.stringValue == "EXECUTABLE",
                  let name = target["name"]?.stringValue,
                  let artifact = target["artifacts"]?.arrayValue?.first?["path"]?.stringValue else { return nil }
            let url = URL(fileURLWithPath: artifact, relativeTo: build).standardizedFileURL
            return FileManager.default.fileExists(atPath: url.path) ? (name, url) : nil
        }
        let target = executables.first { $0.name.caseInsensitiveCompare(preferredName) == .orderedSame }
            ?? executables.min { $0.name < $1.name }
        guard let target else { throw Failure(L("The CMake project did not build an executable target.")) }
        return target.url
    }

    /// Matches `dotnet run`: the program runs from the project folder with the launch profile's
    /// environment, URLs and arguments. Without them an ASP.NET app starts as Production with the
    /// solution folder as content root, misses appsettings.Development.json and often exits at once.
    static func dotnetLaunch(_ config: RunConfiguration, in root: URL, onStart: ((Process) -> Void)? = nil) throws -> DebugLaunch {
        let projectPath = config.command[3]
        let project = URL(fileURLWithPath: projectPath, relativeTo: root).standardizedFileURL
        let profileName = config.command.firstIndex(of: "--launch-profile")
            .flatMap { config.command.indices.contains($0 + 1) ? config.command[$0 + 1] : nil }
        let noProfile = config.command.contains("--no-launch-profile")
        let profiles = noProfile ? [] : DotnetLaunchSettings.profiles(forProject: project)
        let profile = profileName.flatMap { name in profiles.first { $0.name == name } }
            ?? profiles.first { $0.runsWithDotnetRun }
        var environment = profile?.effectiveEnvironment ?? [:]
        environment.merge(config.environment) { _, override in override }
        // `dotnet run -- a b` passes everything after `--` to the program.
        let extra = config.command.firstIndex(of: "--").map { Array(config.command[($0 + 1)...]) } ?? []
        return DebugLaunch(adapter: .netcoredbg, program: try dotnetExecutable(projectPath, in: root, onStart: onStart),
                           arguments: (profile?.arguments ?? []) + extra,
                           directory: project.deletingLastPathComponent(), environment: environment)
    }

    private static func dotnetExecutable(_ project: String, in root: URL, onStart: ((Process) -> Void)?) throws -> URL {
        func properties(_ framework: String?) throws -> JSONValue {
            var args = ["msbuild", project, "-nologo", "-property:Configuration=Debug",
                        "-getProperty:TargetPath,TargetFramework,TargetFrameworks,OutputType"]
            if let framework { args.append("-property:TargetFramework=" + framework) }
            let out = try command("dotnet", args, in: root, onStart: onStart).stdout
            guard let start = out.firstIndex(of: UInt8(ascii: "{")),
                  let props = JSONValue.decode(out[start...])?["Properties"] else {
                throw Failure(L("MSBuild did not report the assembly path for \(project)."))
            }
            return props
        }
        var values = try properties(nil)
        var framework = values["TargetFramework"]?.stringValue
        if framework?.isEmpty != false,
           let first = values["TargetFrameworks"]?.stringValue?.split(separator: ";").first.map(String.init) {
            framework = first
            values = try properties(first)
        }
        let output = values["OutputType"]?.stringValue?.lowercased()
        guard output == "exe" || output == "winexe", let path = values["TargetPath"]?.stringValue, !path.isEmpty else {
            throw Failure(L("\(project) does not produce a launchable .NET assembly."))
        }
        let parameters = ["build", project, "-c", "Debug"]
        try command("dotnet", parameters + (framework.flatMap { $0.isEmpty ? nil : ["-f", $0] } ?? []), in: root, onStart: onStart)
        return try existing(URL(fileURLWithPath: path, relativeTo: root).standardizedFileURL)
    }

    private static func json(_ url: URL) throws -> JSONValue? { JSONValue.decode(try FileIOGate.read(url)) }

    private static func existing(_ program: URL) throws -> URL {
        guard FileManager.default.fileExists(atPath: program.path) else {
            throw Failure(L("The built program was not found at \(WorkspacePaths.display(program))."))
        }
        return program
    }
}
