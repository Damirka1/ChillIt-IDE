import AlloyApp
import ChillItCore
import Foundation

/// Native Markdown surface. The source editor remains the document's single editable buffer.
final class MarkdownPane: Widget {
    private let editor: CodeEditorWidget
    private let preview = ScrollViewWidget()
    private let body = MarkdownBody()
    private enum ScrollDriver { case editor, preview }
    private var scrollDriver: ScrollDriver = .editor
    private var synchronizing = false
    private var layingOut = false
    private var mode = 1
    private var control: MarkdownModeControl!
    var modeControl: Widget { control }
    private let divider = MarkdownDivider()
    private static let splitKey = "markdownSplitFraction"
    /// Share of the width the source takes in split mode; shared by every Markdown tab.
    private(set) var splitFraction: CGFloat = {
        let saved = UserDefaults.standard.double(forKey: MarkdownPane.splitKey)
        return saved > 0.05 && saved < 0.95 ? CGFloat(saved) : 0.5
    }()
    static let minimumSide: CGFloat = 160

    init(renderer: TextRenderer, editor: CodeEditorWidget, url: URL, images: UIImageStore?, openLink: @escaping (URL) -> Void) {
        self.editor = editor
        super.init()
        body.renderer = renderer
        body.baseURL = url.deletingLastPathComponent()
        body.images = images
        body.openLink = openLink
        preview.setContent(body)
        editor.onVerticalScroll = { [weak self] _ in self?.viewportMoved(by: .editor) }
        preview.onContentOffsetChange = { [weak self] _ in self?.viewportMoved(by: .preview) }
        control = MarkdownModeControl(renderer: renderer) { [weak self] mode in
            self?.mode = mode
            self?.setNeedsLayout()
        }
        addChild(editor)
        addChild(preview)
        addChild(divider)
        divider.onDrag = { [weak self] x in
            guard let self, self.bounds.width > 0 else { return }
            self.splitFraction = self.splitPosition(x) / self.bounds.width
            self.setNeedsLayout()
        }
        divider.onEnd = { [weak self] in
            guard let self else { return }
            Preferences.set(Double(self.splitFraction), forKey: Self.splitKey)
        }
    }

    /// Keeps both sides readable; a pane too narrow for that is halved.
    private func splitPosition(_ x: CGFloat) -> CGFloat {
        let side = min(Self.minimumSide, bounds.width / 2)
        return min(max(x, side), bounds.width - side).rounded()
    }

    func update(_ text: String) { scrollDriver = .editor; body.update(text); preview.setNeedsLayout(); setNeedsLayout() }

    private func viewportMoved(by driver: ScrollDriver) {
        guard !synchronizing, !layingOut else { return }
        scrollDriver = driver
        guard mode == 1 else { return }
        synchronize(from: driver)
    }

    private func synchronize(from driver: ScrollDriver) {
        guard !synchronizing, mode == 1, editor.bounds.width > 0, preview.bounds.width > 0 else { return }
        synchronizing = true
        defer { synchronizing = false }
        let metrics = editor.scrollMetrics
        let editorEnd = max(0, metrics.content - metrics.viewport)
        let previewEnd = max(0, preview.contentSize.height - preview.bounds.height)
        switch driver {
        case .editor:
            let line = editor.topVisibleSourceLine
            let offset = editorEnd > 0 && metrics.offset >= editorEnd - 0.5
                ? previewEnd : CGFloat(body.scrollMap.previewOffset(forSourceLine: Double(line)))
            preview.contentOffset = CGPoint(x: 0, y: offset)
            preview.setNeedsLayout()
            preview.layout()
        case .preview:
            if previewEnd > 0 && preview.contentOffset.y >= previewEnd - 0.5 {
                editor.scroll(toOffset: editorEnd)
            } else {
                let line = CGFloat(body.scrollMap.sourceLine(forPreviewOffset: Double(preview.contentOffset.y)))
                editor.scroll(toSourceLine: line)
            }
        }
    }

