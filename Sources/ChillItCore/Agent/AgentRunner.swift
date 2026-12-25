import Foundation

/// What the user sees while the agent works.
public enum AgentEvent: Sendable {
    case roundStarted(Int)
    case content(String)
    case reasoning(String)
    /// A tool call still being written; `target` is a path, query or URL already complete in its arguments.
    case toolDraft(name: String, target: String)
    case toolStarted(id: String, name: String, arguments: String)
    case toolFinished(id: String, name: String, result: AgentToolResult)
    case plan([AgentPlanStep])
    /// A file the user should look at (show_file, generate_image).
    case show(path: String)
    /// A note from the loop itself, e.g. why tools were turned off.
    case notice(String)
    case usage(promptTokens: Int?, completionTokens: Int?)
}

/// The outcome of one request to the agent.
public struct AgentTurnResult: Sendable {
    public enum Stop: String, Sendable {
        /// The model gave its final answer.
        case answered
        /// The round limit was reached.
        case roundLimit
        /// The same call failed the same way three times.
        case repeatedFailure
        case cancelled
        case failed
    }

    public var answer: String
    public var stop: Stop
    public var rounds: Int
    public var changes: [AgentFileChange]
    public var plan: [AgentPlanStep]
    public var processes: [(argv: [String], exitCode: Int32?, timedOut: Bool)]
    public var error: String?
}

/// Settings of one conversation with the agent.
public struct AgentConfiguration: Sendable {
    public var profile: AIModelProfile
    public var thinking: Bool
    public var maxRounds: Int
    /// Refuse file changes until update_plan made a plan.
    public var requirePlan: Bool
    /// nil resolves the profile from the model id.
    public var agentProfile: AgentProfile?

    public init(profile: AIModelProfile, thinking: Bool = true, maxRounds: Int = 24,
                requirePlan: Bool = false, agentProfile: AgentProfile? = nil) {
        self.profile = profile
        self.thinking = thinking
        self.maxRounds = maxRounds
        self.requirePlan = requirePlan
        self.agentProfile = agentProfile
    }
}

/// Runs the agent: model reply, tool calls, results, until a final answer, with guards against loops. Keeps the
/// conversation so follow-up requests continue it. Ported from Chiller's AgentCoordinator.
public final class AgentRunner: @unchecked Sendable {
    public let toolbox: AgentToolbox
    public var configuration: AgentConfiguration
    private let client: AIClient
    public private(set) var transcript: [AgentMessage] = []
    private var systemMessage: AgentMessage?
    /// Where each request begins in the transcript.
    private var turns: [(id: UUID, start: Int)] = []
    private let lock = NSLock()
    private var forgotten: Set<UUID> = []

    static let repeatedFailureStop = 3
    static let repeatedResultNotice = 3
    static let repeatedResultStop = 5
    static let maxTruncationRecoveries = 2
    static let maxPlanReminders = 2
    static let maxProblemReminders = 2
    /// Calls that check a change by running something.
    static let checks: Set<String> = ["run_tests", "run_process"]
    static let volatileKeys: Set<String> = ["snapshot_id", "process_id", "id", "cursor", "nextCursor", "artifact_id"]

    public init(toolbox: AgentToolbox, configuration: AgentConfiguration, client: AIClient = .shared) {
        self.toolbox = toolbox
        self.configuration = configuration
        self.client = client
    }

    public func reset() {
        transcript = []
        turns = []
        systemMessage = nil
    }

    /// What the model remembers of a conversation, to go on with it after a restart.
    public struct Memory: Codable, Sendable, Equatable {
        public struct Turn: Codable, Sendable, Equatable {
            public var id: UUID
            public var start: Int
        }
        public var transcript: [AgentMessage]
        public var turns: [Turn]

        /// Leaves requests, their tool calls and answers out.
        public mutating func forget(_ dropped: Set<UUID>) {
            guard turns.contains(where: { dropped.contains($0.id) }) else { return }
            var kept: [AgentMessage] = [], starts: [Turn] = []
            for (index, turn) in turns.enumerated() where !dropped.contains(turn.id) {
                let end = index + 1 < turns.count ? turns[index + 1].start : transcript.count
                starts.append(Turn(id: turn.id, start: kept.count))
                kept += transcript[turn.start..<end]
            }
            transcript = kept
            turns = starts
        }
    }

