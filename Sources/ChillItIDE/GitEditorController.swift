import AlloyApp
import ChillItCore
import Foundation
import Synchronization

/// Manages live Git gutter diff bars, overview ruler marks, hunk diff popup (Rollback/Stage/Nav),
/// delayed inline blame for the current line, and full-gutter Annotate mode.
@MainActor
final class GitEditorController {
    private final class LoadJob: Sendable {
        let cancelled = Atomic(false)
        let result = Mutex<(base: String?, blameKey: String?, blame: [Int: GitBlameLine]?)?>(nil)
    }

    private final class DiffJob: Sendable {
        let cancelled = Atomic(false)
        let result = Mutex<[GitHunkChange]?>(nil)
    }

    var onOpenCommitInLog: ((String) -> Void)?
    /// Fresh blame for the active file arrived (CodeLens authors depend on it).
    var onBlameChange: (() -> Void)?
    var onStageHunk: ((GitHunkChange, String, URL) -> Void)?
    var onShowHunkPopup: ((GitHunkChange, CGPoint) -> Void)?

    private let queue = DispatchQueue(label: "ChillItIDE.gitEditor", qos: .utility)
    private weak var activeEditor: CodeEditorWidget?
    private var activeURL: URL?
    private var activeRepoRoot: URL?
    private var activeRelativePath: String?
    private var baseText: String?
    private var blameByLine: [Int: GitBlameLine] = [:]
    private var cachedBlameURL: URL?
    /// HEAD plus the file's modification date: saving shifts lines, so blame must be recomputed.
    private var cachedBlameKey: String?
    private var needsReload = false
    private(set) var hunks: [GitHunkChange] = []
    private var changedLines: Set<Int> = []
    private var lastRevision: UInt64 = 0
    private var loadJob: LoadJob?
    private var diffJob: DiffJob?

    private var lastCursorLine: Int = -1
    private var blameDelayUntil = Date.distantPast
    private var lastBlameAppliedLine: Int?
    private var isAnnotateActive = false
    private var savedGutterWidth: CGFloat?

    var isAnnotating: Bool { isAnnotateActive }

    func invalidate() {
        loadJob?.cancelled.store(true, ordering: .relaxed)
        loadJob = nil
        diffJob?.cancelled.store(true, ordering: .relaxed)
        diffJob = nil
        baseText = nil
        needsReload = true
        lastBlameAppliedLine = nil
    }

    func toggleAnnotate() {
        isAnnotateActive.toggle()
        if isAnnotateActive && blameByLine.isEmpty {
            needsReload = true
        }
        applyAnnotateGutter()
    }

    /// The most recent change among `lines` of the active file and how many other authors
    /// touched them. Lines changed since the last commit win: they are newer than any commit.
    func lastChange(in lines: ClosedRange<Int>) -> (author: String?, date: Date, hash: String?, otherAuthors: Int)? {
        var latest: GitBlameLine?
        var authors = Set<String>()
        var uncommitted = false
        for line in lines {
            if changedLines.contains(line) {
                uncommitted = true
                continue
            }
            guard let info = blameByLine[line] else { continue }
            if info.isUncommitted {
                uncommitted = true
                continue
            }
            authors.insert(info.author)
            if latest.map({ info.date > $0.date }) ?? true { latest = info }
        }
        if uncommitted { return (nil, Date(), nil, authors.count) }
        guard let latest else { return nil }
        return (latest.author, latest.date, latest.hash, authors.count - 1)
    }

    func navigateChange(forward: Bool) {
        guard let editor = activeEditor,
              let target = GitInlineDiff.navigateHunk(from: editor.cursorLine, hunks: hunks, forward: forward) else {
            return
        }
        let line = min(max(0, target.anchorLine), max(0, editor.lines.count - 1))
        editor.select(from: CodePosition(line: line, column: 0), to: CodePosition(line: line, column: 0))
    }

