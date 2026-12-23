import Foundation

/// How much one read_file may show. One read may fill about 5% of the model's context window: 200 lines / 6,000
/// characters up to 32k tokens, about 740 lines / 23,600 characters at 128k (measured in Chiller on Gemma 4).
public struct AgentReadLimits: Sendable, Equatable {
    public var lines: Int
    public var chars: Int

    public init(lines: Int = 200, chars: Int = 6_000) {
        self.lines = lines
        self.chars = chars
    }

    public static func forContextWindow(_ tokens: Int?) -> AgentReadLimits {
        let chars = min(40_000, max(6_000, Int(Double(tokens ?? 0) * 0.18)))
        return AgentReadLimits(lines: max(200, chars / 32), chars: chars)
    }
}

/// The project as the agent's file tools see it. Every edit names the snapshot of the version that was read: a file
/// changed since then is refused with STALE_SNAPSHOT instead of overwriting someone else's work, and only lines the
/// model has read (or written) may be changed. Exact matches only; nothing is applied approximately. Ported from
/// Chiller's LocalWorkspace.
public final class AgentWorkspace: @unchecked Sendable {
    public let root: URL
    private let rootPath: String
    private let limits: AgentReadLimits
    private let lock = NSLock()
    private var snapshots: [String: Snapshot] = [:]
    private var snapshotOrder: [String] = []
    private var changes: [String: AgentFileChange] = [:]

    static let maxReadBytes = 2 * 1024 * 1024
    static let maxSnapshots = 512
    /// About 100 diff lines: an ordinary edit's diff reaches the model whole, a rewritten or deleted file's does not.
    static let modelDiffChars = 4_000

    struct Snapshot {
        let path: String
        let hash: UInt64
        let observed: Set<Int>
    }

    struct TextFile: Equatable {
        var bom: Bool
        var lines: [String]
        /// The line break after each line; the last line has one only when the file ends with a break.
        var endings: [String]
        var finalNewline: Bool
    }

    struct EditOp {
        let start: Int
        let end: Int
        let lines: [String]
    }

    public struct FileEdit: Sendable {
        public let op: String
        public let startLine: Int?
        public let endLine: Int?
        public let beforeLine: Int?
        public let content: String

        public init(op: String, startLine: Int? = nil, endLine: Int? = nil, beforeLine: Int? = nil, content: String = "") {
            self.op = op
            self.startLine = startLine
            self.endLine = endLine
            self.beforeLine = beforeLine
            self.content = content
        }
    }

    public init(root: URL, limits: AgentReadLimits = AgentReadLimits()) {
        let resolved = root.standardizedFileURL.resolvingSymlinksInPath()
        self.root = resolved
        self.rootPath = WorkspacePaths.display(resolved)
        self.limits = limits
    }

    // MARK: - Paths

