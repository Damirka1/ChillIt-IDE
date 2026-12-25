import ChillItCore
import Foundation

/// Agent events from the background run, drained by the UI frame loop.
final class AgentEventBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var generation: UInt64 = 0
    private var events: [AgentEvent] = []
    private var result: AgentTurnResult?

    func reset() -> UInt64 {
        lock.lock(); defer { lock.unlock() }
        generation &+= 1
        events.removeAll()
        result = nil
        return generation
    }

    func append(_ event: AgentEvent, generation gen: UInt64) {
        lock.lock(); defer { lock.unlock() }
        guard gen == generation else { return }
        events.append(event)
    }

    func finish(_ value: AgentTurnResult, generation gen: UInt64) {
        lock.lock(); defer { lock.unlock() }
        guard gen == generation else { return }
        result = value
    }

    func drain() -> (events: [AgentEvent], result: AgentTurnResult?) {
        lock.lock(); defer { lock.unlock() }
        let drained = (events, result)
        events.removeAll(keepingCapacity: true)
        result = nil
        return drained
    }
}

/// A question from ask_user waiting for the user's next message.
final class AgentQuestionBox: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<String, Never>?

    var isWaiting: Bool { lock.lock(); defer { lock.unlock() }; return continuation != nil }

    func wait() async -> String {
        await withCheckedContinuation { continuation in
            lock.lock()
            let previous = self.continuation
            self.continuation = continuation
            lock.unlock()
            previous?.resume(returning: "(the question was replaced by a new one)")
        }
    }

    /// Answers the waiting question; false when none waits.
    @discardableResult
    func answer(_ text: String) -> Bool {
        lock.lock()
        let waiting = continuation
        continuation = nil
        lock.unlock()
        waiting?.resume(returning: text)
        return waiting != nil
    }
}

/// One step row of an agent reply.
struct AgentStepRow: Equatable {
    enum State: Equatable { case running, ok, failed(String), note }
    var id: String
    var text: String
    var state: State

    var line: String {
        switch state {
        case .running: return "… " + text
        case .ok: return "✓ " + text
        case .failed(let code): return "× " + text + " — " + code
        case .note: return "→ " + text
        }
    }

    /// A short description of a tool call: its name and what it acts on.
    static func describe(name: String, arguments: String) -> String {
        let args = (try? JSONDecoder().decode(JSONValue.self, from: Data(arguments.utf8))) ?? .null
        let target: String
        switch name {
        case "run_process":
            target = (args["argv"]?.arrayValue ?? []).compactMap(\.stringValue).joined(separator: " ")
        case "move_file":
            target = [args["path"]?.stringValue, args["destination"]?.stringValue].compactMap { $0 }.joined(separator: " → ")
        case "read_file":
            let path = args["path"]?.stringValue ?? ""
            if let start = args["start_line"]?.intValue {
                target = path + ":\(start)" + (args["end_line"]?.intValue.map { "-\($0)" } ?? "")
            } else {
                target = path
            }
        case "update_plan":
            target = "\((args["steps"]?.arrayValue ?? []).count) steps"
        case "generate_image":
            target = args["path"]?.stringValue ?? ""
        case "go_to_definition", "find_usages":
            target = [args["symbol"]?.stringValue, args["path"]?.stringValue].compactMap { $0 }.joined(separator: " · ")
        case "debug_start":
            let places = (args["breakpoints"]?.arrayValue ?? []).compactMap { item in
                item["path"]?.stringValue.map { "\($0):\(item["line"]?.intValue ?? 0)" }
            }
            target = ([args["test"]?.stringValue ?? args["program"]?.stringValue].compactMap { $0 } + places).joined(separator: " · ")
        case "debug_step":
            target = args["action"]?.stringValue ?? ""
        case "debug_evaluate":
            target = (args["expressions"]?.arrayValue ?? []).compactMap(\.stringValue).joined(separator: ", ")
        case "run_tests":
            target = [args["target"]?.stringValue, args["filter"]?.stringValue].compactMap { $0 }.joined(separator: " · ")
        default:
            target = args["path"]?.stringValue ?? args["query"]?.stringValue.map { "«\($0)»" } ?? args["url"]?.stringValue
                ?? args["question"]?.stringValue ?? args["process_id"]?.stringValue ?? ""
        }
        let clipped = target.count > 90 ? String(target.prefix(90)) + "…" : target
        return clipped.isEmpty ? name : "\(name) \(clipped)"
    }
}

extension String {
    func trimmingTrailingNewlines() -> String {
        var text = self
        while text.last?.isNewline == true { text.removeLast() }
        return text
    }
}