    func rollback(_ hunk: GitHunkChange) {
        guard let editor = activeEditor else { return }
        let updated = GitInlineDiff.rollbackHunk(hunk, in: editor.lines)
        editor.replaceText(updated.joined(separator: "\n"))
    }

    func stage(_ hunk: GitHunkChange) {
        guard let root = activeRepoRoot, let rel = activeRelativePath else { return }
        onStageHunk?(hunk, rel, root)
    }

    func update(
        editor: CodeEditorWidget?,
        url: URL?,
        repoRoot: URL?,
        settings: EditorSettings,
        debugInlineActive: Bool,
        wake: @escaping @Sendable () -> Void
    ) {
        guard let editor, let url, let repoRoot,
              let relative = WorkspacePaths.relative(url, to: repoRoot) else {
            clearActiveEditor()
            return
        }

        let editorChanged = activeEditor !== editor || activeURL != url || activeRepoRoot != repoRoot
        let wantBlame = settings.showInlineGitBlame || isAnnotateActive
            || (settings.showUsageCounts && settings.showCodeAuthor)
        if editorChanged || needsReload {
            if editorChanged {
                clearActiveEditor()
                activeEditor = editor
                activeURL = url
                activeRepoRoot = repoRoot
                activeRelativePath = relative
                lastRevision = editor.textRevision
                lastCursorLine = editor.cursorLine
                blameDelayUntil = Date().addingTimeInterval(0.45)
            }
            needsReload = false

            let job = LoadJob()
            loadJob?.cancelled.store(true, ordering: .relaxed)
            loadJob = job
            let git = GitClient(root: repoRoot)
            let prevBlameURL = cachedBlameURL
            let prevBlameKey = cachedBlameKey
            queue.async {
                guard !job.cancelled.load(ordering: .relaxed) else { return }
                let headHash = git.headCommitHash()
                let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?
                    .contentModificationDate?.timeIntervalSince1970
                let blameKey = headHash.map { head in "\(head)|\(modified ?? 0)" }
                let base = (try? git.fileContent(at: "HEAD", path: relative))
                let blame: [Int: GitBlameLine]?
                if wantBlame && (prevBlameURL != url || prevBlameKey != blameKey || blameKey == nil) {
                    blame = (try? git.blame(path: relative)) ?? [:]
                } else {
                    blame = nil
                }
                guard !job.cancelled.load(ordering: .relaxed) else { return }
                job.result.withLock { $0 = (base, blameKey, blame) }
                wake()
            }
        }

        if let loaded = loadJob?.result.withLock({ $0 }) {
            loadJob = nil
            baseText = loaded.base
            if let freshBlame = loaded.blame {
                blameByLine = freshBlame
                cachedBlameURL = url
                cachedBlameKey = loaded.blameKey
                onBlameChange?()
            }
            scheduleDiff(editor: editor, delay: 0, wake: wake)
            applyAnnotateGutter()
            lastBlameAppliedLine = nil
        }

        if editor.textRevision != lastRevision {
            lastRevision = editor.textRevision
            scheduleDiff(editor: editor, delay: 0.25, wake: wake)
            lastBlameAppliedLine = nil
        }

        if let readyHunks = diffJob?.result.withLock({ $0 }) {
            diffJob = nil
            hunks = readyHunks
            applyGutterBars(to: editor, enabled: settings.showGitGutterMarkers)
            lastBlameAppliedLine = nil
        }

        if !settings.showGitGutterMarkers && !editor.gutterBars.isEmpty {
            editor.gutterBars = [:]
            editor.overviewMarks = []
        } else if settings.showGitGutterMarkers && !hunks.isEmpty && editor.gutterBars.isEmpty {
            applyGutterBars(to: editor, enabled: true)
        }

        // Inline blame on the current line (skip when debugger inline values are active or line is modified).
        updateInlineBlame(editor: editor, enabled: settings.showInlineGitBlame && !debugInlineActive)
    }

