import AlloyApp
import ChillItCore
import Foundation

/// Segmented pill control: one option is selected; changes apply immediately.
final class ChoiceControl: Widget {
    var onChange: (Int) -> Void
    private(set) var selectedIndex: Int
    private let options: [Label]
    private let titles: [String]
    private let track = RectangleWidget()
    private let thumb = RectangleWidget()
    private var hoveredIndex: Int?

    init(_ renderer: TextRenderer, options: [String], selectedIndex: Int, onChange: @escaping (Int) -> Void) {
        self.options = options.map { Label(renderer, $0, size: 12, role: .secondary) }
        self.titles = options
        self.selectedIndex = selectedIndex
        self.onChange = onChange
        super.init()
        clipsToBounds = true
        cursor = .pointingHand
        track.isHitTestVisible = false
        thumb.isHitTestVisible = false
        addChild(track)
        addChild(thumb)
        for label in self.options {
            label.isHitTestVisible = false
            addChild(label)
        }
        accessibilityLabel = options.joined(separator: ", ")
    }

    /// Shows `index` as selected without reporting a change; -1 selects nothing.
    func setSelected(_ index: Int) {
        guard index != selectedIndex else { return }
        selectedIndex = index
        setNeedsLayout()
    }

    func select(_ index: Int) {
        guard options.indices.contains(index), index != selectedIndex else { return }
        selectedIndex = index
        setNeedsLayout()
        onChange(index)
    }

    private var naturalWidths: [CGFloat] {
        zip(options, titles).map { label, title in max(46, ceil(label.width(of: title)) + 24) }
    }

    /// Natural widths, scaled down to the control's width when the options do not fit; labels then end with "…".
    private var segmentWidths: [CGFloat] {
        let natural = naturalWidths
        let total = natural.reduce(0, +)
        let available = bounds.width - 4
        guard available > 0, total > available else { return natural }
        let scale = available / total
        return natural.map { ($0 * scale).rounded(.down) }
    }

    override func sizeThatFits(_ proposed: CGSize) -> CGSize {
        CGSize(width: naturalWidths.reduce(4, +), height: 28)
    }

    override func environmentDidChange() {
        super.environmentDidChange()
        setNeedsLayout()
    }

    override func layoutSubviews() {
        let palette = ChillPalette.of(theme)
        track.frame = bounds
        track.cornerRadius = 7
        track.color = palette.islandAlt
        var x: CGFloat = 2
        for (index, (label, width)) in zip(options, segmentWidths).enumerated() {
            let segment = CGRect(x: x, y: 2, width: width, height: bounds.height - 4)
            if index == selectedIndex {
                thumb.frame = segment
                thumb.cornerRadius = 5
                thumb.color = palette.tabSelected
            }
            label.role = index == selectedIndex ? .primary : .secondary
            label.setString(titles[index], truncatingTo: max(0, segment.width - 12))
            let textW = min(segment.width - 4, ceil(label.width(of: label.string)) + 2)
            label.frame = CGRect(x: (segment.midX - textW / 2).rounded(), y: segment.minY,
                                 width: textW, height: segment.height)
            label.layout()
            x += width
        }
    }

    override var wantsHover: Bool { true }
    override func touchBegan(at localPoint: CGPoint) -> Bool { true }
    override func touchEnded(at localPoint: CGPoint) -> Bool {
        guard bounds.contains(localPoint) else { return true }
        var x: CGFloat = 2
        for (index, width) in segmentWidths.enumerated() {
            if localPoint.x < x + width { select(index); break }
            x += width
        }
        return true
    }
}

/// − value + control for small integer ranges.
final class NumberStepper: Widget {
    var onChange: (Int) -> Void
    private(set) var value: Int
    private let range: ClosedRange<Int>
    private let valueLabel: Label
    private let minus: IconButton
    private let plus: IconButton
    private let track = RectangleWidget()

    init(_ renderer: TextRenderer, value: Int, range: ClosedRange<Int>, accessibility: String,
         onChange: @escaping (Int) -> Void) {
        self.value = value
        self.range = range
        self.onChange = onChange
        valueLabel = Label(renderer, "\(value)", size: 12, role: .primary)
        minus = IconButton(.minus, side: 24, iconSize: 12, accessibility: "Decrease \(accessibility)") {}
        plus = IconButton(.plus, side: 24, iconSize: 12, accessibility: "Increase \(accessibility)") {}
        super.init()
        track.isHitTestVisible = false
        addChild(track)
        addChild(minus)
        addChild(valueLabel)
        addChild(plus)
        minus.onPress = { [weak self] in self?.step(-1) }
        plus.onPress = { [weak self] in self?.step(1) }
    }

    private func step(_ delta: Int) {
        let next = min(max(value + delta, range.lowerBound), range.upperBound)
        guard next != value else { return }
        value = next
        valueLabel.string = "\(next)"
        setNeedsLayout()
        onChange(next)
    }

    override func sizeThatFits(_ proposed: CGSize) -> CGSize { CGSize(width: 96, height: 28) }

    override func environmentDidChange() {
        super.environmentDidChange()
        setNeedsLayout()
    }

    override func layoutSubviews() {
        track.frame = bounds
        track.cornerRadius = 7
        track.color = ChillPalette.of(theme).islandAlt
        minus.frame = CGRect(x: 2, y: 2, width: 24, height: 24)
        minus.layout()
        plus.frame = CGRect(x: bounds.width - 26, y: 2, width: 24, height: 24)
        plus.layout()
        let size = valueLabel.layoutSize(bounds.size)
        valueLabel.frame = CGRect(x: ((bounds.width - size.width) / 2).rounded(), y: 0, width: size.width, height: bounds.height)
        valueLabel.layout()
    }
}

/// A path text field; every edit is reported so closing the card never loses a value.
final class PathField: Widget {
    var onChange: (String) -> Void
    private let field: TextField

    init(_ renderer: TextRenderer, value: String, placeholder: String, accessibility: String,
         onChange: @escaping (String) -> Void) {
        self.onChange = onChange
        field = TextField(textRenderer: renderer, placeholder: placeholder)
        super.init()
        clipsToBounds = true
        field.text = value
        field.fontSize = 12
        field.accessibilityLabel = accessibility
        addChild(field)
        field.onChange = { [weak self] text in self?.onChange(text.trimmingCharacters(in: .whitespacesAndNewlines)) }
    }

