import Foundation

/// Something the Run button can start: a command line in a folder.
public struct RunConfiguration: Sendable, Equatable, Hashable {
    public enum Kind: String, Sendable {
        case swiftPackage, dotnet, gradle, cmake, python, swiftScript
    }

    public let name: String
    public let kind: Kind
    /// Program and arguments; the first element is looked up on PATH.
    public let command: [String]
    public let directory: URL
    /// The source file a single-file configuration runs (Python scripts).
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
}

public enum RunConfigurations {
    /// Configurations for a project folder, plus one for `activeFile` when it is a script.
    /// `swiftExecutables` lets callers pass products already read from `swift package describe`.
    public static func detect(in folder: URL, activeFile: URL? = nil,
                              swiftExecutables: [String]? = nil) -> [RunConfiguration] {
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

        let entries = (try? fm.contentsOfDirectory(atPath: folder.path)) ?? []
        if let project = entries.first(where: { $0.hasSuffix(".sln") || $0.hasSuffix(".slnx") || $0.hasSuffix(".csproj") }) {
            if project.hasSuffix(".csproj") {
                result.append(RunConfiguration(name: "dotnet run", kind: .dotnet, command: ["dotnet", "run"], directory: folder))
            }
            result.append(RunConfiguration(name: "dotnet build \(project)", kind: .dotnet,
                                           command: ["dotnet", "build", project], directory: folder))
        }

        #if os(Windows)
        let gradlew = exists("gradlew.bat") ? "gradlew.bat" : (exists("gradlew") ? "./gradlew" : nil)
        #else
        let gradlew = exists("gradlew") ? "./gradlew" : (exists("gradlew.bat") ? "gradlew.bat" : nil)
        #endif
        if exists("build.gradle") || exists("build.gradle.kts") || gradlew != nil {
            let tool = gradlew.map { folder.appendingPathComponent($0).path } ?? "gradle"
            result.append(RunConfiguration(name: "gradle run", kind: .gradle, command: [tool, "run"], directory: folder))
            result.append(RunConfiguration(name: "gradle build", kind: .gradle, command: [tool, "build"], directory: folder))
        }

        if exists("CMakeLists.txt") {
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
