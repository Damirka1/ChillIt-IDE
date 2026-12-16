import AlloyApp
import ChillItCore
import Foundation

enum OPTaskRightTab: Int, CaseIterable {
    case activity = 0
    case files = 1
    case relations = 2
}

/// OpenProject-style right panel inside a task view: Activity (history + comments), Files, and Relations.
final class OPTaskActivityPanel: Widget {
    var onSelectTab: (OPTaskRightTab) -> Void = { _ in }
    var onSendComment: (String) -> Void = { _ in }
    var onOpenAttachment: (OPAttachment) -> Void = { _ in }
    var onOpenRelatedTask: (Int) -> Void = { _ in }

    private let renderer: TextRenderer
    private let boldRenderer: TextRenderer
    private let monoRenderer: TextRenderer
    private let bg = RectangleWidget()
    private let leftBorder = RectangleWidget()
    private let tabDivider = RectangleWidget()
    private let activeUnderline = RectangleWidget()
    private let scroll = ScrollViewWidget()
    private let body = OPActivityBody()
    private let composerDivider = RectangleWidget()
    private let commentRing = RectangleWidget()
    private let commentField: TextField
    private let sendBtn: PrimaryButton
    private var tabButtons: [OPTabHeaderButton] = []

    private var activeTab: OPTaskRightTab
    private var extras: OPTaskExtras
    private var canComment: Bool
    private var loading: Bool

    init(renderer: TextRenderer, boldRenderer: TextRenderer, monoRenderer: TextRenderer,
         tab: OPTaskRightTab, extras: OPTaskExtras, canComment: Bool, loading: Bool) {
        self.renderer = renderer
        self.boldRenderer = boldRenderer
        self.monoRenderer = monoRenderer
        self.activeTab = tab
        self.extras = extras
        self.canComment = canComment
        self.loading = loading
        self.commentField = TextField(textRenderer: renderer, placeholder: L("Add a comment…"))
        self.sendBtn = PrimaryButton(renderer, title: L("Send"), style: .primary) {}
        super.init()
        clipsToBounds = true
        for w in [bg, leftBorder, tabDivider, activeUnderline, composerDivider] as [Widget] {
            w.isHitTestVisible = false
            addChild(w)
        }
        let titles: [(OPTaskRightTab, String)] = [
            (.activity, L("Activity (\(extras.activities.count))")),
            (.files, L("Files (\(extras.attachments.count))")),
            (.relations, L("Relations (\(extras.relations.count))"))
        ]
        for (t, label) in titles {
            let btn = OPTabHeaderButton(boldRenderer, title: label, active: t == tab) { [weak self] in
                self?.onSelectTab(t)
            }
            tabButtons.append(btn)
            addChild(btn)
        }
        scroll.axes = .vertical
        scroll.setContent(body)
        addChild(scroll)
        addChild(commentRing)
        addChild(commentField)
        addChild(sendBtn)
        commentField.onSubmit = { [weak self] text in
            guard let self else { return }
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { self.onSendComment(trimmed) }
        }
        sendBtn.onPress = { [weak self] in
            guard let self else { return }
            let trimmed = self.commentField.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { self.onSendComment(trimmed) }
        }
    }

