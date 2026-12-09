import Foundation
import Synchronization

// MARK: - Framing

/// LSP base protocol framing: `Content-Length: N\r\n\r\n` + N bytes of JSON.
public enum LSPFraming {
    public static func frame(_ body: Data) -> Data {
        var data = Data("Content-Length: \(body.count)\r\n\r\n".utf8)
        data.append(body)
        return data
    }
}

/// Splits a byte stream into message bodies; bytes may arrive in any chunks.
public struct LSPFrameDecoder: Sendable {
    private var buffer = Data()

    public init() {}

    public mutating func append(_ data: Data) -> [Data] {
        buffer.append(data)
        var bodies: [Data] = []
        let separator = Data("\r\n\r\n".utf8)
        while let headerEnd = buffer.range(of: separator) {
            let header = String(decoding: buffer[buffer.startIndex..<headerEnd.lowerBound], as: UTF8.self)
            var length: Int?
            for line in header.split(separator: "\r\n") {
                let parts = line.split(separator: ":", maxSplits: 1)
                if parts.count == 2, parts[0].trimmingCharacters(in: .whitespaces).lowercased() == "content-length" {
                    length = Int(parts[1].trimmingCharacters(in: .whitespaces))
                }
            }
            guard let length else {
                // Malformed header: drop it and resynchronize.
                buffer.removeSubrange(buffer.startIndex..<headerEnd.upperBound)
                continue
            }
            let bodyStart = headerEnd.upperBound
            guard buffer.distance(from: bodyStart, to: buffer.endIndex) >= length else { break }
            let bodyEnd = buffer.index(bodyStart, offsetBy: length)
            bodies.append(Data(buffer[bodyStart..<bodyEnd]))
            buffer.removeSubrange(buffer.startIndex..<bodyEnd)
        }
        return bodies
    }
}

// MARK: - Positions and URIs

public enum LSPText {
    /// LSP `character` (UTF-16 code units) for a Character column of `line`.
    public static func utf16Offset(ofColumn column: Int, in line: String) -> Int {
        line.prefix(max(0, column)).utf16.count
    }

    /// Character column for an LSP `character` (UTF-16 code units) in `line`.
    public static func column(ofUTF16Offset offset: Int, in line: String) -> Int {
        var units = 0
        var column = 0
        for character in line {
            let width = character.utf16.count
            if units + width > offset { break }
            units += width
            column += 1
        }
        return column
    }

    public static func uri(for url: URL) -> String {
        let path = WorkspacePaths.display(url)
        let encoded = path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? path
        return encoded.hasPrefix("/") ? "file://" + encoded : "file:///" + encoded
    }

    public static func url(forURI uri: String) -> URL? {
        guard uri.hasPrefix("file://"), let url = URL(string: uri) else { return nil }
        return URL(fileURLWithPath: WorkspacePaths.display(url))
    }
}

// MARK: - Results

public struct LSPDiagnostic: Sendable, Equatable {
    public enum Severity: Int, Sendable { case error = 1, warning = 2, information = 3, hint = 4 }
    public let line: Int
    /// UTF-16 offsets as sent by the server.
    public let startCharacter: Int
    public let endLine: Int
    public let endCharacter: Int
    public let severity: Severity
    public let message: String
    public let source: String?

    static func parse(_ value: JSONValue) -> LSPDiagnostic? {
        guard let range = value["range"], let start = range["start"], let end = range["end"],
              let line = start["line"]?.intValue, let character = start["character"]?.intValue,
              let message = value["message"]?.stringValue else { return nil }
        return LSPDiagnostic(line: line, startCharacter: character,
                             endLine: end["line"]?.intValue ?? line, endCharacter: end["character"]?.intValue ?? character,
                             severity: Severity(rawValue: value["severity"]?.intValue ?? 1) ?? .error,
                             message: message, source: value["source"]?.stringValue)
    }
}

public struct LSPCompletionItem: Sendable, Equatable {
    public let label: String
    public let detail: String?
    /// Text to insert (insertText or textEdit.newText, else the label).
    public let insertText: String
    /// LSP CompletionItemKind (2 method, 3 function, 6 variable, 7 class, 14 keyword…).
    public let kind: Int
    public let sortText: String

    static func parse(_ value: JSONValue) -> LSPCompletionItem? {
        guard let label = value["label"]?.stringValue else { return nil }
        let edit = value["textEdit"]?["newText"]?.stringValue
        var insert = edit ?? value["insertText"]?.stringValue ?? label
        // Snippets: drop placeholders like ${1:name} and $0 rather than inserting them literally.
        if value["insertTextFormat"]?.intValue == 2 { insert = LSPCompletionItem.stripSnippet(insert) }
        return LSPCompletionItem(label: label.trimmingCharacters(in: .whitespaces), detail: value["detail"]?.stringValue,
                                 insertText: insert, kind: value["kind"]?.intValue ?? 1,
                                 sortText: value["sortText"]?.stringValue ?? label)
    }

