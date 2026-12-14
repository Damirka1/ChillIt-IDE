import AlloyApp
import ChillItCore
import Foundation

/// Debounced, cancellable AI inline ghost-text completion controller for the active `CodeEditorWidget`.
/// Renders the first line inline at the caret via `EditorInlineHint` (composed cleanly with LSP inlay
/// hints) and any extra lines in a lightweight line-footer ghost block below the caret line.
@MainActor
final class AIInlineCompletionController {
    struct GhostSuggestion: Equatable {
        let documentID: String
        let revision: UInt64
        let line: Int
        let column: Int
        let text: String

        var firstLine: String {
            if let nl = text.firstIndex(of: "\n") {
                return String(text[..<nl])
            }
            return text
        }

        var extraLines: [String] {
            guard let nl = text.firstIndex(of: "\n") else { return [] }
            let rest = text[text.index(after: nl)...]
            return rest.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        }
    }

    var envProvider: () -> [String: String] = { [:] }
    var wake: @Sendable () -> Void = {}

    private weak var activeEditor: CodeEditorWidget?
    private var activeDocumentID: String?
    private var lastRevision: UInt64 = 0
    private var lastLine = -1
    private var lastColumn = -1
    private var debounceUntil = Date.distantFuture
    private var forceTrigger = false

    private var inFlightTask: Task<Void, Never>?
    private var requestGeneration: UInt64 = 0
    private(set) var suggestion: GhostSuggestion?
    private var appliedFooterLine: Int?
    private var lastAppliedHintsKey = ""

    var hasSuggestion: Bool { suggestion != nil }

    func reset() {
        cancelInFlight()
        clearVisuals()
        activeEditor = nil
        activeDocumentID = nil
        lastRevision = 0
        lastLine = -1
        lastColumn = -1
        debounceUntil = .distantFuture
        forceTrigger = false
    }

    /// Manually triggers an inline completion at the current caret immediately (e.g. Option+\).
    func triggerNow() {
        forceTrigger = true
        debounceUntil = .distantPast
    }

    func dismiss() {
        cancelInFlight()
        guard suggestion != nil || appliedFooterLine != nil else { return }
        suggestion = nil
        clearVisuals()
    }

    /// Handles Tab (accept full), Option+Right (accept next word), and Esc (dismiss) when a
    /// ghost suggestion is active. Returns `true` when the key event was consumed.
    func handleKey(_ event: KeyEvent, in editor: CodeEditorWidget) -> Bool {
        guard let current = suggestion,
              editor === activeEditor,
              editor.textRevision == current.revision,
              editor.cursorLine == current.line,
              editor.cursorColumn == current.column else {
            return false
        }

        if event.key == .tab && event.modifiers.isEmpty {
            let textToInsert = current.text
            dismiss()
            editor.insertString(textToInsert)
            return true
        }

        if event.key == .right && event.modifiers == .alt {
            let word = nextWordPrefix(of: current.text)
            if !word.isEmpty {
                let remaining = String(current.text.dropFirst(word.count))
                dismiss()
                editor.insertString(word)
                if !remaining.isEmpty {
                    suggestion = GhostSuggestion(
                        documentID: current.documentID,
                        revision: editor.textRevision,
                        line: editor.cursorLine,
                        column: editor.cursorColumn,
                        text: remaining
                    )
                    lastRevision = editor.textRevision
                    lastLine = editor.cursorLine
                    lastColumn = editor.cursorColumn
                }
                return true
            }
        }

        if event.key == .escape {
            dismiss()
            return true
        }

        return false
    }

