#if canImport(Network)
import AlloyApp
@testable import ChillItCore
@testable import ChillItIDE
import Testing

@MainActor @Suite(.serialized) struct DatabaseChatTests {
    @Test(.timeLimit(.minutes(2))) func databaseDraftIsIsolatedAndWaitsForReview() throws {
        guard let harness = try WindowHarness() else { return }
        let window = harness.window
        defer { window.shutdown() }
        let server = try FakeAI(answer: ["OK"])
        guard harness.run(until: { server.port != 0 }) else {
            Issue.record("Local test AI did not start")
            return
        }
        var settings = window.settings.ai
        settings.enabled = true
        settings.agentMode = true
        settings.includeActiveFileContext = true
        let id = settings.activeChatProfile.id
        let index = try #require(settings.profiles.firstIndex { $0.id == id })
        settings.profiles[index].baseURL = "http://127.0.0.1:\(server.port)/v1"
        window.showRightTool(.ai)
        let pane = window.rightPanel.aiPane
        pane.syncSettings(settings)
        pane.focusComposer(prefill: "unrelated-draft")
        let prepared = pane.prepareDatabasePrompt("SQL draft")
        #expect(prepared)
        #expect(!pane.agentMode)
        #expect(!pane.isStreaming)
        #expect(pane.promptField.text == "SQL draft")
        pane.contextProvider = {
            AIEditorContext(fileName: "private.swift", relativePath: "private.swift",
                            language: "swift", fullText: "active-editor-secret", cursorLine: 0)
        }
        pane.syncSettings(settings)
        #expect(!pane.agentMode)
        #expect(server.received.isEmpty)
        pane.sendPrompt("reviewed-query")
        let replaced = pane.prepareDatabasePrompt("other query")
        #expect(!replaced)
        let finished = harness.run(until: { !pane.isStreaming })
        #expect(finished)
        #expect(server.received.contains("reviewed-query"))
        #expect(!server.received.contains("unrelated-draft"))
        #expect(!server.received.contains("active-editor-secret"))
    }
}
#endif