    static func stripSnippet(_ text: String) -> String {
        var result = ""
        var i = text.startIndex
        while i < text.endIndex {
            if text[i] == "$" {
                let next = text.index(after: i)
                if next < text.endIndex, text[next] == "{" {
                    // ${n:default} -> default
                    if let close = text[next...].firstIndex(of: "}") {
                        let inner = text[text.index(after: next)..<close]
                        if let colon = inner.firstIndex(of: ":") { result += inner[inner.index(after: colon)...] }
                        i = text.index(after: close)
                        continue
                    }
                } else if next < text.endIndex, text[next].isNumber {
                    i = text.index(after: next)
                    continue
                }
            }
            result.append(text[i])
            i = text.index(after: i)
        }
        return result
    }
}

public struct LSPLocation: Sendable, Equatable {
    public let url: URL
    public let line: Int
    public let character: Int

    static func parse(_ value: JSONValue) -> LSPLocation? {
        // Location or LocationLink.
        let uri = value["uri"]?.stringValue ?? value["targetUri"]?.stringValue
        let range = value["range"] ?? value["targetSelectionRange"] ?? value["targetRange"]
        guard let uri, let url = LSPText.url(forURI: uri), let start = range?["start"],
              let line = start["line"]?.intValue else { return nil }
        return LSPLocation(url: url, line: line, character: start["character"]?.intValue ?? 0)
    }
}

// MARK: - Client

/// A language server process speaking LSP over stdio. Callbacks run on a
/// background thread; hop to the main thread before touching UI.
public final class LanguageServerClient: @unchecked Sendable {
    public let command: [String]
    public let root: URL
    public let name: String

    public var onDiagnostics: (@Sendable (URL, [LSPDiagnostic]) -> Void)?
    public var onExit: (@Sendable (String) -> Void)?

    private let process = Process()
    /// Created with the process inside FileIOGate.
    private var input: Pipe!
    private var output: Pipe!
    private let state = Mutex(State())
    private let writeLock = NSLock()

    private struct State {
        var nextID = 1
        var pending: [Int: @Sendable (JSONValue?) -> Void] = [:]
        var initialized = false
        var queued: [Data] = []
        var versions: [String: Int] = [:]
        var decoder = LSPFrameDecoder()
        var stopped = false
    }

    public init(name: String, command: [String], root: URL) {
        self.name = name
        self.command = command
        self.root = root
    }

    public func start(initializationOptions: JSONValue = nil) throws {
        guard let tool = command.first else { throw ProcessRunner.Failure.toolNotFound("language server") }
        let data = WorkspacePaths.display(Toolchain.workspaceData(tool: name, root: root))
        let token = WorkspacePaths.display(URL(fileURLWithPath: LanguageServerCatalog.workspaceDataToken))
        let executable = tool.contains("/") || tool.contains("\\") ? URL(fileURLWithPath: tool) : ProcessRunner.locate(tool)
        guard let executable else { throw ProcessRunner.Failure.toolNotFound(tool) }
        process.executableURL = executable
        process.arguments = command.dropFirst().map { $0.hasPrefix(token) ? data + $0.dropFirst(token.count) : $0 }
        process.currentDirectoryURL = root

        process.terminationHandler = { [weak self] proc in
            guard let self else { return }
            let wasStopped = self.state.withLock { $0.stopped }
            if !wasStopped { self.onExit?("\(self.name) stopped (exit code \(proc.terminationStatus)).") }
        }
        let pipes = try FileIOGate.launch(process, input: true, captureError: false)
        input = pipes.input
        output = pipes.output
        let reader = Thread { [weak self] in self?.readLoop() }
        reader.name = "ChillIt LSP reader (\(name))"
        reader.start()

        let params: JSONValue = [
            "processId": .number(Double(ProcessInfo.processInfo.processIdentifier)),
            "rootUri": .string(LSPText.uri(for: root)),
            "workspaceFolders": [["uri": .string(LSPText.uri(for: root)), "name": .string(root.lastPathComponent)]],
            "initializationOptions": initializationOptions,
            "capabilities": [
                "general": ["positionEncodings": ["utf-16"]],
                "textDocument": [
                    "synchronization": ["didSave": true, "dynamicRegistration": false],
                    "publishDiagnostics": ["relatedInformation": false],
                    "completion": ["completionItem": ["snippetSupport": false]],
                    "definition": ["linkSupport": true],
                    "hover": ["contentFormat": ["plaintext"]]
                ],
                "workspace": ["configuration": true, "workspaceFolders": true]
            ]
        ]
        sendRequest("initialize", params, beforeInitialized: true) { [weak self] _ in
            guard let self else { return }
            self.sendNotification("initialized", [:], beforeInitialized: true)
            let queued = self.state.withLock { state -> [Data] in
                state.initialized = true
                defer { state.queued.removeAll() }
                return state.queued
            }
            for message in queued { self.write(message) }
        }
    }

