#if os(macOS)
import AlloyApp
import AlloyUI
@testable import ChillItCore
@testable import ChillItIDE
import Foundation
import Testing

/// Closing a tab or the window must not lose what is not saved, nor ask without a reason.
@MainActor @Suite(.serialized) struct CloseWindowTests {
    private func project() throws -> WindowProject? {
        try WindowProject { folder in
            for name in ["a.txt", "b.txt", "c.txt"] {
                try FileIOGate.write(Data("\(name)\n".utf8), to: folder.appendingPathComponent(name))
            }
        }
    }

    /// Presses the cross of a tab, or the dot that stands in its place while the file is unsaved.
    private func pressCross(_ name: String, _ project: WindowProject) throws {
        let bar = try #require(project.all(EditorTabBar.self).first { $0.tabs.contains { $0.title == name } })
        var chip: Widget = try #require(project.all(TextWidget.self, in: bar).first { $0.string == name })
        while let parent = chip.parent, !String(describing: type(of: chip)).contains("Chip") { chip = parent }
        let frame = chip.absoluteFrame
        project.click(at: CGPoint(x: frame.maxX - 13, y: frame.midY))
    }

    private func isAsking(_ project: WindowProject) -> Bool { project.window.confirmOverlay != nil }

    /// Closes the window like the host does; counts how often it really goes.
    private final class Quits { var count = 0 }
    private func host(_ project: WindowProject) -> Quits {
        let quits = Quits(), context = project.harness.context
        context.shouldClose = { [weak window = project.window] in window?.canClose() ?? true }
        context.onRequestQuit = { quits.count += 1 }
        return quits
    }

    @Test(.timeLimit(.minutes(5))) func tabWithUnsavedEditsAsks() throws {
        guard let project = try project() else { return }
        defer { project.close() }
        try project.show("a.txt")
        try project.show("b.txt")
        project.expect(project.openTabs.suffix(2) == ["a.txt", "b.txt"])
        try pressCross("b.txt", project)
        project.expect(!isAsking(project))
        project.expect(project.openTabs.last, "a.txt")

        let editor = try project.show("a.txt")
        try project.type("edit ")
        try pressCross("a.txt", project)
        project.expect(isAsking(project))
        project.harness.shot("close-tab")
        let question = try #require(project.all(ConfirmOverlay.self).first)
        project.expect(project.texts(in: question).contains("Save changes before closing?"))
        project.expect(project.texts(in: question).contains("a.txt"))
        // What is typed now belongs to the question, not to the editor behind it.
        project.press(.character("x"), characters: "x")
        project.press(.backspace)
        project.expect(editor.text, "edit a.txt\n")
        project.press(.escape)
        project.expect(!isAsking(project))
        project.expect(project.openTabs.last, "a.txt")
        project.expect(editor.text, "edit a.txt\n")

        // Enter is the main answer: the file is written and then its tab closes.
        try pressCross("a.txt", project)
        project.press(.return)
        let isClosed = project.run(until: { !project.openTabs.contains("a.txt") })
        #expect(isClosed)
        project.expect(project.read("a.txt"), "edit a.txt\n")

        try project.show("c.txt")
        try project.type("lost ")
        try pressCross("c.txt", project)
        try project.click("Don't Save")
        project.expect(!project.openTabs.contains("c.txt"))
        project.expect(project.read("c.txt"), "c.txt\n")
    }

    @Test(.timeLimit(.minutes(5))) func windowAsksOnceForAllFiles() throws {
        guard let project = try project() else { return }
        defer { project.close() }
        let quits = host(project), context = project.harness.context
        for name in ["a.txt", "b.txt"] {
            try project.show(name)
            try project.type("edit ")
        }
        try project.show("c.txt")
        context.closeWindow()
        project.steps()
        project.expect(isAsking(project))
        project.harness.shot("close-window")
        let question = try #require(project.all(ConfirmOverlay.self).first)
        project.expect(project.texts(in: question).contains("a.txt\nb.txt"))
        // A second press of the red button does not get past the question.
        context.closeWindow()
        project.steps()
        #expect(quits.count == 0)
        project.expect(project.all(ConfirmOverlay.self).count, 1)
        try project.click("Cancel")
        project.steps()
        #expect(quits.count == 0)
        project.expect(project.read("a.txt"), "a.txt\n")

        context.closeWindow()
        try project.click("Save All")
        let isClosed = project.run(until: { quits.count > 0 })
        #expect(isClosed)
        project.steps()
        #expect(quits.count == 1)
        project.expect(project.read("a.txt"), "edit a.txt\n")
        project.expect(project.read("b.txt"), "edit b.txt\n")
        // The status bar goes on about the file on the screen, not about the last one written.
        let bar = try #require(project.all(ChillStatusBar.self).first)
        project.expect(project.texts(in: bar).contains("c.txt") && !project.texts(in: bar).contains("b.txt"))
        // Nothing is left to ask about.
        context.closeWindow()
        #expect(quits.count == 2)
    }

    @Test(.timeLimit(.minutes(5))) func windowClosesWithoutSavingWhenToldTo() throws {
        guard let project = try project() else { return }
        defer { project.close() }
        let quits = host(project)
        try project.show("a.txt")
        try project.type("lost ")
        project.harness.context.closeWindow()
        try project.click("Don't Save")
        #expect(quits.count == 1)
        project.expect(project.read("a.txt"), "a.txt\n")
    }

    @Test(.timeLimit(.minutes(5))) func autoSaveWritesWithoutAsking() throws {
        guard let project = try project() else { return }
        defer { project.close() }
        let quits = host(project)
        project.window.settings.autoSave = .afterDelay
        project.window.settings.autoSaveDelay = 5
        try project.show("a.txt")
        try project.type("edit ")
        project.harness.context.closeWindow()
        project.expect(!isAsking(project))
        let isClosed = project.run(until: { quits.count > 0 }, limit: 4)
        #expect(isClosed)
        project.expect(project.read("a.txt"), "edit a.txt\n")
    }

    /// Someone else wrote the file meanwhile: saving would overwrite that, so the window stays.
    @Test(.timeLimit(.minutes(5))) func windowStaysWhenAFileCannotBeSaved() throws {
        guard let project = try project() else { return }
        defer { project.close() }
        let quits = host(project)
        let editor = try project.show("a.txt")
        try project.type("mine ")
        try project.write("a.txt", "theirs\n")
        project.harness.context.closeWindow()
        try project.click("Save")
        let isQuit = project.run(until: { quits.count > 0 }, limit: 2)
        #expect(!isQuit)
        project.expect(project.read("a.txt"), "theirs\n")
        project.expect(editor.text, "mine a.txt\n")
        project.expect(project.openTabs.contains("a.txt"))
        project.expect(!project.texts().contains("Saving a.txt…"))
        project.harness.shot("close-failed")
        // The failed attempt is over: a later save must not close the window by itself.
        try project.write("a.txt", "a.txt\n")
        let quitsLater = project.run(until: { quits.count > 0 }, limit: 2)
        #expect(!quitsLater)
    }
}
#endif
