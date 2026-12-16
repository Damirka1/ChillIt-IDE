import AlloyApp
import ChillItCore
import Foundation
import Synchronization

/// Populates clickable ▶ / ✓ / ✗ icons in the editor gutter for test functions and suites,
/// renders inline failure summaries below failed tests, and provides assertion failure markers.
@MainActor
final class TestGutterController {
    private struct CacheKey: Equatable {
        let editorID: ObjectIdentifier
        let revision: UInt64
        let resultsVersion: UInt64
        let isDark: Bool
    }

    /// Test detection scans the whole file, so it runs off the main thread once typing pauses.
    private final class DetectJob: Sendable {
        let cancelled = Atomic(false)
        let result = Mutex<[DetectedTestSymbol]?>(nil)
    }

    private static let debounce: TimeInterval = 0.3
    private let queue = DispatchQueue(label: "ChillItIDE.testGutter", qos: .utility)
    private var detectJob: DetectJob?
    private var detected: [DetectedTestSymbol] = []
    private var detectedRevision: (editor: ObjectIdentifier, revision: UInt64)?

    var onRunTest: ((DetectedTestSymbol) -> Void)?
    var onDebugTest: ((DetectedTestSymbol) -> Void)?
    var onShowMenu: ((DetectedTestSymbol, CGPoint) -> Void)?

    private weak var activeEditor: CodeEditorWidget?
    private var symbolsByLine: [Int: DetectedTestSymbol] = [:]
    private var results: [TestCaseResult] = []
    private var resultsVersion: UInt64 = 0
    private var lastApplied: CacheKey?
    private(set) var assertionMarkers: [EditorMarker] = []

    func updateResults(_ results: [TestCaseResult]) {
        self.results = results
        resultsVersion &+= 1
        lastApplied = nil
    }

    func reset() {
        detectJob?.cancelled.store(true, ordering: .relaxed)
        detectJob = nil
        detected = []
        detectedRevision = nil
        activeEditor?.gutterIcons = [:]
        activeEditor?.setLineFooters([])
        activeEditor = nil
        symbolsByLine = [:]
        assertionMarkers = []
        lastApplied = nil
    }

