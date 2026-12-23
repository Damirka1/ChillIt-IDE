import AlloyApp
import ChillItCore
import Foundation
import Synchronization

/// High-performance paged read-only viewer for multi-gigabyte files and logs.
/// Supports background indexing with progress, Tail auto-follow, streaming substring/regex
/// line filtering (preserving original line numbers), and ERROR/WARN/INFO/DEBUG highlighting.
final class LargeFilePane: Widget {
    let url: URL
    let fileSizeBytes: Int64

    private final class FilterJob: Sendable {
        let cancelled = Atomic(false)
        let progress = Mutex<Double>(0)
        let result = Mutex<[Int]?>(nil)
    }

    private let renderer: TextRenderer
    private let monoRenderer: TextRenderer
    private let store: LargeFileStore?
    private let wake: @Sendable () -> Void

    private let toolbarBg = RectangleWidget()
    private let toolbarDivider = Surface(.divider)
    private let statusLabel: Label
    private let filterField: TextField
    private let regexToggle: TextToggle
    private let tailToggle: TextToggle
    private let clearFilterBtn: IconButton
    private let filterCountLabel: Label
    private let list: VirtualListWidget

    private let bgQueue = DispatchQueue(label: "ChillItIDE.largeFile", qos: .userInitiated)
    private var filterJob: FilterJob?
    private var filteredLines: [Int]?
    private var isFilterActive: Bool { filteredLines != nil }
    private var lastIndexedCount = 0
    private var lastProgressPercent = -1
    private var needsListReload = false
    private var lastTailPoll = Date.distantPast
    private var selectedRow: Int?
    private var fontSize: Float = 12.5
    private var rowHeight: CGFloat = 20

    init(renderer: TextRenderer, url: URL, fileSizeBytes: Int64, wake: @escaping @Sendable () -> Void) {
        self.url = url
        self.fileSizeBytes = fileSizeBytes
        self.renderer = renderer
        self.monoRenderer = FontRegistry.shared.renderer(for: .mono) ?? renderer
        self.wake = wake
        self.store = try? LargeFileStore(url: url)

        self.statusLabel = Label(renderer, "", size: 11.5, role: .secondary)
        self.filterField = TextField(textRenderer: renderer, placeholder: L("Filter lines (Enter to apply)…"))
        self.regexToggle = TextToggle(renderer, ".*", accessibility: L("Use Regular Expression"), isOn: false) { _ in }
        self.tailToggle = TextToggle(renderer, L("Tail"), accessibility: L("Follow appended lines"), isOn: false) { _ in }
        self.clearFilterBtn = IconButton(.close, side: 22, iconSize: 11, accessibility: L("Clear Filter")) {}
        self.filterCountLabel = Label(renderer, "", size: 11.5, role: .muted)
        self.list = VirtualListWidget(itemCount: 0, rowHeight: 20, rowSpacing: 0) { _ in Widget() }
        super.init()
        clipsToBounds = true

        toolbarBg.isHitTestVisible = false
        statusLabel.isHitTestVisible = false
        filterCountLabel.isHitTestVisible = false
        filterField.fontSize = 12

        for w in [toolbarBg, toolbarDivider, statusLabel, filterField, regexToggle, tailToggle,
                  clearFilterBtn, filterCountLabel, list] as [Widget] {
            addChild(w)
        }

        filterField.onSubmit = { [weak self] _ in self?.startFilter() }
        regexToggle.onChange = { [weak self] _ in
            guard let self, !self.filterField.text.isEmpty else { return }
            self.startFilter()
        }
        clearFilterBtn.onPress = { [weak self] in self?.clearFilter() }
        tailToggle.onChange = { [weak self] on in
            if on { self?.scrollToEnd() }
        }

        updateStatusText()
        reloadList()

        store?.startBackgroundIndexing {
            wake()
        }
    }

    deinit {
        filterJob?.cancelled.store(true, ordering: .relaxed)
        store?.stopIndexing()
    }

    var isFullyIndexed: Bool { store?.isFullyIndexed ?? true }
    var indexedLineCount: Int { store?.lineCount ?? 0 }

