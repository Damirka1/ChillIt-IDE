import Foundation

/// What a tool does to the world, which decides whether a mode or permission allows it.
public enum AgentToolEffect: String, Sendable {
    case openProjectDraft
    /// Reads the project or the conversation; never changes anything.
    case read
    /// Changes project files.
    case fileWrite
    /// Starts or stops programs on the user's computer.
    case process
    /// Talks to the public internet.
    case network
    /// Waits for the user.
    case userInteraction
}

/// Plan reads and asks only; Changes may edit files (and run programs when allowed).
public enum AgentMode: String, Sendable, Codable {
    case plan
    case changes
}

/// A tool as the model sees it: name, description and a JSON schema of its arguments.
public struct AgentToolSpec: Sendable {
    public let name: String
    public let description: String
    public let parameters: JSONValue
    public let effect: AgentToolEffect

    /// The `tools` entry of an OpenAI-compatible chat request.
    public var requestJSON: JSONValue {
        ["type": "function", "function": ["name": .string(name), "description": .string(description), "parameters": parameters]]
    }
}

/// A file change made by a tool, for the turn result and undo.
public struct AgentFileChange: Sendable, Equatable, Codable {
    public let id: String
    /// Workspace-relative path after the change (the destination of a move).
    public let path: String
    /// Where a moved file came from.
    public let movedFrom: String?
    public let before: Data?
    public let after: Data?
    public let diff: String

    public var kind: String {
        if movedFrom != nil { return "moved" }
        if before == nil { return "created" }
        if after == nil { return "deleted" }
        return "edited"
    }
}

/// The outcome of one tool call. `data` goes back to the model; `diff` and `change` are for the user's view.
public struct AgentToolResult: Sendable {
    public var ok: Bool
    public var data: JSONValue
    public var errorCode: String?
    public var errorMessage: String?
    public var recovery: String?
    public var truncated: Bool
    public var change: AgentFileChange?

    public init(ok: Bool, data: JSONValue, errorCode: String? = nil, errorMessage: String? = nil, recovery: String? = nil,
                truncated: Bool = false, change: AgentFileChange? = nil) {
        self.ok = ok
        self.data = data
        self.errorCode = errorCode
        self.errorMessage = errorMessage
        self.recovery = recovery
        self.truncated = truncated
        self.change = change
    }

    public static func success(_ data: JSONValue, truncated: Bool = false, change: AgentFileChange? = nil) -> AgentToolResult {
        AgentToolResult(ok: true, data: data, truncated: truncated, change: change)
    }

    public static func failure(_ code: String, _ message: String, recovery: String? = nil) -> AgentToolResult {
        AgentToolResult(ok: false, data: .null, errorCode: code, errorMessage: message, recovery: recovery)
    }

    /// The tool message content the model reads: the data, or `{"error": {code, message, recovery}}`.
    public var modelText: String {
        let value: JSONValue
        if ok {
            value = data
        } else {
            var error: [String: JSONValue] = ["code": .string(errorCode ?? "TOOL_FAILED"), "message": .string(errorMessage ?? "")]
            if let recovery, !recovery.isEmpty { error["recovery"] = .string(recovery) }
            value = ["error": .object(error)]
        }
        return String(decoding: value.encoded(), as: UTF8.self)
    }
}

/// A failure with a stable code and a hint the model can act on.
public struct AgentToolError: Error, Sendable, Equatable {
    public let code: String
    public let message: String
    public let recovery: String?

    public init(_ code: String, _ message: String, recovery: String? = nil) {
        self.code = code
        self.message = message
        self.recovery = recovery
    }
}

extension JSONValue {
    var objectValue: [String: JSONValue]? { if case .object(let o) = self { return o }; return nil }
    var numberValue: Double? { if case .number(let n) = self { return n }; return nil }
}
