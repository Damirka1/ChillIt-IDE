import AlloyApp
import ChillItCore
import Foundation

/// Color tokens for the Git diff viewer, tuned for both light and dark themes.
private struct DiffColors {
    let addedBg: SIMD4<Float>
    let addedGutterBg: SIMD4<Float>
    let addedInlineBg: SIMD4<Float>
    let addedAccent: SIMD4<Float>

    let removedBg: SIMD4<Float>
    let removedGutterBg: SIMD4<Float>
    let removedInlineBg: SIMD4<Float>
    let removedAccent: SIMD4<Float>

    let emptySlotBg: SIMD4<Float>
    let hunkBg: SIMD4<Float>
    let hunkBorder: SIMD4<Float>
    let gutterBg: SIMD4<Float>

    static func of(_ theme: WidgetTheme) -> DiffColors {
        let palette = ChillPalette.of(theme)
        let isDark = palette.island == ChillPalette.dark.island
        if isDark {
            return DiffColors(
                addedBg: SIMD4(0.14, 0.30, 0.19, 0.55),
                addedGutterBg: SIMD4(0.16, 0.36, 0.22, 0.72),
                addedInlineBg: SIMD4(0.20, 0.52, 0.30, 0.65),
                addedAccent: palette.success,
                removedBg: SIMD4(0.36, 0.14, 0.16, 0.55),
                removedGutterBg: SIMD4(0.44, 0.16, 0.19, 0.72),
                removedInlineBg: SIMD4(0.62, 0.22, 0.26, 0.62),
                removedAccent: palette.danger,
                emptySlotBg: SIMD4(0.095, 0.10, 0.115, 1),
                hunkBg: SIMD4(0.15, 0.19, 0.26, 1),
                hunkBorder: palette.border,
                gutterBg: palette.islandAlt
            )
        }
        return DiffColors(
            addedBg: SIMD4(0.89, 0.97, 0.91, 1),
            addedGutterBg: SIMD4(0.80, 0.94, 0.84, 1),
            addedInlineBg: SIMD4(0.64, 0.90, 0.72, 1),
            addedAccent: palette.success,
            removedBg: SIMD4(0.99, 0.91, 0.92, 1),
            removedGutterBg: SIMD4(0.98, 0.83, 0.85, 1),
            removedInlineBg: SIMD4(0.96, 0.70, 0.74, 1),
            removedAccent: palette.danger,
            emptySlotBg: SIMD4(0.955, 0.96, 0.97, 1),
            hunkBg: SIMD4(0.93, 0.96, 1.0, 1),
            hunkBorder: SIMD4(0.83, 0.88, 0.96, 1),
            gutterBg: palette.islandAlt
        )
    }
}

/// Visual Git diff page with Side-by-Side and Unified modes, real line numbers,
/// syntax highlighting, inline change highlights, hunk navigation, and Open File action.
final class DiffViewerWidget: Widget {
    enum Mode: Int {
        case split = 0
        case unified = 1
    }

    /// What the two sides are.
    enum Comparison {
        case workingTree, preview, history, chat, pullRequest, testRun, copy

        var titles: (before: String, after: String) {
            switch self {
            case .workingTree: (L("HEAD (Before)"), L("Working Tree (After)"))
            case .preview: (L("Now"), L("After the change"))
            case .history: (L("This version"), L("Current file"))
            case .chat: (L("Before the chat"), L("After the chat"))
            case .pullRequest: (L("Before the pull request"), L("After the pull request"))
            case .testRun: (L("When the test passed"), L("When it failed"))
            case .copy: (L("In the project"), L("In the agent's copy"))
            }
        }
    }

    var onOpenFile: (Int?) -> Void = { _ in }
    var onRefresh: () -> Void = {}

    let path: String
    private let comparison: Comparison
    private let fileName: String
    private let folderPath: String
    private let language: SourceLanguage
    private let renderer: TextRenderer
    private let monoRenderer: TextRenderer
    private let boldRenderer: TextRenderer

    private var parsed = ParsedDiff.parse("")
    private var mode: Mode
    private let isCompact: Bool
    private var unifiedRows: [ParsedDiff.UnifiedRow] = []
    private var splitRows: [ParsedDiff.SplitRow] = []
    private var hunkRowIndices: [Int] = []
    private var currentHunkIndex: Int = 0
    private var codeFontSize: Float = 12.5
    private var cellWidth: CGFloat = 7.5
    private var rowHeight: CGFloat = 22
    private var maxLineColumns: Int = 0
    private var horizontalOffset: CGFloat = 0

    // Header chrome
    private let headerBg = RectangleWidget()
    private let headerDivider = Surface(.divider)
    private let fileIcon: AssetIcon
    private let fileTitle: TextWidget
    private let folderLabel: Label
    private let statusBadge: DiffStatPill
    private let addedPill: DiffStatPill
    private let removedPill: DiffStatPill
    private let hunkCounter: Label
    private let prevChangeButton: IconButton
    private let nextChangeButton: IconButton
    private let modeControl: DiffModeToggle
    private let openFileButton: DiffToolbarButton
    private let refreshButton: IconButton

    // Column headers (Split mode)
    private let columnHeaderBg = RectangleWidget()
    private let columnHeaderDivider = Surface(.divider)
    private let columnCenterDivider = RectangleWidget()
    private let leftDot = RectangleWidget()
    private let leftHeaderLabel: Label
    private let rightDot = RectangleWidget()
    private let rightHeaderLabel: Label

    // Content list, scrollbars & empty/binary state
    private let list: DiffVirtualList
    private let verticalScrollBar = DiffScrollBar(axis: .vertical)
    private let horizontalScrollBar = DiffScrollBar(axis: .horizontal)
    private let emptyIcon: AssetIcon
    private let emptyTitle: TextWidget
    private let emptySubtitle: Label

