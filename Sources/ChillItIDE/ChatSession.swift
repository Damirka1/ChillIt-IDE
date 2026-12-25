import ChillItCore
import Foundation

/// A message of a chat while the IDE runs.
struct AIMessageEntry {
    let isUser: Bool
    /// A question and everything that answers it.
    let turn: UUID
    /// What was attached to the question, to send it again.
    var files: [AIFileCandidate] = []
    var task: AIAttachedTask?
    var content: String
    var reasoning = ""
    var metrics: AIStreamMetrics?
    var error: String?
    var isAgent = false
    var steps: [AgentStepRow] = []
    var plan: [AgentPlanStep] = []
    var changes: [AgentFileChange] = []
    var images: [URL] = []
    var undone = false
    var round = 0
    /// The call being written right now.
    var draft = ""
    var question: String?
    /// The final answer when `content` also has what was said along the way.
    var answer: String?
    var check: AgentCheck?
    var date = Date()

    init(isUser: Bool, turn: UUID, files: [AIFileCandidate] = [], task: AIAttachedTask? = nil, content: String) {
        self.isUser = isUser
        self.turn = turn
        self.files = files
        self.task = task
        self.content = content
    }

    init(_ saved: ChatMessage, root: URL?) {
        isUser = saved.isUser
        turn = saved.turn
        files = saved.files.map { AIFileCandidate(relativePath: $0, root: root) }
        task = saved.task
        content = saved.content
        reasoning = saved.reasoning
        metrics = saved.metrics
        error = saved.error
        isAgent = saved.isAgent
        steps = saved.steps.map(AgentStepRow.init)
        plan = saved.plan
        changes = saved.changes
        images = saved.images.map { URL(fileURLWithPath: $0) }
        undone = saved.undone
        answer = saved.answer
        check = saved.check
        date = saved.date ?? .distantPast
    }

    var saved: ChatMessage {
        var message = ChatMessage(isUser: isUser, turn: turn, content: content)
        message.date = date
        message.files = files.map(\.relativePath)
        message.task = task
        message.reasoning = reasoning
        message.metrics = metrics
        message.error = error
        message.isAgent = isAgent
        message.steps = steps.map(\.saved)
        message.plan = plan
        message.changes = changes
        message.images = images.map(WorkspacePaths.display)
        message.undone = undone
        message.answer = answer
        message.check = check
        return message
    }
}

extension AIFileCandidate {
    init(relativePath: String, root: URL?) {
        let url = root?.appendingPathComponent(relativePath) ?? URL(fileURLWithPath: relativePath)
        self.init(name: url.lastPathComponent, relativePath: relativePath, url: url)
    }
}

extension AgentStepRow {
    init(_ saved: ChatMessage.Step) {
        id = saved.id
        text = saved.text
        switch saved.state {
        case "ok": state = .ok
        case "note": state = .note
        default: state = .failed(saved.state.hasPrefix("failed: ") ? String(saved.state.dropFirst(8)) : saved.state)
        }
    }

    var saved: ChatMessage.Step {
        let name = switch state {
        case .ok: "ok"
        case .note: "note"
        case .failed(let code): "failed: " + code
        case .running: "failed: stopped"
        }
        return .init(id: id, text: text, state: name)
    }
}

/// One chat: what was said, the agent that works in it and the answer being written now. It goes on while
/// another chat is shown, so nothing here knows about widgets.
final class ChatSession {
    let id: UUID
    /// The project the chat belongs to. Set once; a chat without messages may still move to another project.
    var root: URL?
    var summary: ChatSummary
    /// The agent's own copy of the project is being made or its changes are being taken.
    var isCopyBusy = false
    /// The task to start with as soon as the copy is made.
    var assignment: (task: AIAttachedTask, prompt: String, branch: String)?
    /// Where the agent works: the project or the chat's own copy of it.
    var workRoot: URL? { summary.copy?.url ?? root }
    var entries: [AIMessageEntry] = []
    var draft = ""
    var files: [AIFileCandidate] = []
    var agentMode = false
    /// A database discussion never inherits workspace context or agent tools,
    /// including on retry, settings refresh and returning from chat history.
    var databaseOnly = false

