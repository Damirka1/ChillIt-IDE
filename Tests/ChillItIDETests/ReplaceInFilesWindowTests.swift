#if os(macOS)
import AlloyApp
import AlloyUI
@testable import ChillItCore
@testable import ChillItIDE
import Foundation
import Testing

/// Find in Files with a replacement: what the preview shows is what changes, and nothing else.
@MainActor @Suite(.serialized) struct ReplaceInFilesWindowTests {
    private func project() throws -> WindowProject? {
        try WindowProject { folder in
            for (path, text) in ["a.txt": "color one\nno match\ncolors and color\n", "b.txt": "Color two\r\ncolor three\r\n",
                                 "open.txt": "color saved\n", ".github/workflows/ci.yml": "name: color\n", "other.txt": "nothing\n",
                                 "node_modules/pkg/index.txt": "color\n"] {
                let url = folder.appendingPathComponent(path)
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try FileIOGate.write(Data(text.utf8), to: url)
            }
        }
    }

    private func search(_ project: WindowProject, _ query: String, _ replacement: String) throws -> QuickSearchOverlay {
        project.window.presentSearchEverywhere(.text)
        project.steps()
        let overlay = try #require(project.all(QuickSearchOverlay.self).first)
        let fields = project.all(TextField.self, in: overlay)
        try #require(fields.count == 2)
        for (field, text) in zip(fields, [query, replacement]) {
            let frame = field.absoluteFrame
            project.click(at: CGPoint(x: frame.midX, y: frame.midY))
            field.selectAll()
            for character in text { field.insertCharacter(character) }
        }
        #expect(overlay.field.text == query)
        return overlay
    }

    private func finds(_ project: WindowProject, _ status: String, in overlay: QuickSearchOverlay,
                       sourceLocation: SourceLocation = #_sourceLocation) {
        let isFound = project.run(until: { project.texts(in: overlay).contains(status) }, limit: 5)
        #expect(isFound, "No “\(status)”, but \(project.texts(in: overlay).suffix(3))", sourceLocation: sourceLocation)
    }

    private func preview(_ project: WindowProject) throws -> RefactoringPreviewOverlay {
        let isShown = project.run(until: { !project.all(RefactoringPreviewOverlay.self).isEmpty }, limit: 5)
        #expect(isShown, "The preview did not open")
        project.steps()
        return try #require(project.all(RefactoringPreviewOverlay.self).first)
    }

    /// The row of a file in the preview; its check box is at the left edge.
    private func row(_ name: String, _ project: WindowProject, _ preview: RefactoringPreviewOverlay) throws -> CGRect {
        let list = try #require(project.all(VirtualListWidget.self, in: preview).first)
        let label = try #require(project.all(TextWidget.self, in: list).first { $0.string.contains(name) })
        return try #require(label.parent).absoluteFrame
    }

    @Test(.timeLimit(.minutes(5))) func previewChangesNothingUntilItIsApplied() throws {
        guard let project = try project() else { return }
        defer { project.close() }
        // Its unsaved text counts, not the one on disk.
        let editor = try project.show("open.txt")
        try project.type("color unsaved\n")
        let overlay = try search(project, "color", "tint")
        finds(project, "8 matches", in: overlay)
        project.harness.shot("replace-search")
        try project.click("Replace All…", in: overlay)
        var preview = try preview(project)
        project.expect(project.all(QuickSearchOverlay.self).isEmpty)
        project.harness.shot("replace-preview")
        project.expect(project.texts(in: preview).contains("4 of 4 selected"))
        // Nothing here is Git's, and the buttons of a diff tab have nothing to do in a dialog.
        project.expect(project.texts(in: preview).contains("After the change"))
        project.expect(!project.isShown("Open File", in: preview) && !project.isShown("Refresh Diff", in: preview))

        // Cancel and Escape leave everything as it was.
        try project.click("Cancel", in: preview)
        project.expect(project.all(RefactoringPreviewOverlay.self).isEmpty)
        try project.click("Replace All…", in: try search(project, "color", "tint"))
        _ = try self.preview(project)
        project.press(.escape)
        project.expect(project.all(RefactoringPreviewOverlay.self).isEmpty)
        project.expect(project.read("a.txt"), "color one\nno match\ncolors and color\n")
        project.expect(editor.text, "color unsaved\ncolor saved\n")

        // A file without its check mark stays as it is.
        try project.click("Replace All…", in: try search(project, "color", "tint"))
        preview = try self.preview(project)
        let box = try row("b.txt", project, preview)
        project.click(at: CGPoint(x: box.minX + 15, y: box.midY))
        project.expect(project.texts(in: preview).contains("3 of 4 selected"))
        try project.click("Apply", in: preview)
        project.expect(project.all(RefactoringPreviewOverlay.self).isEmpty)
        project.expect(project.read("a.txt"), "tint one\nno match\ntints and tint\n")
        project.expect(project.read("b.txt"), "Color two\r\ncolor three\r\n")
        project.expect(project.read(".github/workflows/ci.yml"), "name: tint\n")
        project.expect(project.read("node_modules/pkg/index.txt"), "color\n")
        // The open file changes in its editor, unsaved like the edit before it, and Undo takes it back.
        project.expect(editor.text, "tint unsaved\ntint saved\n")
        project.expect(project.read("open.txt"), "color saved\n")
        editor.undo()
        project.expect(editor.text, "color unsaved\ncolor saved\n")
    }