    public func stop() {
        let alreadyStopped = state.withLock { state -> Bool in
            defer { state.stopped = true }
            return state.stopped
        }
        guard !alreadyStopped else { return }
        sendRequest("shutdown", nil) { [weak self] _ in
            self?.sendNotification("exit", nil)
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + 2) { [process] in
            if process.isRunning { process.terminate() }
        }
    }

    // MARK: Documents (full text sync)

    public func open(_ url: URL, languageID: String, text: String) {
        let uri = LSPText.uri(for: url)
        state.withLock { $0.versions[uri] = 1 }
        sendNotification("textDocument/didOpen", [
            "textDocument": ["uri": .string(uri), "languageId": .string(languageID), "version": 1, "text": .string(text)]
        ])
    }

    public func change(_ url: URL, text: String) {
        let uri = LSPText.uri(for: url)
        let version = state.withLock { state -> Int in
            let next = (state.versions[uri] ?? 1) + 1
            state.versions[uri] = next
            return next
        }
        sendNotification("textDocument/didChange", [
            "textDocument": ["uri": .string(uri), "version": .number(Double(version))],
            "contentChanges": [["text": .string(text)]]
        ])
    }

    public func save(_ url: URL) {
        sendNotification("textDocument/didSave", ["textDocument": ["uri": .string(LSPText.uri(for: url))]])
    }

    public func close(_ url: URL) {
        let uri = LSPText.uri(for: url)
        state.withLock { _ = $0.versions.removeValue(forKey: uri) }
        sendNotification("textDocument/didClose", ["textDocument": ["uri": .string(uri)]])
    }

    // MARK: Requests

    private func position(_ url: URL, _ line: Int, _ character: Int) -> JSONValue {
        ["textDocument": ["uri": .string(LSPText.uri(for: url))],
         "position": ["line": .number(Double(line)), "character": .number(Double(character))]]
    }

    public func completion(_ url: URL, line: Int, character: Int,
                           completion: @escaping @Sendable ([LSPCompletionItem]) -> Void) {
        sendRequest("textDocument/completion", position(url, line, character)) { result in
            let items = result?["items"]?.arrayValue ?? result?.arrayValue ?? []
            completion(items.compactMap(LSPCompletionItem.parse).sorted { $0.sortText < $1.sortText })
        }
    }

    public func definition(_ url: URL, line: Int, character: Int,
                           completion: @escaping @Sendable ([LSPLocation]) -> Void) {
        sendRequest("textDocument/definition", position(url, line, character)) { result in
            guard let result else { return completion([]) }
            if let array = result.arrayValue {
                completion(array.compactMap(LSPLocation.parse))
            } else {
                completion([LSPLocation.parse(result)].compactMap { $0 })
            }
        }
    }

    public func hover(_ url: URL, line: Int, character: Int, completion: @escaping @Sendable (String?) -> Void) {
        sendRequest("textDocument/hover", position(url, line, character)) { result in
            let contents = result?["contents"]
            let text = contents?["value"]?.stringValue ?? contents?.stringValue
                ?? contents?.arrayValue?.compactMap { $0.stringValue ?? $0["value"]?.stringValue }.joined(separator: "\n")
            completion(text)
        }
    }

    func executeCommand(_ command: String, completion: @escaping @Sendable (JSONValue?) -> Void) {
        sendRequest("workspace/executeCommand", ["command": .string(command), "arguments": []], reply: completion)
    }

    // MARK: Transport

    private func sendRequest(_ method: String, _ params: JSONValue?, beforeInitialized: Bool = false,
                             reply: @escaping @Sendable (JSONValue?) -> Void) {
        let id = state.withLock { state -> Int in
            defer { state.nextID += 1 }
            state.pending[state.nextID] = reply
            return state.nextID
        }
        var message: [String: JSONValue] = ["jsonrpc": "2.0", "id": .number(Double(id)), "method": .string(method)]
        if let params { message["params"] = params }
        enqueue(JSONValue.object(message).encoded(), beforeInitialized: beforeInitialized)
    }

    private func sendNotification(_ method: String, _ params: JSONValue?, beforeInitialized: Bool = false) {
        var message: [String: JSONValue] = ["jsonrpc": "2.0", "method": .string(method)]
        if let params { message["params"] = params }
        enqueue(JSONValue.object(message).encoded(), beforeInitialized: beforeInitialized)
    }

    private func respond(id: JSONValue, result: JSONValue) {
        write(JSONValue.object(["jsonrpc": "2.0", "id": id, "result": result]).encoded())
    }

