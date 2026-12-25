import Foundation

/// Structured representation of a unified diff for one file, ready for
/// both Unified and Side-by-Side visual rendering.
public struct ParsedDiff: Sendable, Equatable {
    public struct Hunk: Sendable, Equatable {
        public let oldStart: Int
        public let oldCount: Int
        public let newStart: Int
        public let newCount: Int
        /// Optional context heading printed by git after the closing `@@` (e.g. function signature).
        public let context: String
        public let lines: [Line]

        public init(oldStart: Int, oldCount: Int, newStart: Int, newCount: Int, context: String, lines: [Line]) {
            self.oldStart = oldStart
            self.oldCount = oldCount
            self.newStart = newStart
            self.newCount = newCount
            self.context = context
            self.lines = lines
        }

        /// Human-readable line range label for the hunk banner.
        public var rangeLabel: String {
            let newEnd = max(newStart, newStart + max(0, newCount - 1))
            if newCount == 0 {
                let oldEnd = max(oldStart, oldStart + max(0, oldCount - 1))
                return oldCount <= 1 ? L("Deleted at line \(oldStart)") : L("Deleted lines \(oldStart)–\(oldEnd)")
            }
            return newCount <= 1 ? L("Line \(newStart)") : L("Lines \(newStart)–\(newEnd)")
        }
    }

    public struct Line: Sendable, Equatable {
        public enum Kind: Sendable, Equatable {
            case context
            case added
            case removed
        }

        public let kind: Kind
        public let oldNumber: Int?
        public let newNumber: Int?
        public let text: String
        /// Highlighted character range within `text` when paired with a modified counterpart.
        public var changedRange: Range<Int>?

        public init(kind: Kind, oldNumber: Int?, newNumber: Int?, text: String, changedRange: Range<Int>? = nil) {
            self.kind = kind
            self.oldNumber = oldNumber
            self.newNumber = newNumber
            self.text = text
            self.changedRange = changedRange
        }
    }

    /// One visual row in Unified mode.
    public enum UnifiedRow: Sendable, Equatable {
        case hunkHeader(hunkIndex: Int, hunk: Hunk)
        case line(Line)
    }

    /// One side (Before or After) of a Side-by-Side row.
    public struct SideCell: Sendable, Equatable {
        public enum Kind: Sendable, Equatable {
            case context
            case added
            case removed
            case empty
        }

        public let kind: Kind
        public let lineNumber: Int?
        public let text: String
        public let changedRange: Range<Int>?

        public static let empty = SideCell(kind: .empty, lineNumber: nil, text: "", changedRange: nil)

        public init(kind: Kind, lineNumber: Int?, text: String, changedRange: Range<Int>? = nil) {
            self.kind = kind
            self.lineNumber = lineNumber
            self.text = text
            self.changedRange = changedRange
        }
    }

    /// One visual row in Side-by-Side mode.
    public enum SplitRow: Sendable, Equatable {
        case hunkHeader(hunkIndex: Int, hunk: Hunk)
        case pair(left: SideCell, right: SideCell)
    }

    public let hunks: [Hunk]
    public let addedCount: Int
    public let removedCount: Int
    public let isNewFile: Bool
    public let isDeletedFile: Bool
    public let isBinary: Bool

    public var isEmpty: Bool { hunks.isEmpty && !isBinary }

    public init(hunks: [Hunk], addedCount: Int, removedCount: Int,
                isNewFile: Bool, isDeletedFile: Bool, isBinary: Bool) {
        self.hunks = hunks
        self.addedCount = addedCount
        self.removedCount = removedCount
        self.isNewFile = isNewFile
        self.isDeletedFile = isDeletedFile
        self.isBinary = isBinary
    }

    /// Parses raw `git diff` output into structured hunks with real old/new line numbers
    /// and inline change ranges for paired modified lines.
    public static func parse(_ rawDiff: String) -> ParsedDiff {
        let normalized = rawDiff.replacingOccurrences(of: "\r\n", with: "\n")
        let rawLines = normalized.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)

        var isNewFile = false
        var isDeletedFile = false
        var isBinary = false
        var hunks: [Hunk] = []
        var addedCount = 0
        var removedCount = 0

