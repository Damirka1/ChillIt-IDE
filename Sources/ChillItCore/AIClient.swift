import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Performance and usage statistics for a completed or in-progress AI generation.
public struct AIStreamMetrics: Equatable, Sendable {
    public var promptTokens: Int?
    public var completionTokens: Int
    public var elapsedSeconds: Double
    public var tokensPerSecond: Double

    public init(promptTokens: Int? = nil, completionTokens: Int = 0, elapsedSeconds: Double = 0, tokensPerSecond: Double = 0) {
        self.promptTokens = promptTokens
        self.completionTokens = completionTokens
        self.elapsedSeconds = elapsedSeconds
        self.tokensPerSecond = tokensPerSecond
    }
}

/// Incremental event emitted by `AIClient.streamChat`.
public enum AIStreamEvent: Equatable, Sendable {
    case delta(content: String, reasoning: String, metrics: AIStreamMetrics)
    case completed(AIStreamMetrics)
    case failed(String)
}

/// Model metadata returned by OpenAI-compatible `GET /models`.
public struct AIModelInfo: Equatable, Sendable {
    public var id: String
    public var name: String?
    public var contextWindow: Int?

    public init(id: String, name: String? = nil, contextWindow: Int? = nil) {
        self.id = id
        self.name = name
        self.contextWindow = contextWindow
    }
}

/// Errors produced by `AIClient`.
public struct AIClientError: LocalizedError, Equatable, Sendable {
    public let message: String
    public var errorDescription: String? { message }

    public init(_ message: String) {
        self.message = message
    }
}

/// Incremental SSE (`text/event-stream`) parser for OpenAI-compatible streaming responses.
/// Handles arbitrary chunk boundaries, `content`, `reasoning_content`, and `usage` blocks.
public struct AISSEParser: Sendable {
    public struct Chunk: Equatable, Sendable {
        public var content: String
        public var reasoning: String
        public var promptTokens: Int?
        public var completionTokens: Int?
        public var isDone: Bool

        public init(
            content: String = "",
            reasoning: String = "",
            promptTokens: Int? = nil,
            completionTokens: Int? = nil,
            isDone: Bool = false
        ) {
            self.content = content
            self.reasoning = reasoning
            self.promptTokens = promptTokens
            self.completionTokens = completionTokens
            self.isDone = isDone
        }
    }

    private var buffer = Data()

    public init() {}

    /// Feeds raw UTF-8 bytes and returns any complete parsed SSE payloads.
    public mutating func feed(_ data: Data) -> [Chunk] {
        buffer.append(data)
        var results: [Chunk] = []
        while let nl = buffer.firstIndex(of: 0x0A) {
            let lineData = buffer[..<nl]
            buffer.removeSubrange(...nl)
            if let line = String(data: lineData, encoding: .utf8),
               let chunk = Self.parseLine(line) {
                results.append(chunk)
            }
        }
        return results
    }

    /// Parses a single SSE line (e.g. `data: {...}` or `data: [DONE]`).
    public static func parseLine(_ rawLine: String) -> Chunk? {
        let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
        guard line.hasPrefix("data:") else { return nil }
        let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
        if payload.isEmpty { return nil }
        if payload == "[DONE]" {
            return Chunk(isDone: true)
        }
        guard let data = payload.data(using: .utf8),
              let json = try? JSONDecoder().decode(JSONValue.self, from: data) else {
            return nil
        }

        var content = ""
        var reasoning = ""
        if let choices = json["choices"]?.arrayValue, let first = choices.first {
            if let delta = first["delta"] {
                if let c = delta["content"]?.stringValue { content = c }
                if let r = delta["reasoning_content"]?.stringValue ?? delta["reasoning"]?.stringValue {
                    reasoning = r
                }
            } else if let text = first["text"]?.stringValue {
                content = text
            }
        }

        var promptTokens: Int?
        var completionTokens: Int?
        if let usage = json["usage"] {
            if let p = usage["prompt_tokens"]?.intValue { promptTokens = p }
            if let c = usage["completion_tokens"]?.intValue { completionTokens = c }
        } else if let timings = json["timings"] {
            // llama.cpp (`llama-server`) reports exact token counts in `timings`.
            if let p = timings["prompt_n"]?.intValue { promptTokens = p }
            if let c = timings["predicted_n"]?.intValue { completionTokens = c }
        }

        if content.isEmpty && reasoning.isEmpty && promptTokens == nil && completionTokens == nil {
            return nil
        }
        return Chunk(
            content: content,
            reasoning: reasoning,
            promptTokens: promptTokens,
            completionTokens: completionTokens,
            isDone: false
        )
    }
}

