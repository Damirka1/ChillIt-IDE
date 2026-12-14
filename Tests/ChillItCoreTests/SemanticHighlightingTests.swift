@testable import ChillItCore
import Testing

struct SemanticHighlightingTests {
    @Test func utf16ColumnsAndRelativeRows() {
        let line = "😀 Контекст db;"
        let map = SemanticHighlighting(text: "using Data;\r\n\r\n" + line,
            data: [2, 3, 8, 1, 0, 0, 9, 2, 0, 0], types: ["parameter", "class"], modifiers: [])
        let tokens = map.tokens(for: line, language: .csharp)
        #expect(tokens.map(\.text).joined() == line)
        #expect(tokens.contains(SyntaxToken("Контекст", .type)))
        #expect(tokens.contains(SyntaxToken("db", .parameter)))
    }

    @Test func respectsLegendAndFallsBackForUnknownTypes() {
        let line = "let name = 42"
        let map = SemanticHighlighting(text: line,
            data: [0, 0, 3, 99, 0, 0, 4, 4, 0, 2, 0, 1],
            types: ["variable"], modifiers: ["static", "readonly"])
        let tokens = map.tokens(for: line, language: .swift)
        #expect(tokens.contains(SyntaxToken("let", .keyword)))
        #expect(tokens.contains(SyntaxToken("name", .constant)))
        #expect(tokens.contains(SyntaxToken("42", .number)))
        #expect(tokens.map(\.text).joined() == line)
    }

    @Test func identicalLinesWithDifferentRolesKeepLexicalColors() {
        for data: [JSONValue] in [[0, 0, 1, 0, 0], [0, 0, 1, 0, 0, 1, 0, 1, 1, 0]] {
            let map = SemanticHighlighting(text: "x\nx", data: data, types: ["parameter", "field"], modifiers: [])
            #expect(map.tokens(for: "x", language: .csharp) == SyntaxTokenizer.tokenize("x", language: .csharp))
        }
    }

    @Test func invalidRangesDoNotSplitSurrogatePairs() {
        let map = SemanticHighlighting(text: "😀x", data: [0, 1, 1, 0, 0, 1, 0, 4, 0, 0],
                                       types: ["field"], modifiers: [])
        let tokens = map.tokens(for: "😀x", language: .swift)
        #expect(tokens.allSatisfy { $0.role != .field })
        #expect(tokens.map(\.text).joined() == "😀x")
    }
}
