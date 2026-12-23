#if canImport(Network)
import AlloyApp
@testable import ChillItCore
@testable import ChillItIDE
import Foundation
import Network
import Testing

/// Answers every request with one streamed chat completion, on this computer only.
final class FakeAI: @unchecked Sendable {
    private let listener: NWListener
    private let lock = NSLock()
    private var bodies = ""
    var received: String { lock.withLock { bodies } }
    var port: UInt16 { listener.port?.rawValue ?? 0 }

    /// A call of a tool, as a part of an answer.
    static func call(_ name: String, _ arguments: JSONValue, id: String = UUID().uuidString) -> JSONValue {
        ["choices": [["index": 0, "delta": ["tool_calls": [["index": 0, "id": .string(id), "type": "function", "function": [
            "name": .string(name), "arguments": .string(String(decoding: arguments.encoded(), as: UTF8.self))]]]]]]]
    }

    static func text(_ text: String) -> JSONValue { ["choices": [["index": 0, "delta": ["content": .string(text)]]]] }

    /// Answers by what was asked: `respond` gets the body of a request. Each answer comes after `delay` seconds.
    init(delay: Double = 0, respond: @escaping @Sendable (String) -> [JSONValue]) throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { [weak self] connection in
            connection.start(queue: .global())
            self?.read(connection, Data(), { body in
                Self.stream(respond(body).map { String(decoding: $0.encoded(), as: UTF8.self) })
            }, 0, delay)
        }
        listener.start(queue: .global())
    }

    private static func stream(_ parts: [String]) -> String {
        let chunks = parts.map { "data: \($0)\n\n" }.joined() + "data: [DONE]\n\n"
        return "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nContent-Length: \(chunks.utf8.count)\r\nConnection: close\r\n\r\n" + chunks
    }

    init(answer: [String], pause: Double = 0) throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
        let reply = Self.stream(answer.map { String(decoding: Self.text($0).encoded(), as: UTF8.self) })
        listener.newConnectionHandler = { [weak self] connection in
            connection.start(queue: .global())
            self?.read(connection, Data(), { _ in reply }, pause, 0)
        }
        listener.start(queue: .global())
    }

    private func read(_ connection: NWConnection, _ data: Data, _ respond: @escaping @Sendable (String) -> String, _ pause: Double, _ delay: Double) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [weak self] part, _, done, error in
            let all = data + (part ?? Data())
            let text = String(decoding: all, as: UTF8.self)
            let pieces = text.components(separatedBy: "\r\n\r\n")
            let length = pieces[0].lowercased().components(separatedBy: "content-length: ").dropFirst().first
                .flatMap { Int($0.prefix { $0.isNumber }) } ?? 0
            let head = pieces[0].utf8.count + 4
            guard pieces.count > 1, all.count >= head + length else {
                if !done, error == nil { self?.read(connection, all, respond, pause, delay) }
                return
            }
            self?.lock.withLock { self?.bodies += text }
            let models = #"{"object":"list","data":[{"id":"fake","object":"model"}]}"#
            let list = "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: \(models.utf8.count)\r\nConnection: close\r\n\r\n" + models
            if pause > 0, !text.hasPrefix("GET") {
                // The answer comes line by line.
                for (index, line) in respond(pieces[1]).components(separatedBy: "\n\n").enumerated() {
                    DispatchQueue.global().asyncAfter(deadline: .now() + Double(index) * pause) {
                        connection.send(content: Data((line + "\n\n").utf8), completion: .idempotent)
                    }
                }
                return
            }
            let isList = text.hasPrefix("GET")
            DispatchQueue.global().asyncAfter(deadline: .now() + (isList ? 0 : delay)) {
                connection.send(content: Data((isList ? list : respond(pieces.dropFirst().joined(separator: "\r\n\r\n"))).utf8),
                                completion: .contentProcessed { _ in connection.cancel() })
            }
        }
    }

    deinit { listener.cancel() }
}

@MainActor @Suite(.serialized) struct AIWritingTests {
    private func use(_ port: UInt16, in window: WorkspaceWindow) {
        window.settings.ai.enabled = true
        let id = window.settings.ai.activeChatProfile.id
        if let index = window.settings.ai.profiles.firstIndex(where: { $0.id == id }) {
            window.settings.ai.profiles[index].baseURL = "http://127.0.0.1:\(port)/v1"
        }
    }