    private func clearActiveEditor() {
        loadJob?.cancelled.store(true, ordering: .relaxed)
        loadJob = nil
        diffJob?.cancelled.store(true, ordering: .relaxed)
        diffJob = nil
        if let prev = activeEditor {
            prev.gutterBars = [:]
            prev.overviewMarks = []
            prev.gutterAnnotations = [:]
            if let saved = savedGutterWidth {
                prev.gutterWidth = saved
                savedGutterWidth = nil
            }
            if lastBlameAppliedLine != nil {
                prev.trailingAnnotations = [:]
            }
        }
        activeEditor = nil
        activeURL = nil
        activeRepoRoot = nil
        activeRelativePath = nil
        baseText = nil
        blameByLine = [:]
        hunks = []
        changedLines = []
        lastBlameAppliedLine = nil
        isAnnotateActive = false
    }

    private func scheduleDiff(editor: CodeEditorWidget, delay: TimeInterval, wake: @escaping @Sendable () -> Void) {
        diffJob?.cancelled.store(true, ordering: .relaxed)
        diffJob = nil
        guard let base = baseText else {
            hunks = []
            changedLines = []
            editor.gutterBars = [:]
            editor.overviewMarks = []
            return
        }
        // Copying the array is O(1); joining the whole file happens off the main thread.
        let lines = editor.lines
        let job = DiffJob()
        diffJob = job
        queue.asyncAfter(deadline: .now() + delay) {
            guard !job.cancelled.load(ordering: .relaxed) else { return }
            let current = lines.joined(separator: "\n") + "\n"
            let computed = GitInlineDiff.computeHunks(baseText: base, currentText: current)
            guard !job.cancelled.load(ordering: .relaxed) else { return }
            job.result.withLock { $0 = computed }
            wake()
        }
    }

    private func applyGutterBars(to editor: CodeEditorWidget, enabled: Bool) {
        guard enabled else {
            editor.gutterBars = [:]
            editor.overviewMarks = []
            return
        }
        let palette = ChillPalette.of(editor.theme)
        var bars: [Int: EditorGutterBar] = [:]
        var marks: [EditorOverviewMark] = []
        var modified: Set<Int> = []

        for hunk in hunks {
            let color: SIMD4<Float> = switch hunk.kind {
            case .added: palette.success
            case .modified: palette.info
            case .deleted: palette.danger
            }
            if hunk.kind == .deleted {
                let line = min(max(0, hunk.anchorLine), max(0, editor.lines.count - 1))
                bars[line] = EditorGutterBar(color: color, isDeletionMarker: true, tag: "\(hunk.id)")
                marks.append(EditorOverviewMark(line: line, color: color))
                modified.insert(line)
            } else {
                for line in hunk.newLineRange where editor.lines.indices.contains(line) {
                    bars[line] = EditorGutterBar(color: color, isDeletionMarker: false, tag: "\(hunk.id)")
                    marks.append(EditorOverviewMark(line: line, color: color))
                    modified.insert(line)
                }
            }
        }
        if changedLines != modified {
            changedLines = modified
            // CodeLens authors read the changed lines too.
            onBlameChange?()
        }
        editor.gutterBars = bars
        editor.overviewMarks = marks
        editor.onGutterBarClick = { [weak self] _, tag, rootPoint in
            guard let self, let id = Int(tag),
                  let hunk = self.hunks.first(where: { $0.id == id }) else { return }
            self.onShowHunkPopup?(hunk, rootPoint)
        }
    }

