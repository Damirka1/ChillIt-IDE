import AlloyApp
import ChillItCore
import Foundation
import Synchronization

/// Runs one language server per (language, project root), keeps open
/// documents in sync and hands results to the main thread through `drain()`.
@MainActor
final class LanguageServices {
    enum Event {
        case usageCount(Int, [LSPLocation]?)
        case refreshCounts(String)
        case semantic(String, SemanticHighlighting?)
        case diagnostics(URL, [LSPDiagnostic])
        case completion(request: Int, [LSPCompletionItem])
        /// What a new name of a file changes in others.
        case fileRename(request: Int, LSPWorkspaceEdit)
        case hierarchy(request: Int, [LSPHierarchy.Item])
        /// The import and other edits that go along with a chosen completion.
        case completionEdits(request: Int, [LSPTextEdit])
        case definition(request: Int, DefinitionTarget)
        case references(request: Int, [LSPLocation])
        /// nil when the server cannot format the document.
        case formatting(request: Int, [LSPTextEdit]?)
        case rename(request: Int, Result<LSPWorkspaceEdit, LSPRequestError>)
        case hover(request: Int, String?)
        case signatureHelp(request: Int, LSPSignatureHelp?)
        /// One server's answer; several may arrive for one request.
        case workspaceSymbols(request: Int, [LSPWorkspaceSymbol])
        case symbols(request: Int, [LSPSymbol])
        case inlayHints(request: Int, [LSPInlayHint])
        case selectionRanges(request: Int, [LSPRange])
        case codeActions(request: Int, [LSPCodeAction])
        case resolvedAction(request: Int, LSPCodeAction)
        case commandFailed(LSPRequestError)
        /// An edit the server asked the editor to apply (`workspace/applyEdit`).
        case applyEdit(LSPWorkspaceEdit)
        case serverLog(String)
    }

    /// Server events gathered from reader threads.
    private final class Inbox: Sendable {
        let events = Mutex<[SendableEvent]>([])
    }

    private enum SendableEvent: Sendable {
        case usageCount(Int, [LSPLocation]?)
        case refresh(ObjectIdentifier)
        case exited(ObjectIdentifier)
        case semantic(String, UUID, SemanticHighlighting?)
        case diagnostics(URL, [LSPDiagnostic])
        case completion(Int, [LSPCompletionItem])
        case completionEdits(Int, [LSPTextEdit])
        case definition(Int, DefinitionTarget)
        case references(Int, [LSPLocation])
        case formatting(Int, [LSPTextEdit]?)
        case fileRename(Int, LSPWorkspaceEdit)
        case hierarchy(Int, [LSPHierarchy.Item])
        case rename(Int, Result<LSPWorkspaceEdit, LSPRequestError>)
        case hover(Int, String?)
        case signatureHelp(Int, LSPSignatureHelp?)
        case workspaceSymbols(Int, [LSPWorkspaceSymbol])
        case symbols(Int, [LSPSymbol])
        case inlayHints(Int, [LSPInlayHint])
        case selectionRanges(Int, [LSPRange])
        case codeActions(Int, [LSPCodeAction])
        case resolvedAction(Int, LSPCodeAction)
        case commandFailed(LSPRequestError)
        case applyEdit(LSPWorkspaceEdit)
        case log(String)
    }

    private struct Document {
        let url: URL
        var client: LanguageServerClient
        /// Extra servers for the same file (Tailwind CSS); completions only.
        var companions: [LanguageServerClient] = []
        var text: String
        /// The editor's text, read when the change is sent rather than on every keystroke.
        var textSource: (() -> String)?
        var changedAt: Date?
        var semanticDirty = true
        var semanticRequest: UUID?
        var semanticAfter = Date.distantPast
        /// When the server last got the text.
        var sentAt = Date()
    }

    /// Called once per language whose server is not installed.
    var onMissingServer: (LanguageServerCatalog.Entry) -> Void = { _ in }
    var onLog: (String) -> Void = { _ in }
    /// Decides per LSP language id whether its server may run.
    var isEnabled: (String) -> Bool = { _ in true }

    private let wake: @Sendable () -> Void
    private let inbox = Inbox()
    private var clients: [String: LanguageServerClient] = [:]
    private weak var hierarchyClient: LanguageServerClient?
    /// How each server was started and when it was started again after it ended by itself.
    private struct Launch {
        let entry: LanguageServerCatalog.Entry
        let root: URL
        let showsDiagnostics: Bool
        let solution: String?
        var startedAt = Date()
        var restarts: [Date] = []
    }
    private var launches: [String: Launch] = [:]
    /// A server that ends this often within `restartWindow` stays off.
    private static let maxRestarts = 3
    private static let restartWindow: TimeInterval = 300
    // Metadata belongs to the server that produced it. Never send didOpen,
    // didSave or didClose for these server-managed virtual documents.
    private var metadataOwners: [String: String] = [:]
    private var documents: [String: Document] = [:]
    private var reportedMissing: Set<String> = []
    private var nextRequest = 0
    private static let changeDelay: TimeInterval = 0.25

