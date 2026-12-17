import AlloyApp
import ChillItCore
import Foundation

final class DBResultGrid: Widget, KeyInputReceiver {
    var onCopy: (String) -> Void = { _ in }
    var onExport: (String, Data) -> Void = { _, _ in }
    var onMessage: (String) -> Void = { _ in }
    var onApply: (([DBRowChange]) -> Void)?
    var editableTable: DBTable?
    var hasPendingEdits: Bool { !data.pending.isEmpty || applying }

    private(set) var data = DBGridData()
    private(set) var offsets: [CGFloat] = [0]
    private var widths: [CGFloat] = []
    private var page = 0
    private var anchor: (row: Int, column: Int)?
    private var cursorCell: (row: Int, column: Int)?
    private var applying = false
    private var inspecting = false
    private var reviewing = false
    private var confirmingCSV = false
    private let header = ScrollViewWidget()
    private let body = ScrollViewWidget()
    private let headerCanvas: DBGridCanvas
    private let canvas: DBGridCanvas
    private let filter: TextField
    private let count: Label
    private let back: TextButton
    private let next: TextButton
    private let copy: TextButton
    private let csv: TextButton
    private let json: TextButton
    private let add: IconButton
    private let edit: IconButton
    private let delete: IconButton
    private let apply: TextButton
    private let discard: IconButton
    private let editorRing = RectangleWidget()
    private let editorBg = RectangleWidget()
    private let actionBorder = RectangleWidget()
    private let actionBar = RectangleWidget()
    private let value: InlineCellField
    private let save: IconButton
    private let setNull: TextButton
    private let revert: IconButton
    private let close: IconButton
    private var editingOriginal: String?
    private let prompt: Label
    private let confirm: TextButton
    private let empty: Label
    private let tools = ScrollViewWidget()
    private let strip = GridStrip()

    private var canEdit: Bool {
        guard let table = editableTable, onApply != nil, !data.lossy, !applying else { return false }
        return table.columns.map(\.name) == data.columns && DBGridEdits.supports(table)
    }

    var pageRows: Range<Int> {
        let start = min(page * DBGridData.pageSize, data.visible.count)
        return start..<min(start + DBGridData.pageSize, data.visible.count)
    }

    var selectedRows: Range<Int> {
        guard let anchor, let cursorCell else { return 0..<0 }
        return min(anchor.row, cursorCell.row)..<(max(anchor.row, cursorCell.row) + 1)
    }

    var selectedColumns: Range<Int> {
        guard let anchor, let cursorCell else { return 0..<0 }
        return min(anchor.column, cursorCell.column)..<(max(anchor.column, cursorCell.column) + 1)
    }

