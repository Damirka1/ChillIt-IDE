import Foundation

/// Configuration for a single OpenAI-compatible AI model endpoint (cloud API or local/work server
/// such as vLLM, llama.cpp, Ollama, or LM Studio).
public struct AIModelProfile: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var name: String
    /// Base URL including `/v1` when required by the server (e.g. `https://api.deepseek.com/v1`,
    /// `http://localhost:8000/v1`), or an environment-variable reference such as `$LLM_URL`.
    public var baseURL: String
    /// Model identifier sent in the `model` field of chat/completion requests. Empty picks a model
    /// from the server's `/models`: the one whose context length matches `contextWindow`.
    public var modelID: String
    /// Literal API key or an environment-variable reference prefixed with `$` (e.g. `$DEEPSEEK_KEY`).
    /// Empty is allowed for local/LAN inference servers without authentication.
    public var apiKey: String
    /// Total model context window in tokens (e.g. 131_072 for 128K, 262_144 for 256K, 1_048_576 for 1M).
    public var contextWindow: Int
    /// Maximum output tokens per chat/edit response.
    public var maxOutputTokens: Int
    /// Sampling temperature for chat/edit requests (inline completion automatically uses low temperature).
    public var temperature: Double

    public init(
        id: String,
        name: String,
        baseURL: String,
        modelID: String,
        apiKey: String = "",
        contextWindow: Int = 131_072,
        maxOutputTokens: Int = 4096,
        temperature: Double = 0.2
    ) {
        self.id = id
        self.name = name
        self.baseURL = baseURL
        self.modelID = modelID
        self.apiKey = apiKey
        self.contextWindow = contextWindow
        self.maxOutputTokens = maxOutputTokens
        self.temperature = temperature
    }

    public mutating func normalize() {
        id = id.trimmingCharacters(in: .whitespacesAndNewlines)
        if id.isEmpty { id = UUID().uuidString }
        name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty { name = modelID.isEmpty ? "Custom Model" : modelID }
        baseURL = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while baseURL.hasSuffix("/") { baseURL.removeLast() }
        modelID = modelID.trimmingCharacters(in: .whitespacesAndNewlines)
        apiKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        contextWindow = min(max(contextWindow, 4_096), 2_097_152)
        maxOutputTokens = min(max(maxOutputTokens, 256), 65_536)
        temperature = min(max(temperature, 0.0), 2.0)
    }

    /// Compact human-readable context size badge (e.g. `128K`, `256K`, `1M`).
    public var contextBadge: String {
        if contextWindow >= 1_000_000 {
            let m = Double(contextWindow) / 1_048_576.0
            return m == floor(m) ? "\(Int(m))M" : String(format: "%.1fM", m)
        }
        return "\(contextWindow / 1024)K"
    }

    /// The base URL with a `$VAR` reference resolved from `env` or the process environment, and
    /// `/v1` added when the URL has no path (vLLM, llama.cpp and most servers serve the API there).
    public func resolvedBaseURL(env: [String: String] = [:]) -> String {
        var value = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.hasPrefix("$") {
            let name = String(value.dropFirst())
            value = env[name] ?? ProcessInfo.processInfo.environment[name] ?? ""
            value = value.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        while value.hasSuffix("/") { value.removeLast() }
        if let url = URL(string: value), let host = url.host, !host.isEmpty, url.path.isEmpty || url.path == "/" {
            value += "/v1"
        }
        return value
    }

    /// Hosted APIs (DeepSeek, OpenAI, …) reject or ignore server-specific fields such as
    /// `chat_template_kwargs`; self-hosted servers (vLLM, llama.cpp) understand them.
    public func isHostedAPI(env: [String: String] = [:]) -> Bool {
        let host = URL(string: resolvedBaseURL(env: env))?.host?.lowercased() ?? ""
        return ["deepseek.com", "openai.com", "anthropic.com", "googleapis.com", "openrouter.ai", "mistral.ai", "groq.com"]
            .contains { host == $0 || host.hasSuffix("." + $0) }
    }

    /// Resolves the effective API key from either a literal value or a `$VAR` reference
    /// looked up in process environment and `.env` files.
    public func resolvedAPIKey(env: [String: String] = [:]) -> String {
        let trimmed = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("$") {
            let varName = String(trimmed.dropFirst())
            if let value = env[varName], !value.isEmpty { return value }
            if let value = ProcessInfo.processInfo.environment[varName], !value.isEmpty { return value }
            return ""
        }
        if !trimmed.isEmpty { return trimmed }
        // Auto-resolve DEEPSEEK_KEY for DeepSeek endpoints when the key field is left blank.
        if baseURL.lowercased().contains("deepseek.com") {
            if let value = env["DEEPSEEK_KEY"], !value.isEmpty { return value }
            if let value = env["DEEPSEEK_API_KEY"], !value.isEmpty { return value }
            if let value = ProcessInfo.processInfo.environment["DEEPSEEK_KEY"], !value.isEmpty { return value }
            if let value = ProcessInfo.processInfo.environment["DEEPSEEK_API_KEY"], !value.isEmpty { return value }
        }
        return ""
    }

    /// Built-in starter profiles covering DeepSeek V4.1 Flash and local/work Qwen4 & Gemma4 models.
    public static let defaults: [AIModelProfile] = [
        AIModelProfile(
            id: "deepseek-flash",
            name: "DeepSeek V4.1 Flash",
            baseURL: "https://api.deepseek.com/v1",
            modelID: "deepseek-flash",
            apiKey: "$DEEPSEEK_KEY",
            contextWindow: 1_048_576,
            maxOutputTokens: 8192,
            temperature: 0.2
        ),
        // Self-hosted server from `.env`: `LLM_URL` and `LLM_API`. The model is picked from the
        // server's list by context length (128K Qwen, 256K Gemma) unless a model ID is set.
        AIModelProfile(
            id: "qwen4-35b-a3b",
            name: "Qwen 4 35B A3B (Work)",
            baseURL: "$LLM_URL",
            modelID: "",
            apiKey: "$LLM_API",
            contextWindow: 131_072,
            maxOutputTokens: 4096,
            temperature: 0.2
        ),
        AIModelProfile(
            id: "gemma4-27b-a4b",
            name: "Gemma 4 27B A4B (Work)",
            baseURL: "$LLM_URL",
            modelID: "",
            apiKey: "$LLM_API",
            contextWindow: 262_144,
            maxOutputTokens: 4096,
            temperature: 0.2
        ),
    ]
}

