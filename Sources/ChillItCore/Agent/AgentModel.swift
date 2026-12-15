import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// A tool call as the model wrote it; `arguments` is the raw JSON text.
public struct AgentToolCall: Sendable, Equatable {
    public var id: String
    public var name: String
    public var arguments: String

    public init(id: String, name: String, arguments: String) {
        self.id = id
        self.name = name
        self.arguments = arguments
    }
}

/// One message of the agent transcript in OpenAI chat form.
public struct AgentMessage: Sendable, Equatable {
    public enum Role: String, Sendable { case system, user, assistant, tool }
    public var role: Role
    public var content: String
    /// The model's reasoning for this reply. Sent back only within the current turn, where reasoning templates expect it.
    public var reasoning: String
    public var toolCalls: [AgentToolCall]
    public var toolCallID: String?

    public init(role: Role, content: String, reasoning: String = "", toolCalls: [AgentToolCall] = [], toolCallID: String? = nil) {
        self.role = role
        self.content = content
        self.reasoning = reasoning
        self.toolCalls = toolCalls
        self.toolCallID = toolCallID
    }

    func requestJSON(includeReasoning: Bool) -> JSONValue {
        var o: [String: JSONValue] = ["role": .string(role.rawValue)]
        // An assistant message with tool calls and no text carries null content, as the API defines it.
        o["content"] = role == .assistant && content.isEmpty && !toolCalls.isEmpty ? .null : .string(content)
        if !toolCalls.isEmpty {
            o["tool_calls"] = .array(toolCalls.map {
                ["id": .string($0.id), "type": "function", "function": ["name": .string($0.name), "arguments": .string($0.arguments)]]
            })
        }
        if let toolCallID { o["tool_call_id"] = .string(toolCallID) }
        if includeReasoning, role == .assistant, !reasoning.isEmpty { o["reasoning_content"] = .string(reasoning) }
        return .object(o)
    }
}

/// Sampling a request carries; nil fields are left to the server's model defaults.
public struct AgentSampling: Sendable, Equatable {
    public var temperature: Double?
    public var topP: Double?
    public var topK: Int?

    public init(temperature: Double? = nil, topP: Double? = nil, topK: Int? = nil) {
        self.temperature = temperature
        self.topP = topP
        self.topK = topK
    }
}

/// What streams in while the model writes a reply.
public enum AgentModelEvent: Sendable, Equatable {
    case content(String)
    case reasoning(String)
    /// A tool call being written: its name and the arguments so far.
    case toolCallDraft(index: Int, name: String, arguments: String)
}

/// A finished model reply.
public struct AgentModelReply: Sendable, Equatable {
    public var content = ""
    public var reasoning = ""
    public var toolCalls: [AgentToolCall] = []
    /// `stop`, `tool_calls`, `length`, …
    public var finishReason: String?
    public var promptTokens: Int?
    public var completionTokens: Int?

    public init(content: String = "", reasoning: String = "", toolCalls: [AgentToolCall] = [], finishReason: String? = nil,
                promptTokens: Int? = nil, completionTokens: Int? = nil) {
        self.content = content
        self.reasoning = reasoning
        self.toolCalls = toolCalls
        self.finishReason = finishReason
        self.promptTokens = promptTokens
        self.completionTokens = completionTokens
    }
}

/// Assembles a streamed reply from SSE `data:` payloads, including tool calls whose id, name and arguments arrive in
/// pieces keyed by index.
public struct AgentStreamAssembler: Sendable {
    public private(set) var reply = AgentModelReply()
    private var calls: [Int: AgentToolCall] = [:]
    private var buffer = Data()
    public private(set) var isDone = false

    public init() {}

    /// Feeds raw bytes; returns the events of the complete lines.
    public mutating func feed(_ data: Data) -> [AgentModelEvent] {
        buffer.append(data)
        var events: [AgentModelEvent] = []
        while let newline = buffer.firstIndex(of: 0x0A) {
            let line = String(decoding: buffer[..<newline], as: UTF8.self)
            buffer.removeSubrange(...newline)
            events += feedLine(line)
        }
        return events
    }

    public mutating func feedLine(_ raw: String) -> [AgentModelEvent] {
        let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard line.hasPrefix("data:") else { return [] }
        let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
        if payload == "[DONE]" { isDone = true; return [] }
        guard let json = try? JSONDecoder().decode(JSONValue.self, from: Data(payload.utf8)) else { return [] }
        var events: [AgentModelEvent] = []
        if let usage = json["usage"], usage != .null {
            if let p = usage["prompt_tokens"]?.intValue { reply.promptTokens = p }
            if let c = usage["completion_tokens"]?.intValue { reply.completionTokens = c }
        }
        guard let choice = json["choices"]?.arrayValue?.first else { return events }
        if let reason = choice["finish_reason"]?.stringValue { reply.finishReason = reason }
        let delta = choice["delta"] ?? choice["message"] ?? .null
        if let reasoning = delta["reasoning_content"]?.stringValue ?? delta["reasoning"]?.stringValue, !reasoning.isEmpty {
            reply.reasoning += reasoning
            events.append(.reasoning(reasoning))
        }
        if let content = delta["content"]?.stringValue, !content.isEmpty {
            reply.content += content
            events.append(.content(content))
        }
        for (position, item) in (delta["tool_calls"]?.arrayValue ?? []).enumerated() {
            let index = item["index"]?.intValue ?? position
            var call = calls[index] ?? AgentToolCall(id: "", name: "", arguments: "")
            if let id = item["id"]?.stringValue, !id.isEmpty { call.id = id }
            // The name usually comes once; some servers repeat it whole in every piece.
            if let name = item["function"]?["name"]?.stringValue, !name.isEmpty, name != call.name { call.name += name }
            if let arguments = item["function"]?["arguments"]?.stringValue { call.arguments += arguments }
            // Some servers send the arguments as an object instead of text.
            if let object = item["function"]?["arguments"], case .object = object {
                call.arguments = String(decoding: object.encoded(), as: UTF8.self)
            }
            calls[index] = call
            events.append(.toolCallDraft(index: index, name: call.name, arguments: call.arguments))
        }
        reply.toolCalls = calls.keys.sorted().compactMap { index in
            guard var call = calls[index], !call.name.isEmpty else { return nil }
            if call.id.isEmpty { call.id = "call_\(index)" }
            return call
        }
        return events
    }

