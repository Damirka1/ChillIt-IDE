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

    /// The identifier (letters, digits, `_`) touching `column`, with its start column.
    public static func identifier(in line: String, at column: Int) -> (column: Int, name: String)? {
        let characters = Array(line)
        func isPart(_ character: Character) -> Bool { character.isLetter || character.isNumber || character == "_" }
        var start = min(max(0, column), characters.count)
        var end = start
        while start > 0, isPart(characters[start - 1]) { start -= 1 }
        while end < characters.count, isPart(characters[end]) { end += 1 }
        guard start < end, !characters[start].isNumber else { return nil }
        return (start, String(characters[start..<end]))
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
        let path = WorkspacePaths.physical(url)
        // Preserve the drive separator. csharp-ls derives virtual document
        // keys from the workspace URI, including its exact drive spelling.
        var allowed = CharacterSet.urlPathAllowed
        allowed.insert(charactersIn: ":")
        let encoded = path.addingPercentEncoding(withAllowedCharacters: allowed) ?? path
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
    /// The diagnostic as the server sent it; code actions send it back unchanged.
    public var raw: JSONValue = nil

    static func parse(_ value: JSONValue) -> LSPDiagnostic? {
        guard let range = value["range"], let start = range["start"], let end = range["end"],
              let line = start["line"]?.intValue, let character = start["character"]?.intValue,
              let message = value["message"]?.stringValue else { return nil }
        return LSPDiagnostic(line: line, startCharacter: character,
                             endLine: end["line"]?.intValue ?? line, endCharacter: end["character"]?.intValue ?? character,
                             severity: Severity(rawValue: value["severity"]?.intValue ?? 1) ?? .error,
                             message: message, source: value["source"]?.stringValue, raw: value)
    }
}

public struct LSPCompletionItem: Sendable, Equatable {
    public let label: String
    public let detail: String?
    /// Text to insert (insertText or textEdit.newText, else the label).
    public let insertText: String
    /// The same text with places to fill in, when the server sent it so.
    public let snippet: String?
    /// LSP CompletionItemKind (2 method, 3 function, 6 variable, 7 class, 14 keyword…).
    public let kind: Int
    public let sortText: String
    /// Where the text being replaced starts, when the server says so.
    public let start: (line: Int, character: Int)?
    /// Edits that go along with the item, such as the import of the name.
    public let additionalEdits: [LSPTextEdit]
    /// The item as received, to ask the server for the rest of it.
    let raw: JSONValue
    /// Which of a file's servers offered it, set by the owner.
    public var server = 0

    public static func == (a: LSPCompletionItem, b: LSPCompletionItem) -> Bool { a.raw == b.raw && a.server == b.server }

    static func parse(_ value: JSONValue) -> LSPCompletionItem? {
        guard let label = value["label"]?.stringValue else { return nil }
        let edit = value["textEdit"]?["newText"]?.stringValue
        let range = LSPRange.parse(value["textEdit"]?["range"] ?? value["textEdit"]?["insert"])
        var insert = edit ?? value["insertText"]?.stringValue ?? label
        // Snippets: drop placeholders like ${1:name} and $0 rather than inserting them literally.
        let snippet = value["insertTextFormat"]?.intValue == 2 ? insert : nil
        if let snippet { insert = CodeSnippet(snippet).text }
        return LSPCompletionItem(label: label.trimmingCharacters(in: .whitespaces), detail: value["detail"]?.stringValue,
                                 insertText: insert, snippet: snippet, kind: value["kind"]?.intValue ?? 1,
                                 sortText: value["sortText"]?.stringValue ?? label,
                                 start: range.map { ($0.startLine, $0.startCharacter) },
                                 additionalEdits: value["additionalTextEdits"]?.arrayValue?.compactMap(LSPTextEdit.parse) ?? [],
                                 raw: value)
    }
}

/// A symbol of a document, flattened in source order; `depth` is its nesting level.
public struct LSPSymbol: Sendable, Equatable {
    public let name: String
    public let detail: String?
    public let kind: Int
    public let line: Int
    /// Last line of the symbol's full body range (inclusive), equal to `line` when unknown.
    public let endLine: Int
    /// UTF-16 offset of the symbol's name.
    public let character: Int
    public let depth: Int

    public init(name: String, detail: String?, kind: Int, line: Int, endLine: Int? = nil, character: Int, depth: Int) {
        self.name = name
        self.detail = detail
        self.kind = kind
        self.line = line
        self.endLine = endLine ?? line
        self.character = character
        self.depth = depth
    }

    /// Short label for an LSP SymbolKind.
    public var kindName: String {
        switch kind {
        case 1: "file"
        case 2: "module"
        case 3: "namespace"
        case 4: "package"
        case 5: "class"
        case 6: "method"
        case 7: "property"
        case 8: "field"
        case 9: "init"
        case 10: "enum"
        case 11: "interface"
        case 12: "func"
        case 13: "var"
        case 14: "const"
        case 22: "case"
        case 23: "struct"
        case 24: "event"
        case 25: "operator"
        case 26: "type"
        default: "symbol"
        }
    }

    /// Accepts DocumentSymbol trees and flat SymbolInformation lists. Variables
    /// inside functions (parameters and locals) are left out.
    static func parse(_ value: JSONValue?) -> [LSPSymbol] {
        var result: [LSPSymbol] = []
        let functionKinds: Set<Int> = [6, 9, 12]
        let variableKinds: Set<Int> = [13, 14]
        func visit(_ items: [JSONValue], depth: Int, inFunction: Bool) {
            for item in items {
                guard let name = item["name"]?.stringValue else { continue }
                let kind = item["kind"]?.intValue ?? 0
                if inFunction, variableKinds.contains(kind) { continue }
                let fullRange = LSPRange.parse(item["range"]) ?? LSPRange.parse(item["location"]?["range"])
                let range = LSPRange.parse(item["selectionRange"]) ?? fullRange
                guard let range else { continue }
                result.append(LSPSymbol(name: name, detail: item["detail"]?.stringValue ?? item["containerName"]?.stringValue,
                                        kind: kind, line: range.startLine, endLine: fullRange?.endLine ?? range.endLine,
                                        character: range.startCharacter, depth: depth))
                if let children = item["children"]?.arrayValue {
                    visit(children, depth: depth + 1, inFunction: inFunction || functionKinds.contains(kind))
                }
            }
        }
        visit(value?.arrayValue ?? [], depth: 0, inFunction: false)
        // SymbolInformation lists are not guaranteed to be in source order.
        if value?.arrayValue?.first?["location"] != nil {
            result.sort { ($0.line, $0.character) < ($1.line, $1.character) }
        }
        return result
    }
}

