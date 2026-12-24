import AlloyApp
import ChillItCore
import Foundation

/// Sizes of the text in a chat: roomy in the middle of the window, tight in the side panel.
struct ChatMetrics: Equatable {
    var text: Float
    var code: Float
    var line: CGFloat
    var codeLine: CGFloat
    /// Between paragraphs, and between the items of a list.
    var gap: CGFloat
    var itemGap: CGFloat
    /// How far the text of a list item is from its marker's edge.
    var indent: CGFloat
    var headings: [Float]

    static let panel = ChatMetrics(text: 13, code: 12, line: 19, codeLine: 18, gap: 9, itemGap: 4, indent: 18, headings: [16, 15, 14])
    static let wide = ChatMetrics(text: 14, code: 12.5, line: 23, codeLine: 20, gap: 13, itemGap: 6, indent: 24, headings: [20, 17, 15])
}

struct ChatFonts {
    let text: TextRenderer
    let strong: TextRenderer
    let code: TextRenderer
}

extension ChillPalette {
    var isDark: Bool { island == Self.dark.island }
    /// Behind code in a text, the titles of a table and options that are on.
    var chip: SIMD4<Float> { isDark ? islandAlt : frame }
}

/// Text in several fonts. Every part of a line in one font is a text widget of its own.
final class FlowText: Widget {
    enum Style: Equatable {
        case text, strong, muted, chip
        case code(SIMD4<Float>?)

        fileprivate var font: Int {
            switch self {
            case .text, .muted: 0
            case .strong: 1
            case .chip: 2
            case .code: 3
            }
        }
    }

    struct Span: Equatable {
        var text: String
        var style: Style
    }

    private var spans: [Span]
    private let fonts: ChatFonts
    private let size: Float
    private let codeSize: Float
    private let lineHeight: CGFloat
    private let hangs: Bool
    /// The last widths that were asked for: a parent measures and then places.
    private var flows: [(width: CGFloat, flow: TextFlow.Result)] = []
    private var pieces: [TextFlow.Piece] = []
    private var labels: [TextWidget] = []
    private var chips: [RectangleWidget] = []
    private let chipLayer = Widget()
    private var builtWidth: CGFloat?
    private var coloredDark: Bool?
    private static let chipPadding: CGFloat = 4

    /// With `hangs` the rest of a line that is too long stands further right than its beginning.
    init(_ spans: [Span], fonts: ChatFonts, size: Float, codeSize: Float, lineHeight: CGFloat, hangs: Bool = false) {
        self.spans = spans
        self.fonts = fonts
        self.size = size
        self.codeSize = codeSize
        self.lineHeight = lineHeight
        self.hangs = hangs
        super.init()
        isHitTestVisible = false
        chipLayer.isHitTestVisible = false
        addChild(chipLayer)
    }

    /// Other colors for the same text.
    func recolor(_ next: [Span]) {
        guard next != spans else { return }
        if next.map(\.text) != spans.map(\.text) || next.map(\.style.font) != spans.map(\.style.font) {
            flows = []
            builtWidth = nil
        }
        spans = next
        coloredDark = nil
    }

    private func font(_ index: Int) -> (renderer: TextRenderer, size: Float) {
        switch index {
        case 1: (fonts.strong, size)
        case 2, 3: (fonts.code, codeSize)
        default: (fonts.text, size)
        }
    }

    private func flow(_ width: CGFloat) -> TextFlow.Result {
        if let known = flows.first(where: { $0.width == width }) { return known.flow }
        let runs = spans.enumerated().map { TextFlow.Run($1.text, font: $1.style.font, tag: $0) }
        func measure(_ text: String, _ index: Int) -> Double {
            let (renderer, size) = font(index)
            return Double(renderer.measure(text).width) * Double(size) / Double(renderer.pointSize)
        }
        let flow = TextFlow.lines(runs, width: Double(width), hanging: hangs ? measure("    ", 3) : nil,
                                  padding: { $0 == 2 ? Double(Self.chipPadding) : 0 }, measure: measure)
        flows = flows.suffix(2) + [(width, flow)]
        return flow
    }

    /// How wide the text is when it may take up to `limit`.
    func naturalWidth(_ limit: CGFloat) -> CGFloat { min(limit, ceil(CGFloat(flow(limit).width)) + 1) }

    /// The least width that keeps every word whole.
    var minimumWidth: CGFloat { ceil(CGFloat(flow(4000).word)) + 1 }