    private func updateInlineBlame(editor: CodeEditorWidget, enabled: Bool) {
        guard enabled else {
            if lastBlameAppliedLine != nil {
                editor.trailingAnnotations = [:]
                lastBlameAppliedLine = nil
            }
            return
        }
        let line = editor.cursorLine
        if line != lastCursorLine {
            lastCursorLine = line
            blameDelayUntil = Date().addingTimeInterval(0.45)
            Widget.requestAnimationTick(at: blameDelayUntil)
            if lastBlameAppliedLine != nil {
                editor.trailingAnnotations = [:]
                lastBlameAppliedLine = nil
            }
            return
        }
        guard lastBlameAppliedLine != line else { return }
        guard Date() >= blameDelayUntil else { return Widget.requestAnimationTick(at: blameDelayUntil) }
        lastBlameAppliedLine = line

        guard !changedLines.contains(line),
              let info = blameByLine[line],
              !info.isUncommitted else {
            editor.trailingAnnotations = [:]
            return
        }

        let palette = ChillPalette.of(editor.theme)
        let rel = GitBlameLine.relativeDate(from: info.date)
        let subject = info.summary.count > 55 ? String(info.summary.prefix(54)) + "…" : info.summary
        let text = "\(info.author), \(rel) · \(subject)"
        editor.trailingAnnotations = [
            line: EditorTrailingAnnotation(text, color: palette.textMuted, spacing: 28, tag: "blame:\(info.hash)")
        ]
        editor.onTrailingAnnotationClick = { [weak self] _, tag in
            if tag.hasPrefix("blame:") {
                let hash = String(tag.dropFirst("blame:".count))
                self?.onOpenCommitInLog?(hash)
            }
        }
    }

    private func applyAnnotateGutter() {
        guard let editor = activeEditor else { return }
        if !isAnnotateActive {
            editor.gutterAnnotations = [:]
            if let saved = savedGutterWidth {
                editor.gutterWidth = saved
                savedGutterWidth = nil
            }
            return
        }
        if savedGutterWidth == nil {
            savedGutterWidth = editor.gutterWidth
        }
        editor.gutterWidth = max(savedGutterWidth ?? 46, 168)
        var map: [Int: String] = [:]
        let now = Date()
        for (line, info) in blameByLine {
            if info.isUncommitted {
                map[line] = L("Uncommitted")
            } else {
                let shortAuthor = info.author.count > 12 ? String(info.author.prefix(11)) + "…" : info.author
                let rel = GitBlameLine.relativeDate(from: info.date, to: now)
                    .replacingOccurrences(of: " ago", with: "")
                map[line] = "\(shortAuthor) · \(rel)"
            }
        }
        editor.gutterAnnotations = map
    }
}

/// Popup card shown when clicking a Git gutter change marker: displays the hunk diff
/// with Rollback, Stage Hunk, Prev/Next change, and Close actions.
final class GitHunkPopup: Widget {
    var onRollback: () -> Void = {}
    var onStage: () -> Void = {}
    var onPrev: () -> Void = {}
    var onNext: () -> Void = {}
    var onDismiss: () -> Void = {}

    private let border = RectangleWidget()
    private let card = RectangleWidget()
    private let divider = Surface(.divider)
    private let titleLabel: Label
    private let rollbackBtn: PrimaryButton
    private let stageBtn: PrimaryButton
    private let prevBtn: IconButton
    private let nextBtn: IconButton
    private let closeBtn: IconButton
    private let diffEditor: CodeEditorWidget
    private let anchor: CGPoint