/// High-performance async OpenAI-compatible client supporting DeepSeek, vLLM, llama.cpp,
/// Ollama, LM Studio, and any `/v1/chat/completions` endpoint.
public final class AIClient: @unchecked Sendable {
    public static let shared = AIClient()

    private let session: URLSession

    public init(session: URLSession? = nil) {
        if let session {
            self.session = session
        } else {
            let config = URLSessionConfiguration.default
            config.timeoutIntervalForRequest = 60
            config.timeoutIntervalForResource = 300
            config.httpMaximumConnectionsPerHost = 6
            self.session = URLSession(configuration: config)
        }
    }

    /// Tests connectivity and fetches available models from `<baseURL>/models`.
    public func fetchModels(
        profile: AIModelProfile,
        env: [String: String] = [:]
    ) async throws -> (models: [AIModelInfo], latencyMs: Int) {
        let url = try endpointURL(baseURL: profile.baseURL, path: "models")
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 15
        applyAuthHeaders(&request, profile: profile, env: env)

        let started = ContinuousClock.now
        let (data, response) = try await performData(for: request)
        let elapsed = started.duration(to: .now)
        let latencyMs = Int(elapsed.components.seconds * 1000 + elapsed.components.attoseconds / 1_000_000_000_000_000)

        try validateHTTP(response: response, data: data)

        let json = try JSONDecoder().decode(JSONValue.self, from: data)
        let list = json["data"]?.arrayValue ?? []
        let models = list.compactMap { item -> AIModelInfo? in
            guard let id = item["id"]?.stringValue, !id.isEmpty else { return nil }
            let name = item["name"]?.stringValue
            let ctx = item["context_window"]?.intValue ?? item["max_model_len"]?.intValue
            return AIModelInfo(id: id, name: name, contextWindow: ctx)
        }
        return (models, latencyMs)
    }

    /// Streams a chat completion over SSE. Cancel the returned `Task` to abort immediately.
    @discardableResult
    public func streamChat(
        profile: AIModelProfile,
        messages: [AIChatMessage],
        env: [String: String] = [:],
        maxTokens: Int? = nil,
        temperature: Double? = nil,
        stop: [String]? = nil,
        onEvent: @escaping @Sendable (AIStreamEvent) -> Void
    ) -> Task<Void, Never> {
        Task.detached(priority: .userInitiated) { [session] in
            do {
                let request = try self.makeChatRequest(
                    profile: profile,
                    messages: messages,
                    env: env,
                    stream: true,
                    maxTokens: maxTokens ?? profile.maxOutputTokens,
                    temperature: temperature ?? profile.temperature,
                    stop: stop
                )
                try await self.performStream(request: request, session: session, onEvent: onEvent)
            } catch is CancellationError {
                return
            } catch let error as URLError where error.code == .cancelled {
                return
            } catch {
                if !Task.isCancelled {
                    onEvent(.failed(error.localizedDescription))
                }
            }
        }
    }