    /// `isCompact` is for a narrow column: one side below the other and no choice of it.
    init(renderer: TextRenderer, path: String, rawDiff: String, comparison: Comparison = .workingTree, isCompact: Bool = false) {
        self.isCompact = isCompact
        mode = isCompact ? .unified : .split
        self.renderer = renderer
        self.comparison = comparison
        self.monoRenderer = FontRegistry.shared.renderer(for: .mono) ?? renderer
        self.boldRenderer = FontRegistry.shared.renderer(for: .custom("semibold")) ?? renderer
        self.path = path
        let parts = path.split(separator: "/")
        self.fileName = parts.last.map(String.init) ?? path
        self.folderPath = parts.dropLast().joined(separator: "/")
        self.language = SourceLanguage(fileName: self.fileName)

        self.fileIcon = AssetIcon(.file(self.fileName), size: 16, fallbackSymbol: .file)
        self.fileTitle = TextWidget(textRenderer: self.boldRenderer)
        self.fileTitle.string = self.fileName
        self.fileTitle.fontSize = 13
        self.folderLabel = Label(renderer, self.folderPath, size: 12, role: .muted)
        self.statusBadge = DiffStatPill(renderer: self.boldRenderer)
        self.addedPill = DiffStatPill(renderer: self.boldRenderer)
        self.removedPill = DiffStatPill(renderer: self.boldRenderer)

        self.hunkCounter = Label(renderer, "", size: 11, role: .secondary)
        self.prevChangeButton = IconButton(.arrowUp, glyph: "arrow-up", side: 24, iconSize: 13, accessibility: L("Previous Change")) {}
        self.nextChangeButton = IconButton(.arrowDown, glyph: "arrow-down", side: 24, iconSize: 13, accessibility: L("Next Change")) {}
        self.modeControl = DiffModeToggle(renderer: renderer)
        self.openFileButton = DiffToolbarButton(renderer: renderer, title: L("Open File")) {}
        self.refreshButton = IconButton(.refresh, side: 24, iconSize: 14, accessibility: L("Refresh Diff")) {}

        self.leftHeaderLabel = Label(renderer, comparison.titles.before, size: 11, role: .secondary)
        self.rightHeaderLabel = Label(renderer, comparison.titles.after, size: 11, role: .secondary)

        self.list = DiffVirtualList(itemCount: 0, rowHeight: 22, rowSpacing: 0) { _ in Widget() }
        self.list.showsVerticalIndicator = false
        self.list.showsHorizontalIndicator = false
        self.emptyIcon = AssetIcon(.status("inspection-ok"), size: 28, fallbackSymbol: .check)
        self.emptyTitle = TextWidget(textRenderer: self.boldRenderer)
        self.emptyTitle.fontSize = 15
        self.emptySubtitle = Label(renderer, "", size: 13, role: .secondary)

        super.init()
        clipsToBounds = true
        measureMetrics()

        for w in [headerBg, headerDivider, fileIcon, fileTitle, folderLabel,
                  statusBadge, addedPill, removedPill, hunkCounter,
                  columnHeaderBg, columnHeaderDivider, columnCenterDivider,
                  leftDot, leftHeaderLabel, rightDot, rightHeaderLabel,
                  emptyIcon, emptyTitle, emptySubtitle] as [Widget] {
            w.isHitTestVisible = false
        }
        for w in [list, verticalScrollBar, horizontalScrollBar, emptyIcon, emptyTitle, emptySubtitle,
                  columnHeaderBg, columnHeaderDivider, columnCenterDivider,
                  leftDot, leftHeaderLabel, rightDot, rightHeaderLabel,
                  headerBg, headerDivider, fileIcon, fileTitle, folderLabel,
                  statusBadge, addedPill, removedPill, hunkCounter,
                  prevChangeButton, nextChangeButton, modeControl, openFileButton, refreshButton] as [Widget] {
            addChild(w)
        }

        prevChangeButton.onPress = { [weak self] in self?.stepHunk(-1) }
        nextChangeButton.onPress = { [weak self] in self?.stepHunk(1) }
        modeControl.onChange = { [weak self] newMode in
            guard let self, self.mode != newMode else { return }
            self.mode = newMode
            self.rebuildRows()
        }
        openFileButton.onPress = { [weak self] in
            guard let self else { return }
            let targetLine = self.currentTargetLine()
            self.onOpenFile(targetLine)
        }
        refreshButton.onPress = { [weak self] in self?.onRefresh() }

        list.onScroll = { [weak self] delta in
            self?.scroll(by: delta) ?? false
        }

        verticalScrollBar.onScrollToFraction = { [weak self] fraction in
            guard let self else { return }
            let maxY = self.maxVerticalOffset
            guard maxY > 0.5 else { return }
            self.list.contentOffset = CGPoint(x: 0, y: max(0, min(maxY, fraction * maxY)))
            self.list.setNeedsLayout()
            self.updateScrollBars()
        }
        horizontalScrollBar.onScrollToFraction = { [weak self] fraction in
            guard let self else { return }
            let maxX = self.maxHorizontalOffset
            guard maxX > 0.5 else { return }
            self.setHorizontalOffset(fraction * maxX)
        }

        update(rawDiff: rawDiff)
    }

    func apply(settings: EditorSettings) {
        codeFontSize = Float(max(10, min(20, settings.fontSize)))
        measureMetrics()
        rebuildRows()
    }

    func update(rawDiff: String) {
        parsed = ParsedDiff.parse(rawDiff)
        currentHunkIndex = 0
        updateHeaderStats()
        rebuildRows()
    }

    private func measureMetrics() {
        let sample = TextWidget(textRenderer: monoRenderer)
        sample.string = "MMMMMMMMMM"
        sample.fontSize = codeFontSize
        let size = sample.layoutSize(CGSize(width: 400, height: 40))
        cellWidth = max(6, size.width / 10)
        rowHeight = max(20, (CGFloat(codeFontSize) * 1.65).rounded())
        list.rowHeight = rowHeight
    }

    private func updateHeaderStats() {
        if parsed.isNewFile {
            statusBadge.configure(text: L("New"), kind: .added)
        } else if parsed.isDeletedFile {
            statusBadge.configure(text: L("Deleted"), kind: .removed)
        } else if parsed.isBinary {
            statusBadge.configure(text: L("Binary"), kind: .neutral)
        } else {
            statusBadge.configure(text: "", kind: .neutral)
        }

        addedPill.configure(text: parsed.addedCount > 0 ? "+\(parsed.addedCount)" : "", kind: .added)
        removedPill.configure(text: parsed.removedCount > 0 ? "-\(parsed.removedCount)" : "", kind: .removed)

        leftHeaderLabel.string = parsed.isNewFile ? L("No previous version") : comparison.titles.before
        rightHeaderLabel.string = parsed.isDeletedFile ? L("Deleted") : comparison.titles.after

        let hasHunks = !parsed.hunks.isEmpty
        prevChangeButton.isEnabled = hasHunks
        nextChangeButton.isEnabled = hasHunks
        updateHunkCounter()

        if parsed.isBinary {
            emptyIcon.source = .file(fileName)
            emptyTitle.string = L("Binary file changed")
            emptySubtitle.string = L("Text diff is not available for binary files.")
        } else {
            emptyIcon.source = .status("inspection-ok")
            emptyTitle.string = L("No differences")
            emptySubtitle.string = L("Working tree matches HEAD.")
        }
    }

    private func updateHunkCounter() {
        if parsed.hunks.isEmpty {
            hunkCounter.string = ""
        } else {
            let clamped = min(max(0, currentHunkIndex), parsed.hunks.count - 1)
            hunkCounter.string = "\(clamped + 1) / \(parsed.hunks.count)"
        }
    }

    private func stepHunk(_ delta: Int) {
        guard !hunkRowIndices.isEmpty else { return }
        let count = hunkRowIndices.count
        currentHunkIndex = (currentHunkIndex + delta + count) % count
        updateHunkCounter()
        list.scrollToRow(hunkRowIndices[currentHunkIndex], margin: 8)
        setNeedsLayout()
    }

    private var codeViewportWidth: CGFloat {
        if mode == .split {
            return max(40, (bounds.width / 2).rounded() - 48 - 18)
        }
        return max(40, bounds.width - 100 - 30)
    }

    private var maxVerticalOffset: CGFloat {
        max(0, list.effectiveContentHeight - list.bounds.height)
    }

