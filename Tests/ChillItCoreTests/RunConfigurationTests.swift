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
        #expect(configs.contains { $0.name == "dotnet run" })
        #expect(configs.contains { $0.kind == .gradle && $0.command.first!.hasSuffix("gradlew.bat") })
        #expect(configs.contains { $0.kind == .cmake })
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
}