/// A symbol found by `workspace/symbol`.
public struct LSPWorkspaceSymbol: Sendable, Equatable {
    public let symbol: LSPSymbol
    public let url: URL

    static func parse(_ value: JSONValue) -> LSPWorkspaceSymbol? {
        guard let name = value["name"]?.stringValue, let uri = value["location"]?["uri"]?.stringValue,
              let url = LSPText.url(forURI: uri) else { return nil }
        // WorkspaceSymbol may omit the range until resolved; the file is still useful.
        let range = LSPRange.parse(value["location"]?["range"])
        return LSPWorkspaceSymbol(symbol: LSPSymbol(name: name, detail: value["containerName"]?.stringValue,
                                                    kind: value["kind"]?.intValue ?? 0, line: range?.startLine ?? 0,
                                                    character: range?.startCharacter ?? 0, depth: 0), url: url)
    }
}

/// The signature being called and which parameter the caret is in.
public struct LSPSignatureHelp: Sendable, Equatable {
    public let label: String
    /// Character range of the active parameter within `label`.
    public let activeParameter: Range<Int>?
    public let documentation: String?

    static func parse(_ value: JSONValue?) -> LSPSignatureHelp? {
        guard let signatures = value?["signatures"]?.arrayValue, !signatures.isEmpty else { return nil }
        let index = min(max(0, value?["activeSignature"]?.intValue ?? 0), signatures.count - 1)
        let signature = signatures[index]
        guard let label = signature["label"]?.stringValue else { return nil }
        let parameters = signature["parameters"]?.arrayValue ?? []
        let active = signature["activeParameter"]?.intValue ?? value?["activeParameter"]?.intValue ?? 0
        var range: Range<Int>?
        if parameters.indices.contains(active) {
            let parameterLabel = parameters[active]["label"]
            if let text = parameterLabel?.stringValue, let found = label.range(of: text) {
                range = label.distance(from: label.startIndex, to: found.lowerBound)
                    ..< label.distance(from: label.startIndex, to: found.upperBound)
            } else if let offsets = parameterLabel?.arrayValue, offsets.count == 2,
                      let start = offsets[0].intValue, let end = offsets[1].intValue, start <= end {
                // UTF-16 offsets into the label.
                let utf16 = label.utf16
                if let lower = utf16.index(utf16.startIndex, offsetBy: start, limitedBy: utf16.endIndex),
                   let upper = utf16.index(utf16.startIndex, offsetBy: end, limitedBy: utf16.endIndex),
                   let lowerIndex = lower.samePosition(in: label), let upperIndex = upper.samePosition(in: label) {
                    range = label.distance(from: label.startIndex, to: lowerIndex)
                        ..< label.distance(from: label.startIndex, to: upperIndex)
                }
            }
        }
        let documentation = signature["documentation"]?.stringValue ?? signature["documentation"]?["value"]?.stringValue
        return LSPSignatureHelp(label: label, activeParameter: range, documentation: documentation)
    }
}

/// A quick fix or refactoring offered for a range.
public struct LSPCodeAction: Sendable, Equatable {
    public let title: String
    public let kind: String?
    public let isPreferred: Bool
    public let disabledReason: String?
    public let edit: LSPWorkspaceEdit?
    /// `workspace/executeCommand` to run after the edit, if any.
    public let command: JSONValue?
    /// The action as sent, for `codeAction/resolve`.
    public let raw: JSONValue

    /// Accepts CodeAction literals and bare Commands.
    static func parse(_ value: JSONValue) -> LSPCodeAction? {
        guard let title = value["title"]?.stringValue else { return nil }
        if let command = value["command"]?.stringValue {
            // A bare Command: its `command` field is the command id.
            return LSPCodeAction(title: title, kind: nil, isPreferred: false, disabledReason: nil, edit: nil,
                                 command: ["command": .string(command), "arguments": value["arguments"] ?? []], raw: value)
        }
        return LSPCodeAction(title: title, kind: value["kind"]?.stringValue,
                             isPreferred: value["isPreferred"]?.boolValue ?? false,
                             disabledReason: value["disabled"]?["reason"]?.stringValue,
                             edit: LSPWorkspaceEdit.parse(value["edit"]), command: value["command"], raw: value)
    }

    /// Whether `codeAction/resolve` may fill in the edit.
    public var needsResolve: Bool { edit == nil && command == nil && raw["data"] != nil }
}

public struct LSPRequestError: Error, Sendable, Equatable {
    public let message: String
}

/// An inline type or parameter hint returned by LSP `textDocument/inlayHint`.
public struct LSPInlayHint: Sendable, Equatable {
    public enum Kind: Int, Sendable {
        case other = 0
        case type = 1
        case parameter = 2
    }

    public let line: Int
    /// UTF-16 code unit offset on `line`.
    public let character: Int
    public let label: String
    public let kind: Kind
    public let paddingLeft: Bool
    public let paddingRight: Bool

    public init(line: Int, character: Int, label: String, kind: Kind = .other,
                paddingLeft: Bool = false, paddingRight: Bool = false) {
        self.line = line
        self.character = character
        self.label = label
        self.kind = kind
        self.paddingLeft = paddingLeft
        self.paddingRight = paddingRight
    }

    public static func parse(_ value: JSONValue) -> LSPInlayHint? {
        guard let pos = value["position"],
              let line = pos["line"]?.intValue,
              let character = pos["character"]?.intValue else { return nil }
        let labelText: String
        if let str = value["label"]?.stringValue {
            labelText = str
        } else if let parts = value["label"]?.arrayValue {
            labelText = parts.compactMap { $0["value"]?.stringValue }.joined()
        } else {
            return nil
        }
        guard !labelText.isEmpty else { return nil }
        let kind = Kind(rawValue: value["kind"]?.intValue ?? 0) ?? .other
        return LSPInlayHint(
            line: line,
            character: character,
            label: labelText,
            kind: kind,
            paddingLeft: value["paddingLeft"]?.boolValue ?? false,
            paddingRight: value["paddingRight"]?.boolValue ?? false
        )
    }
}

