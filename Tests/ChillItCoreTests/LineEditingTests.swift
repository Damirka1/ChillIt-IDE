@testable import ChillItCore
import Foundation
import Testing

struct LineEditingTests {
    @Test
    func commentsAtTheSmallestIndentAndUncomments() {
        let lines = ["func f() {", "    let a = 1", "", "        let b = 2", "}"]
        let commented = LineEditing.toggleComment(lines, range: 1...3, prefix: "//")
        #expect(commented.replacement == ["    // let a = 1", "", "    //     let b = 2"])
        #expect(commented.caretShift == 3)
        var applied = lines
        applied.replaceSubrange(1...3, with: commented.replacement)
        let back = LineEditing.toggleComment(applied, range: 1...3, prefix: "//")
        #expect(back.replacement == ["    let a = 1", "", "        let b = 2"])
        #expect(back.caretShift == -3)
    }

    @Test
    func mixedBlockGetsCommentedAndBlankSingleLineToo() {
        let mixed = LineEditing.toggleComment(["# a", "b"], range: 0...1, prefix: "#")
        #expect(mixed.replacement == ["# # a", "# b"])
        #expect(LineEditing.toggleComment([""], range: 0...0, prefix: "#").replacement == ["# "])
        #expect(LineEditing.toggleComment(["#a"], range: 0...0, prefix: "#").replacement == ["a"])
    }

    @Test
    func duplicateSelectsTheCopy() {
        let edit = LineEditing.duplicate(["a", "b", "c"], range: 0...1)
        #expect(edit.range == 0...1)
        #expect(edit.replacement == ["a", "b", "a", "b"])
        #expect(edit.selection == 2...3)
    }

    @Test
    func deleteHandlesMiddleLastAndEverything() {
        #expect(LineEditing.delete(["a", "b", "c"], range: 1...1)
                == .init(range: 1...2, replacement: ["c"], selection: 1...1, caretShift: 0))
        #expect(LineEditing.delete(["a", "b", "c"], range: 2...2)
                == .init(range: 1...2, replacement: ["b"], selection: 1...1, caretShift: 0))
        #expect(LineEditing.delete(["a"], range: 0...0).replacement == [""])
    }

    @Test
    func moveSwapsWithNeighbourAndStopsAtEdges() {
        let lines = ["a", "b", "c", "d"]
        #expect(LineEditing.move(lines, range: 1...2, up: true)
                == .init(range: 0...2, replacement: ["b", "c", "a"], selection: 0...1, caretShift: 0))
        #expect(LineEditing.move(lines, range: 1...2, up: false)
                == .init(range: 1...3, replacement: ["d", "b", "c"], selection: 2...3, caretShift: 0))
        #expect(LineEditing.move(lines, range: 0...0, up: true) == nil)
        #expect(LineEditing.move(lines, range: 3...3, up: false) == nil)
    }

    @Test
    func parsesLocationsAndCommentPrefixes() {
        #expect(LineEditing.parseLocation("12")! == (11, 0))
        #expect(LineEditing.parseLocation(" 3:7 ")! == (2, 6))
        #expect(LineEditing.parseLocation("0") == nil)
        #expect(LineEditing.parseLocation("a:1") == nil)
        #expect(LineEditing.parseLocation("3:") == nil)
        #expect(LineEditing.commentPrefix(fileName: "main.py") == "#")
        #expect(LineEditing.commentPrefix(fileName: "App.swift") == "//")
        #expect(LineEditing.commentPrefix(fileName: "build.sh") == "#")
        #expect(LineEditing.commentPrefix(fileName: "Makefile") == "#")
        #expect(LineEditing.commentPrefix(fileName: "query.sql") == "--")
        #expect(LineEditing.commentPrefix(fileName: "notes.txt") == nil)
    }
}

struct TypingRulesTests {
    @Test
    func rulesFollowTheLanguage() {
        let python = LineEditing.typingRules(fileName: "app.py")
        #expect(python.pairs["'"] == "'")
        #expect(python.indentAfter.contains(":"))
        let swift = LineEditing.typingRules(fileName: "App.swift")
        #expect(swift.pairs["("] == ")" && swift.pairs["'"] == nil)
        #expect(!swift.indentAfter.contains(":"))
        #expect(LineEditing.typingRules(fileName: "data.json").pairs["'"] == nil)
        #expect(LineEditing.typingRules(fileName: "run.sh").pairs["{"] == "}")
        #expect(LineEditing.typingRules(fileName: "notes.txt").pairs.isEmpty)
        #expect(LineEditing.typingRules(fileName: "README.md").pairs.isEmpty)
        #expect(LineEditing.typingRules(fileName: "config.yaml").pairs.isEmpty)
    }

    @Test
    func typingSettingsDefaultOnAndRoundTrip() throws {
        var settings = EditorSettings()
        #expect(settings.autoCloseBrackets && settings.smartIndent && settings.smartHome)
        settings.autoCloseBrackets = false
        settings.smartHome = false
        let decoded = try JSONDecoder().decode(EditorSettings.self, from: JSONEncoder().encode(settings))
        #expect(!decoded.autoCloseBrackets && decoded.smartIndent && !decoded.smartHome)
    }
}