    /// Requests a fast, cancellable inline code completion at the cursor.
    public func completeInline(
        profile: AIModelProfile,
        fileName: String,
        language: String,
        prefix: String,
        suffix: String,
        env: [String: String] = [:],
        maxTokens: Int = 128
    ) async throws -> String {
        let messages = AIContextBuilder.buildInlineCompletionMessages(
            fileName: fileName,
            language: language,
            prefix: prefix,
            suffix: suffix,
            contextWindow: profile.contextWindow
        )
        var request = try makeChatRequest(
            profile: profile,
            messages: messages,
            env: env,
            stream: false,
            maxTokens: maxTokens,
            temperature: 0.05,
            stop: ["```", "</PREFIX>", "<CURSOR>"]
        )
        request.timeoutInterval = 15

        let (data, response) = try await performData(for: request)
        try Task.checkCancellation()
        try validateHTTP(response: response, data: data)

        let json = try JSONDecoder().decode(JSONValue.self, from: data)
        let raw = json["choices"]?.arrayValue?.first?["message"]?["content"]?.stringValue ?? ""
        return AIContextBuilder.sanitizeCodeOutput(raw, prefix: prefix, suffix: suffix)
    }

    // MARK: - Private helpers

    private func endpointURL(baseURL: String, path: String) throws -> URL {
        var base = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while base.hasSuffix("/") { base.removeLast() }
        guard !base.isEmpty, let url = URL(string: "\(base)/\(path)") else {
            throw AIClientError("Invalid AI Base URL: \"\(baseURL)\"")
        }
        return url
    }

    private func applyAuthHeaders(_ request: inout URLRequest, profile: AIModelProfile, env: [String: String]) {
        let key = profile.resolvedAPIKey(env: env)
        if !key.isEmpty {
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        }
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("ChillIt-IDE", forHTTPHeaderField: "User-Agent")
    }

    private func makeChatRequest(
        profile: AIModelProfile,
        messages: [AIChatMessage],
        env: [String: String],
        stream: Bool,
        maxTokens: Int,
        temperature: Double,
        stop: [String]?
    ) throws -> URLRequest {
        let url = try endpointURL(baseURL: profile.baseURL, path: "chat/completions")
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        applyAuthHeaders(&request, profile: profile, env: env)
        if stream {
            request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        }

        var body: [String: Any] = [
            "model": profile.modelID,
            "messages": messages.map { ["role": $0.role.rawValue, "content": $0.content] },
            "stream": stream,
            "max_tokens": maxTokens,
            "temperature": temperature
        ]
        if let stop, !stop.isEmpty {
            body["stop"] = stop
        }
        if stream {
            body["stream_options"] = ["include_usage": true]
        }

        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return request
    }

    private func validateHTTP(response: URLResponse, data: Data) throws {
        guard let http = response as? HTTPURLResponse else {
            throw AIClientError("Unexpected non-HTTP response.")
        }
        guard (200..<300).contains(http.statusCode) else {
            if let json = try? JSONDecoder().decode(JSONValue.self, from: data),
               let msg = json["error"]?["message"]?.stringValue, !msg.isEmpty {
                throw AIClientError("HTTP \(http.statusCode): \(msg)")
            }
            let snippet = String(data: data.prefix(300), encoding: .utf8) ?? ""
            throw AIClientError("HTTP \(http.statusCode)\(snippet.isEmpty ? "" : ": \(snippet)")")
        }
    }