    private var maxHorizontalOffset: CGFloat {
        let contentW = CGFloat(maxLineColumns) * cellWidth + 28
        return max(0, contentW - codeViewportWidth)
    }

    private func setHorizontalOffset(_ value: CGFloat) {
        let clamped = max(0, min(maxHorizontalOffset, value))
        guard abs(clamped - horizontalOffset) > 0.25 else { return }
        horizontalOffset = clamped
        applyHorizontalOffsetToVisibleRows()
        updateScrollBars()
    }

    private func applyHorizontalOffsetToVisibleRows() {
        let offset = horizontalOffset
        func visit(_ widget: Widget) {
            if let splitRow = widget as? DiffSplitRowWidget {
                splitRow.horizontalOffset = offset
            } else if let unifiedRow = widget as? DiffUnifiedRowWidget {
                unifiedRow.horizontalOffset = offset
            }
            for child in widget.children { visit(child) }
        }
        visit(list)
    }

    private func updateScrollBars() {
        let showContent = !parsed.isEmpty && !parsed.isBinary && list.bounds.height > 0
        guard showContent else {
            verticalScrollBar.frame = .zero
            horizontalScrollBar.frame = .zero
            return
        }
        let maxY = maxVerticalOffset
        let totalH = list.contentSize.height
        if maxY > 0.5 && totalH > 0 {
            let barW: CGFloat = 10
            verticalScrollBar.frame = CGRect(
                x: list.frame.maxX - barW - 2,
                y: list.frame.minY + 2,
                width: barW,
                height: max(0, list.frame.height - 14)
            )
            verticalScrollBar.update(fraction: list.contentOffset.y / maxY,
                                     visibleRatio: list.bounds.height / totalH)
            verticalScrollBar.layout()
        } else {
            verticalScrollBar.frame = .zero
        }

        let maxX = maxHorizontalOffset
        let totalW = CGFloat(maxLineColumns) * cellWidth + 28
        if maxX > 0.5 && totalW > 0 {
            let barH: CGFloat = 10
            horizontalScrollBar.frame = CGRect(
                x: list.frame.minX + 4,
                y: list.frame.maxY - barH - 2,
                width: max(0, list.frame.width - 18),
                height: barH
            )
            horizontalScrollBar.update(fraction: horizontalOffset / maxX,
                                       visibleRatio: codeViewportWidth / totalW)
            horizontalScrollBar.layout()
        } else {
            horizontalScrollBar.frame = .zero
        }
    }

    override func scroll(by delta: CGPoint) -> Bool {
        guard !parsed.isEmpty, !parsed.isBinary else { return false }
        var handled = false
        let maxY = maxVerticalOffset
        if abs(delta.y) > 0.01 && maxY > 0.5 {
            let nextY = max(0, min(maxY, list.contentOffset.y + delta.y))
            if abs(nextY - list.contentOffset.y) > 0.1 {
                list.contentOffset = CGPoint(x: 0, y: nextY)
                list.setNeedsLayout()
                handled = true
            }
        }
        let maxX = maxHorizontalOffset
        if abs(delta.x) > 0.01 && maxX > 0.5 {
            let nextX = max(0, min(maxX, horizontalOffset + delta.x))
            if abs(nextX - horizontalOffset) > 0.1 {
                setHorizontalOffset(nextX)
                handled = true
            }
        }
        if handled {
            setNeedsLayout()
        }
        return handled
    }

    private func currentTargetLine() -> Int? {
        guard parsed.hunks.indices.contains(currentHunkIndex) else { return nil }
        let hunk = parsed.hunks[currentHunkIndex]
        if let firstChanged = hunk.lines.first(where: { $0.kind == .added && $0.newNumber != nil })?.newNumber {
            return firstChanged
        }
        return hunk.newStart > 0 ? hunk.newStart : nil
    }

    private func rebuildRows() {
        let unified = parsed.unifiedRows()
        let split = parsed.splitRows()
        unifiedRows = unified.rows
        splitRows = split.rows
        hunkRowIndices = mode == .split ? split.hunkRowIndices : unified.hunkRowIndices
        maxLineColumns = parsed.hunks.reduce(0) { acc, hunk in
            hunk.lines.reduce(acc) { inner, line in
                max(inner, DiffTextHelper.expandTabs(line.text, range: nil).display.count)
            }
        }
        horizontalOffset = 0

        let count = mode == .split ? splitRows.count : unifiedRows.count
        let lang = language
        let fontSize = codeFontSize
        let cw = cellWidth
        let mono = monoRenderer
        let ui = renderer
        let bold = boldRenderer

        if mode == .split {
            let rows = splitRows
            list.reloadData(itemCount: count) { [weak self] index in
                guard rows.indices.contains(index) else { return Widget() }
                switch rows[index] {
                case .hunkHeader(_, let hunk):
                    return DiffHunkBannerRow(uiRenderer: ui, boldRenderer: bold, monoRenderer: mono, hunk: hunk)
                case .pair(let left, let right):
                    let row = DiffSplitRowWidget(
                        monoRenderer: mono, left: left, right: right,
                        language: lang, fontSize: fontSize, cellWidth: cw
                    ) { [weak self] line in
                        self?.onOpenFile(line)
                    }
                    row.horizontalOffset = self?.horizontalOffset ?? 0
                    return row
                }
            }
        } else {
            let rows = unifiedRows
            list.reloadData(itemCount: count) { [weak self] index in
                guard rows.indices.contains(index) else { return Widget() }
                switch rows[index] {
                case .hunkHeader(_, let hunk):
                    return DiffHunkBannerRow(uiRenderer: ui, boldRenderer: bold, monoRenderer: mono, hunk: hunk)
                case .line(let line):
                    let row = DiffUnifiedRowWidget(
                        monoRenderer: mono, line: line,
                        language: lang, fontSize: fontSize, cellWidth: cw
                    ) { [weak self] lineNum in
                        self?.onOpenFile(lineNum)
                    }
                    row.horizontalOffset = self?.horizontalOffset ?? 0
                    return row
                }
            }
        }
        setNeedsLayout()
    }

    override func sizeThatFits(_ proposed: CGSize) -> CGSize { proposed }

    override func environmentDidChange() {
        super.environmentDidChange()
        setNeedsLayout()
    }

