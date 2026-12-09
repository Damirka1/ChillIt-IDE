import Foundation

/// Something the Run button can start: a command line in a folder.
public struct RunConfiguration: Sendable, Equatable, Hashable {
    public enum Kind: String, Sendable {
        case swiftPackage, dotnet, gradle, cmake, python, swiftScript, xcodeBuild, xcodeRun
    }

    public let name: String
    public let kind: Kind
    /// Program and arguments; the first element is looked up on PATH.
    public let command: [String]
    public let directory: URL
    /// The script to run, or the active Gradle source used for debugger selection.
    public let file: URL?

    public init(name: String, kind: Kind, command: [String], directory: URL, file: URL? = nil) {
        self.name = name
        self.kind = kind
        self.command = command
        self.directory = directory
        self.file = file
    }

    /// The command as one Windows command line, quoting arguments with spaces.
    public var commandLine: String {
        command.map { $0.contains(" ") || $0.isEmpty ? "\"\($0)\"" : $0 }.joined(separator: " ")
    }

    public var terminalCommandLine: String {
        #if os(Windows)
        commandLine
        #else
        "exec " + command.map { "'" + $0.replacingOccurrences(of: "'", with: "'\\''") + "'" }.joined(separator: " ")
        #endif
    }
}

public enum RunConfigurations {
    /// Configurations for a project folder, plus one for `activeFile` when it is a script.
    /// `swiftExecutables` lets callers pass products already read from `swift package describe`.
    public static func detect(in folder: URL, activeFile: URL? = nil,
                              swiftExecutables: [String]? = nil, dotnetProjects: [String]? = nil) -> [RunConfiguration] {
        let fm = FileManager.default
        func exists(_ name: String) -> Bool { fm.fileExists(atPath: folder.appendingPathComponent(name).path) }
        var result: [RunConfiguration] = []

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
                #if os(Windows)
                let python = ProcessRunner.locate("python") != nil ? "python" : "py"
                #else
                let python = ProcessRunner.locate("python3") != nil ? "python3" : "python"
                #endif
                result.insert(RunConfiguration(name: file.lastPathComponent, kind: .python,
                                               command: [python, "-u", file.path], directory: file.deletingLastPathComponent(),
                                               file: file), at: 0)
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

    static func javaCommand() -> String {
        guard let home = ProcessInfo.processInfo.environment["JAVA_HOME"], !home.isEmpty else { return "java" }
        #if os(Windows)
        return WorkspacePaths.display(URL(fileURLWithPath: home).appendingPathComponent("bin/java.exe"))
        #else
        return URL(fileURLWithPath: home).appendingPathComponent("bin/java").path
        #endif
    }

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