    override func layoutSubviews() {
        // Capture the logical location before width changes rebuild wrapping and block heights.
        let line = scrollDriver == .editor ? editor.topVisibleSourceLine
            : CGFloat(body.scrollMap.sourceLine(forPreviewOffset: Double(preview.contentOffset.y)))
        let oldEditorSize = editor.bounds.size
        let oldMetrics = editor.scrollMetrics
        let editorWasAtEnd = oldMetrics.content > oldMetrics.viewport && oldMetrics.offset >= oldMetrics.content - oldMetrics.viewport - 0.5
        let previewWasAtEnd = preview.contentSize.height > preview.bounds.height && preview.contentOffset.y >= preview.contentSize.height - preview.bounds.height - 0.5
        layingOut = true
        defer { layingOut = false }
        let height = max(0, bounds.height)
        let left = mode == 0 ? bounds.width : (mode == 1 ? splitPosition(bounds.width * splitFraction) : 0)
        editor.frame = CGRect(x: 0, y: 0, width: left, height: height)
        preview.frame = CGRect(x: left, y: 0, width: mode == 0 ? 0 : bounds.width - left, height: height)
        // The grab area lies mostly over the preview's margin, clear of the editor's scroll bar.
        divider.isHitTestVisible = mode == 1
        divider.frame = mode == 1 ? CGRect(x: left - MarkdownDivider.lineInset, y: 0, width: 9, height: height) : .zero
        divider.layout()
        editor.layout()
        preview.layout()
        if scrollDriver == .preview, mode != 0 {
            let offset = previewWasAtEnd ? max(0, preview.contentSize.height - preview.bounds.height)
                : CGFloat(body.scrollMap.previewOffset(forSourceLine: Double(line)))
            preview.contentOffset = CGPoint(x: 0, y: offset)
            preview.layout()
        } else if scrollDriver == .editor, mode != 2, oldEditorSize != editor.bounds.size {
            if editorWasAtEnd { editor.scroll(toOffset: editor.scrollMetrics.content) }
            else { editor.scroll(toSourceLine: line) }
        }
        synchronize(from: scrollDriver)
    }
}

final class MarkdownDivider: Widget {
    static let lineInset: CGFloat = 2
    /// New position of the line in the parent's coordinates.
    var onDrag: ((CGFloat) -> Void)?
    var onEnd: (() -> Void)?
    private let line = RectangleWidget()
    private var hovered = false { didSet { setNeedsLayout() } }
    private var dragging = false { didSet { setNeedsLayout() } }
    private var grabOffset: CGFloat = 0

    override init() {
        super.init()
        cursor = .resizeHorizontal
        line.isHitTestVisible = false
        addChild(line)
    }
    override func layoutSubviews() {
        let active = hovered || dragging
        line.color = active ? theme.accent : theme.dividerColor
        line.frame = bounds.width > 0 ? CGRect(x: Self.lineInset, y: 0, width: active ? 2 : 1, height: bounds.height) : .zero
    }
    override func touchBegan(at localPoint: CGPoint) -> Bool {
        dragging = true
        grabOffset = localPoint.x - Self.lineInset
        return true
    }
    override func touchMoved(at localPoint: CGPoint) -> Bool {
        guard dragging else { return false }
        onDrag?(frame.minX + localPoint.x - grabOffset)
        return true
    }
    override func touchEnded(at localPoint: CGPoint) -> Bool {
        guard dragging else { return false }
        dragging = false
        onEnd?()
        return true
    }
    override func touchCancelled() {
        guard dragging else { return }
        dragging = false
        onEnd?()
    }
    override var preventsScrollSteal: Bool { true }
    override var wantsHover: Bool { true }
    override func hoverBegan() { hovered = true }
    override func hoverEnded() { hovered = false }
}

final class MarkdownBody: Widget {
    var renderer: TextRenderer!
    var baseURL = URL(fileURLWithPath: ".")
    var images: UIImageStore?
    /// Optional cached image lookup (already fetched bytes -> texture) and async loader for remote/OpenProject images.
    var failedRemoteImages = Set<String>()
    var remoteImageTexture: ((String) -> (any GfxTexture)?)?
    var onRequestRemoteImage: ((String) -> Void)?
    var openLink: (URL) -> Void = { _ in }
    private var rows: [(Widget, CGFloat, Int)] = []
    private var lineCount = 0
    private(set) var scrollMap = MarkdownScrollMap(anchors: [])
    private var source = ""
    private var measuredWidth: CGFloat?
    private var positionedWidth: CGFloat?
    private var measuredHeight: CGFloat = 0
    private var rowFrames: [CGRect] = []

