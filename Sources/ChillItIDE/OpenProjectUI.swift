import AlloyApp
import ChillItCore
import Foundation

/// Network values stay ISO 8601. Only format dates at the UI boundary.
func opDisplayDates(_ text: String) -> String {
    text.replacingOccurrences(of: #"\b(\d{4})-(\d{2})-(\d{2})\b"#, with: "$1.$2.$3", options: .regularExpression)
        .replacingOccurrences(of: #"\b(\d{2})\.(\d{2})\.(\d{4})\b"#, with: "$3.$2.$1", options: .regularExpression)
}

func opWireDate(_ value: String) -> String {
    value.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ".", with: "-")
}

// MARK: - Semantic Colors for Status, Priority & Type (RU + EN, Light + Dark)

enum OPVisualStyle {
    struct BadgeColors {
        let fill: SIMD4<Float>
        let dot: SIMD4<Float>
        let text: SIMD4<Float>
    }

    private static func rgba(_ hex: UInt32, _ alpha: Float = 1) -> SIMD4<Float> {
        SIMD4<Float>(
            Float((hex >> 16) & 0xFF) / 255,
            Float((hex >> 8) & 0xFF) / 255,
            Float(hex & 0xFF) / 255,
            alpha
        )
    }

    static func isDark(_ theme: WidgetTheme) -> Bool {
        theme.cardBackground == ChillPalette.dark.island
    }

    static func statusBadge(for rawName: String, theme: WidgetTheme) -> BadgeColors {
        let s = rawName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let dark = isDark(theme)
        // Closed / Done / Resolved
        if s.contains("закрыт") || s.contains("выполн") || s.contains("готов") || s.contains("решен")
            || s.contains("closed") || s.contains("done") || s.contains("resolved") || s.contains("complete") {
            return dark
                ? BadgeColors(fill: rgba(0x1F4D2E, 0.55), dot: rgba(0x4ADE80), text: rgba(0x86EFAC))
                : BadgeColors(fill: rgba(0xE6F6EC), dot: rgba(0x16A34A), text: rgba(0x15803D))
        }
        // In Progress / Active
        if s.contains("процесс") || s.contains("работ") || s.contains("разработ")
            || s.contains("progress") || s.contains("active") || s.contains("developing") {
            return dark
                ? BadgeColors(fill: rgba(0x1E3A5F, 0.65), dot: rgba(0x60A5FA), text: rgba(0x93C5FD))
                : BadgeColors(fill: rgba(0xE8F1FE), dot: rgba(0x2563EB), text: rgba(0x1D4ED8))
        }
        // In Review / Testing / QA
        if s.contains("провер") || s.contains("тест") || s.contains("ревью") || s.contains("соглас")
            || s.contains("review") || s.contains("test") || s.contains("qa") || s.contains("verify") {
            return dark
                ? BadgeColors(fill: rgba(0x3B2364, 0.60), dot: rgba(0xC084FC), text: rgba(0xD8B4FE))
                : BadgeColors(fill: rgba(0xF3E8FF), dot: rgba(0x9333EA), text: rgba(0x7E22CE))
        }
        // On Hold / Waiting / Blocked
        if s.contains("ожидан") || s.contains("приостан") || s.contains("блок") || s.contains("пауз")
            || s.contains("hold") || s.contains("wait") || s.contains("block") || s.contains("pause") {
            return dark
                ? BadgeColors(fill: rgba(0x5A3A12, 0.60), dot: rgba(0xFBBF24), text: rgba(0xFDE68A))
                : BadgeColors(fill: rgba(0xFFF3DB), dot: rgba(0xCC8127), text: rgba(0x92510F))
        }
        // Rejected / Cancelled
        if s.contains("отклон") || s.contains("отмен") || s.contains("reject") || s.contains("cancel") {
            return dark
                ? BadgeColors(fill: rgba(0x5C1D24, 0.60), dot: rgba(0xF87171), text: rgba(0xFCA5A5))
                : BadgeColors(fill: rgba(0xFEE2E2), dot: rgba(0xDC2626), text: rgba(0xB91C1C))
        }
        // New / Open / Default
        return dark
            ? BadgeColors(fill: rgba(0x2C3240, 0.85), dot: rgba(0x94A3B8), text: rgba(0xCBD5E1))
            : BadgeColors(fill: rgba(0xF1F5F9), dot: rgba(0x64748B), text: rgba(0x475569))
    }

    private static func ink(_ light: UInt32, _ dark: UInt32, _ theme: WidgetTheme) -> SIMD4<Float> {
        rgba(isDark(theme) ? dark : light)
    }

    static func priorityColor(for rawName: String, theme: WidgetTheme) -> SIMD4<Float> {
        let s = rawName.lowercased()
        func has(_ tokens: String...) -> Bool { tokens.contains { s.contains($0) } }
        if has("немедл", "крит", "immediate", "critical", "blocker", "блокир", "highest", "наивыс") { return ink(0xB42345, 0xFF879D, theme) }
        if has("срочн", "urgent", "very high", "очень высок") { return ink(0xBD4612, 0xFF9466, theme) }
        if has("высок", "high") { return ink(0x925500, 0xFFBF54, theme) }
        if has("низк", "low", "minor") { return ink(0x2364AE, 0x89BDFF, theme) }
        if has("обыч", "норм", "средн", "normal", "medium", "standard") { return ink(0x526783, 0xB1C4DE, theme) }
        return typeDotColor(for: s, theme: theme)
    }

    static func typeDotColor(for rawName: String, theme: WidgetTheme) -> SIMD4<Float> {
        let s = rawName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        func has(_ tokens: String...) -> Bool { tokens.contains { s.contains($0) } }
        if s.isEmpty || s == "—" { return ChillPalette.of(theme).textSecondary }
        if has("фаз", "этап", "phase") { return ink(0x087267, 0x55D7BD, theme) }
        if has("ошиб", "баг", "дефект", "bug", "defect") { return ink(0xB42345, 0xFF879D, theme) }
        if has("вех", "milestone") { return ink(0x995300, 0xFFBF54, theme) }
        if has("эпик", "эпич", "epic") { return ink(0x9E357D, 0xF999DA, theme) }
        if has("истор", "описание пользователя", "story") { return ink(0x387027, 0x9BDA7C, theme) }
        if has("бэклог", "беклог", "backlog") { return ink(0x08768B, 0x66D7EC, theme) }
        if has("фич", "функц", "feature") { return ink(0x713CCE, 0xBF9BFF, theme) }
        if has("задан", "задач", "task") { return ink(0x215BCA, 0x85B4FF, theme) }
        let colors: [(UInt32, UInt32)] = [(0x08768B,0x66D7EC),(0xA54B17,0xFFAB77),(0x6150C0,0xB8ABFF),(0x95581C,0xEDBD80),(0xA43867,0xFF98C5)]
        let index = s.utf8.reduce(0) { ($0 * 31 + Int($1)) % colors.count }
        return ink(colors[index].0, colors[index].1, theme)
    }
}

// MARK: - Full-Column Horizontally Scrollable Table Layout

struct OPTableLayout {
    let contentWidth: CGFloat
    let idX: CGFloat = 12
    let idW: CGFloat = 58
    let typeX: CGFloat = 76
    let typeW: CGFloat = 94
    let subjectX: CGFloat = 178
    let subjectW: CGFloat
    let statusX: CGFloat
    let statusW: CGFloat = 102
    let priorityX: CGFloat
    let priorityW: CGFloat = 88
    let spX: CGFloat
    let spW: CGFloat = 32
    let assigneeX: CGFloat
    let assigneeW: CGFloat = 148
    let startX: CGFloat
    let startW: CGFloat = 80
    let dueX: CGFloat
    let dueW: CGFloat = 80
    let progressX: CGFloat
    let progressW: CGFloat = 76

    init(viewportWidth: CGFloat) {
        let gap: CGFloat = 6
        let rightBlock = statusW + priorityW + spW + assigneeW + startW + dueW + progressW + gap * 6 + 16
        self.contentWidth = max(viewportWidth, subjectX + 320 + 12 + rightBlock)
        self.subjectW = contentWidth - subjectX - rightBlock - 12
        self.statusX = subjectX + subjectW + 12
        self.priorityX = statusX + statusW + gap
        self.spX = priorityX + priorityW + gap
        self.assigneeX = spX + spW + gap
        self.startX = assigneeX + assigneeW + gap
        self.dueX = startX + startW + gap
        self.progressX = dueX + dueW + gap
    }
}

/// Deterministic soft avatar color for user initials circles.
func opAvatarColor(for name: String) -> SIMD4<Float> {
    let palette: [UInt32] = [0x3574F0, 0x208A3C, 0x9333EA, 0xD97706, 0x0891B2, 0xDB3B4B, 0x4F46E5, 0x0D9488]
    let hash = name.unicodeScalars.reduce(0) { ($0 &* 31) &+ Int($1.value) }
    let hex = palette[abs(hash) % palette.count]
    return SIMD4<Float>(Float((hex >> 16) & 0xFF) / 255, Float((hex >> 8) & 0xFF) / 255, Float(hex & 0xFF) / 255, 1)
}

func opInitials(for name: String) -> String {
    let parts = name.split(whereSeparator: \.isWhitespace)
    let letters = [parts.first?.first, parts.count > 1 ? parts[1].first : nil].compactMap { $0 }
    return letters.isEmpty ? "?" : String(letters).uppercased()
}

/// Places a TextWidget mathematically centered vertically inside `rowHeight`.
func placeVerticallyCentered(_ label: TextWidget, x: CGFloat, width: CGFloat, in rowHeight: CGFloat) {
    let textH = max(14, ceil(label.layoutSize(CGSize(width: max(1, width), height: rowHeight)).height))
    let y = ((rowHeight - textH) / 2).rounded()
    label.frame = CGRect(x: x, y: y, width: max(0, width), height: textH)
    label.layout()
}

// MARK: - Refined Controls

final class OPSelectButton: Widget {
    var onPress: (OPSelectButton) -> Void = { _ in }
    private let border = RectangleWidget()
    private let bg = RectangleWidget()
    private let dot = RectangleWidget()
    private let titleLabel: TextWidget
    private let chevron = AssetIcon(.chevronDown, size: 14)
    private var initials: TextWidget?
    private let dotColor: SIMD4<Float>?
    private let customFill: SIMD4<Float>?
    private let customText: SIMD4<Float>?
    private let enabled: Bool
    private var hovered = false

    init(_ renderer: TextRenderer, title: String, avatar: String? = nil, dotColor: SIMD4<Float>? = nil,
         fill: SIMD4<Float>? = nil, textColor: SIMD4<Float>? = nil, enabled: Bool = true) {
        self.dotColor = dotColor
        self.customFill = fill
        self.customText = textColor
        self.enabled = enabled
        titleLabel = TextWidget(textRenderer: renderer)
        titleLabel.string = title
        titleLabel.fontSize = 12
        titleLabel.clipsToBounds = true
        super.init()
        clipsToBounds = true
        cursor = enabled ? .pointingHand : .arrow
        accessibilityLabel = title
        if let avatar {
            let label = TextWidget(textRenderer: renderer)
            label.string = opInitials(for: avatar)
            label.fontSize = 10
            initials = label
        }
        for w in ([border, bg, dot, titleLabel, chevron, initials] as [Widget?]).compactMap({ $0 }) {
            w.isHitTestVisible = false
            addChild(w)
        }
    }

    override func layoutSubviews() {
        let palette = ChillPalette.of(theme)
        border.frame = bounds
        border.cornerRadius = 6
        border.color = customFill != nil ? .zero : (hovered && enabled ? palette.accent : palette.border)
        bg.frame = customFill != nil ? bounds : bounds.insetBy(dx: 1, dy: 1)
        bg.cornerRadius = customFill != nil ? 6 : 5
        bg.color = customFill ?? (hovered && enabled ? palette.hover : palette.island)

        var x: CGFloat = 10
        if let initials, let dotColor {
            dot.frame = CGRect(x: x, y: (bounds.height - 20)/2, width: 20, height: 20)
            dot.cornerRadius = 10
            dot.color = dotColor
            initials.color = palette.onAccent
            let size = initials.layoutSize(dot.frame.size)
            initials.frame = CGRect(x: (dot.frame.midX - size.width/2).rounded(), y: 0, width: size.width + 1, height: bounds.height)
            initials.layout()
            x += 27
        } else if let dotColor {
            dot.frame = CGRect(x: x, y: ((bounds.height - 7) / 2).rounded(), width: 7, height: 7)
            dot.cornerRadius = 3.5
            dot.color = dotColor
            x += 13
        } else {
            dot.frame = .zero
        }
        let rightSpace: CGFloat = enabled ? 22 : 10
        titleLabel.color = customText ?? (enabled ? palette.text : palette.textSecondary)
        titleLabel.frame = CGRect(x: x, y: 0, width: max(0, bounds.width - x - rightSpace), height: bounds.height)
        titleLabel.layout()

        if enabled {
            chevron.color = customText ?? palette.textMuted
            chevron.frame = CGRect(x: bounds.width - 18, y: (bounds.midY - 7).rounded(), width: 14, height: 14)
            chevron.layout()
        } else {
            chevron.frame = .zero
        }
    }

    override var wantsHover: Bool { enabled }
    override func hoverBegan() { hovered = true; setNeedsLayout() }
    override func hoverEnded() { hovered = false; setNeedsLayout() }
    override func touchBegan(at localPoint: CGPoint) -> Bool { enabled }
    override func touchEnded(at localPoint: CGPoint) -> Bool {
        if enabled && bounds.contains(localPoint) { onPress(self) }
        return enabled
    }
}

final class OPStatusPill: Widget {
    private let bg = RectangleWidget()
    private let dot = RectangleWidget()
    private let label: TextWidget
    private let rawName: String

    init(_ renderer: TextRenderer, name: String) {
        self.rawName = name
        label = TextWidget(textRenderer: renderer)
        label.string = name.isEmpty ? "—" : name
        label.fontSize = 11
        label.clipsToBounds = true
        super.init()
        clipsToBounds = true
        isHitTestVisible = false
        for w in [bg, dot, label] as [Widget] { w.isHitTestVisible = false; addChild(w) }
    }

    override func layoutSubviews() {
        let style = OPVisualStyle.statusBadge(for: rawName, theme: theme)
        let textW = min(max(0, bounds.width - 24), ceil(label.layoutSize(bounds.size).width))
        let pillW = min(bounds.width, textW + 24)
        let pillH: CGFloat = min(22, bounds.height)
        let py = ((bounds.height - pillH) / 2).rounded()
        bg.frame = CGRect(x: 0, y: py, width: pillW, height: pillH)
        bg.cornerRadius = Float(pillH / 2)
        bg.color = style.fill
        dot.frame = CGRect(x: 8, y: py + ((pillH - 6) / 2).rounded(), width: 6, height: 6)
        dot.cornerRadius = 3
        dot.color = style.dot
        label.color = style.text
        label.frame = CGRect(x: 18, y: py, width: max(0, pillW - 24), height: pillH)
        label.layout()
    }
}

/// `minimum`, or more when the translated title needs it.
func opFittingWidth(_ renderer: TextRenderer, _ title: String, _ minimum: CGFloat, size: Float = 12, padding: CGFloat = 20) -> CGFloat {
    max(minimum, ceil(Label(renderer, title, size: size).layoutSize(CGSize(width: 1000, height: 30)).width) + padding)
}

final class OPChip: Widget {
    private let bg = RectangleWidget()
    private let border = RectangleWidget()
    private let label: Label
    private let active: Bool
    private let danger: Bool
    private let action: () -> Void
    private var hovered = false

    init(_ renderer: TextRenderer, title: String, active: Bool, danger: Bool = false, action: @escaping () -> Void) {
        self.active = active
        self.danger = danger
        self.action = action
        label = Label(renderer, title, size: 12, role: active ? (danger ? .danger : .accent) : .secondary)
        super.init()
        cursor = .pointingHand
        accessibilityLabel = title
        for w in [border, bg, label] as [Widget] { w.isHitTestVisible = false; addChild(w) }
    }

    override func layoutSubviews() {
        let palette = ChillPalette.of(theme)
        border.frame = bounds
        border.cornerRadius = 13
        border.color = active ? (danger ? palette.danger : palette.tabSelectedBorder) : palette.border
        bg.frame = bounds.insetBy(dx: 1, dy: 1)
        bg.cornerRadius = 12
        bg.color = active ? palette.tabSelected : (hovered ? palette.hover : palette.island)
        let s = label.layoutSize(bounds.size)
        label.frame = CGRect(x: ((bounds.width - s.width) / 2).rounded(), y: 0, width: s.width, height: bounds.height)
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

final class OPProjectRow: Widget {
    private let bg = RectangleWidget()
    private let bar = RectangleWidget()
    private let chevron: AssetIcon?
    private let title: Label
    private let star: Label?
    private let depth: Int
    private let selected: Bool
    private let isFavorite: Bool
    private let onSelect: (_ additive: Bool) -> Void
    private let onToggleExpand: () -> Void
    private let onToggleFavorite: () -> Void
    private var hovered = false

    init(_ renderer: TextRenderer, title text: String, depth: Int, hasChildren: Bool, isExpanded: Bool,
         isFavorite: Bool, showStar: Bool, selected: Bool,
         onSelect: @escaping (Bool) -> Void, onToggleExpand: @escaping () -> Void, onToggleFavorite: @escaping () -> Void) {
        self.depth = depth
        self.selected = selected
        self.isFavorite = isFavorite
        self.onSelect = onSelect
        self.onToggleExpand = onToggleExpand
        self.onToggleFavorite = onToggleFavorite
        self.chevron = hasChildren ? AssetIcon(isExpanded ? .chevronDown : .chevronRight, size: 14) : nil
        self.title = Label(renderer, text, size: 12, role: selected ? .primary : .secondary)
        self.star = showStar ? Label(renderer, isFavorite ? "★" : "☆", size: 12, role: isFavorite ? .warning : .muted) : nil
        super.init()
        clipsToBounds = true
        cursor = .pointingHand
        accessibilityLabel = text
        for w in [bg, bar, title] as [Widget] { w.isHitTestVisible = false; addChild(w) }
        if let chevron { chevron.isHitTestVisible = false; addChild(chevron) }
        if let star { star.isHitTestVisible = false; addChild(star) }
        title.clipsToBounds = true
    }

    override func layoutSubviews() {
        let palette = ChillPalette.of(theme)
        bg.frame = bounds
        bg.cornerRadius = 6
        bg.color = selected ? palette.selectionActive : (hovered ? palette.hover : .zero)
        bar.frame = selected ? CGRect(x: 0, y: 5, width: 3, height: max(0, bounds.height - 10)) : .zero
        bar.cornerRadius = 1.5
        bar.color = palette.accent
        let indent = CGFloat(depth * 14) + 8
        if let chevron {
            chevron.color = palette.textSecondary
            chevron.frame = CGRect(x: indent, y: (bounds.midY - 7).rounded(), width: 14, height: 14)
            chevron.layout()
        }
        let textX = indent + (chevron != nil ? 16 : 4)
        let starW: CGFloat = star != nil && (hovered || isFavorite) ? 22 : 0
        title.frame = CGRect(x: textX, y: 0, width: max(0, bounds.width - textX - starW - 6), height: bounds.height)
        title.layout()
        if let star {
            star.frame = starW > 0 ? CGRect(x: bounds.width - 22, y: 0, width: 18, height: bounds.height) : .zero
            star.layout()
        }
    }

    override var wantsHover: Bool { true }
    override func hoverBegan() { hovered = true; setNeedsLayout() }
    override func hoverEnded() { hovered = false; setNeedsLayout() }
    override func touchBegan(at localPoint: CGPoint) -> Bool { true }
    override func touchEnded(at localPoint: CGPoint) -> Bool {
        guard bounds.contains(localPoint) else { return true }
        let indent = CGFloat(depth * 14) + 8
        if chevron != nil, localPoint.x <= indent + 16 {
            onToggleExpand()
            return true
        }
        if star != nil, localPoint.x >= bounds.width - 24 {
            onToggleFavorite()
            return true
        }
        onSelect(false)
        return true
    }
}

final class OPGroupHeaderRow: Widget {
    private let chevron = AssetIcon(.chevronDown, size: 14)
    private let bg = RectangleWidget()
    private let title: Label

    init(_ boldRenderer: TextRenderer, title text: String, count: Int) {
        title = Label(boldRenderer, "\(text)   ·   \(count)", size: 12, role: .secondary)
        super.init()
        clipsToBounds = true
        for w in [bg, chevron, title] as [Widget] { w.isHitTestVisible = false; addChild(w) }
    }

    override func layoutSubviews() {
        let palette = ChillPalette.of(theme)
        bg.frame = CGRect(x: 0, y: 5, width: max(0, bounds.width - 14), height: max(0, bounds.height - 8))
        bg.cornerRadius = 5
        bg.color = palette.islandAlt
        chevron.color = palette.textSecondary
        chevron.frame = CGRect(x: 8, y: (bg.frame.midY - 7).rounded(), width: 14, height: 14)
        chevron.layout()
        title.frame = CGRect(x: 26, y: 5, width: max(0, bounds.width - 50), height: max(0, bounds.height - 8))
        title.layout()
    }
}

final class OPTaskRow: Widget {
    private let bg = RectangleWidget()
    private let divider = RectangleWidget()
    private let accentBar = RectangleWidget()
    private let idLabel: Label
    private let typeLabel: TextWidget
    private let titleLabel: Label
    private let subtitleLabel: Label?
    private let statusPill: OPStatusPill
    private let priorityDot = RectangleWidget()
    private let priorityLabel: TextWidget
    private let spLabel: Label
    private let avatarBg = RectangleWidget()
    private let avatarInitials: TextWidget?
    private let assigneeLabel: Label
    private let startLabel: Label
    private let dueLabel: Label
    private let progTrack = RectangleWidget()
    private let progFill = RectangleWidget()
    private let progLabel: Label

    private let task: OPTask
    private let cols: OPTableLayout
    var selected: Bool { didSet { if selected != oldValue { setNeedsLayout() } } }
    private let overdue: Bool
    private let hasAssignee: Bool
    /// A finished click and its number in a row: 1 selects, 2 opens.
    private let onClick: (Int) -> Void
    private let onContextMenu: (CGPoint) -> Void
    private var clickCount = 1
    private var hover = false

    init(_ renderer: TextRenderer, bold: TextRenderer, mono: TextRenderer, task: OPTask, cols: OPTableLayout,
         showProject: Bool, selected: Bool, overdue: Bool, onClick: @escaping (Int) -> Void,
         onContextMenu: @escaping (CGPoint) -> Void) {
        self.task = task
        self.cols = cols
        self.selected = selected
        self.overdue = overdue
        self.onClick = onClick
        self.onContextMenu = onContextMenu
        let assigneeName = task.links["assignee"]?.name
        self.hasAssignee = (assigneeName != nil)

        idLabel = Label(mono, "#\(task.id)", size: 12, role: .muted)
        let typeName = (task.links["type"]?.name ?? "—").uppercased()
        typeLabel = TextWidget(textRenderer: bold)
        typeLabel.string = typeName
        typeLabel.fontSize = 11

        titleLabel = Label(renderer, task.subject, size: 13, role: .primary)
        subtitleLabel = showProject ? Label(renderer, task.project.name, size: 11, role: .muted) : nil

        let statusName = task.links["status"]?.name ?? "—"
        statusPill = OPStatusPill(renderer, name: statusName)

        let priorityName = task.links["priority"]?.name ?? "—"
        priorityLabel = TextWidget(textRenderer: renderer)
        priorityLabel.string = priorityName
        priorityLabel.fontSize = 12

        spLabel = Label(mono, task.storyPoints.map(String.init) ?? "—", size: 12, role: task.storyPoints != nil ? .primary : .muted)

        if let name = assigneeName {
            let initLbl = TextWidget(textRenderer: bold)
            initLbl.string = opInitials(for: name)
            initLbl.fontSize = 9
            initLbl.isHitTestVisible = false
            avatarInitials = initLbl
            assigneeLabel = Label(renderer, name, size: 12, role: .primary)
        } else {
            avatarInitials = nil
            assigneeLabel = Label(renderer, L("Unassigned"), size: 12, role: .muted)
        }

        startLabel = Label(mono, task.startDate.isEmpty ? "—" : opDisplayDates(task.startDate), size: 11, role: task.startDate.isEmpty ? .muted : .secondary)
        dueLabel = Label(mono, task.due.isEmpty ? "—" : opDisplayDates(task.due), size: 11, role: overdue ? .danger : (task.due.isEmpty ? .muted : .secondary))

        let pct = task.percentageDone
        progLabel = Label(mono, pct.map { "\($0)%" } ?? "—", size: 11, role: pct != nil ? .secondary : .muted)

        super.init()
        clipsToBounds = true
        cursor = .pointingHand
        accessibilityLabel = "#\(task.id) \(task.subject)"
        for w in [bg, divider, accentBar, idLabel, typeLabel, titleLabel, statusPill,
                  priorityDot, priorityLabel, spLabel, avatarBg, assigneeLabel,
                  startLabel, dueLabel, progTrack, progFill, progLabel] as [Widget] {
            w.isHitTestVisible = false
            w.clipsToBounds = true
            addChild(w)
        }
        if let subtitleLabel { subtitleLabel.isHitTestVisible = false; subtitleLabel.clipsToBounds = true; addChild(subtitleLabel) }
        if let avatarInitials { addChild(avatarInitials) }
    }

    override func layoutSubviews() {
        let palette = ChillPalette.of(theme)
        let h = bounds.height
        bg.frame = CGRect(x: 0, y: 1, width: bounds.width, height: max(0, h - 2))
        bg.cornerRadius = 5
        bg.color = selected ? palette.selectionActive : (hover ? palette.hover : .zero)
        divider.frame = (selected || hover) ? .zero : CGRect(x: 8, y: h - 1, width: max(0, bounds.width - 16), height: 1)
        divider.color = SIMD4<Float>(palette.border.x, palette.border.y, palette.border.z, 0.45)
        accentBar.frame = selected ? CGRect(x: 0, y: 6, width: 3, height: max(0, h - 12)) : .zero
        accentBar.cornerRadius = 1.5
        accentBar.color = palette.accent

        // 1. ID
        placeVerticallyCentered(idLabel, x: cols.idX, width: cols.idW, in: h)

        // 2. TYPE (colored uppercase like OpenProject)
        typeLabel.color = OPVisualStyle.typeDotColor(for: task.links["type"]?.name ?? "", theme: theme)
        placeVerticallyCentered(typeLabel, x: cols.typeX, width: cols.typeW, in: h)

        // 3. SUBJECT (+ optional project subtitle, centered as a block!)
        if let subtitleLabel {
            let tH: CGFloat = 17
            let sH: CGFloat = 14
            let topY = ((h - (tH + sH + 1)) / 2).rounded()
            titleLabel.frame = CGRect(x: cols.subjectX, y: topY, width: cols.subjectW, height: tH)
            titleLabel.layout()
            subtitleLabel.frame = CGRect(x: cols.subjectX, y: topY + tH + 1, width: cols.subjectW, height: sH)
            subtitleLabel.layout()
        } else {
            placeVerticallyCentered(titleLabel, x: cols.subjectX, width: cols.subjectW, in: h)
        }

        // 4. STATUS pill
        statusPill.frame = CGRect(x: cols.statusX, y: 0, width: cols.statusW, height: h)
        statusPill.layout()

        // 5. PRIORITY dot + text
        let prioColor = OPVisualStyle.priorityColor(for: task.links["priority"]?.name ?? "", theme: theme)
        priorityDot.frame = CGRect(x: cols.priorityX, y: ((h - 7) / 2).rounded(), width: 7, height: 7)
        priorityDot.cornerRadius = 3.5
        priorityDot.color = prioColor
        priorityLabel.color = prioColor
        placeVerticallyCentered(priorityLabel, x: cols.priorityX + 12, width: max(0, cols.priorityW - 12), in: h)

        // 6. STORY POINTS
        placeVerticallyCentered(spLabel, x: cols.spX, width: cols.spW, in: h)

        // 7. ASSIGNEE (colored initials avatar + full name)
        if hasAssignee, let name = task.links["assignee"]?.name, let initLbl = avatarInitials {
            let avSize: CGFloat = 22
            let avY = ((h - avSize) / 2).rounded()
            avatarBg.frame = CGRect(x: cols.assigneeX, y: avY, width: avSize, height: avSize)
            avatarBg.cornerRadius = Float(avSize / 2)
            avatarBg.color = opAvatarColor(for: name)
            initLbl.color = palette.onAccent
            let sz = initLbl.layoutSize(CGSize(width: avSize, height: avSize))
            initLbl.frame = CGRect(x: cols.assigneeX + ((avSize - sz.width) / 2).rounded(),
                                   y: avY + ((avSize - sz.height) / 2).rounded(),
                                   width: sz.width + 1, height: sz.height)
            initLbl.layout()
            placeVerticallyCentered(assigneeLabel, x: cols.assigneeX + avSize + 8, width: max(0, cols.assigneeW - avSize - 8), in: h)
        } else {
            avatarBg.frame = .zero
            placeVerticallyCentered(assigneeLabel, x: cols.assigneeX, width: cols.assigneeW, in: h)
        }

        // 8. START DATE
        placeVerticallyCentered(startLabel, x: cols.startX, width: cols.startW, in: h)

        // 9. DUE DATE
        placeVerticallyCentered(dueLabel, x: cols.dueX, width: cols.dueW, in: h)

        // 10. PROGRESS mini bar + %
        if let pct = task.percentageDone {
            let barW: CGFloat = 34
            let barY = ((h - 5) / 2).rounded()
            progTrack.frame = CGRect(x: cols.progressX, y: barY, width: barW, height: 5)
            progTrack.cornerRadius = 2.5
            progTrack.color = palette.border
            let fillW = barW * CGFloat(min(100, max(0, pct))) / 100
            progFill.frame = CGRect(x: cols.progressX, y: barY, width: fillW, height: 5)
            progFill.cornerRadius = 2.5
            progFill.color = pct >= 100 ? palette.success : palette.accent
            placeVerticallyCentered(progLabel, x: cols.progressX + barW + 6, width: max(0, cols.progressW - barW - 6), in: h)
        } else {
            progTrack.frame = .zero
            progFill.frame = .zero
            placeVerticallyCentered(progLabel, x: cols.progressX, width: cols.progressW, in: h)
        }
    }

    override var wantsHover: Bool { true }
    override func hoverBegan() { hover = true; setNeedsLayout() }
    override func hoverEnded() { hover = false; setNeedsLayout() }
    override func pointerDown(_ event: PointerEvent) -> Bool {
        guard event.button == .secondary else {
            clickCount = event.clickCount
            return super.pointerDown(event)
        }
        let origin = absoluteFrame.origin
        onContextMenu(CGPoint(x: origin.x + event.position.x, y: origin.y + event.position.y))
        return true
    }
    override func touchBegan(at localPoint: CGPoint) -> Bool { true }
    override func touchEnded(at localPoint: CGPoint) -> Bool {
        if bounds.contains(localPoint) { onClick(clickCount) }
        return true
    }
}

/// Horizontally & vertically scrollable full-column OpenProject table with a sticky horizontally-synced header.
final class OPTaskTable: Widget {
    private let headerScroll = ScrollViewWidget()
    private let headerStrip = OPTableHeaderBody()
    private let headerBg = RectangleWidget()
    private let headerDivider = RectangleWidget()
    private let scroll = ScrollViewWidget()
    private let body = OPTableBody()
    private var headerLabels: [(Label, CGFloat, CGFloat)] = []
    private let cols: OPTableLayout
    private let headerH: CGFloat = 30
    private let rowH: CGFloat = 44
    private var taskRows: [Int: OPTaskRow] = [:]
    private var selectedRow: Int?
    var onScroll: (CGPoint) -> Void = { _ in }
    var scrollOffset: CGPoint {
        get { scroll.contentOffset }
        set {
            scroll.contentOffset = newValue
            scroll.setNeedsLayout()
        }
    }

    /// Moves the selection in place, so the table keeps its scroll position.
    func select(_ index: Int?, reveal: Bool = false) {
        if let selectedRow { taskRows[selectedRow]?.selected = false }
        selectedRow = index
        guard let index, let row = taskRows[index] else { return }
        row.selected = true
        guard reveal, scroll.bounds.height > 0 else { return }
        let offset = scroll.contentOffset
        if row.frame.minY < offset.y {
            scrollOffset = CGPoint(x: offset.x, y: max(0, row.frame.minY - 2))
        } else if row.frame.maxY > offset.y + scroll.bounds.height {
            scrollOffset = CGPoint(x: offset.x, y: row.frame.maxY + 2 - scroll.bounds.height)
        }
    }

    init(renderer: TextRenderer, bold: TextRenderer, mono: TextRenderer,
         entries: [OPTaskListEntry], taskIndexForEntry: [Int: Int],
         selectedRowIndex: Int?, showProject: Bool, closedFilter: Bool,
         viewportWidth: CGFloat, onSelectTask: @escaping (Int) -> Void, onOpenTask: @escaping (Int) -> Void,
         onContextMenu: @escaping (_ task: Int, _ index: Int?, CGPoint) -> Void) {
        self.cols = OPTableLayout(viewportWidth: viewportWidth)
        self.selectedRow = selectedRowIndex
        super.init()
        clipsToBounds = true
        headerScroll.axes = .horizontal
        headerScroll.showsHorizontalIndicator = false
        headerScroll.showsVerticalIndicator = false
        headerScroll.isHitTestVisible = false
        headerStrip.contentWidth = cols.contentWidth
        headerStrip.contentHeight = headerH
        headerBg.isHitTestVisible = false
        headerDivider.isHitTestVisible = false
        headerStrip.addChild(headerBg)
        headerStrip.addChild(headerDivider)
        headerScroll.setContent(headerStrip)
        addChild(headerScroll)

        let columns: [(String, CGFloat, CGFloat)] = [
            ("ID", cols.idX, cols.idW),
            (L("TYPE"), cols.typeX, cols.typeW),
            (L("TASK"), cols.subjectX, cols.subjectW),
            (L("STATUS"), cols.statusX + 2, cols.statusW),
            (L("PRIORITY"), cols.priorityX, cols.priorityW),
            ("SP", cols.spX, cols.spW),
            (L("ASSIGNEE"), cols.assigneeX, cols.assigneeW),
            (L("START"), cols.startX, cols.startW),
            (L("DUE"), cols.dueX, cols.dueW),
            (L("DONE"), cols.progressX, cols.progressW)
        ]
        for (title, x, w) in columns {
            let lbl = Label(bold, title, size: 11, role: .muted)
            lbl.isHitTestVisible = false
            lbl.clipsToBounds = true
            headerStrip.addChild(lbl)
            headerLabels.append((lbl, x, w))
        }

        body.contentWidth = cols.contentWidth
        body.rowHeight = rowH
        var y: CGFloat = 2
        for (i, entry) in entries.enumerated() {
            let row: Widget
            switch entry {
            case let .groupHeader(proj, count):
                row = OPGroupHeaderRow(bold, title: proj.name, count: count)
            case let .task(task):
                let ti = taskIndexForEntry[i]
                let isSelected = (ti != nil && ti == selectedRowIndex)
                let overdue = task.isOverdue() && !closedFilter
                let taskRow = OPTaskRow(renderer, bold: bold, mono: mono, task: task, cols: cols,
                                showProject: showProject, selected: isSelected, overdue: overdue, onClick: { clicks in
                    if clicks == 2 { onOpenTask(task.id) } else if clicks == 1, let ti { onSelectTask(ti) }
                }, onContextMenu: { onContextMenu(task.id, ti, $0) })
                if let ti { taskRows[ti] = taskRow }
                row = taskRow
            }
            row.frame = CGRect(x: 0, y: y, width: cols.contentWidth, height: rowH)
            body.addChild(row)
            y += rowH
        }
        body.contentHeight = max(rowH, y + 6)

        scroll.axes = .both
        scroll.setContent(body)
        scroll.onContentOffsetChange = { [weak self] offset in
            guard let self else { return }
            self.headerScroll.contentOffset = CGPoint(x: offset.x, y: 0)
            self.headerScroll.setNeedsLayout()
            self.onScroll(offset)
        }
        addChild(scroll)
    }

    override func layoutSubviews() {
        let palette = ChillPalette.of(theme)
        headerScroll.frame = CGRect(x: 0, y: 0, width: bounds.width, height: headerH)
        headerBg.frame = CGRect(x: 0, y: 0, width: cols.contentWidth, height: headerH)
        headerBg.cornerRadius = 6
        headerBg.color = palette.islandAlt
        headerDivider.frame = CGRect(x: 0, y: headerH - 1, width: cols.contentWidth, height: 1)
        headerDivider.color = palette.border
        for (lbl, x, w) in headerLabels {
            placeVerticallyCentered(lbl, x: x, width: w, in: headerH)
        }
        headerScroll.contentOffset = CGPoint(x: scroll.contentOffset.x, y: 0)
        headerScroll.layout()
        scroll.frame = CGRect(x: 0, y: headerH, width: bounds.width, height: max(0, bounds.height - headerH))
        scroll.layout()
        for child in body.children { child.layout() }
    }
}

private final class OPTableHeaderBody: Widget {
    var contentWidth: CGFloat = 1190
    var contentHeight: CGFloat = 30
    override func sizeThatFits(_ proposed: CGSize) -> CGSize {
        CGSize(width: contentWidth, height: contentHeight)
    }
}

private final class OPTableBody: Widget {
    var contentWidth: CGFloat = 1190
    var contentHeight: CGFloat = 100
    var rowHeight: CGFloat = 44
    override func sizeThatFits(_ proposed: CGSize) -> CGSize {
        CGSize(width: contentWidth, height: contentHeight)
    }
}

final class OPConflictRow: Widget {
    private let bg = RectangleWidget()
    private let fieldLabel: Label
    private let serverLabel: Label
    private let localLabel: Label
    private let toggleBtn: PrimaryButton

    init(_ renderer: TextRenderer, bold: TextRenderer, field: OPConflictField, useLocal: Bool, onToggle: @escaping () -> Void) {
        fieldLabel = Label(bold, field.label + (field.isTrueConflict ? " !" : ""), size: 12, role: field.isTrueConflict ? .warning : .primary)
        serverLabel = Label(renderer, field.serverValue.isEmpty ? "—" : opDisplayDates(field.serverValue), size: 12, role: useLocal ? .muted : .primary)
        localLabel = Label(renderer, field.localValue.isEmpty ? "—" : opDisplayDates(field.localValue), size: 12, role: useLocal ? .accent : .muted)
        toggleBtn = PrimaryButton(renderer, title: useLocal ? L("Use mine") : L("Keep server"), style: useLocal ? .primary : .secondary, onPress: onToggle)
        super.init()
        clipsToBounds = true
        for w in [bg, fieldLabel, serverLabel, localLabel] as [Widget] { w.isHitTestVisible = false; w.clipsToBounds = true; addChild(w) }
        addChild(toggleBtn)
    }

    override func layoutSubviews() {
        let palette = ChillPalette.of(theme)
        bg.frame = bounds
        bg.cornerRadius = 6
        bg.color = palette.islandAlt
        let colW = max(80, (bounds.width - 260) / 2)
        fieldLabel.frame = CGRect(x: 8, y: 0, width: 130, height: bounds.height)
        serverLabel.frame = CGRect(x: 148, y: 0, width: colW, height: bounds.height)
        localLabel.frame = CGRect(x: 158 + colW, y: 0, width: colW, height: bounds.height)
        toggleBtn.frame = CGRect(x: bounds.width - 104, y: 9, width: 96, height: 30)
        for w in [fieldLabel, serverLabel, localLabel, toggleBtn] as [Widget] { w.layout() }
    }
}

func opFieldBorder(_ ring: RectangleWidget, _ rect: CGRect, _ theme: WidgetTheme) {
    ring.frame = rect.insetBy(dx: -1, dy: -1)
    ring.isHitTestVisible = false
    ring.cornerRadius = 6
    ring.color = OPVisualStyle.isDark(theme) ? SIMD4<Float>(0.36,0.41,0.48,1) : SIMD4<Float>(0.70,0.76,0.84,1)
}

/// Expand image references in the preview only. Keep the source intact for saving.
func opDescriptionPreview(_ raw: String, attachments: [OPAttachment]) -> String {
    let images = attachments.filter { file in
        let ext = (file.fileName as NSString).pathExtension.lowercased()
        return file.fileSize <= 10 * 1024 * 1024 && (["image/png","image/jpeg","image/gif","image/bmp"].contains(file.contentType.lowercased()) || ["png","jpg","jpeg","gif","bmp"].contains(ext))
    }
    var used = Set<Int>()
    func path(_ file: OPAttachment) -> String { "/api/v3/attachments/\(file.id)/content" }
    var out: [String] = []
    var fence: String?
    let pattern = #"(?i)!\[[^\]]*\]\(([^)\n]+)\)|<img\b[^>]*?\bsrc\s*=\s*["']([^"']+)["'][^>]*>"#
    guard let regex = try? NSRegularExpression(pattern: pattern) else { return raw }
    for line in raw.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n") {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("~~~") || trimmed.hasPrefix("```") {
            let marker = String(trimmed.prefix(3))
            if fence == nil { fence = marker } else if fence == marker { fence = nil }
            out.append(line)
            continue
        }
        if fence != nil { out.append(line); continue }
        if trimmed.range(of: #"^<!--\s*[A-Za-z0-9_-]+-action:[A-Fa-f0-9-]{36}\s*-->$"#, options: .regularExpression) != nil { continue }
        let source = line as NSString
        let matches = regex.matches(in: line, range: NSRange(location: 0, length: source.length))
        if matches.isEmpty { out.append(line); continue }
        var cursor = 0
        for match in matches {
            let before = source.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
            if !before.isEmpty { out.append(before) }
            let target = source.substring(with: match.range(at: match.range(at: 1).location == NSNotFound ? 2 : 1))
            let url = target.components(separatedBy: " \"")[0].trimmingCharacters(in: CharacterSet(charactersIn: "<> "))
            let name = (url.removingPercentEncoding ?? url).replacingOccurrences(of: "attachment:", with: "")
            let parts = url.components(separatedBy: "?")[0].split(separator: "/")
            let id = parts.firstIndex(of: "attachments").flatMap { parts.indices.contains($0+1) ? Int(parts[$0+1]) : nil }
            if let file = images.first(where: { $0.id == id || $0.fileName == name || $0.downloadHref == url }) {
                used.insert(file.id)
                out.append("![](\(path(file)))")
            } else {
                out.append("![](" + url.replacingOccurrences(of: " ", with: "%20") + ")")
            }
            cursor = NSMaxRange(match.range)
        }
        if cursor < source.length { out.append(source.substring(from: cursor)) }
    }
    for file in images where !used.contains(file.id) { out.append("![](\(path(file)))") }
    return out.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
}

/// A bar running along an edge while the server works for an unknown time.
final class OPBusyLine: Widget {
    private let runner = RectangleWidget()
    private var phase: Float = 0

    override init() {
        super.init()
        isHitTestVisible = false
        clipsToBounds = true
        runner.cornerRadius = 1.5
        addChild(runner)
    }

    override func layoutSubviews() {
        let length = max(60, bounds.width * 0.25)
        runner.color = ChillPalette.of(theme).accent
        runner.frame = CGRect(x: CGFloat(phase) * (bounds.width + length) - length, y: 0, width: length, height: bounds.height)
        runner.layout()
        requestAnimationTick()
    }

    override func updateAnimation(dt: Float) {
        super.updateAnimation(dt: dt)
        phase = (phase + min(dt, 0.1) * 0.8).truncatingRemainder(dividingBy: 1)
        setNeedsLayout()
        requestAnimationTick()
    }
}
