@testable import ChillItCore
import Foundation
import Testing

struct WorkspaceSearchTests {
    private func makeProject() throws -> URL {
        let root = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(UUID().uuidString)
        let fm = FileManager.default
        for folder in ["Sources/App", "Sources/Core", ".build/debug", "node_modules/pkg"] {
            try fm.createDirectory(at: root.appendingPathComponent(folder), withIntermediateDirectories: true)
        }
        try FileIOGate.write(Data("let window = WorkspaceWindow()\n    window.show()\n".utf8),
                             to: root.appendingPathComponent("Sources/App/main.swift"))
        try FileIOGate.write(Data("final class WorkspaceWindow {}\r\n// Window helpers\r\n".utf8),
                             to: root.appendingPathComponent("Sources/App/WorkspaceWindow.swift"))
        try FileIOGate.write(Data("struct Settings {}\n".utf8), to: root.appendingPathComponent("Sources/Core/EditorSettings.swift"))
        try FileIOGate.write(Data([0x57, 0x69, 0x00, 0x6E]), to: root.appendingPathComponent("Sources/Core/blob.bin"))
        try FileIOGate.write(Data("window".utf8), to: root.appendingPathComponent(".build/debug/cache.swift"))
        try FileIOGate.write(Data("window".utf8), to: root.appendingPathComponent("node_modules/pkg/index.js"))
        return root
    }

    @Test
    func indexSkipsToolFolders() throws {
        let root = try makeProject()
        defer { try? FileManager.default.removeItem(at: root) }
        let index = WorkspaceFileIndex.build(root: root)
        #expect(index.entries.map(\.relativePath) == [
            "Sources/App/main.swift",
            "Sources/App/WorkspaceWindow.swift",
            "Sources/Core/blob.bin",
            "Sources/Core/EditorSettings.swift"
        ])
        #expect(!index.isTruncated)
        #expect(WorkspaceFileIndex.build(root: root, limit: 2).isTruncated)
    }

    @Test
    func fuzzyPrefersFileNameAndWordStarts() throws {
        let root = try makeProject()
        defer { try? FileManager.default.removeItem(at: root) }
        let index = WorkspaceFileIndex.build(root: root)
        #expect(index.search("wsw").first?.entry.relativePath == "Sources/App/WorkspaceWindow.swift")
        #expect(index.search("edset").first?.entry.relativePath == "Sources/Core/EditorSettings.swift")
        #expect(index.search("main").first?.entry.relativePath == "Sources/App/main.swift")
        #expect(index.search("zzz").isEmpty)
    }

    @Test
    func fuzzyReportsMatchedPositions() {
        let match = FuzzyMatcher.match("ws", in: "Sources/WorkspaceWindow.swift")
        #expect(match?.positions == [8, 12])
        #expect(FuzzyMatcher.match("abc", in: "ab") == nil)
    }

    @Test
    func textSearchFindsLinesAndSkipsBinary() throws {
        let root = try makeProject()
        defer { try? FileManager.default.removeItem(at: root) }
        let index = WorkspaceFileIndex.build(root: root)
        let result = WorkspaceTextSearch.search("window", in: index)
        #expect(!result.isTruncated)
        #expect(result.hits.map { "\($0.relativePath):\($0.line):\($0.column)" } == [
            "Sources/App/main.swift:0:4",
            "Sources/App/main.swift:0:22",
            "Sources/App/main.swift:1:4",
            "Sources/App/WorkspaceWindow.swift:0:21",
            "Sources/App/WorkspaceWindow.swift:1:3"
        ])
        #expect(result.hits[2].preview == "window.show()")
        #expect(WorkspaceTextSearch.search("Window", in: index, caseSensitive: true).hits.count == 3)
        #expect(WorkspaceTextSearch.search("window", in: index, limit: 2).isTruncated)
    }
}
