import Foundation

/// Files of a workspace folder, collected once in the background for quick open
/// and find in files. Tool and VCS folders are skipped.
public struct WorkspaceFileIndex: Sendable {
    public struct Entry: Sendable, Equatable {
        public let url: URL
        /// Path relative to the workspace root with `/` separators.
        public let relativePath: String
        public var name: Substring { relativePath.split(separator: "/").last ?? Substring(relativePath) }
    }

    public static let skippedFolders: Set<String> = [
        ".git", ".build", ".swiftpm", ".vs", ".idea", ".gradle", "node_modules", "DerivedData", "__pycache__",
        "bin", "obj", "build", ".venv", "venv"
    ]

    /// Folders that only hold what tools made. A project with a list of ignored files knows better whether `build` holds
    /// results or scripts.
    static func cacheFolders(of root: URL) -> Set<String> {
        let hasList = FileManager.default.fileExists(atPath: root.appendingPathComponent(".gitignore").path)
        return skippedFolders.subtracting(hasList ? ["bin", "obj", "build"] : []).union([".pytest_cache", ".mypy_cache", ".ruff_cache"])
    }

    /// Folders with a dot that hold a project's own files, unlike the caches of its tools.
    static let projectDotFolders: Set<String> = [
        ".github", ".gitlab", ".gitea", ".forgejo", ".circleci", ".azuredevops", ".devcontainer", ".vscode", ".config",
        ".husky", ".changeset", ".storybook", ".claude", ".cursor", ".run"
    ]

    public let root: URL
    public let entries: [Entry]
    /// Hidden files such as `.github/workflows/ci.yml`: for searches only, project views leave them out.
    public let dotEntries: [Entry]
    /// True when the walk stopped at `limit` files.
    public let isTruncated: Bool

    public init(root: URL, entries: [Entry], dotEntries: [Entry] = [], isTruncated: Bool = false) {
        self.root = root
        self.entries = entries
        self.dotEntries = dotEntries
        self.isTruncated = isTruncated
    }

    public static func build(root: URL, excluding excluded: Set<String> = skippedFolders, limit: Int = 50_000,
                             includesDotFiles: Bool = false, isCancelled: () -> Bool = { false }) -> WorkspaceFileIndex {
        let fm = FileManager.default
        var entries: [Entry] = [], dotEntries: [Entry] = []
        var pending: [(folder: URL, prefix: String, isDot: Bool)] = [(root, "", false)]
        let keys: [URLResourceKey] = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .isHiddenKey]
        while let (folder, prefix, isInDotFolder) = pending.popLast() {
            if isCancelled() { break }
            guard let children = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys,
                                                              options: includesDotFiles ? [] : [.skipsHiddenFiles]) else { continue }
            for child in children {
                guard let values = try? child.resourceValues(forKeys: Set(keys)), values.isSymbolicLink != true else {
                    continue
                }
                let name = child.lastPathComponent
                let hasDot = name.hasPrefix(".")
                if includesDotFiles, values.isHidden == true, !hasDot || name == ".DS_Store" { continue }
                let path = prefix.isEmpty ? name : prefix + "/" + name
                if values.isDirectory == true {
                    if !excluded.contains(name), !hasDot || (includesDotFiles && projectDotFolders.contains(name)) {
                        pending.append((child, path, isInDotFolder || hasDot))
                    }
                } else if values.isRegularFile == true {
                    // Windows has no rule that a dot hides a file, so views there show `.gitignore` as before.
                    #if os(Windows)
                    let isHidden = values.isHidden == true
                    #else
                    // Foundation on Linux skips such files in a listing but does not call them hidden.
                    let isHidden = values.isHidden == true || hasDot
                    #endif
                    if isInDotFolder || isHidden {
                        dotEntries.append(Entry(url: child, relativePath: path))
                    } else {
                        entries.append(Entry(url: child, relativePath: path))
                    }
                    if entries.count + dotEntries.count >= limit {
                        return WorkspaceFileIndex(root: root, entries: sorted(entries), dotEntries: sorted(dotEntries), isTruncated: true)
                    }
                }
            }
        }
        return WorkspaceFileIndex(root: root, entries: sorted(entries), dotEntries: sorted(dotEntries))
    }

    private static func sorted(_ entries: [Entry]) -> [Entry] {
        entries.sorted { $0.relativePath.localizedStandardCompare($1.relativePath) == .orderedAscending }
    }

    /// Best fuzzy matches for `query` (file name weighs more than folders).
    public func search(_ query: String, limit: Int = 50) -> [(entry: Entry, match: FuzzyMatch)] {
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else {
            return entries.prefix(limit).map { ($0, FuzzyMatch(score: 0, positions: [])) }
        }
        var results: [(entry: Entry, match: FuzzyMatch)] = []
        for entry in entries + dotEntries {
            if let match = FuzzyMatcher.match(trimmed, in: entry.relativePath) {
                results.append((entry, match))
            }
        }
        results.sort {
            if $0.match.score != $1.match.score { return $0.match.score > $1.match.score }
            return $0.entry.relativePath.count < $1.entry.relativePath.count
        }
        return Array(results.prefix(limit))
    }
}