    /// True for a document whose text is newer than its file.
    var hasUnsavedText: (String) -> Bool = { _ in false }
    /// Files opened only because an agent asks about them, by document id, with the runs that need them.
    private var agentFiles: [String: Set<UUID>] = [:]
    /// What the servers last said about each file.
    private var published: [String: (items: [LSPDiagnostic], at: Date)] = [:]
    private struct ProblemWait {
        let id: String
        let key: String
        let end: Date
        let done: @Sendable ([LSPDiagnostic]?) -> Void
    }
    private var problemWaits: [ProblemWait] = []
    /// A server may publish a file's syntax errors first and the others right after them.
    private static let settleTime: TimeInterval = 1
    /// A server that started less than this ago may not know the whole project yet.
    private static let indexingTime: TimeInterval = 60

    init(wake: @escaping @Sendable () -> Void) {
        self.wake = wake
    }

    /// When `drain` has debounced work to send next.
    var deadline: Date? {
        let now = Date()
        let edits = documents.values.flatMap { document in
            [document.changedAt?.addingTimeInterval(Self.changeDelay),
             document.semanticDirty && document.semanticAfter > now ? document.semanticAfter : nil]
        }
        let waits = problemWaits.map { wait in
            min(wait.end, published[wait.key].map { $0.at.addingTimeInterval(Self.settleTime) }.flatMap { $0 > now ? $0 : nil } ?? wait.end)
        }
        return (edits.compactMap { $0 } + waits).min()
    }

    /// Starts tracking a document; returns false when no server handles it.
    @discardableResult
    func open(id: String, url: URL, text: String, root: URL) -> Bool {
        let language = SourceLanguage(fileName: url.lastPathComponent)
        guard let entry = LanguageServerCatalog.entry(for: language, fileName: url.lastPathComponent),
              isEnabled(entry.languageID) else { return false }
        let context = language == .csharp ? CSharpWorkspace.resolve(file: url, workspace: root) : nil
        if context?.hasProject == false {
            onLog(L("C# syntax highlighting only for \(url.lastPathComponent). Open a folder containing its .csproj, .sln or .slnx for project analysis."))
            return false
        }
        guard let client = client(for: entry, root: context?.root ?? root, solution: context?.solution) else { return false }
        // A server takes a file once: the editor's text replaces the one opened for an agent.
        if let lent = agentFile(for: url), lent != id { close(id: lent) }
        var companions: [LanguageServerClient] = []
        for extra in LanguageServerCatalog.companions(for: language, fileName: url.lastPathComponent, root: root) {
            guard let companion = self.client(for: extra, root: root, showsDiagnostics: false) else { continue }
            companion.open(url, languageID: extra.languageID, text: text)
            companions.append(companion)
        }
        documents[id] = Document(url: url, client: client, companions: companions, text: text)
        client.open(url, languageID: entry.languageID, text: text)
        return true
    }

    func change(id: String, text: @escaping () -> String) {
        guard documents[id] != nil else { return }
        documents[id]?.textSource = text
        documents[id]?.changedAt = Date()
        documents[id]?.semanticDirty = true
        documents[id]?.semanticAfter = Date().addingTimeInterval(0.4)
    }

    func save(id: String) {
        flush(id)
        guard let document = documents[id] else { return }
        for client in [document.client] + document.companions { client.save(document.url) }
    }

    func close(id: String) {
        metadataOwners[id] = nil
        agentFiles[id] = nil
        guard let document = documents.removeValue(forKey: id) else { return }
        for client in [document.client] + document.companions { client.close(document.url) }
    }

    /// Stops servers that no open document uses any more.
    func stopUnused() {
        let used = Set(documents.values.flatMap { [$0.client] + $0.companions }.map(ObjectIdentifier.init))
        for (key, client) in clients where !used.contains(ObjectIdentifier(client)) {
            client.stop()
            clients[key] = nil
            launches[key] = nil
        }
    }

    /// Replaces a server that ended by itself and opens its documents in the new one.
    private func restart(_ ended: ObjectIdentifier) {
        guard let (key, client) = clients.first(where: { ObjectIdentifier($0.value) == ended }), var launch = launches[key] else { return }
        let now = Date()
        launch.restarts.removeAll { now.timeIntervalSince($0) > Self.restartWindow }
        guard launch.restarts.count < Self.maxRestarts else {
            return onLog(L("\(launch.entry.name) keeps stopping and stays off. Restart the language servers in Settings to try again."))
        }
        launch.restarts.append(now)
        clients[key] = nil
        guard let fresh = self.client(for: launch.entry, root: launch.root, showsDiagnostics: launch.showsDiagnostics,
                                      solution: launch.solution) else {
            clients[key] = client
            return
        }
        launches[key] = launch
        for (id, document) in documents {
            let isMain = document.client === client
            guard isMain || document.companions.contains(where: { $0 === client }) else { continue }
            let text = document.textSource?() ?? document.text
            fresh.open(document.url, languageID: launch.entry.languageID, text: text)
            if isMain {
                documents[id]?.client = fresh
                documents[id]?.semanticDirty = true
                documents[id]?.semanticRequest = nil
            } else {
                documents[id]?.companions = document.companions.map { $0 === client ? fresh : $0 }
            }
        }
    }

