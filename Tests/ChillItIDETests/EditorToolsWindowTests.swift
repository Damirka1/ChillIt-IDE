#if os(macOS)
import AlloyApp
import AlloyUI
@testable import ChillItCore
@testable import ChillItIDE
import Foundation
import Testing

/// Code templates, bookmarks and the TODO window.
@MainActor @Suite(.serialized)
struct EditorToolsWindowTests {
    private func open(_ files: [String: String]) throws -> WindowProject? {
        try WindowProject { folder in
            for (name, text) in files { try FileIOGate.write(Data(text.utf8), to: folder.appendingPathComponent(name)) }
        }
    }

    @Test(.timeLimit(.minutes(2))) func templatesFillInTheirPlaces() throws {
        guard let project = try open(["a.js": "function run() {\n    fori\n}\n"]) else { return }
        defer { project.close() }
        let editor = try project.show("a.js")
        func caret(_ line: Int, _ column: Int) {
            let place = CodePosition(line: line, column: column)
            editor.select(from: place, to: place)
        }
        caret(1, 8)
        project.press(.tab)
        project.expect(editor.text, "function run() {\n    for (let i = 0; i < items.length; i++) {\n        \n    }\n}\n")
        // The name goes to its other places when Tab leaves it.
        editor.insertString("index")
        project.press(.tab)
        project.expect(editor.lines[1], "    for (let index = 0; index < items.length; index++) {")
        project.steps()
        project.harness.shot("template")
        editor.insertString("rows")
        project.press(.tab)
        editor.insertString("go();")
        project.expect(editor.text, "function run() {\n    for (let index = 0; index < rows.length; index++) {\n        go();\n    }\n}\n")
        // The template is over: Tab is Tab again.
        project.press(.tab)
        project.expect(editor.lines[2].hasPrefix("        go();  "))

        // A member is not an abbreviation.
        editor.replaceText("console.log\n")
        caret(0, 11)
        project.press(.tab)
        project.expect(editor.lines[0].hasPrefix("console.log "))
        // Without a language server the list has the templates.
        editor.replaceText("tr\n")
        caret(0, 2)
        project.press(.character(" "), .command, characters: " ")
        project.steps()
        project.expect(project.texts().contains("trycatch"))
    }

    @Test(.timeLimit(.minutes(2))) func bookmarksFollowTheirLinesAndTodosAreListed() throws {
        guard let project = try open(["a.txt": "one\ntwo\nthree\n", "b.py": "# TODO: read the file\nx = 1  # FIXME wrong\n# todolist\n"]) else { return }
        defer { project.close() }
        let editor = try project.show("a.txt")
        func marked() -> [Int] { editor.gutterIcons.filter { $0.value.tag == "bookmark" }.keys.sorted() }
        editor.select(from: CodePosition(line: 1, column: 0), to: CodePosition(line: 1, column: 0))
        project.press(.f11)
        project.steps()
        project.expect(marked(), [1])
        editor.moveCursorTo(0, extendSelection: false)
        editor.insertString("zero\n")
        project.steps()
        project.expect(marked(), [2])

        project.window.showBottomTool(.todo)
        let pane = project.window.todoPane
        let isFound = project.run(until: { pane.todos.count == 2 })
        #expect(isFound)
        project.steps()
        project.harness.shot("todo")
        project.expect(pane.todos.map(\.line), [0, 1])
        project.expect(pane.bookmarks.map(\.text), ["two"])
        let label = pane.todos[1].text
        try project.click(label, in: pane)
        let isOpen = project.run(until: { project.openTabs.contains("b.py") })
        #expect(isOpen)
        project.steps()
        let line = try project.editor().cursorLine
        #expect(line == 1)
    }
}
#endif
