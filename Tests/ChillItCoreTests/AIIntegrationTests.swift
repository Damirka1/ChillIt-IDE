@testable import ChillItCore
import Foundation
import Testing

@Suite("AIIntegrationTests")
struct AIIntegrationTests {
    @Test func activeSelectionForAgent() {
        var ctx = AIEditorContext(fileName: "TestService.cs", relativePath: "Services/TestService.cs",
                                  language: "csharp", fullText: "unselected", cursorLine: 210)
        #expect(ctx.selectedLines == nil)
        #expect(ctx.agentContext(maxBytes: 100).contains("Services/TestService.cs"))
        #expect(!ctx.agentContext(maxBytes: 100).contains("unselected"))
        ctx.selectedText = "привет"
        ctx.selectionStartLine = 210
        ctx.selectionEndLine = 210
        #expect(ctx.selectedLines == "211")
        #expect(ctx.agentContext(maxBytes: 100).contains("привет"))
        #expect(ctx.agentContext(maxBytes: 5).contains("(truncated)"))
        ctx.selectedText = String(repeating: "line\n", count: 8)
        ctx.selectionEndLine = 218
        #expect(ctx.selectedLines == "211–218")
        #expect(ctx.agentContext(maxBytes: 100).contains("211–218"))
    }

    @Test func defaultProfilesIncludeDeepSeekQwenAndGemma() {
        let settings = AISettings()
        #expect(settings.profiles.count == 3)
        #expect(settings.profiles[0].id == "deepseek-flash")
        #expect(settings.profiles[0].contextBadge == "1M")
        #expect(settings.profiles[1].id == "qwen4-35b-a3b")
        #expect(settings.profiles[1].contextWindow == 131_072)
        #expect(settings.profiles[1].contextBadge == "128K")
        #expect(settings.profiles[2].id == "gemma4-27b-a4b")
        #expect(settings.profiles[2].contextWindow == 262_144)
        #expect(settings.profiles[2].contextBadge == "256K")
    }

    @Test func dotEnvParsingAndKeyResolution() {
        let env = DotEnvLoader.parse("""
        # Comment line
        DEEPSEEK_KEY=sk-test-12345
        export CUSTOM_KEY="quoted-value"
        SINGLE='single-quoted'
        EMPTY=
        """)
        #expect(env["DEEPSEEK_KEY"] == "sk-test-12345")
        #expect(env["CUSTOM_KEY"] == "quoted-value")
        #expect(env["SINGLE"] == "single-quoted")
        #expect(env["EMPTY"] == "")

        let deepseek = AIModelProfile.defaults[0]
        #expect(deepseek.resolvedAPIKey(env: env) == "sk-test-12345")

        var blankDeepSeek = deepseek
        blankDeepSeek.apiKey = ""
        #expect(blankDeepSeek.resolvedAPIKey(env: env) == "sk-test-12345")

        var literal = deepseek
        literal.apiKey = "sk-literal"
        #expect(literal.resolvedAPIKey(env: env) == "sk-literal")
    }

    @Test func editorSettingsRoundTripsAISettings() {
        var settings = EditorSettings()
        settings.showAIPanelButton = false
        settings.ai.inlineCompletionEnabled = false
        settings.ai.inlineCompletionDebounceMs = 500
        settings.ai.activeChatProfileID = "gemma4-27b-a4b"
        settings.ai.agentMode = true
        settings.ai.agentAllowProcesses = true
        settings.ai.agentAllowNetwork = true
        settings.ai.agentPlanOnly = true
        var custom = AIModelProfile(
            id: "work-vllm",
            name: "Work vLLM",
            baseURL: "http://10.0.0.5:8000/v1/",
            modelID: "qwen4-35b-a3b",
            contextWindow: 131_072
        )
        custom.normalize()
        #expect(custom.baseURL == "http://10.0.0.5:8000/v1")
        settings.ai.updateProfile(custom)

        let restored = EditorSettings.load(from: settings.encoded())
        #expect(restored.showAIPanelButton == false)
        #expect(restored.ai.inlineCompletionEnabled == false)
        #expect(restored.ai.inlineCompletionDebounceMs == 500)
        #expect(restored.ai.activeChatProfileID == "gemma4-27b-a4b")
        #expect(restored.ai.agentMode == true)
        #expect(restored.ai.agentAllowProcesses == true)
        #expect(restored.ai.agentAllowNetwork == true)
        #expect(restored.ai.agentPlanOnly == true)
        #expect(restored.ai.profiles.contains(where: { $0.id == "work-vllm" }))

        let legacyDecoded = try? JSONDecoder().decode(AISettings.self, from: Data("{}".utf8))
        #expect(legacyDecoded?.agentMode == false)
        #expect(legacyDecoded?.agentAllowProcesses == false)
        #expect(legacyDecoded?.agentAllowNetwork == false)
        #expect(legacyDecoded?.agentPlanOnly == false)
    }

    @Test func activeFileMentionParsesAtQueriesAndIgnoresEmails() {
        let m1 = AIContextBuilder.activeFileMention(in: "@", caret: 1)
        #expect(m1?.range == 0..<1)
        #expect(m1?.query == "")

        let m2 = AIContextBuilder.activeFileMention(in: "fix @Sources/AI", caret: 15)
        #expect(m2?.range == 4..<15)
        #expect(m2?.query == "Sources/AI")

        #expect(AIContextBuilder.activeFileMention(in: "user@example.com", caret: 16) == nil)
        #expect(AIContextBuilder.activeFileMention(in: "fix @foo bar", caret: 12) == nil)
    }