    /// Read and set it only between runs: a run changes it all the time.
    public var memory: Memory {
        get {
            var memory = Memory(transcript: transcript, turns: turns.map { .init(id: $0.id, start: $0.start) })
            memory.forget(lock.withLock { forgotten })
            return memory
        }
        set {
            transcript = newValue.transcript
            turns = newValue.turns.filter { $0.start <= newValue.transcript.count }.map { ($0.id, $0.start) }
            systemMessage = nil
        }
    }

    /// Leaves a request, its tool calls and its answer out of the conversation from the next request on.
    public func forget(_ turn: UUID) { lock.withLock { _ = forgotten.insert(turn) } }

    private func dropForgottenTurns() {
        let dropped = lock.withLock { defer { forgotten = [] }; return forgotten }
        guard !dropped.isEmpty else { return }
        var memory = Memory(transcript: transcript, turns: turns.map { .init(id: $0.id, start: $0.start) })
        memory.forget(dropped)
        transcript = memory.transcript
        turns = memory.turns.map { ($0.id, $0.start) }
    }

    /// The system message is built once per conversation, so the server's prompt cache covers it on every round.
    private func system(profile: AgentProfile, offered: [AgentToolSpec]) -> AgentMessage {
        if let systemMessage { return systemMessage }
        var text = profile.systemPrompt
        if configuration.requirePlan && offered.contains(where: { $0.name == "update_plan" }) { text += "\n" + AgentPrompts.planFirstRule }
        if offered.contains(where: { $0.name == "find_usages" }) { text += "\n" + AgentToolbox.codeRule }
        if offered.contains(where: { $0.name == "run_tests" }) { text += "\n" + AgentToolbox.testRule }
        if offered.contains(where: { $0.name == "debug_start" }) { text += "\n" + AgentToolbox.debugRule }
        text += "\n" + AgentPrompts.todayLine() + "\n" + AgentPrompts.hostEnvironment
        if let map = toolbox.project.projectMap() { text += "\n\nProject map:\n" + map }
        let message = AgentMessage(role: .system, content: text)
        systemMessage = message
        return message
    }