    override func layoutSubviews() {
        let palette = ChillPalette.of(theme)
        let headerH: CGFloat = 42

        headerBg.frame = CGRect(x: 0, y: 0, width: bounds.width, height: headerH)
        headerBg.color = palette.islandAlt
        headerDivider.frame = CGRect(x: 0, y: headerH - 1, width: bounds.width, height: 1)
        headerDivider.layout()

        // Right-aligned toolbar controls
        var rightX = bounds.width - 10

        // In a dialog there is nothing to refresh, and the file would open behind it.
        if comparison == .workingTree || comparison == .chat || comparison == .testRun || comparison == .copy {
            if comparison == .workingTree {
                refreshButton.frame = CGRect(x: rightX - 24, y: 9, width: 24, height: 24)
                rightX -= 30
            } else {
                refreshButton.frame = .zero
            }
            let openSize = openFileButton.sizeThatFits(CGSize(width: 120, height: 26))
            openFileButton.frame = CGRect(x: rightX - openSize.width, y: 8, width: openSize.width, height: 26)
            rightX -= openSize.width + 8
        } else {
            refreshButton.frame = .zero
            openFileButton.frame = .zero
        }
        refreshButton.layout()
        openFileButton.layout()

        let modeSize = isCompact ? .zero : modeControl.sizeThatFits(CGSize(width: 160, height: 26))
        modeControl.frame = isCompact ? .zero : CGRect(x: rightX - modeSize.width, y: 8, width: modeSize.width, height: 26)
        modeControl.layout()
        if !isCompact { rightX -= modeSize.width + 10 }

        if !parsed.hunks.isEmpty {
            nextChangeButton.frame = CGRect(x: rightX - 24, y: 9, width: 24, height: 24)
            nextChangeButton.layout()
            rightX -= 26

            prevChangeButton.frame = CGRect(x: rightX - 24, y: 9, width: 24, height: 24)
            prevChangeButton.layout()
            rightX -= 28

            let counterW = hunkCounter.layoutSize(CGSize(width: 64, height: 20)).width
            hunkCounter.frame = CGRect(x: rightX - counterW, y: 11, width: counterW, height: 20)
            hunkCounter.layout()
            rightX -= counterW + 12
        } else {
            nextChangeButton.frame = .zero
            prevChangeButton.frame = .zero
            hunkCounter.frame = .zero
        }

        // Left-aligned file info & diff stats
        var leftX: CGFloat = 14
        fileIcon.frame = CGRect(x: leftX, y: 13, width: 16, height: 16)
        fileIcon.layout()
        leftX += 24

        fileTitle.color = palette.textHeading
        let titleMaxW = max(60, rightX - leftX - 8)
        let titleW = min(titleMaxW, fileTitle.layoutSize(CGSize(width: titleMaxW, height: headerH)).width)
        fileTitle.frame = CGRect(x: leftX, y: 0, width: titleW, height: headerH)
        fileTitle.layout()
        leftX += titleW + 8

        for pill in [statusBadge, addedPill, removedPill] {
            let pSize = pill.sizeThatFits(CGSize(width: 80, height: 20))
            if pSize.width > 0 && leftX + pSize.width < rightX - 4 {
                pill.frame = CGRect(x: leftX, y: ((headerH - pSize.height) / 2).rounded(),
                                    width: pSize.width, height: pSize.height)
                pill.layout()
                leftX += pSize.width + 6
            } else {
                pill.frame = .zero
            }
        }

        let folderAvail = rightX - leftX - 8
        if !folderPath.isEmpty && folderAvail > 40 {
            folderLabel.frame = CGRect(x: leftX + 2, y: 0, width: folderAvail, height: headerH)
            folderLabel.layout()
        } else {
            folderLabel.frame = .zero
        }

        // Split column headers
        let showSplitHeaders = mode == .split && !parsed.isEmpty && !parsed.isBinary
        let colHeaderH: CGFloat = showSplitHeaders ? 26 : 0
        if showSplitHeaders {
            let half = (bounds.width / 2).rounded()
            columnHeaderBg.frame = CGRect(x: 0, y: headerH, width: bounds.width, height: colHeaderH)
            columnHeaderBg.color = palette.islandAlt
            columnHeaderDivider.frame = CGRect(x: 0, y: headerH + colHeaderH - 1, width: bounds.width, height: 1)
            columnHeaderDivider.layout()
            columnCenterDivider.frame = CGRect(x: half, y: headerH, width: 1, height: colHeaderH)
            columnCenterDivider.color = palette.border

            leftDot.frame = CGRect(x: 14, y: headerH + 9, width: 7, height: 7)
            leftDot.cornerRadius = 3.5
            leftDot.color = parsed.isNewFile ? palette.textMuted : palette.danger
            leftHeaderLabel.frame = CGRect(x: 28, y: headerH, width: max(0, half - 36), height: colHeaderH)
            leftHeaderLabel.layout()

            rightDot.frame = CGRect(x: half + 14, y: headerH + 9, width: 7, height: 7)
            rightDot.cornerRadius = 3.5
            rightDot.color = parsed.isDeletedFile ? palette.danger : palette.success
            rightHeaderLabel.frame = CGRect(x: half + 28, y: headerH, width: max(0, bounds.width - half - 36), height: colHeaderH)
            rightHeaderLabel.layout()
        } else {
            for w in [columnHeaderBg, columnHeaderDivider, columnCenterDivider,
                      leftDot, leftHeaderLabel, rightDot, rightHeaderLabel] as [Widget] {
                w.frame = .zero
            }
        }

        // Body
        let bodyY = headerH + colHeaderH
        let bodyH = max(0, bounds.height - bodyY)

        if parsed.isEmpty || parsed.isBinary {
            list.frame = .zero
            let centerX = (bounds.width / 2).rounded()
            let centerY = bodyY + (bodyH * 0.42).rounded()
            emptyIcon.frame = CGRect(x: centerX - 14, y: centerY - 36, width: 28, height: 28)
            emptyIcon.layout()
            emptyTitle.color = palette.textHeading
            let tSize = emptyTitle.layoutSize(CGSize(width: 360, height: 24))
            emptyTitle.frame = CGRect(x: centerX - (tSize.width / 2).rounded(), y: centerY, width: tSize.width, height: 24)
            emptyTitle.layout()
            let sSize = emptySubtitle.layoutSize(CGSize(width: 420, height: 20))
            emptySubtitle.frame = CGRect(x: centerX - (sSize.width / 2).rounded(), y: centerY + 26, width: sSize.width, height: 20)
            emptySubtitle.layout()
        } else {
            emptyIcon.frame = .zero
            emptyTitle.frame = .zero
            emptySubtitle.frame = .zero
            list.frame = CGRect(x: 0, y: bodyY, width: bounds.width, height: bodyH)
            list.layout()
            if horizontalOffset > maxHorizontalOffset {
                horizontalOffset = maxHorizontalOffset
            }
            applyHorizontalOffsetToVisibleRows()
        }
        updateScrollBars()
    }
}

// MARK: - Header Controls

private final class DiffStatPill: Widget {
    enum Kind { case added, removed, neutral }

    private let bg = RectangleWidget()
    private let label: TextWidget
    private var text = ""
    private var kind: Kind = .neutral

    init(renderer: TextRenderer) {
        self.label = TextWidget(textRenderer: renderer)
        self.label.fontSize = 11
        super.init()
        bg.isHitTestVisible = false
        label.isHitTestVisible = false
        addChild(bg)
        addChild(label)
    }

    func configure(text: String, kind: Kind) {
        self.text = text
        self.kind = kind
        self.label.string = text
        setNeedsLayout()
    }

    override func sizeThatFits(_ proposed: CGSize) -> CGSize {
        guard !text.isEmpty else { return .zero }
        let w = ceil(label.layoutSize(CGSize(width: 120, height: 20)).width)
        return CGSize(width: w + 16, height: 20)
    }