    func height(_ width: CGFloat) -> CGFloat { CGFloat(flow(width).lines) * lineHeight }

    /// `separator` tells what stands between a piece and the one before it when they are copied.
    func texts(from key: Int) -> [SelectableText] {
        zip(pieces, labels).enumerated().map { index, part in
            SelectableText(widget: part.1, key: key + index, separator: index == 0 ? nil : String(repeating: "\n", count: part.0.breaks))
        }
    }

    override func sizeThatFits(_ proposed: CGSize) -> CGSize { CGSize(width: proposed.width, height: height(proposed.width)) }

    override func environmentDidChange() {
        super.environmentDidChange()
        setNeedsLayout()
    }

    override func layoutSubviews() {
        if builtWidth != bounds.width { build() }
        let palette = ChillPalette.of(theme)
        if coloredDark != palette.isDark { color(palette) }
    }

    private func build() {
        builtWidth = bounds.width
        coloredDark = nil
        pieces = flow(bounds.width).pieces
        while labels.count > pieces.count { labels.removeLast().removeFromParent() }
        while labels.count < pieces.count {
            let label = TextWidget(textRenderer: fonts.text)
            label.isHitTestVisible = false
            labels.append(label)
            addChild(label)
        }
        let padded = pieces.filter { $0.font == 2 }
        while chips.count > padded.count { chips.removeLast().removeFromParent() }
        while chips.count < padded.count {
            let chip = RectangleWidget()
            chips.append(chip)
            chipLayer.addChild(chip)
        }
        chipLayer.frame = bounds
        for (chip, piece) in zip(chips, padded) {
            let height = min(lineHeight - 2, (CGFloat(codeSize) * 1.55).rounded())
            chip.frame = CGRect(x: CGFloat(piece.x) - Self.chipPadding, y: CGFloat(piece.line) * lineHeight + ((lineHeight - height) / 2).rounded(),
                                width: CGFloat(piece.width) + 2 * Self.chipPadding, height: height)
            chip.cornerRadius = 4
        }
        // All fonts of a line stand on one baseline: a label centers its own capital letters.
        func capHeight(_ index: Int) -> CGFloat {
            let (renderer, size) = font(index)
            return renderer.capHeight * CGFloat(size) / renderer.pointSize
        }
        let base = capHeight(0)
        for (label, piece) in zip(labels, pieces) {
            let (renderer, size) = font(piece.font)
            label.textRenderer = renderer
            label.fontSize = size
            label.frame = CGRect(x: CGFloat(piece.x), y: CGFloat(piece.line) * lineHeight + (base - capHeight(piece.font)) / 2,
                                 width: ceil(CGFloat(piece.width)) + 1, height: lineHeight)
        }
    }

    private func color(_ palette: ChillPalette) {
        coloredDark = palette.isDark
        for chip in chips { chip.color = palette.chip }
        for (label, piece) in zip(labels, pieces) {
            label.spans = piece.runs.map { run in
                let color = switch spans[run.tag].style {
                case .text, .chip: palette.textHeading
                case .strong: palette.text
                case .muted: palette.textSecondary
                case .code(let color): color ?? palette.textHeading
                }
                return TextSpan(run.text, color: color)
            }
            label.layout()
        }
    }
}

/// Prose of a message: headings, paragraphs, lists, quotes and tables below each other. Blocks of code are separate widgets.
final class ChatProse: Widget {
    private enum Content {
        case text(FlowText)
        case table(ChatTable)

        var widget: Widget {
            switch self {
            case .text(let text): text
            case .table(let table): table
            }
        }
    }

    private struct Row {
        /// Which of the blocks it shows.
        let block: Int
        let content: Content
        let marker: Widget?
        let copiedMarker: String
        let indent: CGFloat
        let above: CGFloat
        let startsParagraph: Bool
    }

    private let fonts: ChatFonts
    private let metrics: ChatMetrics
    private var blocks: [AIMarkdown.Block] = []
    private var rows: [Row] = []

    init(fonts: ChatFonts, metrics: ChatMetrics) {
        self.fonts = fonts
        self.metrics = metrics
        super.init()
        isHitTestVisible = false
    }

    /// Text as it was typed.
    convenience init(plain text: String, fonts: ChatFonts, metrics: ChatMetrics) {
        self.init(fonts: fonts, metrics: metrics)
        let flow = FlowText([.init(text: text, style: .text)], fonts: fonts, size: metrics.text, codeSize: metrics.code, lineHeight: metrics.line)
        addChild(flow)
        rows = [Row(block: 0, content: .text(flow), marker: nil, copiedMarker: "", indent: 0, above: 0, startsParagraph: true)]
    }

