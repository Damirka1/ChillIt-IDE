import Foundation

/// One message of a chat as it is kept on disk.
public struct ChatMessage: Codable, Sendable, Equatable {
    /// A step of the agent's work: what it did and how that ended.
    public struct Step: Codable, Sendable, Equatable {
        public var id: String
        public var text: String
        /// "ok", "note" or "failed: CODE". A chat is never read back in the middle of a step.
        public var state: String

        public init(id: String, text: String, state: String) {
            self.id = id
            self.text = text
            self.state = state
        }
    }

    public var isUser: Bool
    /// A question and everything that answers it.
    public var turn: UUID
    public var date: Date?
    public var content: String
    public var reasoning = ""
    public var error: String?
    /// Project-relative paths attached to the question.
    public var files: [String] = []
    public var task: AIAttachedTask?
    public var metrics: AIStreamMetrics?
    public var isAgent = false
    public var steps: [Step] = []
    public var plan: [AgentPlanStep] = []
    public var changes: [AgentFileChange] = []
    public var images: [String] = []
    /// The changes were taken back, or their contents were too large to keep.
    public var undone = false
    /// The final answer when `content` also has what was said along the way.
    public var answer: String?
    /// The last run of the tests.
    public var check: AgentCheck?

    public init(isUser: Bool, turn: UUID, content: String) {
        self.isUser = isUser
        self.turn = turn
        self.content = content
    }

    /// Tolerates fields added later.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        isUser = try c.decode(Bool.self, forKey: .isUser)
        turn = try c.decode(UUID.self, forKey: .turn)
        date = try? c.decodeIfPresent(Date.self, forKey: .date)
        content = try c.decodeIfPresent(String.self, forKey: .content) ?? ""
        reasoning = try c.decodeIfPresent(String.self, forKey: .reasoning) ?? ""
        error = try c.decodeIfPresent(String.self, forKey: .error)
        files = (try? c.decodeIfPresent([String].self, forKey: .files)) ?? []
        task = try? c.decodeIfPresent(AIAttachedTask.self, forKey: .task)
        metrics = try? c.decodeIfPresent(AIStreamMetrics.self, forKey: .metrics)
        isAgent = try c.decodeIfPresent(Bool.self, forKey: .isAgent) ?? false
        steps = (try? c.decodeIfPresent([Step].self, forKey: .steps)) ?? []
        plan = (try? c.decodeIfPresent([AgentPlanStep].self, forKey: .plan)) ?? []
        changes = (try? c.decodeIfPresent([AgentFileChange].self, forKey: .changes)) ?? []
        images = (try? c.decodeIfPresent([String].self, forKey: .images)) ?? []
        undone = try c.decodeIfPresent(Bool.self, forKey: .undone) ?? false
        answer = try? c.decodeIfPresent(String.self, forKey: .answer)
        check = try? c.decodeIfPresent(AgentCheck.self, forKey: .check)
    }
}

/// What the list of chats shows. Kept in a file of its own, so the list opens without reading whole chats.
public struct ChatSummary: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    /// The project folder (`WorkspacePaths.display`); nil for a chat without one.
    public var project: String?
    public var title: String
    public var created: Date
    public var updated: Date
    /// Answered while the user looked elsewhere.
    public var isUnread = false
    public var isPinned = false
    /// The user named the chat; otherwise the first question does.
    public var isRenamed = false
    /// The agent works in this copy of the project instead of the project itself.
    public var copy: GitCopy?

    public init(id: UUID = UUID(), project: String?, title: String, created: Date = Date()) {
        self.id = id
        self.project = project
        self.title = title
        self.created = created
        updated = created
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        project = try c.decodeIfPresent(String.self, forKey: .project)
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        created = try c.decodeIfPresent(Date.self, forKey: .created) ?? .distantPast
        updated = try c.decodeIfPresent(Date.self, forKey: .updated) ?? created
        isUnread = try c.decodeIfPresent(Bool.self, forKey: .isUnread) ?? false
        isPinned = try c.decodeIfPresent(Bool.self, forKey: .isPinned) ?? false
        isRenamed = try c.decodeIfPresent(Bool.self, forKey: .isRenamed) ?? false
        copy = try c.decodeIfPresent(GitCopy.self, forKey: .copy)
    }
}

/// The contents of a chat: what the user sees and what the model remembers.
public struct ChatContents: Codable, Sendable, Equatable {
    public var messages: [ChatMessage] = []
    public var memory: AgentRunner.Memory?
    /// What was typed and not sent.
    public var draft = ""
    public var draftFiles: [String] = []
    public var agentMode = false
    public var databaseOnly = false

