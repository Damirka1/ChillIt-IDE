import AlloyApp
import ChillItCore
import Foundation

/// Styled fenced code block card with rounded border, language tag, and syntax-highlighted lines.
final class MarkdownCodeCard: Widget {
    private let border = RectangleWidget()
    private let bg = RectangleWidget()
    private let langLabel: Label?
    private let lines: [TextWidget]

    init(renderer: TextRenderer, languageName: String, codeLines: [String], theme: WidgetTheme) {
        let mono = FontRegistry.shared.renderer(for: .mono) ?? renderer
        let lang = SourceLanguage(fileName: "code." + languageName)
        let highlight = ChillHighlighter.make(for: lang)
        self.langLabel = languageName.isEmpty ? nil : Label(renderer, languageName.lowercased(), size: 10, role: .muted)
        self.lines = codeLines.map { raw in
            let w = TextWidget(textRenderer: mono)
            w.fontSize = 12
            w.spans = highlight(raw.isEmpty ? " " : raw, theme)
            w.isHitTestVisible = false
            w.clipsToBounds = true
            return w
        }
        super.init()
        clipsToBounds = true
        for w in [border, bg] as [Widget] { w.isHitTestVisible = false; addChild(w) }
        if let langLabel { langLabel.isHitTestVisible = false; addChild(langLabel) }
        lines.forEach { addChild($0) }
    }

    override func sizeThatFits(_ proposed: CGSize) -> CGSize {
        let topPad: CGFloat = langLabel != nil ? 24 : 10
        let h = topPad + CGFloat(max(1, lines.count)) * 18 + 10
        return CGSize(width: proposed.width, height: h)
    }

    override func layoutSubviews() {
        let palette = ChillPalette.of(theme)
        border.frame = bounds
        border.cornerRadius = 7
        border.color = palette.border
        bg.frame = bounds.insetBy(dx: 1, dy: 1)
        bg.cornerRadius = 6
        bg.color = palette.islandAlt
        var y: CGFloat = 10
        if let langLabel {
            langLabel.frame = CGRect(x: 12, y: 5, width: max(0, bounds.width - 24), height: 15)
            langLabel.layout()
            y = 24
        }
        for line in lines {
            line.frame = CGRect(x: 12, y: y, width: max(0, bounds.width - 24), height: 18)
            line.layout()
            y += 18
        }
    }
}

/// Visual checkbox item for Markdown task lists (`- [ ]` / `- [x]`).
final class MarkdownChecklistItem: Widget {
    private let boxBorder = RectangleWidget()
    private let boxFill = RectangleWidget()
    private let checkMark: TextWidget?
    private let content: Widget
    private let checked: Bool

    init(renderer: TextRenderer, checked: Bool, content: Widget) {
        self.checked = checked
        self.content = content
        if checked {
            let mark = TextWidget(textRenderer: renderer)
            mark.string = "✓"
            mark.fontSize = 11
            mark.isHitTestVisible = false
            self.checkMark = mark
        } else {
            self.checkMark = nil
        }
        super.init()
        for w in [boxBorder, boxFill] as [Widget] { w.isHitTestVisible = false; addChild(w) }
        if let checkMark { addChild(checkMark) }
        addChild(content)
    }

    override func sizeThatFits(_ proposed: CGSize) -> CGSize {
        let cw = max(40, proposed.width - 24)
        let ch = content.layoutSize(CGSize(width: cw, height: .greatestFiniteMagnitude)).height
        return CGSize(width: proposed.width, height: max(22, ch))
    }

    override func layoutSubviews() {
        let palette = ChillPalette.of(theme)
        let box = CGRect(x: 0, y: 3, width: 15, height: 15)
        boxBorder.frame = box
        boxBorder.cornerRadius = 4
        boxBorder.color = checked ? palette.success : palette.border
        boxFill.frame = checked ? box : box.insetBy(dx: 1.2, dy: 1.2)
        boxFill.cornerRadius = checked ? 4 : 3
        boxFill.color = checked ? palette.success : palette.island
        if let checkMark {
            checkMark.color = palette.onAccent
            checkMark.frame = CGRect(x: 3, y: 2, width: 12, height: 16)
            checkMark.layout()
        }
        content.frame = CGRect(x: 24, y: 0, width: max(0, bounds.width - 24), height: bounds.height)
        content.layout()
    }
}