    var runner: AgentRunner?
    /// What the model remembered before the restart; the first run takes it over.
    var memory: AgentRunner.Memory?
    var agentTask: Task<Void, Never>?
    var lastAgentTask: Task<Void, Never>?
    let agentBuffer = AgentEventBuffer()
    let questions = AgentQuestionBox()
    let streamBuffer = AIStreamBuffer()
    var streamTask: Task<Void, Never>?
    var isStreaming = false
    /// The user stopped the agent and it has not reported its end yet, with the last files it changed.
    private(set) var isEnding = false
    /// The running request may change files of `root`.
    var writesFiles = false
    /// When the current answer was requested, to show how long the server has been reading.
    var streamStartedAt = Date()
    var lastWaitSecond = -1
    var lastStreamFlush = Date.distantPast
    /// Something changed since the chat was last given to the store.
    var needsSave = false

    init(root: URL?) {
        self.root = root
        summary = ChatSummary(project: root.map(WorkspacePaths.display), title: L("New chat"))
        id = summary.id
    }

    init(_ summary: ChatSummary, _ contents: ChatContents) {
        self.summary = summary
        id = summary.id
        let root = summary.project.map { URL(fileURLWithPath: $0, isDirectory: true) }
        self.root = root
        entries = contents.messages.map { AIMessageEntry($0, root: root) }
        draft = contents.draft
        files = contents.draftFiles.map { AIFileCandidate(relativePath: $0, root: root) }
        agentMode = contents.agentMode
        databaseOnly = contents.databaseOnly
        memory = contents.memory
    }

    /// Nothing worth keeping yet.
    var isBlank: Bool { summary.copy == nil && !isCopyBusy && entries.isEmpty && draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && files.isEmpty }

    /// Files were changed here and not changed back.
    var hasWork: Bool { entries.contains { !$0.changes.isEmpty && !$0.undone } }
    /// How the changes were tested last.
    var check: AgentCheck? {
        var last: AgentCheck?
        for entry in entries where entry.isAgent {
            if let check = entry.check { last = check } else if !entry.changes.isEmpty { last?.isOutdated = true }
        }
        return last
    }
    /// What the agent said about its changes.
    var report: String {
        let entry = entries.last { $0.isAgent && !$0.changes.isEmpty && !$0.undone } ?? entries.last(where: \.isAgent)
        return entry.map { $0.answer ?? $0.content } ?? ""
    }

    /// The agent asked something and cannot go on without an answer.
    var isWaiting: Bool { isStreaming && questions.isWaiting }
    /// The user was told that the chat waits.
    var askedAttention = false
    var isAgentAnswer: Bool { entries.last?.isAgent == true }

    var contents: ChatContents {
        var contents = ChatContents()
        contents.messages = entries.map(\.saved)
        // A run changes what the model remembers at any moment; its end saves the chat again.
        contents.memory = isStreaming || isEnding ? memory : runner?.memory ?? memory
        contents.draft = draft
        contents.draftFiles = files.map(\.relativePath)
        contents.agentMode = agentMode
        contents.databaseOnly = databaseOnly
        return contents
    }

    // MARK: - Running

    /// What an event batch did outside the chat.
    struct Effects {
        var changed: [AgentFileChange] = []
        var opened: [URL] = []
        /// The transcript looks different.
        var isUpdated = false
        var isFinished = false
        /// When to look again; nil when new text wakes the window by itself.
        var next: Double?
    }

    /// Takes over what arrived since the last frame.
    func drain() -> Effects {
        guard isStreaming || isEnding else { return Effects() }
        if agentTask != nil || isEnding { return drainAgent() }
        return drainAnswer()
    }