    public mutating func finish() -> AgentModelReply {
        if !buffer.isEmpty {
            _ = feedLine(String(decoding: buffer, as: UTF8.self))
            buffer.removeAll()
        }
        return reply
    }
}

extension AIClient {
    /// One streamed agent reply with tools. Cancelling the calling task cancels the request. A busy server (429/503)
    /// is asked again a few times before anything streamed.
    public func agentReply(
        profile: AIModelProfile,
        messages: [AgentMessage],
        tools: [JSONValue],
        env: [String: String] = [:],
        maxTokens: Int,
        sampling: AgentSampling,
        thinking: Bool,
        parallelToolCalls: Bool? = nil,
        onEvent: @escaping @Sendable (AgentModelEvent) -> Void
    ) async throws -> AgentModelReply {
        let url = try endpointURL(baseURL: profile.resolvedBaseURL(env: env), path: "chat/completions")
        let modelID = try await resolveModelID(profile: profile, env: env)
        let hosted = profile.isHostedAPI(env: env)
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 300
        applyAuthHeaders(&request, profile: profile, env: env)
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        // Reasoning goes back only for the current turn (after the last user message), where Qwen-style templates use it.
        let lastUser = messages.lastIndex { $0.role == .user } ?? -1
        var body: [String: JSONValue] = [
            "model": .string(modelID),
            "messages": .array(messages.enumerated().map { index, message in
                message.requestJSON(includeReasoning: !hosted && thinking && index > lastUser)
            }),
            "stream": true,
            "stream_options": ["include_usage": true],
            "max_tokens": .number(Double(maxTokens))
        ]
        if !tools.isEmpty {
            body["tools"] = .array(tools)
            body["tool_choice"] = "auto"
            if let parallelToolCalls { body["parallel_tool_calls"] = .bool(parallelToolCalls) }
        }
        if let t = sampling.temperature { body["temperature"] = .number(t) }
        if let p = sampling.topP { body["top_p"] = .number(p) }
        if let k = sampling.topK, !hosted { body["top_k"] = .number(Double(k)) }
        if !hosted { body["chat_template_kwargs"] = ["enable_thinking": .bool(thinking)] }
        request.httpBody = JSONValue.object(body).encoded()

        var attempt = 0
        while true {
            do {
                return try await streamAgentReply(request, onEvent: onEvent)
            } catch let error as AIClientError where error.isBusy && attempt < 4 {
                attempt += 1
                try await Task.sleep(for: .milliseconds(800 * attempt))
            }
        }
    }

    private func streamAgentReply(_ request: URLRequest, onEvent: @escaping @Sendable (AgentModelEvent) -> Void) async throws -> AgentModelReply {
        var assembler = AgentStreamAssembler()
        #if canImport(FoundationNetworking)
        var errorBody: Data?
        streaming: for try await part in Self.byteStream(for: request, timeout: request.timeoutInterval) {
            try Task.checkCancellation()
            switch part {
            case .response(let response):
                guard let http = response as? HTTPURLResponse else { throw AIClientError("Unexpected non-HTTP response.") }
                if !(200..<300).contains(http.statusCode) { errorBody = Data() }
            case .data(let data):
                if errorBody != nil { errorBody?.append(data); continue }
                for event in assembler.feed(data) { onEvent(event) }
                if assembler.isDone { break streaming }
            case .finished(let response):
                if let errorBody { try validateHTTP(response: response, data: errorBody) }
            }
        }
        #else
        let (bytes, response) = try await URLSession.shared.bytes(for: request)
        guard let http = response as? HTTPURLResponse else { throw AIClientError("Unexpected non-HTTP response.") }
        guard (200..<300).contains(http.statusCode) else {
            var data = Data()
            for try await byte in bytes { data.append(byte); if data.count >= 4096 { break } }
            try validateHTTP(response: response, data: data)
            throw AIClientError("HTTP \(http.statusCode)", statusCode: http.statusCode)
        }
        for try await line in bytes.lines {
            try Task.checkCancellation()
            for event in assembler.feedLine(line) { onEvent(event) }
            if assembler.isDone { break }
        }
        #endif
        try Task.checkCancellation()
        return assembler.finish()
    }
}