    func stopAll() {
        for client in clients.values { client.stop() }
        clients.removeAll()
        launches.removeAll()
        documents.removeAll()
        agentFiles.removeAll()
        published.removeAll()
        // A server missing before may be available now (for example after choosing an SDK).
        reportedMissing.removeAll()
    }

    /// Requests completions at a Character position; the result arrives as `.completion(request:)`.
    func completion(id: String, line: Int, column: Int, lineText: String) -> Int? {
        guard let document = documents[id] else { return nil }
        flush(id)
        nextRequest += 1
        let request = nextRequest
        let character = LSPText.utf16Offset(ofColumn: column, in: lineText)
        // Each server answers once; the list is shown when all have, main server's items first.
        let servers = [document.client] + document.companions
        let collected = Mutex((remaining: servers.count, items: [[LSPCompletionItem]](repeating: [], count: servers.count)))
        for (index, server) in servers.enumerated() {
            server.completion(document.url, line: line, character: character) { [inbox, wake] items in
                let merged = collected.withLock { state -> [LSPCompletionItem]? in
                    state.items[index] = items.map { var item = $0; item.server = index; return item }
                    state.remaining -= 1
                    return state.remaining == 0 ? state.items.flatMap { $0 } : nil
                }
                guard let merged else { return }
                inbox.events.withLock { $0.append(.completion(request, merged)) }
                wake()
            }
        }
        return request
    }

    /// Nil when the chosen item is complete as it is.
    func completionEdits(id: String, of item: LSPCompletionItem) -> Int? {
        guard let document = documents[id] else { return nil }
        let servers = [document.client] + document.companions
        guard servers.indices.contains(item.server) else { return nil }
        nextRequest += 1
        let request = nextRequest
        let asked = servers[item.server].additionalEdits(of: item) { [inbox, wake] edits in
            inbox.events.withLock { $0.append(.completionEdits(request, edits)) }
            wake()
        }
        return asked ? request : nil
    }

    func attachMetadata(_ uri: String, from id: String) {
        if let client = documents[id]?.client {
            metadataOwners[uri] = clients.first { $0.value === client }?.key
        } else {
            metadataOwners[uri] = metadataOwners[id]
        }
    }

    func definition(id: String, line: Int, column: Int, lineText: String,
                    method: String = "textDocument/definition") -> Int? {
        let document = documents[id]
        guard let client = document?.client ?? metadataOwners[id].flatMap({ clients[$0] }) else { return nil }
        let uri = document.map { LSPText.uri(for: $0.url) } ?? id
        flush(id)
        nextRequest += 1
        let request = nextRequest
        client.definitionTarget(uri: uri, line: line, character: LSPText.utf16Offset(ofColumn: column, in: lineText),
                                method: method) {
            [inbox, wake] target in
            inbox.events.withLock { $0.append(.definition(request, target)) }
            wake()
        }
        return request
    }

    func references(id: String, line: Int, column: Int, lineText: String) -> Int? {
        request(id) { document, request, inbox, wake in
            document.client.references(document.url, line: line, character: LSPText.utf16Offset(ofColumn: column, in: lineText)) {
                locations in
                inbox.events.withLock { $0.append(.references(request, locations)) }
                wake()
            }
        }
    }

    /// The symbol a hierarchy starts from. Nil when the file's server does not know hierarchies.
    func hierarchyRoots(_ hierarchy: LSPHierarchy, id: String, line: Int, column: Int, lineText: String) -> Int? {
        guard let client = documents[id]?.client, client.supports(hierarchy) else { return nil }
        hierarchyClient = client
        return request(id) { document, request, inbox, wake in
            client.hierarchyRoots(hierarchy, document.url, line: line, character: LSPText.utf16Offset(ofColumn: column, in: lineText)) { items in
                inbox.events.withLock { $0.append(.hierarchy(request, items)) }
                wake()
            }
        }
    }

    /// The next level under `item`, from the server that gave it.
    func hierarchy(_ hierarchy: LSPHierarchy, of item: LSPHierarchy.Item) -> Int? {
        guard let client = hierarchyClient else { return nil }
        nextRequest += 1
        let request = nextRequest, inbox = inbox, wake = wake
        client.hierarchy(hierarchy, of: item) { items in
            inbox.events.withLock { $0.append(.hierarchy(request, items)) }
            wake()
        }
        return request
    }

