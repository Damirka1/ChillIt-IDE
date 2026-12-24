@testable import ChillItCore
import Testing

/// How answers of the AI Assistant are read and broken into lines.
struct ChatTextTests {
    /// Every character is one wide; runs in font 2 have one more on both sides.
    private func lines(_ runs: [TextFlow.Run], _ width: Double) -> [String] {
        let result = TextFlow.lines(runs, width: width, padding: { $0 == 2 ? 1 : 0 }, measure: { text, _ in Double(text.count) })
        var lines = Array(repeating: "", count: result.lines)
        for piece in result.pieces { lines[piece.line] += (lines[piece.line].isEmpty ? "" : "|") + piece.text }
        return lines
    }

    @Test func breaksLinesBetweenWords() {
        #expect(lines([.init("one two three", font: 0)], 8) == ["one two ", "three"])
        #expect(lines([.init("one\n\n  two", font: 0)], 20) == ["one", "", "  two"])
        #expect(lines([], 8) == [""])
    }

    @Test func keepsAWordInSeveralFontsTogether() {
        // "(code)" is one word although the code has a font of its own.
        let runs: [TextFlow.Run] = [.init("see (", font: 1), .init("code", font: 2), .init(") now", font: 1)]
        #expect(lines(runs, 9) == ["see ", "(|code|) ", "now"])
        #expect(lines(runs, 40) == ["see (|code|) now"])
    }

    @Test func cutsWordsLongerThanALine() {
        #expect(lines([.init("ab abcdefghij", font: 0)], 4) == ["ab ", "abcd", "efgh", "ij"])
        #expect(lines([.init("x", font: 0)], 0.5) == ["x"])
    }

    @Test func continuesCodeBelowItsBeginning() {
        let result = TextFlow.lines([.init("  call(first, second)\nend", font: 3)], width: 14, hanging: 2, measure: { text, _ in Double(text.count) })
        #expect(result.pieces.map(\.text) == ["  call(first, ", "second)", "end"])
        #expect(result.pieces.map(\.x) == [0, 4, 0])
        #expect(result.pieces.map(\.breaks) == [0, 0, 1])
    }

    @Test func leavesRoomAroundPaddedRuns() {
        let result = TextFlow.lines([.init("a ", font: 0), .init("code", font: 2), .init(" b", font: 0)], width: 40,
                                    padding: { $0 == 2 ? 3 : 0 }, measure: { text, _ in Double(text.count) })
        #expect(result.pieces.map(\.x) == [0, 5, 12])
        #expect(result.width == 14)
    }

    @Test func tellsLineBreaksOfTheTextFromWrapping() {
        let result = TextFlow.lines([.init("aa bb\n\ncc", font: 0)], width: 3, measure: { text, _ in Double(text.count) })
        #expect(result.pieces.map(\.text) == ["aa ", "bb", "cc"])
        #expect(result.pieces.map(\.breaks) == [0, 0, 2])
    }

    @Test func joinsColorsOfOneFont() {
        let result = TextFlow.lines([.init("let", font: 3, tag: 1), .init(" x", font: 3, tag: 2)], width: 40, measure: { text, _ in Double(text.count) })
        #expect(result.pieces.count == 1)
        #expect(result.pieces.first?.runs.map(\.tag) == [1, 2])
    }

    @Test func sharesTheWidthOfATable() {
        #expect(TextFlow.columns(natural: [50, 60], minimum: [20, 20], width: 200) == [50, 60])
        #expect(TextFlow.columns(natural: [160, 400, 80], minimum: [160, 90, 80], width: 400) == [160, 160, 80])
        // The first column has one long word, so the second one gives way.
        #expect(TextFlow.columns(natural: [160, 400, 80], minimum: [160, 90, 80], width: 340) == [160, 100, 80])
        #expect(TextFlow.columns(natural: [300, 300], minimum: [200, 50], width: 150) == [100, 50])
        #expect(TextFlow.lines([.init("ab cdef", font: 0), .init("gh", font: 1)], width: 100, measure: { text, _ in Double(text.count) }).word == 6)
    }

    /// Gemma aligns list items with three spaces, indents by four and puts code inside strong text.
    @Test func readsListsOfGemma() {
        #expect(AIMarkdown.blocks("*   **Расчет (`CalculateDuration`):** минуты\n    *   внутри\n*   рядом\n1.  первый") == [
            .listItem(marker: "•", level: 0, [.strong("Расчет ("), .code("CalculateDuration"), .strong("):"), .plain(" минуты")]),
            .listItem(marker: "•", level: 1, [.plain("внутри")]),
            .listItem(marker: "•", level: 0, [.plain("рядом")]),
            .listItem(marker: "1.", level: 0, [.plain("первый")])
        ])
        #expect(AIMarkdown.runs("**`only`**") == [.code("only")])
    }

    @Test func readsTablesAndQuotes() {
        #expect(AIMarkdown.blocks("Итог:\n| Поле | Тип |\n|---|:-:|\n| `a|b` | int |\n| c |\nконец\n\n> раз\n> два") == [
            .paragraph([.plain("Итог:")]),
            .table([[[.plain("Поле")], [.plain("Тип")]], [[.code("a|b")], [.plain("int")]], [[.plain("c")], []]]),
            .paragraph([.plain("конец")]),
            .gap,
            .quote([.plain("раз\nдва")])
        ])
        #expect(AIMarkdown.blocks("a | b") == [.paragraph([.plain("a | b")])])
    }

    @Test func knowsLanguagesByTheNameOnACodeBlock() {
        #expect(SourceLanguage(fence: "csharp") == .csharp)
        #expect(SourceLanguage(fence: "C#") == .csharp)
        #expect(SourceLanguage(fence: "py") == .python)
        #expect(SourceLanguage(fence: "swift title=App.swift") == .swift)
        #expect(SourceLanguage(fence: "") == .plainText)
    }
}