    /// Shows Markdown. An answer grows at its end, so what comes before the first other block stays.
    func show(_ text: String) {
        let next = AIMarkdown.blocks(text)
        let same = zip(blocks, next).prefix { $0 == $1 }.count
        while let last = rows.last, last.block >= same {
            last.content.widget.removeFromParent()
            last.marker?.removeFromParent()
            rows.removeLast()
        }
        blocks = next
        for index in next.indices.dropFirst(same) { append(index) }
        setNeedsLayout()
    }

    private func append(_ index: Int) {
        let block = blocks[index], before = index > 0 ? blocks[index - 1] : nil
        var isItem = false, followsItem = false
        if case .listItem = block { isItem = true }
        let previous = before == .gap && index > 1 ? blocks[index - 2] : before
        if case .listItem? = previous { followsItem = true }
        var above = isItem && (followsItem || before != .gap) ? metrics.itemGap : metrics.gap
        if isItem, followsItem, before == .gap { above += 2 }
        if case .heading? = previous { above = (metrics.gap * 0.65).rounded() }

        func spans(_ runs: [AIMarkdown.Run], _ plain: FlowText.Style = .text) -> [FlowText.Span] {
            runs.map { run in
                switch run {
                case .plain(let text): .init(text: text, style: plain)
                case .strong(let text): .init(text: text, style: .strong)
                case .code(let text): .init(text: text, style: .chip)
                }
            }
        }
        func flow(_ spans: [FlowText.Span], size: Float? = nil) -> FlowText {
            let scale = CGFloat((size ?? metrics.text) / metrics.text)
            return FlowText(spans, fonts: fonts, size: size ?? metrics.text, codeSize: size.map { $0 - 1 } ?? metrics.code,
                            lineHeight: (metrics.line * scale).rounded())
        }
        var marker: Widget?, copied = "", indent: CGFloat = 0
        let content: Content
        switch block {
        case .gap: return
        case .heading(let level, let runs):
            content = .text(flow(spans(runs, .strong), size: metrics.headings[min(level, metrics.headings.count) - 1]))
            if previous != nil { above = (metrics.gap * 1.6).rounded() }
        case .paragraph(let runs): content = .text(flow(spans(runs)))
        case .listItem(let text, let level, let runs):
            content = .text(flow(spans(runs)))
            indent = CGFloat(level + 1) * metrics.indent
            copied = String(repeating: "  ", count: level) + text + " "
            marker = text == "•" ? RectangleWidget() : flow([.init(text: text, style: .muted)])
        case .quote(let runs):
            content = .text(flow(spans(runs, .muted)))
            indent = 14
            marker = RectangleWidget()
        case .table(let cells):
            content = .table(ChatTable(cells.enumerated().map { index, row in row.map { flow(spans($0, index == 0 ? .strong : .text)) } }))
        }
        addChild(content.widget)
        if let marker {
            marker.isHitTestVisible = false
            addChild(marker)
        }
        rows.append(Row(block: index, content: content, marker: marker, copiedMarker: copied, indent: indent, above: rows.isEmpty ? 0 : above,
                        startsParagraph: rows.isEmpty || before == .gap || !(isItem || followsItem)))
    }

    /// How wide the text is when it may take up to `limit`.
    func naturalWidth(_ limit: CGFloat) -> CGFloat {
        rows.map { row in
            if case .text(let text) = row.content { row.indent + text.naturalWidth(max(1, limit - row.indent)) } else { limit }
        }.max() ?? 0
    }

    func texts(from key: Int) -> [SelectableText] {
        var result: [SelectableText] = []
        for row in rows {
            var texts: [SelectableText]
            switch row.content {
            case .text(let text): texts = text.texts(from: key + result.count)
            case .table(let table): texts = table.texts(from: key + result.count)
            }
            if !texts.isEmpty {
                texts[0].prefix = row.copiedMarker
                texts[0].startsParagraph = row.startsParagraph
            }
            result += texts
        }
        return result
    }

    override func environmentDidChange() {
        super.environmentDidChange()
        setNeedsLayout()
    }

    private func height(_ row: Row, _ width: CGFloat) -> CGFloat {
        let room = max(40, width - row.indent)
        return switch row.content {
        case .text(let text): text.height(room)
        case .table(let table): table.height(room)
        }
    }

