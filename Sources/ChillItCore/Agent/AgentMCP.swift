import Foundation

/// A server of the Model Context Protocol, as `mcp.json` names it: a program that talks over its input and output.
public struct MCPServerConfig: Sendable, Equatable {
    public var name: String
    public var command: String
    public var arguments: [String]
    public var environment: [String: String]

    public static let file = "mcp.json"
    /// What a new file starts with. The server in it is off until the user turns it on.
    public static let example = """
    {
      "mcpServers": {
        "files": {
          "command": "npx",
          "args": ["-y", "@modelcontextprotocol/server-filesystem", "/a/folder"],
          "env": {},
          "disabled": true
        }
      }
    }

    """

    /// The format other programs use too. Throws when the text is no such file.
    public static func read(_ data: Data) throws -> [MCPServerConfig] {
        let root = try JSONDecoder().decode(JSONValue.self, from: data)
        let servers = root["mcpServers"]?.objectValue ?? root["servers"]?.objectValue ?? [:]
        return servers.sorted { $0.key < $1.key }.compactMap { name, value in
            guard value["disabled"]?.boolValue != true, let command = value["command"]?.stringValue, !command.isEmpty else { return nil }
            return MCPServerConfig(name: name, command: expand(command),
                                   arguments: (value["args"]?.arrayValue ?? []).compactMap(\.stringValue).map(expand),
                                   environment: (value["env"]?.objectValue ?? [:]).compactMapValues(\.stringValue).mapValues(expand))
        }
    }

    /// `${NAME}` is a variable of the environment, so that keys need not be in the file.
    static func expand(_ text: String) -> String {
        var result = text
        while let start = result.range(of: "${"), let end = result.range(of: "}", range: start.upperBound..<result.endIndex) {
            let value = Toolchain.environment()[String(result[start.upperBound..<end.lowerBound])] ?? ""
            result.replaceSubrange(start.lowerBound..<end.upperBound, with: value.replacingOccurrences(of: "${", with: "$"))
        }
        return result
    }
}

public struct MCPError: LocalizedError, Sendable {
    public let errorDescription: String?
    init(_ text: String) { errorDescription = text }
}

/// One running server.
final class MCPConnection: @unchecked Sendable {
    struct Tool: Sendable { let name: String, description: String, schema: JSONValue }
    static let version = "2025-06-18"
    private static let maxMessage = 16 * 1024 * 1024

    let config: MCPServerConfig
    private let process = Process()
    private var pipes: FileIOGate.LaunchedPipes?
    private let lock = NSLock()
    private var nextID = 1
    private var waiting: [Int: CheckedContinuation<JSONValue, any Error>] = [:]
    private var errorTail = ""
    private var isClosed = false
    private let sending = DispatchQueue(label: "ChillIt.MCP.send")

    init(_ config: MCPServerConfig) { self.config = config }
    deinit { close() }

    var isRunning: Bool { lock.locked { !isClosed } && process.isRunning }

    func start() async throws -> [Tool] {
        let hasPath = config.command.contains("/") || config.command.contains("\\")
        guard let program = hasPath ? URL(fileURLWithPath: (config.command as NSString).expandingTildeInPath) : ProcessRunner.locate(config.command) else {
            throw MCPError(L("\(config.command) was not found"))
        }
        process.executableURL = program
        process.arguments = config.arguments
        process.environment = Toolchain.environment().merging(config.environment) { $1 }
        process.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
        let pipes = try FileIOGate.launch(process, input: true, captureError: true)
        self.pipes = pipes
        // Pipes may not go to other threads on Windows and Linux, their handles may.
        let output = pipes.output.fileHandleForReading, errors = pipes.error?.fileHandleForReading
        Thread { [weak self] in
            var buffer = Data()
            while true {
                let chunk = output.availableData
                if chunk.isEmpty { break }
                buffer.append(chunk)
                while let end = buffer.firstIndex(of: 0x0A) {
                    let line = Data(buffer[..<end])
                    buffer.removeSubrange(...end)
                    self?.receive(line)
                }
                if buffer.count > Self.maxMessage { break }
            }
            self?.close()
        }.start()
        Thread { [weak self] in
            while let chunk = errors?.availableData, !chunk.isEmpty {
                self?.lock.locked { self.map { $0.errorTail = String(($0.errorTail + String(decoding: chunk, as: UTF8.self)).suffix(2000)) } }
            }
        }.start()

        // npx may have to download the server first.
        _ = try await request("initialize", ["protocolVersion": .string(Self.version), "capabilities": [:],
                                             "clientInfo": ["name": "ChillIt IDE", "version": "1"]], seconds: 60)
        send(["jsonrpc": "2.0", "method": "notifications/initialized"])
        var tools: [Tool] = [], cursor: String?
        for _ in 0..<20 {
            let page = try await request("tools/list", cursor.map { ["cursor": .string($0)] } ?? [:], seconds: 20)
            tools += (page["tools"]?.arrayValue ?? []).compactMap { tool in
                tool["name"]?.stringValue.map { Tool(name: $0, description: tool["description"]?.stringValue ?? "", schema: tool["inputSchema"] ?? ["type": "object"]) }
            }
            cursor = page["nextCursor"]?.stringValue
            if cursor == nil { break }
        }
        return tools
    }