    /// Called once per frame from `WorkspaceWindow.update()`; returns true if another tick is needed.
    func update() -> Bool {
        guard let store else { return false }
        var active = false

        let count = store.lineCount
        let pct = Int((store.indexingProgress * 100).rounded())
        if count != lastIndexedCount || pct != lastProgressPercent {
            lastIndexedCount = count
            lastProgressPercent = pct
            updateStatusText()
            if !isFilterActive { reloadList() }
        }
        if !store.isFullyIndexed { active = true }

        // Check background filter job.
        if let job = filterJob {
            if let ready = job.result.withLock({ $0 }) {
                filterJob = nil
                filteredLines = ready
                filterCountLabel.string = L("\(ready.count) match\(ready.count == 1 ? "" : "es")")
                reloadList()
                setNeedsLayout()
            } else {
                let p = Int((job.progress.withLock { $0 } * 100).rounded())
                filterCountLabel.string = L("Filtering \(p)%…")
                active = true
            }
        }

        // Tail mode: poll for appended bytes every 0.5s.
        if tailToggle.isOn, store.isFullyIndexed, Date().timeIntervalSince(lastTailPoll) >= 0.5 {
            lastTailPoll = Date()
            let wasAtBottom = isNearBottom()
            if store.pollAppendedData() {
                lastIndexedCount = store.lineCount
                updateStatusText()
                if isFilterActive {
                    startFilter()
                } else {
                    reloadList()
                    if wasAtBottom { scrollToEnd() }
                }
            }
            active = true
        }
        if tailToggle.isOn, store.isFullyIndexed { Widget.requestAnimationTick(at: lastTailPoll.addingTimeInterval(0.5)) }
        return active
    }

    func scrollToEnd() {
        let total = displayedRowCount
        guard total > 0 else { return }
        list.scrollToRow(total - 1, margin: rowHeight)
    }

    private func isNearBottom() -> Bool {
        let contentH = CGFloat(displayedRowCount) * rowHeight
        return list.contentOffset.y + list.bounds.height >= contentH - rowHeight * 3
    }

    private var displayedRowCount: Int {
        if let filteredLines { return filteredLines.count }
        return store?.lineCount ?? 0
    }

    private func startFilter() {
        filterJob?.cancelled.store(true, ordering: .relaxed)
        filterJob = nil
        let query = filterField.text
        guard !query.isEmpty else {
            clearFilter()
            return
        }
        guard let store else { return }
        let isRegex = regexToggle.isOn
        let job = FilterJob()
        filterJob = job
        filterCountLabel.string = L("Filtering 0%…")
        setNeedsLayout()
        let wake = self.wake
        bgQueue.async {
            let matches = store.filterLines(
                query: query,
                isRegex: isRegex,
                caseSensitive: false,
                cancelled: { job.cancelled.load(ordering: .relaxed) },
                onProgress: { p in
                    job.progress.withLock { $0 = p }
                    wake()
                }
            )
            guard !job.cancelled.load(ordering: .relaxed) else { return }
            job.result.withLock { $0 = matches }
            wake()
        }
    }

    private func clearFilter() {
        filterJob?.cancelled.store(true, ordering: .relaxed)
        filterJob = nil
        filterField.text = ""
        filteredLines = nil
        filterCountLabel.string = ""
        reloadList()
        setNeedsLayout()
    }

    private func reloadList() {
        let count = displayedRowCount
        list.reloadData(itemCount: count) { [weak self] rowIndex in
            guard let self, let store = self.store else { return Widget() }
            let sourceLine: Int
            if let filtered = self.filteredLines {
                guard filtered.indices.contains(rowIndex) else { return Widget() }
                sourceLine = filtered[rowIndex]
            } else {
                sourceLine = rowIndex
            }
            let text = store.line(at: sourceLine)
            return LargeFileRow(
                renderer: self.monoRenderer,
                lineNumber: sourceLine + 1,
                text: text,
                level: LogLevel.detect(in: text),
                fontSize: self.fontSize,
                isSelected: self.selectedRow == rowIndex
            ) { [weak self] in
                self?.selectedRow = rowIndex
                self?.list.reloadData()
            }
        }
    }

    private func updateStatusText() {
        let sizeStr = Self.formatBytes(store?.totalFileBytes ?? UInt64(max(0, fileSizeBytes)))
        let linesStr = Self.formatCount(store?.lineCount ?? 0)
        if let store, !store.isFullyIndexed {
            let pct = Int((store.indexingProgress * 100).rounded())
            statusLabel.string = L("Read-Only · \(sizeStr) · Indexing \(pct)% (\(linesStr) lines)")
        } else {
            statusLabel.string = L("Read-Only · \(sizeStr) · \(linesStr) lines")
        }
        setNeedsLayout()
    }

    private static func formatBytes(_ bytes: UInt64) -> String {
        if bytes >= 1_073_741_824 {
            return String(format: "%.2f GB", Double(bytes) / 1_073_741_824.0)
        }
        if bytes >= 1_048_576 {
            return String(format: "%.1f MB", Double(bytes) / 1_048_576.0)
        }
        return "\(bytes / 1024) KB"
    }

