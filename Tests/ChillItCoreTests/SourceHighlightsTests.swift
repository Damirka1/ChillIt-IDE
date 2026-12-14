import ChillItCore
import Testing

struct SourceHighlightsTests {
    typealias Point = SourceHighlights.Point

    @Test(arguments: SourceLanguage.allCases)
    func crossLinePairsAndWords(_ language: SourceLanguage) {
        let lines = ["🧊 {", "  ([имя])", "}"]
        let index = SourceHighlights(lines: lines, language: language)
        #expect(index.pair(at: Point(0, 2)) == [Point(0, 2), Point(2, 0)])
        #expect(index.pair(at: Point(2, 1)) == [Point(2, 0), Point(0, 2)])
        #expect(index.marks[1]?.map(\.role) == [.bracketTwo, .bracketThree, .bracketThree, .bracketTwo])
        #expect(index.word(in: lines[1], at: Point(1, 5)) == "имя")
        #expect(index.occurrences(of: "имя", in: lines[1], row: 1) == [4..<7])
    }

    @Test func ignoresStringsAndNestedComments() {
        let lines = ["run(", "/* TODO [ /* HACK ( */", "FIXME ) */ \"TODO )\" // TODOS", ")"]
        let index = SourceHighlights(lines: lines, language: .swift)
        #expect(index.pair(at: Point(0, 3)).last == Point(3, 0))
        #expect(index.marks[1]?.map(\.role) == [.todo, .hack])
        #expect(index.marks[2]?.map(\.role) == [.fixme])
        #expect(index.pair(at: Point(2, 6)).isEmpty)
    }

    @Test func occurrencesRespectSelectionAndBoundaries() {
        let line = "id id2 _id ID id \"id\" // id"
        let index = SourceHighlights(lines: [line], language: .java)
        #expect(index.occurrences(of: "id", in: line, row: 0) == [0..<2, 14..<16])
        #expect(index.word(in: line, at: Point(0, 2), selection: 0..<2) == "id")
        #expect(index.word(in: line, at: Point(0, 1), selection: 0..<1) == nil)
        #expect(index.word(in: line, at: Point(0, 19)) == nil)
        #expect(index.word(in: line, at: Point(0, 26)) == nil)
        #expect(index.word(in: "", at: Point(0, 0)) == nil)
    }

    @Test func multilineLiteralsAndComments() {
        for (language, open, close) in [
            (SourceLanguage.python, "\"\"\"", "\"\"\""), (.python, "'''", "'''"),
            (.typescript, "`", "`"), (.csharp, "@\"", "\""), (.java, "\"\"\"", "\"\"\""),
            (.kotlin, "\"\"\"", "\"\"\""), (.swift, "\"\"\"", "\"\"\"")
        ] {
            let index = SourceHighlights(lines: ["(" + open, "TODO )", close + ")"], language: language)
            #expect(index.pair(at: Point(0, 0)).last == Point(2, close.count))
            #expect(index.marks[1] == nil)
        }
        for (language, line) in [
            (SourceLanguage.python, "# TODO ("), (.html, "<!-- TODO ( -->"), (.css, "/* TODO ( */"),
            (.scss, "// TODO ("), (.cpp, "// TODO ("), (.javascript, "// TODO (")
        ] {
            let index = SourceHighlights(lines: [line], language: language)
            #expect(index.marks[0]?.map(\.role) == [.todo])
        }
    }

    @Test func markupAndData() {
        let object = #"{"id": "id", "next": {"id": 1}}"#
        let keys = SourceHighlights(lines: [object], language: .json)
        #expect(keys.word(in: object, at: Point(0, 3)) == "id")
        #expect(keys.occurrences(of: "id", in: object, row: 0).count == 2)
        let json = SourceHighlights(lines: [#"{ "TODO": "](}", "value": [] }"#], language: .json)
        #expect(json.marks[0]?.map(\.role) == [.bracketOne, .bracketTwo, .bracketTwo, .bracketOne])
        let html = SourceHighlights(lines: ["<a title='('><!-- FIXME ] --></a>"], language: .html)
        #expect(html.marks[0]?.map(\.role) == [.fixme])
        let text = SourceHighlights(lines: ["TODOs FIXME TODO_ HACK"], language: .plainText)
        #expect(text.marks[0]?.map(\.role) == [.fixme, .hack])
        let md = SourceHighlights(lines: ["`(TODO)` TODO"], language: .markdown)
        #expect(md.marks[0]?.map(\.role) == [.todo])
    }

    @Test func unbalancedBracketsNeverMatchDifferentKinds() {
        let index = SourceHighlights(lines: ["(]"], language: .swift)
        #expect(index.pair(at: Point(0, 0)).isEmpty)
        #expect(index.pair(at: Point(0, 2)).isEmpty)
    }
}
