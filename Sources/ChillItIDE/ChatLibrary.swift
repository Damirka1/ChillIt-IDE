import ChillItCore
import Foundation

/// Every chat of the user: the ones on disk by their summaries, the ones opened since the start with everything in
/// them. Several can work at the same time.
final class ChatLibrary {
    /// More would only make each other wait on a local server.
    static let runLimit = 3

    /// nil keeps chats only until the IDE closes (tests, benchmarks, screenshots).
    var store: ChatStore? {
        didSet { if store !== oldValue { stored = [:]; isLoaded = store == nil } }
    }
    /// The list or a chat's state changed.
    var onChange: () -> Void = {}
    /// A deleted chat had its own copy of the project; its agent may still be ending.
    var onDropCopy: (GitCopy, Task<Void, Never>?) -> Void = { _, _ in }

    private var stored: [UUID: ChatSummary] = [:]
    private var sessions: [UUID: ChatSession] = [:]
    private var deleted: Set<UUID> = []
    private(set) var isLoaded = false
    private var isLoading = false
    private let inbox = Inbox()
    private var lastSave = Date.distantPast

    private final class Inbox: @unchecked Sendable {
        private let lock = NSLock()
        private var summaries: [ChatSummary]?
        func put(_ value: [ChatSummary]) { lock.withLock { summaries = value } }
        func take() -> [ChatSummary]? { lock.withLock { defer { summaries = nil }; return summaries } }
    }

    /// Reads the list in the background; `take` picks it up.
    func load(wake: @escaping @Sendable () -> Void) {
        guard let store, !isLoading else { return }
        isLoading = true
        let inbox = inbox
        DispatchQueue.global(qos: .utility).async {
            inbox.put(store.summaries())
            wake()
        }
    }

    func take() {
        takeFound()
        guard let summaries = inbox.take() else { return }
        isLoading = false
        isLoaded = true
        stored = Dictionary(summaries.filter { !deleted.contains($0.id) }.map { ($0.id, $0) }) { first, _ in first }
        onChange()
    }

    // MARK: - Chats

    /// Chats with something in them, the most recently used first.
    var summaries: [ChatSummary] {
        var all = stored
        for session in sessions.values { all[session.id] = session.isBlank ? nil : session.summary }
        return all.values.sorted { ($0.updated, $0.id.uuidString) > ($1.updated, $1.id.uuidString) }
    }

    func summaries(of root: URL?) -> [ChatSummary] {
        let key = Self.key(root)
        return summaries.filter { Self.key($0.project) == key }
    }

    static func key(_ root: URL?) -> String? { key(root.map(WorkspacePaths.display)) }
    static func key(_ path: String?) -> String? { path?.lowercased() }

    /// The opened chat, without reading it from disk.
    func opened(_ id: UUID) -> ChatSession? { sessions[id] }

    func session(_ id: UUID) -> ChatSession? {
        if let session = sessions[id] { return session }
        guard !deleted.contains(id), let store, let contents = store.contents(of: id),
              let summary = stored[id] ?? store.summaries().first(where: { $0.id == id }) else { return nil }
        let session = ChatSession(summary, contents)
        sessions[id] = session
        return session
    }

    func add(_ session: ChatSession) { sessions[session.id] = session }

    /// A chat nobody wrote anything in leaves no trace.
    func dropIfBlank(_ session: ChatSession) {
        guard session.isBlank, !session.isStreaming else { return }
        sessions[session.id] = nil
        if stored.removeValue(forKey: session.id) != nil { store?.delete(session.id) }
    }

    func rename(_ id: UUID, to title: String) {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        change(id) {
            $0.isRenamed = !title.isEmpty
            if !title.isEmpty { $0.title = title }
        }
        if title.isEmpty, let session = session(id) { session.updateTitle(); save(session) }
    }

    func setPinned(_ pinned: Bool, _ id: UUID) { change(id) { $0.isPinned = pinned } }

    func markRead(_ id: UUID) {
        guard (sessions[id]?.summary ?? stored[id])?.isUnread == true else { return }
        change(id) { $0.isUnread = false }
    }

    private func change(_ id: UUID, _ edit: (inout ChatSummary) -> Void) {
        guard var summary = sessions[id]?.summary ?? stored[id] else { return }
        edit(&summary)
        sessions[id]?.summary = summary
        stored[id] = summary
        store?.save(summary, nil)
        onChange()
    }