    @Test func buildChatMessagesIncludesAttachedFiles() {
        let messages = AIContextBuilder.buildChatMessages(
            profile: AIModelProfile.defaults[1],
            history: [AIChatMessage(role: .user, content: "Explain @App.swift")],
            editorContext: nil,
            includeFileContext: false,
            attachedFiles: [AIAttachedFile(relativePath: "Sources/App.swift", language: "swift", content: "let x = 42")]
        )
        #expect(messages.first?.role == .system)
        #expect(messages.first?.content.contains("Referenced file: `Sources/App.swift`") == true)
        #expect(messages.first?.content.contains("let x = 42") == true)
    }

    @Test func sseParserHandlesSplitChunksReasoningAndUsage() {
        var parser = AISSEParser()
        let stream = """
        data: {"choices":[{"delta":{"reasoning_content":"think "}}]}

        data: {"choices":[{"delta":{"content":"let x"}}]}

        data: {"choices":[{"delta":{"content":" = 42"}}],"usage":{"prompt_tokens":120,"completion_tokens":8}}

        data: [DONE]

        """
        let bytes = Data(stream.utf8)
        let mid = bytes.count / 2
        let first = parser.feed(bytes[..<mid])
        let second = parser.feed(bytes[mid...])
        let all = first + second

        let reasoning = all.map(\.reasoning).joined()
        let content = all.map(\.content).joined()
        #expect(reasoning == "think ")
        #expect(content == "let x = 42")
        #expect(all.compactMap(\.promptTokens).last == 120)
        #expect(all.compactMap(\.completionTokens).last == 8)
        #expect(all.last?.isDone == true)
    }

    @Test func sanitizeCodeOutputStripsFencesAndOverlaps() {
        let fenced = """
        ```swift
        return a + b
        ```
        """
        #expect(AIContextBuilder.sanitizeCodeOutput(fenced) == "return a + b")

        let overlap = AIContextBuilder.sanitizeCodeOutput(
            "let value = compute(x)",
            prefix: "let value = ",
            suffix: "(x)"
        )
        #expect(overlap == "compute")
    }

    @Test func responseSegmenterSeparatesProseAndCodeBlocks() {
        let md = """
        Here is a fix:

        ```swift
        func greet() -> String { "hi" }
        ```

        Hope that helps!
        """
        let segments = AIContextBuilder.parseResponseSegments(md)
        #expect(segments.count == 3)
        #expect(segments[0] == .text("Here is a fix:"))
        #expect(segments[1] == .code(language: "swift", content: #"func greet() -> String { "hi" }"#))
        #expect(segments[2] == .text("Hope that helps!"))
    }

    @Test func chatContextRespectsLargeModelBudgetsAndTrimsOldHistory() {
        let profile = AIModelProfile(
            id: "small",
            name: "Small",
            baseURL: "http://localhost:8000/v1",
            modelID: "test",
            contextWindow: 4_096,
            maxOutputTokens: 1024
        )
        let history = (0..<20).map { i in
            AIChatMessage(role: i % 2 == 0 ? .user : .assistant, content: String(repeating: "a", count: 2000) + " #\(i)")
        }
        let messages = AIContextBuilder.buildChatMessages(
            profile: profile,
            history: history,
            editorContext: nil,
            includeFileContext: false
        )
        #expect(messages.first?.role == .system)
        #expect(messages.last?.content.hasSuffix("#19") == true)
        #expect(messages.count < history.count + 1)
    }

    @Test func liveDeepSeekAPIProbe() async throws {
        guard ProcessInfo.processInfo.environment["RUN_LIVE_AI_TEST"] == "1" else { return }
        let cwd = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
        let env = DotEnvLoader.load(directories: [cwd])
        let profile = AIModelProfile.defaults[0]
        #expect(!profile.resolvedAPIKey(env: env).isEmpty)

        // 1. Model discovery
        let (models, latencyMs) = try await AIClient.shared.fetchModels(profile: profile, env: env)
        #expect(!models.isEmpty)
        #expect(models.contains(where: { $0.id == "deepseek-flash" }))
        print("LIVE_PROBE models=\(models.map(\.id)) latencyMs=\(latencyMs)")

        // 2. Streaming chat
        let collector = LiveStreamCollector()
        let task = AIClient.shared.streamChat(
            profile: profile,
            messages: [AIChatMessage(role: .user, content: "Reply with exactly: OK_CHILLIT")],
            env: env,
            maxTokens: 64,
            temperature: 0.0
        ) { event in
            collector.record(event)
        }
        await task.value
        let (streamed, metrics, err) = collector.summary()
        #expect(err == nil)
        #expect(streamed.contains("OK_CHILLIT"))
        print("LIVE_PROBE stream=\(streamed.trimmingCharacters(in: .whitespacesAndNewlines)) tok/s=\(String(format: "%.1f", metrics?.tokensPerSecond ?? 0))")

        // 3. Inline code completion
        let completion = try await AIClient.shared.completeInline(
            profile: profile,
            fileName: "Math.swift",
            language: "swift",
            prefix: "func add(_ a: Int, _ b: Int) -> Int {\n    return ",
            suffix: "\n}",
            env: env,
            maxTokens: 32
        )
        #expect(!completion.isEmpty)
        #expect(!completion.contains("```"))
        print("LIVE_PROBE inlineCompletion=\(completion.debugDescription)")
    }
}

private final class LiveStreamCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var text = ""
    private var metrics: AIStreamMetrics?
    private var error: String?

    func record(_ event: AIStreamEvent) {
        lock.lock()
        defer { lock.unlock() }
        switch event {
        case .delta(let content, _, let m):
            text += content
            metrics = m
        case .completed(let m):
            metrics = m
        case .failed(let e):
            error = e
        }
    }

    func summary() -> (String, AIStreamMetrics?, String?) {
        lock.lock()
        defer { lock.unlock() }
        return (text, metrics, error)
    }
}