    private func enqueue(_ body: Data, beforeInitialized: Bool) {
        let sendNow = state.withLock { state -> Bool in
            if state.initialized || beforeInitialized { return true }
            state.queued.append(body)
            return false
        }
        if sendNow { write(body) }
    }

    private func write(_ body: Data) {
        writeLock.lock()
        defer { writeLock.unlock() }
        try? input.fileHandleForWriting.write(contentsOf: LSPFraming.frame(body))
    }

    private func readLoop() {
        let reader = output.fileHandleForReading
        while true {
            let chunk = reader.availableData
            if chunk.isEmpty { break }
            let bodies = state.withLock { $0.decoder.append(chunk) }
            for body in bodies {
                if let message = JSONValue.decode(body) { handle(message) }
            }
        }
    }

    private func handle(_ message: JSONValue) {
        if let method = message["method"]?.stringValue {
            if let id = message["id"] {
                // A request from the server: answer what we can so it does not wait.
                switch method {
                case "workspace/configuration":
                    let count = message["params"]?["items"]?.arrayValue?.count ?? 1
                    respond(id: id, result: .array(Array(repeating: .null, count: count)))
                default:
                    respond(id: id, result: .null)
                }
            } else if method == "textDocument/publishDiagnostics",
                      let uri = message["params"]?["uri"]?.stringValue, let url = LSPText.url(forURI: uri) {
                let diagnostics = message["params"]?["diagnostics"]?.arrayValue?.compactMap(LSPDiagnostic.parse) ?? []
                onDiagnostics?(url, diagnostics)
            }
            return
        }
        guard let id = message["id"]?.intValue else { return }
        let reply = state.withLock { $0.pending.removeValue(forKey: id) }
        reply?(message["error"] == nil ? message["result"] : nil)
    }
}

// MARK: - Catalog

/// Which server handles which language, and the LSP language id to send.
public enum LanguageServerCatalog {
    public struct Entry: Sendable {
        public let name: String
        public let languageID: String
        /// Alternatives in order of preference; the first one found on PATH is used.
        public let commands: [[String]]
        public let installHint: String
    }

    public static func entry(for language: SourceLanguage, fileName: String = "") -> Entry? {
        switch language {
        case .swift:
            return Entry(name: "SourceKit-LSP", languageID: "swift", commands: [["sourcekit-lsp"]],
                         installHint: "sourcekit-lsp comes with the Swift toolchain. Set it in Settings → SDKs.")
        case .cpp:
            let isC = fileName.lowercased().hasSuffix(".c")
            return Entry(name: "clangd", languageID: isC ? "c" : "cpp",
                         commands: [Toolchain.clangdCommand(), ["clangd"]].compactMap { $0 },
                         installHint: "The bundled clangd is missing. Run Scripts/fetch-tools.swift.")
        case .python:
            return Entry(name: "Pyright", languageID: "python",
                         commands: [Toolchain.pyrightCommand(), ["pyright-langserver", "--stdio"],
                                    ["basedpyright-langserver", "--stdio"], ["pylsp"]].compactMap { $0 },
                         installHint: "The bundled Pyright is missing. Run Scripts/fetch-tools.swift.")
        case .csharp:
            return Entry(name: "C# (csharp-ls)", languageID: "csharp",
                         commands: [Toolchain.csharpCommand(), ["csharp-ls"]].compactMap { $0 },
                         installHint: "C# analysis runs on the .NET SDK. Set it in Settings → SDKs.")
        case .kotlin:
            return Entry(name: "Kotlin Language Server", languageID: "kotlin",
                         commands: [Toolchain.kotlinServerCommand(), ["kotlin-language-server"]].compactMap { $0 },
                         installHint: "The bundled Kotlin Language Server is missing. Run Scripts/fetch-tools.swift.")
        case .java:
            let custom = ProcessInfo.processInfo.environment["CHILLIT_JDTLS"]
            let bundled = Toolchain.jdtlsCommand(data: URL(fileURLWithPath: workspaceDataToken))
            return Entry(name: "Eclipse JDT LS", languageID: "java",
                         commands: [custom.map { [$0] }, bundled, ["jdtls"]].compactMap { $0 },
                         installHint: "The bundled JDT LS is missing. Run Scripts/fetch-tools.swift.")
        case .json, .markdown, .plainText:
            return nil
        }
    }

    /// Stands for the per-workspace data folder in a command; the client replaces it at start.
    public static let workspaceDataToken = "/chillit-workspace-data"

    /// The first available command for `entry`, or nil when none is installed.
    public static func availableCommand(for entry: Entry) -> [String]? {
        entry.commands.first { command in
            guard let tool = command.first else { return false }
            if tool.contains("/") || tool.contains("\\") { return FileManager.default.isExecutableFile(atPath: tool) }
            return ProcessRunner.locate(tool) != nil
        }
    }
}
