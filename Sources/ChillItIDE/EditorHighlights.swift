import AlloyApp
import ChillItCore
import Foundation
import Synchronization

/// Keep the active document's index off the UI thread. Cursor movement and
/// scrolling use this snapshot and only search the visible lines for words.
@MainActor
final class EditorHighlights {
    private final class Job: Sendable {
        let cancelled = Atomic(false)
        let result = Mutex<SourceHighlights?>(nil)
    }
    private let queue = DispatchQueue(label: "ChillItIDE.highlights", qos: .userInitiated)
    private var job: Job?
    private weak var active: CodeEditorWidget?
    private var revision: UInt64 = 0
    private var snapshot: SourceHighlights?
    private var applied: Options?

    private struct Options: Equatable {
        let rainbow, pairs, words, tasks: Bool
        let conflicts: [ConflictBlock]
        let swapsSides: Bool
        init(_ settings: EditorSettings, conflicts: [ConflictBlock], swapsSides: Bool) {
            self.conflicts = conflicts
            self.swapsSides = swapsSides
            rainbow = settings.rainbowBrackets
            pairs = settings.highlightBracketPair
            words = settings.highlightOccurrences
            tasks = settings.highlightTasks
        }
    }

    func update(editor: CodeEditorWidget?, language: SourceLanguage, settings: EditorSettings,
                conflicts: [ConflictBlock] = [], swapsSides: Bool = false,
                wake: @escaping @Sendable () -> Void) {
        let options = Options(settings, conflicts: conflicts, swapsSides: swapsSides)
        let enabled = options.rainbow || options.pairs || options.words || options.tasks || !conflicts.isEmpty
        let target = enabled ? editor : nil
        if target !== active || revision != (target?.textRevision ?? 0) {
            let editing = target === active
            job?.cancelled.store(true, ordering: .relaxed)
            job = nil
            active?.decorateLine = nil
            active = target
            snapshot = nil
            applied = nil
            revision = target?.textRevision ?? 0
            guard let target else { return }
            let task = Job()
            job = task
            let lines = target.lines
            queue.asyncAfter(deadline: .now() + (editing ? 0.12 : 0)) {
                guard !task.cancelled.load(ordering: .relaxed) else { return }
                let index = SourceHighlights(lines: lines, language: language) {
                    task.cancelled.load(ordering: .relaxed)
                }
                guard !task.cancelled.load(ordering: .relaxed) else { return }
                task.result.withLock { $0 = index }
                wake()
            }
        }
        if let ready = job?.result.withLock({ $0 }) {
            snapshot = ready
            job = nil
        }
        guard let target, let snapshot, applied != options else { return }
        applied = options
        let version = revision
        var lastCaret: CodePosition?
        var lastAnchor: CodePosition?
        var pair: [SourceHighlights.Point] = []
        var word: String?
        target.decorateLine = { editor, row, theme, spans in
            guard editor.textRevision == version, editor.lines.indices.contains(editor.cursorLine) else { return [] }
            let caret = CodePosition(line: editor.cursorLine, column: editor.cursorColumn)
            if lastCaret != caret || lastAnchor != editor.selectionAnchor {
                lastCaret = caret
                lastAnchor = editor.selectionAnchor
                let point = SourceHighlights.Point(caret.line, caret.column)
                let selection = editor.selectionRange
                pair = options.pairs && selection == nil ? snapshot.pair(at: point) : []
                word = nil
                if options.words && selection?.start.line == selection?.end.line {
                    let range = selection.map { $0.start.column..<$0.end.column }
                    word = snapshot.word(in: editor.lines[caret.line], at: point, selection: range)
                }
            }
            if let marks = snapshot.marks[row] {
                let visible = marks.filter { $0.isTask ? options.tasks : options.rainbow }
                if !visible.isEmpty {
                    let colors = ChillHighlighter.colors(for: language, theme: theme)
                    Self.recolor(&spans, marks: visible, colors: colors)
                }
            }
            var backgrounds: [EditorHighlight] = []
            if let conflict = options.conflicts.first(where: { $0.lines.contains(row) }) {
                let palette = ChillPalette.of(theme), length = editor.lines[row].count
                var tint = conflict.ours.contains(row) != options.swapsSides ? palette.info : palette.success
                // The markers and the common ancestor belong to neither side.
                if !conflict.ours.contains(row) && !conflict.theirs.contains(row) { tint = palette.textMuted }
                tint.w = 0.16
                backgrounds.append(EditorHighlight(0..<length, color: tint))
            }
            if let word {
                var tint = theme.accent
                tint.w = 0.17
                backgrounds += snapshot.occurrences(of: word, in: editor.lines[row], row: row)
                    .map { EditorHighlight($0, color: tint) }
            }
            for end in pair where end.line == row {
                var tint = theme.accent
                tint.w = 0.32
                backgrounds.append(EditorHighlight(end.column..<(end.column + 1), color: tint))
            }
            return backgrounds
        }
    }

    /// Split only spans intersecting a mark, preserving URL underlines and
    /// semantic colors on both sides.
    private nonisolated static func recolor(_ spans: inout [TextSpan], marks: [SourceHighlights.Mark],
                                             colors: ChillHighlighter.Palette) {
        var result: [TextSpan] = []
        var offset = 0, index = 0
        for span in spans {
            let end = offset + span.text.count
            if index == marks.count || marks[index].range.lowerBound >= end {
                result.append(span)
                offset = end
                continue
            }
            var cursor = span.text.startIndex
            while offset < end {
                while index < marks.count && marks[index].range.upperBound <= offset { index += 1 }
                var next = end
                var piece = span
                if index < marks.count {
                    let mark = marks[index]
                    if mark.range.contains(offset) {
                        piece.color = colors[mark.role] ?? span.color
                        next = min(end, mark.range.upperBound)
                    } else { next = min(end, mark.range.lowerBound) }
                }
                let stop = span.text.index(cursor, offsetBy: next - offset)
                piece.text = String(span.text[cursor..<stop])
                result.append(piece)
                cursor = stop
                offset = next
            }
        }
        spans = result
    }
}