    public init() {}

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        messages = try c.decodeIfPresent([ChatMessage].self, forKey: .messages) ?? []
        memory = try? c.decodeIfPresent(AgentRunner.Memory.self, forKey: .memory)
        draft = try c.decodeIfPresent(String.self, forKey: .draft) ?? ""
        draftFiles = (try? c.decodeIfPresent([String].self, forKey: .draftFiles)) ?? []
        agentMode = try c.decodeIfPresent(Bool.self, forKey: .agentMode) ?? false
        databaseOnly = try c.decodeIfPresent(Bool.self, forKey: .databaseOnly) ?? false
    }

    /// Contents of changed files are kept to undo them later; beyond this the oldest go, and with them the undo.
    static let changeLimit = 8 << 20

    func trimmed(limit: Int = ChatContents.changeLimit) -> ChatContents {
        var copy = self, left = limit
        for index in copy.messages.indices.reversed() where !copy.messages[index].changes.isEmpty {
            let size = copy.messages[index].changes.reduce(0) { $0 + ($1.before?.count ?? 0) + ($1.after?.count ?? 0) }
            if size <= left { left -= size; continue }
            left = 0
            copy.messages[index].undone = true
            copy.messages[index].changes = copy.messages[index].changes.map {
                AgentFileChange(id: $0.id, path: $0.path, movedFrom: $0.movedFrom, before: $0.before.map { _ in Data() },
                                after: $0.after.map { _ in Data() }, diff: $0.diff)
            }
        }
        return copy
    }
}

/// Chats on disk, each in a folder of its own: `summary.json` for the list, `chat.json` with the messages.
/// Several windows can use it at once, because no file is shared between chats.
public final class ChatStore: @unchecked Sendable {
    public let root: URL
    private let queue = DispatchQueue(label: "chillit.chats", qos: .utility)

    public static var defaultRoot: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("ChillItIDE/Chats", isDirectory: true)
    }

    public init(root: URL = ChatStore.defaultRoot) { self.root = root }

    private func folder(_ id: UUID) -> URL { root.appendingPathComponent(id.uuidString.lowercased(), isDirectory: true) }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    /// All chats, the most recently used first. A folder that cannot be read is left out, not deleted.
    public func summaries() -> [ChatSummary] {
        queue.sync {
            let folders = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
            return folders.compactMap { folder -> ChatSummary? in
                guard let data = try? FileIOGate.read(folder.appendingPathComponent("summary.json")) else { return nil }
                return try? Self.decoder.decode(ChatSummary.self, from: data)
            }.sorted { ($0.updated, $0.id.uuidString) > ($1.updated, $1.id.uuidString) }
        }
    }

    public func contents(of id: UUID) -> ChatContents? {
        queue.sync {
            guard let data = try? FileIOGate.read(folder(id).appendingPathComponent("chat.json")) else { return nil }
            return try? Self.decoder.decode(ChatContents.self, from: data)
        }
    }

    /// Writes in the background; `nil` contents leave the messages as they are.
    public func save(_ summary: ChatSummary, _ contents: ChatContents?) {
        queue.async { [self] in
            let folder = folder(summary.id)
            do {
                try createPrivateFolder(folder)
                // The messages first: a summary never points at a chat that is not there.
                if let contents { try write(contents.trimmed(), to: folder.appendingPathComponent("chat.json")) }
                try write(summary, to: folder.appendingPathComponent("summary.json"))
            } catch {
                FileHandle.standardError.write(Data("A chat was not saved: \(error.localizedDescription)\n".utf8))
            }
        }
    }

    public func delete(_ id: UUID) {
        queue.async { [self] in try? FileManager.default.removeItem(at: folder(id)) }
    }

    /// Waits until everything given to `save` and `delete` is on disk.
    public func flush() { queue.sync {} }

    /// Chats whose messages contain every word of `query`, with the line around the first of them.
    public func search(_ query: String, in ids: [UUID], isCancelled: () -> Bool = { false }) -> [(id: UUID, line: String)] {
        let words = query.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        guard let first = words.first else { return [] }
        var found: [(id: UUID, line: String)] = []
        for id in ids {
            if isCancelled() { return found }
            guard let contents = contents(of: id) else { continue }
            for message in contents.messages {
                let text = message.content.lowercased()
                guard words.allSatisfy(text.contains) else { continue }
                found.append((id, Self.line(of: message.content, with: first)))
                break
            }
        }
        return found
    }

    /// The line of `text` with this lowercase word, short enough for a list.
    public static func line(of text: String, with word: String) -> String {
        let line = text.split(whereSeparator: \.isNewline).first { $0.lowercased().contains(word) }
        return String((line ?? "").trimmingCharacters(in: .whitespaces).prefix(160))
    }

    /// Chats hold source code: nobody else on this computer may read them.
    private func createPrivateFolder(_ folder: URL) throws {
        let manager = FileManager.default
        guard !manager.fileExists(atPath: folder.path) else { return }
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        #if !os(Windows)
        for folder in [root, folder] { try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path) }
        #endif
    }

    private func write(_ value: some Encodable, to url: URL) throws {
        try FileIOGate.write(Self.encoder.encode(value), to: url, options: .atomic)
        #if !os(Windows)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        #endif
    }
}