public struct FuzzyMatch: Sendable, Equatable {
    public let score: Int
    /// Character offsets in the candidate that matched the query.
    public let positions: [Int]
}

/// Subsequence matcher in the spirit of "Go to File": query characters must
/// appear in order; matches at word starts, after separators, in the file
/// name and in consecutive runs score higher.
public enum FuzzyMatcher {
    public static func match(_ query: String, in candidate: String) -> FuzzyMatch? {
        let q = Array(query.lowercased().filter { $0 != " " })
        guard !q.isEmpty else { return FuzzyMatch(score: 0, positions: []) }
        let original = Array(candidate)
        let c = original.map { Character($0.lowercased()) }
        guard q.count <= c.count else { return nil }
        let nameStart = (original.lastIndex(of: "/") ?? -1) + 1

        // Prefer matches inside the file name: try there first, then the whole path.
        if let inName = greedy(q, c, original, from: nameStart, nameStart: nameStart) {
            return FuzzyMatch(score: inName.score + 40, positions: inName.positions)
        }
        return greedy(q, c, original, from: 0, nameStart: nameStart)
    }

    private static func greedy(_ q: [Character], _ c: [Character], _ original: [Character],
                               from start: Int, nameStart: Int) -> FuzzyMatch? {
        var positions: [Int] = []
        var qi = 0
        var i = start
        while i < c.count, qi < q.count {
            if c[i] == q[qi] {
                positions.append(i)
                qi += 1
            }
            i += 1
        }
        guard qi == q.count else { return nil }
        var score = 0
        for (n, p) in positions.enumerated() {
            score += 1
            if p >= nameStart { score += 2 }
            if p == nameStart { score += 8 }
            if p > 0 {
                let prev = original[p - 1]
                if prev == "/" || prev == "_" || prev == "-" || prev == "." || prev == " " {
                    score += 6
                } else if original[p].isUppercase && prev.isLowercase {
                    score += 5
                }
            }
            if n > 0 && positions[n - 1] == p - 1 { score += 4 }
        }
        // Shorter spans read as tighter matches.
        score -= (positions.last! - positions.first!) / 4
        return FuzzyMatch(score: score, positions: positions)
    }
}

/// A line containing the query in some file of the workspace.
public struct TextSearchHit: Sendable, Equatable {
    public let url: URL
    public let relativePath: String
    /// Zero-based line and column of the match start.
    public let line: Int
    public let column: Int
    public let length: Int
    /// The line, trimmed of leading whitespace and cut to a readable length.
    public let preview: String
    /// Where the match starts in `preview`; may be past its end.
    public let previewColumn: Int
}

public enum WorkspaceTextSearch {
    public static let maxFileSize = 2 * 1024 * 1024

