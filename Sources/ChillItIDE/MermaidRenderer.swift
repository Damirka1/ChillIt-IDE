import AlloyApp
import ChillItCore
import Foundation

/// Pure native AlloyUI Mermaid diagram widget supporting Flowchart/Graph, Sequence, State,
/// ER, Class, Pie, Gantt, Timeline, and GitGraph diagrams in both Light and Dark themes.
final class MermaidDiagramWidget: Widget {
    private let source: String
    private let renderer: TextRenderer
    private let boldRenderer: TextRenderer
    private let monoRenderer: TextRenderer
    private let cardBorder = RectangleWidget()
    private let cardBg = RectangleWidget()
    private let headerBg = RectangleWidget()
    private let headerLabel: Label
    private let diagramContainer = Widget()
    private var diagramHeight: CGFloat = 140
    private var builtWidth: CGFloat = 0

    private static let chartPalette: [SIMD4<Float>] = [
        rgba(0x3574F0), rgba(0x208A3C), rgba(0x9333EA), rgba(0xD97706),
        rgba(0xDB3B4B), rgba(0x0891B2), rgba(0xEC4899), rgba(0x65A30D)
    ]

    private static func rgba(_ hex: UInt32, _ alpha: Float = 1) -> SIMD4<Float> {
        SIMD4<Float>(Float((hex >> 16) & 0xFF) / 255, Float((hex >> 8) & 0xFF) / 255, Float(hex & 0xFF) / 255, alpha)
    }

    init(renderer: TextRenderer, source: String) {
        self.renderer = renderer
        self.boldRenderer = FontRegistry.shared.renderer(for: .custom("semibold")) ?? renderer
        self.monoRenderer = FontRegistry.shared.renderer(for: .mono) ?? renderer
        self.source = source
        self.headerLabel = Label(boldRenderer, Self.detectTitle(source), size: 11, role: .muted)
        super.init()
        clipsToBounds = true
        for w in [cardBorder, cardBg, headerBg, headerLabel, diagramContainer] as [Widget] {
            w.isHitTestVisible = false
            addChild(w)
        }
    }

