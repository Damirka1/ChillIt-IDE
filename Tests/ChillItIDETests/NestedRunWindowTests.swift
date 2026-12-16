#if os(macOS)
@testable import ChillItCore
@testable import ChillItIDE
import Foundation
import Testing

@MainActor @Suite(.serialized)
struct NestedRunWindowTests {
    @Test(.timeLimit(.minutes(5))) func menuListsProjectsBelowTheFolder() throws {
        guard let harness = try WindowHarness() else { return }
        let window = harness.window
        defer { window.shutdown() }
        let folder = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("nested-run-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        for (path, text) in ["main.txt": "", "Packages/Tools/Package.swift": #".executableTarget(name: "tool")"#, "native/CMakeLists.txt": "project(engine)"] {
            let url = folder.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        window.open(path: folder.path)
        let found = harness.run(until: { window.runConfigurations.count >= 4 })
        #expect(found)
        #expect(window.runConfigurations.map(\.name) == [
            "cmake run (native)", "cmake build (native)", "tool (Packages/Tools)", "swift build (Packages/Tools)"
        ])
        window.toggleRunMenu()
        for _ in 0..<20 { harness.step() }
        harness.shot("nested-run-menu")
    }
}
#endif