    override func environmentDidChange() {
        super.environmentDidChange()
        setNeedsLayout()
    }

    override func layoutSubviews() {
        guard !text.isEmpty else {
            bg.frame = .zero
            label.frame = .zero
            return
        }
        let palette = ChillPalette.of(theme)
        let colors = DiffColors.of(theme)
        bg.frame = bounds
        bg.cornerRadius = 10
        switch kind {
        case .added:
            bg.color = colors.addedGutterBg
            label.color = palette.success
        case .removed:
            bg.color = colors.removedGutterBg
            label.color = palette.danger
        case .neutral:
            bg.color = palette.hover
            label.color = palette.textSecondary
        }
        let w = ceil(label.layoutSize(bounds.size).width) + 2
        label.frame = CGRect(x: ((bounds.width - w) / 2).rounded(), y: 0, width: w, height: bounds.height)
        label.layout()
    }
}

private final class DiffModeToggle: Widget {
    var onChange: (DiffViewerWidget.Mode) -> Void = { _ in }
    private var selected: DiffViewerWidget.Mode = .split { didSet { setNeedsLayout() } }
    private let track = RectangleWidget()
    private let pill = RectangleWidget()
    private let splitLabel: Label
    private let unifiedLabel: Label
    private var hoveredIndex: Int? { didSet { if hoveredIndex != oldValue { setNeedsLayout() } } }

    init(renderer: TextRenderer) {
        splitLabel = Label(renderer, L("Split"), size: 11.5, role: .primary)
        unifiedLabel = Label(renderer, L("Unified"), size: 11.5, role: .secondary)
        super.init()
        cursor = .pointingHand
        accessibilityLabel = L("Diff View Mode")
        for w in [track, pill, splitLabel, unifiedLabel] as [Widget] {
            w.isHitTestVisible = false
            addChild(w)
        }
    }

    override func sizeThatFits(_ proposed: CGSize) -> CGSize {
        let sw = ceil(splitLabel.layoutSize(CGSize(width: 100, height: 26)).width)
        let uw = ceil(unifiedLabel.layoutSize(CGSize(width: 100, height: 26)).width)
        let segW = max(56, max(sw, uw) + 18)
        return CGSize(width: segW * 2 + 4, height: 26)
    }

    override func environmentDidChange() {
        super.environmentDidChange()
        setNeedsLayout()
    }

    override func layoutSubviews() {
        let palette = ChillPalette.of(theme)
        track.frame = bounds
        track.cornerRadius = 6
        track.color = palette.hover

        let segW = ((bounds.width - 4) / 2).rounded()
        let pillX: CGFloat = selected == .split ? 2 : (2 + segW)
        pill.frame = CGRect(x: pillX, y: 2, width: segW, height: bounds.height - 4)
        pill.cornerRadius = 4.5
        pill.color = palette.island

        splitLabel.spans = [TextSpan(L("Split"), color: selected == .split ? palette.textHeading : palette.textSecondary)]
        let sw = ceil(splitLabel.layoutSize(CGSize(width: segW, height: bounds.height)).width) + 2
        splitLabel.frame = CGRect(x: 2 + ((segW - sw) / 2).rounded(), y: 0, width: sw, height: bounds.height)
        splitLabel.layout()

        unifiedLabel.spans = [TextSpan(L("Unified"), color: selected == .unified ? palette.textHeading : palette.textSecondary)]
        let uw = ceil(unifiedLabel.layoutSize(CGSize(width: segW, height: bounds.height)).width) + 2
        unifiedLabel.frame = CGRect(x: 2 + segW + ((segW - uw) / 2).rounded(), y: 0, width: uw, height: bounds.height)
        unifiedLabel.layout()
    }

    override var wantsHover: Bool { true }
    override func hoverEnded() { hoveredIndex = nil }
    override func touchBegan(at localPoint: CGPoint) -> Bool { true }
    override func touchEnded(at localPoint: CGPoint) -> Bool {
        guard bounds.contains(localPoint) else { return true }
        let next: DiffViewerWidget.Mode = localPoint.x < bounds.width / 2 ? .split : .unified
        if next != selected {
            selected = next
            onChange(next)
        }
        return true
    }
}

private final class DiffToolbarButton: Widget {
    var onPress: () -> Void
    private let bg = RectangleWidget()
    private let border = RectangleWidget()
    private let label: Label
    private var hovered = false { didSet { setNeedsLayout() } }
    private var pressed = false { didSet { setNeedsLayout() } }

    init(renderer: TextRenderer, title: String, onPress: @escaping () -> Void) {
        self.onPress = onPress
        self.label = Label(renderer, title, size: 11.5, role: .primary)
        super.init()
        cursor = .pointingHand
        accessibilityLabel = title
        for w in [border, bg, label] as [Widget] {
            w.isHitTestVisible = false
            addChild(w)
        }
    }

    override func sizeThatFits(_ proposed: CGSize) -> CGSize {
        let w = ceil(label.layoutSize(CGSize(width: 140, height: 26)).width)
        return CGSize(width: w + 22, height: 26)
    }

    override func environmentDidChange() {
        super.environmentDidChange()
        setNeedsLayout()
    }

    override func layoutSubviews() {
        let palette = ChillPalette.of(theme)
        border.frame = bounds
        border.cornerRadius = 6
        border.color = palette.border
        bg.frame = bounds.insetBy(dx: 1, dy: 1)
        bg.cornerRadius = 5
        bg.color = pressed ? palette.pressed : (hovered ? palette.hover : palette.island)
        let w = ceil(label.layoutSize(bounds.size).width) + 2
        label.frame = CGRect(x: ((bounds.width - w) / 2).rounded(), y: 0, width: w, height: bounds.height)
        label.layout()
    }

    override var wantsHover: Bool { true }
    override func hoverBegan() { hovered = true }
    override func hoverEnded() { hovered = false }
    override func touchBegan(at localPoint: CGPoint) -> Bool { pressed = true; return true }
    override func touchCancelled() { pressed = false }
    override func touchEnded(at localPoint: CGPoint) -> Bool {
        pressed = false
        if bounds.contains(localPoint) { onPress() }
        return true
    }
}

// MARK: - Hunk Banner & Code Rows

private final class DiffHunkBannerRow: Widget {
    private let bg = RectangleWidget()
    private let topLine = RectangleWidget()
    private let bottomLine = RectangleWidget()
    private let rangeLabel: TextWidget
    private let contextLabel: TextWidget
    private let hunk: ParsedDiff.Hunk

    init(uiRenderer: TextRenderer, boldRenderer: TextRenderer, monoRenderer: TextRenderer, hunk: ParsedDiff.Hunk) {
        self.hunk = hunk
        self.rangeLabel = TextWidget(textRenderer: boldRenderer)
        self.rangeLabel.string = hunk.rangeLabel
        self.rangeLabel.fontSize = 11
        self.contextLabel = TextWidget(textRenderer: monoRenderer)
        self.contextLabel.string = hunk.context.isEmpty ? "" : "·  \(hunk.context)"
        self.contextLabel.fontSize = 11
        super.init()
        clipsToBounds = true
        for w in [bg, topLine, bottomLine, rangeLabel, contextLabel] as [Widget] {
            w.isHitTestVisible = false
            addChild(w)
        }
    }