    /// Asks the servers what a new name of this file changes in others. Nil when none of them cares.
    func willRename(_ old: URL, to new: URL, isFolder: Bool) -> Int? {
        let asked = clients.values.filter { $0.wantsRenames(of: old, isFolder: isFolder) }
        guard !asked.isEmpty else { return nil }
        for id in documents.keys { flush(id) }
        nextRequest += 1
        let request = nextRequest, inbox = inbox, wake = wake
        let left = Mutex((count: asked.count, edit: LSPWorkspaceEdit()))
        for client in asked {
            client.willRename(old, to: new) { edit in
                let whole = left.withLock { left -> LSPWorkspaceEdit? in
                    left.count -= 1
                    if let edit { left.edit.changes.merge(edit.changes) { first, _ in first } }
                    return left.count == 0 ? left.edit : nil
                }
                guard let whole else { return }
                inbox.events.withLock { $0.append(.fileRename(request, whole)) }
                wake()
            }
        }
        return request
    }

    func didRename(_ old: URL, to new: URL, isFolder: Bool) {
        for client in clients.values { client.didRename(old, to: new, isFolder: isFolder) }
    }

    func formatting(id: String, tabSize: Int, insertSpaces: Bool) -> Int? {
        request(id) { document, request, inbox, wake in
            document.client.formatting(document.url, tabSize: tabSize, insertSpaces: insertSpaces) { edits in
                inbox.events.withLock { $0.append(.formatting(request, edits)) }
                wake()
            }
        }
    }

    func rename(id: String, line: Int, column: Int, lineText: String, newName: String) -> Int? {
        request(id) { document, request, inbox, wake in
            document.client.rename(document.url, line: line, character: LSPText.utf16Offset(ofColumn: column, in: lineText),
                                   newName: newName) { result in
                inbox.events.withLock { $0.append(.rename(request, result)) }
                wake()
            }
        }
    }

    func hover(id: String, line: Int, column: Int, lineText: String) -> Int? {
        request(id) { document, request, inbox, wake in
            document.client.hover(document.url, line: line, character: LSPText.utf16Offset(ofColumn: column, in: lineText)) { text in
                inbox.events.withLock { $0.append(.hover(request, text)) }
                wake()
            }
        }
    }

    func signatureHelp(id: String, line: Int, column: Int, lineText: String) -> Int? {
        request(id) { document, request, inbox, wake in
            document.client.signatureHelp(document.url, line: line,
                                          character: LSPText.utf16Offset(ofColumn: column, in: lineText)) { help in
                inbox.events.withLock { $0.append(.signatureHelp(request, help)) }
                wake()
            }
        }
    }

    /// Number of running servers; workspace symbols come from each of them.
    var runningServerCount: Int { clients.count }

    /// Asks every running server; each answer arrives as its own `.workspaceSymbols` event.
    func workspaceSymbols(_ query: String) -> Int? {
        guard !clients.isEmpty else { return nil }
        for id in documents.keys { flush(id) }
        nextRequest += 1
        let request = nextRequest
        for client in clients.values {
            client.workspaceSymbols(query) { [inbox, wake] symbols in
                inbox.events.withLock { $0.append(.workspaceSymbols(request, symbols)) }
                wake()
            }
        }
        return request
    }

    func supportsUsageCounts(id: String) -> Bool { documents[id]?.client.supportsUsageCounts == true }
    func supportsInlayHints(id: String) -> Bool { documents[id]?.client.supportsInlayHints == true }
    func supportsSelectionRange(id: String) -> Bool { documents[id]?.client.supportsSelectionRange == true }

    func selectionRanges(id: String, line: Int, column: Int, lineText: String) -> Int? {
        guard supportsSelectionRange(id: id) else { return nil }
        return request(id) { document, request, inbox, wake in
            document.client.selectionRanges(document.url, line: line,
                                            character: LSPText.utf16Offset(ofColumn: column, in: lineText)) { ranges in
                inbox.events.withLock { $0.append(.selectionRanges(request, ranges)) }
                wake()
            }
        }
    }

    func inlayHints(id: String, range: LSPRange) -> Int? {
        guard supportsInlayHints(id: id) else { return nil }
        return request(id) { document, request, inbox, wake in
            document.client.inlayHints(document.url, range: range) { hints in
                inbox.events.withLock { $0.append(.inlayHints(request, hints)) }
                wake()
            }
        }
    }

    func countUsages(id: String, symbol: LSPSymbol) -> Int? {
        request(id) { document, request, inbox, wake in
            document.client.usages(document.url, symbol: symbol) { locations in
                inbox.events.withLock { $0.append(.usageCount(request, locations)) }
                wake()
            }
        }
    }

    func symbols(id: String) -> Int? {
        request(id) { document, request, inbox, wake in
            document.client.documentSymbols(document.url) { symbols in
                inbox.events.withLock { $0.append(.symbols(request, symbols)) }
                wake()
            }
        }
    }

    func codeActions(id: String, line: Int, column: Int, lineText: String, diagnostics: [LSPDiagnostic]) -> Int? {
        request(id) { document, request, inbox, wake in
            document.client.codeActions(document.url, line: line, character: LSPText.utf16Offset(ofColumn: column, in: lineText),
                                        diagnostics: diagnostics) { actions in
                inbox.events.withLock { $0.append(.codeActions(request, actions)) }
                wake()
            }
        }
    }

