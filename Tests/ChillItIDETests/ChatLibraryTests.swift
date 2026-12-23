#if canImport(Network)
import AlloyApp
import AlloyUI
@testable import ChillItCore
@testable import ChillItIDE
import Foundation
import Testing

/// Chats that are kept on disk by project and go on working while another one is shown.
@MainActor @Suite(.serialized) struct ChatLibraryTests {
    static func use(_ server: FakeAI, agent: Bool, in project: WindowProject) {
        let window = project.window
        project.expect(project.run(until: { server.port != 0 }))
        window.settings.ai.enabled = true
        window.settings.ai.agentMode = agent
        window.settings.ai.agentPlanOnly = false
        window.settings.ai.includeActiveFileContext = false
        let id = window.settings.ai.activeChatProfile.id
        if let index = window.settings.ai.profiles.firstIndex(where: { $0.id == id }) {
            window.settings.ai.profiles[index].baseURL = "http://127.0.0.1:\(server.port)/v1"
        }
        window.rightPanel.aiPane.syncSettings(window.settings.ai)
    }

    private func withStore(_ body: (ChatStore) throws -> Void) rethrows {
        let store = ChatStore(root: FileManager.default.temporaryDirectory.appendingPathComponent("chats-" + UUID().uuidString))
        defer { try? FileManager.default.removeItem(at: store.root) }
        try body(store)
    }