    init(renderer: TextRenderer) {
        headerCanvas = DBGridCanvas(renderer, header: true)
        canvas = DBGridCanvas(renderer, header: false)
        filter = TextField(textRenderer: renderer, placeholder: L("Filter loaded rows"))
        count = Label(renderer, size: 12, role: .secondary)
        back = TextButton(renderer, "‹") {}
        next = TextButton(renderer, "›") {}
        copy = TextButton(renderer, L("Copy")) {}
        csv = TextButton(renderer, "CSV") {}
        json = TextButton(renderer, "JSON") {}
        add = IconButton(.plus, side: 24, accessibility: L("Insert row")) {}
        edit = IconButton(.pencil, side: 24, accessibility: L("Edit cell")) {}
        delete = IconButton(.trash, side: 24, accessibility: L("Delete row")) {}
        apply = TextButton(renderer, L("Apply")) {}
        discard = IconButton(.close, side: 24, accessibility: L("Discard all row changes")) {}
        value = InlineCellField(textRenderer: renderer)
        save = IconButton(.check, side: 22, iconSize: 13, accessibility: L("Stage value")) {}
        setNull = TextButton(renderer, "NULL") {}
        revert = IconButton(.refresh, side: 22, iconSize: 13, accessibility: L("Revert cell")) {}
        close = IconButton(.close, side: 22, iconSize: 12, accessibility: L("Cancel")) {}
        prompt = Label(renderer, size: 12, role: .warning)
        confirm = TextButton(renderer, L("Confirm")) {}
        empty = Label(renderer, L("No rows"), size: 12, role: .muted)
        super.init()
        clipsToBounds = true
        canvas.grid = self
        headerCanvas.grid = self
        header.axes = .horizontal
        header.showsHorizontalIndicator = false
        header.setContent(headerCanvas)
        body.axes = .both
        body.setContent(canvas)
        body.onContentOffsetChange = { [weak self] offset in
            guard let self else { return }
            if self.header.contentOffset.x != offset.x {
                self.header.contentOffset = CGPoint(x: offset.x, y: 0)
                self.header.setNeedsLayout()
            }
            if self.inspecting { self.setNeedsLayout() }
        }
        tools.axes = .horizontal
        tools.setContent(strip)
        empty.isHitTestVisible = false
        for bg in [editorRing, editorBg, actionBorder, actionBar] { bg.isHitTestVisible = false }
        for view in [tools, header, body, empty, editorRing, editorBg, value, actionBorder, actionBar, save, setNull, revert, close, prompt, confirm] as [Widget] { addChild(view) }
        for view in [filter, count, back, next, copy, csv, json, add, edit, delete, apply, discard] as [Widget] {
            strip.addChild(view)
        }
        back.accessibilityLabel = L("Previous page")
        next.accessibilityLabel = L("Next page")
        copy.hoverHint = L("Copy selected cells or all filtered rows with headers")
        csv.hoverHint = L("Export selection or filtered rows")
        json.hoverHint = csv.hoverHint
        count.hoverHint = L("Sorting and filtering use loaded rows only")
        value.fontSize = 12
        value.onCommit = { [weak self] in
            guard let self else { return }
            if self.canEdit { self.stage(self.value.text) }
            else { self.dismissInspector(refocusGrid: true) }
        }
        value.onCancel = { [weak self] in self?.dismissInspector(refocusGrid: true) }
        value.onTab = { [weak self] backward in
            guard let self else { return }
            if self.canEdit { self.stage(self.value.text) }
            else { self.dismissInspector(refocusGrid: true) }
            self.move(backward ? -1 : 1, 0)
            if self.canEdit { self.inspectCell() }
        }
        filter.onChange = { [weak self] text in
            self?.data.setFilter(text)
            self?.resetPage()
        }
        back.onPress = { [weak self] in self?.turnPage(-1) }
        next.onPress = { [weak self] in self?.turnPage(1) }
        copy.onPress = { [weak self] in self?.output(.tsv, headers: true) }
        json.onPress = { [weak self] in self?.output(.json) }
        csv.onPress = { [weak self] in self?.startReview(csv: true) }
        add.onPress = { [weak self] in self?.insertRow() }
        edit.onPress = { [weak self] in self?.inspectCell() }
        delete.onPress = { [weak self] in self?.deleteRow() }
        save.onPress = { [weak self] in
            guard let self else { return }
            self.stage(self.value.text)
        }
        setNull.onPress = { [weak self] in self?.stage(nil) }
        revert.onPress = { [weak self] in self?.revertCell() }
        apply.onPress = { [weak self] in self?.startReview(csv: false) }
        confirm.onPress = { [weak self] in self?.confirmReview() }
        close.onPress = { [weak self] in self?.dismissInspector(refocusGrid: true) }
        discard.onPress = { [weak self] in
            self?.data.discard()
            self?.resetPage()
        }
    }

    func show(_ result: DBResult) {
        applying = false
        data = DBGridData(result)
        filter.text = ""
        widths = data.columns.indices.map { col in
            let sample = data.visible.prefix(20).map { data.row($0)[col]?.prefix(40).count ?? 4 }.max() ?? 4
            let chars = max(sample, data.columns[col].prefix(40).count + 2)
            return CGFloat(min(280, max(90, 24 + 8 * chars)))
        }
        updateOffsets()
        body.contentOffset = .zero
        resetPage()
    }

    private func updateOffsets() {
        offsets = [0]
        for width in widths { offsets.append((offsets.last ?? 0) + width) }
        canvas.setNeedsLayout()
        headerCanvas.setNeedsLayout()
    }

    func resize(_ index: Int, width: CGFloat) {
        widths[index] = min(1200, max(64, width.rounded()))
        updateOffsets()
    }

    func sort(_ column: Int) {
        data.toggleSort(column)
        resetPage()
    }

    private func turnPage(_ delta: Int) {
        let last = max(0, data.visible.count - 1) / DBGridData.pageSize
        resetPage(min(last, max(0, page + delta)))
    }

    private func resetPage(_ number: Int = 0) {
        page = number
        anchor = nil
        cursorCell = nil
        dismissInspector()
        body.contentOffset = CGPoint(x: body.contentOffset.x, y: 0)
        canvas.setNeedsLayout()
    }

