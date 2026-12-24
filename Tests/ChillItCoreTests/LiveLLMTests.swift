import ChillItCore
import Foundation
import Synchronization
import Testing

/// Talks to the self-hosted server from the environment (`LLM_URL`, `LLM_API`).
/// Skipped when it is not configured, e.g. on CI. One request at a time: the server limits
/// concurrent requests.
@Suite(.serialized)
struct LiveLLMTests {
    static let env = ProcessInfo.processInfo.environment
    static func profile(_ id: String) -> AIModelProfile {
        var profile = AIModelProfile.defaults.first { $0.id == id }!
        profile.baseURL = "$LLM_URL"
        profile.apiKey = "$LLM_API"
        return profile
    }
    static let configured = !(env["LLM_URL"] ?? "").isEmpty

    private var qwen: AIModelProfile { Self.profile("qwen4-35b-a3b") }

    @Test(.enabled(if: LiveLLMTests.configured))
    func picksModelsByContextLength() async throws {
        let client = AIClient()
        let qwenModel = try await client.resolveModelID(profile: qwen)
        let gemma = Self.profile("gemma4-27b-a4b")
        let gemmaModel = try await client.resolveModelID(profile: gemma)
        #expect(!qwenModel.isEmpty)
        #expect(!gemmaModel.isEmpty)
        #expect(qwenModel != gemmaModel)
    }

    @Test(.enabled(if: LiveLLMTests.configured))
    func streamsChatIncrementally() async throws {
        let started = Date()
        let state = Mutex<(firstDelta: Double?, deltas: Int, done: Double?, text: String, error: String?)>((nil, 0, nil, "", nil))
        let task = AIClient().streamChat(
            profile: qwen,
            messages: [AIChatMessage(role: .user, content: "Count from 1 to 40, one number per line, nothing else.")],
            maxTokens: 400,
            temperature: 0,
            thinking: false
        ) { event in
            let now = Date().timeIntervalSince(started)
            state.withLock { s in
                switch event {
                case .delta(let content, _, _):
                    if s.firstDelta == nil { s.firstDelta = now }
                    s.deltas += 1
                    s.text += content
                case .completed:
                    s.done = now
                case .failed(let message):
                    s.error = message
                    s.done = now
                }
            }
        }
        await task.value
        let result = state.withLock { $0 }
        #expect(result.error == nil, "\(result.error ?? "")")
        #expect(result.text.contains("40"))
        // Streaming, not one block at the end: several deltas, the first well before the last.
        #expect(result.deltas >= 3)
        if let first = result.firstDelta, let done = result.done {
            #expect(done - first > 0.15, "first delta \(first) s, done \(done) s")
        }
    }

    @Test(.enabled(if: LiveLLMTests.configured))
    func inlineCompletionAnswersWithoutThinking() async throws {
        let text = try await AIClient().completeInline(
            profile: qwen,
            fileName: "Math.swift",
            language: "swift",
            prefix: "func add(_ a: Int, _ b: Int) -> Int {\n    ",
            suffix: "\n}\n",
            maxTokens: 64
        )
        #expect(text.contains("a + b") || text.contains("a+b"), "\(text)")
    }

    @Test(.enabled(if: LiveLLMTests.configured))
    func cancellingStopsTheStream() async throws {
        let deltas = Mutex(0)
        let task = AIClient().streamChat(
            profile: qwen,
            messages: [AIChatMessage(role: .user, content: "Write a 500 word story.")],
            maxTokens: 1500,
            thinking: false
        ) { event in
            if case .delta = event { deltas.withLock { $0 += 1 } }
        }
        try await Task.sleep(for: .seconds(1))
        task.cancel()
        let atCancel = deltas.withLock { $0 }
        try await Task.sleep(for: .seconds(1))
        // A few in-flight deltas may still land, but the stream must not keep going.
        #expect(deltas.withLock { $0 } <= atCancel + 3)
    }
}

struct AIContextWindowTests {
    @Test func excerptFollowsTheCursorInLargeFiles() {
        let text = (0..<5_000).map { "line \($0) " + String(repeating: "x", count: 40) }.joined(separator: "\n")
        let deep = AIContextBuilder.clipAround(text, focus: 4_200...4_200, maxBytes: 8_000)
        #expect(deep.text.utf8.count <= 8_000)
        #expect(deep.text.contains("line 4200 "))
        #expect(deep.firstLine > 4_000 && deep.firstLine < 4_200)
        // Context on both sides, roughly even.
        let lines = deep.text.split(separator: "\n").count
        #expect(abs((4_200 - deep.firstLine) - (deep.firstLine + lines - 1 - 4_200)) <= 2)

        let selection = AIContextBuilder.clipAround(text, focus: 10...40, maxBytes: 8_000)
        for line in 10...40 { #expect(selection.text.contains("line \(line) ")) }

        let small = AIContextBuilder.clipAround("a\nb", focus: 1...1, maxBytes: 100)
        #expect(small.text == "a\nb" && small.firstLine == 0)
    }
}

struct AIReindentTests {
    @Test func linesUpGeneratedCodeWithTheTarget() {
        let unindented = "if x {\n    y()\n}"
        #expect(AIContextBuilder.reindent(unindented, baseIndent: "        ") == "        if x {\n            y()\n        }")
        let overIndented = "            a()\n\n            b()"
        #expect(AIContextBuilder.reindent(overIndented, baseIndent: "    ") == "    a()\n\n    b()")
        // Mid-line: the first line continues the current one.
        #expect(AIContextBuilder.reindent("  foo(\n    bar)", baseIndent: "    ", startsMidLine: true) == "foo(\n    bar)")
        #expect(AIContextBuilder.indentation(of: "\t  x") == "\t  ")
    }
}

struct AIMarkdownTests {
    @Test func parsesChatMarkdown() {
        let blocks = AIMarkdown.blocks("## Что делает `CheckEmployee`\n\nБерёт **табельный** номер.\n- первый\n  - вложенный\n2. второй\n\n---\nКонец")
        #expect(blocks == [
            .heading([.plain("Что делает "), .code("CheckEmployee")]),
            .gap,
            .paragraph([.plain("Берёт "), .strong("табельный"), .plain(" номер.")]),
            .listItem(marker: "•", level: 0, [.plain("первый")]),
            .listItem(marker: "•", level: 1, [.plain("вложенный")]),
            .listItem(marker: "2.", level: 0, [.plain("второй")]),
            .gap,
            .paragraph([.plain("Конец")])
        ])
        #expect(AIMarkdown.runs("a *b* c_d e") == [.plain("a b c_d e")])
        #expect(AIMarkdown.runs("x ** y") == [.plain("x ** y")])
        #expect(AIMarkdown.runs("2 * 3 = 6") == [.plain("2 * 3 = 6")])
    }

    /// Gemma aligns list items with three spaces and puts code inside strong text.
    @Test func readsAlignedItemsWithCodeInStrongText() {
        #expect(AIMarkdown.blocks("*   **Расчет (`CalculateDuration`):** минуты\n1.  первый") == [
            .listItem(marker: "•", level: 0, [.strong("Расчет ("), .code("CalculateDuration"), .strong("):"), .plain(" минуты")]),
            .listItem(marker: "1.", level: 0, [.plain("первый")])
        ])
        #expect(AIMarkdown.runs("**`only`**") == [.code("only")])
    }
}