    @Test(.timeLimit(.minutes(5))) func optionsDecideWhatIsReplaced() throws {
        guard let project = try project() else { return }
        defer { project.close() }
        var overlay = try search(project, "Color", "Tint")
        finds(project, "7 matches", in: overlay)
        try project.click("Match case", in: overlay)
        finds(project, "1 match", in: overlay)
        try project.click("Match case", in: overlay)
        try project.click("Whole words", in: overlay)
        finds(project, "6 matches", in: overlay)
        try project.click("Whole words", in: overlay)

        // Groups of a regular expression, and line endings stay as they are.
        try project.click("Regular expression", in: overlay)
        overlay = try search(project, "(\\w+) (two|three)", "$2-$1")
        finds(project, "2 matches", in: overlay)
        project.press(.return)   // in the field with the replacement
        let preview = try preview(project)
        project.expect(project.texts(in: preview).contains("1 of 1 selected"))
        try project.click("Apply", in: preview)
        project.expect(project.read("b.txt"), "two-Color\r\nthree-color\r\n")

        // An expression that is not finished says so and does nothing.
        overlay = try search(project, "(col", "x")
        finds(project, "This is not a valid regular expression", in: overlay)
        project.expect(project.all(TextButton.self, in: overlay).allSatisfy { !$0.isEnabled })
    }

    /// Another program may change files while the preview is on the screen. The edits no longer fit them.
    @Test(.timeLimit(.minutes(5))) func filesChangedUnderThePreviewAreLeftAlone() throws {
        guard let project = try project() else { return }
        defer { project.close() }
        let editor = try project.show("open.txt")
        try project.click("Replace All…", in: try search(project, "color", "tint"))
        let preview = try preview(project)
        let closed = "first line of somebody else\ncolor one\n", open = "another first line\ncolor saved\n"
        try project.write("a.txt", closed)
        try project.write("open.txt", open)
        let isReloaded = project.run(until: { editor.text == open })
        #expect(isReloaded)
        try project.click("Apply", in: preview)
        project.expect(project.read("a.txt"), closed)
        project.expect(editor.text, open)
        // The others change, and a notification names those that did not.
        project.expect(project.read("b.txt"), "tint two\r\ntint three\r\n")
        project.expect(project.read(".github/workflows/ci.yml"), "name: tint\n")
        project.steps()
        let texts = project.texts().joined(separator: "\n")
        #expect(texts.contains("Replace in files was not applied everywhere"))
        #expect(texts.contains("a.txt changed on disk") && texts.contains("open.txt changed on disk"))
        project.harness.shot("replace-changed")
    }

    /// A file that is open without edits changes in its editor too, also with Windows line endings.
    @Test(.timeLimit(.minutes(5))) func openFileWithoutEditsChangesInItsEditor() throws {
        guard let project = try project() else { return }
        defer { project.close() }
        let editor = try project.show("b.txt")
        try project.click("Replace All…", in: try search(project, "color", "tint"))
        try project.click("Apply", in: try preview(project))
        project.expect(editor.text, "tint two\ntint three\n")
        project.expect(project.read("b.txt"), "Color two\r\ncolor three\r\n")
        project.press(.character("s"), .primary)
        let isSaved = project.run(until: { project.read("b.txt") == "tint two\r\ntint three\r\n" })
        #expect(isSaved)
    }
}
#endif
