import AlloyApp
import ChillItCore
import Foundation

/// Segmented pill control: one option is selected; changes apply immediately.
final class ChoiceControl: Widget {
    var onChange: (Int) -> Void
    private(set) var selectedIndex: Int
    private let options: [Label]
    private let track = RectangleWidget()
    private let thumb = RectangleWidget()
    private var hoveredIndex: Int?

    init(_ renderer: TextRenderer, options: [String], selectedIndex: Int, onChange: @escaping (Int) -> Void) {
        self.options = options.map { Label(renderer, $0, size: 12, role: .secondary) }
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

    func select(_ index: Int) {
        guard options.indices.contains(index), index != selectedIndex else { return }
        selectedIndex = index
        setNeedsLayout()
        onChange(index)
    }

    private var segmentWidths: [CGFloat] {
        options.map { max(46, ceil($0.layoutSize(CGSize(width: 220, height: 24)).width) + 24) }
    }

    override func sizeThatFits(_ proposed: CGSize) -> CGSize {
        CGSize(width: segmentWidths.reduce(4, +), height: 28)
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
            let textW = min(segment.width - 4, ceil(label.layoutSize(segment.size).width) + 2)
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

    override func sizeThatFits(_ proposed: CGSize) -> CGSize { CGSize(width: min(300, max(160, proposed.width)), height: 28) }

    override func layoutSubviews() {
        field.frame = bounds
        field.layout()
    }
}

/// Modal Settings card: appearance, editor and file preferences. Every change
/// is applied and saved immediately; Esc, the close button or a click outside closes it.
final class SettingsOverlay: Widget {
    private struct Row {
        let title: Label
        let detail: Label?
        let control: Widget
    }

    private enum Item {
        case section(Label)
        case row(Row)
    }

    private let onDismiss: () -> Void
    private let scrim = RectangleWidget()
    private let shadow = ShadowWidget()
    private let borderRect = RectangleWidget()
    private let cardBg = RectangleWidget()
    private let title: Label
    private let closeButton: IconButton
    private var pages: [[Item]] = [[], []]
    private var page = 0
    private var pageControl: ChoiceControl!
    private var items: [Item] { pages[page] }
    private var appearProgress: Float = 0

    init(renderer: TextRenderer, appearance: Appearance, settings: EditorSettings,
         onAppearance: @escaping (Appearance) -> Void,
         onSettings: @escaping (EditorSettings) -> Void,
         sdks: SDKSettings, onSDKs: @escaping (SDKSettings) -> Void,
         onDismiss: @escaping () -> Void) {
        self.onDismiss = onDismiss
        title = Label(renderer, "Settings", size: 15, role: .primary)
        _ = title.font(.custom("semibold"))
        closeButton = IconButton(.close, side: 26, iconSize: 12, accessibility: "Close Settings") {}
        super.init()
        opacity = 0
        requestAnimationTick()
        accessibilityLabel = "Settings"
        for w in [scrim, borderRect, cardBg] { w.isHitTestVisible = false }
        addChild(scrim)
        addChild(shadow)
        addChild(borderRect)
        addChild(cardBg)
        addChild(title)
        addChild(closeButton)
        closeButton.onPress = onDismiss

        var current = settings
        func update(_ change: (inout EditorSettings) -> Void) {
            change(&current)
            current.normalize()
            onSettings(current)
        }
        var building = 0
        func section(_ text: String) { pages[building].append(.section(Label(renderer, text.uppercased(), size: 11, role: .muted))) }
        @discardableResult
        func row(_ text: String, _ detail: String? = nil, _ control: Widget) -> Label? {
            let detailLabel = detail.map { Label(renderer, $0, size: 12, role: .muted) }
            pages[building].append(.row(Row(title: Label(renderer, text, size: 13, role: .primary),
                                            detail: detailLabel, control: control)))
            return detailLabel
        }

        section("Appearance")
        row("Theme", nil, ChoiceControl(renderer, options: ["Light", "Dark"], selectedIndex: appearance == .light ? 0 : 1) {
            onAppearance($0 == 0 ? .light : .dark)
        })

        section("Editor")
        row("Font size", "IBM Plex Mono", NumberStepper(renderer, value: settings.fontSize, range: EditorSettings.fontSizes,
                                                       accessibility: "font size") { size in update { $0.fontSize = size } })
        let widths = EditorSettings.tabWidths
        row("Tab width", "Spaces inserted by Tab", ChoiceControl(renderer, options: widths.map(String.init),
                                                                 selectedIndex: widths.firstIndex(of: settings.tabWidth) ?? 1) { index in
            update { $0.tabWidth = widths[index] }
        })
        let margins: [Int?] = [nil, 80, 100, 120]
        row("Right margin", "Vertical guide at a column",
            ChoiceControl(renderer, options: margins.map { $0.map(String.init) ?? "Off" },
                          selectedIndex: margins.firstIndex(of: settings.rightMargin) ?? 3) { index in
                update { $0.rightMargin = margins[index] }
            })
        row("Soft wrap", "Wrap long lines at the window edge",
            ChoiceControl(renderer, options: ["Off", "On"], selectedIndex: settings.wrapLines ? 1 : 0) { index in
                update { $0.wrapLines = index == 1 }
            })
        row("Indent guides", nil, ChoiceControl(renderer, options: ["Off", "On"], selectedIndex: settings.showIndentGuides ? 1 : 0) { index in
            update { $0.showIndentGuides = index == 1 }
        })

        section("Files")
        let modes = EditorSettings.AutoSave.allCases
        #if os(macOS)
        let saveHint = "Cmd+S always saves"
        #else
        let saveHint = "Ctrl+S always saves"
        #endif
        row("Auto save", saveHint, ChoiceControl(renderer, options: ["Off", "On switch", "After delay"],
                                                              selectedIndex: modes.firstIndex(of: settings.autoSave) ?? 0) { index in
            update { $0.autoSave = modes[index] }
        })

        building = 1
        var currentSDKs = sdks
        section("SDKs")
        func sdkRow(_ title: String, _ detail: String, tool: String, _ keyPath: WritableKeyPath<SDKSettings, String>) {
            let detected = ProcessRunner.locate(tool, environment: ProcessInfo.processInfo.environment)
            let placeholder = detected.map { "Auto · " + WorkspacePaths.display($0) } ?? "Not found on PATH"
            var label: Label?
            func describe(_ value: String) -> String {
                value.isEmpty || FileManager.default.fileExists(atPath: (value as NSString).expandingTildeInPath)
                    ? detail : detail + " · path not found"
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
        sdkRow("Python", "Interpreter for scripts, pytest and debugging", tool: pythonTool, \.python)
        sdkRow(".NET SDK", "dotnet for C# builds, tests and NuGet", tool: "dotnet", \.dotnet)
        sdkRow("JDK", "JDK home for Gradle (Java and Kotlin)", tool: "java", \.jdk)
        sdkRow("CMake", "cmake and ctest for C++", tool: "cmake", \.cmake)
        sdkRow("Swift / LLVM", "Toolchain folder with swift and lldb-dap", tool: "swift", \.swift)
        section("Built-in tools")
        let bundled = Toolchain.bundledRoot
        row("Language servers and debuggers", bundled.map { WorkspacePaths.display($0) } ?? "Run Scripts/fetch-tools.swift",
            Label(renderer, bundled == nil ? "Not installed" : "Installed", size: 12, role: bundled == nil ? .muted : .primary))

        pageControl = ChoiceControl(renderer, options: ["General", "SDKs"], selectedIndex: 0) { [weak self] index in
            self?.showPage(index)
        }
        addChild(pageControl)
        attach(pages[0])
    }

    private func widgets(_ items: [Item]) -> [Widget] {
        items.flatMap { item -> [Widget] in
            switch item {
            case .section(let label): [label]
            case .row(let row): [row.title] + (row.detail.map { [$0] } ?? []) + [row.control]
            }
        }
    }

    private func attach(_ items: [Item]) {
        for item in items {
            switch item {
            case .section(let label):
                label.isHitTestVisible = false
            case .row(let row):
                row.title.isHitTestVisible = false
                row.detail?.isHitTestVisible = false
            }
        }
        for widget in widgets(items) { addChild(widget) }
    }

    private func showPage(_ index: Int) {
        guard pages.indices.contains(index), index != page else { return }
        for widget in widgets(pages[page]) { widget.removeFromParent() }
        page = index
        attach(pages[page])
        setNeedsLayout()
    }

    private var cardFrame: CGRect {
        let height = items.reduce(CGFloat(64 + 16)) { total, item in
            if case .section = item { return total + 34 }
            return total + 44
        }
        let width = min(580, max(340, bounds.width - 48))
        return CGRect(x: ((bounds.width - width) / 2).rounded(), y: max(24, ((bounds.height - height) * 0.35).rounded()),
                      width: width, height: height)
    }

    override func sizeThatFits(_ proposed: CGSize) -> CGSize { proposed }

    override func updateAnimation(dt: Float) {
        super.updateAnimation(dt: dt)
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

        let inset: CGFloat = 24
        let titleSize = title.layoutSize(CGSize(width: card.width, height: 30))
        title.frame = CGRect(x: card.minX + inset, y: card.minY + 18, width: titleSize.width, height: 28)
        title.layout()
        let pageSize = pageControl.sizeThatFits(CGSize(width: card.width, height: 28))
        pageControl.frame = CGRect(x: title.frame.maxX + 16, y: card.minY + 18, width: pageSize.width, height: pageSize.height)
        pageControl.layout()
        closeButton.frame = CGRect(x: card.maxX - 16 - 26, y: card.minY + 18, width: 26, height: 26)
        closeButton.layout()

        var y = card.minY + 64
        for item in items {
            switch item {
            case .section(let label):
                let size = label.layoutSize(CGSize(width: card.width, height: 20))
                label.frame = CGRect(x: card.minX + inset, y: y + 12, width: size.width, height: 18)
                label.layout()
                y += 34
            case .row(let row):
                let controlSize = row.control.sizeThatFits(CGSize(width: card.width / 2, height: 28))
                row.control.frame = CGRect(x: card.maxX - inset - controlSize.width, y: y + 8,
                                           width: controlSize.width, height: controlSize.height)
                row.control.layout()
                let textWidth = max(0, row.control.frame.minX - card.minX - inset - 12)
                if let detail = row.detail {
                    row.title.frame = CGRect(x: card.minX + inset, y: y + 4, width: textWidth, height: 20)
                    detail.frame = CGRect(x: card.minX + inset, y: y + 22, width: textWidth, height: 18)
                    detail.layout()
                } else {
                    row.title.frame = CGRect(x: card.minX + inset, y: y + 8, width: textWidth, height: 28)
                }
                row.title.layout()
                y += 44
            }
        }
    }

    override func touchBegan(at localPoint: CGPoint) -> Bool {
        if !cardFrame.contains(localPoint) { onDismiss() }
        return true
    }
}
