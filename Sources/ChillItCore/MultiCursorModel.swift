import Foundation

/// Pure multi-cursor buffer model for deterministic testing and shared multi-cursor algorithms:
/// overlap merging, single-undo batch edits, occurrence selection, and line-per-cursor paste.
public struct MultiCursorBuffer: Sendable, Equatable {
    public struct Cursor: Hashable, Sendable {
        public var offset: Int
        public var anchor: Int?

        public init(offset: Int, anchor: Int? = nil) {
            self.offset = offset
            self.anchor = anchor == offset ? nil : anchor
        }

        public var range: Range<Int>? {
            guard let anchor, anchor != offset else { return nil }
            return min(anchor, offset)..<max(anchor, offset)
        }
    }

    public struct Snapshot: Equatable, Sendable {
        public let text: String
        public let cursors: [Cursor]
    }

    public private(set) var text: String
    public private(set) var cursors: [Cursor]
    private var undoStack: [Snapshot] = []
    private var redoStack: [Snapshot] = []

    public init(text: String, cursors: [Cursor] = [Cursor(offset: 0)]) {
        self.text = text
        self.cursors = cursors.isEmpty ? [Cursor(offset: 0)] : cursors
        normalizeCursors()
    }

    /// Merges overlapping selections and duplicate cursors, keeping them sorted by start offset.
    public mutating func normalizeCursors() {
        let len = text.count
        var sorted = cursors.map { cursor -> Cursor in
            let off = max(0, min(len, cursor.offset))
            let anc = cursor.anchor.map { max(0, min(len, $0)) }
            return Cursor(offset: off, anchor: anc == off ? nil : anc)
        }
        sorted.sort { lhs, rhs in
            let lStart = lhs.range?.lowerBound ?? lhs.offset
            let rStart = rhs.range?.lowerBound ?? rhs.offset
            if lStart != rStart { return lStart < rStart }
            let lEnd = lhs.range?.upperBound ?? lhs.offset
            let rEnd = rhs.range?.upperBound ?? rhs.offset
            return lEnd < rEnd
        }
        var merged: [Cursor] = []
        for cur in sorted {
            guard let last = merged.last else {
                merged.append(cur)
                continue
            }
            let lastStart = last.range?.lowerBound ?? last.offset
            let lastEnd = last.range?.upperBound ?? last.offset
            let curStart = cur.range?.lowerBound ?? cur.offset
            let curEnd = cur.range?.upperBound ?? cur.offset
            let overlaps = (lastStart == curStart && lastEnd == curEnd)
                || (last.range != nil && curStart < lastEnd)
                || (cur.range != nil && curStart <= lastEnd && lastStart < curEnd)
            if overlaps {
                let lo = min(lastStart, curStart)
                let hi = max(lastEnd, curEnd)
                merged[merged.count - 1] = lo == hi ? Cursor(offset: hi) : Cursor(offset: hi, anchor: lo)
            } else {
                merged.append(cur)
            }
        }
        cursors = merged.isEmpty ? [Cursor(offset: 0)] : merged
    }

    public mutating func insert(_ value: String) {
        applyBatch { sorted, _ in
            sorted.map { cur in
                if let r = cur.range { return (r, value) }
                return (cur.offset..<cur.offset, value)
            }
        }
    }

    public mutating func paste(_ clipboard: String) {
        let normalized = clipboard.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        let parts = normalized.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        applyBatch { sorted, _ in
            let distribute = parts.count == sorted.count
            return sorted.enumerated().map { idx, cur in
                let insertText = distribute ? parts[idx] : normalized
                if let r = cur.range { return (r, insertText) }
                return (cur.offset..<cur.offset, insertText)
            }
        }
    }

    public mutating func deleteBackward() {
        applyBatch { sorted, _ in
            sorted.map { cur in
                if let r = cur.range { return (r, "") }
                return (max(0, cur.offset - 1)..<cur.offset, "")
            }
        }
    }

    public func copySelectedText() -> String {
        let chars = Array(text)
        return cursors.compactMap { cur -> String? in
            guard let r = cur.range else { return nil }
            let lo = max(0, min(chars.count, r.lowerBound))
            let hi = max(lo, min(chars.count, r.upperBound))
            return String(chars[lo..<hi])
        }.joined(separator: "\n")
    }

    public mutating func undo() {
        guard let snap = undoStack.popLast() else { return }
        redoStack.append(Snapshot(text: text, cursors: cursors))
        text = snap.text
        cursors = snap.cursors
    }

    public mutating func redo() {
        guard let snap = redoStack.popLast() else { return }
        undoStack.append(Snapshot(text: text, cursors: cursors))
        text = snap.text
        cursors = snap.cursors
    }

    public static func allOccurrences(of query: String, in text: String) -> [Range<Int>] {
        let needle = Array(query)
        guard !needle.isEmpty else { return [] }
        let haystack = Array(text)
        guard haystack.count >= needle.count else { return [] }
        var result: [Range<Int>] = []
        var i = 0
        let limit = haystack.count - needle.count
        while i <= limit {
            var match = true
            for j in 0..<needle.count where haystack[i + j] != needle[j] {
                match = false
                break
            }
            if match {
                result.append(i..<(i + needle.count))
                i += needle.count
            } else {
                i += 1
            }
        }
        return result
    }

    private mutating func applyBatch(
        _ makeEdits: ([Cursor], Int) -> [(range: Range<Int>, text: String)]
    ) {
        normalizeCursors()
        undoStack.append(Snapshot(text: text, cursors: cursors))
        redoStack.removeAll()
        let chars = Array(text)
        let edits = makeEdits(cursors, chars.count)
        var out: [Character] = []
        out.reserveCapacity(chars.count)
        var pos = 0
        var newOffsets: [Int] = []
        for edit in edits {
            let lo = max(pos, min(chars.count, edit.range.lowerBound))
            let hi = max(lo, min(chars.count, edit.range.upperBound))
            if pos < lo { out.append(contentsOf: chars[pos..<lo]) }
            out.append(contentsOf: edit.text)
            newOffsets.append(out.count)
            pos = hi
        }
        if pos < chars.count { out.append(contentsOf: chars[pos...]) }
        text = String(out)
        cursors = newOffsets.map { Cursor(offset: $0) }
        normalizeCursors()
    }
}