    func forceRebuild() {
        let current = source
        source = ""
        update(current)
    }

    private func extractImage(from line: String) -> (alt: String, path: String)? {
        if line.hasPrefix("!["), let end = line.range(of: "]("), line.hasSuffix(")") {
            let alt = String(line[line.index(line.startIndex, offsetBy: 2)..<end.lowerBound])
            let raw = String(line[end.upperBound..<line.index(before: line.endIndex)])
            let path = raw.components(separatedBy: " ").first ?? raw
            return (alt, path)
        }
        if line.lowercased().contains("<img"), let srcRange = line.range(of: #"src=["']([^"']+)["']"#, options: .regularExpression) {
            let match = String(line[srcRange])
            let trimmed = match.dropFirst(5).dropLast(1)
            return ("image", String(trimmed))
        }
        return nil
    }

    func update(_ text: String) {
        guard source != text || rows.isEmpty else { return }
        source = text
        measuredWidth = nil
        positionedWidth = nil
        removeAllChildren()
        rows = []
        let lines = text.components(separatedBy: "\n")
        lineCount = lines.count
        var index = 0, blockLine = 0
        func append(_ widget: Widget, _ inset: CGFloat = 0, sourceLine: Int? = nil) {
            widget.clipsToBounds = true
            rows.append((widget, inset, sourceLine ?? blockLine))
            addChild(widget)
        }
        while index < lines.count {
            blockLine = index
            let rawLine = lines[index]
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            index += 1
            if line.hasPrefix("```") || line.hasPrefix("~~~") {
                let fence = String(line.prefix(3))
                let langTag = line.dropFirst(3).trimmingCharacters(in: .whitespaces)
                let codeStart = index
                var code: [String] = []
                while index < lines.count && !lines[index].trimmingCharacters(in: .whitespaces).hasPrefix(fence) {
                    code.append(lines[index]); index += 1
                }
                if index < lines.count { index += 1 }
                if langTag.lowercased() == "mermaid" {
                    append(MermaidDiagramWidget(renderer: renderer, source: code.joined(separator: "\n")), 0, sourceLine: codeStart)
                } else {
                    append(MarkdownCodeCard(renderer: renderer, languageName: langTag, codeLines: code, theme: theme), 0, sourceLine: codeStart)
                }
                continue
            }
            if line.isEmpty { append(MarkdownSpace(height: 8)); continue }
            if ["---", "***", "___"].contains(line) { append(DividerWidget()); continue }
            if let img = extractImage(from: line) {
                if let cached = remoteImageTexture?(img.path) {
                    let image = ImageWidget(texture: cached)
                    image.contentMode = .fit
                    append(MarkdownImage(image: image, ratio: CGFloat(cached.width) / CGFloat(max(1, cached.height))))
                } else if !img.path.lowercased().hasPrefix("http"), !img.path.hasPrefix("/api/"),
                          let localTex = images?.image(contentsOf: baseURL.appendingPathComponent(img.path.removingPercentEncoding ?? img.path)) {
                    let image = ImageWidget(texture: localTex)
                    image.contentMode = .fit
                    append(MarkdownImage(image: image, ratio: CGFloat(localTex.width) / CGFloat(max(1, localTex.height))))
                } else if failedRemoteImages.contains(img.path) {
                    append(inline(L("Image unavailable. Check the Files tab or open the task in OpenProject.")))
                } else if let onRequestRemoteImage {
                    append(MarkdownRemoteImage(renderer: renderer, alt: img.alt, texture: nil))
                    onRequestRemoteImage(img.path)
                } else {
                    append(inline(L("Image unavailable: ") + img.path))
                }
                continue
            }
            let heading = line.prefix(while: { $0 == "#" }).count
            if heading > 0 && heading <= 6 && line.dropFirst(heading).hasPrefix(" ") {
                append(inline(String(line.dropFirst(heading + 1)), size: Float(30 - heading * 2), bold: true))
            } else if line.hasPrefix(">") {
                let firstQuote = line.dropFirst().trimmingCharacters(in: .whitespaces)
                let calloutKinds: [(String, MarkdownCallout.Kind)] = [
                    ("[!NOTE]", .note), ("[!TIP]", .tip), ("[!IMPORTANT]", .important), ("[!WARNING]", .warning), ("[!CAUTION]", .caution)
                ]
                if let (_, kind) = calloutKinds.first(where: { firstQuote.uppercased().hasPrefix($0.0) }) {
                    var bodyLines: [String] = []
                    let afterTag = firstQuote.dropFirst(kind.rawValue.count + 3).trimmingCharacters(in: .whitespaces)
                    if !afterTag.isEmpty { bodyLines.append(afterTag) }
                    while index < lines.count && lines[index].trimmingCharacters(in: .whitespaces).hasPrefix(">") {
                        bodyLines.append(lines[index].trimmingCharacters(in: .whitespaces).dropFirst().trimmingCharacters(in: .whitespaces))
                        index += 1
                    }
                    append(MarkdownCallout(renderer: renderer, kind: kind, body: inline(bodyLines.joined(separator: " "))))
                } else {
                    append(MarkdownQuote(content: inline(firstQuote)))
                }
            } else if line.hasPrefix("- [ ] ") || line.hasPrefix("* [ ] ") || line.hasPrefix("- [] ") {
                let drop = line.hasPrefix("- [] ") ? 5 : 6
                append(MarkdownChecklistItem(renderer: renderer, checked: false, content: inline(String(line.dropFirst(drop)))), 8)
            } else if line.hasPrefix("- [x] ") || line.hasPrefix("- [X] ") || line.hasPrefix("* [x] ") || line.hasPrefix("* [X] ") {
                append(MarkdownChecklistItem(renderer: renderer, checked: true, content: inline(String(line.dropFirst(6)))), 8)
            } else if line.hasPrefix("- ") || line.hasPrefix("* ") || line.hasPrefix("+ ") {
                append(inline("• " + line.dropFirst(2)), 12)
            } else if line.contains("|") && (line.hasPrefix("|") || (index < lines.count && lines[index].contains("---"))) {
                if line.replacingOccurrences(of: "|", with: "").replacingOccurrences(of: ":", with: "").replacingOccurrences(of: "-", with: "").trimmingCharacters(in: .whitespaces).isEmpty { continue }
                let cells = line.trimmingCharacters(in: CharacterSet(charactersIn: "|")).components(separatedBy: "|")
                append(MarkdownTableRow(cells: cells.map { inline($0.trimmingCharacters(in: .whitespaces)) }))
                append(DividerWidget())
            } else { append(inline(line)) }
        }
        setNeedsLayout()
    }

