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

    public let root: URL
    public let entries: [Entry]
    /// True when the walk stopped at `limit` files.
    public let isTruncated: Bool

    public init(root: URL, entries: [Entry], isTruncated: Bool = false) {
        self.root = root
        self.entries = entries
        self.isTruncated = isTruncated
    }

    public static func build(root: URL, excluding excluded: Set<String> = skippedFolders, limit: Int = 50_000,
                             isCancelled: () -> Bool = { false }) -> WorkspaceFileIndex {
        let fm = FileManager.default
        var entries: [Entry] = []
        var pending: [(URL, String)] = [(root, "")]
        let keys: [URLResourceKey] = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey]
        while let (folder, prefix) = pending.popLast() {
            if isCancelled() { break }
            guard let children = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys,
                                                              options: [.skipsHiddenFiles]) else { continue }
            for child in children {
                guard let values = try? child.resourceValues(forKeys: Set(keys)), values.isSymbolicLink != true else {
                    continue
                }
                let name = child.lastPathComponent
                let path = prefix.isEmpty ? name : prefix + "/" + name
                if values.isDirectory == true {
                    if !excluded.contains(name) && !name.hasPrefix(".") { pending.append((child, path)) }
                } else if values.isRegularFile == true {
                    entries.append(Entry(url: child, relativePath: path))
                    if entries.count >= limit {
                        return WorkspaceFileIndex(root: root, entries: sorted(entries), isTruncated: true)
                    }
                }
            }
        }
        return WorkspaceFileIndex(root: root, entries: sorted(entries))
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
        for entry in entries {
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
}

public enum WorkspaceTextSearch {
    public static let maxFileSize = 2 * 1024 * 1024

    /// Plain-text search over indexed files. Binary, oversized and non-UTF-8
    /// files are skipped; stops after `limit` hits.
    public static func search(_ query: String, in index: WorkspaceFileIndex, caseSensitive: Bool = false,
                              limit: Int = 1_000, isCancelled: () -> Bool = { false }) -> (hits: [TextSearchHit], isTruncated: Bool) {
        guard !query.isEmpty, !query.contains("\n") else { return ([], false) }
        let options: String.CompareOptions = caseSensitive ? [] : [.caseInsensitive]
        var hits: [TextSearchHit] = []
        for entry in index.entries {
            if isCancelled() { break }
            guard let size = try? entry.url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= maxFileSize,
                  let data = try? FileIOGate.read(entry.url), !data.contains(0),
                  let text = String(data: data, encoding: .utf8) else { continue }
            var lineNumber = 0
            // "\r\n" is a single Character in Swift, so split on every newline form.
            for line in text.split(omittingEmptySubsequences: false, whereSeparator: { $0 == "\n" || $0 == "\r\n" || $0 == "\r" }) {
                var searchStart = line.startIndex
                while let range = line.range(of: query, options: options, range: searchStart..<line.endIndex) {
                    hits.append(TextSearchHit(
                        url: entry.url, relativePath: entry.relativePath, line: lineNumber,
                        column: line.distance(from: line.startIndex, to: range.lowerBound),
                        length: query.count, preview: preview(of: line)))
                    if hits.count >= limit { return (hits, true) }
                    searchStart = range.upperBound
                }
                lineNumber += 1
            }
        }
        return (hits, false)
    }

    static func preview(of line: Substring) -> String {
        let trimmed = line.drop { $0 == " " || $0 == "\t" }
        return trimmed.count > 160 ? String(trimmed.prefix(160)) + "…" : String(trimmed)
    }
}