    func resolve(id: String, _ action: LSPCodeAction) -> Int? {
        request(id) { document, request, inbox, wake in
            document.client.resolve(action) { resolved in
                inbox.events.withLock { $0.append(.resolvedAction(request, resolved)) }
                wake()
            }
        }
    }

    /// Runs an action's command; edits it causes arrive as `.applyEdit`.
    func execute(id: String, command: JSONValue) {
        guard let document = documents[id] else { return }
        document.client.execute(command) { [inbox, wake] error in
            guard let error else { return }
            inbox.events.withLock { $0.append(.commandFailed(error)) }
            wake()
        }
    }

    /// Sends pending edits first so the server answers for the text on screen.
    private func request(_ id: String,
                         _ send: (Document, Int, Inbox, @escaping @Sendable () -> Void) -> Void) -> Int? {
        guard documents[id] != nil else { return nil }
        flush(id)
        guard let document = documents[id] else { return nil }
        nextRequest += 1
        send(document, nextRequest, inbox, wake)
        return nextRequest
    }

    /// Sends debounced edits and returns events that arrived since the last call.
    func drain(activeID: String?) -> [Event] {
        let now = Date()
        for (id, document) in documents {
            if let changedAt = document.changedAt, now.timeIntervalSince(changedAt) >= Self.changeDelay { flush(id) }
        }
        let events = inbox.events.withLock { queue -> [SendableEvent] in
            defer { queue.removeAll() }
            return queue
        }
        defer {
            if let activeID, let doc = documents[activeID], doc.semanticDirty, doc.semanticRequest == nil,
               doc.changedAt == nil, doc.semanticAfter <= now, doc.client.supportsSemanticTokens {
                let request = UUID()
                documents[activeID]?.semanticDirty = false
                documents[activeID]?.semanticRequest = request
                doc.client.semanticTokens(doc.url, text: doc.text) { [inbox, wake] tokens in
                    inbox.events.withLock { $0.append(.semantic(activeID, request, tokens)) }
                    wake()
                }
            }
        }
        defer { answerProblemWaits() }
        return events.compactMap { event -> Event? in
            if case .diagnostics(let url, let items) = event {
                published[Self.key(url)] = (items, now)
                // A file nobody opened is the agent's business, not one for the Problems panel.
                if agentFile(for: url) != nil, !items.isEmpty { return nil }
            }
            if case .exited(let client) = event {
                restart(client)
                return nil
            }
            if case .refresh(let client) = event {
                for (id, doc) in documents where ObjectIdentifier(doc.client) == client {
                    documents[id]?.semanticDirty = true
                }
                if let activeID, let doc = documents[activeID], ObjectIdentifier(doc.client) == client {
                    return .refreshCounts(activeID)
                }
                return nil
            }
            if case .semantic(let id, let request, let tokens) = event {
                guard documents[id]?.semanticRequest == request else { return nil }
                documents[id]?.semanticRequest = nil
                return documents[id]?.semanticDirty == false ? .semantic(id, tokens) : nil
            }
            return switch event {
            case .refresh, .semantic, .exited: nil
            case .usageCount(let request, let locations): .usageCount(request, locations)
            case .diagnostics(let url, let items): .diagnostics(url, items)
            case .completion(let request, let items): .completion(request: request, items)
            case .completionEdits(let request, let edits): .completionEdits(request: request, edits)
            case .definition(let request, let target): .definition(request: request, target)
            case .references(let request, let locations): .references(request: request, locations)
            case .formatting(let request, let edits): .formatting(request: request, edits)
            case .rename(let request, let result): .rename(request: request, result)
            case .fileRename(let request, let edit): .fileRename(request: request, edit)
            case .hierarchy(let request, let items): .hierarchy(request: request, items)
            case .hover(let request, let text): .hover(request: request, text)
            case .signatureHelp(let request, let help): .signatureHelp(request: request, help)
            case .workspaceSymbols(let request, let symbols): .workspaceSymbols(request: request, symbols)
            case .symbols(let request, let symbols): .symbols(request: request, symbols)
            case .inlayHints(let request, let hints): .inlayHints(request: request, hints)
            case .selectionRanges(let request, let ranges): .selectionRanges(request: request, ranges)
            case .codeActions(let request, let actions): .codeActions(request: request, actions)
            case .resolvedAction(let request, let action): .resolvedAction(request: request, action)
            case .commandFailed(let error): .commandFailed(error)
            case .applyEdit(let edit): .applyEdit(edit)
            case .log(let message): .serverLog(message)
            }
        }
    }

    private func flush(_ id: String) {
        guard let document = documents[id], document.changedAt != nil else { return }
        let text = document.textSource?() ?? document.text
        documents[id]?.changedAt = nil
        documents[id]?.text = text
        documents[id]?.textSource = nil
        // The agent's edit is sent before the editor reloads the file.
        guard text != document.text else { return }
        documents[id]?.sentAt = Date()
        for client in [document.client] + document.companions { client.change(document.url, text: text) }
    }