    private func inline(_ text: String, size: Float = 14, bold: Bool = false) -> MarkdownInline {
        MarkdownInline(renderer: renderer, text: text, size: size, bold: bold, baseURL: baseURL, openLink: openLink)
    }
    override func environmentDidChange() { super.environmentDidChange(); let text = source; source = ""; update(text) }
    /// Scrolling translates this surface; only edits and width changes invalidate block geometry.
    private func measure(at width: CGFloat) {
        guard measuredWidth != width else { return }
        var y: CGFloat = 16
        var anchors: [MarkdownScrollMap.Anchor] = []
        rowFrames.removeAll(keepingCapacity: true)
        for (widget, inset, sourceLine) in rows {
            anchors.append(.init(sourceLine: Double(sourceLine), previewOffset: Double(y)))
            let available = max(20, width - 40 - inset)
            let height = widget.layoutSize(CGSize(width: available, height: .greatestFiniteMagnitude)).height
            rowFrames.append(CGRect(x: 20 + inset, y: y, width: available, height: height))
            y += height + 6
        }
        measuredWidth = width
        measuredHeight = y + 16
        anchors.append(.init(sourceLine: Double(lineCount), previewOffset: Double(measuredHeight)))
        scrollMap = MarkdownScrollMap(anchors: anchors)
    }
    override func sizeThatFits(_ proposed: CGSize) -> CGSize {
        measure(at: proposed.width)
        return CGSize(width: proposed.width, height: measuredHeight)
    }
    override func layoutSubviews() {
        measure(at: bounds.width)
        guard positionedWidth != bounds.width else { return }
        for (row, frame) in zip(rows, rowFrames) {
            row.0.frame = frame
            row.0.layout()
        }
        positionedWidth = bounds.width
    }
    private func firstRow(endingAfter y: CGFloat) -> Int {
        var low = 0, high = rowFrames.count
        while low < high {
            let middle = (low + high) / 2
            if rowFrames[middle].maxY <= y { low = middle + 1 } else { high = middle }
        }
        return low
    }
    override func hitTest(_ point: CGPoint) -> Widget? {
        guard isHitTestVisible, isEnabled, frame.contains(point) else { return nil }
        let local = CGPoint(x: point.x - frame.minX, y: point.y - frame.minY)
        let index = firstRow(endingAfter: local.y)
        if rows.indices.contains(index), rowFrames[index].contains(local), let hit = rows[index].0.hitTest(local) { return hit }
        return self
    }
    override func renderChildren(into encoder: any GfxRenderCommandEncoder, context: inout WidgetRenderContext) {
        guard let parent else { return }
        let top = -frame.minY, bottom = top + parent.bounds.height
        var index = firstRow(endingAfter: top)
        while index < rows.count, rowFrames[index].minY < bottom {
            rows[index].0.render(into: encoder, context: &context)
            index += 1
        }
    }
}