    private func drainAnswer() -> Effects {
        var effects = Effects()
        let now = Date()
        // No token yet: the server is still reading the prompt. Keep a visible timer going.
        if let last = entries.last, !last.isUser, last.content.isEmpty, last.reasoning.isEmpty, last.error == nil {
            let second = Int(now.timeIntervalSince(streamStartedAt))
            effects.next = 1
            if second != lastWaitSecond {
                lastWaitSecond = second
                effects.isUpdated = true
            }
        }
        guard let snap = streamBuffer.drainIfReady(forceIntervalReached: now.timeIntervalSince(lastStreamFlush) >= 0.033) else {
            // New text came too early for another frame.
            if now.timeIntervalSince(lastStreamFlush) < 0.033 { effects.next = 0.034 }
            return effects
        }
        lastStreamFlush = now
        effects.isUpdated = true
        if let last = entries.indices.last {
            entries[last].content += snap.content
            entries[last].reasoning += snap.reasoning
            if let metrics = snap.metrics { entries[last].metrics = metrics }
            if let error = snap.error { entries[last].error = error }
        }
        if snap.finished {
            isStreaming = false
            streamTask = nil
            effects.isFinished = true
            touch()
        }
        return effects
    }

    private func drainAgent() -> Effects {
        var effects = Effects()
        let second = Int(Date().timeIntervalSince(streamStartedAt))
        let (events, result) = agentBuffer.drain()
        if (!events.isEmpty || result != nil), let index = entries.lastIndex(where: { $0.isAgent }) {
            var entry = entries[index]
            for event in events { apply(event, to: &entry, &effects) }
            if let result { finish(result, &entry) }
            entries[index] = entry
        }
        if result != nil {
            effects.isFinished = isStreaming
            isStreaming = false
            isEnding = false
            agentTask = nil
            effects.isUpdated = true
            touch()
        }
        if isStreaming || isEnding { effects.next = 0.05 }
        if second != lastWaitSecond || Date().timeIntervalSince(lastStreamFlush) >= 0.05 {
            lastWaitSecond = second
            lastStreamFlush = Date()
            effects.isUpdated = true
        }
        return effects
    }

    private func apply(_ event: AgentEvent, to entry: inout AIMessageEntry, _ effects: inout Effects) {
        switch event {
        case .roundStarted(let round):
            entry.round = round
            entry.draft = ""
            // Text written before a tool call and the next round's text are separate paragraphs.
            if !entry.content.isEmpty && !entry.content.hasSuffix("\n\n") {
                entry.content = entry.content.trimmingTrailingNewlines() + "\n\n"
            }
        case .content(let text):
            entry.content += text
        case .reasoning(let text):
            entry.reasoning += text
        case .toolDraft(let name, let target):
            entry.draft = target.isEmpty ? name : "\(name) \(target)"
        case .toolStarted(let id, let name, let arguments):
            entry.draft = ""
            entry.steps.append(AgentStepRow(id: id, text: AgentStepRow.describe(name: name, arguments: arguments), state: .running))
            if name == "ask_user", let args = try? JSONDecoder().decode(JSONValue.self, from: Data(arguments.utf8)) {
                let options = (args["options"]?.arrayValue ?? []).compactMap(\.stringValue)
                entry.question = (args["question"]?.stringValue ?? "") + (options.isEmpty ? "" : "\nOptions: " + options.joined(separator: " / "))
            }
        case .toolFinished(let id, let name, let result):
            if let row = entry.steps.lastIndex(where: { $0.id == id && $0.state == .running }) {
                entry.steps[row].state = result.ok ? .ok : .failed(result.errorCode ?? "error")
                if result.ok, let outcome = AgentDebugSummary.outcome(of: name, result.data) { entry.steps[row].text += " → " + outcome }
            }
            if name == "ask_user" { entry.question = nil }
            if name == "run_tests", result.ok, let check = AgentCheck(result.data) { entry.check = check }
            if let change = result.change {
                entry.check?.isOutdated = true
                entry.changes.append(change)
                effects.changed.append(change)
            }
        case .plan(let steps):
            entry.plan = steps
        case .show(let path):
            guard let root = workRoot else { break }
            let url = root.appendingPathComponent(path)
            if ["png", "jpg", "jpeg", "webp", "gif", "bmp"].contains(url.pathExtension.lowercased()) {
                if !entry.images.contains(url) { entry.images.append(url) }
            } else {
                effects.opened.append(url)
            }
        case .notice(let text):
            entry.steps.append(AgentStepRow(id: UUID().uuidString, text: text, state: .note))
        case .usage(let prompt, let completion):
            entry.metrics = AIStreamMetrics(promptTokens: prompt, completionTokens: completion ?? 0,
                                            elapsedSeconds: Date().timeIntervalSince(streamStartedAt), tokensPerSecond: 0)
        }
    }

