import ChillItCore
import Foundation
import Testing

struct RunConfigurationTests {
    private func folder(_ files: [String]) throws -> URL {
        let root = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("run-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        for file in files { try FileIOGate.write(Data(), to: root.appendingPathComponent(file)) }
        return root
    }

    @Test
    func swiftPackageWithProducts() throws {
        let root = try folder(["Package.swift"])
        defer { try? FileManager.default.removeItem(at: root) }
        let configs = RunConfigurations.detect(in: root, swiftExecutables: ["App", "Tool"])
        #expect(configs.map(\.name) == ["App", "Tool", "swift build", "swift test"])
        #expect(configs[0].command == ["swift", "run", "App"])
    }

    @Test
    func dotnetGradleCMakeAndPythonScript() throws {
        let root = try folder(["App.csproj", "build.gradle.kts", "gradlew.bat", "CMakeLists.txt", "main.py"])
        defer { try? FileManager.default.removeItem(at: root) }
        let configs = RunConfigurations.detect(in: root, activeFile: root.appendingPathComponent("main.py"))
        #expect(configs.first?.kind == .python)
        #expect(configs.first?.command.dropFirst().first == "-u")
        #expect(configs.contains { $0.name == "dotnet run App" && $0.command == ["dotnet", "run", "--project", "App.csproj"] })
        #expect(configs.contains { $0.kind == .gradle && $0.command.first!.hasSuffix("gradlew.bat") })
        #expect(configs.contains { $0.kind == .cmake })
    }

    @Test
    func dotnetRunIsNamedAfterTheProject() {
        let root = URL(fileURLWithPath: NSTemporaryDirectory())
        let one = RunConfigurations.detect(in: root, dotnetProjects: ["PassOffice-api/PassOffice-api.csproj"])
        #expect(one.first?.name == "dotnet run PassOffice-api")
        let same = RunConfigurations.detect(in: root, dotnetProjects: ["src/Api/Api.csproj", "tools/Api/Api.csproj", "Web/Web.csproj"])
        #expect(same.prefix(3).map(\.name) == ["dotnet run src/Api/Api.csproj", "dotnet run tools/Api/Api.csproj", "dotnet run Web"])
    }

    @Test
    func quotesArgumentsWithSpaces() {
        let config = RunConfiguration(name: "x", kind: .python, command: ["python", "-u", "C:/My Files/a.py"],
                                      directory: URL(fileURLWithPath: "C:/"))
        #expect(config.commandLine == #"python -u "C:/My Files/a.py""#)
    }

    @Test(.enabled(if: ProcessRunner.locate("swift") != nil))
    func readsExecutableProductsOfASwiftPackage() throws {
        // Use a temporary package so running under `swift test` does not contend on this repo's .build lock.
        let parent = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("run-swift-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: parent) }
        let packageRoot = try ProjectTemplate.swiftPackage.create(name: "SampleApp", in: parent)
        #expect(RunConfigurations.swiftExecutables(in: packageRoot).contains("SampleApp"))
    }

    @Test
    func savesLoadsAndMergesCustomRunConfigurations() throws {
        let root = try folder(["Package.swift"])
        defer { try? FileManager.default.removeItem(at: root) }

        let args = CustomRunConfiguration.parseArguments(#"--port 8080 --label "hello world" 'a b'"#)
        #expect(args == ["--port", "8080", "--label", "hello world", "a b"])
        let env = CustomRunConfiguration.parseEnvironment("API_URL=http://localhost; DEBUG=1")
        #expect(env == ["API_URL": "http://localhost", "DEBUG": "1"])

        let custom = [
            CustomRunConfiguration(
                name: "Dev Server",
                command: "swift",
                arguments: ["run", "Server"],
                workingDirectory: "sub",
                environment: env
            ),
            CustomRunConfiguration(
                name: "swift build",
                command: "swift",
                arguments: ["build", "-c", "release"]
            )
        ]
        try CustomRunConfigurations.save(custom, in: root)
        let loaded = CustomRunConfigurations.load(in: root)
        #expect(loaded == custom)

        let detected = RunConfigurations.detect(in: root, swiftExecutables: ["App"])
        let merged = CustomRunConfigurations.merge(custom: loaded, detected: detected, in: root)
        #expect(merged.first?.name == "Dev Server")
        #expect(merged.first?.kind == .custom)
        #expect(merged.first?.directory.lastPathComponent == "sub")
        #expect(merged.first?.terminalCommandLine.contains("DEBUG=1") == true)
        // Custom "swift build" overrides the auto-detected one instead of duplicating it.
        #expect(merged.filter { $0.name == "swift build" }.count == 1)
        #expect(merged.first { $0.name == "swift build" }?.kind == .custom)
        #expect(merged.contains { $0.name == "App" && $0.kind == .swiftPackage })
    }
}
