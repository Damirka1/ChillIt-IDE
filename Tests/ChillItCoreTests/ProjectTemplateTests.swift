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

    @Test(arguments: ProjectTemplate.allCases)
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
        if template != .csharpConsole, template != .empty {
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
}