private final class MarkdownInline: Widget {
    private var words: [TextWidget] = []
    private var measuredWidth: CGFloat?
    private var positionedWidth: CGFloat?
    private var wordFrames: [CGRect] = []
    init(renderer: TextRenderer, text: String, size: Float, bold: Bool, baseURL: URL, openLink: @escaping (URL) -> Void) {
        super.init()
        // Keep formatting per word so native widgets can wrap at word boundaries.
        let pattern = #"\*\*(.+?)\*\*|__(.+?)__|\*(.+?)\*|_(.+?)_|`([^`]+)`|\[([^\]]+)\]\(([^)]+)\)"#
        let regex = try! NSRegularExpression(pattern: pattern)
        let ns = text as NSString
        var end = 0
        func add(_ string: String, _ strong: Bool = false, _ code: Bool = false, _ link: URL? = nil, _ italic: Bool = false) {
            let font = FontRegistry.shared.renderer(for: code ? .mono : .custom(strong || bold ? "semibold" : (italic ? "italic" : "regular"))) ?? renderer
            for word in string.components(separatedBy: " ").enumerated() {
                let label = MarkdownWord(textRenderer: font)
                label.string = word.element + (word.offset < string.components(separatedBy: " ").count - 1 ? " " : "")
                label.fontSize = size
                label.link = link
                label.openLink = openLink
                label.isCode = code
                if link != nil { label.cursor = .pointingHand }
                words.append(label)
                addChild(label)
            }
        }
        for match in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            if match.range.location > end { add(ns.substring(with: NSRange(location: end, length: match.range.location - end))) }
            func group(_ n: Int) -> String? { match.range(at: n).location == NSNotFound ? nil : ns.substring(with: match.range(at: n)) }
            if let s = group(1) ?? group(2) { add(s, true) }
            else if let s = group(3) ?? group(4) { add(s, false, false, nil, true) }
            else if let s = group(5) { add(s, false, true) }
            else if let s = group(6), let target = group(7) { add(s, false, false, URL(string: target, relativeTo: baseURL.appendingPathComponent(""))) }
            end = NSMaxRange(match.range)
        }
        if end < ns.length { add(ns.substring(from: end)) }
    }
    private func frames(_ width: CGFloat) -> [CGRect] {
        if measuredWidth == width { return wordFrames }
        var x: CGFloat = 0, y: CGFloat = 0, height: CGFloat = 0
        wordFrames = words.map { word in
            let size = word.layoutSize(CGSize(width: width, height: .greatestFiniteMagnitude))
            if x > 0 && x + size.width > width { x = 0; y += max(20, height); height = 0 }
            let frame = CGRect(x: x, y: y, width: min(width, size.width), height: max(20, size.height))
            x += size.width
            height = max(height, frame.height)
            return frame
        }
        measuredWidth = width
        return wordFrames
    }
    override func sizeThatFits(_ proposed: CGSize) -> CGSize { CGSize(width: proposed.width, height: frames(proposed.width).map(\.maxY).max() ?? 20) }
    override func layoutSubviews() {
        guard positionedWidth != bounds.width else { return }
        for (word, frame) in zip(words, frames(bounds.width)) { word.frame = frame; word.layout() }
        positionedWidth = bounds.width
    }
}
private final class MarkdownWord: TextWidget {
    var link: URL?
    var openLink: (URL) -> Void = { _ in }
    var isCode = false
    override func layoutSubviews() { color = link != nil || isCode ? theme.accent : theme.textPrimary; super.layoutSubviews() }
    override func touchBegan(at localPoint: CGPoint) -> Bool { link != nil }
    override func touchEnded(at localPoint: CGPoint) -> Bool { if bounds.contains(localPoint), let link { openLink(link) }; return link != nil }
}
private final class MarkdownSpace: Widget {
    let height: CGFloat
    init(height: CGFloat) { self.height = height; super.init() }
    override func sizeThatFits(_ proposed: CGSize) -> CGSize { CGSize(width: proposed.width, height: height) }
}
private final class MarkdownImage: Widget {
    let image: ImageWidget
    let ratio: CGFloat
    init(image: ImageWidget, ratio: CGFloat) { self.image = image; self.ratio = ratio; super.init(); addChild(image) }
    override func sizeThatFits(_ proposed: CGSize) -> CGSize { CGSize(width: proposed.width, height: min(500, proposed.width / max(0.1, ratio))) }
    override func layoutSubviews() { image.frame = bounds; image.layout() }
}
private final class MarkdownTableRow: Widget {
    let cells: [Widget]
    init(cells: [Widget]) { self.cells = cells; super.init(); cells.forEach { addChild($0) } }
    override func sizeThatFits(_ proposed: CGSize) -> CGSize { CGSize(width: proposed.width, height: cells.map { $0.sizeThatFits(CGSize(width: proposed.width / CGFloat(max(1, cells.count)) - 12, height: .greatestFiniteMagnitude)).height }.max() ?? 24) }
    override func layoutSubviews() { let width = bounds.width / CGFloat(max(1, cells.count)); for (i, cell) in cells.enumerated() { cell.frame = CGRect(x: CGFloat(i) * width + 6, y: 0, width: width - 12, height: bounds.height); cell.layout() } }
}