    var text: String {
        get { field.text }
        set { field.text = newValue }
    }

    override func sizeThatFits(_ proposed: CGSize) -> CGSize { CGSize(width: min(300, max(160, proposed.width)), height: 28) }

    override func layoutSubviews() {
        field.frame = bounds
        field.layout()
    }
}

/// Preset values as a segmented control plus a field for any other value; each shows the other's state.
final class PresetNumberControl: Widget {
    private let choice: ChoiceControl
    private let field: PathField
    private let presets: [Double]

    init(_ renderer: TextRenderer, presets: [Double], value: Double, range: ClosedRange<Double>, format: String = "%.1f",
         accessibility: String, onChange: @escaping (Double) -> Void) {
        self.presets = presets
        let selected = presets.firstIndex { abs($0 - value) < 0.001 } ?? -1
        var fieldRef: PathField?
        choice = ChoiceControl(renderer, options: presets.map { String(format: format, $0) }, selectedIndex: selected) { index in
            fieldRef?.text = String(format: format, presets[index])
            onChange(presets[index])
        }
        let choiceRef = choice
        field = PathField(renderer, value: String(format: format, value), placeholder: "custom", accessibility: accessibility) { text in
            guard let number = Double(text.replacingOccurrences(of: ",", with: ".")) else { return }
            let clamped = min(max(number, range.lowerBound), range.upperBound)
            choiceRef.setSelected(presets.firstIndex { abs($0 - clamped) < 0.001 } ?? -1)
            onChange(clamped)
        }
        fieldRef = field
        super.init()
        addChild(choice)
        addChild(field)
    }

    override func sizeThatFits(_ proposed: CGSize) -> CGSize {
        CGSize(width: choice.sizeThatFits(proposed).width + 8 + 64, height: 28)
    }

    override func layoutSubviews() {
        let fieldW: CGFloat = 64
        choice.frame = CGRect(x: 0, y: 0, width: max(0, bounds.width - fieldW - 8), height: bounds.height)
        choice.layout()
        field.frame = CGRect(x: bounds.width - fieldW, y: 0, width: fieldW, height: bounds.height)
        field.layout()
    }
}

/// Pill button with a chevron that opens a dropdown menu when there are too many options for segments.
final class DropdownPickerControl: Widget {
    var title: String {
        didSet {
            guard title != oldValue else { return }
            label.string = title
            accessibilityLabel = title
            setNeedsLayout()
        }
    }
    var onPress: (DropdownPickerControl) -> Void
    private let bg = RectangleWidget()
    private let border = RectangleWidget()
    private let label: Label
    private let chevron = IconWidget(.chevronDown, size: 9)
    private var hovered = false { didSet { if hovered != oldValue { setNeedsLayout() } } }

    init(_ renderer: TextRenderer, title: String, onPress: @escaping (DropdownPickerControl) -> Void) {
        self.title = title
        self.onPress = onPress
        self.label = Label(renderer, title, size: 12, role: .primary)
        super.init()
        clipsToBounds = true
        cursor = .pointingHand
        accessibilityLabel = title
        for w in [border, bg, label, chevron] as [Widget] {
            w.isHitTestVisible = false
            addChild(w)
        }
    }

    override func sizeThatFits(_ proposed: CGSize) -> CGSize {
        let textW = ceil(label.width(of: title)) + 2
        return CGSize(width: min(proposed.width, max(120, textW + 34)), height: 28)
    }

    override func environmentDidChange() {
        super.environmentDidChange()
        setNeedsLayout()
    }

    override func layoutSubviews() {
        let palette = ChillPalette.of(theme)
        border.frame = bounds
        border.cornerRadius = 7
        border.color = palette.border
        bg.frame = bounds.insetBy(dx: 1, dy: 1)
        bg.cornerRadius = 6
        bg.color = hovered ? palette.hover : palette.islandAlt
        let maxTextW = max(0, bounds.width - 30)
        label.setString(title, truncatingTo: maxTextW)
        label.frame = CGRect(x: 10, y: 0, width: maxTextW, height: bounds.height)
        label.layout()
        chevron.color = palette.textSecondary
        chevron.frame = CGRect(x: bounds.width - 10 - 9, y: ((bounds.height - 9) / 2).rounded(), width: 9, height: 9)
        chevron.layout()
    }

    override var wantsHover: Bool { true }
    override func hoverBegan() { hovered = true }
    override func hoverEnded() { hovered = false }
    override func touchBegan(at localPoint: CGPoint) -> Bool { true }
    override func touchEnded(at localPoint: CGPoint) -> Bool {
        if bounds.contains(localPoint) { onPress(self) }
        return true
    }
}

/// One entry of the Settings sidebar.
private final class SettingsCategoryButton: Widget {
    var isSelected = false { didSet { if isSelected != oldValue { setNeedsLayout() } } }
    var onPress: () -> Void = {}
    private let background = RectangleWidget()
    private let label: Label
    private var hovered = false { didSet { if hovered != oldValue { setNeedsLayout() } } }

    init(_ renderer: TextRenderer, title: String) {
        label = Label(renderer, title, size: 13, role: .secondary)
        super.init()
        cursor = .pointingHand
        accessibilityLabel = title
        background.isHitTestVisible = false
        label.isHitTestVisible = false
        addChild(background)
        addChild(label)
    }

    override func sizeThatFits(_ proposed: CGSize) -> CGSize { CGSize(width: proposed.width, height: 30) }

    override func environmentDidChange() {
        super.environmentDidChange()
        setNeedsLayout()
    }

    override func layoutSubviews() {
        let palette = ChillPalette.of(theme)
        background.frame = bounds
        background.cornerRadius = 6
        background.color = isSelected ? palette.tabSelected : hovered ? palette.islandAlt : .zero
        label.role = isSelected ? .primary : .secondary
        label.frame = CGRect(x: 10, y: 0, width: max(0, bounds.width - 20), height: bounds.height)
        label.layout()
    }

    override var wantsHover: Bool { true }
    override func hoverBegan() { hovered = true }
    override func hoverEnded() { hovered = false }
    override func touchBegan(at localPoint: CGPoint) -> Bool { true }
    override func touchEnded(at localPoint: CGPoint) -> Bool {
        if bounds.contains(localPoint) { onPress() }
        return true
    }
}