    func select(_ index: Int, _ col: Int, extend: Bool) {
        guard pageRows.contains(index), data.columns.indices.contains(col) else { return }
        if inspecting, let prev = cursorCell, (prev.row != index || prev.column != col),
           canEdit, data.pending[data.visible[prev.row]]?.kind != .delete,
           value.text != (editingOriginal ?? "") {
            _ = data.stage(value.text, row: data.visible[prev.row], column: prev.column)
        }
        dismissInspector()
        cursorCell = (index, col)
        if !extend || anchor == nil { anchor = cursorCell }
        resolvedInputHandler?.becomeFirstResponder(self)
        setNeedsLayout()
    }

    private func output(_ format: DBGridData.ExportFormat, headers: Bool = true) {
        let rows = selectedRows.isEmpty ? data.visible : Array(data.visible[selectedRows])
        let columns = selectedColumns.isEmpty ? data.columns.indices : selectedColumns
        do {
            if format == .tsv, !headers, rows.count == 1, columns.count == 1 {
                onCopy(data.row(rows[0])[columns.lowerBound] ?? "NULL")
                return
            }
            let bytes = try data.export(format, ids: rows, fields: columns, headers: headers)
            if format == .tsv {
                onCopy(String(decoding: bytes, as: UTF8.self))
            } else {
                onExport(format == .csv ? "result.csv" : "result.json", bytes)
            }
        } catch { onMessage(error.localizedDescription) }
    }

    private func dismissInspector(refocusGrid: Bool = false) {
        let wasFocused = resolvedInputHandler?.focusedWidget === value
        inspecting = false
        reviewing = false
        editingOriginal = nil
        value.text = ""
        if wasFocused {
            if refocusGrid { resolvedInputHandler?.becomeFirstResponder(self) }
            else { resolvedInputHandler?.resignFirstResponder() }
        }
        setNeedsLayout()
    }

    func inspectCell(typing char: Character? = nil) {
        guard let cell = cursorCell else { return }
        dismissInspector()
        inspecting = true
        let text = data.row(data.visible[cell.row])[cell.column]
        editingOriginal = text
        let multiline = char == nil && ((text?.contains("\n") == true) || ((text?.count ?? 0) > 80))
        value.isMultiline = multiline
        value.placeholder = text == nil ? "NULL" : "''"
        value.text = char.map(String.init) ?? (text ?? "")
        resolvedInputHandler?.becomeFirstResponder(value)
        if char == nil { value.selectAll() }
        setNeedsLayout()
    }

    private func stage(_ text: String?) {
        guard canEdit, let cell = cursorCell else { return }
        let id = data.visible[cell.row]
        if data.stage(text, row: id, column: cell.column) { dismissInspector(refocusGrid: true) }
        else { onMessage(L("Cannot stage this value")) }
    }

    private func revertCell() {
        guard canEdit, let cell = cursorCell else { return }
        let id = data.visible[cell.row]
        if let staged = data.pending[id], staged.kind == .update {
            _ = data.stage(staged.original[cell.column], row: id, column: cell.column)
        }
        dismissInspector(refocusGrid: true)
    }

    private func insertRow() {
        guard canEdit else { return }
        guard data.insert() != nil else { onMessage(L("Loaded row limit reached")); return }
        let index = data.visible.count - 1
        resetPage(index / DBGridData.pageSize)
        select(index, 0, extend: false)
        body.layout()
        body.contentOffset = CGPoint(x: 0, y: body.effectiveContentHeight)
        inspectCell()
    }

    private func deleteRow() {
        guard canEdit, let cell = cursorCell else { return }
        data.delete(data.visible[cell.row])
        turnPage(0)
    }

    private func startReview(csv: Bool) {
        dismissInspector()
        reviewing = true
        confirmingCSV = csv
        if csv {
            prompt.string = L("CSV may contain spreadsheet formulas. Export anyway?")
        } else {
            let counts = Dictionary(grouping: data.changes, by: \.kind)
            prompt.string = "INSERT \(counts[.insert]?.count ?? 0)   UPDATE \(counts[.update]?.count ?? 0)   DELETE \(counts[.delete]?.count ?? 0)"
        }
        setNeedsLayout()
    }

    private func confirmReview() {
        guard reviewing else { return }
        dismissInspector()
        if confirmingCSV { output(.csv) }
        else if canEdit && !data.pending.isEmpty {
            applying = true
            onApply?(data.changes)
        }
    }

    func endApplying(success: Bool) {
        applying = false
        if success { data.discard(); resetPage() }
        setNeedsLayout()
    }