    private static func formatCount(_ count: Int) -> String {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        return f.string(from: NSNumber(value: count)) ?? "\(count)"
    }

    override func layoutSubviews() {
        let palette = ChillPalette.of(theme)
        let barH: CGFloat = 38
        toolbarBg.frame = CGRect(x: 0, y: 0, width: bounds.width, height: barH)
        toolbarBg.color = palette.islandAlt
        toolbarDivider.frame = CGRect(x: 0, y: barH, width: bounds.width, height: 1)

        let filterW: CGFloat = min(280, max(140, bounds.width * 0.28))
        filterField.frame = CGRect(x: 10, y: 6, width: filterW, height: 26)
        filterField.layout()

        regexToggle.frame = CGRect(x: filterField.frame.maxX + 6, y: 7, width: 28, height: 24)
        regexToggle.layout()

        clearFilterBtn.frame = CGRect(x: regexToggle.frame.maxX + 4, y: 8, width: 22, height: 22)
        clearFilterBtn.layout()

        let tailW: CGFloat = 44
        tailToggle.frame = CGRect(x: clearFilterBtn.frame.maxX + 10, y: 7, width: tailW, height: 24)
        tailToggle.layout()

        let countSize = filterCountLabel.layoutSize(CGSize(width: 150, height: 20))
        filterCountLabel.frame = CGRect(x: tailToggle.frame.maxX + 10, y: 10, width: countSize.width, height: 18)
        filterCountLabel.layout()

        let statusSize = statusLabel.layoutSize(CGSize(width: 340, height: 20))
        statusLabel.frame = CGRect(x: max(filterCountLabel.frame.maxX + 12, bounds.width - statusSize.width - 12),
                                   y: 10, width: statusSize.width, height: 18)
        statusLabel.layout()

        list.frame = CGRect(x: 0, y: barH + 1, width: bounds.width, height: max(0, bounds.height - barH - 1))
        list.layout()
    }
}

private final class LargeFileRow: Widget {
    private let bg = RectangleWidget()
    private let numLabel: TextWidget
    private let textLabel: TextWidget
    private let level: LogLevel?
    private let isSelected: Bool
    private let onSelect: () -> Void

    init(renderer: TextRenderer, lineNumber: Int, text: String, level: LogLevel?,
         fontSize: Float, isSelected: Bool, onSelect: @escaping () -> Void) {
        self.level = level
        self.isSelected = isSelected
        self.onSelect = onSelect
        self.numLabel = TextWidget(textRenderer: renderer)
        self.textLabel = TextWidget(textRenderer: renderer)
        super.init()
        bg.isHitTestVisible = false
        numLabel.isHitTestVisible = false
        textLabel.isHitTestVisible = false
        numLabel.fontSize = max(10, fontSize - 1)
        numLabel.string = "\(lineNumber)"
        textLabel.fontSize = fontSize
        textLabel.string = text
        addChild(bg)
        addChild(numLabel)
        addChild(textLabel)
    }

    override func layoutSubviews() {
        let palette = ChillPalette.of(theme)
        bg.frame = bounds
        if isSelected {
            bg.color = palette.selectionActive
        } else if level == .error {
            var tint = palette.danger
            tint.w = 0.08
            bg.color = tint
        } else if level == .warn {
            var tint = palette.warning
            tint.w = 0.08
            bg.color = tint
        } else {
            bg.color = .zero
        }

        let gutterW: CGFloat = 76
        numLabel.color = palette.lineNumber
        let nSize = numLabel.layoutSize(CGSize(width: gutterW - 8, height: bounds.height))
        numLabel.frame = CGRect(x: max(4, gutterW - nSize.width - 10), y: (bounds.height - nSize.height) / 2,
                                width: nSize.width, height: nSize.height)
        numLabel.layout()

        textLabel.color = switch level {
        case .error: palette.danger
        case .warn: palette.warning
        case .info: palette.info
        case .debug: palette.textMuted
        case nil: palette.text
        }
        let tSize = textLabel.layoutSize(CGSize(width: CGFloat.greatestFiniteMagnitude, height: bounds.height))
        textLabel.frame = CGRect(x: gutterW + 6, y: (bounds.height - tSize.height) / 2,
                                 width: max(tSize.width, bounds.width - gutterW - 6), height: bounds.height)
        textLabel.layout()
    }

    override func touchBegan(at localPoint: CGPoint) -> Bool {
        onSelect()
        return true
    }
}