    func update(
        editor: CodeEditorWidget?,
        fileName: String?,
        language: SourceLanguage,
        enabled: Bool,
        renderer: TextRenderer,
        wake: @escaping @Sendable () -> Void
    ) {
        guard enabled, let editor, let fileName else {
            if activeEditor != nil { reset() }
            return
        }

        let editorID = ObjectIdentifier(editor)
        if let finished = detectJob?.result.withLock({ $0 }) {
            detectJob = nil
            detected = finished
        }
        let current = (editor: editorID, revision: editor.textRevision)
        if detectedRevision.map({ $0.editor != current.editor || $0.revision != current.revision }) ?? true {
            let switched = detectedRevision?.editor != editorID
            detectedRevision = current
            if switched { detected = [] }
            detectJob?.cancelled.store(true, ordering: .relaxed)
            let job = DetectJob()
            detectJob = job
            let lines = editor.lines
            queue.asyncAfter(deadline: .now() + (switched ? 0 : Self.debounce)) {
                guard !job.cancelled.load(ordering: .relaxed) else { return }
                let found = TestGutterDetector.detect(lines: lines, language: language, fileName: fileName)
                guard !job.cancelled.load(ordering: .relaxed) else { return }
                job.result.withLock { $0 = found }
                wake()
            }
        }
        // Icons follow the latest finished detection; the scan itself is not repeated here.
        let detectionVersion = detectJob == nil ? editor.textRevision : 0

        let isDark = editor.theme.cardBackground == ChillPalette.dark.island
        let key = CacheKey(
            editorID: ObjectIdentifier(editor),
            revision: detectionVersion,
            resultsVersion: resultsVersion,
            isDark: isDark
        )
        guard lastApplied != key else { return }
        lastApplied = key

        if activeEditor !== editor {
            activeEditor?.gutterIcons = [:]
            activeEditor?.setLineFooters([])
            activeEditor = editor
        }

        symbolsByLine = Dictionary(uniqueKeysWithValues: detected.map { ($0.line, $0) })

        let palette = ChillPalette.of(editor.theme)
        var icons: [Int: EditorGutterIcon] = [:]
        var failuresByLine: [Int: String] = [:]
        var markers: [EditorMarker] = []

        for sym in detected {
            let status = TestGutterDetector.status(for: sym, in: results)
            let (iconSymbol, color): (IconSymbol, SIMD4<Float>) = switch status {
            case .passed: (.check, palette.success)
            case .failed: (.error, palette.danger)
            case .skipped: (.minus, palette.warning)
            case .notRun, nil: (.play, palette.success)
            }
            icons[sym.line] = EditorGutterIcon(symbol: iconSymbol, color: color, tag: sym.filter)

            if status == .failed, !sym.isSuite {
                let failed = TestGutterDetector.matchingResults(for: sym, in: results)
                    .first { $0.status == .failed }
                if let failed {
                    let summary = TestGutterDetector.failureSummary(from: failed.output)
                    failuresByLine[sym.line] = summary
                    let assertLine = TestGutterDetector.extractFailureLine(from: failed.output, fileName: fileName)
                        ?? failed.location.map { max(0, $0.line - 1) }
                        ?? sym.line
                    if editor.lines.indices.contains(assertLine) {
                        let lineLen = max(1, editor.lines[assertLine].count)
                        markers.append(EditorMarker(
                            line: assertLine,
                            startColumn: 0,
                            endColumn: lineLen,
                            severity: .error,
                            message: L("Test failed: \(summary)")
                        ))
                    }
                }
            }
        }

        assertionMarkers = markers
        editor.gutterIcons = icons
        editor.onGutterIconClick = { [weak self] line, _, isAlternate, rootPoint in
            guard let self, let sym = self.symbolsByLine[line] else { return }
            if isAlternate {
                self.onShowMenu?(sym, rootPoint)
            } else {
                self.onRunTest?(sym)
            }
        }

        if failuresByLine.isEmpty {
            editor.setLineFooters([])
        } else {
            editor.setLineFooters(Set(failuresByLine.keys)) { [weak editor] line in
                guard let editor, let message = failuresByLine[line] else { return Widget() }
                return TestFailureFooterRow(
                    renderer: renderer,
                    inset: editor.gutterWidth + 10,
                    message: message
                )
            }
        }
    }
}

private final class TestFailureFooterRow: Widget {
    private let bg = RectangleWidget()
    private let icon = IconWidget(.error, size: 11)
    private let label: TextWidget
    private let inset: CGFloat

    init(renderer: TextRenderer, inset: CGFloat, message: String) {
        self.inset = inset
        self.label = TextWidget(textRenderer: renderer)
        super.init()
        bg.isHitTestVisible = false
        icon.isHitTestVisible = false
        label.isHitTestVisible = false
        label.fontSize = 11
        label.string = message
        addChild(bg)
        addChild(icon)
        addChild(label)
    }

    override func layoutSubviews() {
        let palette = ChillPalette.of(theme)
        var tint = palette.danger
        tint.w = 0.12
        bg.frame = CGRect(x: inset, y: 1, width: max(0, bounds.width - inset - 16), height: max(0, bounds.height - 2))
        bg.cornerRadius = 4
        bg.color = tint
        icon.color = palette.danger
        icon.frame = CGRect(x: inset + 6, y: ((bounds.height - 11) / 2).rounded(), width: 11, height: 11)
        icon.layout()
        label.color = palette.danger
        let size = label.layoutSize(CGSize(width: max(0, bounds.width - inset - 28), height: bounds.height))
        label.frame = CGRect(x: inset + 22, y: (bounds.height - size.height) / 2, width: size.width, height: size.height)
        label.layout()
    }
}
