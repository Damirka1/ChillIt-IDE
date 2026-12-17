import ChillItCore
import Testing

struct CodeEditingTests {
    private let code = [
        "func a() {",          // 0
        "    let x = 1",       // 1
        "    if x > 0 {",      // 2
        "        print(\"}\")", // 3
        "    }",               // 4
        "    let y = 2",       // 5
        "}",                   // 6
    ]

    @Test
    func matchesBracketsOutsideStrings() {
        #expect(CodeEditing.matchingBracket(code, at: (0, 9))! == (6, 0))
        #expect(CodeEditing.matchingBracket(code, at: (6, 1))! == (0, 9))   // caret after "}"
        #expect(CodeEditing.matchingBracket(code, at: (2, 13))! == (4, 4))
        #expect(CodeEditing.matchingBracket(code, at: (3, 13))! == (3, 17))  // print( ... )
        #expect(CodeEditing.matchingBracket(code, at: (1, 6)) == nil)
    }

    @Test
    func findsTheEnclosingBraces() {
        #expect(CodeEditing.enclosingBrace(code, at: (3, 8), end: false)! == (2, 13))
        #expect(CodeEditing.enclosingBrace(code, at: (3, 8), end: true)! == (4, 4))
        #expect(CodeEditing.enclosingBrace(code, at: (5, 4), end: true)! == (6, 0))
    }

    @Test
    func movesWholeStatementsInsideTheirBlock() throws {
        // `let x` moves below the whole `if` block.
        let down = try #require(CodeEditing.moveStatement(code, range: 1...1, up: false))
        #expect(down.range == 1...4)
        #expect(down.replacement == ["    if x > 0 {", "        print(\"}\")", "    }", "    let x = 1"])
        #expect(down.selection == 4...4)
        // The `if` block moves up past `let x` as a whole.
        let up = try #require(CodeEditing.moveStatement(code, range: 2...2, up: true))
        #expect(up.range == 1...4)
        #expect(up.replacement.first == "    if x > 0 {")
        #expect(up.selection == 1...3)
        // `let y` moving up jumps over the whole `if` block.
        let over = try #require(CodeEditing.moveStatement(code, range: 5...5, up: true))
        #expect(over.range == 2...5)
        #expect(over.replacement == ["    let y = 2", "    if x > 0 {", "        print(\"}\")", "    }"])
        // Not out of the function.
        #expect(CodeEditing.moveStatement(code, range: 1...1, up: true) == nil)
        #expect(CodeEditing.moveStatement(code, range: 5...5, up: false) == nil)
    }

    @Test
    func joinsLines() throws {
        let lines = ["let total = items", "    .map { $0.price }", "    .reduce(0, +)", "done"]
        let one = try #require(CodeEditing.joinLines(lines, range: 0...0))
        #expect(one.edit.replacement == ["let total = items.map { $0.price }"])
        #expect(one.caretColumn == 17)
        let all = try #require(CodeEditing.joinLines(lines, range: 0...2))
        #expect(all.edit.replacement == ["let total = items.map { $0.price }.reduce(0, +)"])
        #expect(CodeEditing.joinLines(lines, range: 3...3) == nil)
        #expect(try #require(CodeEditing.joinLines(["a  ", "  b"], range: 0...0)).edit.replacement == ["a b"])
    }

    @Test
    func togglesCaseAndBlockComments() {
        #expect(CodeEditing.toggledCase("maxValue") == "MAXVALUE")
        #expect(CodeEditing.toggledCase("MAX_VALUE") == "max_value")
        #expect(CodeEditing.blockComment(fileName: "a.swift")! == ("/*", "*/"))
        #expect(CodeEditing.blockComment(fileName: "App.csproj")! == ("<!--", "-->"))
        #expect(CodeEditing.blockComment(fileName: "a.py") == nil)
        let wrapped = CodeEditing.toggleBlockComment("  call()", open: "/*", close: "*/")
        #expect(wrapped == "  /* call() */")
        #expect(CodeEditing.toggleBlockComment(wrapped, open: "/*", close: "*/") == "  call()")
    }
}
