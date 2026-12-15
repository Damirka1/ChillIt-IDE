import Foundation

/// Finding things in the project for the agent: file listing, text search, declarations and the project map.
/// Tool and build folders are skipped (the IDE's file index rules); results are bounded and paged with a cursor.
public struct AgentProject: Sendable {
    public let root: URL
    static let searchTextLimit = 400
    static let maxItems = 20_000

    public init(root: URL) {
        self.root = root.standardizedFileURL.resolvingSymlinksInPath()
    }

    func files(under path: String, glob: String?, workspace: AgentWorkspace) throws -> [String] {
        let base = try workspace.resolve(path, mustExist: true)
        let prefix = workspace.relative(base)
        var isDirectory: ObjCBool = false
        _ = FileManager.default.fileExists(atPath: base.path, isDirectory: &isDirectory)
        let index = WorkspaceFileIndex.build(root: root, limit: Self.maxItems)
        return index.entries.map(\.relativePath).filter { rel in
            let inside = !isDirectory.boolValue ? rel == prefix : (prefix.isEmpty || prefix == "." || rel.hasPrefix(prefix + "/"))
            return inside && (glob.map { Self.matches(rel, glob: $0) } ?? true)
        }
    }

    /// `*.py` matches a file name in any folder; a pattern with `/` matches the whole relative path.
    static func matches(_ path: String, glob: String) -> Bool {
        let pattern = glob.hasPrefix("./") ? String(glob.dropFirst(2)) : glob
        let subject = pattern.contains("/") ? path : String(path.split(separator: "/").last ?? "")
        var regex = "^"
        var index = pattern.startIndex
        while index < pattern.endIndex {
            let ch = pattern[index]
            if ch == "*" {
                let next = pattern.index(after: index)
                if next < pattern.endIndex, pattern[next] == "*" {
                    regex += ".*"
                    index = pattern.index(after: next)
                    if index < pattern.endIndex, pattern[index] == "/" { index = pattern.index(after: index) }
                    continue
                }
                regex += "[^/]*"
            } else if ch == "?" {
                regex += "[^/]"
            } else if ch == "{" {
                regex += "("
            } else if ch == "}" {
                regex += ")"
            } else if ch == "," {
                regex += "|"
            } else {
                regex += NSRegularExpression.escapedPattern(for: String(ch))
            }
            index = pattern.index(after: index)
        }
        regex += "$"
        return subject.range(of: regex, options: [.regularExpression, .caseInsensitive]) != nil
    }

    private static func page(_ items: [JSONValue], key: String, offset: Int, limit: Int, truncated: Bool) -> AgentToolResult {
        let size = min(max(limit, 1), 1000)
        let start = min(max(offset, 0), items.count)
        let end = min(start + size, items.count)
        let hasMore = end < items.count
        var data: [String: JSONValue] = [key: .array(Array(items[start..<end])), "truncated": .bool(truncated || hasMore)]
        if hasMore { data["nextCursor"] = .string(String(end)) }
        return .success(.object(data), truncated: truncated || hasMore)
    }

    func listFiles(path: String, glob: String?, limit: Int, cursor: String?, workspace: AgentWorkspace) throws -> AgentToolResult {
        let found = try files(under: path, glob: glob, workspace: workspace)
        return Self.page(found.map(JSONValue.string), key: "entries", offset: Int(cursor ?? "0") ?? 0, limit: limit,
                         truncated: found.count >= Self.maxItems)
    }

