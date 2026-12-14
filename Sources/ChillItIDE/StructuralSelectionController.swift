import AlloyApp
import ChillItCore
import Foundation

/// Manages the expand/shrink structural selection stack for the active editor,
/// using LSP `textDocument/selectionRange` when available and falling back to
/// `StructuralSelection.expand`.
@MainActor
final class StructuralSelectionController {
    private weak var activeEditor: CodeEditorWidget?
    private var stack: [TextSpanRange] = []
    private var revision: UInt64 = 0
    private var isApplying = false

    private var lspRequestID: Int?
    private var lspRanges: [TextSpanRange] = []
    private var lspRevision: UInt64 = 0
    private var lspAnchor: TextPos?

    func handleCursorOrEdit() {
        guard !isApplying else { return }
        reset()
    }

    func reset() {
        stack.removeAll()
        lspRequestID = nil
        lspRanges.removeAll()
        lspAnchor = nil
    }

    func receive(_ requestID: Int, ranges: [LSPRange]) {
        guard lspRequestID == requestID, let editor = activeEditor, editor.textRevision == lspRevision else { return }
        lspRequestID = nil
        lspRanges = ranges.compactMap { r in
            guard editor.lines.indices.contains(r.startLine),
                  editor.lines.indices.contains(r.endLine) else { return nil }
            let sc = LSPText.column(ofUTF16Offset: r.startCharacter, in: editor.lines[r.startLine])
            let ec = LSPText.column(ofUTF16Offset: r.endCharacter, in: editor.lines[r.endLine])
            return TextSpanRange(start: TextPos(line: r.startLine, column: sc),
                                 end: TextPos(line: r.endLine, column: ec))
        }
    }

    func expand(
        editor: CodeEditorWidget,
        documentID: String,
        language: SourceLanguage,
        services: LanguageServices,
        enabled: Bool
    ) {
        guard enabled, !editor.lines.isEmpty else { return }
        if activeEditor !== editor || revision != editor.textRevision {
            reset()
            activeEditor = editor
            revision = editor.textRevision
        }

        let current = currentRange(in: editor)
        if stack.isEmpty {
            let anchor = TextPos(line: editor.cursorLine, column: editor.cursorColumn)
            if lspAnchor != anchor || lspRevision != editor.textRevision {
                lspRanges = []
                lspAnchor = anchor
                lspRevision = editor.textRevision
                if editor.lines.indices.contains(anchor.line), services.supportsSelectionRange(id: documentID) {
                    lspRequestID = services.selectionRanges(
                        id: documentID,
                        line: anchor.line,
                        column: anchor.column,
                        lineText: editor.lines[anchor.line]
                    )
                }
            }
        }

        let nextRange: TextSpanRange?
        if let lspNext = lspRanges.first(where: { $0.strictlyContains(current) }) {
            nextRange = lspNext
        } else {
            nextRange = StructuralSelection.expand(lines: editor.lines, current: current, language: language)
        }
        guard let nextRange else { return }

        stack.append(current)
        apply(nextRange, to: editor)
    }

    func shrink(editor: CodeEditorWidget, enabled: Bool) {
        guard enabled, activeEditor === editor, revision == editor.textRevision,
              let previous = stack.popLast() else { return }
        apply(previous, to: editor)
    }

    private func currentRange(in editor: CodeEditorWidget) -> TextSpanRange {
        if let sel = editor.selectionRange {
            return TextSpanRange(
                start: TextPos(line: sel.start.line, column: sel.start.column),
                end: TextPos(line: sel.end.line, column: sel.end.column)
            )
        }
        let pos = TextPos(line: editor.cursorLine, column: editor.cursorColumn)
        return TextSpanRange(start: pos, end: pos)
    }

    private func apply(_ range: TextSpanRange, to editor: CodeEditorWidget) {
        isApplying = true
        defer { isApplying = false }
        editor.select(
            from: CodePosition(line: range.start.line, column: range.start.column),
            to: CodePosition(line: range.end.line, column: range.end.column)
        )
    }
}