/// Small document toolbar action group, sized to its labels rather than stretched.
private final class MarkdownModeControl: Widget {
    private let labels: [TextWidget]
    private let underline = RectangleWidget()
    private var selected = 1
    private let onChange: (Int) -> Void
    init(renderer: TextRenderer, onChange: @escaping (Int) -> Void) {
        self.onChange = onChange
        labels = [L("Editor"), L("Split"), L("Preview")].map {
            let label = TextWidget(textRenderer: renderer)
            label.string = $0
            label.fontSize = 12
            label.isHitTestVisible = false
            return label
        }
        super.init()
        cursor = .pointingHand
        labels.forEach { addChild($0) }
        underline.isHitTestVisible = false
        addChild(underline)
    }
    override func layoutSubviews() {
        let width = bounds.width / 3
        for (index, label) in labels.enumerated() {
            label.color = index == selected ? theme.textPrimary : theme.textSecondary
            let textWidth = label.width(of: label.string)
            label.frame = CGRect(x: CGFloat(index) * width + (width - textWidth) / 2, y: 0, width: textWidth + 1, height: bounds.height - 3)
            label.setNeedsLayout()
            label.layout()
        }
        underline.color = theme.accent
        underline.frame = CGRect(x: CGFloat(selected) * width + 10, y: bounds.height - 2, width: width - 20, height: 2)
    }
    override func touchBegan(at localPoint: CGPoint) -> Bool { true }
    override func touchEnded(at localPoint: CGPoint) -> Bool {
        guard bounds.contains(localPoint) else { return true }
        let next = min(2, max(0, Int(localPoint.x / max(1, bounds.width / 3))))
        if next != selected { selected = next; setNeedsLayout(); onChange(next) }
        return true
    }
}

private final class MarkdownQuote: Widget {
    private let content: Widget
    private let bar = RectangleWidget()
    init(content: Widget) { self.content = content; super.init(); addChild(bar); addChild(content) }
    override func sizeThatFits(_ proposed: CGSize) -> CGSize {
        let size = content.sizeThatFits(CGSize(width: max(20, proposed.width - 16), height: proposed.height))
        return CGSize(width: proposed.width, height: size.height + 8)
    }
    override func layoutSubviews() {
        bar.color = theme.dividerColor
        bar.frame = CGRect(x: 0, y: 0, width: 3, height: bounds.height)
        content.frame = CGRect(x: 16, y: 4, width: max(20, bounds.width - 16), height: max(0, bounds.height - 8))
        content.layout()
    }
}