    private func performStream(
        request: URLRequest,
        session: URLSession,
        onEvent: @escaping @Sendable (AIStreamEvent) -> Void
    ) async throws {
        let start = Date()
        var promptTokens: Int?
        var serverCompletionTokens: Int?
        var approxOutputChars = 0

        func makeMetrics() -> AIStreamMetrics {
            let elapsed = max(0.001, Date().timeIntervalSince(start))
            let tokens = serverCompletionTokens ?? max(1, (approxOutputChars + 3) / 4)
            return AIStreamMetrics(
                promptTokens: promptTokens,
                completionTokens: tokens,
                elapsedSeconds: elapsed,
                tokensPerSecond: Double(tokens) / elapsed
            )
        }

        #if canImport(FoundationNetworking)
        // Cross-platform fallback for Windows/Linux FoundationNetworking where URLSession.bytes is unavailable.
        let (data, response) = try await performData(for: request)
        try Task.checkCancellation()
        try validateHTTP(response: response, data: data)
        var parser = AISSEParser()
        for chunk in parser.feed(data) {
            if chunk.isDone { break }
            if let p = chunk.promptTokens { promptTokens = p }
            if let c = chunk.completionTokens { serverCompletionTokens = c }
            if !chunk.content.isEmpty || !chunk.reasoning.isEmpty {
                approxOutputChars += chunk.content.utf8.count + chunk.reasoning.utf8.count
                onEvent(.delta(content: chunk.content, reasoning: chunk.reasoning, metrics: makeMetrics()))
            }
        }
        onEvent(.completed(makeMetrics()))
        #else
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw AIClientError("Unexpected non-HTTP response.")
        }
        guard (200..<300).contains(http.statusCode) else {
            var errData = Data()
            for try await byte in bytes {
                errData.append(byte)
                if errData.count >= 4096 { break }
            }
            try validateHTTP(response: response, data: errData)
            return
        }

        // Batch small SSE chunks over ~24ms windows to keep UI updates smooth even at 90-150 tok/s.
        var pendingContent = ""
        var pendingReasoning = ""
        var lastFlush = Date()

        func flushPending(force: Bool = false) {
            guard !pendingContent.isEmpty || !pendingReasoning.isEmpty else { return }
            let now = Date()
            if force || now.timeIntervalSince(lastFlush) >= 0.024 {
                let c = pendingContent
                let r = pendingReasoning
                pendingContent.removeAll(keepingCapacity: true)
                pendingReasoning.removeAll(keepingCapacity: true)
                lastFlush = now
                onEvent(.delta(content: c, reasoning: r, metrics: makeMetrics()))
            }
        }

        for try await line in bytes.lines {
            try Task.checkCancellation()
            guard let chunk = AISSEParser.parseLine(line) else { continue }
            if let p = chunk.promptTokens { promptTokens = p }
            if let c = chunk.completionTokens { serverCompletionTokens = c }
            if chunk.isDone { break }
            if !chunk.content.isEmpty || !chunk.reasoning.isEmpty {
                approxOutputChars += chunk.content.utf8.count + chunk.reasoning.utf8.count
                pendingContent += chunk.content
                pendingReasoning += chunk.reasoning
                flushPending(force: false)
            }
        }
        flushPending(force: true)
        onEvent(.completed(makeMetrics()))
        #endif
    }

    private func performData(for request: URLRequest) async throws -> (Data, URLResponse) {
        #if canImport(FoundationNetworking)
        let box = URLSessionTaskBox()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let task = session.dataTask(with: request) { data, response, error in
                    if let error {
                        continuation.resume(throwing: error)
                    } else if let data, let response {
                        continuation.resume(returning: (data, response))
                    } else {
                        continuation.resume(throwing: AIClientError("Empty network response."))
                    }
                }
                box.set(task)
                task.resume()
            }
        } onCancel: {
            box.cancel()
        }
        #else
        return try await session.data(for: request)
        #endif
    }
}

#if canImport(FoundationNetworking)
private final class URLSessionTaskBox: @unchecked Sendable {
    private let lock = NSLock()
    private var task: URLSessionDataTask?
    private var cancelled = false

    func set(_ task: URLSessionDataTask) {
        lock.lock()
        self.task = task
        let shouldCancel = cancelled
        lock.unlock()
        if shouldCancel { task.cancel() }
    }

    func cancel() {
        lock.lock()
        cancelled = true
        let current = task
        lock.unlock()
        current?.cancel()
    }
}
#endif
