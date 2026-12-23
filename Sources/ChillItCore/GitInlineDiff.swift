import Foundation

/// One contiguous Git change hunk in the live editor buffer compared against HEAD/index.
public struct GitHunkChange: Sendable, Equatable, Identifiable {
    public enum Kind: Sendable, Equatable {
        case added
        case modified
        case deleted
    }

    public let id: Int
    public let kind: Kind
    /// 1-based unified diff header numbers.
    public let oldStart: Int
    public let oldCount: Int
    public let newStart: Int
    public let newCount: Int
    /// 0-based line range in the current buffer; for `.deleted`, `lowerBound == upperBound` (anchor line).
    public let newLineRange: Range<Int>
    public let oldLines: [String]
    public let newLines: [String]

    /// 0-based line where the gutter marker is anchored.
    public var anchorLine: Int {
        max(0, newLineRange.lowerBound)
    }

    public init(
        id: Int,
        kind: Kind,
        oldStart: Int,
        oldCount: Int,
        newStart: Int,
        newCount: Int,
        newLineRange: Range<Int>,
        oldLines: [String],
        newLines: [String]
    ) {
        self.id = id
        self.kind = kind
        self.oldStart = oldStart
        self.oldCount = oldCount
        self.newStart = newStart
        self.newCount = newCount
        self.newLineRange = newLineRange
        self.oldLines = oldLines
        self.newLines = newLines
    }
}

/// Pure hunk computation, single-hunk rollback, and single-hunk `git apply --cached` patch generation.
public enum GitInlineDiff {
    /// Hunks for an editor's lines. The editor shows a final line break as an empty last line; joined, that is the text itself.
    public static func computeHunks(baseText: String, editorLines: [String]) -> [GitHunkChange] {
        computeHunks(baseText: baseText, currentText: editorLines.joined(separator: "\n"))
    }

    /// Computes zero-context hunks between `baseText` (HEAD/index) and `currentText` (editor buffer).
    public static func computeHunks(baseText: String, currentText: String) -> [GitHunkChange] {
        let unified = ParsedDiff.generateUnified(old: baseText, new: currentText, contextLines: 0)
        guard !unified.isEmpty else { return [] }
        let parsed = ParsedDiff.parse(unified)
        var changes: [GitHunkChange] = []
        changes.reserveCapacity(parsed.hunks.count)

        for (index, hunk) in parsed.hunks.enumerated() {
            let oldLines = hunk.lines.filter { $0.kind == .removed }.map(\.text)
            let newLines = hunk.lines.filter { $0.kind == .added }.map(\.text)
            let kind: GitHunkChange.Kind
            if oldLines.isEmpty && !newLines.isEmpty {
                kind = .added
            } else if !oldLines.isEmpty && newLines.isEmpty {
                kind = .deleted
            } else {
                kind = .modified
            }

            let range: Range<Int>
            if kind == .deleted {
                let anchor = max(0, hunk.newStart - 1)
                range = anchor..<anchor
            } else {
                let start = max(0, hunk.newStart - 1)
                range = start..<(start + newLines.count)
            }

            changes.append(GitHunkChange(
                id: index,
                kind: kind,
                oldStart: hunk.oldStart,
                oldCount: hunk.oldCount,
                newStart: hunk.newStart,
                newCount: hunk.newCount,
                newLineRange: range,
                oldLines: oldLines,
                newLines: newLines
            ))
        }
        return changes
    }

    /// Reverts a single hunk inside `lines`, returning the updated buffer lines.
    public static func rollbackHunk(_ hunk: GitHunkChange, in lines: [String]) -> [String] {
        var result = lines
        switch hunk.kind {
        case .added:
            let lo = max(0, min(result.count, hunk.newLineRange.lowerBound))
            let hi = max(lo, min(result.count, hunk.newLineRange.upperBound))
            result.removeSubrange(lo..<hi)
        case .modified:
            let lo = max(0, min(result.count, hunk.newLineRange.lowerBound))
            let hi = max(lo, min(result.count, hunk.newLineRange.upperBound))
            result.replaceSubrange(lo..<hi, with: hunk.oldLines)
        case .deleted:
            // `newStart` is the 1-based line *after* which lines were deleted (0 if deleted at top of file).
            let insertAt = max(0, min(result.count, hunk.newStart))
            result.insert(contentsOf: hunk.oldLines, at: insertAt)
        }
        return result.isEmpty ? [""] : result
    }

    /// Builds a valid unified diff patch for staging a single hunk with `git apply --cached --unidiff-zero`.
    public static func stagePatch(for hunk: GitHunkChange, path: String) -> String {
        let normalized = path.replacingOccurrences(of: "\\", with: "/")
        var out: [String] = [
            "diff --git a/\(normalized) b/\(normalized)",
            "--- a/\(normalized)",
            "+++ b/\(normalized)",
            "@@ -\(hunk.oldStart),\(hunk.oldCount) +\(hunk.newStart),\(hunk.newCount) @@"
        ]
        for line in hunk.oldLines { out.append("-" + line) }
        for line in hunk.newLines { out.append("+" + line) }
        return out.joined(separator: "\n") + "\n"
    }

    /// Computes hunks against the current Git index (`git show :path`) and builds a patch for the
    /// hunk covering `targetRange`, preventing line-number drift when other hunks are already staged.
    public static func stagePatchAgainstIndex(
        indexText: String,
        bufferText: String,
        targetRange: Range<Int>,
        path: String
    ) -> String? {
        let indexHunks = computeHunks(baseText: indexText, currentText: bufferText)
        guard !indexHunks.isEmpty else { return nil }
        let matched = indexHunks.first { candidate in
            if targetRange.isEmpty {
                return candidate.anchorLine == targetRange.lowerBound
                    || candidate.newLineRange.contains(targetRange.lowerBound)
            }
            if candidate.newLineRange.isEmpty {
                return targetRange.contains(candidate.anchorLine)
            }
            return candidate.newLineRange.overlaps(targetRange)
        }
        guard let hunk = matched else { return nil }
        return stagePatch(for: hunk, path: path)
    }

    /// Returns the index of the next or previous hunk relative to `currentLine` (wrapping around).
    public static func navigateHunk(from currentLine: Int, hunks: [GitHunkChange], forward: Bool) -> GitHunkChange? {
        guard !hunks.isEmpty else { return nil }
        if forward {
            return hunks.first { $0.anchorLine > currentLine } ?? hunks.first
        } else {
            return hunks.last { $0.anchorLine < currentLine } ?? hunks.last
        }
    }
}