    // MARK: - Questions of agents

    private static func key(_ url: URL) -> String { WorkspacePaths.display(url).lowercased() }
    private func agentFile(for url: URL) -> String? {
        let id = "agent:" + Self.key(url)
        return documents[id] == nil ? nil : id
    }

    /// The document for a file on disk: the editor's when it is open there, otherwise one opened for the agent.
    private func lend(_ url: URL, text: String, root: URL, to owner: UUID) -> String? {
        let key = Self.key(url)
        if let open = documents.first(where: { !$0.key.hasPrefix("agent:") && Self.key($0.value.url) == key })?.key {
            if hasUnsavedText(open) { flush(open) } else { send(text, to: open) }
            return open
        }
        let id = "agent:" + key
        if documents[id] != nil { send(text, to: id) } else { guard open(id: id, url: url, text: text, root: root) else { return nil } }
        agentFiles[id, default: []].insert(owner)
        return id
    }

    private func send(_ text: String, to id: String) {
        documents[id]?.changedAt = nil
        documents[id]?.textSource = nil
        guard let document = documents[id], document.text != text else { return }
        documents[id]?.text = text
        documents[id]?.sentAt = Date()
        documents[id]?.semanticDirty = true
        for client in [document.client] + document.companions {
            client.change(document.url, text: text)
            // Some servers run their slow checks for saved files only.
            client.save(document.url)
        }
    }

    func agentDefinition(_ place: AgentPlace, owner: UUID, _ done: @escaping @Sendable (DefinitionTarget?) -> Void) {
        guard let id = lend(place.file, text: place.text, root: place.root, to: owner), let document = documents[id] else { return done(nil) }
        document.client.definitionTarget(document.url, line: place.line, character: place.utf16) { done($0) }
    }

    func agentUsages(_ place: AgentPlace, owner: UUID, _ done: @escaping @Sendable (([LSPLocation], Bool)?) -> Void) {
        guard let id = lend(place.file, text: place.text, root: place.root, to: owner), let document = documents[id] else { return done(nil) }
        let started = clients.first { $0.value === document.client }.flatMap { launches[$0.key]?.startedAt } ?? .distantPast
        let isFresh = Date().timeIntervalSince(started) < Self.indexingTime
        document.client.references(document.url, line: place.line, character: place.utf16) { done(($0, isFresh)) }
    }

    func agentProblems(in url: URL, text: String, root: URL, owner: UUID, within seconds: Double,
                       _ done: @escaping @Sendable ([LSPDiagnostic]?) -> Void) {
        guard let id = lend(url, text: text, root: root, to: owner) else { return done(nil) }
        problemWaits.append(ProblemWait(id: id, key: Self.key(url), end: Date().addingTimeInterval(seconds), done: done))
        answerProblemWaits()
    }

    private func answerProblemWaits() {
        guard !problemWaits.isEmpty else { return }
        let now = Date()
        problemWaits.removeAll { wait in
            guard let document = documents[wait.id] else {
                wait.done(nil)
                return true
            }
            let answer = published[wait.key].flatMap { $0.at >= document.sentAt ? $0 : nil }
            guard now >= wait.end || answer.map({ now.timeIntervalSince($0.at) >= Self.settleTime }) == true else { return false }
            wait.done(answer?.items)
            return true
        }
    }

    func closeAgentFiles(of owner: UUID) {
        for (id, owners) in agentFiles where owners.contains(owner) {
            if owners.count == 1 { close(id: id) } else { agentFiles[id]?.remove(owner) }
        }
    }

    private func client(for entry: LanguageServerCatalog.Entry, root: URL,
                        showsDiagnostics: Bool = true, solution: String? = nil) -> LanguageServerClient? {
        let key = entry.name + "|" + WorkspacePaths.display(root).lowercased() + "|" + (solution ?? "")
        if let existing = clients[key] { return existing }
        guard let command = LanguageServerCatalog.availableCommand(for: entry) else {
            if reportedMissing.insert(entry.name).inserted { onMissingServer(entry) }
            return nil
        }
        let arguments = solution.map { ["--solution", $0] } ?? []
        let client = LanguageServerClient(name: entry.name, command: command + arguments, root: root)
        // A companion's diagnostics would replace the main server's for the same file.
        if showsDiagnostics {
            client.onDiagnostics = { [inbox, wake] url, items in
                inbox.events.withLock { $0.append(.diagnostics(url, items)) }
                wake()
            }
        }
        client.onApplyEdit = { [inbox, wake] edit in
            inbox.events.withLock { $0.append(.applyEdit(edit)) }
            wake()
        }
        client.onExit = { [inbox, wake, key = ObjectIdentifier(client)] message in
            inbox.events.withLock { $0 += [.log(message), .exited(key)] }
            wake()
        }
        client.onServerMessage = { [inbox, wake] message in
            inbox.events.withLock { $0.append(.log(message)) }
            wake()
        }
        client.onSemanticRefresh = { [inbox, wake, key = ObjectIdentifier(client)] in
            inbox.events.withLock { $0.append(.refresh(key)) }
            wake()
        }
        do {
            try client.start()
            onLog(L("Started \(entry.name) in \(WorkspacePaths.display(root))") + (solution.map { " (\($0))" } ?? ""))
        } catch {
            inbox.events.withLock { $0.append(.log("\(entry.name): \(error.localizedDescription)")) }
            return nil
        }
        clients[key] = client
        launches[key] = Launch(entry: entry, root: root, showsDiagnostics: showsDiagnostics, solution: solution)
        return client
    }
}