    override func environmentDidChange() {
        super.environmentDidChange()
        setNeedsLayout()
    }

    override func layoutSubviews() {
        let palette = ChillPalette.of(theme)
        let colors = DiffColors.of(theme)
        bg.frame = bounds
        bg.color = colors.hunkBg
        topLine.frame = CGRect(x: 0, y: 0, width: bounds.width, height: 1)
        topLine.color = colors.hunkBorder
        bottomLine.frame = CGRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1)
        bottomLine.color = colors.hunkBorder

        rangeLabel.color = palette.accent
        let rW = rangeLabel.layoutSize(CGSize(width: 200, height: bounds.height)).width
        rangeLabel.frame = CGRect(x: 14, y: 0, width: rW, height: bounds.height)
        rangeLabel.layout()

        if !hunk.context.isEmpty {
            contextLabel.color = palette.textSecondary
            let cX = rangeLabel.frame.maxX + 10
            contextLabel.frame = CGRect(x: cX, y: 0, width: max(0, bounds.width - cX - 14), height: bounds.height)
            contextLabel.layout()
        } else {
            contextLabel.frame = .zero
        }
    }
}

private enum DiffTextHelper {
    /// Expands tabs to 4 spaces and remaps an optional character range to display columns.
    static func expandTabs(_ text: String, range: Range<Int>?) -> (display: String, displayRange: Range<Int>?) {
        guard text.contains("\t") else { return (text, range) }
        var out = ""
        out.reserveCapacity(text.count + 16)
        var newLower: Int?
        var newUpper: Int?
        var col = 0
        for (idx, ch) in text.enumerated() {
            if let range, idx == range.lowerBound { newLower = col }
            if ch == "\t" {
                let spaces = 4 - (col % 4)
                out.append(String(repeating: " ", count: spaces))
                col += spaces
            } else {
                out.append(ch)
                col += 1
            }
            if let range, idx + 1 == range.upperBound { newUpper = col }
        }
        let mapped: Range<Int>? = if let l = newLower, let u = newUpper, l < u { l..<u } else { nil }
        return (out, mapped)
    }

    static func syntaxSpans(for text: String, language: SourceLanguage, theme: WidgetTheme) -> [TextSpan] {
        guard !text.isEmpty else { return [] }
        return ChillHighlighter.make(for: language)(text, theme)
    }
}

private final class DiffSplitRowWidget: Widget {
    var horizontalOffset: CGFloat = 0 {
        didSet {
            if abs(horizontalOffset - oldValue) > 0.25 { setNeedsLayout() }
        }
    }

    private let left: ParsedDiff.SideCell
    private let right: ParsedDiff.SideCell
    private let language: SourceLanguage
    private let fontSize: Float
    private let cellWidth: CGFloat
    private let onActivateLine: (Int) -> Void

    private let leftBg = RectangleWidget()
    private let leftGutterBg = RectangleWidget()
    private let leftGutterDivider = RectangleWidget()
    private let leftAccent = RectangleWidget()
    private let leftCodeClip = ClipContainer()
    private let leftInline = RectangleWidget()
    private let leftNum: TextWidget
    private let leftCode: TextWidget

    private let centerDivider = RectangleWidget()

    private let rightBg = RectangleWidget()
    private let rightGutterBg = RectangleWidget()
    private let rightGutterDivider = RectangleWidget()
    private let rightAccent = RectangleWidget()
    private let rightCodeClip = ClipContainer()
    private let rightInline = RectangleWidget()
    private let rightNum: TextWidget
    private let rightCode: TextWidget

    private let leftDisplay: String
    private let leftRange: Range<Int>?
    private let rightDisplay: String
    private let rightRange: Range<Int>?

    init(monoRenderer: TextRenderer, left: ParsedDiff.SideCell, right: ParsedDiff.SideCell,
         language: SourceLanguage, fontSize: Float, cellWidth: CGFloat,
         onActivateLine: @escaping (Int) -> Void) {
        self.left = left
        self.right = right
        self.language = language
        self.fontSize = fontSize
        self.cellWidth = cellWidth
        self.onActivateLine = onActivateLine

        let lExp = DiffTextHelper.expandTabs(left.text, range: left.changedRange)
        let rExp = DiffTextHelper.expandTabs(right.text, range: right.changedRange)
        self.leftDisplay = lExp.display
        self.leftRange = lExp.displayRange
        self.rightDisplay = rExp.display
        self.rightRange = rExp.displayRange

        self.leftNum = TextWidget(textRenderer: monoRenderer)
        self.leftCode = TextWidget(textRenderer: monoRenderer)
        self.rightNum = TextWidget(textRenderer: monoRenderer)
        self.rightCode = TextWidget(textRenderer: monoRenderer)

        super.init()
        clipsToBounds = true
        leftNum.string = left.lineNumber.map(String.init) ?? ""
        leftNum.fontSize = max(10, fontSize - 1)
        leftCode.fontSize = fontSize
        rightNum.string = right.lineNumber.map(String.init) ?? ""
        rightNum.fontSize = max(10, fontSize - 1)
        rightCode.fontSize = fontSize

        leftCodeClip.clipsToBounds = true
        leftCodeClip.isHitTestVisible = false
        leftCodeClip.addChild(leftInline)
        leftCodeClip.addChild(leftCode)

        rightCodeClip.clipsToBounds = true
        rightCodeClip.isHitTestVisible = false
        rightCodeClip.addChild(rightInline)
        rightCodeClip.addChild(rightCode)

        for w in [leftBg, leftGutterBg, leftGutterDivider, leftAccent, leftInline, leftNum, leftCode,
                  rightBg, rightGutterBg, rightGutterDivider, rightAccent, rightInline, rightNum, rightCode,
                  centerDivider] as [Widget] {
            w.isHitTestVisible = false
        }
        // Place gutters above codeClip so scrolled code can never bleed over line numbers.
        for w in [leftBg, leftCodeClip, leftGutterBg, leftGutterDivider, leftAccent, leftNum,
                  rightBg, rightCodeClip, rightGutterBg, rightGutterDivider, rightAccent, rightNum,
                  centerDivider] as [Widget] {
            addChild(w)
        }
    }

    override func environmentDidChange() {
        super.environmentDidChange()
        setNeedsLayout()
    }

    override func layoutSubviews() {
        let palette = ChillPalette.of(theme)
        let colors = DiffColors.of(theme)
        let half = (bounds.width / 2).rounded()
        let gutterW: CGFloat = 48

        layoutSide(
            x: 0, width: half, gutterW: gutterW, cell: left,
            display: leftDisplay, range: leftRange,
            bg: leftBg, gutterBg: leftGutterBg, gutterDivider: leftGutterDivider, accent: leftAccent,
            codeClip: leftCodeClip, inlineHighlight: leftInline, num: leftNum, code: leftCode,
            palette: palette, colors: colors
        )
        layoutSide(
            x: half + 1, width: max(0, bounds.width - half - 1), gutterW: gutterW, cell: right,
            display: rightDisplay, range: rightRange,
            bg: rightBg, gutterBg: rightGutterBg, gutterDivider: rightGutterDivider, accent: rightAccent,
            codeClip: rightCodeClip, inlineHighlight: rightInline, num: rightNum, code: rightCode,
            palette: palette, colors: colors
        )

        centerDivider.frame = CGRect(x: half, y: 0, width: 1, height: bounds.height)
        centerDivider.color = palette.border
    }