/// Persisted AI assistant, inline autocomplete, and inline edit configuration.
public struct AISettings: Codable, Equatable, Sendable {
    public static let debounceOptionsMs = [200, 350, 500, 800]
    public static let completionMaxTokenOptions = [64, 128, 256]
    public static let contextWindowOptions = [32_768, 65_536, 131_072, 262_144, 524_288, 1_048_576]
    public static let maxOutputTokenOptions = [1024, 2048, 4096, 8192, 16384]
    public static let temperatureOptions: [Double] = [0.0, 0.2, 0.5, 0.7, 1.0]
    public static let fileContextKBOptions = [24, 64, 160]

    public var enabled: Bool = true
    public var inlineCompletionEnabled: Bool = true
    public var inlineCompletionDebounceMs: Int = 350
    public var inlineCompletionMaxTokens: Int = 128
    public var includeActiveFileContext: Bool = true
    /// Lets reasoning models (Qwen) think before answering in chat. Inline completion and Cmd+K
    /// always ask for a direct answer: thinking would spend their small token budget.
    public var chatThinking: Bool = true
    /// Code from the active file sent with a chat message, around the cursor or selection. The
    /// server reads it all before answering, so a whole large file delays the first token.
    public var fileContextKB: Int = 24
    /// The self-hosted Qwen profile: fast MoE for completions, configured from `.env`.
    public var activeChatProfileID: String = "qwen4-35b-a3b"
    public var activeCompletionProfileID: String = "qwen4-35b-a3b"
    public var profiles: [AIModelProfile] = AIModelProfile.defaults
    /// Whether the AI panel starts in Agent mode instead of Ask mode.
    public var agentMode: Bool = false
    /// Whether the agent may run shell commands / programs.
    public var agentAllowProcesses: Bool = false
    /// Whether the agent may access the web (search / fetch).
    public var agentAllowNetwork: Bool = false
    /// Whether the agent is restricted to read-only planning without editing files.
    public var agentPlanOnly: Bool = false

    public init() {
        normalize()
    }

    public var activeChatProfile: AIModelProfile {
        profiles.first(where: { $0.id == activeChatProfileID }) ?? profiles.first ?? AIModelProfile.defaults[0]
    }

    public var activeCompletionProfile: AIModelProfile {
        profiles.first(where: { $0.id == activeCompletionProfileID }) ?? activeChatProfile
    }