    func delete(_ id: UUID) {
        let running = sessions[id]?.lastAgentTask, copy = sessions[id]?.summary.copy ?? stored[id]?.copy
        sessions[id]?.stop()
        if let copy { onDropCopy(copy, running) }
        sessions[id] = nil
        stored[id] = nil
        deleted.insert(id)
        store?.delete(id)
        onChange()
    }

    func save(_ session: ChatSession) {
        session.needsSave = false
        guard !session.isBlank, !deleted.contains(session.id) else { return }
        stored[session.id] = session.summary
        store?.save(session.summary, session.contents)
        onChange()
    }

    /// Writes finished answers at once and long ones now and then, so that a crash does not take them all.
    func saveChanged() {
        let isDue = Date().timeIntervalSince(lastSave) > 20
        for session in sessions.values where session.needsSave || (isDue && session.isStreaming) { save(session) }
        if isDue { lastSave = Date() }
    }

    /// The IDE closes: stop everything and wait for the disk.
    func shutdown() {
        for session in sessions.values {
            if session.isStreaming { session.stop() }
            session.runner?.toolbox.processes.stopAll()
            save(session)
        }
        store?.flush()
    }

    // MARK: - Search

    /// Where the words of the last search were found in what was said, by chat.
    private(set) var found: [UUID: String] = [:]
    private let finder = Finder()

    private final class Finder: @unchecked Sendable {
        private let lock = NSLock()
        private var number = 0
        private var result: [UUID: String]?
        func start() -> Int { lock.withLock { number += 1; result = nil; return number } }
        func isCurrent(_ number: Int) -> Bool { lock.withLock { number == self.number } }
        func put(_ found: [UUID: String], _ number: Int) { lock.withLock { if number == self.number { result = found } } }
        func take() -> [UUID: String]? { lock.withLock { defer { result = nil }; return result } }
    }

    /// Looks for chats that say all these words. Opened ones are found at once, the ones on disk a little later.
    func find(_ query: String, wake: @escaping @Sendable () -> Void) {
        let words = query.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        let number = finder.start()
        found = [:]
        guard !words.isEmpty else { return }
        for session in sessions.values {
            guard let text = session.entries.lazy.map(\.content).first(where: { text in
                let text = text.lowercased()
                return words.allSatisfy(text.contains)
            }) else { continue }
            found[session.id] = ChatStore.line(of: text, with: words[0])
        }
        let ids = summaries.map(\.id).filter { sessions[$0] == nil }
        guard let store, !ids.isEmpty else { return }
        let finder = finder
        DispatchQueue.global(qos: .userInitiated).async {
            let matches = store.search(query, in: ids) { !finder.isCurrent(number) }
            finder.put(Dictionary(matches.map { ($0.id, $0.line) }) { first, _ in first }, number)
            wake()
        }
    }

    private func takeFound() {
        guard let more = finder.take() else { return }
        found.merge(more) { first, _ in first }
        onChange()
    }

    // MARK: - Running

    var active: [ChatSession] { sessions.values.filter { $0.isStreaming || $0.isEnding } }

    var running: [ChatSession] {
        sessions.values.filter(\.isStreaming).sorted { $0.streamStartedAt < $1.streamStartedAt }
    }

    /// Why this chat cannot start now; nil when it can. Two agents that write in one folder would overwrite each other.
    func refusal(for session: ChatSession, writes: Bool) -> String? {
        let others = running.filter { $0 !== session }
        if writes, let other = others.first(where: { $0.writesFiles && Self.key($0.workRoot) == Self.key(session.workRoot) }) {
            return L("“\(String(other.summary.title.prefix(40)))” is changing this project. Wait for it, stop it or give this chat its own copy of the project.")
        }
        if others.count >= Self.runLimit { return L("\(others.count) chats are working already. Wait for one of them or stop it.") }
        return nil
    }
}

extension ChatSummary {
    /// How long ago the chat was used, in a few characters.
    func age(now: Date = Date()) -> String {
        let seconds = max(0, now.timeIntervalSince(updated))
        switch seconds {
        case ..<60: return L("now")
        case ..<3600: return L("\(Int(seconds / 60)) min")
        case ..<86_400: return L("\(Int(seconds / 3600)) h")
        case ..<(7 * 86_400): return L("\(Int(seconds / 86_400)) d")
        default:
            let parts = Calendar.current.dateComponents([.year, .month, .day], from: updated)
            let isThisYear = parts.year == Calendar.current.component(.year, from: now)
            let day = String(format: "%02d.%02d", parts.day ?? 0, parts.month ?? 0)
            return isThisYear ? day : day + String(format: ".%02d", (parts.year ?? 0) % 100)
        }
    }
}