        var currentHeader: (oldStart: Int, oldCount: Int, newStart: Int, newCount: Int, context: String)?
        var currentLines: [Line] = []
        var oldLine = 0
        var newLine = 0

        func flushHunk() {
            guard let header = currentHeader else { return }
            let enriched = Self.annotateInlineChanges(in: currentLines)
            hunks.append(Hunk(
                oldStart: header.oldStart,
                oldCount: header.oldCount,
                newStart: header.newStart,
                newCount: header.newCount,
                context: header.context,
                lines: enriched
            ))
            currentHeader = nil
            currentLines = []
        }

        for (index, raw) in rawLines.enumerated() {
            // Drop trailing synthetic empty element from final newline.
            if index == rawLines.count - 1 && raw.isEmpty { break }

            if currentHeader == nil {
                if raw.hasPrefix("new file") || raw == "--- /dev/null" { isNewFile = true }
                if raw.hasPrefix("deleted file") || raw == "+++ /dev/null" { isDeletedFile = true }
                if raw.hasPrefix("Binary files ") || raw == "GIT binary patch" { isBinary = true }
            }

            if raw.hasPrefix("@@ "), let parsed = parseHunkHeader(raw) {
                flushHunk()
                currentHeader = parsed
                oldLine = parsed.oldStart
                newLine = parsed.newStart
                continue
            }

            guard currentHeader != nil else { continue }

            if raw.hasPrefix("+++ ") || raw.hasPrefix("--- ") || raw.hasPrefix("diff --git ") {
                flushHunk()
                continue
            }
            if raw.hasPrefix("\\ No newline at end of file") {
                continue
            }

            if raw.hasPrefix("+") {
                let text = String(raw.dropFirst())
                currentLines.append(Line(kind: .added, oldNumber: nil, newNumber: newLine, text: text))
                newLine += 1
                addedCount += 1
            } else if raw.hasPrefix("-") {
                let text = String(raw.dropFirst())
                currentLines.append(Line(kind: .removed, oldNumber: oldLine, newNumber: nil, text: text))
                oldLine += 1
                removedCount += 1
            } else if raw.hasPrefix(" ") {
                let text = String(raw.dropFirst())
                currentLines.append(Line(kind: .context, oldNumber: oldLine, newNumber: newLine, text: text))
                oldLine += 1
                newLine += 1
            } else {
                currentLines.append(Line(kind: .context, oldNumber: oldLine, newNumber: newLine, text: raw))
                oldLine += 1
                newLine += 1
            }
        }
        flushHunk()