public struct LSPLocation: Sendable, Hashable {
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

/// An LSP range in UTF-16 code units.
public struct LSPRange: Sendable, Equatable {
    public let startLine: Int
    public let startCharacter: Int
    public let endLine: Int
    public let endCharacter: Int

    public init(startLine: Int, startCharacter: Int, endLine: Int, endCharacter: Int) {
        self.startLine = startLine
        self.startCharacter = startCharacter
        self.endLine = endLine
        self.endCharacter = endCharacter
    }

    static func parse(_ value: JSONValue?) -> LSPRange? {
        guard let start = value?["start"], let end = value?["end"],
              let startLine = start["line"]?.intValue, let endLine = end["line"]?.intValue else { return nil }
        return LSPRange(startLine: startLine, startCharacter: start["character"]?.intValue ?? 0,
                        endLine: endLine, endCharacter: end["character"]?.intValue ?? 0)
    }
}

public struct LSPTextEdit: Sendable, Equatable {
    public let range: LSPRange
    public let newText: String

    public init(range: LSPRange, newText: String) {
        self.range = range
        self.newText = newText
    }

    static func parse(_ value: JSONValue) -> LSPTextEdit? {
        guard let range = LSPRange.parse(value["range"]), let text = value["newText"]?.stringValue else { return nil }
        return LSPTextEdit(range: range, newText: text)
    }

    /// Applies edits that end before the caret, such as an import above it, and moves the caret along.
    /// Nil when one of them lies after the caret or there is nothing to do.
    public static func apply(_ edits: [LSPTextEdit], to lines: [String], keeping caret: (line: Int, column: Int))
        -> (text: String, line: Int, column: Int)? {
        guard !edits.isEmpty, lines.indices.contains(caret.line) else { return nil }
        let line = lines[caret.line]
        let column = min(caret.column, line.count)
        let character = LSPText.utf16Offset(ofColumn: column, in: line)
        guard edits.allSatisfy({ ($0.range.endLine, $0.range.endCharacter) <= (caret.line, character) }) else { return nil }
        let head = apply(edits, to: (lines[..<caret.line] + [String(line.prefix(column))]).joined(separator: "\n"))
        let tail = ([String(line.dropFirst(column))] + lines[(caret.line + 1)...]).joined(separator: "\n")
        let headLines = head.split(separator: "\n", omittingEmptySubsequences: false)
        return (head + tail, headLines.count - 1, headLines.last?.count ?? 0)
    }

    /// Applies edits to `text` (LF line endings). Positions past a line's end clamp to it,
    /// like LSP requires. Edits are applied from the end so earlier ones keep their positions.
    public static func apply(_ edits: [LSPTextEdit], to text: String) -> String {
        guard !edits.isEmpty else { return text }
        var units = Array(text.utf16)
        var lineStarts = [0]
        for (index, unit) in units.enumerated() where unit == 0x0A { lineStarts.append(index + 1) }
        func offset(_ line: Int, _ character: Int) -> Int {
            guard line < lineStarts.count else { return units.count }
            let start = lineStarts[max(0, line)]
            let end = line + 1 < lineStarts.count ? lineStarts[line + 1] - 1 : units.count
            return min(start + max(0, character), end)
        }
        let resolved = edits.enumerated().map { index, edit in
            (index: index, lower: offset(edit.range.startLine, edit.range.startCharacter),
             upper: offset(edit.range.endLine, edit.range.endCharacter), text: edit.newText)
        }
        // Same start: later edits in the list go after earlier ones, as the spec orders inserts.
        for edit in resolved.sorted(by: { ($0.lower, $0.index) > ($1.lower, $1.index) }) {
            let upper = max(edit.lower, edit.upper)
            units.replaceSubrange(edit.lower..<upper, with: Array(edit.text.utf16))
        }
        return String(decoding: units, as: UTF16.self)
    }
}

/// Edits across files, from `changes` or `documentChanges` (file create/rename/delete
/// operations are not supported and are reported in `unsupportedOperations`).
public struct LSPWorkspaceEdit: Sendable, Equatable {
    public enum ResourceOperation: Sendable, Equatable {
        case create(URL, overwrite: Bool, ignoreIfExists: Bool)
        case rename(old: URL, new: URL, overwrite: Bool, ignoreIfExists: Bool)
        case delete(URL, recursive: Bool, ignoreIfNotExists: Bool)

        public var targetURL: URL {
            switch self {
            case .create(let url, _, _): url
            case .rename(_, let new, _, _): new
            case .delete(let url, _, _): url
            }
        }
    }

    public var changes: [URL: [LSPTextEdit]]
    public var resourceOperations: [ResourceOperation]
    public var unsupportedOperations: Int

    /// The same edit after a file or folder moved: servers name the files as they were before.
    public func moved(_ old: URL, to new: URL) -> LSPWorkspaceEdit {
        let from = WorkspacePaths.display(old), to = WorkspacePaths.display(new)
        var copy = self
        copy.changes = Dictionary(changes.map { url, edits in
            let path = WorkspacePaths.display(url)
            if path == from { return (new, edits) }
            guard path.hasPrefix(from), let next = path.dropFirst(from.count).first, "/\\".contains(next) else { return (url, edits) }
            return (URL(fileURLWithPath: to + path.dropFirst(from.count)), edits)
        }) { $0 + $1 }
        return copy
    }

    public init(
        changes: [URL: [LSPTextEdit]] = [:],
        resourceOperations: [ResourceOperation] = [],
        unsupportedOperations: Int = 0
    ) {
        self.changes = changes
        self.resourceOperations = resourceOperations
        self.unsupportedOperations = unsupportedOperations
    }

    public var editCount: Int { changes.values.reduce(0) { $0 + $1.count } + resourceOperations.count }