    private func finish(_ result: AgentTurnResult, _ entry: inout AIMessageEntry) {
        entry.draft = ""
        entry.question = nil
        if result.stop == .answered, !result.answer.isEmpty, result.answer != entry.content { entry.answer = result.answer }
        for row in entry.steps.indices where entry.steps[row].state == .running { entry.steps[row].state = .failed("stopped") }
        switch result.stop {
        case .failed: entry.error = result.error ?? L("The request failed")
        case .cancelled: noteStop(&entry)
        case .roundLimit: entry.steps.append(AgentStepRow(id: "limit", text: L("Stopped at the step limit"), state: .note))
        case .repeatedFailure, .answered: break
        }
    }

    private func noteStop(_ entry: inout AIMessageEntry) {
        guard entry.steps.last?.id != "stop" else { return }
        entry.steps.append(AgentStepRow(id: "stop", text: L("Stopped by you"), state: .note))
    }

    /// Stops the answer. The agent still reports the changes it made until then: keep calling `drain`.
    func stop() {
        streamTask?.cancel()
        streamTask = nil
        _ = streamBuffer.reset()
        if let agentTask {
            questions.answer("(The user stopped the request.)")
            agentTask.cancel()
            self.agentTask = nil
            if isStreaming, let index = entries.lastIndex(where: { $0.isAgent }) {
                isEnding = true
                for row in entries[index].steps.indices where entries[index].steps[row].state == .running {
                    entries[index].steps[row].state = .failed("stopped")
                }
                noteStop(&entries[index])
                entries[index].draft = ""
                entries[index].question = nil
            }
        }
        if isStreaming { touch() }
        isStreaming = false
    }

    /// The runner that works in the chat's project, with what was said before.
    func makeRunner(configuration: AgentConfiguration, limits: AgentReadLimits) -> AgentRunner? {
        guard let root = workRoot else { return nil }
        if let runner {
            runner.configuration = configuration
            return runner
        }
        let runner = AgentRunner(toolbox: AgentToolbox(root: root, limits: limits), configuration: configuration)
        if let memory { runner.memory = memory }
        self.runner = runner
        return runner
    }

    /// Leaves a question and its answer out of what the model remembers.
    func forget(_ turn: UUID) {
        if let runner { runner.forget(turn) } else { memory?.forget([turn]) }
    }

    /// Restores the files of these changes; returns the paths that changed since then.
    func undo(_ changes: [AgentFileChange]) -> [String] {
        if let runner { return runner.undo(changes) }
        guard let root = workRoot else { return changes.map(\.path) }
        return AgentRunner(toolbox: AgentToolbox(root: root), configuration: AgentConfiguration(profile: AISettings().activeChatProfile)).undo(changes)
    }

    func beginAnswer() {
        if !isStreaming, !isEnding, let runner { memory = runner.memory }
        updateTitle()
        isStreaming = true
        isEnding = false
        streamStartedAt = Date()
        lastWaitSecond = -1
        lastStreamFlush = .distantPast
        touch()
    }

    func updateTitle() {
        guard !summary.isRenamed else { return }
        summary.title = AIPane.conversationTitle(entries.first?.content ?? "")
    }

    /// The chat was used now, so it goes up in the list.
    func touch() {
        summary.updated = Date()
        needsSave = true
    }
}