    func searchText(query: String, path: String, glob: String?, regex: Bool, limit: Int, context: Int, cursor: String?,
                    workspace: AgentWorkspace) throws -> AgentToolResult {
        guard !query.isEmpty else { return .failure("INVALID_QUERY", "Search query must not be empty") }
        // Live, Gemma searched for "def \n" and got a refusal with no hint. A match is within one line.
        if query.contains("\n") || (regex && query.contains("\\n")) {
            let line = query.split(separator: "\n").flatMap { regex ? $0.components(separatedBy: "\\n") : [String($0)] }
                .map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty }
            return .failure("INVALID_QUERY", "search_text matches within one line; the query must not contain a line break",
                            recovery: line.map { "Search for one line of the text, for example \"\($0.prefix(80))\", then read around the lines it finds" } ?? "Search for the text of one line")
        }
        var pattern: NSRegularExpression?
        if regex {
            do { pattern = try NSRegularExpression(pattern: query) } catch {
                return .failure("INVALID_QUERY", "The regular expression is not valid", recovery: "Escape special characters, or set regex to false for literal text")
            }
        }
        let contextLines = min(max(context, 0), 5)
        let offset = Int(cursor ?? "0") ?? 0
        let wanted = offset + min(max(limit, 1), 1000) + 1
        var matches: [JSONValue] = []
        var truncated = false
        for rel in try files(under: path, glob: glob, workspace: workspace) {
            let url = root.appendingPathComponent(rel)
            guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= AgentWorkspace.maxReadBytes,
                  let data = try? FileIOGate.read(url), let text = try? AgentWorkspace.decode(data) else { continue }
            for (index, line) in text.lines.enumerated() {
                let hit: Bool
                if let pattern {
                    hit = pattern.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) != nil
                } else {
                    hit = line.contains(query)
                }
                guard hit else { continue }
                var item: [String: JSONValue] = ["path": .string(rel), "line": .number(Double(index + 1)), "text": .string(Self.clip(line))]
                if contextLines > 0 {
                    let lower = max(0, index - contextLines), upper = min(text.lines.count - 1, index + contextLines)
                    item["context"] = .array((lower...upper).filter { $0 != index }.map { .string(Self.clip(text.lines[$0])) })
                }
                matches.append(.object(item))
                if matches.count >= Self.maxItems { truncated = true; break }
            }
            if truncated || matches.count >= wanted { break }
        }
        return Self.page(matches, key: "matches", offset: offset, limit: limit, truncated: truncated)
    }

    static func clip(_ text: String) -> String {
        let value = text.replacingOccurrences(of: "\t", with: "    ").trimmingTrailingWhitespace()
        return value.count <= searchTextLimit ? value : String(value.prefix(searchTextLimit)) + "…"
    }

    // MARK: - Declarations

    /// Declarations across common languages: a keyword, then the declared name. Lexical, not a parser.
    static let declaration = try! NSRegularExpression(pattern:
        #"^\s*(?:(?:export|public|private|protected|internal|open|fileprivate|static|final|abstract|sealed|data|async|override|partial|readonly|virtual|inline|extern|unsafe|pub(?:\([a-z]+\))?|default)\s+)*"# +
        #"(class|struct|enum|protocol|interface|record|func|fun|def|function|fn|trait|impl|object|extension|type|typealias|namespace|module|actor)\s+([A-Za-z_][A-Za-z0-9_]*)"#)

    static func declaration(in line: String) -> (kind: String, name: String)? {
        guard let match = declaration.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
              let kind = Range(match.range(at: 1), in: line), let name = Range(match.range(at: 2), in: line) else { return nil }
        return (String(line[kind]), String(line[name]))
    }

    func findSymbols(query: String, path: String?, limit: Int, workspace: AgentWorkspace) throws -> AgentToolResult {
        let needle = query.trimmingCharacters(in: .whitespaces)
        guard !needle.isEmpty, needle.count <= 120 else { throw AgentToolError("INVALID_ARGUMENTS", "query must contain 1–120 characters") }
        let cap = min(max(limit, 1), 100)
        var found: [(exact: Bool, item: JSONValue)] = []
        for rel in try files(under: path ?? ".", glob: nil, workspace: workspace) where Self.isSource(rel) {
            let url = root.appendingPathComponent(rel)
            guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 1_000_000,
                  let data = try? FileIOGate.read(url), let text = try? AgentWorkspace.decode(data) else { continue }
            for (index, line) in text.lines.enumerated() {
                guard let decl = Self.declaration(in: line), decl.name.range(of: needle, options: .caseInsensitive) != nil else { continue }
                found.append((decl.name == needle, ["path": .string(rel), "line": .number(Double(index + 1)), "kind": .string(decl.kind),
                                                    "name": .string(decl.name), "text": .string(Self.clip(line))]))
            }
            if found.count > 4 * cap { break }
        }
        let ordered = found.filter(\.exact).map(\.item) + found.filter { !$0.exact }.map(\.item)
        return .success(["symbols": .array(Array(ordered.prefix(cap))), "lexical": true, "truncated": .bool(ordered.count > cap)],
                        truncated: ordered.count > cap)
    }

    static let sourceExtensions: Set<String> = [
        "swift", "kt", "kts", "java", "cs", "fs", "py", "js", "jsx", "ts", "tsx", "mjs", "cjs", "go", "rs", "c", "h", "cc", "cpp",
        "hpp", "m", "mm", "rb", "php", "scala", "dart", "lua", "vue", "svelte"
    ]

    static func isSource(_ path: String) -> Bool {
        sourceExtensions.contains((path as NSString).pathExtension.lowercased())
    }

    /// Files grouped by folder with their top-level declarations, cut to `maxChars`. Saves the discovery rounds a
    /// model spends on list_files: in Chiller's runs "find where in the code…" took 2 rounds instead of 4.
    public func projectMap(maxChars: Int = 3_000) -> String? {
        let index = WorkspaceFileIndex.build(root: root, limit: 5_000)
        let names = index.entries.map(\.relativePath)
        guard !names.isEmpty else { return nil }
        var scanned = 0
        var outline: [String: [String]] = [:]
        for name in names where Self.isSource(name) {
            let url = root.appendingPathComponent(name)
            guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 300_000, scanned + size <= 4_000_000,
                  let data = try? FileIOGate.read(url), let text = try? AgentWorkspace.decode(data) else { continue }
            scanned += size
            // Top-level declarations only (no indentation), so a file's line stays short.
            outline[name] = text.lines.enumerated().compactMap { index, line in
                guard let first = line.first, !first.isWhitespace, let decl = Self.declaration(in: line) else { return nil }
                return "\(decl.kind) \(decl.name):\(index + 1)"
            }
        }
        var full = ""
        let byFolder = Dictionary(grouping: names) { name in name.contains("/") ? String(name[..<name.lastIndex(of: "/")!]) : "" }
        for folder in byFolder.keys.sorted() {
            full += (folder.isEmpty ? "./" : folder + "/") + "\n"
            for name in byFolder[folder]!.sorted() {
                full += "  " + (name.split(separator: "/").last.map(String.init) ?? name)
                if let decls = outline[name], !decls.isEmpty {
                    full += " — " + decls.prefix(12).joined(separator: ", ") + (decls.count > 12 ? ", …" : "")
                }
                full += "\n"
            }
        }
        let header = "\(names.count) files; declarations as kind name:line\n"
        let body = full.trimmingTrailingWhitespace()
        if header.count + body.count <= maxChars { return header + body }
        // Too large: folders with file counts first, then as many whole lines as fit.
        let cutHeader = "\(names.count) files, map cut to fit; use list_files/find_symbols for the rest\n"
        let folders = byFolder.keys.sorted().map { "\($0.isEmpty ? "." : $0)/ (\(byFolder[$0]!.count))" }.joined(separator: "\n")
        let budget = maxChars - cutHeader.count
        guard budget > 0 else { return String(cutHeader.prefix(maxChars)) }
        let text = String((folders + "\n\n" + full).prefix(budget + 1))
        return cutHeader + (text.lastIndex(of: "\n").map { String(text[..<$0]) } ?? text)
    }
}

extension String {
    func trimmingTrailingWhitespace() -> String {
        var end = endIndex
        while end > startIndex, let previous = Optional(index(before: end)), self[previous].isWhitespace { end = previous }
        return String(self[..<end])
    }
}