/// The rows of one Settings category, laid out top to bottom inside a scroll view.
private final class SettingsPage: Widget {
    struct Row {
        let title: Label
        let detail: Label?
        let control: Widget
    }

    enum Item {
        case section(Label)
        case row(Row)
    }

    let title: String
    private(set) var items: [Item] = []
    /// Items shown for the current `filter`.
    private var shown: [Item] = []
    private let inset: CGFloat = 28

    /// Case-insensitive search; a match on the category title shows the whole page.
    var filter = "" {
        didSet {
            guard filter != oldValue else { return }
            for item in items { widgets(of: item).forEach { $0.removeFromParent() } }
            shown = Self.visible(items, matching: filter, pageTitle: title)
            for item in shown { widgets(of: item).forEach { addChild($0) } }
            setNeedsLayout()
        }
    }

    var matchCount: Int { shown.filter { if case .row = $0 { true } else { false } }.count }

    static func visible(_ items: [Item], matching query: String, pageTitle: String) -> [Item] {
        let query = query.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty, !pageTitle.localizedCaseInsensitiveContains(query) else { return items }
        var result: [Item] = []
        var pendingSection: Item?
        for item in items {
            switch item {
            case .section:
                pendingSection = item
            case .row(let row):
                let text = row.title.string + " " + (row.detail?.string ?? "")
                guard text.localizedCaseInsensitiveContains(query) else { continue }
                if let section = pendingSection {
                    result.append(section)
                    pendingSection = nil
                }
                result.append(item)
            }
        }
        return result
    }

    private func widgets(of item: Item) -> [Widget] {
        switch item {
        case .section(let label): [label]
        case .row(let row): [row.title] + (row.detail.map { [$0] } ?? []) + [row.control]
        }
    }

    init(title: String) {
        self.title = title
        super.init()
    }

    func append(_ item: Item) {
        items.append(item)
        shown.append(item)
        switch item {
        case .section(let label):
            label.isHitTestVisible = false
            addChild(label)
        case .row(let row):
            row.title.isHitTestVisible = false
            row.detail?.isHitTestVisible = false
            addChild(row.title)
            row.detail.map { addChild($0) }
            addChild(row.control)
        }
    }

    private func height(of item: Item, isFirst: Bool) -> CGFloat {
        switch item {
        case .section: isFirst ? 26 : 42
        case .row(let row): row.detail == nil ? 40 : 48
        }
    }

    override func sizeThatFits(_ proposed: CGSize) -> CGSize {
        let total = shown.enumerated().reduce(CGFloat(24)) { $0 + height(of: $1.element, isFirst: $1.offset == 0) }
        return CGSize(width: proposed.width, height: total)
    }

    override func layoutSubviews() {
        var y: CGFloat = 4
        for (index, item) in shown.enumerated() {
            let h = height(of: item, isFirst: index == 0)
            switch item {
            case .section(let label):
                let size = label.layoutSize(CGSize(width: bounds.width, height: 20))
                label.frame = CGRect(x: inset, y: y + h - 22, width: size.width, height: 18)
                label.layout()
            case .row(let row):
                let available = max(160, bounds.width * 0.55)
                let controlSize = row.control.sizeThatFits(CGSize(width: available, height: 28))
                let controlW = min(controlSize.width, available)
                row.control.frame = CGRect(x: bounds.width - inset - controlW, y: y + ((h - controlSize.height) / 2).rounded(),
                                           width: controlW, height: controlSize.height)
                row.control.layout()
                let textWidth = max(0, row.control.frame.minX - inset - 16)
                if let detail = row.detail {
                    row.title.frame = CGRect(x: inset, y: y + 5, width: textWidth, height: 20)
                    detail.frame = CGRect(x: inset, y: y + 24, width: textWidth, height: 18)
                    detail.layout()
                } else {
                    row.title.frame = CGRect(x: inset, y: y + (h - 28) / 2, width: textWidth, height: 28)
                }
                row.title.layout()
            }
            y += h
        }
    }
}

/// Modal Settings window: categories on the left, the chosen category's settings on the
/// right. Every change is applied and saved immediately; Esc, the close button or a click
/// outside closes it.
final class SettingsOverlay: Widget {
    struct Shortcut {
        let title: String
        let keys: String
    }

    private let onDismiss: () -> Void
    private let scrim = RectangleWidget()
    private let shadow = ShadowWidget()
    private let borderRect = RectangleWidget()
    private let cardBg = RectangleWidget()
    private let sidebarBg = RectangleWidget()
    /// Squares the sidebar's right edge, so only the card's outer corners are rounded.
    private let sidebarPatch = RectangleWidget()
    private let divider = RectangleWidget()
    private let heading: Label
    private let sidebarTitle: Label
    private let closeButton: IconButton
    private let scroll = ScrollViewWidget()
    private let searchField: TextField
    private let noMatches: Label
    private var pages: [SettingsPage] = []
    private var syntaxControls: SyntaxColorControls?
    private var buttons: [SettingsCategoryButton] = []
    private(set) var selectedCategory = 0
    private(set) var aiCategoryIndex: Int?
    private(set) var openProjectCategoryIndex = 0
    private var appearProgress: Float = 0
    private var pendingScrollToEnd = false

    /// Shown again after a rebuild: no fade-in.
    func showImmediately() {
        appearProgress = 1
        opacity = 1
    }

    /// Scrolls the page to its end at the next layout, e.g. to a model just added.
    func scrollToEnd() {
        pendingScrollToEnd = true
        setNeedsLayout()
    }