    /// A workspace file for `path` (relative, or absolute inside the workspace). Never outside the workspace, never
    /// through a symbolic link that leads out, and never into `.git` for changes.
    func resolve(_ path: String, mustExist: Bool, forWrite: Bool = false) throws -> URL {
        let trimmed = path.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "\\", with: "/")
        guard !trimmed.isEmpty else { throw AgentToolError("INVALID_PATH", "A path is required") }
        var relative = trimmed
        if trimmed.hasPrefix("/") || trimmed.contains(":") {
            let absolute = URL(fileURLWithPath: trimmed).standardizedFileURL
            guard let inside = WorkspacePaths.relative(absolute, to: root) else {
                throw AgentToolError("OUTSIDE_WORKSPACE", "Paths must stay inside the project", recovery: "Use a path relative to the project root")
            }
            relative = inside
        }
        var parts: [String] = []
        for component in relative.split(separator: "/") where component != "." && !component.isEmpty {
            if component == ".." {
                guard !parts.isEmpty else {
                    throw AgentToolError("OUTSIDE_WORKSPACE", "Paths must stay inside the project", recovery: "Use a path relative to the project root")
                }
                parts.removeLast()
            } else {
                parts.append(String(component))
            }
        }
        let url = parts.reduce(root) { $0.appendingPathComponent($1) }
        let fm = FileManager.default
        if mustExist, !fm.fileExists(atPath: url.path) {
            throw AgentToolError("NOT_FOUND", "\(parts.joined(separator: "/")) does not exist",
                                 recovery: "Check the name with list_files or search_text")
        }
        // Follow the links of what exists already: a new file goes where its folder leads.
        var existing = url, depth = parts.count
        while depth > 0, !fm.fileExists(atPath: existing.path) {
            guard (try? fm.destinationOfSymbolicLink(atPath: existing.path)) == nil else {
                throw AgentToolError("OUTSIDE_WORKSPACE", "The path leads through a broken link")
            }
            existing.deleteLastPathComponent()
            depth -= 1
        }
        let resolved = existing.resolvingSymlinksInPath()
        let inside = depth == 0 || resolved == root ? "" : WorkspacePaths.relative(resolved, to: root)
        guard let inside else {
            throw AgentToolError("OUTSIDE_WORKSPACE", "The path leads outside the project through a link")
        }
        if forWrite, (parts + inside.split(separator: "/").map(String.init)).contains(where: Self.isGitFolder) {
            throw AgentToolError("PROTECTED_PATH", "The .git folder is not changed by file tools", recovery: "Use git commands for repository changes")
        }
        return url
    }

    /// `.git` in every spelling the file system takes for it: other letter case, trailing dots and
    /// spaces, and the short name of Windows. Submodules have one at any depth.
    private static func isGitFolder(_ component: String) -> Bool {
        var name = component.lowercased()
        while let last = name.last, last == "." || last == " " { name.removeLast() }
        return name == ".git" || name == "git~1"
    }

    /// Workspace-relative path with `/` separators; the root itself is "".
    func relative(_ url: URL) -> String {
        let standardized = url.standardizedFileURL
        if WorkspacePaths.display(standardized).lowercased() == rootPath.lowercased() { return "" }
        return WorkspacePaths.relative(standardized, to: root) ?? url.lastPathComponent
    }

    // MARK: - Bytes and text

    func readBytes(_ url: URL) throws -> Data {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), !isDirectory.boolValue else {
            throw AgentToolError("NOT_A_FILE", "\(relative(url)) is not a file")
        }
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        if size > Self.maxReadBytes {
            throw AgentToolError("FILE_TOO_LARGE", "\(relative(url)) is larger than \(Self.maxReadBytes / 1_048_576) MiB",
                                 recovery: "Find the part you need with search_text")
        }
        do { return try FileIOGate.read(url) } catch {
            throw AgentToolError("FILE_UNAVAILABLE", "\(relative(url)) could not be read: \(error.localizedDescription)")
        }
    }

    static func hash(_ data: Data) -> UInt64 {
        // FNV-1a over the bytes and their count: change detection, not security.
        var value: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in data { value = (value ^ UInt64(byte)) &* 0x0000_0100_0000_01b3 }
        return value ^ UInt64(data.count)
    }

    static func decode(_ data: Data) throws -> TextFile {
        var bytes = data
        let bom = bytes.starts(with: [0xEF, 0xBB, 0xBF])
        if bom { bytes = bytes.dropFirst(3) }
        guard !bytes.contains(0), let text = String(data: bytes, encoding: .utf8) else {
            throw AgentToolError("NOT_TEXT", "The file is not UTF-8 text", recovery: "Binary files cannot be read or edited as text")
        }
        var lines: [String] = []
        var endings: [String] = []
        var current = ""
        var iterator = text.unicodeScalars.makeIterator()
        var pending = iterator.next()
        while let scalar = pending {
            pending = iterator.next()
            if scalar == "\n" {
                lines.append(current); endings.append("\n"); current = ""
            } else if scalar == "\r" {
                if pending == "\n" {
                    pending = iterator.next()
                    lines.append(current); endings.append("\r\n")
                } else {
                    lines.append(current); endings.append("\r")
                }
                current = ""
            } else {
                current.unicodeScalars.append(scalar)
            }
        }
        let finalNewline = !text.isEmpty && current.isEmpty && !lines.isEmpty
        if !current.isEmpty { lines.append(current) }
        return TextFile(bom: bom, lines: lines, endings: endings, finalNewline: finalNewline)
    }

    static func render(_ file: TextFile) -> Data {
        var text = ""
        for (index, line) in file.lines.enumerated() {
            text += line
            if index < file.endings.count { text += file.endings[index] }
        }
        var data = Data(text.utf8)
        if file.bom { data = Data([0xEF, 0xBB, 0xBF]) + data }
        return data
    }

    private static func eolName(_ ending: String?) -> String {
        switch ending { case "\r\n": return "CRLF"; case "\r": return "CR"; default: return "LF" }
    }

    // MARK: - Snapshots

    private func newSnapshotID() -> String { String(UUID().uuidString.prefix(8)).lowercased() }

    private func saveSnapshot(_ id: String, _ snapshot: Snapshot) {
        if snapshots.count >= Self.maxSnapshots, let oldest = snapshotOrder.first {
            snapshots[oldest] = nil
            snapshotOrder.removeFirst()
        }
        snapshots[id] = snapshot
        snapshotOrder.append(id)
    }

    private func requireSnapshot(_ id: String, path: String) throws -> Snapshot {
        guard let snapshot = snapshots[id] else {
            throw AgentToolError("UNKNOWN_SNAPSHOT", "snapshot_id \(id) is unknown", recovery: "Read the file again and use the snapshot_id it returns")
        }
        guard snapshot.path == path else {
            throw AgentToolError("SNAPSHOT_PATH_MISMATCH", "snapshot_id \(id) belongs to \(snapshot.path), not \(path)",
                                 recovery: "Use the snapshot_id returned for \(path)")
        }
        return snapshot
    }

    /// The newest snapshot of these exact bytes, named in STALE_SNAPSHOT so the model can go on without guessing.
    private func stale(_ path: String, current: Data, _ message: String) -> AgentToolError {
        let hash = Self.hash(current)
        if let known = snapshotOrder.last(where: { snapshots[$0]?.path == path && snapshots[$0]?.hash == hash }) {
            return AgentToolError("STALE_SNAPSHOT", message, recovery: "The current version of \(path) is snapshot_id \(known); use it")
        }
        return AgentToolError("STALE_SNAPSHOT", message, recovery: "Read the file again and edit with the new snapshot_id")
    }

    private func observedLines(path: String, hash: UInt64, including snapshot: Snapshot) -> Set<Int> {
        var observed = snapshot.observed
        for item in snapshots.values where item.path == path && item.hash == hash { observed.formUnion(item.observed) }
        return observed
    }

    // MARK: - Read

    public func read(path: String, startLine: Int = 1, endLine: Int? = nil) throws -> JSONValue {
        try lock.locked {
            let url = try resolve(path, mustExist: true)
            let bytes = try readBytes(url)
            let text = try Self.decode(bytes)
            let rel = relative(url)
            let total = text.lines.count
            let eol = Self.eolName(text.endings.first)
            guard startLine >= 1 else { throw AgentToolError("INVALID_RANGE", "Line numbers start at 1") }
            let id = newSnapshotID()
            if total == 0 || startLine > total {
                saveSnapshot(id, Snapshot(path: rel, hash: Self.hash(bytes), observed: []))
                return ["path": .string(rel), "snapshot_id": .string(id), "total_lines": .number(Double(total)),
                        "eol": .string(eol), "content": ""]
            }
            let declaredEnd = endLine ?? total
            guard declaredEnd >= startLine else { throw AgentToolError("INVALID_RANGE", "Requested line range is outside the file") }
            let requestedEnd = min(declaredEnd, total)
            var visibleEnd = startLine - 1
            var visibleChars = 0
            for lineNumber in startLine...requestedEnd {
                let line = text.lines[lineNumber - 1]
                if line.count > limits.chars {
                    throw AgentToolError("FILE_LINE_TOO_LARGE", "Line \(lineNumber) is too long to read: \(line.count) characters exceed the \(limits.chars) character limit")
                }
                let addition = line.count + (visibleEnd >= startLine ? 1 : 0)
                if visibleChars + addition > limits.chars || lineNumber - startLine >= limits.lines { break }
                visibleChars += addition
                visibleEnd = lineNumber
            }
            let observed = visibleEnd < startLine ? Set<Int>() : Set(startLine...visibleEnd)
            saveSnapshot(id, Snapshot(path: rel, hash: Self.hash(bytes), observed: observed))
            let content = visibleEnd < startLine ? "" :
                (startLine...visibleEnd).map { "\($0) | \(text.lines[$0 - 1])" }.joined(separator: "\n")
            var result: [String: JSONValue] = ["path": .string(rel), "snapshot_id": .string(id),
                                               "total_lines": .number(Double(total)), "eol": .string(eol), "content": .string(content)]
            // A cut read says what was shown and how to go on; models paged big files by guessing ranges.
            if visibleEnd < declaredEnd && visibleEnd >= startLine {
                result["shown_lines"] = .string("\(startLine)-\(visibleEnd)")
                result["next_start_line"] = .number(Double(visibleEnd + 1))
                result["note"] = "One read shows a limited number of lines. To find a name or text in a big file use search_text, then read around the line it gives."
            }
            return .object(result)
        }
    }

    // MARK: - Edits

    public func edit(path: String, snapshotID: String, edits: [FileEdit]) throws -> (change: AgentFileChange, snapshotID: String) {
        try lock.locked { try editLocked(path: path, snapshotID: snapshotID, edits: edits) }
    }

    private func editLocked(path: String, snapshotID: String, edits: [FileEdit]) throws -> (change: AgentFileChange, snapshotID: String) {
        let url = try resolve(path, mustExist: true, forWrite: true)
        let rel = relative(url)
        let snapshot = try requireSnapshot(snapshotID, path: rel)
        let before = try readBytes(url)
        if Self.hash(before) != snapshot.hash { throw stale(rel, current: before, "File changed after it was read; no edit was applied") }
        // Lines read under any snapshot of these exact bytes were seen: a model that read the file in parts and edits
        // with one part's snapshot_id is not sent back to read again.
        let observed = observedLines(path: rel, hash: snapshot.hash, including: snapshot)
        let (file, nextObserved) = try Self.applyEdits(try Self.decode(before), edits: edits, observed: observed)
        let after = Self.render(file)
        let change = try commit(url, before: before, after: after)
        let next = newSnapshotID()
        saveSnapshot(next, Snapshot(path: rel, hash: Self.hash(after), observed: nextObserved))
        return (change, next)
    }

    public func replaceText(path: String, snapshotID: String, oldText: String, newText: String, expectedCount: Int)
        throws -> (change: AgentFileChange, snapshotID: String) {
        try lock.locked {
            let url = try resolve(path, mustExist: true, forWrite: true)
            let rel = relative(url)
            let snapshot = try requireSnapshot(snapshotID, path: rel)
            let bytes = try readBytes(url)
            if Self.hash(bytes) != snapshot.hash { throw stale(rel, current: bytes, "File changed after it was read; no edit was applied") }
            let text = try Self.decode(bytes)
            let edits = try Self.replacementEdits(lines: text.lines, finalNewline: text.finalNewline,
                                                  oldText: oldText, newText: newText, expectedCount: expectedCount)
            return try editLocked(path: path, snapshotID: snapshotID, edits: edits)
        }
    }

    static func contentLines(_ content: String) throws -> [String] {
        if content.contains("\r") { throw AgentToolError("INVALID_EDIT", "Use LF line separators in content") }
        var body = content
        if body.hasSuffix("\n") { body.removeLast() }
        return body.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    }

    static func applyEdits(_ f: TextFile, edits: [FileEdit], observed: Set<Int>) throws -> (TextFile, Set<Int>) {
        guard !edits.isEmpty else { throw AgentToolError("EMPTY_EDIT", "At least one edit is required") }
        // Live, Gemma sent op replace with start_line, end_line and before_line all 810, meaning to insert before line
        // 810; run as a replace it lost a closing brace. Arguments of two operations are ambiguous: nothing is applied.
        if let e = edits.first(where: { ($0.op == "insert" && ($0.startLine != nil || $0.endLine != nil)) || ($0.op != "insert" && $0.beforeLine != nil) }) {
            throw AgentToolError("INVALID_EDIT", "An edit with op \(e.op) also has \(e.op == "insert" ? "start_line/end_line" : "before_line"); nothing was changed",
                                 recovery: "To add lines and keep every existing one, use op insert with before_line only; to change lines, use op replace with start_line and end_line only")
        }
        var ops: [EditOp] = []
        for e in edits {
            switch e.op {
            case "replace", "delete":
                guard let s = e.startLine else { throw AgentToolError("INVALID_EDIT", "start_line is required") }
                let end = e.endLine ?? s
                guard s >= 1, end >= s, end <= f.lines.count else { throw AgentToolError("INVALID_RANGE", "Edit range is outside the file") }
                let unread = (s...end).filter { !observed.contains($0) }
                if let first = unread.first, let last = unread.last {
                    throw AgentToolError("UNOBSERVED_RANGE", "Lines \(first)-\(last) were not read with this snapshot; read the lines before editing them",
                                         recovery: "Call read_file with start_line=\(first) and end_line=\(last), then edit with the snapshot_id it returns")
                }
                ops.append(EditOp(start: s - 1, end: end, lines: e.op == "delete" ? [] : try contentLines(e.content)))
            case "insert":
                guard let before = e.beforeLine else { throw AgentToolError("INVALID_EDIT", "before_line is required") }
                guard before >= 1, before <= f.lines.count + 1 else { throw AgentToolError("INVALID_RANGE", "Insert position is outside the file") }
                let boundary = before <= f.lines.count ? before : f.lines.count
                if boundary > 0 && !observed.contains(boundary) && !observed.contains(boundary - 1) {
                    throw AgentToolError("UNOBSERVED_RANGE", "Read a boundary line before inserting",
                                         recovery: "Call read_file with start_line=\(boundary) and end_line=\(boundary), then retry with the snapshot_id it returns")
                }
                ops.append(EditOp(start: before - 1, end: before - 1, lines: try contentLines(e.content)))
            default:
                throw AgentToolError("INVALID_EDIT", "Unsupported operation '\(e.op)'", recovery: "Use replace, insert or delete")
            }
        }
        ops.sort { $0.start < $1.start }
        for i in ops.indices.dropFirst() {
            let previous = ops[i - 1], current = ops[i]
            if current.start < previous.end ||
                (current.start == previous.start && current.start == previous.end && previous.start == previous.end) {
                throw AgentToolError("OVERLAPPING_EDITS", "Edits overlap or have ambiguous insertion positions")
            }
        }
        var lines = f.lines
        var endings = f.endings
        let eol = f.endings.first ?? "\n"
        for op in ops.reversed() {
            let removed = op.end - op.start
            for _ in 0..<removed {
                lines.remove(at: op.start)
                if op.start < endings.count { endings.remove(at: op.start) }
            }
            lines.insert(contentsOf: op.lines, at: op.start)
            for index in 0..<op.lines.count { endings.insert(eol, at: min(op.start + index, endings.count)) }
        }
        // A line ending belongs to the line before it. Retain the original end-of-file convention.
        while endings.count > lines.count { endings.removeLast() }
        while endings.count < lines.count { endings.append(eol) }
        if !f.finalNewline && !endings.isEmpty { endings.removeLast() }
        var file = f
        file.lines = lines
        file.endings = endings
        file.finalNewline = f.finalNewline && !lines.isEmpty
        return (file, shiftedObserved(ops, observed: observed))
    }

    /// Observed line numbers mapped through the edits: lines outside every edited range keep their status at their
    /// shifted position, removed lines are dropped, inserted lines become observed because the model wrote them.
    static func shiftedObserved(_ ops: [EditOp], observed: Set<Int>) -> Set<Int> {
        var shift = 0
        var regions: [(start: Int, removed: Int, inserted: Int, shiftBefore: Int)] = []
        for op in ops {
            let removed = op.end - op.start
            regions.append((op.start, removed, op.lines.count, shift))
            shift += op.lines.count - removed
        }
        var next = Set<Int>()
        for oldLine in observed {
            let index = oldLine - 1
            if regions.contains(where: { index >= $0.start && index < $0.start + $0.removed }) { continue }
            var offset = 0
            for region in regions {
                if region.start + region.removed <= index { offset += region.inserted - region.removed } else { break }
            }
            next.insert(oldLine + offset)
        }
        for region in regions {
            let first = region.start + region.shiftBefore + 1
            for line in first..<(first + region.inserted) { next.insert(line) }
        }
        return next
    }

    static func replacementEdits(lines: [String], finalNewline: Bool, oldText: String, newText: String, expectedCount: Int) throws -> [FileEdit] {
        guard !oldText.isEmpty else { throw AgentToolError("INVALID_EDIT", "old_text must not be empty") }
        if oldText.contains("\r") || newText.contains("\r") { throw AgentToolError("INVALID_EDIT", "Use LF line separators in old_text and new_text") }
        guard (1...50).contains(expectedCount) else { throw AgentToolError("INVALID_EDIT", "expected_count must be between 1 and 50") }
        let body = lines.joined(separator: "\n")
        let joined = Array((finalNewline ? body + "\n" : body).unicodeScalars)
        let needle = Array(oldText.unicodeScalars)
        let bodyCount = body.unicodeScalars.count
        var starts: [Int] = []
        var from = 0
        while from + needle.count <= joined.count {
            if joined[from] == needle[0] && Array(joined[from..<(from + needle.count)]) == needle {
                starts.append(from)
                from += needle.count
            } else {
                from += 1
            }
        }
        guard !starts.isEmpty else {
            throw AgentToolError("NO_MATCH", "old_text was not found; copy it exactly from read_file output without line numbers, including whitespace",
                                 recovery: noMatchHint(lines: lines, oldText: oldText))
        }
        var lineStart = [0]
        for line in lines { lineStart.append(lineStart.last! + line.unicodeScalars.count + 1) }
        func lineOf(_ offset: Int) -> Int {
            var index = 0
            for (i, start) in lineStart.enumerated() where start <= offset { index = i }
            return min(max(0, index), max(0, lines.count - 1))
        }
        if starts.count != expectedCount {
            let recovery = starts.count == 1
                ? "expected_count is how many times the whole old_text occurs, not the number of changes inside it. It occurs once (line \(lineOf(starts[0]) + 1)): omit expected_count."
                : "It occurs at lines \(starts.prefix(10).map { String(lineOf($0) + 1) }.joined(separator: ", ")). Add surrounding lines to make it unique, or set expected_count to \(starts.count) to replace every occurrence."
            throw AgentToolError("MATCH_COUNT_MISMATCH", "old_text matches \(starts.count) times, expected \(expectedCount); nothing was changed", recovery: recovery)
        }
        // The final line break is kept by the line model, so a match through it replaces up to the end of the last line.
        let throughEnd = starts.contains { $0 + needle.count > bodyCount }
        if throughEnd && !newText.hasSuffix("\n") {
            throw AgentToolError("INVALID_EDIT", "old_text ends with the file's final line break but new_text does not; end new_text with a line break too, or leave it out of both")
        }
        // Matches whose line ranges touch form one edit, so each edit covers distinct lines of the snapshot.
        var groups: [[Int]] = []
        for start in starts {
            let first = lineOf(start)
            if let last = groups.last?.last, lineOf(last + needle.count) >= first {
                groups[groups.count - 1].append(start)
            } else {
                groups.append([start])
            }
        }
        return groups.map { group in
            let first = lineOf(group.first!)
            let last = lineOf(group.last! + needle.count)
            let blockStart = lineStart[first]
            var block = Array(lines[first...last].joined(separator: "\n").unicodeScalars)
            for at in group.reversed() {
                let atEnd = at + needle.count > bodyCount
                let replacement = Array((atEnd ? String(newText.dropLast()) : newText).unicodeScalars)
                let lower = at - blockStart
                let upper = lower + needle.count - (atEnd ? 1 : 0)
                block.replaceSubrange(lower..<upper, with: replacement)
            }
            var scalars = String.UnicodeScalarView()
            scalars.append(contentsOf: block)
            return FileEdit(op: "replace", startLine: first + 1, endLine: last + 1, content: String(scalars))
        }
    }

    /// Why old_text did not match, for the model's next attempt. Nothing is applied from it.
    static func noMatchHint(lines: [String], oldText: String) -> String {
        let wanted = oldText.split(separator: "\n", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
        let nonEmpty = wanted.filter { !$0.isEmpty }
        guard let firstWanted = nonEmpty.first else { return "old_text has only whitespace; include the text of the lines to change" }
        // Seen live on Gemma 4: line breaks sent as a backslash and "n" because the JSON was escaped twice.
        if oldText.contains("\\n") && !lines.joined(separator: "\n").contains(oldText) {
            let unescaped = oldText.replacingOccurrences(of: "\\n", with: "\n")
            if lines.joined(separator: "\n").contains(unescaped) {
                return "old_text contains \\n as two characters; send real line breaks (one JSON escape: \\n inside the string, not \\\\n)"
            }
        }
        for index in lines.indices where lines[index].trimmingCharacters(in: .whitespaces) == firstWanted {
            let count = min(wanted.count, lines.count - index)
            let candidate = lines[index..<(index + count)]
            if zip(candidate, wanted).allSatisfy({ $0.trimmingCharacters(in: .whitespaces) == $1 }) {
                return "Lines \(index + 1)-\(index + count) match when spaces are ignored; copy them exactly, with their indentation: \"\(candidate.joined(separator: "\n").prefix(400))\""
            }
        }
        if let line = lines.firstIndex(where: { $0.contains(firstWanted) }) {
            return "The first line of old_text appears at line \(line + 1), but the following lines differ. Read the lines again and copy them exactly"
        }
        return "Search for one line of old_text with search_text, read around it, then copy the lines exactly"
    }

    // MARK: - Whole files

    public func create(path: String, content: String) throws -> (change: AgentFileChange, snapshotID: String) {
        try lock.locked {
            let url = try resolve(path, mustExist: false, forWrite: true)
            let rel = relative(url)
            if FileManager.default.fileExists(atPath: url.path) {
                throw AgentToolError("ALREADY_EXISTS", "Destination already exists", recovery: existingFileRecovery(url))
            }
            let bytes = Data(content.utf8)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try write(bytes, to: url)
            let change = makeChange(url, movedFrom: nil, before: nil, after: bytes)
            // The model wrote every line, so they all count as read: the next edit needs no read_file.
            let lineCount = (try? Self.decode(bytes).lines.count) ?? 0
            let id = newSnapshotID()
            saveSnapshot(id, Snapshot(path: rel, hash: Self.hash(bytes), observed: lineCount == 0 ? [] : Set(1...lineCount)))
            return (change, id)
        }
    }

    public func createBinary(path: String, bytes: Data) throws -> AgentFileChange {
        try lock.locked {
            let url = try resolve(path, mustExist: false, forWrite: true)
            if FileManager.default.fileExists(atPath: url.path) {
                throw AgentToolError("ALREADY_EXISTS", "Destination already exists", recovery: "Choose a new file name, e.g. add -2 before the extension")
            }
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try write(bytes, to: url)
            return makeChange(url, movedFrom: nil, before: nil, after: bytes)
        }
    }

    public func writeFile(path: String, snapshotID: String, content: String) throws -> (change: AgentFileChange, snapshotID: String) {
        try lock.locked {
            if content.contains("\r") { throw AgentToolError("INVALID_EDIT", "Use LF line separators in content; the file keeps its own line endings") }
            let url = try resolve(path, mustExist: true, forWrite: true)
            let rel = relative(url)
            let snapshot = try requireSnapshot(snapshotID, path: rel)
            let before = try readBytes(url)
            if Self.hash(before) != snapshot.hash { throw stale(rel, current: before, "File changed after it was read; nothing was written") }
            let old = try Self.decode(before)
            let observed = observedLines(path: rel, hash: snapshot.hash, including: snapshot)
            let unread = (0..<old.lines.count).map { $0 + 1 }.filter { !observed.contains($0) }
            if let first = unread.first, let last = unread.last {
                throw AgentToolError("UNOBSERVED_RANGE", "Lines \(first)-\(last) were not read with this snapshot; write_file replaces the whole file, so every line must be read first",
                                     recovery: "Read lines \(first)-\(last) with read_file and call write_file with the snapshot_id it returns, or change only the lines you read with replace_text")
            }
            let eol = old.endings.first ?? "\n"
            let body = Data((eol == "\n" ? content : content.replacingOccurrences(of: "\n", with: eol)).utf8)
            let after = old.bom ? Data([0xEF, 0xBB, 0xBF]) + body : body
            let change = try commit(url, before: before, after: after)
            let lineCount = (try? Self.decode(after).lines.count) ?? 0
            let next = newSnapshotID()
            saveSnapshot(next, Snapshot(path: rel, hash: Self.hash(after), observed: lineCount == 0 ? [] : Set(1...lineCount)))
            return (change, next)
        }
    }

    public func append(path: String, snapshotID: String, content: String) throws -> (change: AgentFileChange, snapshotID: String) {
        guard !content.isEmpty else { throw AgentToolError("INVALID_EDIT", "content must not be empty") }
        if content.contains("\r") { throw AgentToolError("INVALID_EDIT", "Use LF line separators in content") }
        let lineCount: Int = try lock.locked {
            let url = try resolve(path, mustExist: true, forWrite: true)
            _ = try requireSnapshot(snapshotID, path: relative(url))
            return try Self.decode(readBytes(url)).lines.count
        }
        var body = content
        if body.hasSuffix("\n") { body.removeLast() }
        return try edit(path: path, snapshotID: snapshotID, edits: [FileEdit(op: "insert", beforeLine: lineCount + 1, content: body)])
    }

    public func createDirectory(path: String) throws -> JSONValue {
        try lock.locked {
            let url = try resolve(path, mustExist: false, forWrite: true)
            var isDirectory: ObjCBool = false
            if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) {
                guard isDirectory.boolValue else { throw AgentToolError("NOT_DIRECTORY", "Path exists and is not a directory") }
                return ["path": .string(relative(url)), "created": false]
            }
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            return ["path": .string(relative(url)), "created": true]
        }
    }

    public func move(path: String, snapshotID: String, destination: String) throws -> AgentFileChange {
        try lock.locked {
            let from = try resolve(path, mustExist: true, forWrite: true)
            let to = try resolve(destination, mustExist: false, forWrite: true)
            let rel = relative(from)
            let snapshot = try requireSnapshot(snapshotID, path: rel)
            let bytes = try readBytes(from)
            if Self.hash(bytes) != snapshot.hash { throw stale(rel, current: bytes, "File changed after it was read") }
            if FileManager.default.fileExists(atPath: to.path) { throw AgentToolError("ALREADY_EXISTS", "Destination already exists") }
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: to.deletingLastPathComponent().path, isDirectory: &isDirectory), isDirectory.boolValue else {
                throw AgentToolError("NOT_DIRECTORY", "Destination directory must already exist",
                                     recovery: "Create it with create_directory (path=\(relative(to.deletingLastPathComponent()))), then move with the same snapshot_id")
            }
            try FileManager.default.moveItem(at: from, to: to)
            return makeChange(to, movedFrom: rel, before: bytes, after: bytes)
        }
    }

    public func delete(path: String, snapshotID: String) throws -> AgentFileChange {
        try lock.locked {
            let url = try resolve(path, mustExist: true, forWrite: true)
            let rel = relative(url)
            let snapshot = try requireSnapshot(snapshotID, path: rel)
            let bytes = try readBytes(url)
            if Self.hash(bytes) != snapshot.hash { throw stale(rel, current: bytes, "File changed after it was read") }
            try FileManager.default.removeItem(at: url)
            return makeChange(url, movedFrom: nil, before: bytes, after: nil)
        }
    }

    /// Restores the version before a change, when the file is still exactly as the change left it.
    public func undo(_ change: AgentFileChange) throws {
        try lock.locked {
            let fm = FileManager.default
            let url = try resolve(change.path, mustExist: false)
            let current = fm.fileExists(atPath: url.path) ? try? FileIOGate.read(url) : nil
            if let moved = change.movedFrom {
                guard current.map(Self.hash) == change.after.map(Self.hash) else { throw AgentToolError("UNDO_CONFLICT", "\(change.path) changed since it was moved") }
                let original = try resolve(moved, mustExist: false)
                guard !fm.fileExists(atPath: original.path) else { throw AgentToolError("UNDO_CONFLICT", "\(moved) is now occupied") }
                try fm.moveItem(at: url, to: original)
            } else if let before = change.before {
                if change.after == nil {
                    guard current == nil else { throw AgentToolError("UNDO_CONFLICT", "\(change.path) was created again") }
                    try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                } else {
                    guard current.map(Self.hash) == change.after.map(Self.hash) else { throw AgentToolError("UNDO_CONFLICT", "\(change.path) changed since this change") }
                }
                try write(before, to: url)
            } else {
                guard current.map(Self.hash) == change.after.map(Self.hash) else { throw AgentToolError("UNDO_CONFLICT", "\(change.path) changed since it was created") }
                try fm.removeItem(at: url)
            }
            changes[change.id] = nil
        }
    }

    private func existingFileRecovery(_ url: URL) -> String {
        let name = relative(url)
        guard let bytes = try? readBytes(url), let text = try? Self.decode(bytes) else {
            return "\(name) exists and is not a text file; choose another path"
        }
        let hash = Self.hash(bytes)
        let observed = snapshots.values.filter { $0.path == name && $0.hash == hash }.reduce(into: Set<Int>()) { $0.formUnion($1.observed) }
        if text.lines.indices.allSatisfy({ observed.contains($0 + 1) }),
           let known = snapshotOrder.last(where: { snapshots[$0]?.path == name && snapshots[$0]?.hash == hash }) {
            return "\(name) exists. To replace all of its content, call write_file with snapshot_id \(known) and the same content; to change a part, use replace_text with that snapshot_id"
        }
        return "\(name) exists. To replace all of its content, read it with read_file and call write_file with the snapshot_id it returns; to change a part, use replace_text"
    }

    private func write(_ data: Data, to url: URL) throws {
        do { try FileIOGate.write(data, to: url, options: .atomic) } catch {
            throw AgentToolError("WRITE_FAILED", "\(relative(url)) could not be written: \(error.localizedDescription)")
        }
    }

    private func commit(_ url: URL, before: Data, after: Data) throws -> AgentFileChange {
        // The file must still hold what was checked, right before it is replaced.
        if (try? FileIOGate.read(url)).map(Self.hash) != Self.hash(before) {
            throw stale(relative(url), current: (try? FileIOGate.read(url)) ?? Data(), "File changed while preparing the edit")
        }
        try write(after, to: url)
        return makeChange(url, movedFrom: nil, before: before, after: after)
    }

    private func makeChange(_ url: URL, movedFrom: String?, before: Data?, after: Data?) -> AgentFileChange {
        let rel = relative(url)
        let diff: String
        let oldText = before.flatMap { try? Self.decode($0) }
        let newText = after.flatMap { try? Self.decode($0) }
        if (before != nil && oldText == nil) || (after != nil && newText == nil) {
            diff = "--- \(before == nil ? "/dev/null" : "a/" + rel)\n+++ \(after == nil ? "/dev/null" : "b/" + rel)\nBinary files differ (\(before?.count ?? 0) → \(after?.count ?? 0) bytes)\n"
        } else {
            diff = ParsedDiff.generateUnified(
                old: oldText?.lines.joined(separator: "\n") ?? "", new: newText?.lines.joined(separator: "\n") ?? "",
                oldLabel: before == nil ? "/dev/null" : "a/" + (movedFrom ?? rel), newLabel: after == nil ? "/dev/null" : "b/" + rel)
        }
        let change = AgentFileChange(id: UUID().uuidString, path: rel, movedFrom: movedFrom, before: before, after: after, diff: diff)
        changes[change.id] = change
        return change
    }

    /// A file change as the model reads it: snapshot_id first, the diff of a small change to check it, only line
    /// counts for a large one (the model wrote or saw that text already).
    public static func modelJSON(_ change: AgentFileChange, snapshotID: String?) -> JSONValue {
        var o: [String: JSONValue] = ["path": .string(change.path)]
        if let snapshotID { o["snapshot_id"] = .string(snapshotID) }
        if let moved = change.movedFrom { o["moved_from"] = .string(moved) }
        if change.diff.count <= modelDiffChars {
            o["diff"] = .string(change.diff)
        } else {
            let lines = change.diff.split(separator: "\n").filter { !$0.hasPrefix("+++ ") && !$0.hasPrefix("--- ") }
            o["lines_added"] = .number(Double(lines.filter { $0.hasPrefix("+") }.count))
            o["lines_removed"] = .number(Double(lines.filter { $0.hasPrefix("-") }.count))
        }
        return .object(o)
    }
}

extension NSLock {
    func locked<T>(_ body: () throws -> T) rethrows -> T {
        lock()
        defer { unlock() }
        return try body()
    }
}