        return ParsedDiff(
            hunks: hunks,
            addedCount: addedCount,
            removedCount: removedCount,
            isNewFile: isNewFile,
            isDeletedFile: isDeletedFile,
            isBinary: isBinary
        )
    }

    /// Flattens hunks into rows for the Unified view, returning rows and the row index of each hunk.
    public func unifiedRows() -> (rows: [UnifiedRow], hunkRowIndices: [Int]) {
        var rows: [UnifiedRow] = []
        var hunkIndices: [Int] = []
        for (idx, hunk) in hunks.enumerated() {
            hunkIndices.append(rows.count)
            rows.append(.hunkHeader(hunkIndex: idx, hunk: hunk))
            for line in hunk.lines {
                rows.append(.line(line))
            }
        }
        return (rows, hunkIndices)
    }

    /// Aligns removed/added runs side-by-side for the Split view, returning rows and each hunk's row index.
    public func splitRows() -> (rows: [SplitRow], hunkRowIndices: [Int]) {
        var rows: [SplitRow] = []
        var hunkIndices: [Int] = []
        for (idx, hunk) in hunks.enumerated() {
            hunkIndices.append(rows.count)
            rows.append(.hunkHeader(hunkIndex: idx, hunk: hunk))
            var i = 0
            let lines = hunk.lines
            while i < lines.count {
                let line = lines[i]
                if line.kind == .context {
                    let left = SideCell(kind: .context, lineNumber: line.oldNumber, text: line.text)
                    let right = SideCell(kind: .context, lineNumber: line.newNumber, text: line.text)
                    rows.append(.pair(left: left, right: right))
                    i += 1
                    continue
                }
                // Collect a contiguous block of removed lines followed by added lines.
                var removed: [Line] = []
                while i < lines.count && lines[i].kind == .removed {
                    removed.append(lines[i])
                    i += 1
                }
                var added: [Line] = []
                while i < lines.count && lines[i].kind == .added {
                    added.append(lines[i])
                    i += 1
                }
                let pairCount = max(removed.count, added.count)
                for p in 0..<pairCount {
                    let left: SideCell = p < removed.count
                        ? SideCell(kind: .removed, lineNumber: removed[p].oldNumber,
                                   text: removed[p].text, changedRange: removed[p].changedRange)
                        : .empty
                    let right: SideCell = p < added.count
                        ? SideCell(kind: .added, lineNumber: added[p].newNumber,
                                   text: added[p].text, changedRange: added[p].changedRange)
                        : .empty
                    rows.append(.pair(left: left, right: right))
                }
            }
        }
        return (rows, hunkIndices)
    }

    // MARK: - Helpers

    /// Parses `@@ -oldStart[,oldCount] +newStart[,newCount] @@[ context]`.
    private static func parseHunkHeader(_ line: String) -> (oldStart: Int, oldCount: Int, newStart: Int, newCount: Int, context: String)? {
        guard line.hasPrefix("@@ "),
              let closeRange = line.range(of: " @@", range: line.index(line.startIndex, offsetBy: 3)..<line.endIndex) else {
            return nil
        }
        let body = String(line[line.index(line.startIndex, offsetBy: 3)..<closeRange.lowerBound])
        let parts = body.split(separator: " ")
        guard parts.count >= 2,
              parts[0].hasPrefix("-"),
              parts[1].hasPrefix("+") else { return nil }
        let oldRange = parseRange(parts[0].dropFirst())
        let newRange = parseRange(parts[1].dropFirst())
        guard let oldRange, let newRange else { return nil }
        let context = String(line[closeRange.upperBound...]).trimmingCharacters(in: .whitespaces)
        return (oldRange.start, oldRange.count, newRange.start, newRange.count, context)
    }

    private static func parseRange(_ s: Substring) -> (start: Int, count: Int)? {
        let pieces = s.split(separator: ",", maxSplits: 1)
        guard let start = Int(pieces[0]) else { return nil }
        let count = pieces.count == 2 ? (Int(pieces[1]) ?? 1) : 1
        return (start, count)
    }

    /// Finds common prefix/suffix for paired removed+added lines so the UI can highlight
    /// the exact edited substring inside a modified line.
    private static func annotateInlineChanges(in lines: [Line]) -> [Line] {
        var result = lines
        var i = 0
        while i < result.count {
            if result[i].kind != .removed {
                i += 1
                continue
            }
            let remStart = i
            while i < result.count && result[i].kind == .removed { i += 1 }
            let remEnd = i
            let addStart = i
            while i < result.count && result[i].kind == .added { i += 1 }
            let addEnd = i

            let pairs = min(remEnd - remStart, addEnd - addStart)
            for p in 0..<pairs {
                let (oldRange, newRange) = inlineDiffRange(old: result[remStart + p].text,
                                                           new: result[addStart + p].text)
                result[remStart + p].changedRange = oldRange
                result[addStart + p].changedRange = newRange
            }
        }
        return result
    }

    /// Character index ranges that differ between `old` and `new`, or `nil` if the whole line differs.
    public static func inlineDiffRange(old: String, new: String) -> (old: Range<Int>?, new: Range<Int>?) {
        let a = Array(old)
        let b = Array(new)
        guard !a.isEmpty, !b.isEmpty, a != b else { return (nil, nil) }

        var prefix = 0
        let minLen = min(a.count, b.count)
        while prefix < minLen && a[prefix] == b[prefix] { prefix += 1 }

        var suffix = 0
        while suffix < (minLen - prefix) && a[a.count - 1 - suffix] == b[b.count - 1 - suffix] {
            suffix += 1
        }

        // Only highlight inline when there is meaningful shared context; otherwise the whole line is new.
        guard prefix + suffix >= 3 else { return (nil, nil) }

        let oldEnd = a.count - suffix
        let newEnd = b.count - suffix
        let oldRange = prefix < oldEnd ? (prefix..<oldEnd) : nil
        let newRange = prefix < newEnd ? (prefix..<newEnd) : nil
        return (oldRange, newRange)
    }

    /// Generates a standard unified diff string comparing `old` and `new` (LF-normalized).
    public static func generateUnified(
        old: String,
        new: String,
        oldLabel: String = "a/file",
        newLabel: String = "b/file",
        contextLines: Int = 3
    ) -> String {
        let a = splitLinesForDiff(old)
        let b = splitLinesForDiff(new)
        guard a != b else { return "" }

        enum Op { case equal(Int, Int), delete(Int), insert(Int) }
        let ops: [Op] = computeMyersOps(a: a, b: b).map {
            switch $0 {
            case .equal(let i, let j): .equal(i, j)
            case .delete(let i): .delete(i)
            case .insert(let j): .insert(j)
            }
        }
        guard ops.contains(where: { if case .equal = $0 { false } else { true } }) else { return "" }

        // Group changed ops with surrounding context into hunks.
        let ctx = max(0, contextLines)
        var changeIndices: [Int] = []
        for (idx, op) in ops.enumerated() {
            if case .equal = op { continue }
            changeIndices.append(idx)
        }
        guard !changeIndices.isEmpty else { return "" }

        var hunkRanges: [ClosedRange<Int>] = []
        var lo = max(0, changeIndices[0] - ctx)
        var hi = min(ops.count - 1, changeIndices[0] + ctx)
        for idx in changeIndices.dropFirst() {
            let nextLo = max(0, idx - ctx)
            let nextHi = min(ops.count - 1, idx + ctx)
            if nextLo <= hi + 1 {
                hi = max(hi, nextHi)
            } else {
                hunkRanges.append(lo...hi)
                lo = nextLo
                hi = nextHi
            }
        }
        hunkRanges.append(lo...hi)

        var out: [String] = ["--- \(oldLabel)", "+++ \(newLabel)"]
        for range in hunkRanges {
            var oldStart = 0
            var newStart = 0
            var oldCount = 0
            var newCount = 0
            var body: [String] = []
            for i in range {
                switch ops[i] {
                case .equal(let ai, let bi):
                    if oldStart == 0 { oldStart = ai + 1 }
                    if newStart == 0 { newStart = bi + 1 }
                    oldCount += 1
                    newCount += 1
                    body.append(" " + a[ai])
                case .delete(let ai):
                    if oldStart == 0 { oldStart = ai + 1 }
                    oldCount += 1
                    body.append("-" + a[ai])
                case .insert(let bi):
                    if newStart == 0 { newStart = bi + 1 }
                    newCount += 1
                    body.append("+" + b[bi])
                }
            }
            if oldStart == 0 {
                // Pure insertion: find preceding old line number.
                var prevOld = 0
                for k in stride(from: range.lowerBound - 1, through: 0, by: -1) {
                    if case .equal(let ai, _) = ops[k] { prevOld = ai + 1; break }
                    if case .delete(let ai) = ops[k] { prevOld = ai + 1; break }
                }
                oldStart = prevOld
            }
            if newStart == 0 {
                var prevNew = 0
                for k in stride(from: range.lowerBound - 1, through: 0, by: -1) {
                    if case .equal(_, let bi) = ops[k] { prevNew = bi + 1; break }
                    if case .insert(let bi) = ops[k] { prevNew = bi + 1; break }
                }
                newStart = prevNew
            }
            out.append("@@ -\(oldStart),\(oldCount) +\(newStart),\(newCount) @@")
            out.append(contentsOf: body)
        }
        return out.joined(separator: "\n") + "\n"
    }

    private enum DiffOp { case equal(Int, Int), delete(Int), insert(Int) }

    private static func splitLinesForDiff(_ text: String) -> [String] {
        guard !text.isEmpty else { return [] }
        let norm = text.replacingOccurrences(of: "\r\n", with: "\n")
        var lines = norm.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        if lines.last == "" && norm.hasSuffix("\n") {
            lines.removeLast()
        }
        return lines
    }

    /// Myers O((N+M)D) line diff, with prefix/suffix trimming for speed.
    private static func computeMyersOps(a: [String], b: [String]) -> [DiffOp] {
        var prefix = 0
        let minLen = min(a.count, b.count)
        while prefix < minLen && a[prefix] == b[prefix] { prefix += 1 }

        var suffix = 0
        while suffix < (minLen - prefix) && a[a.count - 1 - suffix] == b[b.count - 1 - suffix] {
            suffix += 1
        }

        let midA = Array(a[prefix..<(a.count - suffix)])
        let midB = Array(b[prefix..<(b.count - suffix)])

        var result: [DiffOp] = []
        result.reserveCapacity(a.count + b.count)
        for i in 0..<prefix { result.append(.equal(i, i)) }

        let n = midA.count
        let m = midB.count
        if n == 0 {
            for j in 0..<m { result.append(.insert(prefix + j)) }
        } else if m == 0 {
            for i in 0..<n { result.append(.delete(prefix + i)) }
        } else {
            let maxD = min(n + m, 1024)
            let offset = maxD
            var v = [Int](repeating: 0, count: 2 * maxD + 1)
            // Flat triangular trace: for step d >= 1, stores the d active diagonals from step d - 1
            // at indices base..<(base + d) where base = (d - 1) * d / 2.
            var flatTrace: [Int] = []
            var foundD: Int? = nil

            outer: for d in 0...maxD {
                if d > 0 {
                    // Save the d active diagonals from step d - 1: k = -(d-1), -(d-1)+2, ..., (d-1)
                    var saveK = -(d - 1)
                    while saveK <= (d - 1) {
                        flatTrace.append(v[offset + saveK])
                        saveK += 2
                    }
                }
                var k = -d
                while k <= d {
                    var x: Int
                    if k == -d || (k != d && v[offset + k - 1] < v[offset + k + 1]) {
                        x = v[offset + k + 1]
                    } else {
                        x = v[offset + k - 1] + 1
                    }
                    var y = x - k
                    while x < n && y < m && midA[x] == midB[y] {
                        x += 1
                        y += 1
                    }
                    v[offset + k] = x
                    if x >= n && y >= m {
                        foundD = d
                        break outer
                    }
                    k += 2
                }
            }

            if let finalD = foundD {
                var midOps: [DiffOp] = []
                var x = n
                var y = m
                func savedV(step d: Int, diagonal k: Int) -> Int {
                    let base = (d - 1) * d / 2
                    return flatTrace[base + (k + (d - 1)) / 2]
                }
                for d in stride(from: finalD, through: 1, by: -1) {
                    let k = x - y
                    let prevK: Int
                    if k == -d || (k != d && savedV(step: d, diagonal: k - 1) < savedV(step: d, diagonal: k + 1)) {
                        prevK = k + 1
                    } else {
                        prevK = k - 1
                    }
                    let prevX = savedV(step: d, diagonal: prevK)
                    let prevY = prevX - prevK
                    while x > prevX && y > prevY {
                        midOps.append(.equal(prefix + x - 1, prefix + y - 1))
                        x -= 1
                        y -= 1
                    }
                    if x == prevX {
                        midOps.append(.insert(prefix + prevY))
                    } else {
                        midOps.append(.delete(prefix + prevX))
                    }
                    x = prevX
                    y = prevY
                }
                // Initial d == 0 snake from (0, 0) to (x, y).
                while x > 0 && y > 0 {
                    midOps.append(.equal(prefix + x - 1, prefix + y - 1))
                    x -= 1
                    y -= 1
                }
                result.append(contentsOf: midOps.reversed())
            } else {
                // Fallback for massively rewritten files (>1024 edits): replace trimmed middle block.
                for i in 0..<n { result.append(.delete(prefix + i)) }
                for j in 0..<m { result.append(.insert(prefix + j)) }
            }
        }

        for s in 0..<suffix {
            let ai = a.count - suffix + s
            let bi = b.count - suffix + s
            result.append(.equal(ai, bi))
        }
        return result
    }
}

/// The changes of one file with their size, for lists.
public struct FileDiff: Sendable, Equatable {
    public let path: String
    public let diff: String
    public let added: Int
    public let removed: Int

    /// The files of what `git diff` printed.
    static func list(_ output: String) -> [FileDiff] {
        GitHubCLI.split(output).map { file in
            let parsed = ParsedDiff.parse(file.diff)
            return FileDiff(path: file.path, diff: file.diff, added: parsed.addedCount, removed: parsed.removedCount)
        }
    }
}
