@testable import ChillItCore
import Foundation
import Testing

struct LSPEditTests {
    private func edit(_ l1: Int, _ c1: Int, _ l2: Int, _ c2: Int, _ text: String) -> LSPTextEdit {
        LSPTextEdit(range: LSPRange(startLine: l1, startCharacter: c1, endLine: l2, endCharacter: c2), newText: text)
    }

    @Test
    func appliesEditsFromTheEnd() {
        let text = "let a = 1\nlet b = a\n"
        let edits = [edit(0, 4, 0, 5, "count"), edit(1, 8, 1, 9, "count")]
        #expect(LSPTextEdit.apply(edits, to: text) == "let count = 1\nlet b = count\n")
    }

    @Test
    func countsUTF16AndClampsToLineEnds() {
        // "😀" is two UTF-16 units; character 99 clamps to the end of line 0.
        let text = "😀x\nend"
        #expect(LSPTextEdit.apply([edit(0, 2, 0, 3, "y")], to: text) == "😀y\nend")
        #expect(LSPTextEdit.apply([edit(0, 99, 0, 99, "!")], to: text) == "😀x!\nend")
    }

    @Test
    func replacesAcrossLinesAndKeepsInsertOrder() {
        let text = "a\nb\nc"
        #expect(LSPTextEdit.apply([edit(0, 1, 2, 0, "-")], to: text) == "a-c")
        #expect(LSPTextEdit.apply([edit(0, 0, 0, 0, "1"), edit(0, 0, 0, 0, "2")], to: "x") == "12x")
        #expect(LSPTextEdit.apply([], to: text) == text)
    }

    @Test
    func parsesChangesAndDocumentChanges() throws {
        let changes = try #require(JSONValue.decode(Data("""
        {"changes": {"file:///tmp/a.swift": [{"range": {"start": {"line": 0, "character": 1},
         "end": {"line": 0, "character": 2}}, "newText": "z"}]}}
        """.utf8)))
        let parsed = try #require(LSPWorkspaceEdit.parse(changes))
        #expect(parsed.editCount == 1)
        #expect(parsed.changes.keys.first?.path == "/tmp/a.swift")

        let documentChanges = try #require(JSONValue.decode(Data("""
        {"documentChanges": [
          {"textDocument": {"uri": "file:///tmp/b.swift", "version": 3}, "edits": [
            {"range": {"start": {"line": 1, "character": 0}, "end": {"line": 1, "character": 3}}, "newText": "new"}]},
          {"kind": "rename", "oldUri": "file:///tmp/b.swift", "newUri": "file:///tmp/c.swift"}]}
        """.utf8)))
        let documents = try #require(LSPWorkspaceEdit.parse(documentChanges))
        #expect(documents.editCount == 1 && documents.unsupportedOperations == 1)
        #expect(LSPWorkspaceEdit.parse(.null) == nil)
    }
}

struct IdentifierAtCaretTests {
    @Test
    func findsTheIdentifierTouchingTheCaret() {
        let line = "    let total_count = value2 + 1"
        #expect(LSPText.identifier(in: line, at: 8)?.name == "total_count")
        #expect(LSPText.identifier(in: line, at: 8)?.column == 8)
        #expect(LSPText.identifier(in: line, at: 19)?.name == "total_count")
        #expect(LSPText.identifier(in: line, at: 22)?.name == "value2")
        #expect(LSPText.identifier(in: line, at: 2) == nil)
        #expect(LSPText.identifier(in: line, at: 31) == nil)
        #expect(LSPText.identifier(in: "имя = 1", at: 1)?.name == "имя")
    }
}
