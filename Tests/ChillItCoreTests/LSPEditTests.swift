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
          {"kind": "rename", "oldUri": "file:///tmp/b.swift", "newUri": "file:///tmp/c.swift"},
          {"kind": "customUnsupported"}]}
        """.utf8)))
        let documents = try #require(LSPWorkspaceEdit.parse(documentChanges))
        #expect(documents.editCount == 2 && documents.resourceOperations.count == 1 && documents.unsupportedOperations == 1)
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

struct LSPSymbolAndActionTests {
    @Test
    func flattensDocumentSymbolTrees() throws {
        let json = """
        [{"name":"Shape","kind":5,"range":{"start":{"line":0,"character":0},"end":{"line":9,"character":1}},
          "selectionRange":{"start":{"line":0,"character":6},"end":{"line":0,"character":11}},
          "children":[{"name":"area","kind":6,"detail":"() -> Double",
            "range":{"start":{"line":2,"character":4},"end":{"line":4,"character":5}},
            "selectionRange":{"start":{"line":2,"character":9},"end":{"line":2,"character":13}},
            "children":[{"name":"local","kind":13,"range":{"start":{"line":3,"character":8},"end":{"line":3,"character":13}}}]}]},
         {"name":"main","kind":12,"range":{"start":{"line":11,"character":0},"end":{"line":13,"character":1}},
          "selectionRange":{"start":{"line":11,"character":5},"end":{"line":11,"character":9}}}]
        """
        let symbols = LSPSymbol.parse(try JSONDecoder().decode(JSONValue.self, from: Data(json.utf8)))
        #expect(symbols.map(\.name) == ["Shape", "area", "main"])
        #expect(symbols.map(\.depth) == [0, 1, 0])
        #expect(symbols[0].character == 6)
        #expect(symbols[1].detail == "() -> Double")
        #expect(symbols[1].kindName == "method")
    }

    @Test
    func sortsSymbolInformationLists() throws {
        let json = """
        [{"name":"b","kind":12,"location":{"uri":"file:///a.py","range":{"start":{"line":5,"character":4},"end":{"line":5,"character":5}}}},
         {"name":"a","kind":12,"containerName":"m","location":{"uri":"file:///a.py","range":{"start":{"line":1,"character":4},"end":{"line":1,"character":5}}}}]
        """
        let symbols = LSPSymbol.parse(try JSONDecoder().decode(JSONValue.self, from: Data(json.utf8)))
        #expect(symbols.map(\.name) == ["a", "b"])
        #expect(symbols[0].detail == "m")
    }

    @Test
    func parsesCodeActionsAndCommands() throws {
        let json = """
        [{"title":"Add import","kind":"quickfix","isPreferred":true,
          "edit":{"changes":{"file:///p/a.py":[{"range":{"start":{"line":0,"character":0},"end":{"line":0,"character":0}},"newText":"import os\\n"}]}}},
         {"title":"Organize","command":"python.organize","arguments":[1]},
         {"title":"Extract","kind":"refactor.extract","data":{"id":3}},
         {"title":"Inline","kind":"refactor.inline","disabled":{"reason":"Nothing to inline"}}]
        """
        let actions = try JSONDecoder().decode(JSONValue.self, from: Data(json.utf8)).arrayValue!.compactMap(LSPCodeAction.parse)
        #expect(actions.count == 4)
        #expect(actions[0].isPreferred && actions[0].edit?.editCount == 1)
        #expect(actions[1].command?["command"]?.stringValue == "python.organize")
        #expect(actions[1].command?["arguments"]?.arrayValue?.count == 1)
        #expect(actions[2].needsResolve)
        #expect(!actions[0].needsResolve)
        #expect(actions[3].disabledReason == "Nothing to inline")
    }
}

struct LSPSignatureAndWorkspaceSymbolTests {
    private func json(_ text: String) throws -> JSONValue {
        try JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))
    }

    @Test
    func signatureWithStringParameterLabels() throws {
        let help = LSPSignatureHelp.parse(try json("""
        {"signatures":[{"label":"area(width: int, height: int) -> int","documentation":"Area.",
          "parameters":[{"label":"width: int"},{"label":"height: int"}]}],"activeSignature":0,"activeParameter":1}
        """))
        #expect(help?.activeParameter == 17..<28)
        #expect(help?.documentation == "Area.")
    }

    @Test
    func signatureWithUTF16OffsetsAndPerSignatureParameter() throws {
        let help = LSPSignatureHelp.parse(try json("""
        {"signatures":[{"label":"f(é: Int, 😀: Int)","activeParameter":1,
          "parameters":[{"label":[2,8]},{"label":[10,17]}]}],"activeParameter":0}
        """))
        // "😀" is two UTF-16 units but one Character.
        #expect(help?.activeParameter == 10..<16)
        #expect(LSPSignatureHelp.parse(try json(#"{"signatures":[]}"#)) == nil)
        #expect(LSPSignatureHelp.parse(nil) == nil)
    }

    @Test
    func workspaceSymbolsWithAndWithoutRanges() throws {
        let symbols = try json("""
        [{"name":"Circle","kind":5,"containerName":"shapes",
          "location":{"uri":"file:///p/shapes.py","range":{"start":{"line":3,"character":6},"end":{"line":3,"character":12}}}},
         {"name":"helper","kind":12,"location":{"uri":"file:///p/util.py"}}]
        """).arrayValue!.compactMap(LSPWorkspaceSymbol.parse)
        #expect(symbols.count == 2)
        #expect(symbols[0].symbol.line == 3 && symbols[0].symbol.character == 6)
        #expect(symbols[0].symbol.detail == "shapes")
        #expect(symbols[0].url.path == "/p/shapes.py")
        #expect(symbols[1].symbol.line == 0)
    }
}