    private func layoutSide(
        x: CGFloat, width: CGFloat, gutterW: CGFloat,
        cell: ParsedDiff.SideCell, display: String, range: Range<Int>?,
        bg: RectangleWidget, gutterBg: RectangleWidget, gutterDivider: RectangleWidget, accent: RectangleWidget,
        codeClip: Widget, inlineHighlight: RectangleWidget, num: TextWidget, code: TextWidget,
        palette: ChillPalette, colors: DiffColors
    ) {
        bg.frame = CGRect(x: x, y: 0, width: width, height: bounds.height)
        gutterBg.frame = CGRect(x: x, y: 0, width: min(gutterW, width), height: bounds.height)
        gutterDivider.frame = CGRect(x: x + min(gutterW, width), y: 0, width: 1, height: bounds.height)
        gutterDivider.color = palette.border

        switch cell.kind {
        case .added:
            bg.color = colors.addedBg
            gutterBg.color = colors.addedGutterBg
            accent.frame = CGRect(x: x, y: 0, width: 3, height: bounds.height)
            accent.color = colors.addedAccent
        case .removed:
            bg.color = colors.removedBg
            gutterBg.color = colors.removedGutterBg
            accent.frame = CGRect(x: x, y: 0, width: 3, height: bounds.height)
            accent.color = colors.removedAccent
        case .empty:
            bg.color = colors.emptySlotBg
            gutterBg.color = colors.emptySlotBg
            accent.frame = .zero
        case .context:
            bg.color = .zero
            gutterBg.color = colors.gutterBg
            accent.frame = .zero
        }

        if cell.lineNumber != nil {
            num.color = cell.kind == .context ? palette.lineNumber : palette.textSecondary
            let nW = num.layoutSize(CGSize(width: gutterW - 10, height: bounds.height)).width
            num.frame = CGRect(x: x + gutterW - 8 - nW, y: 0, width: nW, height: bounds.height)
            num.layout()
        } else {
            num.frame = .zero
        }

        let codeX = x + gutterW + 10
        let codeW = max(0, x + width - codeX - 8)
        codeClip.frame = CGRect(x: codeX, y: 0, width: codeW, height: bounds.height)
        let scrollX = -horizontalOffset

        if let range, cell.kind == .added || cell.kind == .removed, codeW > 0 {
            let hx = scrollX + CGFloat(range.lowerBound) * cellWidth
            let hw = max(cellWidth, CGFloat(range.count) * cellWidth)
            inlineHighlight.frame = CGRect(x: hx, y: 2, width: hw, height: max(0, bounds.height - 4))
            inlineHighlight.cornerRadius = 3
            inlineHighlight.color = cell.kind == .added ? colors.addedInlineBg : colors.removedInlineBg
        } else {
            inlineHighlight.frame = .zero
        }

        if !display.isEmpty && codeW > 0 {
            code.spans = DiffTextHelper.syntaxSpans(for: display, language: language, theme: theme)
            let fullW = max(codeW, CGFloat(display.count) * cellWidth + 24)
            code.frame = CGRect(x: scrollX, y: 0, width: fullW, height: bounds.height)
            code.layout()
        } else {
            code.frame = .zero
        }
        codeClip.layout()
    }
}

private final class DiffUnifiedRowWidget: Widget {
    var horizontalOffset: CGFloat = 0 {
        didSet {
            if abs(horizontalOffset - oldValue) > 0.25 { setNeedsLayout() }
        }
    }

    private let line: ParsedDiff.Line
    private let language: SourceLanguage
    private let fontSize: Float
    private let cellWidth: CGFloat
    private let onActivateLine: (Int) -> Void

    private let bg = RectangleWidget()
    private let gutterBg = RectangleWidget()
    private let accent = RectangleWidget()
    private let gutterDivider = RectangleWidget()
    private let codeClip = ClipContainer()
    private let inlineHighlight = RectangleWidget()
    private let oldNum: TextWidget
    private let newNum: TextWidget
    private let signLabel: TextWidget
    private let codeLabel: TextWidget

    private let displayText: String
    private let displayRange: Range<Int>?

    init(monoRenderer: TextRenderer, line: ParsedDiff.Line,
         language: SourceLanguage, fontSize: Float, cellWidth: CGFloat,
         onActivateLine: @escaping (Int) -> Void) {
        self.line = line
        self.language = language
        self.fontSize = fontSize
        self.cellWidth = cellWidth
        self.onActivateLine = onActivateLine

        let expanded = DiffTextHelper.expandTabs(line.text, range: line.changedRange)
        self.displayText = expanded.display
        self.displayRange = expanded.displayRange

        self.oldNum = TextWidget(textRenderer: monoRenderer)
        self.newNum = TextWidget(textRenderer: monoRenderer)
        self.signLabel = TextWidget(textRenderer: monoRenderer)
        self.codeLabel = TextWidget(textRenderer: monoRenderer)

        super.init()
        clipsToBounds = true
        let numSize = max(10, fontSize - 1)
        oldNum.string = line.oldNumber.map(String.init) ?? ""
        oldNum.fontSize = numSize
        newNum.string = line.newNumber.map(String.init) ?? ""
        newNum.fontSize = numSize
        signLabel.string = switch line.kind {
        case .added: "+"
        case .removed: "−"
        case .context: ""
        }
        signLabel.fontSize = fontSize
        codeLabel.fontSize = fontSize

        codeClip.clipsToBounds = true
        codeClip.isHitTestVisible = false
        codeClip.addChild(inlineHighlight)
        codeClip.addChild(codeLabel)

        for w in [bg, gutterBg, accent, gutterDivider, inlineHighlight,
                  oldNum, newNum, signLabel, codeLabel] as [Widget] {
            w.isHitTestVisible = false
        }
        // Place gutter and sign above codeClip so scrolled code can never bleed over line numbers.
        for w in [bg, codeClip, gutterBg, accent, gutterDivider,
                  oldNum, newNum, signLabel] as [Widget] {
            addChild(w)
        }
    }

    override func environmentDidChange() {
        super.environmentDidChange()
        setNeedsLayout()
    }

