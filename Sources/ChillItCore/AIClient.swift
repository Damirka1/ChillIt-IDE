import Foundation
import Synchronization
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
    /// What the model can do as the catalog states it, e.g. `tools`, `reasoning`, `image_generation`.
    public var capabilities: [String]

    public init(id: String, name: String? = nil, contextWindow: Int? = nil, capabilities: [String] = []) {
        self.id = id
        self.name = name
        self.contextWindow = contextWindow
        self.capabilities = capabilities
    }
}

/// Errors produced by `AIClient`.
public struct AIClientError: LocalizedError, Equatable, Sendable {
    public let message: String
    /// HTTP status of a failed request, e.g. 429 when the server is busy with other requests.
    public let statusCode: Int?
    public var errorDescription: String? { message }

    public init(_ message: String, statusCode: Int? = nil) {
        self.message = message
        self.statusCode = statusCode
    }

    /// The server limits concurrent requests or the rate; trying again shortly usually works.
    public var isBusy: Bool { statusCode == 429 || statusCode == 503 }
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
    /// Model IDs picked from a server's `/models` for profiles without one, by base URL and context.
    private let resolvedModels = Mutex<[String: String]>([:])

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
        let url = try endpointURL(baseURL: profile.resolvedBaseURL(env: env), path: "models")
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
            let ctx = item["context_window"]?.intValue ?? item["max_model_len"]?.intValue ?? item["context_length"]?.intValue
            var capabilities = (item["capabilities"]?.arrayValue ?? []).compactMap(\.stringValue)
            // Catalogs without capabilities still name their image endpoints.
            for endpoint in (item["supported_endpoints"]?.arrayValue ?? []).compactMap(\.stringValue) {
                if endpoint.hasSuffix("/images/generations") && !capabilities.contains("image_generation") { capabilities.append("image_generation") }
                if endpoint.hasSuffix("/images/edits") && !capabilities.contains("image_editing") { capabilities.append("image_editing") }
            }
            return AIModelInfo(id: id, name: name, contextWindow: ctx, capabilities: capabilities)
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
        thinking: Bool = true,
        onEvent: @escaping @Sendable (AIStreamEvent) -> Void
    ) -> Task<Void, Never> {
        Task.detached(priority: .userInitiated) { [session] in
            do {
                let request = try await self.makeChatRequest(
                    profile: profile,
                    messages: messages,
                    env: env,
                    stream: true,
                    maxTokens: maxTokens ?? profile.maxOutputTokens,
                    temperature: temperature ?? profile.temperature,
                    stop: stop,
                    thinking: thinking
                )
                // A busy server (429/503) answers again a moment later; nothing was streamed yet.
                var attempt = 0
                while true {
                    do {
                        try await self.performStream(request: request, session: session, onEvent: onEvent)
                        break
                    } catch let error as AIClientError where error.isBusy && attempt < 4 {
                        attempt += 1
                        try await Task.sleep(for: .milliseconds(400 * attempt))
                    }
                }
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
        // Completions answer directly: a reasoning model would spend the small budget thinking.
        var request = try await makeChatRequest(
            profile: profile,
            messages: messages,
            env: env,
            stream: false,
            maxTokens: maxTokens,
            temperature: 0.05,
            stop: ["```", "</PREFIX>", "<CURSOR>"],
            thinking: false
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

    func endpointURL(baseURL: String, path: String) throws -> URL {
        var base = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while base.hasSuffix("/") { base.removeLast() }
        guard !base.isEmpty, let url = URL(string: "\(base)/\(path)") else {
            throw AIClientError("Invalid AI Base URL: \"\(baseURL)\"")
        }
        return url
    }

    func applyAuthHeaders(_ request: inout URLRequest, profile: AIModelProfile, env: [String: String]) {
        let key = profile.resolvedAPIKey(env: env)
        if !key.isEmpty {
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        }
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("ChillIt-IDE", forHTTPHeaderField: "User-Agent")
    }

    /// The profile's model, or for a profile without one the server model whose context length
    /// matches the profile (else the first chat model). Cached per server and context size.
    public func resolveModelID(profile: AIModelProfile, env: [String: String] = [:]) async throws -> String {
        if !profile.modelID.isEmpty { return profile.modelID }
        let base = profile.resolvedBaseURL(env: env)
        let key = "\(base)#\(profile.contextWindow)"
        if let cached = resolvedModels.withLock({ $0[key] }) { return cached }
        let models = try await fetchModels(profile: profile, env: env).models
        guard let chosen = Self.pickModel(models, contextWindow: profile.contextWindow) else {
            throw AIClientError("The server at \(base) lists no models. Set a model ID in Settings → AI.")
        }
        resolvedModels.withLock { $0[key] = chosen }
        return chosen
    }

    /// Exact context match first, then the first model that reports a context length (chat
    /// models do; image models such as FLUX do not), then the first model.
    public static func pickModel(_ models: [AIModelInfo], contextWindow: Int) -> String? {
        models.first { $0.contextWindow == contextWindow }?.id
            ?? models.first { $0.contextWindow != nil }?.id
            ?? models.first?.id
    }

    private func makeChatRequest(
        profile: AIModelProfile,
        messages: [AIChatMessage],
        env: [String: String],
        stream: Bool,
        maxTokens: Int,
        temperature: Double,
        stop: [String]?,
        thinking: Bool = true
    ) async throws -> URLRequest {
        let url = try endpointURL(baseURL: profile.resolvedBaseURL(env: env), path: "chat/completions")
        let modelID = try await resolveModelID(profile: profile, env: env)
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        applyAuthHeaders(&request, profile: profile, env: env)
        if stream {
            request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        }

        var body: [String: Any] = [
            "model": modelID,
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
        // Qwen-style reasoning switch understood by vLLM and llama.cpp chat templates; models
        // without it ignore the variable. Hosted APIs get no server-specific fields.
        if !profile.isHostedAPI(env: env) {
            body["chat_template_kwargs"] = ["enable_thinking": thinking]
        }

        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return request
    }

    func validateHTTP(response: URLResponse, data: Data) throws {
        guard let http = response as? HTTPURLResponse else {
            throw AIClientError("Unexpected non-HTTP response.")
        }
        guard (200..<300).contains(http.statusCode) else {
            if let json = try? JSONDecoder().decode(JSONValue.self, from: data),
               let msg = json["error"]?["message"]?.stringValue ?? json["detail"]?.stringValue, !msg.isEmpty {
                throw AIClientError("HTTP \(http.statusCode): \(msg)", statusCode: http.statusCode)
            }
            let snippet = String(data: data.prefix(300), encoding: .utf8) ?? ""
            throw AIClientError("HTTP \(http.statusCode)\(snippet.isEmpty ? "" : ": \(snippet)")", statusCode: http.statusCode)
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
        // Windows/Linux FoundationNetworking has no `URLSession.bytes`; a data delegate delivers
        // the body as it arrives, so the answer streams instead of appearing all at once.
        let stream = Self.byteStream(for: request, timeout: session.configuration.timeoutIntervalForRequest)
        var parser = AISSEParser()
        var pendingContent = ""
        var pendingReasoning = ""
        var lastFlush = Date()
        var errorBody: Data?
        func flushPending(force: Bool = false) {
            guard !pendingContent.isEmpty || !pendingReasoning.isEmpty else { return }
            let now = Date()
            if force || now.timeIntervalSince(lastFlush) >= 0.024 {
                onEvent(.delta(content: pendingContent, reasoning: pendingReasoning, metrics: makeMetrics()))
                pendingContent.removeAll(keepingCapacity: true)
                pendingReasoning.removeAll(keepingCapacity: true)
                lastFlush = now
            }
        }
        streaming: for try await part in stream {
            try Task.checkCancellation()
            switch part {
            case .response(let response):
                guard let http = response as? HTTPURLResponse else {
                    throw AIClientError("Unexpected non-HTTP response.")
                }
                if !(200..<300).contains(http.statusCode) { errorBody = Data() }
            case .data(let data):
                if errorBody != nil {
                    errorBody?.append(data)
                    continue
                }
                for chunk in parser.feed(data) {
                    if let p = chunk.promptTokens { promptTokens = p }
                    if let c = chunk.completionTokens { serverCompletionTokens = c }
                    if chunk.isDone { break streaming }
                    if !chunk.content.isEmpty || !chunk.reasoning.isEmpty {
                        approxOutputChars += chunk.content.utf8.count + chunk.reasoning.utf8.count
                        pendingContent += chunk.content
                        pendingReasoning += chunk.reasoning
                    }
                }
                flushPending(force: false)
            case .finished(let response):
                if let errorBody { try validateHTTP(response: response, data: errorBody) }
            }
        }
        flushPending(force: true)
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

    func performData(for request: URLRequest) async throws -> (Data, URLResponse) {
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

#if canImport(FoundationNetworking)
/// Pieces of a streamed HTTP response, in arrival order.
enum AIStreamPart: @unchecked Sendable {
    case response(URLResponse)
    case data(Data)
    /// The body ended without a transport error.
    case finished(URLResponse)
}

/// Receives a response body chunk by chunk; FoundationNetworking has no `URLSession.bytes`.
private final class AIStreamingDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let continuation: AsyncThrowingStream<AIStreamPart, any Error>.Continuation
    private var response: URLResponse?

    init(_ continuation: AsyncThrowingStream<AIStreamPart, any Error>.Continuation) {
        self.continuation = continuation
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        self.response = response
        continuation.yield(.response(response))
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        continuation.yield(.data(data))
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        if let error {
            continuation.finish(throwing: error)
        } else {
            if let response = response ?? task.response { continuation.yield(.finished(response)) }
            continuation.finish()
        }
        session.finishTasksAndInvalidate()
    }
}

/// Holds the session and task so stream termination can cancel them from any thread.
private final class AIStreamHandle: @unchecked Sendable {
    let session: URLSession
    let task: URLSessionDataTask

    init(session: URLSession, task: URLSessionDataTask) {
        self.session = session
        self.task = task
    }

    func cancel() {
        task.cancel()
        session.invalidateAndCancel()
    }
}

extension AIClient {
    /// A response body as it arrives. Cancelling the consuming task cancels the request.
    static func byteStream(for request: URLRequest, timeout: TimeInterval) -> AsyncThrowingStream<AIStreamPart, any Error> {
        AsyncThrowingStream { continuation in
            let delegate = AIStreamingDelegate(continuation)
            let config = URLSessionConfiguration.default
            config.timeoutIntervalForRequest = timeout
            config.timeoutIntervalForResource = 600
            let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
            let handle = AIStreamHandle(session: session, task: session.dataTask(with: request))
            continuation.onTermination = { termination in
                if case .cancelled = termination { handle.cancel() }
            }
            handle.task.resume()
        }
    }
}
#endif