/// Popup list of completion items anchored at the caret.
final class CompletionPopup: Widget {
    private(set) var items: [LSPCompletionItem] = []
    private var selected = 0
    private let anchor: CGPoint
    private let renderer: TextRenderer
    private let shadow = ShadowWidget()
    private let border = RectangleWidget()
    private let card = RectangleWidget()
    private var rows: [Widget] = []
    var onChoose: (LSPCompletionItem) -> Void = { _ in }
    private static let rowHeight: CGFloat = 24
    private static let maxRows = 10

    init(renderer: TextRenderer, anchor: CGPoint) {
        self.renderer = FontRegistry.shared.renderer(for: .mono) ?? renderer
        self.anchor = anchor
        super.init()
        border.isHitTestVisible = false
        card.isHitTestVisible = false
        addChild(shadow)
        addChild(border)
        addChild(card)
    }

    var selectedItem: LSPCompletionItem? { items.indices.contains(selected) ? items[selected] : nil }

    func setItems(_ items: [LSPCompletionItem]) {
        self.items = items
        selected = 0
        setNeedsLayout()
    }

    func move(_ delta: Int) {
        guard !items.isEmpty else { return }
        selected = (selected + delta + items.count) % items.count
        setNeedsLayout()
    }

    private var cardFrame: CGRect {
        let shown = min(items.count, Self.maxRows)
        let height = CGFloat(shown) * Self.rowHeight + 8
        let width: CGFloat = 420
        var origin = CGPoint(x: anchor.x, y: anchor.y + 4)
        if origin.y + height > bounds.height - 8 { origin.y = anchor.y - height - 26 }
        origin.x = min(max(8, origin.x), max(8, bounds.width - width - 8))
        return CGRect(x: origin.x.rounded(), y: origin.y.rounded(), width: width, height: height)
    }

    override func sizeThatFits(_ proposed: CGSize) -> CGSize { proposed }

    override func hitTest(_ point: CGPoint) -> Widget? {
        // Only the card takes clicks; the rest of the window stays usable.
        cardFrame.contains(point) ? super.hitTest(point) : nil
    }

    override func layoutSubviews() {
        let palette = ChillPalette.of(theme)
        let isDark = palette.island == ChillPalette.dark.island
        let frame = cardFrame
        shadow.frame = frame
        shadow.cornerRadius = 8
        shadow.blurRadius = 16
        shadow.offsetY = 4
        shadow.color = SIMD4(0, 0, 0, isDark ? 0.42 : 0.16)
        border.frame = frame
        border.cornerRadius = 8
        border.color = palette.border
        card.frame = frame.insetBy(dx: 1, dy: 1)
        card.cornerRadius = 7
        card.color = palette.overlay
        for row in rows { row.removeFromParent() }
        rows.removeAll()
        let first = max(0, min(selected - Self.maxRows + 1, items.count - Self.maxRows))
        for (slot, index) in (first..<min(items.count, first + Self.maxRows)).enumerated() {
            let row = CompletionRow(renderer: renderer, item: items[index], isSelected: index == selected) { [weak self] in
                guard let self else { return }
                self.onChoose(self.items[index])
            }
            row.frame = CGRect(x: frame.minX + 4, y: frame.minY + 4 + CGFloat(slot) * Self.rowHeight,
                               width: frame.width - 8, height: Self.rowHeight)
            addChild(row)
            row.layout()
            rows.append(row)
        }
    }
}

private final class CompletionRow: Widget {
    private let item: LSPCompletionItem
    private let isSelected: Bool
    private let onPress: () -> Void
    private let background = RectangleWidget()
    private let kind: Label
    private let label: TextWidget
    private let detail: Label

    init(renderer: TextRenderer, item: LSPCompletionItem, isSelected: Bool, onPress: @escaping () -> Void) {
        self.item = item
        self.isSelected = isSelected
        self.onPress = onPress
        kind = Label(renderer, Self.kindBadge(item.kind), size: 11, role: .muted)
        label = TextWidget(textRenderer: renderer)
        detail = Label(renderer, item.detail ?? "", size: 11, role: .muted)
        super.init()
        cursor = .pointingHand
        label.string = item.label
        label.fontSize = 13
        for w in [background, kind, label, detail] as [Widget] {
            w.isHitTestVisible = false
            addChild(w)
        }
    }