    @Test(.timeLimit(.minutes(5))) func writesTheCommitMessage() throws {
        guard let harness = try WindowHarness() else { return }
        let window = harness.window
        defer { window.shutdown() }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("writing-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let git = GitClient(root: root)
        try git.git(["init", "-q"])
        try git.git(["config", "user.name", "Tester"])
        try git.git(["config", "user.email", "tester@example.com"])
        try git.git(["commit", "-q", "--allow-empty", "-m", "Begin"])
        try Data("let answer = 42".utf8).write(to: root.appendingPathComponent("a.swift"))
        window.open(path: root.path)
        window.showSidebarTool(.commit)
        let opened = harness.run(until: { window.gitSnapshot != nil && window.commitPane.selectedPaths == ["a.swift"] })
        #expect(opened)
        harness.shot("message-1")

        let server = try FakeAI(answer: ["```\n", "Add the ", "answer\n", "```"])
        let listens = harness.run(until: { server.port != 0 })
        #expect(listens)
        use(server.port, in: window)
        window.commitPane.onWriteMessage("", window.commitPane.selectedPaths)
        let writing = window.commitPane.isWriting
        #expect(writing)
        let done = harness.run(until: { !window.commitPane.isWriting })
        #expect(done)
        let message = window.commitPane.messageField.text
        #expect(message == "Add the answer")
        let asked = server.received.contains("let answer = 42")
        #expect(asked)
        harness.shot("message-2")

        // Nobody answers: what the user typed comes back.
        use(9, in: window)
        window.commitPane.onWriteMessage("My words", ["a.swift"])
        let failed = harness.run(until: { !window.commitPane.isWriting })
        #expect(failed)
        let restored = window.commitPane.messageField.text
        #expect(restored == "My words")
    }

    @Test(.timeLimit(.minutes(5))) func writesTheStandup() throws {
        guard let harness = try WindowHarness(size: CGSize(width: 1500, height: 900)) else { return }
        let window = harness.window
        defer { window.shutdown() }
        window.openOpenProjectTab()
        harness.step()
        window.openProject.showSample(try OPProfile(issuer: nil, server: "https://projects.example", client: "example"), view: .table)
        let server = try FakeAI(answer: ["Today I finish ", "#2015."])
        let listens = harness.run(until: { server.port != 0 })
        #expect(listens)
        use(server.port, in: window)
        window.openProject.presentStandup()
        let view = try #require(window.openProject.standupView)
        view.toggleWriting()
        let done = harness.run(until: { !view.isWriting })
        #expect(done)
        let text = view.message.text
        #expect(text == "Today I finish #2015.")
    }

    @Test(.timeLimit(.minutes(5))) func readingAboveIsNotDisturbed() throws {
        guard let harness = try WindowHarness() else { return }
        let window = harness.window
        defer { window.shutdown() }
        let server = try FakeAI(answer: (1...60).map { "Line \($0) of a long answer.\n\n" }, pause: 0.02)
        _ = harness.run(until: { server.port != 0 })
        use(server.port, in: window)
        window.settings.ai.agentMode = false
        window.showRightTool(.ai)
        harness.step()
        let pane = window.rightPanel.aiPane
        pane.syncSettings(window.settings.ai)
        pane.sendPrompt("Tell me more")
        func end() -> CGFloat { max(0, pane.scroll.effectiveContentHeight - pane.scroll.bounds.height) }
        let long = harness.run(until: { end() > 300 })
        #expect(long)
        let follows = abs(pane.scroll.contentOffset.y - end()) < 2
        #expect(follows)
        // One small step up is enough, and more text does not pull back.
        _ = pane.scroll.scroll(by: CGPoint(x: 0, y: -6))
        let place = pane.scroll.contentOffset.y, height = end()
        let grew = harness.run(until: { end() > height + 100 })
        #expect(grew)
        let stays = abs(pane.scroll.contentOffset.y - place) < 1
        #expect(stays)
        // Nor does the end of the answer.
        let done = harness.run(until: { !pane.isStreaming })
        #expect(done)
        harness.step()
        let still = pane.followsEnd == false && end() - pane.scroll.contentOffset.y > 90
        #expect(still)
        _ = pane.scroll.scroll(by: CGPoint(x: 0, y: 100_000))
        let again = pane.followsEnd
        #expect(again)
    }
}
#endif
