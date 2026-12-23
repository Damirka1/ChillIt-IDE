@testable import ChillItCore
import Foundation
import Testing

@Suite struct ChatStoreTests {
    private func withStore(_ body: (ChatStore) throws -> Void) rethrows {
        let store = ChatStore(root: FileManager.default.temporaryDirectory.appendingPathComponent("chats-" + UUID().uuidString))
        defer { try? FileManager.default.removeItem(at: store.root) }
        try body(store)
    }

    private func contents(_ texts: [String]) -> ChatContents {
        var contents = ChatContents()
        contents.messages = texts.enumerated().map { ChatMessage(isUser: $0.offset % 2 == 0, turn: UUID(), content: $0.element) }
        return contents
    }

    @Test func keepsEverythingOfAChat() throws {
        try withStore { store in
            var chat = contents(["Fix the total", "Done"])
            chat.messages[1].isAgent = true
            chat.messages[1].steps = [.init(id: "1", text: "read_file a.swift", state: "ok")]
            chat.messages[1].plan = [AgentPlanStep(step: "Read", status: .inProgress)]
            chat.messages[1].changes = [AgentFileChange(id: "c", path: "a.swift", movedFrom: nil, before: nil, after: Data("x".utf8), diff: "+x")]
            chat.memory = .init(transcript: [AgentMessage(role: .assistant, content: "", toolCalls: [AgentToolCall(id: "1", name: "read_file", arguments: "{}")])],
                                turns: [.init(id: UUID(), start: 0)])
            chat.draft = "and then"
            chat.agentMode = true
            var summary = ChatSummary(project: "/work/shop", title: "Fix the total")
            summary.isPinned = true
            store.save(summary, chat)
            store.flush()
            #expect(store.contents(of: summary.id) == chat)
            let read = try #require(store.summaries().first)
            #expect(read.id == summary.id && read.project == "/work/shop" && read.isPinned && !read.isUnread)

            // Only the list changes: the messages stay.
            summary.title = "Totals"
            store.save(summary, nil)
            #expect(store.summaries().map(\.title) == ["Totals"])
            #expect(store.contents(of: summary.id) == chat)
            store.delete(summary.id)
            #expect(store.summaries().isEmpty && store.contents(of: summary.id) == nil)
        }
    }

    @Test func listsTheLastUsedFirstAndSkipsBrokenOnes() throws {
        try withStore { store in
            for (index, title) in ["old", "new", "middle"].enumerated() {
                var summary = ChatSummary(project: nil, title: title)
                summary.updated = Date(timeIntervalSince1970: [100, 300, 200][index])
                store.save(summary, contents([title]))
            }
            store.flush()
            let broken = store.root.appendingPathComponent("broken")
            try FileManager.default.createDirectory(at: broken, withIntermediateDirectories: true)
            try Data("{".utf8).write(to: broken.appendingPathComponent("summary.json"))
            #expect(store.summaries().map(\.title) == ["new", "middle", "old"])
            #expect(FileManager.default.fileExists(atPath: broken.path))
        }
    }

    @Test func findsEveryWordInAMessage() throws {
        try withStore { store in
            let first = ChatSummary(project: nil, title: "a"), second = ChatSummary(project: nil, title: "b")
            store.save(first, contents(["Как починить скидку?", "Look at\n  Discount.swift, line 4"]))
            store.save(second, contents(["Discount rules"]))
            let ids = [first.id, second.id]
            #expect(store.search("discount", in: ids).map(\.id) == ids)
            #expect(store.search("LINE discount", in: ids).map(\.line) == ["Discount.swift, line 4"])
            #expect(store.search("СКИДКУ", in: ids).map(\.id) == [first.id])
            #expect(store.search("  ", in: ids).isEmpty)
        }
    }

    #if !os(Windows)
    @Test func nobodyElseReadsThem() throws {
        try withStore { store in
            let summary = ChatSummary(project: nil, title: "a")
            store.save(summary, contents(["secret"]))
            store.flush()
            let folder = store.root.appendingPathComponent(summary.id.uuidString.lowercased())
            func mode(_ url: URL) throws -> Int? {
                try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
            }
            let modes = try [store.root, folder, folder.appendingPathComponent("chat.json")].map(mode)
            #expect(modes == [0o700, 0o700, 0o600])
        }
    }
    #endif

    /// Undo needs the old files, but a chat must not grow without an end.
    @Test func dropsTheOldestFileContentsFirst() {
        var chat = contents(["a", "b", "c"])
        for index in 0..<3 {
            chat.messages[index].changes = [AgentFileChange(id: "\(index)", path: "f", movedFrom: nil, before: Data(count: 40), after: nil, diff: "-")]
        }
        let kept = chat.trimmed(limit: 90)
        #expect(kept.messages.map(\.undone) == [true, false, false])
        #expect(kept.messages[0].changes[0].before == Data() && kept.messages[0].changes[0].kind == "deleted")
        #expect(kept.messages[1].changes == chat.messages[1].changes)
    }

    @Test func forgetsARequestWithItsAnswer() {
        let ids = [UUID(), UUID(), UUID()]
        var memory = AgentRunner.Memory(transcript: ["1", "1a", "2", "2a", "2b", "3"].map { AgentMessage(role: .user, content: $0) },
                                        turns: [.init(id: ids[0], start: 0), .init(id: ids[1], start: 2), .init(id: ids[2], start: 5)])
        memory.forget([ids[1]])
        #expect(memory.transcript.map(\.content) == ["1", "1a", "3"])
        #expect(memory.turns == [.init(id: ids[0], start: 0), .init(id: ids[2], start: 2)])
    }

    @Test func readsAChatOfAnOlderVersion() throws {
        let old = try JSONDecoder().decode(ChatContents.self, from: Data(#"{"messages":[{"isUser":true,"turn":"\#(UUID().uuidString)","content":"hi"}]}"#.utf8))
        #expect(old.messages.first?.content == "hi" && old.memory == nil && !old.agentMode)
    }
}
