import ChillItCore
import Foundation
import Synchronization

/// Questions of running agents to the language servers. Agents run on other threads; the window, which owns the
/// servers, takes the questions over in its next frame.
final class AgentQuestionQueue: Sendable {
    typealias Question = @Sendable @MainActor (LanguageServices) -> Void
    private let questions = Mutex<[Question]>([])
    private let wake: @Sendable () -> Void

    init(wake: @escaping @Sendable () -> Void) { self.wake = wake }

    func add(_ question: @escaping Question) {
        questions.withLock { $0.append(question) }
        wake()
    }

    @MainActor func serve(_ services: LanguageServices) {
        for question in questions.withLock({ queue in defer { queue = [] }; return queue }) { question(services) }
    }
}

/// The language servers as one agent sees them.
final class AgentCodeBridge: AgentCodeService {
    /// A server that starts reads the project first.
    static let patience: Double = 25
    private let queue: AgentQuestionQueue
    private let owner = UUID()

    init(_ queue: AgentQuestionQueue) { self.queue = queue }

    func definition(_ place: AgentPlace) async -> DefinitionTarget? {
        let owner = owner
        return await ask(within: Self.patience) { services, done in
            services.agentDefinition(place, owner: owner, done)
        }
    }

    func usages(_ place: AgentPlace) async -> [LSPLocation]? {
        let owner = owner, end = Date().addingTimeInterval(Self.patience)
        while true {
            let answer: (found: [LSPLocation], isFresh: Bool)? = await ask(within: max(1, end.timeIntervalSinceNow)) { services, done in
                services.agentUsages(place, owner: owner, done)
            }
            guard let answer else { return nil }
            // Right after its start a server knows the open file only, not yet the rest of the project.
            guard answer.isFresh, answer.found.count < 2, end.timeIntervalSinceNow > 3, !Task.isCancelled else { return answer.found }
            try? await Task.sleep(for: .seconds(2))
        }
    }

    func problems(in file: URL, text: String, root: URL, within seconds: Double) async -> [LSPDiagnostic]? {
        let owner = owner
        return await ask(within: seconds + 1) { services, done in
            services.agentProblems(in: file, text: text, root: root, owner: owner, within: seconds, done)
        }
    }

    func finishRun() {
        let owner = owner
        queue.add { $0.closeAgentFiles(of: owner) }
    }

    private func ask<Value: Sendable>(
        within seconds: Double, _ send: @escaping @Sendable @MainActor (LanguageServices, @escaping @Sendable (Value?) -> Void) -> Void
    ) async -> Value? {
        let answer = Answer<Value>()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { waiting in
                answer.wait(waiting)
                DispatchQueue.global().asyncAfter(deadline: .now() + seconds) { answer.give(nil) }
                queue.add { services in send(services) { answer.give($0) } }
            }
        } onCancel: { answer.give(nil) }
    }

    /// The first answer counts: the server's, the end of the patience or Stop.
    private final class Answer<Value: Sendable>: Sendable {
        private struct State { var waiting: CheckedContinuation<Value?, Never>?; var isDone = false }
        private let state = Mutex(State())

        func wait(_ waiting: CheckedContinuation<Value?, Never>) {
            let isLate = state.withLock { state in
                if !state.isDone { state.waiting = waiting }
                return state.isDone
            }
            if isLate { waiting.resume(returning: nil) }
        }

        func give(_ value: Value?) {
            let waiting = state.withLock { state in
                defer { state.waiting = nil; state.isDone = true }
                return state.waiting
            }
            waiting?.resume(returning: value)
        }
    }
}
