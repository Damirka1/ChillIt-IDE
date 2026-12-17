import AlloyApp
import ChillItCore
import Foundation

/// ScrollViewWidget supplies the drawing scissor. Materialize only the cells
/// intersecting that viewport, even when the result has hundreds of columns.
final class DBGridCanvas: Widget {
    static let rowHeight: CGFloat = 26
    weak var grid: DBResultGrid?
    private let header: Bool
    private let renderer: TextRenderer
    private var cells: [GridCell] = []
    private var resize: (index: Int, origin: CGFloat, width: CGFloat)?

    init(_ renderer: TextRenderer, header: Bool) {
        self.renderer = renderer
        self.header = header
        super.init()
        clipsToBounds = true
    }

    override func sizeThatFits(_ proposed: CGSize) -> CGSize {
        guard let grid else { return .zero }
        let height = header ? 1 : grid.pageRows.count
        return CGSize(width: (grid.offsets.last ?? 0) + 10, height: Self.rowHeight * CGFloat(height) + (header ? 0 : 10))
    }

    override func layoutSubviews() {
        guard let grid, let viewport = parent else { return }
        let h = Self.rowHeight
        let start = header ? 0 : max(0, Int(floor(-frame.minY / h)))
        let end = header ? 1 : min(grid.pageRows.count, Int(ceil((viewport.bounds.height - frame.minY) / h)))
        let palette = ChillPalette.of(theme)
        var used = 0
        if start < end {
            for col in grid.data.columns.indices {
                let x = grid.offsets[col]
                guard x < viewport.bounds.width - frame.minX else { break }
                guard grid.offsets[col + 1] > -frame.minX else { continue }
                let width = grid.offsets[col + 1] - x
                for line in start..<end {
                    if used == cells.count {
                        let cell = GridCell(renderer)
                        cells.append(cell)
                        addChild(cell)
                    }
                    let cell = cells[used]
                    used += 1
                    cell.frame = CGRect(x: x, y: CGFloat(line) * h, width: width, height: h)
                    if header {
                        let arrow = grid.data.sortIndex == col ? (grid.data.descending ? "↓  " : "↑  ") : ""
                        cell.show(arrow + grid.data.columns[col], role: arrow.isEmpty ? .secondary : .accent,
                                  fill: palette.islandAlt, line: palette.border)
                    } else {
                        let index = grid.pageRows.lowerBound + line
                        let id = grid.data.visible[index]
                        let value = grid.data.row(id)[col]
                        let staged = grid.data.pending[id]
                        let selected = grid.selectedRows.contains(index) && grid.selectedColumns.contains(col)
                        let fill = selected ? palette.selectionActive : (line.isMultiple(of: 2) ? palette.island : palette.islandAlt)
                        let role: Label.Role
                        if staged?.kind == .delete { role = .danger }
                        else if staged?.kind == .insert || (staged != nil && staged?.original[col] != value) { role = .accent }
                        else { role = value == nil || value?.isEmpty == true ? .muted : .primary }
                        let unspecified = staged?.kind == .insert && staged?.supplied?.contains(col) == false
                        let text = unspecified ? "DEFAULT" : (value.map { $0.isEmpty ? "''" : $0 } ?? "NULL")
                        let prefix = staged?.kind == .delete && col == 0 ? "− " : ""
                        cell.show(prefix + text, role: role, fill: fill, line: palette.border)
                    }
                }
            }
        }
        while cells.count > used { cells.removeLast().removeFromParent() }
    }

    private func column(_ x: CGFloat) -> Int? {
        guard x >= 0, let edge = grid?.offsets.firstIndex(where: { $0 > x }) else { return nil }
        return edge - 1
    }

    private func handle(_ x: CGFloat) -> Int? {
        guard header, let grid else { return nil }
        return grid.data.columns.indices.first { abs(grid.offsets[$0 + 1] - x) < 5 }
    }

    override var preventsScrollSteal: Bool { true }

    override func cursor(at point: CGPoint) -> UICursor? {
        if handle(point.x) != nil { return .resizeHorizontal }
        return header ? .pointingHand : .arrow
    }

    override func pointerDown(_ event: PointerEvent) -> Bool {
        guard event.button == .primary, let grid else { return false }
        let x = event.position.x
        if let i = handle(x) {
            resize = (i, x, grid.offsets[i + 1] - grid.offsets[i])
            return true
        }
        guard let col = column(x) else { return false }
        if header {
            grid.sort(col)
        } else {
            let line = grid.pageRows.lowerBound + Int(event.position.y / Self.rowHeight)
            grid.select(line, col, extend: event.modifiers.contains(.shift))
            if event.clickCount == 2 { grid.inspectCell() }
        }
        return true
    }

    override func touchMoved(at point: CGPoint) -> Bool {
        guard let grid else { return false }
        if let resize {
            grid.resize(resize.index, width: resize.width + point.x - resize.origin)
        } else if !header, let col = column(point.x) {
            grid.select(grid.pageRows.lowerBound + Int(point.y / Self.rowHeight), col, extend: true)
        }
        return true
    }

    override func touchCancelled() { resize = nil }
    override func touchEnded(at point: CGPoint) -> Bool { resize = nil; return true }
}

private final class GridCell: Widget {
    private let divider = RectangleWidget()
    private let background = RectangleWidget()
    private let label: Label
    private var previous = ""
    private var previousWidth: CGFloat = 0

    init(_ renderer: TextRenderer) {
        label = Label(renderer, size: 12)
        super.init()
        isHitTestVisible = false
        addChild(divider)
        addChild(background)
        addChild(label)
    }

    func show(_ text: String, role: Label.Role, fill: SIMD4<Float>, line: SIMD4<Float>) {
        divider.frame = bounds
        divider.color = line
        background.frame = CGRect(x: 0, y: 0, width: bounds.width - 1, height: bounds.height - 1)
        background.color = fill
        label.role = role
        label.frame = CGRect(x: 8, y: 0, width: bounds.width - 16, height: bounds.height)
        if previousWidth != label.frame.width || previous != text {
            previous = text
            previousWidth = label.frame.width
            let sample = String(text.prefix(256)).replacingOccurrences(of: "\r", with: " ")
                .replacingOccurrences(of: "\n", with: " ↵ ").replacingOccurrences(of: "\t", with: "  ")
            label.setString(sample, truncatingTo: previousWidth)
        }
        if label.needsLayout { label.layout() }
    }
}