    init(renderer: TextRenderer, appearance: Appearance, settings: EditorSettings,
         onAppearance: @escaping (Appearance) -> Void,
         onSettings: @escaping (EditorSettings) -> Void,
         sdks: SDKSettings, onSDKs: @escaping (SDKSettings) -> Void,
         onOpenProjectChange: @escaping (OPProfile?) -> Void,
         shortcuts: [Shortcut] = [], category: Int = 0,
         onRebuild: @escaping (_ scrollToEnd: Bool) -> Void = { _ in },
         onShowMenu: @escaping (_ anchor: CGPoint, _ anchorTop: CGFloat, _ width: CGFloat, _ items: [DropdownMenuOverlay.Item]) -> Void = { _, _, _, _ in },
         onDismiss: @escaping () -> Void) {
        self.onDismiss = onDismiss
        heading = Label(renderer, "", size: 15, role: .primary)
        _ = heading.font(.custom("semibold"))
        sidebarTitle = Label(renderer, "Settings", size: 15, role: .primary)
        _ = sidebarTitle.font(.custom("semibold"))
        closeButton = IconButton(.close, side: 26, iconSize: 12, accessibility: "Close Settings") {}
        searchField = TextField(textRenderer: renderer, placeholder: "Search settings")
        noMatches = Label(renderer, "No matching settings", size: 13, role: .muted)
        super.init()
        searchField.fontSize = 12
        searchField.accessibilityLabel = "Search settings"
        noMatches.isHitTestVisible = false
        searchField.onChange = { [weak self] in self?.search($0) }
        opacity = 0
        requestAnimationTick()
        accessibilityLabel = "Settings"
        for w in [scrim, borderRect, cardBg, sidebarBg, sidebarPatch, divider, heading, sidebarTitle] as [Widget] { w.isHitTestVisible = false }
        for w in [scrim, shadow, borderRect, cardBg, sidebarBg, sidebarPatch, divider, sidebarTitle, heading, scroll, closeButton,
                  searchField, noMatches] as [Widget] {
            addChild(w)
        }
        closeButton.onPress = onDismiss

        var current = settings
        func update(_ change: (inout EditorSettings) -> Void) {
            change(&current)
            current.normalize()
            onSettings(current)
        }
        func page(_ title: String) { pages.append(SettingsPage(title: title)) }
        func section(_ text: String) { pages[pages.count - 1].append(.section(Label(renderer, text.uppercased(), size: 11, role: .muted))) }
        @discardableResult
        func row(_ text: String, _ detail: String? = nil, _ control: Widget) -> Label? {
            let detailLabel = detail.map { Label(renderer, $0, size: 12, role: .muted) }
            pages[pages.count - 1].append(.row(.init(title: Label(renderer, text, size: 13, role: .primary),
                                                      detail: detailLabel, control: control)))
            return detailLabel
        }
        func toggle(_ text: String, _ detail: String? = nil, _ keyPath: WritableKeyPath<EditorSettings, Bool>) {
            row(text, detail, ChoiceControl(renderer, options: ["Off", "On"], selectedIndex: settings[keyPath: keyPath] ? 1 : 0) { index in
                update { $0[keyPath: keyPath] = index == 1 }
            })
        }
        func choice<T: Equatable>(_ text: String, _ detail: String? = nil, _ options: [(String, T)],
                                  _ keyPath: WritableKeyPath<EditorSettings, T>, fallback: Int = 0) {
            let selected = options.firstIndex { $0.1 == settings[keyPath: keyPath] } ?? fallback
            row(text, detail, ChoiceControl(renderer, options: options.map(\.0), selectedIndex: selected) { index in
                update { $0[keyPath: keyPath] = options[index].1 }
            })
        }

        // Appearance
        page("Appearance")
        section("Theme")
        row("Color theme", "Light or dark interface and editor colors",
            ChoiceControl(renderer, options: ["Light", "Dark"], selectedIndex: appearance == .light ? 0 : 1) { [weak self] index in
                let selected: Appearance = index == 0 ? .light : .dark
                self?.syntaxControls?.select(selected)
                onAppearance(selected)
            })

        // View
        page("View")
        section("Context-aware panels")
        let visibilityOptions: [(String, EditorSettings.PanelVisibility)] = [
            ("Auto", .auto), ("Show", .show), ("Hide", .hide)
        ]
        choice("NuGet", "Auto shows NuGet only in C# / F# (.NET) projects", visibilityOptions, \.nugetPanel)
        choice("Git (Commit & Log)", "Auto shows Git panels only inside Git repositories", visibilityOptions, \.gitPanels)
        choice("Android & Logcat", "Auto shows the device's screen, files and log only in Android projects", visibilityOptions, \.androidPanels)
        section("Tool window buttons")
        toggle("Run", "Show Run output button in the left stripe", \.showRunPanelButton)
        toggle("Debug", "Show Debugger button in the left stripe", \.showDebugPanelButton)
        toggle("Tests", "Show Test Runner button in the left stripe", \.showTestsPanelButton)
        toggle("Terminal", "Show Terminal button in the left stripe", \.showTerminalPanelButton)
        toggle("Problems", "Show Problems button in the left stripe", \.showProblemsPanelButton)
        toggle("Notifications", "Show Notifications button in the right stripe", \.showNotificationsPanelButton)
        toggle("Structure", "Show File Structure button in the right stripe", \.showStructurePanelButton)
        toggle("Monitoring", "Show Monitoring button in the right stripe", \.showMonitoringPanelButton)
        toggle("AI Assistant", "Show AI Assistant button in the right stripe", \.showAIPanelButton)

        // Editor
        page("Editor")
        section("Font")
        row("Font size", "IBM Plex Mono", NumberStepper(renderer, value: settings.fontSize, range: EditorSettings.fontSizes,
                                                       accessibility: "font size") { size in update { $0.fontSize = size } })
        choice("Line spacing", nil, [("Compact", EditorSettings.LineSpacing.compact), ("Normal", .normal), ("Relaxed", .relaxed)],
               \.lineSpacing, fallback: 1)
        section("Indentation")
        choice("Tab width", "Spaces inserted by Tab", EditorSettings.tabWidths.map { (String($0), $0) }, \.tabWidth, fallback: 1)
        toggle("Indent guides", "Vertical lines at each indentation level", \.showIndentGuides)
        toggle("Smart indent", "Enter after {, ( or [ (and : in Python) indents the new line", \.smartIndent)
        section("Typing")
        toggle("Auto-close brackets and quotes", "Typing ( [ { \" inserts the closer; typing the closer steps over it", \.autoCloseBrackets)
        toggle("Smart Home", "Home goes to the first non-blank character, then to the line start", \.smartHome)
        toggle("Structural selection", "Expand and shrink selection by syntax nodes (\(KeyHint.structuralSelection))", \.structuralSelectionEnabled)
        toggle("Multi-cursor editing", "Place and edit with multiple cursors (Alt+Click, Alt+J, Ctrl+Shift+L, Ctrl+Alt+Up/Down)", \.multiCursorEnabled)
        toggle("Preview refactorings", "Show affected files and diffs before applying Rename or Code Actions", \.previewRefactorings)
        toggle("Skip preview for single-file edits", "Apply refactorings immediately when only the current file changes", \.skipPreviewForSingleFileRefactoring)
        section("Display")
        toggle("Line numbers", nil, \.showLineNumbers)
        toggle("CodeLens usage counts", "Show clickable references above types and functions", \.showUsageCounts)
        toggle("CodeLens author", "Show who last changed a declaration and when, from Git blame", \.showCodeAuthor)
        toggle("Inlay hints: types", "Show inferred type hints from the language server", \.showTypeInlayHints)
        toggle("Inlay hints: parameters", "Show parameter name hints at call sites", \.showParameterInlayHints)
        toggle("Sticky scroll", "Pin enclosing class, function and block headers at the top", \.stickyScroll)
        toggle("Semantic minimap", "Show syntax-colored code overview with section headings, Git changes and diagnostics", \.showMinimap)
        toggle("Git gutter markers", "Show added, modified and deleted bars in the gutter", \.showGitGutterMarkers)
        toggle("Inline Git blame", "Show last commit author and summary after the current line", \.showInlineGitBlame)
        section("Highlighting")
        toggle("Rainbow brackets", "Color brackets by nesting depth", \.rainbowBrackets)
        toggle("Matching brackets", "Highlight both ends of the pair at the caret", \.highlightBracketPair)
        toggle("Word occurrences", "Match whole names in the current file", \.highlightOccurrences)
        toggle("Task markers", "Highlight TODO, FIXME and HACK", \.highlightTasks)
        toggle("Highlight current line", nil, \.highlightCurrentLine)
        choice("Right margin", "Vertical guide at a column", [("Off", nil), ("80", 80), ("100", 100), ("120", 120)] as [(String, Int?)],
               \.rightMargin, fallback: 3)
        toggle("Soft wrap", "Wrap long lines at the window edge", \.wrapLines)
        choice("Tabs that do not fit", "Scroll keeps one row; Multiple rows shows every tab, like Visual Studio",
               [("Scroll", EditorSettings.TabOverflow.scroll), ("Multiple rows", .wrap)], \.tabOverflow, fallback: 0)
        toggle("Inline problems", "Underline errors and warnings; the Problems panel always lists them", \.showInlineProblems)

        page("Color Scheme")
        let colors = SyntaxColorControls(renderer, values: settings.syntaxColors, appearance: appearance) { values in
            update { $0.syntaxColors = values }
        }
        syntaxControls = colors
        section("Current theme")
        row("Language", "Overrides shared colors", colors.languagePicker())
        row("Defaults", "Only the selected scope", colors.resetButton())
        section("Choose a color or enter hex and press Enter")
        for role in SyntaxRole.allCases {
            let title: String = switch role {
            case .plain: "Default text"
            case .type: "Classes and types"
            case .function: "Functions and methods"
            case .typeParameter: "Type parameters"
            case .attribute: "Attributes and decorators"
            case .bracketOne: "Brackets · level 1"
            case .bracketTwo: "Brackets · level 2"
            case .bracketThree: "Brackets · level 3"
            case .todo, .fixme, .hack: role.rawValue.uppercased()
            default: role.rawValue.capitalized
            }
            row(title, nil, colors.control(role))
        }
        colors.refresh()

        // Files
        page("Files")
        section("Saving")
        #if os(macOS)
        let saveHint = "\(KeyHint.primary("s")) always saves"
        #else
        let saveHint = "Ctrl+S always saves"
        #endif
        choice("Auto save", saveHint, [("Off", EditorSettings.AutoSave.off), ("On switch", .onSwitch), ("After delay", .afterDelay)],
               \.autoSave)
        choice("Auto-save delay", "Pause in typing before an After delay save",
               EditorSettings.autoSaveDelays.map { ($0 < 1 ? "\($0) s" : "\(Int($0)) s", $0) }, \.autoSaveDelay, fallback: 1)
        toggle("Trim trailing whitespace", "Remove spaces and tabs at line ends on save", \.trimTrailingWhitespace)
        toggle("Final newline", "End files with a line break on save", \.ensureFinalNewline)
        toggle("Local History", "Keep local file snapshots on save, rename, delete and refactoring", \.localHistoryEnabled)
        toggle("Large file mode", "Open huge files in paged read-only mode with log tailing and streaming filter", \.largeFileModeEnabled)
        choice("Large file threshold", "Files at or above this size open in large-file mode",
               [("10 MB", 10), ("20 MB", 20), ("50 MB", 50), ("100 MB", 100)], \.largeFileThresholdMB, fallback: 1)
        section("Project")
        let excluded = PathField(renderer, value: settings.excludedFolders.joined(separator: ", "),
                                 placeholder: "Folder names, comma separated", accessibility: "Excluded folders") { value in
            update { $0.excludedFolders = value.split(separator: ",").map(String.init) }
        }
        row("Excluded folders", "Skipped by Go to File and Find in Files", excluded)

        // Terminal
        page("Terminal")
        section("Shell")
        let shellField = PathField(renderer, value: settings.terminalShell,
                                   placeholder: "Default · " + PseudoTerminal.defaultShell(), accessibility: "Shell") { value in
            update { $0.terminalShell = value }
        }
        row("Shell", "Used by new terminal sessions", shellField)
        section("Display")
        row("Font size", nil, NumberStepper(renderer, value: settings.terminalFontSize, range: EditorSettings.terminalFontSizes,
                                            accessibility: "terminal font size") { size in update { $0.terminalFontSize = size } })

        // Run and debug
        page("Run and Debug")
        section("Before launch")
        toggle("Save files before run", "Save edited files before Run and Debug", \.saveBeforeRun)
        section("Output")
        toggle("Android screen in the IDE", "Show the emulator or phone in the Android panel. Off: the emulator opens its own window", \.showAndroidInIDE)
        toggle("Clear Run console", "Clear output from the previous run", \.clearRunConsole)
        toggle("Show Debug panel", "Open the Debug panel when debugging starts", \.showDebugPanelOnStart)
        toggle("Inline debug values", "Show paused variable values after the end of visible lines", \.showInlineDebugValues)
        toggle("Test gutter icons", "Show clickable run and status icons next to tests in the gutter", \.showTestGutterIcons)

        // Languages
        page("Languages")
        section("Language servers")
        let languages: [(String, SourceLanguage)] = [("Swift", .swift), ("C and C++", .cpp), ("Python", .python),
                                                     ("C#", .csharp), ("Java", .java), ("Kotlin", .kotlin)]
        let bundledRoot = Toolchain.bundledRoot.map { WorkspacePaths.display($0) }
        for (name, language) in languages {
            guard let entry = LanguageServerCatalog.entry(for: language) else { continue }
            let source: String
            if let command = LanguageServerCatalog.availableCommand(for: entry), let tool = command.first {
                let path = command.first { $0.contains("/") || $0.contains("\\") } ?? tool
                source = bundledRoot.map { WorkspacePaths.display(URL(fileURLWithPath: path)).hasPrefix($0) } == true
                    ? "Built in" : "From PATH"
            } else if language == .csharp, Toolchain.bundled("csharp-ls") != nil {
                source = "Built in · needs the .NET SDK"
            } else {
                source = "Not installed"
            }
            let id = entry.languageID
            row(name, "\(entry.name) · \(source)",
                ChoiceControl(renderer, options: ["Off", "On"], selectedIndex: settings.languageServerEnabled(id) ? 1 : 0) { index in
                    update {
                        $0.disabledLanguageServers.removeAll { $0 == id }
                        if index == 0 { $0.disabledLanguageServers.append(id) }
                    }
                })
        }

        // SDKs
        page("SDKs")
        var currentSDKs = sdks
        section("SDKs")
        func sdkRow(_ title: String, _ detail: String, tool: String, found: URL? = nil, missing: String = "Not found on PATH",
                    _ keyPath: WritableKeyPath<SDKSettings, String>) {
            let detected = found ?? ProcessRunner.locate(tool, environment: Toolchain.detectionEnvironment())
            let placeholder = detected.map { "Auto · " + WorkspacePaths.display($0) } ?? missing
            var label: Label?
            func describe(_ value: String) -> String {
                value.isEmpty || FileManager.default.fileExists(atPath: (value as NSString).expandingTildeInPath)
                    ? detail : "Path not found"
            }
            let field = PathField(renderer, value: sdks[keyPath: keyPath], placeholder: placeholder, accessibility: title) { value in
                currentSDKs[keyPath: keyPath] = value
                label?.string = describe(value)
                onSDKs(currentSDKs)
            }
            label = row(title, describe(sdks[keyPath: keyPath]), field)
        }
        #if os(Windows)
        let pythonTool = "python"
        #else
        let pythonTool = "python3"
        #endif
        sdkRow("Python", "Scripts, pytest and debugging", tool: pythonTool, \.python)
        sdkRow(".NET SDK", "C# builds, tests and NuGet", tool: "dotnet", \.dotnet)
        sdkRow("JDK", "JDK home for Gradle builds", tool: "java", \.jdk)
        sdkRow("CMake", "cmake and ctest for C++", tool: "cmake", \.cmake)
        sdkRow("Swift / LLVM", "Folder with swift and lldb-dap", tool: "swift", \.swift)
        sdkRow("Android SDK", "Folder with platform-tools and emulator", tool: "", found: AndroidSDK.locate(settings: SDKSettings())?.root,
               missing: "Not found", \.android)
        section("Built-in tools")
        row("Language servers and debuggers", bundledRoot ?? "Run Scripts/fetch-tools.swift",
            Label(renderer, bundledRoot == nil ? "Not installed" : "Installed", size: 12,
                  role: bundledRoot == nil ? .muted : .primary))

        // AI Models & Assistant
        page("AI")
        aiCategoryIndex = pages.count - 1
        section("Assistant")
        toggle("Enable AI Assistant", "Turn on AI chat, inline prompt edits (\(KeyHint.primary("k"))), and completions", \.ai.enabled)
        toggle("Include active file context", "Send active file and selection to chat (the code around the cursor in large files)", \.ai.includeActiveFileContext)
        choice("File context", "Code from the active file sent with each message; more is slower to answer",
               AISettings.fileContextKBOptions.map { ($0 == 160 ? "Whole file (160 KB)" : "Around cursor (\($0) KB)", $0) },
               \.ai.fileContextKB)
        toggle("Thinking in chat", "Let reasoning models (Qwen) think before answering; completions and \(KeyHint.primary("k")) always answer directly", \.ai.chatThinking)
        let profileOptions = current.ai.profiles.map { ($0.name, $0.id) }
        if !profileOptions.isEmpty {
            func modelPicker(_ title: String, _ detail: String, _ keyPath: WritableKeyPath<EditorSettings, String>) {
                if profileOptions.count <= 3 {
                    choice(title, detail, profileOptions, keyPath)
                } else {
                    let activeID = current[keyPath: keyPath]
                    let activeName = current.ai.profiles.first(where: { $0.id == activeID })?.name ?? profileOptions[0].0
                    let picker = DropdownPickerControl(renderer, title: activeName) { control in
                        let selectedID = current[keyPath: keyPath]
                        let items: [DropdownMenuOverlay.Item] = current.ai.profiles.map { profile in
                            .action(icon: profile.id == selectedID ? .check : nil,
                                    title: "\(profile.name) · \(profile.contextBadge)") {
                                control.title = profile.name
                                update { $0[keyPath: keyPath] = profile.id }
                            }
                        }
                        let frame = control.absoluteFrame
                        let width = DropdownMenuOverlay.fittingWidth(renderer: renderer, items: items, minimum: max(220, frame.width), maximum: 340)
                        onShowMenu(CGPoint(x: frame.minX, y: frame.maxY + 4), frame.minY, width, items)
                    }
                    row(title, detail, picker)
                }
            }
            modelPicker("Chat & Edit model", "Active model for the AI panel and \(KeyHint.primary("k")) inline edits",
                        \.ai.activeChatProfileID)
            modelPicker("Autocomplete model", "Model used for inline ghost-text suggestions",
                        \.ai.activeCompletionProfileID)
        }
        section("Inline autocomplete")
        toggle("Ghost-text completions", "Suggest code inline as you type (Tab to accept, \(KeyHint.of(.right, .alt)) for next word)", \.ai.inlineCompletionEnabled)
        choice("Trigger delay", "Pause after typing before requesting a completion",
               AISettings.debounceOptionsMs.map { ("\($0) ms", $0) }, \.ai.inlineCompletionDebounceMs, fallback: 1)
        choice("Max completion tokens", "Upper token limit per inline suggestion",
               AISettings.completionMaxTokenOptions.map { (String($0), $0) }, \.ai.inlineCompletionMaxTokens, fallback: 1)

        section("Models")
        row("Add a model", "Any OpenAI-compatible server: vLLM, llama.cpp, Ollama, LM Studio, DeepSeek, OpenRouter…",
            TextButton(renderer, "+ Add model") {
                update { s in
                    s.ai.profiles.append(AIModelProfile(id: "model-" + String(UUID().uuidString.prefix(8)).lowercased(),
                                                        name: "New model", baseURL: "http://localhost:8000/v1", modelID: ""))
                }
                onRebuild(true)
            })

        let canRemove = current.ai.profiles.count > 1
        for profile in current.ai.profiles {
            let pid = profile.id
            section("Model: \(profile.name) (\(profile.contextBadge))")
            row("Name", "Shown in the model picker and the AI panel",
                PathField(renderer, value: profile.name, placeholder: "My model",
                          accessibility: "\(profile.name) name") { value in
                    update { s in
                        if let i = s.ai.profiles.firstIndex(where: { $0.id == pid }) {
                            s.ai.profiles[i].name = value
                        }
                    }
                })
            row("Base URL", "OpenAI-compatible endpoint (e.g. https://api.deepseek.com/v1 or http://host:8000/v1)",
                PathField(renderer, value: profile.baseURL, placeholder: "http://localhost:8000/v1",
                          accessibility: "\(profile.name) base URL") { value in
                    update { s in
                        if let i = s.ai.profiles.firstIndex(where: { $0.id == pid }) {
                            s.ai.profiles[i].baseURL = value
                        }
                    }
                })
            row("Model ID", "Exact model name expected by the API server",
                PathField(renderer, value: profile.modelID, placeholder: "model-id",
                          accessibility: "\(profile.name) model ID") { value in
                    update { s in
                        if let i = s.ai.profiles.firstIndex(where: { $0.id == pid }) {
                            s.ai.profiles[i].modelID = value
                        }
                    }
                })
            row("API key", "Kept in \(SystemSecretStore.name). Blank for local servers; $NAME reads an environment variable",
                PathField(renderer, value: profile.apiKey, placeholder: "sk-… or blank",
                          accessibility: "\(profile.name) API key") { value in
                    update { s in
                        if let i = s.ai.profiles.firstIndex(where: { $0.id == pid }) {
                            s.ai.profiles[i].apiKey = value
                        }
                    }
                })
            let ctxOptions = AISettings.contextWindowOptions.map { ctx -> (String, Int) in
                let label = ctx >= 1_000_000 ? "\(ctx / 1_048_576)M" : "\(ctx / 1024)K"
                return (label, ctx)
            }
            let ctxSelected = ctxOptions.firstIndex(where: { $0.1 == profile.contextWindow }) ?? 2
            row("Context window", "Token budget for prompt & file context",
                ChoiceControl(renderer, options: ctxOptions.map(\.0), selectedIndex: ctxSelected) { idx in
                    let chosen = ctxOptions[idx].1
                    update { s in
                        if let i = s.ai.profiles.firstIndex(where: { $0.id == pid }) {
                            s.ai.profiles[i].contextWindow = chosen
                        }
                    }
                })
            let outOptions = AISettings.maxOutputTokenOptions.map { (String($0), $0) }
            let outSelected = outOptions.firstIndex(where: { $0.1 == profile.maxOutputTokens }) ?? 2
            row("Max output tokens", "Maximum generated tokens per response",
                ChoiceControl(renderer, options: outOptions.map(\.0), selectedIndex: outSelected) { idx in
                    let chosen = outOptions[idx].1
                    update { s in
                        if let i = s.ai.profiles.firstIndex(where: { $0.id == pid }) {
                            s.ai.profiles[i].maxOutputTokens = chosen
                        }
                    }
                })
            row("Temperature", "Lower is more deterministic; type any value from 0 to 2",
                PresetNumberControl(renderer, presets: AISettings.temperatureOptions, value: profile.temperature, range: 0...2,
                                    format: "%.1f", accessibility: "\(profile.name) temperature") { chosen in
                    update { s in
                        if let i = s.ai.profiles.firstIndex(where: { $0.id == pid }) {
                            s.ai.profiles[i].temperature = chosen
                        }
                    }
                })
            if canRemove {
                row("Remove", "Delete this model from the list; the other models stay",
                    TextButton(renderer, "Remove this model") {
                        update { s in s.ai.profiles.removeAll { $0.id == pid } }
                        onRebuild(false)
                    })
            }
        }

        page("OpenProject")
        openProjectCategoryIndex = pages.count - 1
        section("Connection")
        func connectionField(_ title: String, _ value: String, _ example: String, _ detail: String? = nil) -> PathField {
            let field = PathField(renderer, value: value, placeholder: example, accessibility: title) { _ in }
            row(title, detail, field)
            return field
        }
        let saved = OpenProjectConnection.saved
        var usesKeycloak = saved?.issuer != nil
        row("Sign in with", "Your administrator sets up one of them",
            ChoiceControl(renderer, options: ["OpenProject", "Keycloak"], selectedIndex: usesKeycloak ? 1 : 0) { usesKeycloak = $0 == 1 })
        let server = connectionField("OpenProject URL", saved?.server.absoluteString ?? "", "https://projects.example.org")
        let issuer = connectionField("Keycloak issuer", saved?.issuer?.absoluteString ?? "", "https://sso.example.org/realms/team", "Only for Keycloak")
        let client = connectionField("Public client ID", saved?.client ?? "", "Desktop client ID")
        section("Sign-in")
        row("Redirect URI", "Register it in OpenProject; not used with Keycloak", Label(renderer, OPProfile.redirectURI, size: 12, role: .secondary))
        row("Token storage", "Keeps you signed in; signing out removes it", Label(renderer, SystemSecretStore.name, size: 12, role: .secondary))
        let feedback = Label(renderer, "", size: 12, role: .accent)
        row("Save connection", "Changes sign you out", PrimaryButton(renderer, title: "Save") {
            guard let profile = try? OPProfile(issuer: usesKeycloak ? issuer.text : nil, server: server.text,
                client: client.text.trimmingCharacters(in: .whitespacesAndNewlines)) else {
                feedback.string = usesKeycloak ? "Check URLs, realm and client ID" : "Check the URL and client ID"
                return
            }
            onOpenProjectChange(profile)
            feedback.string = "Saved locally"
        })
        row("Remove connection", "Signs out and clears addresses", TextButton(renderer, "Forget") {
            onOpenProjectChange(nil)
            server.text = ""
            issuer.text = ""
            client.text = ""
            feedback.string = "Connection removed"
        })
        row("Status", nil, feedback)

        // Keymap
        if !shortcuts.isEmpty {
            page("Keymap")
            section("Shortcuts")
            for shortcut in shortcuts {
                row(shortcut.title, nil, Label(renderer, shortcut.keys, size: 12, role: .secondary))
            }
        }

        for (index, page) in pages.enumerated() {
            let button = SettingsCategoryButton(renderer, title: page.title)
            button.onPress = { [weak self] in self?.select(index) }
            buttons.append(button)
            addChild(button)
        }
        select(min(max(0, category), pages.count - 1))
    }

