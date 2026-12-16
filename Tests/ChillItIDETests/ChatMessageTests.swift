#if canImport(Network)
import AlloyApp
import AlloyUI
@testable import ChillItCore
@testable import ChillItIDE
import Foundation
import Testing

/// Copying, editing, asking again and deleting in the AI chat, and selecting its text.
@MainActor @Suite(.serialized) struct ChatMessageTests {
    private func use(_ port: UInt16, agent: Bool, in window: WorkspaceWindow) {
        window.settings.ai.enabled = true
        window.settings.ai.agentMode = agent
        let id = window.settings.ai.activeChatProfile.id
        if let index = window.settings.ai.profiles.firstIndex(where: { $0.id == id }) {
            window.settings.ai.profiles[index].baseURL = "http://127.0.0.1:\(port)/v1"
        }
        window.rightPanel.aiPane.syncSettings(window.settings.ai)
    }

    private func texts(in widget: Widget) -> [TextWidget] {
        ((widget as? TextWidget).map { [$0] } ?? []) + widget.children.flatMap(texts)
    }

    private func find(_ text: String, in pane: AIPane) throws -> TextWidget {
        try #require(texts(in: pane.scroll).last { $0.string == text && !$0.frame.isEmpty })
    }

    private func ask(_ text: String, _ harness: WindowHarness) {
        let pane = harness.window.rightPanel.aiPane
        pane.sendPrompt(text)
        let done = harness.run(until: { !pane.isStreaming })
        #expect(done)
        harness.step()
    }

    private func press(_ harness: WindowHarness, _ point: CGPoint, _ button: PointerEvent.Button = .primary, clicks: Int = 1) {
        harness.context.inputHandler.handlePointerDown(PointerEvent(position: point, button: button, clickCount: clicks),
                                                       viewportSize: CGSize(width: 1500, height: 900))
    }

    private func release(_ harness: WindowHarness, _ point: CGPoint) {
        harness.context.inputHandler.handlePointerUp(PointerEvent(position: point))
        harness.step()
    }

    private func copy(_ harness: WindowHarness) -> String? {
        harness.context.inputHandler.platform.clipboardString = ""
        _ = harness.context.inputHandler.handleKey(KeyEvent(key: .character("c"), modifiers: .primary, characters: "c"))
        return harness.context.inputHandler.platform.clipboardString
    }

    /// A clipboard of the test, so that the user's stays as it is.
    private final class Clipboard: UIPlatformServices {
        var clipboardString: String?
        func setCursor(_ cursor: UICursor) {}
        func setTextInputActive(_ active: Bool) {}
        func openURL(_ url: URL) {}
    }

    @Test(.timeLimit(.minutes(5))) func selectsAndCopies() throws {
        guard let harness = try WindowHarness(size: CGSize(width: 1500, height: 900)) else { return }
        let window = harness.window, pane = window.rightPanel.aiPane
        defer { window.shutdown() }
        harness.context.inputHandler.platform = Clipboard()
        let server = try FakeAI(answer: ["First words here.\n\n- one\n- two\n\n```swift\nif a {\n    b()\n}\n```\nLast words."])
        _ = harness.run(until: { server.port != 0 })
        use(server.port, agent: false, in: window)
        window.showRightTool(.ai)
        harness.step()
        ask("Question", harness)

        // Two clicks take a word.
        let first = try find("First words here.", in: pane).absoluteFrame
        let word = CGPoint(x: first.minX + 45, y: first.minY + 6)
        press(harness, word, clicks: 2)
        release(harness, word)
        let one = copy(harness)
        #expect(one == "words")

        // A drag across a list and a block of code keeps bullets and indentation.
        press(harness, CGPoint(x: first.minX - 2, y: first.minY + 6))
        let last = try find("Last words.", in: pane).absoluteFrame
        let end = CGPoint(x: last.minX + 400, y: last.minY + 6)
        harness.context.inputHandler.handlePointerMoved(PointerEvent(position: end))
        harness.shot("chat-selection")
        release(harness, end)
        let all = copy(harness)
        #expect(all == "First words here.\n\n• one\n• two\n\nif a {\n    b()\n}\n\nLast words.")

        // Nothing moves while the selection stands.
        let sleeps = harness.sleeps()
        #expect(sleeps, "\(harness.wakeReport)")

        press(harness, word, .secondary)
        harness.shot("chat-menu")
        window.dismissDropdown()

        // Typing goes to the prompt.
        _ = harness.context.inputHandler.handleKey(KeyEvent(key: .character("h"), characters: "h"))
        let typed = pane.promptField.text
        #expect(typed == "h")
    }