    /// Writes the file a request names, then says so.
    nonisolated static func agent(_ body: String) -> [JSONValue] {
        let last = body.range(of: "make ", options: .backwards).map { body[$0.upperBound...].prefix { $0 != " " && $0 != "\\" && $0 != "\"" } } ?? "none.txt"
        guard body.contains(#""tools":"#) else { return [FakeAI.text("Just an answer.")] }
        if body.contains(#""role":"tool""#) { return [FakeAI.text("Wrote the file.")] }
        return [FakeAI.call("create_file", ["path": .string(String(last)), "content": "made by the agent\n"])]
    }

    @Test(.timeLimit(.minutes(5))) func aChatSurvivesARestart() throws {
        try withStore { store in
            guard let project = try WindowProject({ try Data("hello\n".utf8).write(to: $0.appendingPathComponent("a.txt")) }) else { return }
            defer { project.close() }
            let server = try FakeAI(respond: Self.agent)
            let pane = project.window.rightPanel.aiPane
            pane.library.store = store
            Self.use(server, agent: true, in: project)
            project.window.showRightTool(.ai)
            pane.sendPrompt("Please make first.txt now")
            project.expect(project.run(until: { !pane.isStreaming }))
            project.expect(project.read("first.txt"), "made by the agent\n")
            pane.promptField.text = "not sent"
            let id = pane.chat.id
            pane.shutdown()

            // A second window on the same disk is the IDE after a restart.
            let harness = try #require(try WindowHarness(size: WindowProject.size))
            let window = harness.window, next = window.rightPanel.aiPane
            defer { window.shutdown() }
            window.settings.localHistoryEnabled = false
            next.library.store = store
            next.library.load(wake: {})
            window.open(path: project.folder.path)
            let isListed = harness.run(until: { next.library.isLoaded && window.openFolder != nil && !window.isOpening })
            #expect(isListed)
            let titles = next.library.summaries(of: window.openFolder).map(\.title)
            #expect(titles == ["Please make first.txt now"])
            let isOpen = next.openChat(id)
            #expect(isOpen)
            let draft = next.promptField.text
            #expect(draft == "not sent")
            window.showRightTool(.ai)
            harness.shot("chat-restored")

            // The agent still knows what it did, and its change can be taken back.
            window.settings.ai = project.window.settings.ai
            next.syncSettings(window.settings.ai)
            let before = server.received.count
            next.sendPrompt("What did you do?")
            let answered = harness.run(until: { !next.isStreaming })
            #expect(answered)
            let sent = String(server.received.dropFirst(before))
            #expect(sent.contains("make first.txt now") && sent.contains("create_file"))
            let undo = next.chat.undo(next.chat.entries[1].changes)
            #expect(undo.isEmpty)
            #expect(project.read("first.txt") == nil)
        }
    }

    /// Two agents change one project at once: the second in its own copy.
    @Test(.timeLimit(.minutes(5))) func agentsWorkInTheirOwnCopies() throws {
        try withStore { store in
            guard let project = try WindowProject({ folder in
                try Data("hello\n".utf8).write(to: folder.appendingPathComponent("a.txt"))
                for command in [["init", "-q"], ["config", "user.name", "T"], ["config", "user.email", "t@t"], ["config", "commit.gpgsign", "false"],
                                ["add", "-A"], ["commit", "-qm", "first"]] {
                    _ = try ProcessRunner.run("git", command, in: folder)
                }
            }) else { return }
            defer { project.close() }
            let server = try FakeAI(delay: 1.2, respond: Self.agent)
            let window = project.window, pane = window.rightPanel.aiPane
            pane.library.store = store
            Self.use(server, agent: true, in: project)
            window.showRightTool(.ai)
            pane.sendPrompt("Please make first.txt now")
            let first = pane.chat
            pane.newChat()
            project.steps()
            try project.click("Agent", in: pane)
            project.harness.shot("copy-menu")
            try project.click("Agent in its own copy (git worktree)")
            let second = pane.chat
            project.expect(project.run(until: { second.summary.copy != nil }))
            pane.sendPrompt("Please make second.txt now")
            project.expect(first.isStreaming && second.isStreaming)
            project.expect(project.run(until: { !first.isStreaming && !second.isStreaming }))
            project.expect(project.read("first.txt"), "made by the agent\n")
            project.expect(project.read("second.txt") == nil)
            project.steps()
            project.harness.shot("copy-done")

            try project.click("Take the changes into the project")
            project.expect(project.run(until: { project.read("second.txt") != nil }))
            let copy = second.summary.copy?.path ?? ""
            #expect(FileManager.default.fileExists(atPath: copy))
            pane.deleteChat(second.id)
            project.expect(project.run(until: { !FileManager.default.fileExists(atPath: copy) }))
        }
    }

    @Test(.timeLimit(.minutes(5))) func anotherChatWorksInTheBackground() throws {
        try withStore { store in
            guard let project = try WindowProject({ try Data("hello\n".utf8).write(to: $0.appendingPathComponent("a.txt")) }) else { return }
            defer { project.close() }
            let server = try FakeAI(delay: 1.2, respond: Self.agent)
            let pane = project.window.rightPanel.aiPane
            pane.library.store = store
            Self.use(server, agent: true, in: project)
            project.window.showRightTool(.ai)
            pane.sendPrompt("Please make back.txt now")
            let first = pane.chat
            project.steps()

            // A new chat while the first one works, which it would only disturb by writing to the same files.
            pane.newChat()
            project.expect(!pane.isStreaming && first.isStreaming)
            pane.sendPrompt("Please make second.txt now")
            project.expect(!pane.isStreaming)
            project.expect(pane.promptField.text, "Please make second.txt now")
            project.steps()
            project.expect(project.texts(in: pane).contains { $0.contains("is changing this project") })
            project.harness.shot("chat-background-refused")

            // A question that changes nothing may run beside it.
            pane.setAgentMode(false)
            pane.sendPrompt("Just a question")
            project.expect(pane.library.running.count, 2)
            try project.click("Chat history", in: pane)
            project.harness.shot("chat-background-menu")
            project.window.dismissDropdown()

            project.expect(project.run(until: { !first.isStreaming && !pane.isStreaming }))
            project.expect(project.read("back.txt"), "made by the agent\n")
            project.expect(first.summary.isUnread)
            project.expect(project.isShown("Open Chat"))
            project.harness.shot("chat-background-done")
            // The tree shows the file the agent made while nobody looked.
            project.expect(project.run(until: { project.texts().contains("back.txt") }))
            try project.click("Open Chat")
            project.expect(pane.chat === first && !first.summary.isUnread)
            project.expect(project.texts(in: pane).contains("Wrote the file."))
        }
    }

    @Test(.timeLimit(.minutes(5))) func everyProjectHasItsOwnChats() throws {
        try withStore { store in
            guard let project = try WindowProject({ try Data("hello\n".utf8).write(to: $0.appendingPathComponent("a.txt")) }) else { return }
            defer { project.close() }
            let other = FileManager.default.temporaryDirectory.appendingPathComponent("ChillItIDETests-other-" + UUID().uuidString)
            try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: other) }
            try Data("other\n".utf8).write(to: other.appendingPathComponent("b.txt"))
            let server = try FakeAI(delay: 1.5, respond: Self.agent)
            let window = project.window, pane = window.rightPanel.aiPane
            pane.library.store = store
            Self.use(server, agent: true, in: project)
            window.showRightTool(.ai)
            pane.sendPrompt("Please make here.txt now")
            let first = pane.chat
            project.steps()

            // Another folder opens while the agent works: it stays in the project it was started in.
            window.open(path: other.path)
            project.expect(project.run(until: { project.texts().contains("b.txt") }))
            project.expect(pane.chat !== first && pane.chat.isBlank && first.isStreaming)
            project.expect(pane.library.summaries(of: window.openFolder).isEmpty)
            pane.sendPrompt("Please make there.txt now")
            project.expect(pane.isStreaming)
            let second = pane.chat
            project.expect(project.run(until: { !first.isStreaming && !second.isStreaming }))
            project.expect(project.read("here.txt"), "made by the agent\n")
            project.expect(project.read("there.txt") == nil)
            project.expect(FileManager.default.fileExists(atPath: other.appendingPathComponent("there.txt").path))
            project.expect(!FileManager.default.fileExists(atPath: other.appendingPathComponent("here.txt").path))
            project.expect(pane.library.summaries(of: other).map(\.title), ["Please make there.txt now"])
            project.expect(pane.library.summaries(of: project.folder).map(\.title), ["Please make here.txt now"])

            // Back in the first project its chat is on the screen again.
            pane.projectChanged(to: project.folder, chat: first.id)
            project.expect(pane.chat === first)
        }
    }