    /// Runs one user request to its end. Cancelling the calling task stops the model and the tools.
    public func run(_ request: String, turn: UUID = UUID(), permissions: AgentPermissions, onEvent: @escaping @Sendable (AgentEvent) -> Void) async -> AgentTurnResult {
        toolbox.startRun()
        defer { toolbox.finishRun() }
        let modelID = (try? await client.resolveModelID(profile: configuration.profile)) ?? configuration.profile.modelID
        let profile = configuration.agentProfile ?? AgentProfile.resolve(modelID: modelID, displayName: configuration.profile.name)
        let sampling = AgentProfile.recommendedSampling(modelID: modelID, displayName: configuration.profile.name)
            ?? AgentSampling(temperature: configuration.profile.temperature)
        if let hub = toolbox.mcp, !hub.isEmpty, permissions.allows(.process) {
            for problem in await hub.start() { onEvent(.notice(problem)) }
        }
        let offered = toolbox.specs.filter { spec in
            // Tools of servers only take room while they may not be used.
            if spec.name.hasPrefix(MCPHub.prefix) { return permissions.allows(.process) }
            return profile.tools?.contains(spec.name) ?? true
        }
        let offeredNames = Set(offered.map(\.name))
        let enabled = Set(offered.filter { permissions.allows($0.effect) }.map(\.name))
        let system = system(profile: profile, offered: offered)
        dropForgottenTurns()
        turns.append((turn, transcript.count))
        transcript.append(AgentMessage(role: .user, content: request + "\n\n" + AgentPrompts.turnNote(permissions, offered: offered, enabled: enabled)))

        var changes: [AgentFileChange] = []
        var failures: [String: Int] = [:]
        var results: [String: Int] = [:]
        var toolsOff = false
        var thinking = configuration.thinking
        var truncations = 0
        var planReminders = 0
        var planMade = false
        var problemReminders = 0
        var reportedErrors: String?
        var isUnchecked = false
        var remindedOfTests = false
        var round = 0
        var answer = ""

        func finish(_ stop: AgentTurnResult.Stop, error: String? = nil) -> AgentTurnResult {
            AgentTurnResult(answer: answer, stop: stop, rounds: round, changes: changes, plan: toolbox.plan,
                            processes: toolbox.processes.summary, error: error)
        }

        while true {
            if Task.isCancelled { return finish(.cancelled) }
            round += 1
            onEvent(.roundStarted(round))
            let lastRound = round >= configuration.maxRounds
            if lastRound && !toolsOff {
                toolsOff = true
                transcript.append(AgentMessage(role: .user, content: AgentPrompts.lastRoundNotice))
            }
            let reply: AgentModelReply
            do {
                reply = try await client.agentReply(
                    profile: configuration.profile, messages: [system] + transcript,
                    tools: toolsOff ? [] : offered.map(\.requestJSON),
                    maxTokens: profile.replyTokens(thinking: thinking), sampling: sampling, thinking: thinking,
                    parallelToolCalls: profile.parallelToolCalls
                ) { event in
                    switch event {
                    case .content(let text): onEvent(.content(text))
                    case .reasoning(let text): onEvent(.reasoning(text))
                    case .toolCallDraft(_, let name, let arguments): onEvent(.toolDraft(name: name, target: Self.draftTarget(arguments)))
                    }
                }
            } catch is CancellationError {
                return finish(.cancelled)
            } catch let error as URLError where error.code == .cancelled {
                return finish(.cancelled)
            } catch {
                if Task.isCancelled { return finish(.cancelled) }
                return finish(.failed, error: error.localizedDescription)
            }
            onEvent(.usage(promptTokens: reply.promptTokens, completionTokens: reply.completionTokens))
            thinking = configuration.thinking

            // Cut off by the reply limit.
            if reply.finishReason == "length" {
                if !reply.toolCalls.isEmpty, truncations < Self.maxTruncationRecoveries {
                    truncations += 1
                    transcript.append(AgentMessage(role: .assistant, content: reply.content))
                    transcript.append(AgentMessage(role: .user, content: AgentPrompts.truncatedCallNotice(
                        replyTokens: profile.replyTokens(thinking: thinking), tools: offeredNames, again: truncations > 1)))
                    onEvent(.notice("The reply was cut off by the token limit; asking the model to write in parts."))
                    continue
                }
                if reply.content.isEmpty && reply.toolCalls.isEmpty, truncations < Self.maxTruncationRecoveries {
                    truncations += 1
                    thinking = false
                    transcript.append(AgentMessage(role: .user, content: AgentPrompts.exhaustedThinkingNotice))
                    onEvent(.notice("Reasoning used the whole reply; the next step runs without thinking."))
                    continue
                }
                if reply.toolCalls.isEmpty, truncations < Self.maxTruncationRecoveries {
                    truncations += 1
                    answer += reply.content
                    transcript.append(AgentMessage(role: .assistant, content: reply.content, reasoning: reply.reasoning))
                    transcript.append(AgentMessage(role: .user, content: AgentPrompts.truncatedTextNotice))
                    continue
                }
            }

            let calls = toolsOff ? [] : reply.toolCalls
            transcript.append(AgentMessage(role: .assistant, content: reply.content, reasoning: reply.reasoning, toolCalls: calls))

            if calls.isEmpty {
                answer += reply.content
                // An answer that leaves plan steps open gets a reminder, a bounded number of times.
                let open = toolbox.plan.filter { $0.status != .done && $0.status != .skipped }.map(\.step)
                if !open.isEmpty, !toolsOff, planReminders < Self.maxPlanReminders {
                    planReminders += 1
                    transcript.append(AgentMessage(role: .user, content: AgentPrompts.openPlanNotice(open)))
                    continue
                }
                // The change is checked before the user hears that it is done.
                if !toolsOff, !toolbox.changedPaths.isEmpty {
                    if offeredNames.contains("get_problems"), problemReminders < Self.maxProblemReminders, let errors = await toolbox.errorsInChangedFiles(), errors != reportedErrors {
                        problemReminders += 1
                        reportedErrors = errors
                        transcript.append(AgentMessage(role: .user, content: AgentPrompts.problemsNotice(errors)))
                        onEvent(.notice("The changed files have errors; asking the model to look at them."))
                        continue
                    }
                    if isUnchecked, !remindedOfTests, enabled.contains("run_tests"), toolbox.changedTestedCode() {
                        remindedOfTests = true
                        transcript.append(AgentMessage(role: .user, content: AgentPrompts.untestedNotice))
                        onEvent(.notice("The change was not tested; asking the model to run the tests."))
                        continue
                    }
                }
                return finish(.answered)
            }

            var notices: [String] = []
            var stopForFailure = false
            for call in calls {
                if Task.isCancelled { return finish(.cancelled) }
                onEvent(.toolStarted(id: call.id, name: call.name, arguments: call.arguments))
                let result: AgentToolResult
                if configuration.requirePlan, !planMade, AgentPrompts.plannedChanges.contains(call.name), offeredNames.contains("update_plan") {
                    result = .failure("PLAN_REQUIRED", "Changes are refused until the plan exists",
                                      recovery: "Call update_plan with concrete steps first, then repeat this change")
                } else {
                    result = await toolbox.execute(call, permissions: permissions, offered: offeredNames)
                }
                if call.name == "update_plan" && result.ok {
                    planMade = true
                    onEvent(.plan(toolbox.plan))
                }
                if let change = result.change {
                    changes.append(change)
                    isUnchecked = true
                } else if result.ok, Self.checks.contains(call.name) {
                    isUnchecked = false
                }
                if result.ok, call.name == "show_file" || call.name == "generate_image",
                   let path = result.data["file"]?["path"]?.stringValue ?? result.data["path"]?.stringValue {
                    onEvent(.show(path: path))
                }
                onEvent(.toolFinished(id: call.id, name: call.name, result: result))
                transcript.append(AgentMessage(role: .tool, content: result.modelText, toolCallID: call.id))

                let key = call.name + "|" + Self.canonical(call.arguments)
                if !result.ok {
                    let failure = key + "|" + (result.errorCode ?? "")
                    failures[failure, default: 0] += 1
                    if failures[failure]! >= Self.repeatedFailureStop {
                        stopForFailure = true
                    } else if failures[failure]! == 2 {
                        notices.append(AgentPrompts.repeatedFailureNotice(call.name))
                    }
                } else {
                    let fingerprint = key + "|" + Self.fingerprint(result)
                    results[fingerprint, default: 0] += 1
                    let count = results[fingerprint]!
                    if count >= Self.repeatedResultStop {
                        toolsOff = true
                        notices.append(AgentPrompts.noProgressNotice(call.name))
                        onEvent(.notice("Tools turned off: \(call.name) kept returning the same result."))
                    } else if count == Self.repeatedResultNotice {
                        notices.append(AgentPrompts.repeatedCallNotice(call.name, times: count))
                    }
                }
            }
            if stopForFailure {
                answer += reply.content
                onEvent(.notice("Stopped: the same tool call failed the same way three times."))
                return finish(.repeatedFailure)
            }
            if !notices.isEmpty { transcript.append(AgentMessage(role: .user, content: notices.joined(separator: "\n"))) }
        }
    }