    override func layoutSubviews() {
        guard !bounds.isEmpty else { return }
        let toolbar: CGFloat = 35
        let h = DBGridCanvas.rowHeight
        let reviewBar: CGFloat = reviewing ? 34 : 0
        let y = bounds.height - reviewBar
        tools.frame = CGRect(x: 0, y: 0, width: bounds.width, height: toolbar)
        layoutToolbar()
        tools.layout()
        header.frame = CGRect(x: 0, y: toolbar, width: bounds.width, height: h)
        body.frame = CGRect(x: 0, y: toolbar + h, width: bounds.width, height: max(0, y - toolbar - h))
        body.layout()
        header.contentOffset = CGPoint(x: body.contentOffset.x, y: 0)
        header.layout()
        empty.frame = data.visible.isEmpty ? body.frame.insetBy(dx: 10, dy: 0) : .zero
        empty.layout()

        for view in [prompt, close, confirm, setNull, revert, value, save, editorRing, editorBg, actionBorder, actionBar] as [Widget] {
            view.frame = .zero
        }
        if reviewing {
            close.frame = CGRect(x: bounds.width - 28, y: y + 5, width: 22, height: 22)
            close.layout()
            let w = confirm.sizeThatFits(bounds.size).width
            confirm.frame = CGRect(x: close.frame.minX - w - 4, y: y + 4, width: w, height: 24)
            confirm.layout()
            prompt.frame = CGRect(x: 8, y: y, width: max(0, confirm.frame.minX - 12), height: reviewBar)
            prompt.layout()
        } else if inspecting, let cell = cursorCell,
                  pageRows.contains(cell.row), data.columns.indices.contains(cell.column) {
            let palette = ChillPalette.of(theme)
            let rawX = body.frame.minX + offsets[cell.column] - body.contentOffset.x
            let rawY = body.frame.minY + CGFloat(cell.row - pageRows.lowerBound) * h - body.contentOffset.y
            let cellW = offsets[cell.column + 1] - offsets[cell.column]
            let boxW = min(max(cellW, value.isMultiline ? 280 : 140), max(80, bounds.width - 12))
            let boxH: CGFloat = value.isMultiline ? min(96, max(54, body.bounds.height * 0.4)) : max(h + 2, 28)
            let boxX = min(max(4, rawX), max(4, bounds.width - boxW - 4))
            let boxY = min(max(body.frame.minY, rawY - 1), max(body.frame.minY, bounds.height - boxH - 4))

            editorRing.cornerRadius = 5
            editorRing.color = palette.accent
            editorRing.frame = CGRect(x: boxX - 1.5, y: boxY - 1.5, width: boxW + 3, height: boxH + 3)
            editorBg.cornerRadius = 4
            editorBg.color = palette.island
            editorBg.frame = CGRect(x: boxX, y: boxY, width: boxW, height: boxH)
            value.frame = CGRect(x: boxX, y: boxY, width: boxW, height: boxH)
            value.layout()

            let rowID = data.visible[cell.row]
            let staged = data.pending[rowID]
            let editable = canEdit && staged?.kind != .delete
            let canRevert = editable && staged?.kind == .update && staged?.original[cell.column] != data.row(rowID)[cell.column]
            var barButtons: [(Widget, CGFloat)] = []
            if editable {
                save.iconTint = palette.success
                barButtons.append((save, 22))
                barButtons.append((setNull, 44))
                if canRevert { barButtons.append((revert, 22)) }
            }
            barButtons.append((close, 22))
            let barW = barButtons.reduce(CGFloat(8)) { $0 + $1.1 + 4 }
            let barH: CGFloat = 28
            let barX = min(max(4, boxX), max(4, bounds.width - barW - 4))
            let fitsBelow = boxY + boxH + 4 + barH <= bounds.height - 2
            let barY = fitsBelow ? (boxY + boxH + 4) : max(toolbar + 2, boxY - barH - 4)

            actionBorder.cornerRadius = 6
            actionBorder.color = palette.border
            actionBorder.frame = CGRect(x: barX, y: barY, width: barW, height: barH)
            actionBar.cornerRadius = 5
            actionBar.color = palette.island
            actionBar.frame = actionBorder.frame.insetBy(dx: 1, dy: 1)

            var bx = barX + 5
            for (btn, bw) in barButtons {
                btn.frame = CGRect(x: bx, y: barY + 3, width: bw, height: 22)
                btn.layout()
                bx += bw + 4
            }
        }
    }