    @Test(.timeLimit(.minutes(5))) func stopsRenamesAndDeletes() throws {
        try withStore { store in
            guard let project = try WindowProject({ try Data("hello\n".utf8).write(to: $0.appendingPathComponent("a.txt")) }) else { return }
            defer { project.close() }
            let server = try FakeAI(delay: 5, respond: Self.agent)
            let pane = project.window.rightPanel.aiPane
            pane.library.store = store
            Self.use(server, agent: true, in: project)
            project.window.showRightTool(.ai)
            pane.sendPrompt("Please make late.txt now")
            project.steps()
            // Quitting would lose the work, so the window asks.
            project.expect(!project.window.canClose())
            project.steps()
            project.harness.shot("chat-quit")
            project.expect(project.texts().contains { $0.contains("AI Assistant is working") })
            try project.click("Cancel")
            pane.stopStreaming()
            project.expect(!pane.isStreaming)
            project.expect(project.run(until: { pane.library.active.isEmpty }))
            project.expect(pane.chat.entries.last?.steps.filter { $0.id == "stop" }.count, 1)
            let id = pane.chat.id
            pane.renameChat(id, to: "Later")
            project.expect(pane.library.summaries.map(\.title), ["Later"])
            store.flush()
            project.expect(store.summaries().map(\.title), ["Later"])
            pane.deleteChat(id)
            store.flush()
            project.expect(store.summaries().isEmpty)
            project.expect(pane.chat.isBlank && pane.chat.id != id)
        }
    }
}
#endif
