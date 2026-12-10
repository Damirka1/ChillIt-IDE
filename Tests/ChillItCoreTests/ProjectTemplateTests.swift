@testable import ChillItCore
import Foundation
import Testing

struct ProjectTemplateTests {
    private func temp() throws -> URL {
        let root = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("tpl-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    @Test
    func validatesNames() {
        #expect(ProjectTemplate.isValidName("MyApp"))
        #expect(ProjectTemplate.isValidName("my-app_2"))
        #expect(!ProjectTemplate.isValidName("2app"))
        #expect(!ProjectTemplate.isValidName("my app"))
        #expect(!ProjectTemplate.isValidName("приложение"))
        #expect(!ProjectTemplate.isValidName(""))
    }

    @Test(arguments: ProjectTemplate.allCases.filter { $0.generator(name: "demo-app") == nil || ProcessInfo.processInfo.environment["CHILLIT_WEB_SCAFFOLD"] != nil })
    func createsFilesAndDetectsARunConfiguration(template: ProjectTemplate) throws {
        let location = try temp()
        defer { try? FileManager.default.removeItem(at: location) }
        let root = try template.create(name: "demo-app", in: location)
        for (path, _) in template.files(name: "demo-app") {
            #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent(path).path), "\(path)")
        }
        let active = template == .python ? root.appendingPathComponent("main.py") : nil
        let configs = RunConfigurations.detect(in: root, activeFile: active, swiftExecutables: ["demo_app"])
        #expect(FileManager.default.fileExists(atPath: root.path))
        if template == .xcodeMacApp {
            #if os(macOS)
            // Xcode projects are found from the file index and read with xcodebuild.
            let index = WorkspaceFileIndex.build(root: root)
            #expect(XcodeProject.locations(in: index).map(\.lastPathComponent) == ["demo-app.xcodeproj"])
            #endif
        } else if template != .csharpConsole, template != .empty {
            // C# keeps the project in a subfolder of the solution; the others run from the root.
            #expect(!configs.isEmpty)
        }
    }

    @Test
    func refusesANonEmptyFolder() throws {
        let location = try temp()
        defer { try? FileManager.default.removeItem(at: location) }
        try ProjectTemplate.swiftPackage.create(name: "App", in: location)
        #expect(throws: ProjectTemplate.Failure.self) { try ProjectTemplate.python.create(name: "App", in: location) }
        #expect(throws: ProjectTemplate.Failure.invalidName) { try ProjectTemplate.python.create(name: "1x", in: location) }
    }

    @Test(.enabled(if: ProcessRunner.locate("swift") != nil))
    func swiftTemplateDescribesAnExecutable() throws {
        let location = try temp()
        defer { try? FileManager.default.removeItem(at: location) }
        let root = try ProjectTemplate.swiftPackage.create(name: "Hello", in: location)
        #expect(RunConfigurations.swiftExecutables(in: root) == ["Hello"])
    }

    #if os(macOS)
    /// Builds the generated Xcode app; slow, so it runs when CHILLIT_XCODE_BUILD is set.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["CHILLIT_XCODE_BUILD"] != nil))
    func xcodeTemplateBuilds() throws {
        let location = try temp()
        defer { try? FileManager.default.removeItem(at: location) }
        let root = try ProjectTemplate.xcodeMacApp.create(name: "demo-app", in: location)
        let project = try XcodeProject.read(root.appendingPathComponent("demo-app.xcodeproj"))
        #expect(project.schemes == ["demo-app"])
        let run = try #require(project.runConfigurations.first { $0.kind == .xcodeRun })
        let result = try DebugPreparation.command(run.command[0], Array(run.command.dropFirst())
            + ["-derivedDataPath", location.appendingPathComponent("DerivedData").path], in: root)
        #expect(result.stdoutText.contains("BUILD SUCCEEDED"))
        let binary = location.appendingPathComponent("DerivedData/Build/Products/Debug/demo-app.app/Contents/MacOS/demo-app")
        #expect(FileManager.default.isExecutableFile(atPath: binary.path))
    }
    #endif
}