    /// Restores the files of a turn's changes, newest first. Returns the paths that could not be restored.
    public func undo(_ changes: [AgentFileChange]) -> [String] {
        var failed: [String] = []
        for change in changes.reversed() {
            do { try toolbox.workspace.undo(change) } catch { failed.append(change.path) }
        }
        return failed
    }

    // MARK: - Helpers

    static func canonical(_ raw: String) -> String {
        guard let value = try? JSONDecoder().decode(JSONValue.self, from: Data(raw.utf8)) else { return raw }
        return String(decoding: value.encoded(), as: UTF8.self)
    }

    /// A result without the identifiers that differ on every call.
    static func fingerprint(_ result: AgentToolResult) -> String {
        func stable(_ value: JSONValue) -> JSONValue {
            switch value {
            case .object(let o): return .object(o.filter { !volatileKeys.contains($0.key) }.mapValues(stable))
            case .array(let a): return .array(a.map(stable))
            default: return value
            }
        }
        return String(decoding: stable(result.data).encoded(), as: UTF8.self) + "|\(result.truncated)"
    }

    /// What a tool call still being written acts on, from its partial JSON: a path (and destination), a query or a URL
    /// whose string is already complete. Gemma writes `content` before `path`, so a file's name often appears only at the end.
    static func draftTarget(_ partial: String) -> String {
        func value(_ key: String) -> String? {
            guard let regex = try? NSRegularExpression(pattern: #"(?<!\\)""# + key + #""\s*:\s*"((?:[^"\\]|\\.)*)""#),
                  let match = regex.firstMatch(in: partial, range: NSRange(partial.startIndex..., in: partial)),
                  let range = Range(match.range(at: 1), in: partial) else { return nil }
            let decoded = (try? JSONDecoder().decode(String.self, from: Data("\"\(partial[range])\"".utf8))) ?? String(partial[range])
            return decoded.trimmingCharacters(in: .whitespaces).isEmpty ? nil : decoded
        }
        let target = value("path").map { path in value("destination").map { "\(path) → \($0)" } ?? path }
            ?? value("query").map { "«\($0)»" } ?? value("url") ?? ""
        return String(target.prefix(160))
    }
}
