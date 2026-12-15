@testable import ChillItCore
import Foundation
import Testing

struct AgentToolsTests {
    private func toolbox(_ files: [String: String]) throws -> (AgentToolbox, URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("agent-tools-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        for (path, content) in files {
            let url = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(content.utf8).write(to: url)
        }
        return (AgentToolbox(root: root), root)
    }

    private func call(_ name: String, _ arguments: JSONValue) -> AgentToolCall {
        AgentToolCall(id: "c1", name: name, arguments: String(decoding: arguments.encoded(), as: UTF8.self))
    }

    @Test func assemblesStreamedToolCalls() {
        var assembler = AgentStreamAssembler()
        let lines = [
            #"data: {"choices":[{"delta":{"reasoning_content":"Let me read."}}]}"#,
            #"data: {"choices":[{"delta":{"tool_calls":[{"index":0,"id":"call_a","type":"function","function":{"name":"read_file","arguments":""}}]}}]}"#,
            #"data: {"choices":[{"delta":{"tool_calls":[{"index":0,"function":{"arguments":"{\"path\": \"a."}}]}}]}"#,
            #"data: {"choices":[{"delta":{"tool_calls":[{"index":0,"function":{"arguments":"txt\"}"}}]}}]}"#,
            #"data: {"choices":[{"delta":{"tool_calls":[{"index":1,"id":"call_b","function":{"name":"git_status","arguments":"{}"}}]},"finish_reason":"tool_calls"}]}"#,
            #"data: {"choices":[],"usage":{"prompt_tokens":120,"completion_tokens":30}}"#,
            "data: [DONE]"
        ]
        var events: [AgentModelEvent] = []
        for line in lines { events += assembler.feed(Data((line + "\n\n").utf8)) }
        let reply = assembler.finish()
        #expect(assembler.isDone)
        #expect(reply.reasoning == "Let me read.")
        #expect(reply.toolCalls == [AgentToolCall(id: "call_a", name: "read_file", arguments: #"{"path": "a.txt"}"#),
                                    AgentToolCall(id: "call_b", name: "git_status", arguments: "{}")])
        #expect(reply.finishReason == "tool_calls")
        #expect(reply.promptTokens == 120)
        #expect(events.contains(.toolCallDraft(index: 0, name: "read_file", arguments: #"{"path": "a."#)))
        #expect(AgentRunner.draftTarget(#"{"content": "x \"path\": \"no\"", "path": "src/a.swift""#) == "src/a.swift")
    }

    @Test func validatesArgumentsWithHints() async throws {
        let (tools, root) = try toolbox(["a.txt": "hello\n"])
        defer { try? FileManager.default.removeItem(at: root) }
        let all = AgentPermissions(mode: .changes)
        let unknown = await tools.execute(call("read_file", ["path": "a.txt", "line": 3]), permissions: all, offered: nil)
        #expect(unknown.errorCode == "INVALID_ARGUMENTS")
        #expect(unknown.recovery?.contains("start_line") == true)
        let quoted = await tools.execute(call("read_file", ["path": "a.txt", "start_line": "2"]), permissions: all, offered: nil)
        #expect(quoted.errorMessage?.contains("integer") == true)
        // Gemma sent plan steps as plain strings; the hint shows the object it should have been.
        let plan = await tools.execute(call("update_plan", ["steps": ["Read the file"]]), permissions: all, offered: nil)
        #expect(plan.recovery?.contains(#""step":"Read the file""#) == true)
        let bad = await tools.execute(AgentToolCall(id: "x", name: "read_file", arguments: "{path: a}"), permissions: all, offered: nil)
        #expect(bad.errorCode == "INVALID_ARGUMENTS")
    }

    @Test func refusesWhatTheTurnDoesNotAllow() async throws {
        let (tools, root) = try toolbox(["a.txt": "hello\n"])
        defer { try? FileManager.default.removeItem(at: root) }
        let plan = AgentPermissions(mode: .plan, allowProcesses: true, allowNetwork: false)
        let create = await tools.execute(call("create_file", ["path": "b.txt", "content": "x"]), permissions: plan, offered: nil)
        #expect(create.errorCode == "PERMISSION_DENIED")
        let run = await tools.execute(call("run_process", ["argv": ["git", "status"]]), permissions: plan, offered: nil)
        #expect(run.errorCode == "PERMISSION_DENIED")
        let web = await tools.execute(call("web_search", ["query": "swift"]), permissions: plan, offered: nil)
        #expect(web.errorCode == "PERMISSION_DENIED")
        let outside = await tools.execute(call("read_file", ["path": "a.txt"]), permissions: plan, offered: ["list_files"])
        #expect(outside.errorCode == "TOOL_NOT_IN_PROFILE")
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("b.txt").path))
    }

    @Test func editsThroughToolsAndPlans() async throws {
        let (tools, root) = try toolbox(["src/app.py": "def main():\n    print('hi')\n"])
        defer { try? FileManager.default.removeItem(at: root) }
        let all = AgentPermissions(mode: .changes, allowProcesses: true)
        let read = await tools.execute(call("read_file", ["path": "src/app.py"]), permissions: all, offered: nil)
        let snapshot = try #require(read.data["snapshot_id"]?.stringValue)
        let edit = await tools.execute(call("replace_text", ["path": "src/app.py", "snapshot_id": .string(snapshot),
                                                             "old_text": "print('hi')", "new_text": "print('hello')"]), permissions: all, offered: nil)
        #expect(edit.ok)
        #expect(edit.change?.kind == "edited")
        #expect(edit.data["diff"]?.stringValue?.contains("+    print('hello')") == true)
        let search = await tools.execute(call("search_text", ["query": "hello", "glob": "*.py"]), permissions: all, offered: nil)
        #expect(search.data["matches"]?.arrayValue?.first?["path"]?.stringValue == "src/app.py")
        let symbols = await tools.execute(call("find_symbols", ["query": "main"]), permissions: all, offered: nil)
        #expect(symbols.data["symbols"]?.arrayValue?.first?["line"]?.intValue == 1)
        let plan = await tools.execute(call("update_plan", ["steps": [["step": "Edit", "status": "done"], ["step": "Check", "status": "in_progress"]]]),
                                       permissions: all, offered: nil)
        #expect(plan.data["next"]?.stringValue == "Check")
        #expect(tools.plan.count == 2)
        let process = await tools.execute(call("run_process", ["argv": ["git", "--version"]]), permissions: all, offered: nil)
        #expect(process.data["exit_code"]?.intValue == 0)
        #expect(process.data["output"]?.stringValue?.contains("git version") == true)
        let map = try #require(tools.project.projectMap())
        #expect(map.contains("app.py — def main:1"))
    }

    @Test func largeResultsBecomeArtifacts() async throws {
        let line = String(repeating: "x", count: 300)
        let (tools, root) = try toolbox(["big.txt": (1...200).map { "\(line) \($0)" }.joined(separator: "\n")])
        defer { try? FileManager.default.removeItem(at: root) }
        let all = AgentPermissions()
        let search = await tools.execute(call("search_text", ["query": "xxx", "limit": 200]), permissions: all, offered: nil)
        let id = try #require(search.data["artifact_id"]?.stringValue)
        #expect(search.truncated)
        let found = await tools.execute(call("read_artifact", ["artifact_id": .string(id), "query": "x 150"]), permissions: all, offered: nil)
        #expect(found.data["matches"]?.arrayValue?.isEmpty == false)
        let page = await tools.execute(call("read_artifact", ["artifact_id": .string(id), "offset": 0, "limit": 100]), permissions: all, offered: nil)
        #expect(page.data["next_offset"]?.intValue == 100)
    }

    @Test func picksProfilesBySize() {
        #expect(AgentProfile.resolve(modelID: "gemma-4-e4b-it") == .compact)
        #expect(AgentProfile.resolve(modelID: "qwen2.5-coder-7b") == .compact)
        #expect(AgentProfile.resolve(modelID: "gemma-4-26b-a4b") == .full)
        #expect(AgentProfile.resolve(modelID: "aurora", displayName: "Qwen 35B-A3B") == .full)
        #expect(AgentProfile.resolve(modelID: "aurora") == .full)
        #expect(AgentProfile.recommendedSampling(modelID: "nova", displayName: "Gemma 4")?.topK == 64)
    }

    @Test func webGuardsAndParsing() {
        #expect(AgentWeb.isNonPublic([127, 0, 0, 1]))
        #expect(AgentWeb.isNonPublic([192, 168, 1, 10]))
        #expect(AgentWeb.isNonPublic([100, 64, 0, 1]))
        #expect(!AgentWeb.isNonPublic([8, 8, 8, 8]))
        #expect(AgentWeb.isNonPublic([UInt8](repeating: 0, count: 15) + [1]))
        #expect(!AgentWeb.isNonPublic([0x26, 0x06, 0x47, 0x00] + [UInt8](repeating: 0, count: 12)))
        let html = """
        <div class="result"><a rel="nofollow" class="result__a" href="//duckduckgo.com/l/?uddg=https%3A%2F%2Fswift.org%2Fdocs&amp;rut=x">Swift &amp; <b>Docs</b></a>
        <a class="result__snippet" href="x">The <b>Swift</b> language guide.</a></div>
        """
        let hits = AgentWeb.parseResults(html)
        #expect(hits == [AgentWeb.SearchHit(title: "Swift & Docs", url: "//duckduckgo.com/l/?uddg=https%3A%2F%2Fswift.org%2Fdocs&rut=x", snippet: "The Swift language guide.")])
        #expect(AgentWeb.resultURL(hits[0].url, base: URL(string: "https://html.duckduckgo.com/html/")!)?.absoluteString == "https://swift.org/docs")
        let page = AgentWeb.htmlText("<html><title>T</title><script>var x=1</script><p>One</p><p>Two &mdash; three</p></html>")
        #expect(page.title == "T")
        #expect(page.text == "One\nTwo — three")
    }

    @Test func globsMatchNamesAndPaths() {
        #expect(AgentProject.matches("src/a/b.py", glob: "*.py"))
        #expect(!AgentProject.matches("src/a/b.py", glob: "src/*.py"))
        #expect(AgentProject.matches("src/a/b.py", glob: "src/**/*.py"))
        #expect(AgentProject.matches("x.ts", glob: "*.{ts,tsx}"))
    }

    @Test func decodesImageResponses() throws {
        let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 13, 0x49, 0x48, 0x44, 0x52, 0, 0, 4, 0, 0, 0, 2, 0])
        let body = JSONValue.object(["data": [["b64_json": .string(png.base64EncodedString())]]]).encoded()
        let image = try AgentImageService.decode(body)
        #expect(image.mimeType == "image/png")
        #expect(AgentImageService.pngSize(image.bytes)! == (1024, 512))
        #expect(throws: AgentToolError.self) { try AgentImageService.decode(JSONValue.object(["data": [["url": "https://x/y.png"]]]).encoded()) }
    }
}