    override func sizeThatFits(_ proposed: CGSize) -> CGSize {
        CGSize(width: proposed.width, height: rows.reduce(0) { $0 + $1.above + height($1, proposed.width) })
    }

    override func layoutSubviews() {
        let palette = ChillPalette.of(theme)
        var y: CGFloat = 0
        for row in rows {
            y += row.above
            let height = height(row, bounds.width)
            row.content.widget.frame = CGRect(x: row.indent, y: y, width: max(40, bounds.width - row.indent), height: height)
            row.content.widget.layout()
            if let number = row.marker as? FlowText {
                let width = number.naturalWidth(60)
                number.frame = CGRect(x: max(0, row.indent - width - 6), y: y, width: width, height: metrics.line)
                number.layout()
            } else if let shape = row.marker as? RectangleWidget {
                if case .quote = blocks[row.block] {
                    shape.frame = CGRect(x: 0, y: y, width: 3, height: height)
                    shape.color = palette.border
                } else {
                    shape.frame = CGRect(x: row.indent - 15, y: y + ((metrics.line - 5) / 2).rounded(), width: 5, height: 5)
                    shape.color = palette.textSecondary
                }
                shape.cornerRadius = Float(shape.frame.width / 2)
            }
            y += height
        }
    }
}

/// A table of an answer. Columns take what their text needs and share the rest of the width when it is short.
private final class ChatTable: Widget {
    private let cells: [[FlowText]]
    private let border = RectangleWidget()
    private let fill = RectangleWidget()
    private let titles = RectangleWidget()
    private let titlesEnd = RectangleWidget()
    private let lines: [RectangleWidget]
    private static let side: CGFloat = 12
    private static let edge: CGFloat = 7

    init(_ cells: [[FlowText]]) {
        self.cells = cells
        lines = cells.dropFirst().map { _ in RectangleWidget() }
        super.init()
        isHitTestVisible = false
        for shape in [border, fill, titles, titlesEnd] + lines {
            shape.isHitTestVisible = false
            addChild(shape)
        }
        for cell in cells.joined() { addChild(cell) }
    }

    private func columns(_ width: CGFloat) -> [CGFloat] {
        let count = cells.first?.count ?? 0
        func widest(_ width: (FlowText) -> CGFloat) -> [Double] {
            (0..<count).map { column in Double((cells.map { width($0[column]) }.max() ?? 0) + 2 * Self.side) }
        }
        // The border takes a point at each side.
        return TextFlow.columns(natural: widest { $0.naturalWidth(4000) }, minimum: widest(\.minimumWidth), width: Double(width) - 2)
            .map { max(2 * Self.side + 10, CGFloat($0)) }
    }

    private func heights(_ columns: [CGFloat]) -> [CGFloat] {
        cells.map { row in (zip(row, columns).map { $0.height($1 - 2 * Self.side) }.max() ?? 0) + 2 * Self.edge }
    }

    func height(_ width: CGFloat) -> CGFloat { heights(columns(width)).reduce(CGFloat(cells.count) + 1, +) }

    func texts(from key: Int) -> [SelectableText] {
        var result: [SelectableText] = []
        for row in cells {
            for (column, cell) in row.enumerated() {
                var texts = cell.texts(from: key + result.count)
                if column > 0, !texts.isEmpty { texts[0].separator = "\t" }
                result += texts
            }
        }
        return result
    }

    override func environmentDidChange() {
        super.environmentDidChange()
        setNeedsLayout()
    }

    override func layoutSubviews() {
        let palette = ChillPalette.of(theme), columns = columns(bounds.width), heights = heights(columns)
        let width = columns.reduce(2, +)
        border.frame = CGRect(x: 0, y: 0, width: width, height: bounds.height)
        border.cornerRadius = 8
        border.color = palette.border
        fill.frame = border.frame.insetBy(dx: 1, dy: 1)
        fill.cornerRadius = 7
        fill.color = palette.island
        let top = heights.first ?? 0
        titles.frame = CGRect(x: 1, y: 1, width: width - 2, height: top)
        titles.cornerRadius = 7
        titles.color = palette.islandAlt
        titlesEnd.frame = CGRect(x: 1, y: 1 + top / 2, width: width - 2, height: top - top / 2)
        titlesEnd.color = palette.islandAlt
        var y: CGFloat = 1
        for (index, row) in cells.enumerated() {
            if index > 0 {
                lines[index - 1].frame = CGRect(x: 1, y: y, width: width - 2, height: 1)
                lines[index - 1].color = palette.border
                y += 1
            }
            var x: CGFloat = 1
            for (cell, column) in zip(row, columns) {
                let room = column - 2 * Self.side
                cell.frame = CGRect(x: x + Self.side, y: y + Self.edge, width: room, height: cell.height(room))
                cell.layout()
                x += column
            }
            y += heights[index]
        }
    }
}