    override func layoutSubviews() {
        let palette = ChillPalette.of(theme)
        let colors = DiffColors.of(theme)
        let numColW: CGFloat = 46
        let gutterW: CGFloat = numColW * 2 + 8

        bg.frame = bounds
        gutterBg.frame = CGRect(x: 0, y: 0, width: gutterW, height: bounds.height)
        gutterDivider.frame = CGRect(x: gutterW, y: 0, width: 1, height: bounds.height)
        gutterDivider.color = palette.border

        switch line.kind {
        case .added:
            bg.color = colors.addedBg
            gutterBg.color = colors.addedGutterBg
            accent.frame = CGRect(x: 0, y: 0, width: 3, height: bounds.height)
            accent.color = colors.addedAccent
            signLabel.color = colors.addedAccent
        case .removed:
            bg.color = colors.removedBg
            gutterBg.color = colors.removedGutterBg
            accent.frame = CGRect(x: 0, y: 0, width: 3, height: bounds.height)
            accent.color = colors.removedAccent
            signLabel.color = colors.removedAccent
        case .context:
            bg.color = .zero
            gutterBg.color = colors.gutterBg
            accent.frame = .zero
            signLabel.color = palette.textMuted
        }

        let numColor = line.kind == .context ? palette.lineNumber : palette.textSecondary
        if line.oldNumber != nil {
            oldNum.color = numColor
            let w = oldNum.layoutSize(CGSize(width: numColW - 8, height: bounds.height)).width
            oldNum.frame = CGRect(x: numColW - 6 - w, y: 0, width: w, height: bounds.height)
            oldNum.layout()
        } else {
            oldNum.frame = .zero
        }
        if line.newNumber != nil {
            newNum.color = numColor
            let w = newNum.layoutSize(CGSize(width: numColW - 8, height: bounds.height)).width
            newNum.frame = CGRect(x: numColW * 2 - 4 - w, y: 0, width: w, height: bounds.height)
            newNum.layout()
        } else {
            newNum.frame = .zero
        }

        let signX = gutterW + 8
        signLabel.frame = CGRect(x: signX, y: 0, width: 14, height: bounds.height)
        signLabel.layout()

        let codeX = signX + 16
        let codeW = max(0, bounds.width - codeX - 12)
        codeClip.frame = CGRect(x: codeX, y: 0, width: codeW, height: bounds.height)
        let scrollX = -horizontalOffset

        if let range = displayRange, line.kind != .context, codeW > 0 {
            let hx = scrollX + CGFloat(range.lowerBound) * cellWidth
            let hw = max(cellWidth, CGFloat(range.count) * cellWidth)
            inlineHighlight.frame = CGRect(x: hx, y: 2, width: hw, height: max(0, bounds.height - 4))
            inlineHighlight.cornerRadius = 3
            inlineHighlight.color = line.kind == .added ? colors.addedInlineBg : colors.removedInlineBg
        } else {
            inlineHighlight.frame = .zero
        }

        if !displayText.isEmpty && codeW > 0 {
            codeLabel.spans = DiffTextHelper.syntaxSpans(for: displayText, language: language, theme: theme)
            let fullW = max(codeW, CGFloat(displayText.count) * cellWidth + 24)
            codeLabel.frame = CGRect(x: scrollX, y: 0, width: fullW, height: bounds.height)
            codeLabel.layout()
        } else {
            codeLabel.frame = .zero
        }
        codeClip.layout()
    }
}

// MARK: - Scroll List & Draggable Scrollbars

private final class DiffVirtualList: VirtualListWidget {
    var onScroll: ((CGPoint) -> Bool)?

    override func scroll(by delta: CGPoint) -> Bool {
        if let onScroll { return onScroll(delta) }
        return super.scroll(by: delta)
    }
}

private final class DiffScrollBar: Widget {
    enum Axis { case vertical, horizontal }

    var onScrollToFraction: (CGFloat) -> Void = { _ in }

    private let axis: Axis
    private let track = RectangleWidget()
    private let thumb = RectangleWidget()
    private var fraction: CGFloat = 0
    private var visibleRatio: CGFloat = 1
    private var hovered = false { didSet { if hovered != oldValue { setNeedsLayout() } } }
    private var dragging = false { didSet { if dragging != oldValue { setNeedsLayout() } } }
    private var dragGrabOffset: CGFloat = 0

    init(axis: Axis) {
        self.axis = axis
        super.init()
        cursor = .pointingHand
        track.isHitTestVisible = false
        thumb.isHitTestVisible = false
        addChild(track)
        addChild(thumb)
    }

    func update(fraction: CGFloat, visibleRatio: CGFloat) {
        self.fraction = max(0, min(1, fraction))
        self.visibleRatio = max(0.04, min(1, visibleRatio))
        setNeedsLayout()
    }

    private var trackLength: CGFloat {
        axis == .vertical ? bounds.height : bounds.width
    }

    private var thumbLength: CGFloat {
        max(24, (trackLength * visibleRatio).rounded())
    }

    private var thumbPosition: CGFloat {
        let travel = max(0, trackLength - thumbLength)
        return (fraction * travel).rounded()
    }

    override func environmentDidChange() {
        super.environmentDidChange()
        setNeedsLayout()
    }

    override func layoutSubviews() {
        let palette = ChillPalette.of(theme)
        let isDark = palette.island == ChillPalette.dark.island
        track.frame = bounds
        track.cornerRadius = Float((axis == .vertical ? bounds.width : bounds.height) / 2)
        track.color = (hovered || dragging)
            ? SIMD4(palette.textMuted.x, palette.textMuted.y, palette.textMuted.z, isDark ? 0.14 : 0.10)
            : .zero

        let thickness: CGFloat = (hovered || dragging) ? 7 : 5
        let thumbLen = thumbLength
        let pos = thumbPosition
        if axis == .vertical {
            let x = bounds.width - thickness - 1
            thumb.frame = CGRect(x: x, y: pos, width: thickness, height: thumbLen)
        } else {
            let y = bounds.height - thickness - 1
            thumb.frame = CGRect(x: pos, y: y, width: thumbLen, height: thickness)
        }
        thumb.cornerRadius = Float(thickness / 2)
        let alpha: Float = dragging ? 0.72 : (hovered ? 0.55 : (isDark ? 0.36 : 0.34))
        thumb.color = SIMD4(palette.textMuted.x, palette.textMuted.y, palette.textMuted.z, alpha)
    }

    override var wantsHover: Bool { true }
    override func hoverBegan() { hovered = true }
    override func hoverEnded() { hovered = false }

    override func touchBegan(at localPoint: CGPoint) -> Bool {
        let coord = axis == .vertical ? localPoint.y : localPoint.x
        let pos = thumbPosition
        let len = thumbLength
        if coord >= pos && coord <= pos + len {
            dragGrabOffset = coord - pos
        } else {
            dragGrabOffset = len / 2
            scrollTo(coord: coord)
        }
        dragging = true
        return true
    }

    override func touchMoved(at localPoint: CGPoint) -> Bool {
        guard dragging else { return false }
        let coord = axis == .vertical ? localPoint.y : localPoint.x
        scrollTo(coord: coord)
        return true
    }

    override func touchEnded(at localPoint: CGPoint) -> Bool {
        dragging = false
        return true
    }

    override func touchCancelled() {
        dragging = false
    }

    private func scrollTo(coord: CGFloat) {
        let travel = max(1, trackLength - thumbLength)
        let next = max(0, min(1, (coord - dragGrabOffset) / travel))
        fraction = next
        setNeedsLayout()
        onScrollToFraction(next)
    }
}