/// Styled GitHub / OpenProject callout alert (`> [!NOTE]`, `> [!TIP]`, `> [!WARNING]`, `> [!CAUTION]`, `> [!IMPORTANT]`).
final class MarkdownCallout: Widget {
    enum Kind: String {
        case note = "NOTE", tip = "TIP", important = "IMPORTANT", warning = "WARNING", caution = "CAUTION"
    }
    private let bg = RectangleWidget()
    private let bar = RectangleWidget()
    private let title: TextWidget
    private let body: Widget
    private let kind: Kind

    init(renderer: TextRenderer, kind: Kind, body: Widget) {
        self.kind = kind
        self.body = body
        let bold = FontRegistry.shared.renderer(for: .custom("semibold")) ?? renderer
        self.title = TextWidget(textRenderer: bold)
        self.title.string = Localization.text(kind.rawValue)
        self.title.fontSize = 11
        self.title.isHitTestVisible = false
        super.init()
        for w in [bg, bar, title] as [Widget] { w.isHitTestVisible = false; addChild(w) }
        addChild(body)
    }

    private func accentColor(_ palette: ChillPalette) -> SIMD4<Float> {
        switch kind {
        case .note: return palette.info
        case .tip: return palette.success
        case .important: return SIMD4<Float>(0.58, 0.2, 0.92, 1)
        case .warning: return palette.warning
        case .caution: return palette.danger
        }
    }

    override func sizeThatFits(_ proposed: CGSize) -> CGSize {
        let bw = max(40, proposed.width - 24)
        let bh = body.layoutSize(CGSize(width: bw, height: .greatestFiniteMagnitude)).height
        return CGSize(width: proposed.width, height: bh + 34)
    }

    override func layoutSubviews() {
        let palette = ChillPalette.of(theme)
        let accent = accentColor(palette)
        bg.frame = bounds
        bg.cornerRadius = 6
        bg.color = SIMD4<Float>(accent.x, accent.y, accent.z, OPVisualStyle.isDark(theme) ? 0.14 : 0.09)
        bar.frame = CGRect(x: 0, y: 0, width: 3.5, height: bounds.height)
        bar.cornerRadius = 2
        bar.color = accent
        title.color = accent
        title.frame = CGRect(x: 14, y: 7, width: max(0, bounds.width - 24), height: 16)
        title.layout()
        body.frame = CGRect(x: 14, y: 25, width: max(0, bounds.width - 24), height: max(0, bounds.height - 32))
        body.layout()
    }
}

/// Async remote/OpenProject image placeholder that swaps to an `ImageWidget` once loaded.
final class MarkdownRemoteImage: Widget {
    private let bg = RectangleWidget()
    private let statusLabel: Label
    private var imageWidget: ImageWidget?
    private var ratio: CGFloat = 16.0 / 9.0

    init(renderer: TextRenderer, alt: String, texture: (any GfxTexture)?) {
        statusLabel = Label(renderer, alt.isEmpty ? L("Loading image…") : L("Loading: \(alt)…"), size: 11, role: .muted)
        super.init()
        clipsToBounds = true
        bg.isHitTestVisible = false
        statusLabel.isHitTestVisible = false
        addChild(bg)
        addChild(statusLabel)
        if let texture { setTexture(texture) }
    }

    func setTexture(_ texture: any GfxTexture) {
        imageWidget?.removeFromParent()
        let img = ImageWidget(texture: texture)
        img.contentMode = .fit
        imageWidget = img
        ratio = CGFloat(texture.width) / CGFloat(max(1, texture.height))
        statusLabel.string = ""
        addChild(img)
        setNeedsLayout()
    }

    override func sizeThatFits(_ proposed: CGSize) -> CGSize {
        if imageWidget != nil {
            return CGSize(width: proposed.width, height: min(460, proposed.width / max(0.2, ratio)))
        }
        return CGSize(width: proposed.width, height: 42)
    }

    override func layoutSubviews() {
        let palette = ChillPalette.of(theme)
        if let img = imageWidget {
            bg.frame = .zero
            statusLabel.frame = .zero
            img.frame = bounds
            img.layout()
        } else {
            bg.frame = bounds
            bg.cornerRadius = 6
            bg.color = palette.islandAlt
            statusLabel.frame = CGRect(x: 12, y: 0, width: max(0, bounds.width - 24), height: bounds.height)
            statusLabel.layout()
        }
    }
}