    override func layoutSubviews() {
        let palette = ChillPalette.of(theme)
        let w = bounds.width, h = bounds.height
        bg.frame = bounds
        bg.color = palette.islandAlt
        leftBorder.frame = CGRect(x: 0, y: 0, width: 1, height: h)
        leftBorder.color = palette.border

        let tabH: CGFloat = 36
        let tabW = max(60, w / CGFloat(max(1, tabButtons.count)))
        for (i, btn) in tabButtons.enumerated() {
            btn.frame = CGRect(x: CGFloat(i) * tabW, y: 0, width: tabW, height: tabH)
            btn.layout()
        }
        tabDivider.frame = CGRect(x: 1, y: tabH - 1, width: max(0, w - 1), height: 1)
        tabDivider.color = palette.border
        activeUnderline.frame = CGRect(x: CGFloat(activeTab.rawValue) * tabW + 8, y: tabH - 2, width: max(0, tabW - 16), height: 2)
        activeUnderline.color = palette.accent

        let showComposer = (activeTab == .activity && canComment)
        let composerH: CGFloat = showComposer ? 48 : 0
        if showComposer {
            composerDivider.frame = CGRect(x: 1, y: h - composerH, width: max(0, w - 1), height: 1)
            composerDivider.color = palette.border
            let btnW: CGFloat = opFittingWidth(renderer, L("Send"), 62, size: 13, padding: 24)
            commentField.frame = CGRect(x: 12, y: h - composerH + 9, width: max(40, w - btnW - 30), height: 30)
            sendBtn.frame = CGRect(x: w - btnW - 12, y: h - composerH + 9, width: btnW, height: 30)
            opFieldBorder(commentRing, commentField.frame, theme)
            commentField.layout()
            sendBtn.layout()
        } else {
            composerDivider.frame = .zero
            commentRing.frame = .zero
            commentField.frame = .zero
            sendBtn.frame = .zero
        }

        let contentW = max(120, w - 16)
        rebuildBody(width: contentW, palette: palette)
        scroll.frame = CGRect(x: 1, y: tabH, width: max(0, w - 1), height: max(0, h - tabH - composerH))
        scroll.layout()
    }