/// A block of code of an answer, in the colors of the editor.
final class ChatCodeBlock: Widget {
    var onCopy: () -> Void = {}
    var onInsert: () -> Void = {}
    var onReplace: () -> Void = {}

    private let border = RectangleWidget()
    private let fill = RectangleWidget()
    private let divider = RectangleWidget()
    private let name: Label
    private let buttons: [AIActionPill]
    private let code: String
    private let language: SourceLanguage
    private let text: FlowText
    private let metrics: ChatMetrics
    private var coloredDark: Bool?

    init(fonts: ChatFonts, metrics: ChatMetrics, language fence: String, code: String, isOnlyCopied: Bool = false) {
        self.metrics = metrics
        self.code = code
        language = SourceLanguage(fence: fence)
        name = Label(fonts.text, language == .plainText ? (fence.isEmpty ? "code" : fence) : language.displayName, size: 11.5, role: .secondary)
        text = FlowText([.init(text: code, style: .code(nil))], fonts: fonts, size: metrics.code, codeSize: metrics.code, lineHeight: metrics.codeLine, hangs: true)
        let copy = AIActionPill(renderer: fonts.text, title: L("Copy"), prominent: false)
        let insert = AIActionPill(renderer: fonts.text, title: L("Insert"), prominent: false)
        let replace = AIActionPill(renderer: fonts.text, title: L("Apply"), prominent: false)
        buttons = isOnlyCopied ? [copy] : [copy, insert, replace]
        super.init()
        for w in [border, fill, divider, name, text] as [Widget] {
            w.isHitTestVisible = false
            addChild(w)
        }
        for button in buttons { addChild(button) }
        insert.hoverHint = L("Insert at the caret")
        replace.hoverHint = L("Review the change and apply it to the file")
        copy.onPress = { [weak self] in self?.onCopy() }
        insert.onPress = { [weak self] in self?.onInsert() }
        replace.onPress = { [weak self] in self?.onReplace() }
    }

    func texts(from key: Int) -> [SelectableText] {
        var texts = text.texts(from: key)
        if !texts.isEmpty { texts[0].startsParagraph = true }
        return texts
    }

    private static let side: CGFloat = 14
    private static let header: CGFloat = 32

    override func sizeThatFits(_ proposed: CGSize) -> CGSize {
        CGSize(width: proposed.width, height: Self.header + 21 + text.height(max(60, proposed.width - 2 * Self.side)))
    }

    override func environmentDidChange() {
        super.environmentDidChange()
        coloredDark = nil
        setNeedsLayout()
    }

    override func layoutSubviews() {
        let palette = ChillPalette.of(theme)
        if coloredDark != palette.isDark {
            coloredDark = palette.isDark
            let highlight = ChillHighlighter.make(for: language)
            var spans: [FlowText.Span] = []
            for (index, line) in code.components(separatedBy: "\n").enumerated() {
                if index > 0 { spans.append(.init(text: "\n", style: .code(nil))) }
                spans += highlight(line, theme).map { .init(text: $0.text, style: .code($0.color)) }
            }
            text.recolor(spans)
        }
        border.frame = bounds
        border.cornerRadius = 10
        border.color = palette.border
        fill.frame = bounds.insetBy(dx: 1, dy: 1)
        fill.cornerRadius = 9
        fill.color = palette.islandAlt
        divider.frame = CGRect(x: 1, y: Self.header, width: max(0, bounds.width - 2), height: 1)
        divider.color = palette.border
        var x = bounds.width - 6
        for button in buttons.reversed() {
            let size = button.sizeThatFits(CGSize(width: 140, height: 22))
            x -= size.width
            button.frame = CGRect(x: x, y: ((Self.header - size.height) / 2).rounded(), width: size.width, height: size.height)
            button.layout()
            x -= 2
        }
        name.frame = CGRect(x: Self.side, y: 0, width: max(0, x - Self.side), height: Self.header)
        name.layout()
        text.frame = CGRect(x: Self.side, y: Self.header + 11, width: max(60, bounds.width - 2 * Self.side),
                            height: max(0, bounds.height - Self.header - 21))
        text.layout()
    }
}
