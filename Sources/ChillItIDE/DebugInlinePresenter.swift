import AlloyApp
import ChillItCore
import Foundation

/// Displays paused debugger variable values as trailing annotations on visible lines
/// of the active stack frame's editor.
@MainActor
final class DebugInlinePresenter {
    private struct CacheKey: Equatable {
        let editorID: ObjectIdentifier
        let revision: UInt64
        let range: Range<Int>
        let variablesVersion: UInt64
        let isDark: Bool
    }

    private var activeSourceKey: String?
    private var activeFrameIdentity: String?
    private var variables: [DebugVariable] = []
    private var variablesVersion: UInt64 = 0
    private var previousValues: [String: String] = [:]
    private var currentValues: [String: String] = [:]
    private var annotatedEditors: [ObjectIdentifier: WeakEditor] = [:]
    private var lastApplied: CacheKey?

    private struct WeakEditor {
        weak var value: CodeEditorWidget?
    }

    var onClickVariable: ((_ name: String, _ line: Int, _ editor: CodeEditorWidget) -> Void)?

    var isActive: Bool { activeSourceKey != nil && !variables.isEmpty }

    func selectFrame(sourceKey: String, frameName: String) {
        let identity = "\(sourceKey)#\(frameName)"
        if activeFrameIdentity != identity {
            previousValues = [:]
            currentValues = [:]
            activeFrameIdentity = identity
        }
        activeSourceKey = sourceKey
        lastApplied = nil
    }

    func receiveVariables(_ items: [DebugVariable]) {
        if !currentValues.isEmpty {
            previousValues = currentValues
        }
        currentValues = DebugInlineValues.snapshotValues(from: items)
        variables = items
        variablesVersion &+= 1
        lastApplied = nil
    }

    func clear(preserveHistory: Bool = false) {
        variables = []
        activeSourceKey = nil
        lastApplied = nil
        if !preserveHistory {
            activeFrameIdentity = nil
            previousValues = [:]
            currentValues = [:]
        }
        for entry in annotatedEditors.values {
            entry.value?.trailingAnnotations = [:]
        }
        annotatedEditors.removeAll()
    }

    func apply(
        to editor: CodeEditorWidget?,
        sourceKey: String?,
        language: SourceLanguage,
        enabled: Bool
    ) {
        guard let editor, let sourceKey, enabled, activeSourceKey == sourceKey, !variables.isEmpty else {
            if let editor {
                let id = ObjectIdentifier(editor)
                if annotatedEditors.removeValue(forKey: id) != nil {
                    editor.trailingAnnotations = [:]
                    lastApplied = nil
                }
            }
            return
        }

        let top = max(0, Int(editor.topVisibleSourceLine))
        let visibleCount = max(20, Int(editor.bounds.height / max(1, editor.lineHeight)) + 8)
        let range = max(0, top - 4)..<min(editor.lines.count, top + visibleCount)
        let isDark = editor.theme.cardBackground == ChillPalette.dark.island
        let key = CacheKey(
            editorID: ObjectIdentifier(editor),
            revision: editor.textRevision,
            range: range,
            variablesVersion: variablesVersion,
            isDark: isDark
        )
        guard lastApplied != key else { return }
        lastApplied = key

        let entriesByLine = DebugInlineValues.annotations(
            forLines: editor.lines,
            lineRange: range,
            language: language,
            variables: variables,
            previousValues: previousValues
        )

        let palette = ChillPalette.of(editor.theme)
        let muted = palette.textMuted
        let accent = palette.accent

        var annotations: [Int: EditorTrailingAnnotation] = [:]
        annotations.reserveCapacity(entriesByLine.count)
        for (line, entries) in entriesByLine {
            var spans: [TextSpan] = []
            for (index, entry) in entries.enumerated() {
                if index > 0 {
                    spans.append(TextSpan("   ", color: muted))
                }
                let color = entry.changed ? accent : muted
                spans.append(TextSpan("\(entry.name) = \(entry.value)", color: color))
            }
            let tag = entries.first.map { "debug:\($0.name)" }
            annotations[line] = EditorTrailingAnnotation(spans: spans, tag: tag)
        }

        annotatedEditors[key.editorID] = WeakEditor(value: editor)
        editor.trailingAnnotations = annotations
        editor.onTrailingAnnotationClick = { [weak self, weak editor] line, tag in
            guard let self, let editor, tag.hasPrefix("debug:") else { return }
            let name = String(tag.dropFirst("debug:".count))
            self.onClickVariable?(name, line, editor)
        }
    }
}
