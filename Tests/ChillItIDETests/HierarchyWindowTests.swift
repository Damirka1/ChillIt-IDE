#if os(macOS)
import AlloyApp
import AlloyUI
@testable import ChillItCore
@testable import ChillItIDE
import Foundation
import Testing

/// Hierarchies from the real Swift language server.
@MainActor @Suite(.serialized, .enabled(if: ProcessRunner.locate("sourcekit-lsp") != nil))
struct HierarchyWindowTests {
    @Test(.timeLimit(.minutes(5))) func callsAndTypes() throws {
        guard let project = try WindowProject({ folder in
            let files = [
                "Package.swift": "// swift-tools-version: 6.0\nimport PackageDescription\nlet package = Package(name: \"Zoo\", targets: [.target(name: \"Zoo\")])\n",
                "Sources/Zoo/Calls.swift": "func price() -> Int { 1 }\nfunc total() -> Int { price() + price() }\nfunc receipt() -> String { \"\\(total())\" }\n",
                "Sources/Zoo/Types.swift": "class Animal {}\nclass Cat: Animal {}\nfinal class Kitten: Cat {}\n",
            ]
            for (name, text) in files {
                let url = folder.appendingPathComponent(name)
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try FileIOGate.write(Data(text.utf8), to: url)
            }
            _ = try ProcessRunner.run("swift", ["build"], in: folder)
        }) else { return }
        defer { project.close() }
        let window = project.window, pane = window.hierarchyPane
        func titles() -> [String] {
            func walk(_ nodes: [TreeViewWidget.Node]) -> [String] { nodes.flatMap { [$0.title] + walk($0.children) } }
            return walk(pane.tree.nodes)
        }
        func ask(_ file: String, _ line: Int, _ column: Int, _ key: KeyModifiers, _ name: String) throws -> Bool {
            let editor = try project.show(file)
            let place = CodePosition(line: line, column: column)
            // The server needs a while for its index.
            return project.run(until: {
                editor.select(from: place, to: place)
                project.press(.character("h"), key, characters: "h")
                _ = project.run(until: { false }, limit: 1)
                return titles().contains { $0.hasPrefix(name) }
            }, limit: 120)
        }
        let hasCallers = try ask("Sources/Zoo/Calls.swift", 0, 6, [.control, .alt], "total() ×2")
        #expect(hasCallers)
        pane.tree.expandedIDs.insert(1)
        pane.tree.onExpansionChange?(1, true)
        let isDeep = project.run(until: { titles().contains { $0.hasPrefix("receipt()") } }, limit: 20)
        #expect(isDeep)
        project.steps()
        project.harness.shot("hierarchy")
        try project.click("Callees", in: pane)
        let isEmpty = project.run(until: { titles().count == 1 }, limit: 20)
        #expect(isEmpty)

        let hasSubtypes = try ask("Sources/Zoo/Types.swift", 0, 7, [.control, .shift], "Cat")
        #expect(hasSubtypes)
    }
}
#endif