    public mutating func normalize() {
        if profiles.isEmpty {
            profiles = AIModelProfile.defaults
        }
        var seen: Set<String> = []
        profiles = profiles.compactMap { profile in
            var p = profile
            p.normalize()
            return seen.insert(p.id).inserted ? p : nil
        }
        if profiles.isEmpty {
            profiles = AIModelProfile.defaults
        }
        if !profiles.contains(where: { $0.id == activeChatProfileID }) {
            activeChatProfileID = profiles[0].id
        }
        if !profiles.contains(where: { $0.id == activeCompletionProfileID }) {
            activeCompletionProfileID = activeChatProfileID
        }
        if !Self.debounceOptionsMs.contains(inlineCompletionDebounceMs) {
            inlineCompletionDebounceMs = 350
        }
        if !Self.fileContextKBOptions.contains(fileContextKB) {
            fileContextKB = 24
        }
        if !Self.completionMaxTokenOptions.contains(inlineCompletionMaxTokens) {
            inlineCompletionMaxTokens = 128
        }
    }

    public mutating func updateProfile(_ updated: AIModelProfile) {
        var profile = updated
        profile.normalize()
        if let index = profiles.firstIndex(where: { $0.id == profile.id }) {
            profiles[index] = profile
        } else {
            profiles.append(profile)
        }
        normalize()
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func value<T: Decodable>(_ key: CodingKeys, _ fallback: T) -> T {
            ((try? c.decodeIfPresent(T.self, forKey: key)) ?? nil) ?? fallback
        }
        let d = AISettings()
        enabled = value(.enabled, d.enabled)
        inlineCompletionEnabled = value(.inlineCompletionEnabled, d.inlineCompletionEnabled)
        inlineCompletionDebounceMs = value(.inlineCompletionDebounceMs, d.inlineCompletionDebounceMs)
        inlineCompletionMaxTokens = value(.inlineCompletionMaxTokens, d.inlineCompletionMaxTokens)
        includeActiveFileContext = value(.includeActiveFileContext, d.includeActiveFileContext)
        chatThinking = value(.chatThinking, d.chatThinking)
        fileContextKB = value(.fileContextKB, d.fileContextKB)
        activeChatProfileID = value(.activeChatProfileID, d.activeChatProfileID)
        activeCompletionProfileID = value(.activeCompletionProfileID, d.activeCompletionProfileID)
        profiles = value(.profiles, d.profiles)
        agentMode = value(.agentMode, d.agentMode)
        agentAllowProcesses = value(.agentAllowProcesses, d.agentAllowProcesses)
        agentAllowNetwork = value(.agentAllowNetwork, d.agentAllowNetwork)
        agentPlanOnly = value(.agentPlanOnly, d.agentPlanOnly)
        normalize()
    }
}

/// Lightweight `.env` file parser so API keys (like `DEEPSEEK_KEY`) can be loaded from
/// workspace or IDE root directories without storing secrets inside preferences JSON.
public enum DotEnvLoader {
    /// Parses `KEY=VALUE` lines (ignoring `#` comments and optional single/double quotes).
    public static func parse(_ text: String) -> [String: String] {
        var result: [String: String] = [:]
        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            let stripped = line.hasPrefix("export ") ? String(line.dropFirst(7)).trimmingCharacters(in: .whitespaces) : line
            guard let eq = stripped.firstIndex(of: "=") else { continue }
            let key = stripped[..<eq].trimmingCharacters(in: .whitespaces)
            guard !key.isEmpty else { continue }
            var value = stripped[stripped.index(after: eq)...].trimmingCharacters(in: .whitespaces)
            if value.count >= 2,
               (value.hasPrefix("\"") && value.hasSuffix("\"")) || (value.hasPrefix("'") && value.hasSuffix("'")) {
                value = String(value.dropFirst().dropLast())
            }
            result[key] = value
        }
        return result
    }

    /// Loads and merges `.env` files from the provided directories (later directories override earlier ones).
    public static func load(directories: [URL]) -> [String: String] {
        var merged: [String: String] = [:]
        var visited: Set<String> = []
        for dir in directories {
            let envURL = dir.appendingPathComponent(".env").standardizedFileURL
            let path = WorkspacePaths.display(envURL)
            guard visited.insert(path).inserted else { continue }
            guard let data = try? Data(contentsOf: envURL),
                  let text = String(data: data, encoding: .utf8) else { continue }
            for (k, v) in parse(text) {
                merged[k] = v
            }
        }
        return merged
    }
}