    var categoryCount: Int { pages.count }

    func commitPendingColors() { syntaxControls?.commitIfNeeded(force: true) }

    private func search(_ query: String) {
        for page in pages { page.filter = query }
        if pages[selectedCategory].matchCount == 0, let first = pages.firstIndex(where: { $0.matchCount > 0 }) {
            select(first)
        }
        setNeedsLayout()
    }

    func select(_ index: Int) {
        guard pages.indices.contains(index) else { return }
        selectedCategory = index
        for (i, button) in buttons.enumerated() { button.isSelected = i == index }
        heading.string = pages[index].title
        scroll.setContent(pages[index])
        scroll.contentOffset = .zero
        setNeedsLayout()
    }

    private var cardFrame: CGRect {
        let width = min(940, max(360, bounds.width - 64))
        let height = min(660, max(320, bounds.height - 64))
        return CGRect(x: ((bounds.width - width) / 2).rounded(), y: ((bounds.height - height) / 2).rounded(),
                      width: width, height: height)
    }

    override func sizeThatFits(_ proposed: CGSize) -> CGSize { proposed }

    override func updateAnimation(dt: Float) {
        super.updateAnimation(dt: dt)
        syntaxControls?.commitIfNeeded()
        if appearProgress < 1 {
            appearProgress = min(1, appearProgress + dt / 0.12)
            opacity = appearProgress
            Widget.animationTickRequested = true
        }
    }