    private static func detectTitle(_ src: String) -> String {
        let first = src.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty && !$0.hasPrefix("%%") }?.lowercased() ?? ""
        if first.hasPrefix("sequencediagram") { return "MERMAID · SEQUENCE DIAGRAM" }
        if first.hasPrefix("statediagram") { return "MERMAID · STATE DIAGRAM" }
        if first.hasPrefix("erdiagram") { return "MERMAID · ER DIAGRAM" }
        if first.hasPrefix("classdiagram") { return "MERMAID · CLASS DIAGRAM" }
        if first.hasPrefix("pie") { return "MERMAID · PIE CHART" }
        if first.hasPrefix("gantt") { return "MERMAID · GANTT" }
        if first.hasPrefix("timeline") { return "MERMAID · TIMELINE" }
        if first.hasPrefix("gitgraph") { return "MERMAID · GIT GRAPH" }
        if first.hasPrefix("flowchart") || first.hasPrefix("graph") { return "MERMAID · FLOWCHART" }
        return "MERMAID DIAGRAM"
    }

    override func environmentDidChange() {
        super.environmentDidChange()
        builtWidth = 0
        setNeedsLayout()
    }

    override func sizeThatFits(_ proposed: CGSize) -> CGSize {
        let w = max(240, proposed.width)
        if abs(builtWidth - w) > 1 { rebuild(width: w) }
        return CGSize(width: w, height: diagramHeight + 36)
    }

    override func layoutSubviews() {
        let palette = ChillPalette.of(theme)
        let w = max(240, bounds.width)
        if abs(builtWidth - w) > 1 { rebuild(width: w) }
        cardBorder.frame = bounds
        cardBorder.cornerRadius = 8
        cardBorder.color = palette.border
        cardBg.frame = bounds.insetBy(dx: 1, dy: 1)
        cardBg.cornerRadius = 7
        cardBg.color = palette.islandAlt
        headerBg.frame = CGRect(x: 1, y: 1, width: max(0, bounds.width - 2), height: 26)
        headerBg.cornerRadius = 7
        headerBg.color = palette.island
        headerLabel.frame = CGRect(x: 12, y: 4, width: max(0, bounds.width - 24), height: 20)
        headerLabel.layout()
        diagramContainer.frame = CGRect(x: 1, y: 28, width: max(0, bounds.width - 2), height: max(0, bounds.height - 29))
    }

    private func rebuild(width: CGFloat) {
        builtWidth = width
        diagramContainer.removeAllChildren()
        let innerW = max(220, width - 2)
        let lines = source.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("%%") }
        let first = lines.first?.lowercased() ?? ""

        if first.hasPrefix("sequencediagram") {
            diagramHeight = buildSequence(lines: Array(lines.dropFirst()), width: innerW)
        } else if first.hasPrefix("pie") {
            diagramHeight = buildPie(lines: lines, width: innerW)
        } else if first.hasPrefix("erdiagram") || first.hasPrefix("classdiagram") {
            diagramHeight = buildEntities(lines: Array(lines.dropFirst()), isClass: first.hasPrefix("classdiagram"), width: innerW)
        } else if first.hasPrefix("gantt") || first.hasPrefix("timeline") || first.hasPrefix("gitgraph") {
            diagramHeight = buildTimeline(lines: Array(lines.dropFirst()), kind: first, width: innerW)
        } else if first.hasPrefix("flowchart") || first.hasPrefix("graph") || first.hasPrefix("statediagram") {
            let isLR = first.contains(" lr") || first.contains(" rl")
            let isState = first.hasPrefix("statediagram")
            diagramHeight = buildFlow(lines: Array(lines.dropFirst()), horizontal: isLR, isState: isState, width: innerW)
        } else {
            diagramHeight = buildFallback(lines: lines, width: innerW)
        }
    }

    // MARK: - Helpers
    private func addRect(_ frame: CGRect, color: SIMD4<Float>, radius: Float = 0) {
        let r = RectangleWidget()
        r.isHitTestVisible = false
        r.frame = frame
        r.color = color
        r.cornerRadius = radius
        diagramContainer.addChild(r)
    }

    private func addText(_ text: String, frame: CGRect, size: Float = 12, color: SIMD4<Float>, bold: Bool = false, mono: Bool = false, centered: Bool = false) {
        let w = TextWidget(textRenderer: mono ? monoRenderer : (bold ? boldRenderer : renderer))
        w.isHitTestVisible = false
        w.clipsToBounds = true
        w.string = text
        w.fontSize = size
        w.color = color
        if centered {
            let sz = w.layoutSize(frame.size)
            let x = frame.minX + max(0, (frame.width - sz.width) / 2).rounded()
            let y = frame.minY + max(0, (frame.height - sz.height) / 2).rounded()
            w.frame = CGRect(x: x, y: y, width: min(frame.width, sz.width + 2), height: min(frame.height, sz.height + 2))
        } else {
            w.frame = frame
        }
        diagramContainer.addChild(w)
        w.layout()
    }

    // MARK: - 1. Flowchart / Graph / State Diagram
    private enum NodeShape { case rect, rounded, stadium, diamond, database, circle, startEnd }
    private struct FlowNode {
        var id: String
        var label: String
        var shape: NodeShape
    }
    private struct FlowEdge {
        var from: String
        var to: String
        var label: String
        var dashed: Bool
    }

    private func parseNodeToken(_ raw: String, isState: Bool) -> FlowNode {
        let t = raw.trimmingCharacters(in: .whitespaces)
        if isState && t == "[*]" { return FlowNode(id: "[*]", label: "●", shape: .startEnd) }
        func match(_ open: String, _ close: String, _ shape: NodeShape) -> FlowNode? {
            guard let r1 = t.range(of: open), t.hasSuffix(close) else { return nil }
            let id = String(t[..<r1.lowerBound]).trimmingCharacters(in: .whitespaces)
            let inner = String(t[r1.upperBound..<t.index(t.endIndex, offsetBy: -close.count)])
                .trimmingCharacters(in: CharacterSet(charactersIn: "\" "))
            return FlowNode(id: id.isEmpty ? inner : id, label: inner.isEmpty ? id : inner, shape: shape)
        }
        if let n = match("([", "])", .stadium) { return n }
        if let n = match("[(", ")]", .database) { return n }
        if let n = match("((", "))", .circle) { return n }
        if let n = match("[[", "]]", .rect) { return n }
        if let n = match("[", "]", .rect) { return n }
        if let n = match("(", ")", .rounded) { return n }
        if let n = match("{", "}", .diamond) { return n }
        return FlowNode(id: t, label: t, shape: isState ? .rounded : .rect)
    }

    private func buildFlow(lines: [String], horizontal: Bool, isState: Bool, width: CGFloat) -> CGFloat {
        let palette = ChillPalette.of(theme)
        let dark = OPVisualStyle.isDark(theme)
        var parsed: [String: FlowNode] = [:]
        var order: [String] = []
        var edges: [FlowEdge] = []

        func ensure(_ n: FlowNode) -> String {
            if parsed[n.id] == nil {
                parsed[n.id] = n
                order.append(n.id)
            } else if n.label != n.id {
                parsed[n.id] = n
            }
            return n.id
        }

        let arrowTokens = ["-.->", "==>", "-->", "---", "->", "-.->"]
        for rawLine in lines {
            if rawLine.hasPrefix("subgraph") || rawLine == "end" || rawLine.hasPrefix("style ") || rawLine.hasPrefix("classDef ") || rawLine.hasPrefix("direction ") {
                continue
            }
            var line = rawLine
            var stateColonLabel = ""
            if isState, let colon = line.range(of: ":") {
                stateColonLabel = String(line[colon.upperBound...]).trimmingCharacters(in: .whitespaces)
                line = String(line[..<colon.lowerBound]).trimmingCharacters(in: .whitespaces)
            }
            var matchedArrow: (range: Range<String.Index>, token: String)?
            for tok in arrowTokens {
                if let r = line.range(of: tok) { matchedArrow = (r, tok); break }
            }
            if let arrow = matchedArrow {
                let leftPart = String(line[..<arrow.range.lowerBound]).trimmingCharacters(in: .whitespaces)
                var rightPart = String(line[arrow.range.upperBound...]).trimmingCharacters(in: .whitespaces)
                var edgeLabel = stateColonLabel
                if rightPart.hasPrefix("|"), let endPipe = rightPart.dropFirst().firstIndex(of: "|") {
                    edgeLabel = String(rightPart[rightPart.index(after: rightPart.startIndex)..<endPipe]).trimmingCharacters(in: .whitespaces)
                    rightPart = String(rightPart[rightPart.index(after: endPipe)...]).trimmingCharacters(in: .whitespaces)
                }
                let fromNode = parseNodeToken(leftPart, isState: isState)
                let toNode = parseNodeToken(rightPart, isState: isState)
                let fromID = ensure(fromNode)
                let toID = ensure(toNode)
                edges.append(FlowEdge(from: fromID, to: toID, label: edgeLabel, dashed: arrow.token.contains(".")))
            } else if !line.isEmpty {
                _ = ensure(parseNodeToken(line, isState: isState))
            }
        }
        guard !order.isEmpty else { return buildFallback(lines: lines, width: width) }
        // A constant, not the variable `ensure` fills: capturing that one below crashes the optimizer of
        // Swift 6.4 toolchains with assertions, the ones Windows gets.
        let nodes = parsed

        // Topological layering
        var inDeg: [String: Int] = Dictionary(uniqueKeysWithValues: order.map { ($0, 0) })
        var adj: [String: [String]] = [:]
        for e in edges {
            if e.from != e.to {
                adj[e.from, default: []].append(e.to)
                inDeg[e.to, default: 0] += 1
            }
        }
        var level: [String: Int] = [:]
        var queue = order.filter { (inDeg[$0] ?? 0) == 0 }
        if queue.isEmpty, let first = order.first { queue = [first] }
        for q in queue { level[q] = 0 }
        var qi = 0
        while qi < queue.count {
            let u = queue[qi]; qi += 1
            let lv = level[u] ?? 0
            for v in adj[u] ?? [] {
                if (level[v] ?? -1) < lv + 1 && lv < 16 {
                    level[v] = lv + 1
                    queue.append(v)
                }
            }
        }
        for id in order where level[id] == nil { level[id] = 0 }
        let maxLevel = level.values.max() ?? 0
        var layers: [[String]] = Array(repeating: [], count: maxLevel + 1)
        for id in order { layers[level[id] ?? 0].append(id) }

        func measureNodeWidth(_ id: String) -> CGFloat {
            guard let node = nodes[id] else { return 84 }
            let probe = TextWidget(textRenderer: (node.shape == .diamond || node.shape == .database) ? boldRenderer : renderer)
            probe.fontSize = 11
            probe.string = node.label
            let textW = ceil(probe.width(of: node.label))
            return max(68, min(180, textW + 24))
        }

        let pad: CGFloat = 14
        let nodeH: CGFloat = 34
        let gapY: CGFloat = horizontal ? 16 : 40
        var frames: [String: CGRect] = [:]
        var totalH: CGFloat = pad

        if horizontal {
            var colWidths = layers.map { layer in layer.map(measureNodeWidth).max() ?? 84 }
            let gapsCount = CGFloat(max(0, layers.count - 1))
            var gapX: CGFloat = 30
            let naturalTotal = colWidths.reduce(0, +) + gapsCount * gapX + pad * 2
            if naturalTotal > width {
                gapX = 22
                let availableForNodes = max(120, width - pad * 2 - gapsCount * gapX)
                let sumW = max(1, colWidths.reduce(0, +))
                if sumW > availableForNodes {
                    let scale = availableForNodes / sumW
                    colWidths = colWidths.map { max(56, ($0 * scale).rounded(.down)) }
                }
            }
            let usedW = colWidths.reduce(0, +) + gapsCount * gapX
            var x = max(pad, ((width - usedW) / 2).rounded())
            var maxColH: CGFloat = 0
            for (li, layer) in layers.enumerated() {
                let cw = colWidths[li]
                let colH = CGFloat(layer.count) * nodeH + CGFloat(max(0, layer.count - 1)) * gapY
                maxColH = max(maxColH, colH)
                for (ni, id) in layer.enumerated() {
                    let y = pad + CGFloat(ni) * (nodeH + gapY)
                    frames[id] = CGRect(x: x, y: y, width: cw, height: nodeH)
                }
                x += cw + gapX
            }
            totalH = maxColH + pad * 2
        } else {
            let gapX: CGFloat = 14
            for (li, layer) in layers.enumerated() {
                var itemWidths = layer.map(measureNodeWidth)
                let gapsCount = CGFloat(max(0, layer.count - 1))
                let avail = max(120, width - pad * 2 - gapsCount * gapX)
                let sumW = max(1, itemWidths.reduce(0, +))
                if sumW > avail {
                    let scale = avail / sumW
                    itemWidths = itemWidths.map { max(64, ($0 * scale).rounded(.down)) }
                }
                let rowW = itemWidths.reduce(0, +) + gapsCount * gapX
                var x = max(pad, ((width - rowW) / 2).rounded())
                let y = pad + CGFloat(li) * (nodeH + gapY)
                for (ni, id) in layer.enumerated() {
                    frames[id] = CGRect(x: x, y: y, width: itemWidths[ni], height: nodeH)
                    x += itemWidths[ni] + gapX
                }
            }
            totalH = pad * 2 + CGFloat(layers.count) * nodeH + CGFloat(max(0, layers.count - 1)) * gapY
        }

        // Draw edges first (behind nodes)
        let lineColor = palette.textMuted
        for edge in edges {
            guard let f = frames[edge.from], let t = frames[edge.to] else { continue }
            if horizontal {
                let sx = f.maxX, sy = f.midY
                let ex = t.minX, ey = t.midY
                let midX = ((sx + ex) / 2).rounded()
                addRect(CGRect(x: min(sx, midX), y: sy - 1, width: max(2, abs(midX - sx)), height: 2), color: lineColor)
                addRect(CGRect(x: midX - 1, y: min(sy, ey), width: 2, height: max(2, abs(ey - sy))), color: lineColor)
                addRect(CGRect(x: min(midX, ex), y: ey - 1, width: max(2, abs(ex - midX)), height: 2), color: lineColor)
                addText(ex >= sx ? "▶" : "◀", frame: CGRect(x: ex - 10, y: ey - 7, width: 12, height: 14), size: 9, color: palette.accent, centered: true)
                if !edge.label.isEmpty {
                    let probe = TextWidget(textRenderer: renderer); probe.fontSize = 10
                    let pw = max(24, min(72, ceil(probe.width(of: edge.label)) + 10))
                    let pill = CGRect(x: midX - pw / 2, y: ((sy + ey) / 2) - 8, width: pw, height: 16)
                    addRect(pill, color: palette.island, radius: 4)
                    addText(edge.label, frame: pill, size: 10, color: palette.textSecondary, centered: true)
                }
            } else {
                let sx = f.midX, sy = f.maxY
                let ex = t.midX, ey = t.minY
                let midY = ((sy + ey) / 2).rounded()
                addRect(CGRect(x: sx - 1, y: min(sy, midY), width: 2, height: max(2, abs(midY - sy))), color: lineColor)
                addRect(CGRect(x: min(sx, ex), y: midY - 1, width: max(2, abs(ex - sx)), height: 2), color: lineColor)
                addRect(CGRect(x: ex - 1, y: min(midY, ey), width: 2, height: max(2, abs(ey - midY))), color: lineColor)
                addText(ey >= sy ? "▼" : "▲", frame: CGRect(x: ex - 6, y: ey - 10, width: 12, height: 12), size: 9, color: palette.accent, centered: true)
                if !edge.label.isEmpty {
                    let pill = CGRect(x: ((sx + ex) / 2) - 44, y: midY - 9, width: 88, height: 18)
                    addRect(pill, color: palette.island, radius: 4)
                    addText(edge.label, frame: pill, size: 10, color: palette.textSecondary, centered: true)
                }
            }
        }

        // Draw nodes
        for id in order {
            guard let node = nodes[id], let frame = frames[id] else { continue }
            let borderColor: SIMD4<Float>
            let fillColor: SIMD4<Float>
            let radius: Float
            switch node.shape {
            case .diamond:
                borderColor = dark ? Self.rgba(0xFBBF24) : Self.rgba(0xD97706)
                fillColor = dark ? Self.rgba(0x4A3210, 0.7) : Self.rgba(0xFEF3C7)
                radius = 4
            case .database:
                borderColor = dark ? Self.rgba(0xC084FC) : Self.rgba(0x9333EA)
                fillColor = dark ? Self.rgba(0x3B2364, 0.7) : Self.rgba(0xF3E8FF)
                radius = 12
            case .stadium, .circle:
                borderColor = palette.accent
                fillColor = palette.tabSelected
                radius = Float(frame.height / 2)
            case .startEnd:
                borderColor = palette.accent
                fillColor = palette.accent
                radius = Float(frame.height / 2)
            case .rounded:
                borderColor = palette.accent
                fillColor = palette.island
                radius = 10
            case .rect:
                borderColor = palette.tabSelectedBorder
                fillColor = palette.island
                radius = 6
            }
            addRect(frame, color: borderColor, radius: radius)
            addRect(frame.insetBy(dx: 1.5, dy: 1.5), color: fillColor, radius: max(0, radius - 1))
            let txtColor = node.shape == .startEnd ? palette.onAccent : palette.text
            addText(node.label, frame: frame.insetBy(dx: 6, dy: 2), size: 11, color: txtColor, bold: node.shape == .diamond || node.shape == .database, centered: true)
        }
        return max(100, totalH)
    }

    // MARK: - 2. Sequence Diagram
    private struct SeqMsg { var from: String; var to: String; var label: String; var dashed: Bool; var isNote: Bool = false }

    private func buildSequence(lines: [String], width: CGFloat) -> CGFloat {
        let palette = ChillPalette.of(theme)
        var participants: [String] = []
        var aliases: [String: String] = [:]
        var messages: [SeqMsg] = []

        func ensure(_ id: String) {
            if !participants.contains(id) { participants.append(id) }
        }

        let arrows = ["-->>", "->>", "-->", "->"]
        for line in lines {
            if line.lowercased().hasPrefix("participant ") || line.lowercased().hasPrefix("actor ") {
                let rest = line.components(separatedBy: .whitespaces).dropFirst().joined(separator: " ")
                if let asRange = rest.range(of: " as ", options: .caseInsensitive) {
                    let id = String(rest[..<asRange.lowerBound]).trimmingCharacters(in: .whitespaces)
                    let label = String(rest[asRange.upperBound...]).trimmingCharacters(in: .whitespaces)
                    ensure(id); aliases[id] = label
                } else {
                    ensure(rest.trimmingCharacters(in: .whitespaces))
                }
                continue
            }
            if line.lowercased().hasPrefix("note ") {
                let text = line.components(separatedBy: ":").dropFirst().joined(separator: ":").trimmingCharacters(in: .whitespaces)
                messages.append(SeqMsg(from: "", to: "", label: text.isEmpty ? line : text, dashed: false, isNote: true))
                continue
            }
            for arr in arrows {
                if let r = line.range(of: arr) {
                    let from = String(line[..<r.lowerBound]).trimmingCharacters(in: .whitespaces)
                    let right = String(line[r.upperBound...])
                    let parts = right.components(separatedBy: ":")
                    let to = (parts.first ?? "").trimmingCharacters(in: .whitespaces)
                    let label = parts.dropFirst().joined(separator: ":").trimmingCharacters(in: .whitespaces)
                    if !from.isEmpty && !to.isEmpty {
                        ensure(from); ensure(to)
                        messages.append(SeqMsg(from: from, to: to, label: label, dashed: arr.hasPrefix("--")))
                    }
                    break
                }
            }
        }
        guard !participants.isEmpty else { return buildFallback(lines: lines, width: width) }

        let pad: CGFloat = 16
        let colW = (width - pad * 2) / CGFloat(participants.count)
        let boxW = min(130, max(72, colW - 12))
        let boxH: CGFloat = 30
        let msgH: CGFloat = 36
        let totalH = pad + boxH + 16 + CGFloat(max(1, messages.count)) * msgH + 20

        var centerX: [String: CGFloat] = [:]
        for (i, p) in participants.enumerated() {
            let cx = pad + colW * (CGFloat(i) + 0.5)
            centerX[p] = cx
            // Lifeline
            addRect(CGRect(x: cx - 0.5, y: pad + boxH, width: 1, height: totalH - pad - boxH - 12), color: palette.border)
            // Header box
            let box = CGRect(x: cx - boxW / 2, y: pad, width: boxW, height: boxH)
            addRect(box, color: palette.tabSelectedBorder, radius: 6)
            addRect(box.insetBy(dx: 1, dy: 1), color: palette.tabSelected, radius: 5)
            addText(aliases[p] ?? p, frame: box.insetBy(dx: 4, dy: 2), size: 11, color: palette.accent, bold: true, centered: true)
        }

        for (i, msg) in messages.enumerated() {
            let y = pad + boxH + 24 + CGFloat(i) * msgH
            if msg.isNote {
                let noteBox = CGRect(x: pad + 16, y: y - 10, width: width - pad * 2 - 32, height: 22)
                addRect(noteBox, color: palette.island, radius: 4)
                addText("Note: " + msg.label, frame: noteBox.insetBy(dx: 8, dy: 2), size: 11, color: palette.textSecondary, centered: true)
                continue
            }
            guard let fx = centerX[msg.from], let tx = centerX[msg.to] else { continue }
            let leftX = min(fx, tx), rightX = max(fx, tx)
            let spanW = max(24, rightX - leftX)
            let lineColor = msg.dashed ? palette.textMuted : palette.accent
            if msg.dashed {
                var dx = leftX
                while dx < rightX {
                    addRect(CGRect(x: dx, y: y, width: min(6, rightX - dx), height: 1.5), color: lineColor)
                    dx += 10
                }
            } else {
                addRect(CGRect(x: leftX, y: y, width: spanW, height: 1.5), color: lineColor)
            }
            let dirRight = tx >= fx
            addText(dirRight ? "▶" : "◀", frame: CGRect(x: tx - (dirRight ? 9 : 1), y: y - 6, width: 10, height: 12), size: 9, color: lineColor, centered: true)
            if !msg.label.isEmpty {
                addText(msg.label, frame: CGRect(x: leftX + 4, y: y - 17, width: max(80, spanW - 8), height: 15), size: 11, color: palette.text, centered: true)
            }
        }
        return totalH
    }

    // MARK: - 3. Class & ER Diagrams
    private func buildEntities(lines: [String], isClass: Bool, width: CGFloat) -> CGFloat {
        let palette = ChillPalette.of(theme)
        var entities: [(name: String, members: [String])] = []
        var relations: [String] = []
        var currentName: String?
        var currentMembers: [String] = []

        for line in lines {
            if let name = currentName {
                if line == "}" {
                    entities.append((name, currentMembers))
                    currentName = nil; currentMembers = []
                } else {
                    currentMembers.append(line)
                }
                continue
            }
            if line.hasSuffix("{") {
                var name = String(line.dropLast()).trimmingCharacters(in: .whitespaces)
                if name.lowercased().hasPrefix("class ") { name = String(name.dropFirst(6)).trimmingCharacters(in: .whitespaces) }
                currentName = name; currentMembers = []
            } else if line.contains("--") || line.contains("..") {
                relations.append(line)
            }
        }
        if let name = currentName { entities.append((name, currentMembers)) }
        if entities.isEmpty && relations.isEmpty { return buildFallback(lines: lines, width: width) }

        let pad: CGFloat = 14
        let cols = max(1, min(3, Int((width - pad) / 210)))
        let cardW = (width - pad * CGFloat(cols + 1)) / CGFloat(cols)
        var colY = Array(repeating: pad, count: cols)

        for (idx, ent) in entities.enumerated() {
            let col = idx % cols
            let x = pad + CGFloat(col) * (cardW + pad)
            let y = colY[col]
            let h = CGFloat(30 + max(1, ent.members.count) * 18 + 10)
            let color = Self.chartPalette[idx % Self.chartPalette.count]
            addRect(CGRect(x: x, y: y, width: cardW, height: h), color: palette.border, radius: 6)
            addRect(CGRect(x: x + 1, y: y + 1, width: cardW - 2, height: h - 2), color: palette.island, radius: 5)
            addRect(CGRect(x: x + 1, y: y + 1, width: cardW - 2, height: 26), color: SIMD4<Float>(color.x, color.y, color.z, 0.16), radius: 5)
            addText(ent.name, frame: CGRect(x: x + 8, y: y + 4, width: cardW - 16, height: 20), size: 12, color: color, bold: true)
            for (mi, member) in ent.members.enumerated() {
                addText(member, frame: CGRect(x: x + 8, y: y + 32 + CGFloat(mi) * 18, width: cardW - 16, height: 17), size: 11, color: palette.textSecondary, mono: true)
            }
            colY[col] = y + h + 12
        }
        var y = (colY.max() ?? pad) + 4
        if !relations.isEmpty {
            addText("RELATIONSHIPS", frame: CGRect(x: pad, y: y, width: width - pad * 2, height: 16), size: 10, color: palette.textMuted, bold: true)
            y += 18
            for rel in relations {
                addText("•  " + rel, frame: CGRect(x: pad, y: y, width: width - pad * 2, height: 18), size: 11, color: palette.textSecondary, mono: true)
                y += 19
            }
        }
        return y + 12
    }

    // MARK: - 4. Pie Chart (Stacked Visual Bar + Legend)
    private func buildPie(lines: [String], width: CGFloat) -> CGFloat {
        let palette = ChillPalette.of(theme)
        var title = ""
        var items: [(label: String, value: Double)] = []
        for line in lines.dropFirst() {
            if line.lowercased().hasPrefix("title ") {
                title = String(line.dropFirst(6)).trimmingCharacters(in: .whitespaces)
            } else if let colon = line.range(of: ":") {
                let lbl = String(line[..<colon.lowerBound]).trimmingCharacters(in: CharacterSet(charactersIn: "\" "))
                let num = Double(String(line[colon.upperBound...]).trimmingCharacters(in: .whitespaces)) ?? 0
                if !lbl.isEmpty && num > 0 { items.append((lbl, num)) }
            }
        }
        guard !items.isEmpty else { return buildFallback(lines: lines, width: width) }
        let total = items.reduce(0) { $0 + $1.value }
        let pad: CGFloat = 16
        var y: CGFloat = pad
        if !title.isEmpty {
            addText(title, frame: CGRect(x: pad, y: y, width: width - pad * 2, height: 20), size: 13, color: palette.text, bold: true)
            y += 26
        }
        let barW = width - pad * 2
        var bx = pad
        for (i, item) in items.enumerated() {
            let w = max(4, barW * CGFloat(item.value / max(0.0001, total)))
            let color = Self.chartPalette[i % Self.chartPalette.count]
            addRect(CGRect(x: bx, y: y, width: max(2, w - 2), height: 22), color: color, radius: 4)
            bx += w
        }
        y += 32
        for (i, item) in items.enumerated() {
            let pct = Int((item.value / max(0.0001, total) * 100).rounded())
            let color = Self.chartPalette[i % Self.chartPalette.count]
            addRect(CGRect(x: pad, y: y + 4, width: 10, height: 10), color: color, radius: 3)
            addText("\(item.label) — \(pct)% (\(item.value == floor(item.value) ? String(Int(item.value)) : String(item.value)))",
                    frame: CGRect(x: pad + 18, y: y, width: width - pad * 2 - 18, height: 18), size: 12, color: palette.text)
            y += 22
        }
        return y + 10
    }

    // MARK: - 5. Gantt / Timeline / GitGraph
    private func buildTimeline(lines: [String], kind: String, width: CGFloat) -> CGFloat {
        let palette = ChillPalette.of(theme)
        let pad: CGFloat = 16
        var y: CGFloat = pad
        var idx = 0
        for line in lines {
            if line.lowercased().hasPrefix("dateformat") || line.lowercased().hasPrefix("title ") {
                if line.lowercased().hasPrefix("title ") {
                    addText(String(line.dropFirst(6)), frame: CGRect(x: pad, y: y, width: width - pad * 2, height: 20), size: 13, color: palette.text, bold: true)
                    y += 24
                }
                continue
            }
            if line.lowercased().hasPrefix("section ") {
                addText(String(line.dropFirst(8)).uppercased(), frame: CGRect(x: pad, y: y + 4, width: width - pad * 2, height: 16), size: 10, color: palette.textMuted, bold: true)
                y += 22
                continue
            }
            let color = Self.chartPalette[idx % Self.chartPalette.count]
            let label = line.components(separatedBy: ":").first?.trimmingCharacters(in: .whitespaces) ?? line
            let barX = pad + min(width * 0.42, 180)
            let barMaxW = max(60, width - barX - pad)
            let offset = CGFloat(idx % 4) * (barMaxW * 0.14)
            let barW = max(48, barMaxW * 0.45)
            addText(label, frame: CGRect(x: pad, y: y + 2, width: barX - pad - 10, height: 20), size: 12, color: palette.text)
            addRect(CGRect(x: barX + offset, y: y + 4, width: min(barW, barMaxW - offset), height: 16), color: color, radius: 5)
            y += 26
            idx += 1
        }
        return max(80, y + 10)
    }

    // MARK: - Fallback
    private func buildFallback(lines: [String], width: CGFloat) -> CGFloat {
        let palette = ChillPalette.of(theme)
        let pad: CGFloat = 14
        var y: CGFloat = pad
        for line in lines {
            addText(line, frame: CGRect(x: pad, y: y, width: width - pad * 2, height: 18), size: 11, color: palette.textSecondary, mono: true)
            y += 18
        }
        return max(60, y + pad)
    }
}