    @Test(.timeLimit(.minutes(5))) func deletesAndAsksAgain() throws {
        guard let harness = try WindowHarness(size: CGSize(width: 1500, height: 900)) else { return }
        let window = harness.window, pane = window.rightPanel.aiPane
        defer { window.shutdown() }
        let server = try FakeAI(answer: ["Reply"])
        _ = harness.run(until: { server.port != 0 })
        use(server.port, agent: false, in: window)
        window.showRightTool(.ai)
        harness.step()
        ask("Alpha", harness)
        ask("Beta", harness)
        func shown(_ text: String) -> Int { texts(in: pane.scroll).filter { $0.string == text && !$0.frame.isEmpty }.count }

        // The model does not hear about a deleted question.
        pane.deleteMessage(at: 0)
        harness.step()
        var before = server.received.count
        ask("Gamma", harness)
        let third = String(server.received.dropFirst(before))
        let knows = (third.contains("Alpha"), third.contains("Beta"), third.contains("Gamma"))
        #expect(knows == (false, true, true))
        let left = (shown("Alpha"), shown("Beta"), shown("Reply"))
        #expect(left == (0, 1, 2))

        // The last answer again: the same question, once.
        before = server.received.count
        pane.answerAgain(at: 3, anchor: .zero, anchorTop: 0)
        let asked = harness.run(until: { !pane.isStreaming })
        #expect(asked)
        let again = String(server.received.dropFirst(before)).components(separatedBy: "Gamma").count - 1
        #expect(again == 1)
        let same = (shown("Gamma"), shown("Reply"))
        #expect(same == (1, 2))

        // An edited question replaces itself and what follows; the draft comes back when editing is given up.
        pane.promptField.text = "Draft"
        pane.editMessage(at: 0)
        let editing = pane.promptField.text
        #expect(editing == "Beta")
        harness.shot("chat-edit")
        ask("Delta", harness)
        let replaced = (shown("Beta"), shown("Gamma"), shown("Delta"), shown("Reply"))
        #expect(replaced == (0, 0, 1, 1))
        let ended = pane.editingTurn == nil
        #expect(ended)

        // Only the answer goes; the question can be asked again.
        pane.deleteMessage(at: 1)
        harness.step()
        let alone = (shown("Delta"), shown("Reply"))
        #expect(alone == (1, 0))
        pane.answerAgain(at: 0, anchor: .zero, anchorTop: 0)
        _ = harness.run(until: { !pane.isStreaming })
        harness.step()
        let back = shown("Reply")
        #expect(back == 1)
    }

    @Test(.timeLimit(.minutes(5))) func theAgentForgets() throws {
        guard let harness = try WindowHarness(size: CGSize(width: 1500, height: 900)) else { return }
        let window = harness.window, pane = window.rightPanel.aiPane
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("forgets-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { window.shutdown(); try? FileManager.default.removeItem(at: root) }
        window.open(path: root.path)
        let server = try FakeAI(answer: ["Reply"])
        _ = harness.run(until: { server.port != 0 })
        use(server.port, agent: true, in: window)
        window.showRightTool(.ai)
        harness.step()
        ask("Alpha", harness)
        ask("Beta", harness)
        pane.deleteMessage(at: 0)
        let before = server.received.count
        pane.answerAgain(at: 1, anchor: .zero, anchorTop: 0)
        let done = harness.run(until: { !pane.isStreaming })
        #expect(done)
        let request = String(server.received.dropFirst(before))
        let knows = (request.contains("Alpha"), request.components(separatedBy: "Beta").count - 1)
        #expect(knows == (false, 1))
        harness.shot("chat-agent")
    }
}
#endif