    override func environmentDidChange() {
        super.environmentDidChange()
        setNeedsLayout()
    }

    override func layoutSubviews() {
        let palette = ChillPalette.of(theme)
        let isDark = palette.island == ChillPalette.dark.island
        scrim.frame = bounds
        scrim.color = palette.scrim
        let card = cardFrame
        shadow.frame = card
        shadow.cornerRadius = 12
        shadow.blurRadius = 24
        shadow.offsetY = 8
        shadow.color = SIMD4(0, 0, 0, isDark ? 0.45 : 0.18)
        borderRect.frame = card
        borderRect.cornerRadius = 12
        borderRect.color = palette.border
        cardBg.frame = card.insetBy(dx: 1, dy: 1)
        cardBg.cornerRadius = 11
        cardBg.color = palette.overlay

        let sidebarWidth = min(220, (card.width * 0.26).rounded())
        sidebarBg.frame = CGRect(x: card.minX + 1, y: card.minY + 1, width: sidebarWidth - 1, height: card.height - 2)
        sidebarBg.cornerRadius = 11
        sidebarBg.color = palette.island
        sidebarPatch.frame = CGRect(x: card.minX + sidebarWidth - 14, y: card.minY + 1, width: 14, height: card.height - 2)
        sidebarPatch.color = palette.island
        divider.frame = CGRect(x: card.minX + sidebarWidth, y: card.minY + 1, width: 1, height: card.height - 2)
        divider.color = palette.border

        let titleSize = sidebarTitle.layoutSize(CGSize(width: sidebarWidth, height: 30))
        sidebarTitle.frame = CGRect(x: card.minX + 20, y: card.minY + 18, width: titleSize.width, height: 28)
        sidebarTitle.layout()
        searchField.frame = CGRect(x: card.minX + 12, y: card.minY + 56, width: sidebarWidth - 24, height: 28)
        searchField.layout()
        var y = card.minY + 96
        for (button, page) in zip(buttons, pages) {
            guard page.matchCount > 0 else {
                button.frame = .zero
                continue
            }
            button.frame = CGRect(x: card.minX + 10, y: y, width: sidebarWidth - 20, height: 30)
            button.layout()
            y += 32
        }

        let content = CGRect(x: card.minX + sidebarWidth + 1, y: card.minY, width: card.width - sidebarWidth - 1, height: card.height)
        let headingSize = heading.layoutSize(CGSize(width: content.width, height: 30))
        heading.frame = CGRect(x: content.minX + 28, y: card.minY + 18, width: headingSize.width, height: 28)
        heading.layout()
        closeButton.frame = CGRect(x: card.maxX - 16 - 26, y: card.minY + 18, width: 26, height: 26)
        closeButton.layout()
        scroll.frame = CGRect(x: content.minX, y: card.minY + 54, width: content.width, height: card.height - 54 - 8)
        scroll.layout()
        let empty = pages.allSatisfy { $0.matchCount == 0 }
        heading.opacity = empty ? 0 : 1
        scroll.opacity = empty ? 0 : 1
        let emptySize = noMatches.layoutSize(CGSize(width: content.width, height: 20))
        noMatches.frame = empty ? CGRect(x: content.minX + 28, y: card.minY + 24, width: emptySize.width, height: 20) : .zero
        noMatches.layout()
        if pendingScrollToEnd, scroll.contentSize.height > 0 {
            pendingScrollToEnd = false
            scroll.contentOffset = CGPoint(x: 0, y: max(0, scroll.contentSize.height - scroll.bounds.height))
        }
    }

    override func touchBegan(at localPoint: CGPoint) -> Bool {
        if !cardFrame.contains(localPoint) { onDismiss() }
        return true
    }
}