    static func kindBadge(_ kind: Int) -> String {
        switch kind {
        case 2, 3, 4: "ƒ"
        case 5, 10: "p"
        case 6: "v"
        case 7, 8, 22: "C"
        case 9: "m"
        case 13, 20: "e"
        case 14: "k"
        case 21: "c"
        default: "·"
        }
    }

    override func layoutSubviews() {
        let palette = ChillPalette.of(theme)
        background.frame = bounds
        background.cornerRadius = 4
        background.color = isSelected ? palette.selectionActive : .zero
        kind.frame = CGRect(x: 8, y: 0, width: 16, height: bounds.height)
        kind.layout()
        label.color = palette.text
        let size = label.layoutSize(CGSize(width: bounds.width * 0.6, height: bounds.height))
        label.frame = CGRect(x: 28, y: ((bounds.height - size.height) / 2).rounded(), width: min(size.width, bounds.width * 0.6),
                             height: size.height)
        label.layout()
        let detailX = label.frame.maxX + 12
        detail.frame = CGRect(x: detailX, y: 0, width: max(0, bounds.width - detailX - 8), height: bounds.height)
        detail.layout()
    }

    override func touchBegan(at localPoint: CGPoint) -> Bool { true }
    override func touchEnded(at localPoint: CGPoint) -> Bool {
        if bounds.contains(localPoint) { onPress() }
        return true
    }
}

/// Floating card with parameter hints, shown above the caret.
final class DocumentationPopup: Widget {
    private let anchor: CGPoint
    private let shadow = ShadowWidget()
    private let border = RectangleWidget()
    private let card = RectangleWidget()
    private let text: TextWidget
    private static let width: CGFloat = 520
    private static let maxHeight: CGFloat = 320

    /// Above the anchor line instead of below it (used for parameter hints).
    private let prefersAbove: Bool

    /// Parameter hint: the signature with the active parameter highlighted.
    init(renderer: TextRenderer, anchor: CGPoint, signature: LSPSignatureHelp, highlight: SIMD4<Float>) {
        self.anchor = anchor
        prefersAbove = true
        text = TextWidget(textRenderer: FontRegistry.shared.renderer(for: .mono) ?? renderer)
        super.init()
        text.wrapsContent = true
        text.fontSize = 12
        text.spans = Self.spans(for: signature, highlight: highlight)
        setUp()
    }

    static func spans(for signature: LSPSignatureHelp, highlight: SIMD4<Float>) -> [TextSpan] {
        let characters = Array(signature.label)
        guard let range = signature.activeParameter, range.lowerBound >= 0, range.upperBound <= characters.count else {
            return [TextSpan(signature.label)]
        }
        return [TextSpan(String(characters[..<range.lowerBound])),
                TextSpan(String(characters[range]), color: highlight, underline: true),
                TextSpan(String(characters[range.upperBound...]))]
    }

    private func setUp() {
        for widget in [border, card, text] as [Widget] { widget.isHitTestVisible = false }
        addChild(shadow)
        addChild(border)
        addChild(card)
        addChild(text)
    }

    private var width: CGFloat {
        prefersAbove ? min(Self.width, (text.sizeThatFits(.zero).width + 26).rounded(.up)) : Self.width
    }

    private var cardFrame: CGRect {
        let width = self.width
        let textHeight = min(Self.maxHeight, text.sizeThatFits(CGSize(width: width - 24, height: 0)).height)
        let height = textHeight + 20
        var origin = CGPoint(x: anchor.x, y: anchor.y + 4)
        let above = anchor.y - height - 26
        if prefersAbove ? above >= 8 : origin.y + height > bounds.height - 8 { origin.y = max(8, above) }
        origin.x = min(max(8, origin.x), max(8, bounds.width - width - 8))
        return CGRect(x: origin.x.rounded(), y: origin.y.rounded(), width: width, height: height.rounded())
    }

    override func sizeThatFits(_ proposed: CGSize) -> CGSize { proposed }

    override func hitTest(_ point: CGPoint) -> Widget? { nil }

    override func layoutSubviews() {
        let palette = ChillPalette.of(theme)
        let isDark = palette.island == ChillPalette.dark.island
        let frame = cardFrame
        shadow.frame = frame
        shadow.cornerRadius = 8
        shadow.blurRadius = 16
        shadow.offsetY = 4
        shadow.color = SIMD4(0, 0, 0, isDark ? 0.42 : 0.16)
        border.frame = frame
        border.cornerRadius = 8
        border.color = palette.border
        card.frame = frame.insetBy(dx: 1, dy: 1)
        card.cornerRadius = 7
        card.color = palette.overlay
        text.color = palette.text
        text.frame = CGRect(x: frame.minX + 12, y: frame.minY + 10, width: frame.width - 24, height: frame.height - 20)
        text.layout()
    }
}