    private func rebuildBody(width: CGFloat, palette: ChillPalette) {
        guard abs(body.builtWidth - width) > 1 || body.children.isEmpty else { return }
        body.builtWidth = width
        body.removeAllChildren()
        let pad: CGFloat = 14
        let innerW = max(80, width - pad * 2)
        var y: CGFloat = 12

        func addLine(_ text: String, x: CGFloat, maxW: CGFloat, size: Float = 12, role: Label.Role = .primary, bold: Bool = false, mono: Bool = false) -> CGFloat {
            let lbl = Label(mono ? monoRenderer : (bold ? boldRenderer : renderer), text, size: size, role: role)
            lbl.wrapsContent = true
            lbl.isHitTestVisible = false
            let sz = lbl.layoutSize(CGSize(width: maxW, height: .greatestFiniteMagnitude))
            let lh = max(16, ceil(sz.height))
            lbl.frame = CGRect(x: x, y: y, width: maxW, height: lh)
            body.addChild(lbl)
            lbl.layout()
            return lh
        }

        if loading && extras.activities.isEmpty && extras.attachments.isEmpty && extras.relations.isEmpty {
            y += addLine(L("Loading activity…"), x: pad, maxW: innerW, size: 12, role: .muted)
            body.contentHeight = y + 20
            return
        }

        switch activeTab {
        case .activity:
            if extras.activities.isEmpty {
                y += addLine(L("No activity or comments yet."), x: pad, maxW: innerW, size: 12, role: .muted)
            } else {
                for act in extras.activities {
                    // Avatar circle + Author + Timestamp
                    let avSize: CGFloat = 22
                    let av = RectangleWidget()
                    av.isHitTestVisible = false
                    av.frame = CGRect(x: pad, y: y, width: avSize, height: avSize)
                    av.cornerRadius = Float(avSize / 2)
                    av.color = opAvatarColor(for: act.author)
                    body.addChild(av)

                    let initLbl = TextWidget(textRenderer: boldRenderer)
                    initLbl.string = opInitials(for: act.author)
                    initLbl.fontSize = 9
                    initLbl.color = palette.onAccent
                    initLbl.isHitTestVisible = false
                    let isz = initLbl.layoutSize(CGSize(width: avSize, height: avSize))
                    initLbl.frame = CGRect(x: pad + ((avSize - isz.width) / 2).rounded(),
                                           y: y + ((avSize - isz.height) / 2).rounded(),
                                           width: isz.width + 1, height: isz.height)
                    body.addChild(initLbl)
                    initLbl.layout()

                    let textX = pad + avSize + 8
                    let textW = max(60, innerW - avSize - 8)
                    let headerText = act.createdAt.isEmpty ? act.author : "\(act.author)  ·  \(opDisplayDates(act.createdAt))"
                    y += addLine(headerText, x: textX, maxW: textW, size: 11, role: .secondary, bold: true) + 4

                    if !act.comment.isEmpty {
                        let cardBg = RectangleWidget()
                        cardBg.isHitTestVisible = false
                        cardBg.cornerRadius = 6
                        cardBg.color = palette.island
                        let commentLbl = Label(renderer, act.comment, size: 12, role: .primary)
                        commentLbl.wrapsContent = true
                        commentLbl.isHitTestVisible = false
                        let csz = commentLbl.layoutSize(CGSize(width: textW - 16, height: .greatestFiniteMagnitude))
                        let ch = max(18, ceil(csz.height))
                        cardBg.frame = CGRect(x: textX, y: y, width: textW, height: ch + 12)
                        commentLbl.frame = CGRect(x: textX + 8, y: y + 6, width: textW - 16, height: ch)
                        body.addChild(cardBg)
                        body.addChild(commentLbl)
                        commentLbl.layout()
                        y += ch + 16
                    }

                    for detail in act.details {
                        y += addLine("•  " + opDisplayDates(detail), x: textX, maxW: textW, size: 11, role: .secondary) + 2
                    }

                    // Hairline separator between activities
                    let sep = RectangleWidget()
                    sep.isHitTestVisible = false
                    sep.frame = CGRect(x: pad, y: y + 6, width: innerW, height: 1)
                    sep.color = SIMD4<Float>(palette.border.x, palette.border.y, palette.border.z, 0.5)
                    body.addChild(sep)
                    y += 14
                }
            }

        case .files:
            if extras.attachments.isEmpty {
                y += addLine(L("No files attached to this task."), x: pad, maxW: innerW, size: 12, role: .muted)
            } else {
                for file in extras.attachments {
                    let rowH: CGFloat = 46
                    let card = RectangleWidget()
                    card.isHitTestVisible = false
                    card.frame = CGRect(x: pad, y: y, width: innerW, height: rowH)
                    card.cornerRadius = 6
                    card.color = palette.island
                    body.addChild(card)

                    let nameLbl = Label(boldRenderer, file.fileName, size: 12, role: .primary)
                    nameLbl.clipsToBounds = true
                    nameLbl.isHitTestVisible = false
                    nameLbl.frame = CGRect(x: pad + 10, y: y + 6, width: max(40, innerW - 108), height: 17)
                    body.addChild(nameLbl)
                    nameLbl.layout()

                    let meta = [file.formattedSize, file.author, opDisplayDates(file.createdAt)].filter { !$0.isEmpty }.joined(separator: "  ·  ")
                    let metaLbl = Label(renderer, meta, size: 10, role: .muted)
                    metaLbl.clipsToBounds = true
                    metaLbl.isHitTestVisible = false
                    metaLbl.frame = CGRect(x: pad + 10, y: y + 24, width: max(40, innerW - 108), height: 15)
                    body.addChild(metaLbl)
                    metaLbl.layout()

                    let openBtn = PrimaryButton(renderer, title: L("Open ↗"), style: .secondary) { [weak self] in
                        self?.onOpenAttachment(file)
                    }
                    openBtn.frame = CGRect(x: pad + innerW - 94, y: y + 9, width: 86, height: 28)
                    body.addChild(openBtn)
                    openBtn.layout()
                    y += rowH + 8
                }
            }

        case .relations:
            if extras.relations.isEmpty {
                y += addLine(L("No related tasks."), x: pad, maxW: innerW, size: 12, role: .muted)
            } else {
                for rel in extras.relations {
                    let row = OPRelationRow(renderer: renderer, bold: boldRenderer, mono: monoRenderer, relation: rel) { [weak self] in
                        self?.onOpenRelatedTask(rel.targetID)
                    }
                    row.frame = CGRect(x: pad, y: y, width: innerW, height: 42)
                    body.addChild(row)
                    row.layout()
                    y += 48
                }
            }
        }
        body.contentHeight = max(120, y + 16)
    }
}