    /// Search over indexed files, line by line. Binary and oversized files are skipped; stops after `limit`
    /// hits. `openTexts` has the unsaved text of open files by `key(_:)`, which counts instead of the file's.
    public static func search(_ matcher: TextMatcher, in index: WorkspaceFileIndex, openTexts: [String: String] = [:],
                              limit: Int = 1_000, isCancelled: () -> Bool = { false }) -> (hits: [TextSearchHit], isTruncated: Bool) {
        var hits: [TextSearchHit] = []
        let isComplete = forEachLine(matcher, index, openTexts, isCancelled) { entry, number, line in
            for range in matcher.ranges(in: line) {
                let column = line.distance(from: line.startIndex, to: range.lowerBound)
                let indent = line.prefix { $0 == " " || $0 == "\t" }.count
                let (preview, start) = preview(of: line[...], around: max(0, column - indent))
                hits.append(TextSearchHit(
                    url: entry.url, relativePath: entry.relativePath, line: number, column: column,
                    length: line.distance(from: range.lowerBound, to: range.upperBound),
                    preview: preview, previewColumn: start))
                if hits.count >= limit { return false }
            }
            return true
        }
        return (hits, !isComplete)
    }

    /// Edits that put `replacement` in place of every match; `isTruncated` when there are more than `limit`.
    public static func replace(_ matcher: TextMatcher, with replacement: String, in index: WorkspaceFileIndex,
                               openTexts: [String: String] = [:], limit: Int = 10_000,
                               isCancelled: () -> Bool = { false }) -> (edit: LSPWorkspaceEdit, isTruncated: Bool) {
        var changes: [URL: [LSPTextEdit]] = [:]
        var count = 0
        let isComplete = forEachLine(matcher, index, openTexts, isCancelled) { entry, number, line in
            for (range, text) in matcher.replacements(in: line, with: replacement) where line[range] != text {
                func offset(_ index: String.Index) -> Int { line.utf16.distance(from: line.startIndex, to: index) }
                changes[entry.url, default: []].append(LSPTextEdit(
                    range: LSPRange(startLine: number, startCharacter: offset(range.lowerBound),
                                    endLine: number, endCharacter: offset(range.upperBound)), newText: text))
                count += 1
                if count > limit { return false }
            }
            return true
        }
        return (LSPWorkspaceEdit(changes: changes), !isComplete)
    }

    /// The key of a file in `openTexts`.
    public static func key(_ url: URL) -> String { WorkspacePaths.display(url).lowercased() }

    /// Calls `body` with the lines of every file that can match, until it returns false; returns false then.
    private static func forEachLine(_ matcher: TextMatcher, _ index: WorkspaceFileIndex, _ openTexts: [String: String],
                                    _ isCancelled: () -> Bool,
                                    _ body: (WorkspaceFileIndex.Entry, Int, String) -> Bool) -> Bool {
        guard !matcher.query.isEmpty, !matcher.query.contains("\n") else { return true }
        for entry in index.entries + index.dotEntries {
            if isCancelled() { break }
            guard let text = openTexts.isEmpty ? contents(entry.url) : openTexts[key(entry.url)] ?? contents(entry.url),
                  matcher.mayMatch(text, isCancelled: isCancelled) else { continue }
            var number = 0
            // "\r\n" is a single Character in Swift, so split on every newline form.
            for line in text.split(omittingEmptySubsequences: false, whereSeparator: { $0 == "\n" || $0 == "\r\n" || $0 == "\r" }) {
                if !body(entry, number, String(line)) { return false }
                number += 1
            }
        }
        return true
    }

    private static func contents(_ url: URL) -> String? {
        guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= maxFileSize,
              let data = try? FileIOGate.read(url), !data.contains(0) else { return nil }
        return WorkspaceDocument.text(of: data)
    }

    /// The part of a long line with the match at `column`, and where the match is in it.
    static func preview(of line: Substring, around column: Int) -> (String, Int) {
        let text = preview(of: line)
        guard column > 120, text.count > 160 else { return (text, column) }
        let rest = line.drop { $0 == " " || $0 == "\t" }.dropFirst(column - 40)
        return ("…" + rest.prefix(160) + (rest.count > 160 ? "…" : ""), 41)
    }

    static func preview(of line: Substring) -> String {
        let trimmed = line.drop { $0 == " " || $0 == "\t" }
        return trimmed.count > 160 ? String(trimmed.prefix(160)) + "…" : String(trimmed)
    }
}