    func call(_ tool: String, _ arguments: [String: JSONValue]) async throws -> JSONValue {
        try await request("tools/call", ["name": .string(tool), "arguments": .object(arguments)], seconds: 120)
    }

    private func request(_ method: String, _ params: JSONValue, seconds: Double) async throws -> JSONValue {
        let id = lock.locked { nextID += 1; return nextID }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let isOpen = lock.locked { if !isClosed { waiting[id] = continuation }; return !isClosed }
                guard isOpen else { return continuation.resume(throwing: stopped) }
                if Task.isCancelled { return finish(id, .failure(CancellationError())) }
                send(["jsonrpc": "2.0", "id": .number(Double(id)), "method": .string(method), "params": params])
                DispatchQueue.global().asyncAfter(deadline: .now() + seconds) { [weak self] in
                    self?.finish(id, .failure(MCPError(L("\(self?.config.name ?? "") did not answer in \(Int(seconds)) s"))))
                }
            }
        } onCancel: {
            send(["jsonrpc": "2.0", "method": "notifications/cancelled", "params": ["requestId": .number(Double(id))]])
            finish(id, .failure(CancellationError()))
        }
    }

    private var stopped: MCPError {
        let tail = lock.locked { errorTail }.trimmingCharacters(in: .whitespacesAndNewlines)
        return MCPError(L("\(config.name) stopped") + (tail.isEmpty ? "" : ": " + tail.suffix(400)))
    }

    private func finish(_ id: Int, _ result: Result<JSONValue, any Error>) {
        lock.locked { waiting.removeValue(forKey: id) }?.resume(with: result)
    }

    private func receive(_ line: Data) {
        guard let message = try? JSONDecoder().decode(JSONValue.self, from: line) else { return }
        if message["method"] != nil {
            // The server may ask too: only whether anybody is there.
            guard let id = message["id"] else { return }
            if message["method"]?.stringValue == "ping" { send(["jsonrpc": "2.0", "id": id, "result": [:]]) }
            else { send(["jsonrpc": "2.0", "id": id, "error": ["code": -32601, "message": "Not supported"]]) }
        } else if let id = message["id"]?.intValue {
            if let error = message["error"] { finish(id, .failure(MCPError(error["message"]?.stringValue ?? "error"))) }
            else { finish(id, .success(message["result"] ?? [:])) }
        }
    }

    private func send(_ message: JSONValue) {
        guard let input = pipes?.input?.fileHandleForWriting else { return }
        let data = message.encoded() + Data([0x0A])
        sending.async { try? input.write(contentsOf: data) }
    }

    func close() {
        let left = lock.locked {
            isClosed = true
            defer { waiting = [:] }
            return Array(waiting.values)
        }
        if process.isRunning { ProcessTree(root: UInt32(process.processIdentifier)).terminate() }
        for item in left { item.resume(throwing: stopped) }
    }
}

/// The user's MCP servers. They start with the first request that may use them and are shared by all chats.
public final class MCPHub: @unchecked Sendable {
    /// A tool of a server under the name the model calls it by.
    struct Entry: Sendable { let server: String, tool: String, spec: AgentToolSpec }
    static let prefix = "mcp_"