    public static func parse(_ value: JSONValue?) -> LSPWorkspaceEdit? {
        guard let value, value != .null else { return nil }
        var result = LSPWorkspaceEdit()
        if let documentChanges = value["documentChanges"]?.arrayValue {
            for change in documentChanges {
                if let kind = change["kind"]?.stringValue {
                    let options = change["options"]
                    switch kind {
                    case "create":
                        if let uri = change["uri"]?.stringValue, let url = LSPText.url(forURI: uri) {
                            result.resourceOperations.append(.create(
                                url,
                                overwrite: options?["overwrite"]?.boolValue ?? false,
                                ignoreIfExists: options?["ignoreIfExists"]?.boolValue ?? false
                            ))
                        } else {
                            result.unsupportedOperations += 1
                        }
                    case "rename":
                        if let oldURI = change["oldUri"]?.stringValue, let newURI = change["newUri"]?.stringValue,
                           let oldURL = LSPText.url(forURI: oldURI), let newURL = LSPText.url(forURI: newURI) {
                            result.resourceOperations.append(.rename(
                                old: oldURL,
                                new: newURL,
                                overwrite: options?["overwrite"]?.boolValue ?? false,
                                ignoreIfExists: options?["ignoreIfExists"]?.boolValue ?? false
                            ))
                        } else {
                            result.unsupportedOperations += 1
                        }
                    case "delete":
                        if let uri = change["uri"]?.stringValue, let url = LSPText.url(forURI: uri) {
                            result.resourceOperations.append(.delete(
                                url,
                                recursive: options?["recursive"]?.boolValue ?? false,
                                ignoreIfNotExists: options?["ignoreIfNotExists"]?.boolValue ?? false
                            ))
                        } else {
                            result.unsupportedOperations += 1
                        }
                    default:
                        result.unsupportedOperations += 1
                    }
                    continue
                }
                guard let uri = change["textDocument"]?["uri"]?.stringValue, let url = LSPText.url(forURI: uri),
                      let edits = change["edits"]?.arrayValue else {
                    result.unsupportedOperations += 1
                    continue
                }
                result.changes[url, default: []] += edits.compactMap(LSPTextEdit.parse)
            }
        } else if case .object(let changes)? = value["changes"] {
            for (uri, edits) in changes {
                guard let url = LSPText.url(forURI: uri) else { continue }
                result.changes[url, default: []] += (edits.arrayValue ?? []).compactMap(LSPTextEdit.parse)
            }
        }
        return result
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
    /// `workspace/applyEdit` from the server (usually after a command); the reply says it was applied.
    public var onApplyEdit: (@Sendable (LSPWorkspaceEdit) -> Void)?
    /// The server ended without being asked to. Requests still waiting fail right after this call.
    public var onExit: (@Sendable (String) -> Void)?
    public var onServerMessage: (@Sendable (String) -> Void)?
    public var onSemanticRefresh: (@Sendable () -> Void)?

    private let process = Process()
    /// Created with the process inside FileIOGate.
    private var input: Pipe!
    private var output: Pipe!
    private let state = Mutex(State())
    private let writeLock = NSLock()
    /// Encodes and writes every message in order, off the caller's thread: a didOpen carries the
    /// whole file, and writing to a server that is busy reading blocks.
    private let sendQueue = DispatchQueue(label: "ChillIt.LanguageServer.send", qos: .userInitiated)

    private struct State {
        var nextID = 1
        var pending: [Int: @Sendable (JSONValue?, String?) -> Void] = [:]
        var initialized = false
        var usageProviders = false
        var inlayHintProvider = false
        var selectionRangeProvider = false
        var callHierarchy = false
        var typeHierarchy = false
        var completionResolver = false
        var willRename: [FileFilter] = []
        var didRename: [FileFilter] = []
        var legend: (types: [String], modifiers: [String])?
        var queued: [Data] = []
        var versions: [String: Int] = [:]
        var decoder = LSPFrameDecoder()
        var stopped = false
        var exited = false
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
            let (wasStopped, unanswered) = self.state.withLock { state in
                state.exited = true
                defer { state.pending.removeAll() }
                return (state.stopped, state.pending.sorted { $0.key < $1.key }.map(\.value))
            }
            if !wasStopped { self.onExit?(L("\(self.name) stopped (exit code \(proc.terminationStatus)).")) }
            for reply in unanswered { reply(nil, self.notRunning) }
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
                    "completion": ["completionItem": ["snippetSupport": true,
                                                      "resolveSupport": ["properties": ["additionalTextEdits"]]]],
                    "definition": ["linkSupport": true],
                    "references": [:],
                    "callHierarchy": ["dynamicRegistration": false],
                    "typeHierarchy": ["dynamicRegistration": false],
                    "semanticTokens": [
                        "requests": ["full": true],
                        "tokenTypes": .array(SemanticHighlighting.roles.keys.sorted().map(JSONValue.string)),
                        "tokenModifiers": ["readonly"], "formats": ["relative"],
                        "overlappingTokenSupport": false, "multilineTokenSupport": false,
                        "augmentsSyntaxTokens": true
                    ],
                    "signatureHelp": ["signatureInformation": [
                        "documentationFormat": ["plaintext"],
                        "parameterInformation": ["labelOffsetSupport": true],
                        "activeParameterSupport": true]],
                    "formatting": [:],
                    "rename": ["prepareSupport": false],
                    "documentSymbol": ["hierarchicalDocumentSymbolSupport": true],
                    "codeAction": [
                        "codeActionLiteralSupport": ["codeActionKind": ["valueSet": [
                            "", "quickfix", "refactor", "refactor.extract", "refactor.inline", "refactor.rewrite",
                            "source", "source.organizeImports"]]],
                        "isPreferredSupport": true,
                        "disabledSupport": true,
                        "dataSupport": true,
                        "resolveSupport": ["properties": ["edit"]]
                    ],
                    "hover": ["contentFormat": ["markdown", "plaintext"]],
                    "inlayHint": ["dynamicRegistration": false],
                    "selectionRange": ["dynamicRegistration": false]
                ],
                "workspace": ["configuration": true, "workspaceFolders": true, "applyEdit": true,
                              "fileOperations": ["willRename": true, "didRename": true],
                              "semanticTokens": ["refreshSupport": true],
                              "inlayHint": ["refreshSupport": true],
                              "workspaceEdit": ["documentChanges": true, "resourceOperations": ["create", "rename", "delete"]]]
            ]
        ]
        sendRequest("initialize", params, beforeInitialized: true) { [weak self] result in
            guard let self, !self.state.withLock({ $0.exited }) else { return }
            let provider = result?["capabilities"]?["semanticTokensProvider"]
            let caps = result?["capabilities"]
            func enabled(_ value: JSONValue?) -> Bool {
                if case .object = value { return true }
                return value?.boolValue == true
            }
            let supportsUsages = enabled(caps?["documentSymbolProvider"]) && enabled(caps?["referencesProvider"])
            let supportsInlayHints = enabled(caps?["inlayHintProvider"])
            let calls = enabled(caps?["callHierarchyProvider"]), types = enabled(caps?["typeHierarchyProvider"])
            let supportsSelectionRange = enabled(caps?["selectionRangeProvider"])
            func filters(_ name: String) -> [FileFilter] {
                caps?["workspace"]?["fileOperations"]?[name]?["filters"]?.arrayValue?.compactMap(FileFilter.init) ?? []
            }
            let willRename = filters("willRename"), didRename = filters("didRename")
            let resolvesCompletions = caps?["completionProvider"]?["resolveProvider"]?.boolValue == true
            if let full = provider?["full"], full.boolValue == true || full["delta"] != nil || full == [:],
               let legend = provider?["legend"], let types = legend["tokenTypes"]?.arrayValue {
                let modifiers = legend["tokenModifiers"]?.arrayValue ?? []
                self.state.withLock { $0.legend = (types.map { $0.stringValue ?? "" }, modifiers.map { $0.stringValue ?? "" }) }
            }
            self.state.withLock { state in
                state.usageProviders = supportsUsages
                state.inlayHintProvider = supportsInlayHints
                state.selectionRangeProvider = supportsSelectionRange
                state.callHierarchy = calls
                state.typeHierarchy = types
                state.completionResolver = resolvesCompletions
                state.willRename = willRename
                state.didRename = didRename
            }
            self.sendNotification("initialized", [:], beforeInitialized: true)
            // On the send queue, after "initialized" and before anything sent later.
            self.sendQueue.async {
                let queued = self.state.withLock { state -> [Data] in
                    state.initialized = true
                    defer { state.queued.removeAll() }
                    return state.queued
                }
                for message in queued { self.write(message) }
                if self.supportsSemanticTokens || supportsUsages || supportsInlayHints { self.onSemanticRefresh?() }
            }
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

    /// For short-lived tool probes which must outlive the asynchronous shutdown.
    func stopAndWait() {
        stop()
        process.waitUntilExit()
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

    func position(_ url: URL, _ line: Int, _ character: Int, adding extra: [String: JSONValue] = [:]) -> JSONValue {
        position(uri: LSPText.uri(for: url), line, character, adding: extra)
    }

    private func position(uri: String, _ line: Int, _ character: Int, adding extra: [String: JSONValue] = [:]) -> JSONValue {
        var params: [String: JSONValue] = [
            "textDocument": ["uri": .string(uri)],
            "position": ["line": .number(Double(line)), "character": .number(Double(character))]
        ]
        params.merge(extra) { _, new in new }
        return .object(params)
    }

    public func completion(_ url: URL, line: Int, character: Int,
                           completion: @escaping @Sendable ([LSPCompletionItem]) -> Void) {
        sendRequest("textDocument/completion", position(url, line, character)) { result in
            let items = result?["items"]?.arrayValue ?? result?.arrayValue ?? []
            completion(items.compactMap(LSPCompletionItem.parse).sorted { $0.sortText < $1.sortText })
        }
    }

    /// Edits that go along with an item. Servers leave them out of the list because finding them takes time.
    /// Returns false when the server has nothing to add.
    public func additionalEdits(of item: LSPCompletionItem, completion: @escaping @Sendable ([LSPTextEdit]) -> Void) -> Bool {
        guard item.additionalEdits.isEmpty, state.withLock({ $0.completionResolver }) else { return false }
        sendRequest("completionItem/resolve", item.raw) { result in
            completion(result?["additionalTextEdits"]?.arrayValue?.compactMap(LSPTextEdit.parse) ?? [])
        }
        return true
    }

    public func definition(_ url: URL, line: Int, character: Int,
                           completion: @escaping @Sendable ([LSPLocation]) -> Void) {
        definitionTarget(url, line: line, character: character) { target in
            if case .files(let files) = target { completion(files) } else { completion([]) }
        }
    }

    public func definitionTarget(_ url: URL, line: Int, character: Int,
                                 completion: @escaping @Sendable (DefinitionTarget) -> Void) {
        definitionTarget(uri: LSPText.uri(for: url), line: line, character: character, completion: completion)
    }

    /// `method` is textDocument/definition, /implementation or /typeDefinition: they answer alike.
    public func definitionTarget(uri: String, line: Int, character: Int, method: String = "textDocument/definition",
                                 completion: @escaping @Sendable (DefinitionTarget) -> Void) {
        sendRequestWithError(method, position(uri: uri, line, character)) { [weak self] result, error in
            if let error { return completion(.unavailable(error)) }
            let items = result?.arrayValue ?? [result ?? .null]
            let files = items.compactMap(LSPLocation.parse)
            if !files.isEmpty { return completion(.files(files)) }
            guard let self, let target = items.lazy.compactMap(MetadataSource.Target.init).first else {
                return completion(.unavailable(L("No declaration found")))
            }
            let params: JSONValue = ["textDocument": ["uri": .string(target.uri)]]
            self.sendRequestWithError("csharp/metadata", params) { response, error in
                guard let source = MetadataSource(target: target, response: response) else {
                    return completion(.unavailable(error ?? L("Could not load C# metadata from the language server")))
                }
                completion(.metadata(source))
            }
        }
    }

    public func hover(_ url: URL, line: Int, character: Int, completion: @escaping @Sendable (String?) -> Void) {
        sendRequest("textDocument/hover", position(url, line, character)) { result in
            // MarkupContent, a string, `{language, value}` (code) or a list of the last two.
            func text(_ value: JSONValue) -> String? {
                guard let body = value["value"]?.stringValue else { return value.stringValue }
                return value["language"]?.stringValue.map { "```\($0)\n\(body)\n```" } ?? body
            }
            let contents = result?["contents"]
            completion(contents?.arrayValue.map { $0.compactMap(text).joined(separator: "\n\n") } ?? contents.flatMap(text))
        }
    }

    /// Every reference to the symbol at the position, including its declaration.
    public var supportsUsageCounts: Bool { state.withLock { $0.usageProviders } }

    public func usages(_ url: URL, symbol: LSPSymbol,
                       completion: @escaping @Sendable ([LSPLocation]?) -> Void) {
        let params = position(url, symbol.line, symbol.character, adding: ["context": ["includeDeclaration": false]])
        sendRequestWithError("textDocument/references", params) { result, error in
            guard error == nil, let result else { completion(nil); return }
            completion(symbol.usageLocations(result, in: url))
        }
    }

    public func references(_ url: URL, line: Int, character: Int,
                           completion: @escaping @Sendable ([LSPLocation]) -> Void) {
        let params = position(url, line, character, adding: ["context": ["includeDeclaration": true]])
        sendRequest("textDocument/references", params) { result in
            completion(result?.arrayValue?.compactMap(LSPLocation.parse) ?? [])
        }
    }

    /// Edits that format the whole document; nil when the server cannot format it.
    public func formatting(_ url: URL, tabSize: Int, insertSpaces: Bool,
                           completion: @escaping @Sendable ([LSPTextEdit]?) -> Void) {
        sendRequest("textDocument/formatting", [
            "textDocument": ["uri": .string(LSPText.uri(for: url))],
            "options": ["tabSize": .number(Double(tabSize)), "insertSpaces": .bool(insertSpaces)]
        ]) { result in
            completion(result.map { $0.arrayValue?.compactMap(LSPTextEdit.parse) ?? [] })
        }
    }

    /// Renames the symbol at the position; the error text comes from the server.
    /// Files a server wants to hear about.
    struct FileFilter: Sendable {
        let glob: NSRegularExpression?
        let kind: String?

        init?(_ value: JSONValue) {
            guard let pattern = value["pattern"]?["glob"]?.stringValue else { return nil }
            glob = EditorConfig.regex(pattern)
            kind = value["pattern"]?["matches"]?.stringValue
        }

        func matches(_ url: URL, isFolder: Bool) -> Bool {
            guard kind == nil || kind == (isFolder ? "folder" : "file") else { return false }
            let path = WorkspacePaths.display(url).replacingOccurrences(of: "\\", with: "/")
            // Paths are absolute here; a pattern may be meant from the project's folder.
            return glob?.firstMatch(in: String(path.drop { $0 == "/" }), range: NSRange(location: 0, length: path.drop { $0 == "/" }.utf16.count)) != nil
        }
    }

    public func wantsRenames(of url: URL, isFolder: Bool) -> Bool {
        state.withLock { $0.willRename }.contains { $0.matches(url, isFolder: isFolder) }
    }

    /// What changes in other files when this one gets a new name: the imports of it.
    public func willRename(_ old: URL, to new: URL, completion: @escaping @Sendable (LSPWorkspaceEdit?) -> Void) {
        sendRequest("workspace/willRenameFiles", Self.renaming(old, new)) { completion(LSPWorkspaceEdit.parse($0)) }
    }

    public func didRename(_ old: URL, to new: URL, isFolder: Bool) {
        guard state.withLock({ $0.didRename }).contains(where: { $0.matches(old, isFolder: isFolder) }) else { return }
        sendNotification("workspace/didRenameFiles", Self.renaming(old, new))
    }

    private static func renaming(_ old: URL, _ new: URL) -> JSONValue {
        ["files": .array([["oldUri": .string(LSPText.uri(for: old)), "newUri": .string(LSPText.uri(for: new))]])]
    }

    public func rename(_ url: URL, line: Int, character: Int, newName: String,
                       completion: @escaping @Sendable (Result<LSPWorkspaceEdit, LSPRequestError>) -> Void) {
        let params = position(url, line, character, adding: ["newName": .string(newName)])
        sendRequestWithError("textDocument/rename", params) { result, error in
            if let error { return completion(.failure(LSPRequestError(message: error))) }
            guard let edit = LSPWorkspaceEdit.parse(result), edit.editCount > 0 else {
                return completion(.failure(LSPRequestError(message: L("Nothing to rename here."))))
            }
            completion(.success(edit))
        }
    }

    func executeCommand(_ command: String, completion: @escaping @Sendable (JSONValue?) -> Void) {
        sendRequest("workspace/executeCommand", ["command": .string(command), "arguments": []], reply: completion)
    }

    /// Runs a Command (`{command, arguments}`); edits it makes arrive through `onApplyEdit`.
    public func execute(_ command: JSONValue, completion: @escaping @Sendable (LSPRequestError?) -> Void) {
        guard let name = command["command"]?.stringValue else { return completion(LSPRequestError(message: L("Invalid command."))) }
        sendRequestWithError("workspace/executeCommand",
                             ["command": .string(name), "arguments": command["arguments"] ?? []]) { _, error in
            completion(error.map(LSPRequestError.init(message:)))
        }
    }

    public func signatureHelp(_ url: URL, line: Int, character: Int,
                              completion: @escaping @Sendable (LSPSignatureHelp?) -> Void) {
        sendRequest("textDocument/signatureHelp", position(url, line, character)) { result in
            completion(LSPSignatureHelp.parse(result))
        }
    }

    public func workspaceSymbols(_ query: String, completion: @escaping @Sendable ([LSPWorkspaceSymbol]) -> Void) {
        sendRequest("workspace/symbol", ["query": .string(query)]) { result in
            completion((result?.arrayValue ?? []).compactMap(LSPWorkspaceSymbol.parse))
        }
    }

    public var supportsSemanticTokens: Bool { state.withLock { $0.legend != nil && $0.initialized } }
    public var supportsInlayHints: Bool { state.withLock { $0.inlayHintProvider && $0.initialized } }
    public func supports(_ hierarchy: LSPHierarchy) -> Bool {
        state.withLock { ($0.initialized) && (hierarchy.isCalls ? $0.callHierarchy : $0.typeHierarchy) }
    }
    public var supportsSelectionRange: Bool { state.withLock { $0.selectionRangeProvider && $0.initialized } }

    public static func parseSelectionRanges(_ value: JSONValue?) -> [LSPRange] {
        guard let first = value?.arrayValue?.first else { return [] }
        var ranges: [LSPRange] = []
        var node: JSONValue? = first
        var guardCount = 0
        while let current = node, guardCount < 128 {
            guardCount += 1
            if let range = LSPRange.parse(current["range"]) {
                if ranges.last != range { ranges.append(range) }
            }
            node = current["parent"]
        }
        return ranges
    }

    public func selectionRanges(_ url: URL, line: Int, character: Int,
                                completion: @escaping @Sendable ([LSPRange]) -> Void) {
        guard supportsSelectionRange else { completion([]); return }
        let params: JSONValue = [
            "textDocument": ["uri": .string(LSPText.uri(for: url))],
            "positions": [["line": .number(Double(line)), "character": .number(Double(character))]]
        ]
        sendRequest("textDocument/selectionRange", params) { result in
            completion(Self.parseSelectionRanges(result))
        }
    }

    public func inlayHints(_ url: URL, range: LSPRange,
                           completion: @escaping @Sendable ([LSPInlayHint]) -> Void) {
        guard supportsInlayHints else { completion([]); return }
        let params: JSONValue = [
            "textDocument": ["uri": .string(LSPText.uri(for: url))],
            "range": [
                "start": ["line": .number(Double(range.startLine)), "character": .number(Double(range.startCharacter))],
                "end": ["line": .number(Double(range.endLine)), "character": .number(Double(range.endCharacter))]
            ]
        ]
        sendRequest("textDocument/inlayHint", params) { result in
            completion((result?.arrayValue ?? []).compactMap(LSPInlayHint.parse))
        }
    }

    public func semanticTokens(_ url: URL, text: String, completion: @escaping @Sendable (SemanticHighlighting?) -> Void) {
        guard let legend = state.withLock({ $0.legend }) else { completion(nil); return }
        sendRequest("textDocument/semanticTokens/full", ["textDocument": ["uri": .string(LSPText.uri(for: url))]]) { result in
            guard let data = result?["data"]?.arrayValue else { completion(nil); return }
            completion(SemanticHighlighting(text: text, data: data, types: legend.types, modifiers: legend.modifiers))
        }
    }

    public func documentSymbols(_ url: URL, completion: @escaping @Sendable ([LSPSymbol]) -> Void) {
        sendRequest("textDocument/documentSymbol", ["textDocument": ["uri": .string(LSPText.uri(for: url))]]) { result in
            completion(LSPSymbol.parse(result))
        }
    }

    /// Actions for `line` (whole line), with the diagnostics on it as context.
    public func codeActions(_ url: URL, line: Int, character: Int, diagnostics: [LSPDiagnostic],
                            completion: @escaping @Sendable ([LSPCodeAction]) -> Void) {
        let position: JSONValue = ["line": .number(Double(line)), "character": .number(Double(character))]
        sendRequest("textDocument/codeAction", [
            "textDocument": ["uri": .string(LSPText.uri(for: url))],
            "range": ["start": position, "end": position],
            "context": ["diagnostics": .array(diagnostics.map(\.raw).filter { $0 != .null })]
        ]) { result in
            completion((result?.arrayValue ?? []).compactMap(LSPCodeAction.parse))
        }
    }

    public func resolve(_ action: LSPCodeAction, completion: @escaping @Sendable (LSPCodeAction) -> Void) {
        sendRequest("codeAction/resolve", action.raw) { result in
            completion(result.flatMap(LSPCodeAction.parse) ?? action)
        }
    }

    // MARK: Transport

    func sendRequest(_ method: String, _ params: JSONValue?, beforeInitialized: Bool = false,
                             reply: @escaping @Sendable (JSONValue?) -> Void) {
        sendRequestWithError(method, params, beforeInitialized: beforeInitialized) { result, _ in reply(result) }
    }

    /// Like `sendRequest`, but also passes the error message of a failed request.
    private func sendRequestWithError(_ method: String, _ params: JSONValue?, beforeInitialized: Bool = false,
                                      reply: @escaping @Sendable (JSONValue?, String?) -> Void) {
        let id = state.withLock { state -> Int? in
            guard !state.exited else { return nil }
            defer { state.nextID += 1 }
            state.pending[state.nextID] = reply
            return state.nextID
        }
        guard let id else { return reply(nil, notRunning) }
        var message: [String: JSONValue] = ["jsonrpc": "2.0", "id": .number(Double(id)), "method": .string(method)]
        if let params { message["params"] = params }
        enqueue(.object(message), beforeInitialized: beforeInitialized)
    }

    private var notRunning: String { L("\(name) is not running.") }

    private func sendNotification(_ method: String, _ params: JSONValue?, beforeInitialized: Bool = false) {
        var message: [String: JSONValue] = ["jsonrpc": "2.0", "method": .string(method)]
        if let params { message["params"] = params }
        enqueue(.object(message), beforeInitialized: beforeInitialized)
    }

    private func respond(id: JSONValue, result: JSONValue) {
        let message = JSONValue.object(["jsonrpc": "2.0", "id": id, "result": result])
        sendQueue.async { self.write(message.encoded()) }
    }

    private func enqueue(_ message: JSONValue, beforeInitialized: Bool) {
        sendQueue.async {
            let body = message.encoded()
            let sendNow = self.state.withLock { state -> Bool in
                if state.initialized || beforeInitialized { return true }
                state.queued.append(body)
                return false
            }
            if sendNow { self.write(body) }
        }
    }

    private func write(_ body: Data) {
        writeLock.lock()
        defer { writeLock.unlock() }
        try? input.fileHandleForWriting.write(contentsOf: LSPFraming.frame(body))
    }

    private func readLoop() {
        let reader = PipeReader(output.fileHandleForReading) { [process] in process.isRunning }
        while let chunk = reader.next() {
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
                case "workspace/semanticTokens/refresh", "workspace/inlayHint/refresh":
                    respond(id: id, result: .null)
                    onSemanticRefresh?()
                case "workspace/workspaceFolders":
                    respond(id: id, result: [["uri": .string(LSPText.uri(for: root)), "name": .string(root.lastPathComponent)]])
                case "workspace/configuration":
                    let items = message["params"]?["items"]?.arrayValue ?? [.null]
                    // csharp-ls expects a settings object even when using defaults.
                    respond(id: id, result: .array(items.map {
                        $0["section"]?.stringValue == "csharp" ? .object([:]) : .null
                    }))
                case "workspace/applyEdit":
                    if let edit = LSPWorkspaceEdit.parse(message["params"]?["edit"]), let onApplyEdit {
                        onApplyEdit(edit)
                        respond(id: id, result: ["applied": true])
                    } else {
                        respond(id: id, result: ["applied": false])
                    }
                default:
                    respond(id: id, result: .null)
                }
            } else if method == "window/showMessage" || method == "window/logMessage",
                      let params = message["params"], let body = params["message"]?.stringValue,
                      method == "window/showMessage" || (params["type"]?.intValue ?? 4) <= 3 {
                onServerMessage?("\(name): \(body)")
                if body.hasPrefix("csharp-ls: Finished loading solution") && supportsSemanticTokens {
                    onSemanticRefresh?()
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
        if let error = message["error"] {
            reply?(nil, error["message"]?.stringValue ?? L("The language server reported an error."))
        } else {
            reply?(message["result"], nil)
        }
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
                         installHint: L("sourcekit-lsp comes with the Swift toolchain. Set it in Settings → SDKs."))
        case .cpp:
            let isC = fileName.lowercased().hasSuffix(".c")
            return Entry(name: "clangd", languageID: isC ? "c" : "cpp",
                         commands: [Toolchain.clangdCommand(), ["clangd"]].compactMap { $0 },
                         installHint: L("The bundled clangd is missing. Run Scripts/fetch-tools.swift."))
        case .python:
            return Entry(name: "Pyright", languageID: "python",
                         commands: [Toolchain.pyrightCommand(), ["pyright-langserver", "--stdio"],
                                    ["basedpyright-langserver", "--stdio"], ["pylsp"]].compactMap { $0 },
                         installHint: L("The bundled Pyright is missing. Run Scripts/fetch-tools.swift."))
        case .csharp:
            return Entry(name: "C# (csharp-ls)", languageID: "csharp",
                         commands: [Toolchain.csharpCommand(), ["csharp-ls"]].compactMap { $0 },
                         installHint: L("C# analysis runs on the .NET SDK. Set it in Settings → SDKs."))
        case .kotlin:
            return Entry(name: "Kotlin Language Server", languageID: "kotlin",
                         commands: [Toolchain.kotlinServerCommand(), ["kotlin-language-server"]].compactMap { $0 },
                         installHint: L("The bundled Kotlin Language Server is missing. Run Scripts/fetch-tools.swift."))
        case .java:
            let custom = ProcessInfo.processInfo.environment["CHILLIT_JDTLS"]
            let bundled = Toolchain.jdtlsCommand(data: URL(fileURLWithPath: workspaceDataToken))
            return Entry(name: "Eclipse JDT LS", languageID: "java",
                         commands: [custom.map { [$0] }, bundled, ["jdtls"]].compactMap { $0 },
                         installHint: L("The bundled JDT LS is missing. Run Scripts/fetch-tools.swift."))
        case .javascript, .typescript:
            let ext = (fileName as NSString).pathExtension.lowercased()
            let id = language == .typescript ? (ext == "tsx" ? "typescriptreact" : "typescript")
                                             : (ext == "jsx" ? "javascriptreact" : "javascript")
            return Entry(name: "TypeScript Language Server", languageID: id,
                         commands: [Toolchain.typescriptServerCommand(),
                                    ["typescript-language-server", "--stdio"]].compactMap { $0 },
                         installHint: L("The bundled TypeScript server is missing. Run Scripts/fetch-tools.swift."))
        case .html:
            let ext = (fileName as NSString).pathExtension.lowercased()
            // Vue and Svelte are highlighted like HTML but need their own servers.
            guard ext != "vue", ext != "svelte" else { return nil }
            return Entry(name: "HTML Language Server", languageID: "html",
                         commands: [Toolchain.htmlServerCommand(),
                                    ["vscode-html-language-server", "--stdio"]].compactMap { $0 },
                         installHint: L("The bundled HTML server is missing. Run Scripts/fetch-tools.swift."))
        case .css, .scss:
            let ext = (fileName as NSString).pathExtension.lowercased()
            guard ext != "sass" else { return nil }
            return Entry(name: "CSS Language Server", languageID: ext == "less" ? "less" : (language == .scss ? "scss" : "css"),
                         commands: [Toolchain.cssServerCommand(),
                                    ["vscode-css-language-server", "--stdio"]].compactMap { $0 },
                         installHint: L("The bundled CSS server is missing. Run Scripts/fetch-tools.swift."))
        case .json, .markdown, .sql, .plainText:
            return nil
        }
    }

    /// Extra servers that run next to the main one for the same file: Tailwind CSS class
    /// completion in projects that use Tailwind. Their completions are merged in; their
    /// diagnostics are not shown.
    public static func companions(for language: SourceLanguage, fileName: String = "", root: URL) -> [Entry] {
        guard [.html, .css, .scss, .javascript, .typescript].contains(language), usesTailwind(root) else { return [] }
        guard let main = entry(for: language, fileName: fileName) else { return [] }
        return [Entry(name: "Tailwind CSS Language Server", languageID: main.languageID,
                      commands: [Toolchain.tailwindServerCommand(),
                                 ["tailwindcss-language-server", "--stdio"]].compactMap { $0 },
                      installHint: L("The bundled Tailwind CSS server is missing. Run Scripts/fetch-tools.swift."))]
    }

    /// A Tailwind config file, or tailwindcss among the root package.json dependencies.
    public static func usesTailwind(_ root: URL) -> Bool {
        let fm = FileManager.default
        for name in ["tailwind.config.js", "tailwind.config.cjs", "tailwind.config.mjs", "tailwind.config.ts"]
            where fm.fileExists(atPath: root.appendingPathComponent(name).path) { return true }
        let package = root.appendingPathComponent("package.json")
        return NpmPackage.info(at: package)?.dependencies.contains { $0 == "tailwindcss" || $0.hasPrefix("@tailwindcss/") } == true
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