    init(renderer: TextRenderer, hunk: GitHunkChange, anchor: CGPoint) {
        self.anchor = anchor
        let kindTitle: String = switch hunk.kind {
        case .added: L("Added lines")
        case .modified: L("Modified lines")
        case .deleted: L("Deleted lines")
        }
        self.titleLabel = Label(renderer, kindTitle, size: 12, role: .primary)
        self.rollbackBtn = PrimaryButton(renderer, title: L("Rollback"), style: .secondary) {}
        self.stageBtn = PrimaryButton(renderer, title: L("Stage Hunk")) {}
        self.prevBtn = IconButton(.arrowUp, side: 24, iconSize: 12, accessibility: L("Previous Change")) {}
        self.nextBtn = IconButton(.arrowDown, side: 24, iconSize: 12, accessibility: L("Next Change")) {}
        self.closeBtn = IconButton(.close, side: 24, iconSize: 12, accessibility: L("Close")) {}

        let mono = FontRegistry.shared.renderer(for: .mono) ?? renderer
        var previewLines: [String] = []
        for l in hunk.oldLines { previewLines.append("- " + l) }
        for l in hunk.newLines { previewLines.append("+ " + l) }
        self.diffEditor = CodeEditorWidget(textRenderer: mono, text: previewLines.joined(separator: "\n"))
        super.init()

        diffEditor.isEditable = false
        diffEditor.showsLineNumbers = false
        diffEditor.showIndentGuides = false
        diffEditor.rightMarginColumn = nil
        diffEditor.fontSize = 12
        diffEditor.lineHeight = 19
        diffEditor.backgroundCornerRadius = 0
        diffEditor.highlighter = DiffHighlighter.make()

        for w in [border, card, divider, titleLabel, rollbackBtn, stageBtn, prevBtn, nextBtn, closeBtn, diffEditor] as [Widget] {
            addChild(w)
        }
        border.isHitTestVisible = false
        card.isHitTestVisible = false
        titleLabel.isHitTestVisible = false

        rollbackBtn.onPress = { [weak self] in self?.onRollback() }
        stageBtn.onPress = { [weak self] in self?.onStage() }
        prevBtn.onPress = { [weak self] in self?.onPrev() }
        nextBtn.onPress = { [weak self] in self?.onNext() }
        closeBtn.onPress = { [weak self] in self?.onDismiss() }
    }

    override func touchBegan(at localPoint: CGPoint) -> Bool {
        if !card.frame.contains(localPoint) {
            onDismiss()
        }
        return true
    }

    override func layoutSubviews() {
        let palette = ChillPalette.of(theme)
        let width: CGFloat = min(560, max(360, bounds.width - 60))
        let lineCount = max(1, min(14, diffEditor.lines.count))
        let height: CGFloat = 40 + CGFloat(lineCount) * 19 + 12
        var x = anchor.x + 12
        var y = anchor.y + 8
        if x + width > bounds.width - 12 { x = max(12, bounds.width - width - 12) }
        if y + height > bounds.height - 12 { y = max(12, anchor.y - height - 8) }
        let rect = CGRect(x: x.rounded(), y: y.rounded(), width: width, height: height)

        border.frame = rect.insetBy(dx: -1, dy: -1)
        border.cornerRadius = 9
        border.color = palette.border
        card.frame = rect
        card.cornerRadius = 8
        card.color = palette.overlay

        titleLabel.frame = CGRect(x: rect.minX + 12, y: rect.minY + 10, width: 120, height: 18)
        titleLabel.layout()

        var rx = rect.maxX - 8
        for btn in [closeBtn, nextBtn, prevBtn] {
            rx -= 26
            btn.frame = CGRect(x: rx, y: rect.minY + 7, width: 24, height: 24)
            btn.layout()
        }
        let stageW = stageBtn.sizeThatFits(CGSize(width: 110, height: 24)).width
        rx -= stageW + 6
        stageBtn.frame = CGRect(x: rx, y: rect.minY + 7, width: stageW, height: 24)
        stageBtn.layout()

        let rollW = rollbackBtn.sizeThatFits(CGSize(width: 90, height: 24)).width
        rx -= rollW + 6
        rollbackBtn.frame = CGRect(x: rx, y: rect.minY + 7, width: rollW, height: 24)
        rollbackBtn.layout()

        divider.frame = CGRect(x: rect.minX, y: rect.minY + 38, width: rect.width, height: 1)
        diffEditor.frame = CGRect(x: rect.minX + 4, y: rect.minY + 42, width: rect.width - 8, height: max(20, rect.height - 46))
        diffEditor.layout()
    }
}
