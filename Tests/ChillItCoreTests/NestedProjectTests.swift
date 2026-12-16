@testable import ChillItCore
import Foundation
import Testing

struct NestedProjectTests {
    private func find(_ files: [String: String]) throws -> (URL, [NestedProject]) {
        let root = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("nested-" + UUID().uuidString)
        for (path, text) in files {
            let url = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileIOGate.write(Data(text.utf8), to: url)
        }
        return (root, NestedProject.find(in: WorkspaceFileIndex.build(root: root)))
    }

    private let package = """
    let package = Package(name: "Tools", products: [.executable(name: "tool", targets: ["ToolMain"])], targets: [
        // .executableTarget(name: "Old"),
        .executableTarget(name: "ToolMain"), .executableTarget(
            name: "Helper"), .testTarget(name: "ToolTests")])
    """

    @Test func findsProjectsBelowTheRoot() throws {
        let (root, projects) = try find([
            "Package.swift": package, "Packages/Tools/Package.swift": package,
            "Packages/Library/Package.swift": #"let package = Package(name: "Library", targets: [.target(name: "Library")])"#,
            "server/settings.gradle.kts": "", "server/build.gradle.kts": "", "server/api/build.gradle.kts": "", "server/src/main/kotlin/Main.kt": "",
            "android/settings.gradle": "", "android/app/build.gradle": "plugins { id 'com.android.application' }",
            "android/app/src/main/cpp/CMakeLists.txt": "project(native)",
            "native/CMakeLists.txt": "cmake_minimum_required(VERSION 3.20)\nproject (engine)", "native/lib/CMakeLists.txt": "project(lib)",
            "parts/CMakeLists.txt": "add_library(part part.c)", "Pods/Other/Package.swift": package, "third_party/zlib/CMakeLists.txt": "project(zlib)"
        ])
        defer { try? FileManager.default.removeItem(at: root) }
        let active = root.appendingPathComponent("server/src/main/kotlin/Main.kt")
        let configs = projects.flatMap { $0.runConfigurations(activeFile: active) }
        #expect(configs.map(\.name) == [
            "gradle build (android)", "cmake run (native)", "cmake build (native)",
            "swift build (Packages/Library)",
            "tool (Packages/Tools)", "Helper (Packages/Tools)", "swift build (Packages/Tools)", "swift test (Packages/Tools)",
            "gradle run (server)", "gradle build (server)"
        ])
        let tool = try #require(configs.first { $0.name == "tool (Packages/Tools)" })
        #expect(tool.command == ["swift", "run", "tool"] && tool.directory.path.hasSuffix("Packages/Tools") && DebugPreparation.supports(tool))
        #expect(configs.first { $0.name == "gradle run (server)" }?.file == active)
    }

    /// The root project has these as modules, and lists itself.
    @Test func modulesOfTheRootAreNotProjects() throws {
        let (root, projects) = try find(["settings.gradle": "", "app/build.gradle": "", "CMakeLists.txt": "project(all)", "lib/CMakeLists.txt": "project(lib)"])
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(projects.isEmpty)
    }

    @Test func computedProductNames() {
        #expect(NestedProject.swift(manifest: ".executableTarget(name: toolName)") == .swift(products: [""], hasTests: false))
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["NESTED_ROOT"] != nil)) func realFolder() {
        let root = URL(fileURLWithPath: ProcessInfo.processInfo.environment["NESTED_ROOT"]!)
        let index = WorkspaceFileIndex.build(root: root), start = Date()
        let names = NestedProject.find(in: index).flatMap { $0.runConfigurations() }.map(\.name)
        print("NESTED", index.entries.count, "files", Date().timeIntervalSince(start), names)
    }
}