    /// Periodic tick called from `WorkspaceWindow` right after `inlayHints.update`.
    /// Composes ghost text cleanly with `baseLSPHints` so LSP inlay hints are never lost.
    func update(
        id: String?,
        fileName: String?,
        language: SourceLanguage,
        editor: CodeEditorWidget?,
        settings: EditorSettings,
        baseLSPHints: [Int: [EditorInlineHint]],
        renderer: TextRenderer
    ) {
        let aiEnabled = settings.ai.enabled && settings.ai.inlineCompletionEnabled
        guard aiEnabled, let id, let fileName, let editor, editor.isEditable else {
            if suggestion != nil || appliedFooterLine != nil {
                dismiss()
                if let editor {
                    applyMergedHints(to: editor, baseLSPHints: baseLSPHints, renderer: renderer)
                }
            }
            return
        }

        let switchedEditor = (activeEditor !== editor || activeDocumentID != id)
        if switchedEditor {
            cancelInFlight()
            clearVisuals()
            activeEditor = editor
            activeDocumentID = id
            lastRevision = editor.textRevision
            lastLine = editor.cursorLine
            lastColumn = editor.cursorColumn
            debounceUntil = .distantFuture
            forceTrigger = false
        } else {
            let edited = (lastRevision != editor.textRevision)
            let moved = (lastLine != editor.cursorLine || lastColumn != editor.cursorColumn)
            if edited || moved {
                cancelInFlight()
                if suggestion != nil || appliedFooterLine != nil {
                    suggestion = nil
                    clearVisuals()
                }
                lastRevision = editor.textRevision
                lastLine = editor.cursorLine
                lastColumn = editor.cursorColumn
                if edited && editor.selectedRange == nil {
                    let delay = Double(settings.ai.inlineCompletionDebounceMs) / 1000.0
                    debounceUntil = Date().addingTimeInterval(delay)
                } else {
                    debounceUntil = .distantFuture
                }
            }
        }

        // Compose LSP hints + active ghost hint on the editor.
        applyMergedHints(to: editor, baseLSPHints: baseLSPHints, renderer: renderer)

        // Check if we should fire a completion request.
        guard suggestion == nil,
              inFlightTask == nil,
              editor.selectedRange == nil,
              Date() >= debounceUntil else {
            return
        }

        let isForced = forceTrigger
        forceTrigger = false
        debounceUntil = .distantFuture

        // Avoid firing on completely empty lines unless manually triggered.
        let lineText = editor.lines.indices.contains(editor.cursorLine) ? editor.lines[editor.cursorLine] : ""
        if !isForced && lineText.trimmingCharacters(in: .whitespaces).isEmpty {
            return
        }

        let profile = settings.ai.activeCompletionProfile
        let env = envProvider()
        // Skip silently if DeepSeek cloud profile has no API key yet.
        if profile.baseURL.lowercased().contains("deepseek.com") && profile.resolvedAPIKey(env: env).isEmpty {
            return
        }

        // Snapshot a fast bounded window of lines around the cursor (O(window), never joins huge files).
        let (prefix, suffix) = extractWindow(lines: editor.lines, line: editor.cursorLine, column: editor.cursorColumn)
        let targetRev = editor.textRevision
        let targetLine = editor.cursorLine
        let targetCol = editor.cursorColumn
        let maxTokens = settings.ai.inlineCompletionMaxTokens

        requestGeneration &+= 1
        let gen = requestGeneration
        let wake = self.wake

        inFlightTask = Task.detached(priority: .utility) { [weak self] in
            do {
                let text = try await AIClient.shared.completeInline(
                    profile: profile,
                    fileName: fileName,
                    language: language.rawValue,
                    prefix: prefix,
                    suffix: suffix,
                    env: env,
                    maxTokens: maxTokens
                )
                try Task.checkCancellation()
                let cleaned = text.trimmingCharacters(in: .newlines).isEmpty ? "" : text
                await MainActor.run {
                    guard let self, self.requestGeneration == gen else { return }
                    self.inFlightTask = nil
                    guard !cleaned.isEmpty,
                          let currentEditor = self.activeEditor,
                          self.activeDocumentID == id,
                          currentEditor.textRevision == targetRev,
                          currentEditor.cursorLine == targetLine,
                          currentEditor.cursorColumn == targetCol,
                          currentEditor.selectedRange == nil else {
                        return
                    }
                    self.suggestion = GhostSuggestion(
                        documentID: id,
                        revision: targetRev,
                        line: targetLine,
                        column: targetCol,
                        text: cleaned
                    )
                }
                wake()
            } catch {
                await MainActor.run {
                    guard let self, self.requestGeneration == gen else { return }
                    self.inFlightTask = nil
                }
            }
        }
    }

    // MARK: - Private helpers

    private func cancelInFlight() {
        requestGeneration &+= 1
        inFlightTask?.cancel()
        inFlightTask = nil
    }

    private func clearVisuals() {
        if let editor = activeEditor, appliedFooterLine != nil {
            editor.setLineFooters([], make: nil)
            appliedFooterLine = nil
        }
        lastAppliedHintsKey = ""
    }

    private func applyMergedHints(
        to editor: CodeEditorWidget,
        baseLSPHints: [Int: [EditorInlineHint]],
        renderer: TextRenderer
    ) {
        let key: String
        if let s = suggestion {
            key = "\(s.revision):\(s.line):\(s.column):\(s.text.hashValue):\(baseLSPHints.count)"
        } else {
            key = "none:\(baseLSPHints.count)"
        }
        guard key != lastAppliedHintsKey else { return }
        lastAppliedHintsKey = key

        var merged = baseLSPHints
        if let s = suggestion, editor.lines.indices.contains(s.line) {
            let palette = ChillPalette.of(editor.theme)
            var ghostColor = palette.textMuted
            ghostColor.w = 0.78
            let first = s.firstLine
            let inlineText = first.isEmpty ? "↵ (Tab)" : first
            let ghostHint = EditorInlineHint(
                column: s.column,
                text: inlineText,
                color: ghostColor,
                backgroundColor: nil,
                paddingLeft: false,
                paddingRight: false
            )
            merged[s.line, default: []].append(ghostHint)

            let extras = s.extraLines
            if !extras.isEmpty {
                let mono = FontRegistry.shared.renderer(for: .mono) ?? renderer
                let fontSize = editor.fontSize
                let lineHeight = editor.lineHeight
                let indentX = editor.gutterWidth + 12
                appliedFooterLine = s.line
                editor.setLineFooters([s.line]) { _ in
                    AIGhostFooterWidget(
                        monoRenderer: mono,
                        lines: extras,
                        fontSize: fontSize,
                        lineHeight: lineHeight,
                        leadingInset: indentX
                    )
                }
            } else if appliedFooterLine != nil {
                editor.setLineFooters([], make: nil)
                appliedFooterLine = nil
            }
        } else if appliedFooterLine != nil {
            editor.setLineFooters([], make: nil)
            appliedFooterLine = nil
        }

        if editor.inlineHints != merged {
            editor.inlineHints = merged
        }
    }

