import AlloyApp
import ChillItCore
import Foundation

/// Fetches and applies LSP `textDocument/inlayHint` for the visible range of the active editor.
/// Debounces edits and discards stale responses whose `textRevision` no longer matches.
@MainActor
final class InlayHintsController {
    private struct PendingRequest {
        let id: Int
        let documentID: String
        let revision: UInt64
        let range: ClosedRange<Int>
    }

    private struct AppliedState: Equatable {
        let documentID: String
        let revision: UInt64
        let range: ClosedRange<Int>
        let showTypes: Bool
        let showParameters: Bool
        let isDark: Bool
    }

    private weak var activeEditor: CodeEditorWidget?
    private var activeDocumentID: String?
    private var lastRevision: UInt64 = 0
    private var debounceUntil = Date.distantPast
    private var pending: PendingRequest?
    private var rawHints: [LSPInlayHint] = []
    private var rawHintsDocID: String?
    private var rawHintsRevision: UInt64 = 0
    private var rawHintsRange: ClosedRange<Int>?
    private var applied: AppliedState?
    private(set) var currentHints: [Int: [EditorInlineHint]] = [:]

    func reset() {
        activeEditor?.inlineHints = [:]
        activeEditor = nil
        activeDocumentID = nil
        lastRevision = 0
        pending = nil
        rawHints = []
        rawHintsDocID = nil
        rawHintsRevision = 0
        rawHintsRange = nil
        applied = nil
        currentHints = [:]
        debounceUntil = Date().addingTimeInterval(0.25)
    }

    func invalidate() {
        pending = nil
        rawHintsRange = nil
        applied = nil
        debounceUntil = Date().addingTimeInterval(0.15)
    }

    func receive(_ requestID: Int, hints: [LSPInlayHint]) {
        guard let pending, pending.id == requestID else { return }
        self.pending = nil
        guard activeDocumentID == pending.documentID,
              let editor = activeEditor,
              editor.textRevision == pending.revision else {
            return
        }
        rawHints = hints
        rawHintsDocID = pending.documentID
        rawHintsRevision = pending.revision
        rawHintsRange = pending.range
        applied = nil
    }

    func update(
        id: String?,
        editor: CodeEditorWidget?,
        services: LanguageServices,
        settings: EditorSettings
    ) {
        let enabled = settings.showTypeInlayHints || settings.showParameterInlayHints
        guard enabled, let id, let editor, services.supportsInlayHints(id: id) else {
            if !currentHints.isEmpty {
                currentHints = [:]
                if let activeEditor, !activeEditor.inlineHints.isEmpty {
                    activeEditor.inlineHints = [:]
                }
            }
            if !enabled {
                applied = nil
                pending = nil
            }
            return
        }

        if activeEditor !== editor || activeDocumentID != id {
            activeEditor?.inlineHints = [:]
            activeEditor = editor
            activeDocumentID = id
            lastRevision = editor.textRevision
            pending = nil
            rawHints = []
            rawHintsDocID = nil
            rawHintsRevision = 0
            rawHintsRange = nil
            applied = nil
            debounceUntil = Date().addingTimeInterval(0.2)
        } else if lastRevision != editor.textRevision {
            lastRevision = editor.textRevision
            pending = nil
            rawHintsRange = nil
            applied = nil
            // Keep existing hints briefly or clear immediately on edit to avoid misplaced hints.
            currentHints = [:]
            editor.inlineHints = [:]
            debounceUntil = Date().addingTimeInterval(0.32)
        }

        guard editor.bounds.height > 0, !editor.lines.isEmpty else { return }
        let top = max(0, Int(editor.topVisibleSourceLine))
        let visibleRows = max(20, Int(editor.bounds.height / max(1, editor.lineHeight)) + 4)
        let startLine = max(0, top - 10)
        let endLine = min(editor.lines.count - 1, top + visibleRows + 10)
        let visibleRange = startLine...endLine

        // Apply cached hints if they match the current revision and cover the viewport.
        if rawHintsDocID == id, rawHintsRevision == editor.textRevision,
           let cachedRange = rawHintsRange,
           cachedRange.lowerBound <= top && cachedRange.upperBound >= min(editor.lines.count - 1, top + visibleRows) {
            let isDark = editor.theme.cardBackground == ChillPalette.dark.island
            let targetState = AppliedState(
                documentID: id,
                revision: editor.textRevision,
                range: cachedRange,
                showTypes: settings.showTypeInlayHints,
                showParameters: settings.showParameterInlayHints,
                isDark: isDark
            )
            if applied != targetState {
                applied = targetState
                applyHints(to: editor, showTypes: settings.showTypeInlayHints, showParameters: settings.showParameterInlayHints)
            }
            return
        }

        guard Date() >= debounceUntil else { return Widget.requestAnimationTick(at: debounceUntil) }
        if let pending, pending.documentID == id, pending.revision == editor.textRevision,
           pending.range.lowerBound <= top && pending.range.upperBound >= min(editor.lines.count - 1, top + visibleRows) {
            return
        }

        let endChar = LSPText.utf16Offset(ofColumn: editor.lines[endLine].count, in: editor.lines[endLine])
        let lspRange = LSPRange(startLine: startLine, startCharacter: 0, endLine: endLine, endCharacter: endChar)
        if let reqID = services.inlayHints(id: id, range: lspRange) {
            pending = PendingRequest(id: reqID, documentID: id, revision: editor.textRevision, range: visibleRange)
        }
    }

    private func applyHints(to editor: CodeEditorWidget, showTypes: Bool, showParameters: Bool) {
        let palette = ChillPalette.of(editor.theme)
        let textColor = palette.textMuted
        var bg = palette.islandAlt
        bg.w = 0.85

        var grouped: [Int: [EditorInlineHint]] = [:]
        for hint in rawHints {
            switch hint.kind {
            case .type:
                guard showTypes else { continue }
            case .parameter:
                guard showParameters else { continue }
            case .other:
                guard showTypes || showParameters else { continue }
            }
            guard editor.lines.indices.contains(hint.line) else { continue }
            let col = LSPText.column(ofUTF16Offset: hint.character, in: editor.lines[hint.line])
            let item = EditorInlineHint(
                column: col,
                text: hint.label,
                color: textColor,
                backgroundColor: bg,
                paddingLeft: hint.paddingLeft,
                paddingRight: hint.paddingRight
            )
            grouped[hint.line, default: []].append(item)
        }
        currentHints = grouped
        editor.inlineHints = grouped
    }
}
