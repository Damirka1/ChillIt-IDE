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
        let result = WorkspaceTextSearch.search(try TextMatcher("window"), in: index)
        #expect(!result.isTruncated)
        #expect(result.hits.map { "\($0.relativePath):\($0.line):\($0.column)" } == [
            "Sources/App/main.swift:0:4",
            "Sources/App/main.swift:0:22",
            "Sources/App/main.swift:1:4",
            "Sources/App/WorkspaceWindow.swift:0:21",
            "Sources/App/WorkspaceWindow.swift:1:3"
        ])
        #expect(result.hits[2].preview == "window.show()")
        #expect(WorkspaceTextSearch.search(try TextMatcher("Window", .init(caseSensitive: true)), in: index).hits.count == 3)
        #expect(WorkspaceTextSearch.search(try TextMatcher("window"), in: index, limit: 2).isTruncated)
        #expect(result.hits[2].previewColumn == 0)
        // Unsaved text of an open file counts instead of the saved one.
        let main = root.appendingPathComponent("Sources/App/main.swift")
        let open = WorkspaceTextSearch.search(try TextMatcher("window"), in: index, openTexts: [WorkspaceTextSearch.key(main): "a\n\twindow"])
        #expect(open.hits.first.map { [$0.line, $0.column, $0.previewColumn] } == [1, 1, 0])
        #expect(open.hits.count == 3)
    }

    @Test
    func findsWholeWordsAndPatterns() throws {
        func found(_ query: String, _ line: String, _ options: TextSearchOptions) throws -> [String] {
            try TextMatcher(query, options).ranges(in: line).map { String(line[$0]) }
        }
        #expect(try found("id", "id idea ID grid _id", .init(wholeWord: true)) == ["id", "ID"])
        #expect(try found("имя", "имя имямя Имя", .init(caseSensitive: true, wholeWord: true)) == ["имя"])
        #expect(try found("a.c", "abc a.c", .init(wholeWord: true)) == ["a.c"])
        #expect(try found("a.c", "abc a.c", .init(isRegex: true)) == ["abc", "a.c"])
        #expect(try found("^\\s*let", "  let a = let", .init(isRegex: true)) == ["  let"])
        #expect(try found("x*", "axxb", .init(isRegex: true)) == ["xx"])
        #expect(throws: (any Error).self) { _ = try TextMatcher("(", .init(isRegex: true)) }
        #expect(try found("(", "f(x)", .init()) == ["("])
    }

    @Test
    func replacesInFiles() throws {
        let root = try makeProject()
        defer { try? FileManager.default.removeItem(at: root) }
        let index = WorkspaceFileIndex.build(root: root)
        let matcher = try TextMatcher("(\\w+)Window\\b", .init(caseSensitive: true, isRegex: true))
        let result = WorkspaceTextSearch.replace(matcher, with: "$1Панель", in: index)
        #expect(!result.isTruncated)
        let texts = RefactoringPlan.build(edit: result.edit).map(\.newText)
        #expect(texts == ["final class WorkspaceПанель {}\n// Window helpers\n", "let window = WorkspaceПанель()\n    window.show()\n"]
            || texts == ["let window = WorkspaceПанель()\n    window.show()\n", "final class WorkspaceПанель {}\n// Window helpers\n"])
        // Plain text is taken literally, and what already reads so is left alone.
        let plain = try TextMatcher("window")
        #expect(WorkspaceTextSearch.replace(plain, with: "$1", in: index).edit.changes.values.joined().allSatisfy { $0.newText == "$1" })
        #expect(WorkspaceTextSearch.replace(plain, with: "window", in: index).edit.editCount == 3)
        #expect(WorkspaceTextSearch.replace(plain, with: "x", in: index, limit: 2).isTruncated)
    }

    @Test
    func searchesTheProjectsOwnDotFiles() throws {
        let root = try makeProject()
        defer { try? FileManager.default.removeItem(at: root) }
        for path in [".github/workflows/ci.yml", ".gitignore", ".cache/big.txt", ".git/config"] {
            let file = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileIOGate.write(Data("runs-on: here\n".utf8), to: file)
        }
        let index = WorkspaceFileIndex.build(root: root, includesDotFiles: true)
        #expect(index.entries == WorkspaceFileIndex.build(root: root).entries)
        #expect(index.dotEntries.contains { $0.relativePath == ".github/workflows/ci.yml" })
        #expect(WorkspaceTextSearch.search(try TextMatcher("runs-on"), in: index).hits.count == 2)
        #expect(index.search("ciyml").first?.entry.relativePath == ".github/workflows/ci.yml")
        #expect(WorkspaceFileIndex.build(root: root).dotEntries.isEmpty)
    }
}
