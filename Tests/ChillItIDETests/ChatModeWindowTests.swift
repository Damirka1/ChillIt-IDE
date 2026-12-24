#if canImport(Network)
import AlloyApp
import AlloyUI
@testable import ChillItCore
@testable import ChillItIDE
import Foundation
import Testing

/// The chat in the middle of the window, with the chats by project beside it.
@MainActor @Suite(.serialized) struct ChatModeWindowTests {
    /// Rewrites app.txt and adds a file, then answers.
    nonisolated static func respond(_ body: String) -> [JSONValue] {
        let talk = body.components(separatedBy: #""tools":["#).first ?? body
        guard body.contains(#""tools":"#), talk.contains("greeting") else { return [FakeAI.text("Just an answer about parsers.")] }
        let done = talk.components(separatedBy: #""role":"tool""#).count - 1
        switch done {
        case 0: return [FakeAI.call("create_file", ["path": "src/greeting.txt", "content": "Hello\nand welcome\n"])]
        case 1: return [FakeAI.call("read_file", ["path": "old.txt"])]
        case 2:
            let id = talk.components(separatedBy: "snapshot_id").last?.components(separatedBy: CharacterSet.alphanumerics.union(["-", "_"]).inverted)
                .first { !$0.isEmpty } ?? ""
            return [FakeAI.call("move_file", ["path": "old.txt", "destination": "new.txt", "snapshot_id": .string(id)])]
        default: return [FakeAI.text("The greeting has a file of its own now, and `old.txt` became `new.txt`.")]
        }
    }

    @Test(.timeLimit(.minutes(5))) func chatsTakeTheEditorsPlace() throws {
        let other = FileManager.default.temporaryDirectory.appendingPathComponent("ChillItIDETests-Weather-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: other) }
        guard let project = try WindowProject({
            try Data("let a = 1\n".utf8).write(to: $0.appendingPathComponent("main.swift"))
            try Data("one\n".utf8).write(to: $0.appendingPathComponent("old.txt"))
        }) else { return }
        defer { project.close() }
        let window = project.window, pane = window.rightPanel.aiPane
        let server = try FakeAI(respond: Self.respond)
        ChatLibraryTests.use(server, agent: true, in: project)
        let editor = try project.show("main.swift")

        project.press(.character("3"), .command, characters: "3")
        project.expect(window.isChatMode)
        project.expect(project.openTabs.isEmpty, "The editor is still there")
        project.expect(project.isShown("Back to the editor"))
        // Below it are only the options, for the agent in two lines.
        project.expect(pane.absoluteFrame.maxY - pane.promptField.absoluteFrame.maxY < 130, "The prompt is not at the bottom")

        // Keys go to the chat even when something gives the hidden editor the focus.
        let input = project.harness.context.inputHandler
        input.becomeFirstResponder(editor)
        project.steps()
        project.expect(input.focusedWidget === pane.promptField)

        pane.sendPrompt("Give the greeting its own file")
        project.expect(project.run(until: { !pane.isStreaming }))
        project.steps()
        let files = window.chatMode.changes.files
        project.expect(files.map(\.path), ["src/greeting.txt", "new.txt"])
        project.expect(files.map(\.kind), [.added, .moved])
        project.expect(files.first?.added ?? 0, 2)
        project.expect(window.chatMode.showsChanges)
        project.harness.shot("chat-mode")

        // A chat of another project brings that project with it and stays on the screen.
        let first = pane.chat.id
        let elsewhere = ChatSession(root: other)
        elsewhere.entries = [AIMessageEntry(isUser: true, turn: UUID(), content: "Will it rain tomorrow?")]
        elsewhere.updateTitle()
        pane.library.add(elsewhere)
        window.chatMode.sidebar.changed()
        project.steps()
        try project.click("Will it rain tomorrow?", in: window.chatMode.sidebar)
        project.expect(project.run(until: { ChatLibrary.key(window.openFolder) == ChatLibrary.key(other) }))
        project.expect(pane.chat.id, elsewhere.id)
        project.expect(!window.chatMode.showsChanges)
        try project.click("Give the greeting its own file", in: window.chatMode.sidebar)
        project.expect(project.run(until: { ChatLibrary.key(window.openFolder) == ChatLibrary.key(project.folder) && !window.isIndexing }))
        project.expect(pane.chat.id, first)

        // Search looks into what was said.
        window.chatMode.sidebar.field.text = "tomorrow rain"
        window.chatMode.sidebar.field.onChange?("tomorrow rain")
        project.steps()
        project.expect(window.chatMode.sidebar.rows.count, 1)
        project.harness.shot("chat-mode-search")
        window.chatMode.sidebar.field.text = ""
        window.chatMode.sidebar.field.onChange?("")
        project.steps()

        // One file is taken back, the other stays.
        let changed = window.chatMode.changes.files
        let greeting = try #require(changed.first)
        pane.undo(greeting)
        project.steps()
        project.expect(project.read("src/greeting.txt") == nil)
        project.expect(window.chatMode.changes.files.map(\.path), ["new.txt"])

        try project.click("Open File", in: window.chatMode.changes)
        project.expect(project.run(until: { window.displayedDocumentURL?.lastPathComponent == "new.txt" }))
        project.expect(!window.isChatMode)
        window.showRightTool(.ai)
        project.steps()
        project.expect(project.isShown("Open in the chat mode"))
    }

    @Test func theListGroupsChatsByProject() {
        let now = Date()
        func chat(_ title: String, _ project: String?, _ age: Double, pinned: Bool = false) -> ChatSummary {
            var chat = ChatSummary(project: project, title: title)
            chat.updated = now.addingTimeInterval(-age)
            chat.isPinned = pinned
            return chat
        }
        let chats = [chat("new", "/work/api", 10), chat("loose", nil, 20), chat("old", "/work/app", 90), chat("kept", "/work/app", 900, pinned: true)]
        func titles(_ collapsed: Set<String> = []) -> [String] {
            ChatListRow.list(chats, open: "/work/app", shown: chats[0].id, collapsed: collapsed, expanded: [], state: { _ in .none }, now: now).map {
                switch $0 {
                case .project(let project): "# " + project.name
                case .chat(let chat): chat.title
                case .more(_, let count): "+\(count)"
                case .note(let note): note
                }
            }
        }
        #expect(titles() == ["# app", "kept", "old", "# api", "new", "# No project", "loose"])
        #expect(titles(["/work/app", ""]) == ["# app", "# api", "new", "# No project"])
        let many = (0..<20).map { chat("c\($0)", "/work/app", Double($0)) }
        let rows = ChatListRow.list(many, open: nil, shown: many[15].id, collapsed: [], expanded: [], state: { _ in .none }, now: now)
        #expect(rows.count == 1 + ChatListRow.limit + 1 + 1 && rows.last == .more(key: "/work/app", count: 11))
    }
}
#endif