private final class OPActivityBody: Widget {
    var builtWidth: CGFloat = 0
    var contentHeight: CGFloat = 120
    override func sizeThatFits(_ proposed: CGSize) -> CGSize {
        CGSize(width: proposed.width, height: contentHeight)
    }
}

private final class OPTabHeaderButton: Widget {
    private let label: Label
    private let active: Bool
    private let action: () -> Void
    private var hovered = false

    init(_ renderer: TextRenderer, title: String, active: Bool, action: @escaping () -> Void) {
        self.active = active
        self.action = action
        self.label = Label(renderer, title, size: 11, role: active ? .accent : .secondary)
        super.init()
        cursor = .pointingHand
        label.isHitTestVisible = false
        label.clipsToBounds = true
        addChild(label)
    }

    override func layoutSubviews() {
        let sz = label.layoutSize(bounds.size)
        let x = max(4, ((bounds.width - sz.width) / 2).rounded())
        let y = max(0, ((bounds.height - sz.height) / 2).rounded())
        label.frame = CGRect(x: x, y: y, width: min(bounds.width - 8, sz.width + 2), height: sz.height)
        label.layout()
    }

    override var wantsHover: Bool { true }
    override func hoverBegan() { hovered = true; setNeedsLayout() }
    override func hoverEnded() { hovered = false; setNeedsLayout() }
    override func touchBegan(at localPoint: CGPoint) -> Bool { true }
    override func touchEnded(at localPoint: CGPoint) -> Bool {
        if bounds.contains(localPoint) { action() }
        return true
    }
}

private final class OPRelationRow: Widget {
    private let bg = RectangleWidget()
    private let kindLabel: Label
    private let idLabel: Label
    private let titleLabel: Label
    private let action: () -> Void
    private var hovered = false

    init(renderer: TextRenderer, bold: TextRenderer, mono: TextRenderer, relation: OPRelation, action: @escaping () -> Void) {
        self.action = action
        kindLabel = Label(bold, relation.kind.uppercased(), size: 10, role: .accent)
        idLabel = Label(mono, "#\(relation.targetID)", size: 11, role: .muted)
        titleLabel = Label(renderer, relation.targetTitle, size: 12, role: .primary)
        super.init()
        clipsToBounds = true
        cursor = .pointingHand
        for w in [bg, kindLabel, idLabel, titleLabel] as [Widget] {
            w.isHitTestVisible = false
            w.clipsToBounds = true
            addChild(w)
        }
    }

    override func layoutSubviews() {
        let palette = ChillPalette.of(theme)
        bg.frame = bounds
        bg.cornerRadius = 6
        bg.color = hovered ? palette.hover : palette.island
        kindLabel.frame = CGRect(x: 10, y: 5, width: 84, height: 14)
        idLabel.frame = CGRect(x: 96, y: 5, width: 64, height: 14)
        titleLabel.frame = CGRect(x: 10, y: 20, width: max(40, bounds.width - 20), height: 17)
        for w in [kindLabel, idLabel, titleLabel] as [Widget] { w.layout() }
    }

    override var wantsHover: Bool { true }
    override func hoverBegan() { hovered = true; setNeedsLayout() }
    override func hoverEnded() { hovered = false; setNeedsLayout() }
    override func touchBegan(at localPoint: CGPoint) -> Bool { true }
    override func touchEnded(at localPoint: CGPoint) -> Bool {
        if bounds.contains(localPoint) { action() }
        return true
    }
}