    private func layoutToolbar() {
        var x: CGFloat = 6
        func place(_ item: Widget, width: CGFloat = 24, enabled: Bool = true) {
            item.frame = CGRect(x: x, y: 4, width: width, height: 24)
            item.isEnabled = enabled
            item.layout()
            x += width + 4
        }
        let hasRows = !data.visible.isEmpty
        let range = pageRows
        let total = data.visible.count
        let pages = total > DBGridData.pageSize
        let suffix = (data.truncated ? "+" : "") + (data.lossy ? "  ≈" : "")
        count.string = (pages ? "\(range.lowerBound + 1)–\(range.upperBound) / " : "") + "\(total)" + suffix
        count.role = data.truncated || data.lossy ? .warning : .secondary
        count.hoverHint = data.lossy ? L("Preview contains shortened values") : L("Sorting and filtering use loaded rows only")
        place(filter, width: max(108, min(220, bounds.width * 0.23)))
        place(count, width: ceil(count.width(of: count.string)) + 4)
        for item in [back, next, add, edit, delete, apply, discard] as [Widget] { item.frame = .zero }
        if pages {
            place(back, width: 30, enabled: range.lowerBound > 0)
            place(next, width: 30, enabled: range.upperBound < total)
        }
        if canEdit {
            let selected = selectedRows.count == 1
            place(add)
            place(edit, enabled: selected && selectedColumns.count == 1)
            place(delete, enabled: selected)
        }
        if hasPendingEdits {
            let caption = L("Apply") + " (\(data.pending.count))"
            if apply.title != caption { apply.title = caption }
            place(apply, width: apply.sizeThatFits(bounds.size).width, enabled: canEdit && !reviewing)
            place(discard, enabled: !applying)
        }
        for button in [copy, csv, json] {
            place(button, width: button.sizeThatFits(bounds.size).width, enabled: hasRows)
        }
        if strip.width != x { strip.width = x; strip.setNeedsLayoutLocally() }
    }

    var isMultiline: Bool { false }
    func insertCharacter(_ char: Character) {
        if canEdit, cursorCell != nil, !char.isNewline {
            inspectCell(typing: char)
        }
    }
    func deleteBackward() {}
    func moveCursor(by delta: Int) { move(delta, 0) }
    func moveCursorUp() { move(0, -1) }
    func moveCursorDown() { move(0, 1) }
    func submit() { inspectCell() }

    private func move(_ dx: Int, _ dy: Int, extend: Bool = false) {
        guard let cell = cursorCell else { return }
        let col = cell.column + dx, row = cell.row + dy
        guard pageRows.contains(row), data.columns.indices.contains(col) else { return }
        select(row, col, extend: extend)
        let h = DBGridCanvas.rowHeight
        let y = CGFloat(row - pageRows.lowerBound) * h
        var offset = body.contentOffset
        offset.x = min(offsets[col], max(offset.x, offsets[col + 1] - body.bounds.width + 8))
        offset.y = min(y, max(offset.y, y + h - body.bounds.height + 8))
        body.contentOffset = offset
        body.setNeedsLayout()
    }

    func handleKey(_ event: KeyEvent) -> Bool {
        guard event.phase == .down else { return false }
        let shift = event.modifiers.contains(.shift)
        if event.modifiers.contains(.primary) {
            switch event.physicalKey {
            case .character("c"): output(.tsv, headers: shift)
            case .character("a"):
                guard !pageRows.isEmpty, !data.columns.isEmpty else { return false }
                anchor = (pageRows.lowerBound, 0)
                cursorCell = (pageRows.upperBound - 1, data.columns.count - 1)
                setNeedsLayout()
            default: return false
            }
            return true
        }
        switch event.key {
        case .left: move(-1, 0, extend: shift)
        case .right: move(1, 0, extend: shift)
        case .up: move(0, -1, extend: shift)
        case .down: move(0, 1, extend: shift)
        case .pageUp: turnPage(-1)
        case .pageDown: turnPage(1)
        case .escape: anchor = nil; cursorCell = nil; dismissInspector()
        case .return, .f2: inspectCell()
        default: return false
        }
        return true
    }
}

private final class GridStrip: Widget {
    var width: CGFloat = 0
    override func sizeThatFits(_ proposed: CGSize) -> CGSize { CGSize(width: width, height: 32) }
}

private final class InlineCellField: TextField {
    var onCommit: () -> Void = {}
    var onCancel: () -> Void = {}
    var onTab: (Bool) -> Void = { _ in }

    override func handleKey(_ event: KeyEvent) -> Bool {
        guard event.phase == .down else { return super.handleKey(event) }
        switch event.key {
        case .escape:
            onCancel()
            return true
        case .return:
            if !isMultiline || event.modifiers.contains(.primary) {
                onCommit()
                return true
            }
        case .tab:
            onTab(event.modifiers.contains(.shift))
            return true
        default:
            break
        }
        return super.handleKey(event)
    }
}