    private let lock = NSLock()
    private var configs: [MCPServerConfig] = []
    private var connections: [String: MCPConnection] = [:]
    private var entries: [Entry] = []
    private var starting: Task<[String], Never>?

    public init() {}

    public var isEmpty: Bool { lock.locked { configs.isEmpty } }

    /// Servers whose line changed stop; the next request starts them again.
    public func configure(_ new: [MCPServerConfig]) {
        let gone = lock.locked {
            let old = connections.filter { name, connection in !new.contains { $0.name == name && $0 == connection.config } }
            for name in old.keys { connections[name] = nil }
            entries.removeAll { old[$0.server] != nil }
            configs = new
            return Array(old.values)
        }
        for connection in gone { connection.close() }
    }

    /// Starts what does not run yet; returns what went wrong, for the user.
    public func start() async -> [String] {
        let task = lock.locked {
            if let starting { return starting }
            let task = Task.detached { [self] in await launch() }
            starting = task
            return task
        }
        let problems = await task.value
        lock.locked { if starting == task { starting = nil } }
        return problems
    }

    private func launch() async -> [String] {
        let missing = lock.locked { configs.filter { connections[$0.name]?.isRunning != true } }
        return await withTaskGroup(of: String?.self) { group in
            for config in missing {
                group.addTask { [self] in
                    let connection = MCPConnection(config)
                    do {
                        let tools = try await connection.start()
                        let isWanted = lock.locked {
                            guard configs.contains(config) else { return false }
                            connections[config.name] = connection
                            entries.removeAll { $0.server == config.name }
                            for tool in tools {
                                let name = Self.modelName(config.name, tool.name, taken: Set(entries.map(\.spec.name)))
                                entries.append(Entry(server: config.name, tool: tool.name, spec: AgentToolSpec(
                                    name: name, description: "[\(config.name)] " + tool.description.prefix(1000), parameters: tool.schema, effect: .process)))
                            }
                            return true
                        }
                        if !isWanted { connection.close() }
                        return nil
                    } catch {
                        connection.close()
                        return L("MCP server \(config.name): \(error.localizedDescription)")
                    }
                }
            }
            return await group.reduce(into: []) { if let problem = $1 { $0.append(problem) } }.sorted()
        }
    }

    var specs: [AgentToolSpec] { lock.locked { entries.map(\.spec).sorted { $0.name < $1.name } } }

    /// Names of tools have at most 64 letters, digits, `_` and `-`.
    static func modelName(_ server: String, _ tool: String, taken: Set<String>) -> String {
        let name = String((prefix + server + "_" + tool).map { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") ? $0 : "_" }.prefix(60))
        guard taken.contains(name) else { return name }
        return (2...999).lazy.map { "\(name)_\($0)" }.first { !taken.contains($0) } ?? name
    }

    func call(_ name: String, _ arguments: [String: JSONValue]) async throws -> AgentToolResult {
        let found = lock.locked { entries.first { $0.spec.name == name }.map { ($0.tool, connections[$0.server]) } }
        guard let (tool, connection) = found, let connection, connection.isRunning else {
            throw AgentToolError("SERVER_STOPPED", "The MCP server of \(name) does not run", recovery: "Go on without it and tell the user")
        }
        let reply = try await connection.call(tool, arguments)
        let parts = (reply["content"]?.arrayValue ?? []).map { item -> String in
            if let text = item["text"]?.stringValue ?? item["resource"]?["text"]?.stringValue { return text }
            return "[\(item["type"]?.stringValue ?? "content") \(item["mimeType"]?.stringValue ?? item["uri"]?.stringValue ?? "") left out]"
        }
        let text = parts.joined(separator: "\n")
        if reply["isError"]?.boolValue == true { return .failure("MCP_TOOL_FAILED", text.isEmpty ? "The tool failed" : String(text.prefix(4000))) }
        if text.isEmpty, let structured = reply["structuredContent"] { return .success(structured) }
        return .success(["content": .string(text)])
    }

    public func close() {
        let all = lock.locked { defer { connections = [:]; entries = [] }; return Array(connections.values) }
        for connection in all { connection.close() }
    }
}