    private func extractWindow(lines: [String], line: Int, column: Int) -> (prefix: String, suffix: String) {
        guard lines.indices.contains(line) else { return ("", "") }
        let startLine = max(0, line - 80)
        let endLine = min(lines.count - 1, line + 30)

        let currentLine = lines[line]
        let clampedCol = min(max(0, column), currentLine.count)
        let splitIdx = currentLine.index(currentLine.startIndex, offsetBy: clampedCol)
        let lineBefore = String(currentLine[..<splitIdx])
        let lineAfter = String(currentLine[splitIdx...])

        var prefixLines: [String] = []
        prefixLines.reserveCapacity(line - startLine + 1)
        if startLine < line {
            prefixLines.append(contentsOf: lines[startLine..<line])
        }
        prefixLines.append(lineBefore)

        var suffixLines: [String] = [lineAfter]
        suffixLines.reserveCapacity(endLine - line + 1)
        if line < endLine {
            suffixLines.append(contentsOf: lines[(line + 1)...endLine])
        }

        return (prefixLines.joined(separator: "\n"), suffixLines.joined(separator: "\n"))
    }

    private func nextWordPrefix(of text: String) -> String {
        var end = text.startIndex
        while end < text.endIndex && text[end].isWhitespace {
            end = text.index(after: end)
        }
        while end < text.endIndex && !text[end].isWhitespace {
            let ch = text[end]
            end = text.index(after: end)
            if !ch.isLetter && !ch.isNumber && ch != "_" { break }
        }
        return String(text[..<end])
    }
}

private final class AIGhostFooterWidget: Widget {
    private let bg = RectangleWidget()
    private let codeLabel: TextWidget
    private let hintLabel: TextWidget
    private let lineCount: Int
    private let lineHeight: CGFloat
    private let leadingInset: CGFloat

    init(monoRenderer: TextRenderer, lines: [String], fontSize: Float, lineHeight: CGFloat, leadingInset: CGFloat) {
        self.lineCount = min(lines.count, 8)
        self.lineHeight = max(16, lineHeight)
        self.leadingInset = leadingInset
        self.codeLabel = TextWidget(textRenderer: monoRenderer)
        self.hintLabel = TextWidget(textRenderer: monoRenderer)
        super.init()
        isHitTestVisible = false
        let clipped = lines.prefix(8).joined(separator: "\n") + (lines.count > 8 ? "\n…" : "")
        codeLabel.string = clipped
        codeLabel.fontSize = fontSize
        codeLabel.wrapsContent = false
        hintLabel.string = "Tab to accept · Esc to dismiss"
        hintLabel.fontSize = max(10, fontSize - 2)
        for w in [bg, codeLabel, hintLabel] as [Widget] {
            w.isHitTestVisible = false
            addChild(w)
        }
    }

    override func sizeThatFits(_ proposed: CGSize) -> CGSize {
        let h = CGFloat(lineCount) * lineHeight + 18
        return CGSize(width: proposed.width, height: h)
    }

    override func layoutSubviews() {
        let palette = ChillPalette.of(theme)
        var tint = palette.accent
        tint.w = 0.06
        bg.frame = CGRect(x: leadingInset - 6, y: 1, width: max(0, bounds.width - leadingInset), height: max(0, bounds.height - 2))
        bg.cornerRadius = 4
        bg.color = tint

        var ghostColor = palette.textMuted
        ghostColor.w = 0.78
        codeLabel.color = ghostColor
        codeLabel.frame = CGRect(x: leadingInset, y: 2, width: max(0, bounds.width - leadingInset - 12), height: CGFloat(lineCount) * lineHeight)
        codeLabel.layout()

        var hintColor = palette.accent
        hintColor.w = 0.75
        hintLabel.color = hintColor
        hintLabel.frame = CGRect(x: leadingInset, y: bounds.height - 15, width: 240, height: 14)
        hintLabel.layout()
    }
}
