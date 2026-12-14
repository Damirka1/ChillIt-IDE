import Foundation
import Testing
@testable import ChillItCore

@Suite("StructuralSelectionTests")
struct StructuralSelectionTests {
    @Test func expandsSwiftWordToArgumentToParensToLineToBlock() {
        let lines = [
            "func greet() {",
            "    call(first, secondArg)",
            "}"
        ]
        // Caret inside `secondArg` at (1, 18)
        var range = TextSpanRange(start: TextPos(line: 1, column: 18), end: TextPos(line: 1, column: 18))

        // 1. Word `secondArg`
        range = StructuralSelection.expand(lines: lines, current: range, language: .swift)!
        #expect(range == TextSpanRange(start: TextPos(line: 1, column: 16), end: TextPos(line: 1, column: 25)))

        // 2. Arguments inside `(...)`
        range = StructuralSelection.expand(lines: lines, current: range, language: .swift)!
        #expect(range == TextSpanRange(start: TextPos(line: 1, column: 9), end: TextPos(line: 1, column: 25)))

        // 3. Including parens `(first, secondArg)`
        range = StructuralSelection.expand(lines: lines, current: range, language: .swift)!
        #expect(range == TextSpanRange(start: TextPos(line: 1, column: 8), end: TextPos(line: 1, column: 26)))

        // 4. Trimmed line `call(first, secondArg)`
        range = StructuralSelection.expand(lines: lines, current: range, language: .swift)!
        #expect(range == TextSpanRange(start: TextPos(line: 1, column: 4), end: TextPos(line: 1, column: 26)))
    }

    @Test func expandsStringLiteralInnerThenOuter() {
        let lines = [#"let s = "hello world""#]
        var range = TextSpanRange(start: TextPos(line: 0, column: 10), end: TextPos(line: 0, column: 10))
        // Word "hello"
        range = StructuralSelection.expand(lines: lines, current: range, language: .swift)!
        #expect(range == TextSpanRange(start: TextPos(line: 0, column: 9), end: TextPos(line: 0, column: 14)))
        // Inner string "hello world"
        range = StructuralSelection.expand(lines: lines, current: range, language: .swift)!
        #expect(range == TextSpanRange(start: TextPos(line: 0, column: 9), end: TextPos(line: 0, column: 20)))
        // Outer string including quotes
        range = StructuralSelection.expand(lines: lines, current: range, language: .swift)!
        #expect(range == TextSpanRange(start: TextPos(line: 0, column: 8), end: TextPos(line: 0, column: 21)))
    }

    @Test func expandsPythonIndentationBlocks() {
        let lines = [
            "def compute(x):",
            "    if x > 0:",
            "        return x",
            "    return 0"
        ]
        var range = TextSpanRange(start: TextPos(line: 2, column: 0), end: TextPos(line: 2, column: 16))
        // Enclosing `if x > 0:` block
        range = StructuralSelection.expand(lines: lines, current: range, language: .python)!
        #expect(range == TextSpanRange(start: TextPos(line: 1, column: 0), end: TextPos(line: 2, column: 16)))
        // Enclosing `def compute(x):` body / full function
        range = StructuralSelection.expand(lines: lines, current: range, language: .python)!
        #expect(range.start.line <= 1 && range.end.line == 3)
    }

    @Test func parsesLSPSelectionRangeChain() {
        let json: JSONValue = [
            [
                "range": ["start": ["line": 1, "character": 4], "end": ["line": 1, "character": 8]],
                "parent": [
                    "range": ["start": ["line": 1, "character": 0], "end": ["line": 1, "character": 12]],
                    "parent": [
                        "range": ["start": ["line": 0, "character": 0], "end": ["line": 3, "character": 1]]
                    ]
                ]
            ]
        ]
        let parsed = LanguageServerClient.parseSelectionRanges(json)
        #expect(parsed.count == 3)
        #expect(parsed[0] == LSPRange(startLine: 1, startCharacter: 4, endLine: 1, endCharacter: 8))
        #expect(parsed[2] == LSPRange(startLine: 0, startCharacter: 0, endLine: 3, endCharacter: 1))
    }

    @Test func structuralSelectionSettingRoundTrips() throws {
        var settings = EditorSettings()
        #expect(settings.structuralSelectionEnabled == true)
        settings.structuralSelectionEnabled = false
        let data = try JSONEncoder().encode(settings)
        let decoded = try JSONDecoder().decode(EditorSettings.self, from: data)
        #expect(decoded.structuralSelectionEnabled == false)
    }
}
