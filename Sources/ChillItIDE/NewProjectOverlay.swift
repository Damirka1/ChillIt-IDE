import AlloyApp
import ChillItCore
import Foundation
import Synchronization

/// New Project wizard: template, name and location; creates the project and hands its folder back.
final class NewProjectOverlay: Widget {
    let nameField: TextField
    let locationField: TextField
    var onCreate: (URL) -> Void = { _ in }
    var onBrowse: () -> String? = { nil }
    var onDismiss: () -> Void = {}

    private let renderer: TextRenderer
    private let scrim = RectangleWidget()
    private let shadow = ShadowWidget()
    private let border = RectangleWidget()
    private let card = RectangleWidget()
    private let title: Label
    private let nameLabel: Label
    private let locationLabel: Label
    private let errorLabel: Label
    private let pathPreview: Label
    private let browseButton: TextButton
    private let createButton: PrimaryButton
    private let cancelButton: TextButton
    private var templateRows: [TemplateRow] = []
    private let result = CreationResult()
    private final class CreationResult: Sendable {
        let value = Mutex<Result<URL, any Error>?>(nil)
    }
    private let wake: @Sendable () -> Void
    private var creating = false
    private var selected = ProjectTemplate.swiftPackage

    init(renderer: TextRenderer, defaultLocation: URL, wake: @escaping @Sendable () -> Void) {
        self.wake = wake
        self.renderer = renderer
        nameField = TextField(textRenderer: renderer, placeholder: "MyApp")
        locationField = TextField(textRenderer: renderer, placeholder: L("Folder"))
        title = Label(renderer, L("New Project"), size: 15, role: .primary)
        nameLabel = Label(renderer, L("Name"), size: 12, role: .secondary)
        locationLabel = Label(renderer, L("Location"), size: 12, role: .secondary)
        errorLabel = Label(renderer, "", size: 12, role: .accent)
        pathPreview = Label(renderer, "", size: 12, role: .muted)
        browseButton = TextButton(renderer, L("Browse…")) {}
        createButton = PrimaryButton(renderer, title: L("Create")) {}
        cancelButton = TextButton(renderer, L("Cancel")) {}
        super.init()
        _ = title.font(.custom("semibold"))
        nameField.fontSize = 13
        locationField.fontSize = 13
        nameField.text = "MyApp"
        locationField.text = WorkspacePaths.display(defaultLocation)
        for w in [scrim, border, card, title, nameLabel, locationLabel, errorLabel, pathPreview] as [Widget] {
            w.isHitTestVisible = false
        }
        for w in [scrim, shadow, border, card, title, nameLabel, nameField, locationLabel, locationField,
                  browseButton, pathPreview, errorLabel, createButton, cancelButton] as [Widget] {
            addChild(w)
        }
        for template in ProjectTemplate.available {
            let row = TemplateRow(renderer: renderer, template: template) { [weak self] in
                self?.selected = template
                self?.refresh()
            }
            templateRows.append(row)
            addChild(row)
        }
        nameField.onChange = { [weak self] _ in self?.refresh() }
        locationField.onChange = { [weak self] _ in self?.refresh() }
        nameField.onSubmit = { [weak self] _ in self?.create() }
        browseButton.onPress = { [weak self] in
            guard let self, let path = self.onBrowse() else { return }
            self.locationField.text = path
            self.refresh()
        }
        createButton.onPress = { [weak self] in self?.create() }
        cancelButton.onPress = { [weak self] in self?.onDismiss() }
        refresh()
    }

    private var projectURL: URL {
        URL(fileURLWithPath: locationField.text.trimmingCharacters(in: .whitespaces))
            .appendingPathComponent(nameField.text.trimmingCharacters(in: .whitespaces))
    }

    private func refresh() {
        for row in templateRows { row.isSelected = row.template == selected }
        let name = nameField.text.trimmingCharacters(in: .whitespaces)
        pathPreview.string = name.isEmpty ? "" : L("Creates ") + WorkspacePaths.display(projectURL)
        errorLabel.string = name.isEmpty || ProjectTemplate.isValidName(name) ? "" : (ProjectTemplate.Failure.invalidName.errorDescription ?? "")
        createButton.isEnabled = !creating && ProjectTemplate.isValidName(name) && !locationField.text.trimmingCharacters(in: .whitespaces).isEmpty
        setNeedsLayout()
    }

    private func create() {
        let name = nameField.text.trimmingCharacters(in: .whitespaces)
        let location = URL(fileURLWithPath: locationField.text.trimmingCharacters(in: .whitespaces))
        guard !creating else { return }
        let template = selected
        creating = true
        refresh()
        errorLabel.string = L("Creating project...")
        Thread { [result, wake] in
            let outcome = Result { try template.create(name: name, in: location) }
            result.value.withLock { $0 = outcome }
            wake()
        }.start()
    }

    func update() {
        guard let outcome = result.value.withLock({ value in
            defer { value = nil }
            return value
        }) else { return }
        creating = false
        refresh()
        switch outcome {
        case .success(let url): onCreate(url)
        case .failure(let error): errorLabel.string = error.localizedDescription
        }
    }

    private var cardFrame: CGRect {
        let width = min(620, max(380, bounds.width - 48))
        let height = 56 + CGFloat(templateRows.count) * 40 + 150
        return CGRect(x: ((bounds.width - width) / 2).rounded(), y: max(20, ((bounds.height - height) * 0.3).rounded()),
                      width: width, height: height)
    }

    override func sizeThatFits(_ proposed: CGSize) -> CGSize { proposed }

    override func environmentDidChange() {
        super.environmentDidChange()
        setNeedsLayout()
    }

    override func layoutSubviews() {
        let palette = ChillPalette.of(theme)
        let isDark = palette.island == ChillPalette.dark.island
        scrim.frame = bounds
        scrim.color = palette.scrim
        let frame = cardFrame
        shadow.frame = frame
        shadow.cornerRadius = 12
        shadow.blurRadius = 24
        shadow.offsetY = 8
        shadow.color = SIMD4(0, 0, 0, isDark ? 0.45 : 0.18)
        border.frame = frame
        border.cornerRadius = 12
        border.color = palette.border
        card.frame = frame.insetBy(dx: 1, dy: 1)
        card.cornerRadius = 11
        card.color = palette.overlay

        let inset: CGFloat = 22
        let width = frame.width - inset * 2
        title.frame = CGRect(x: frame.minX + inset, y: frame.minY + 16, width: width, height: 26)
        title.layout()
        var y = frame.minY + 52
        for row in templateRows {
            row.frame = CGRect(x: frame.minX + inset - 6, y: y, width: width + 12, height: 38)
            row.layout()
            y += 40
        }
        y += 8
        nameLabel.frame = CGRect(x: frame.minX + inset, y: y, width: 92, height: 28)
        nameLabel.layout()
        nameField.frame = CGRect(x: frame.minX + inset + 96, y: y, width: width - 96, height: 28)
        nameField.layout()
        y += 36
        locationLabel.frame = CGRect(x: frame.minX + inset, y: y, width: 92, height: 28)
        locationLabel.layout()
        let browseSize = browseButton.sizeThatFits(.zero)
        locationField.frame = CGRect(x: frame.minX + inset + 96, y: y, width: width - 96 - browseSize.width - 8, height: 28)
        locationField.layout()
        browseButton.frame = CGRect(x: frame.maxX - inset - browseSize.width, y: y + 2, width: browseSize.width, height: 24)
        browseButton.layout()
        y += 34
        pathPreview.frame = CGRect(x: frame.minX + inset + 96, y: y, width: width - 96, height: 18)
        pathPreview.layout()
        let createSize = createButton.sizeThatFits(.zero)
        createButton.frame = CGRect(x: frame.maxX - inset - createSize.width, y: frame.maxY - 44, width: createSize.width, height: 28)
        createButton.layout()
        let cancelSize = cancelButton.sizeThatFits(.zero)
        cancelButton.frame = CGRect(x: createButton.frame.minX - 8 - cancelSize.width, y: frame.maxY - 42,
                                    width: cancelSize.width, height: 24)
        cancelButton.layout()
        let errorW = max(0, cancelButton.frame.minX - (frame.minX + inset) - 12)
        errorLabel.frame = CGRect(x: frame.minX + inset, y: frame.maxY - 44, width: errorW, height: 28)
        errorLabel.layout()
    }

    override func touchBegan(at localPoint: CGPoint) -> Bool {
        if !cardFrame.contains(localPoint) { onDismiss() }
        return true
    }
}

private final class TemplateRow: Widget {
    let template: ProjectTemplate
    var isSelected = false { didSet { setNeedsLayout() } }
    private let onPress: () -> Void
    private let background = RectangleWidget()
    private let badge: AssetIcon
    private let title: Label
    private let summary: Label
    private var hovered = false { didSet { setNeedsLayout() } }

    init(renderer: TextRenderer, template: ProjectTemplate, onPress: @escaping () -> Void) {
        self.template = template
        self.onPress = onPress
        let sample = switch template {
        case .swiftPackage: "Package.swift"
        case .python: "main.py"
        case .csharpConsole: "Program.cs"
        case .cppCMake: "main.cpp"
        case .kotlinGradle: "Main.kt"
        case .javaGradle: "Main.java"
        case .xcodeMacApp: "ContentView.swift"
        case .react: "App.tsx"
        case .angular, .vanillaTS: "main.ts"
        case .empty: ""
        }
        if template == .empty {
            badge = AssetIcon(.glyph("tool-project"), size: 16, fallbackSymbol: .folder)
        } else {
            badge = AssetIcon(.file(sample), size: 16, fallbackSymbol: ChillPalette.fileBadge(for: sample).icon)
        }
        title = Label(renderer, template.title, size: 13, role: .primary)
        summary = Label(renderer, template.summary, size: 12, role: .muted)
        super.init()
        clipsToBounds = true
        cursor = .pointingHand
        accessibilityLabel = template.title
        for w in [background, badge, title, summary] as [Widget] {
            w.isHitTestVisible = false
            addChild(w)
        }
    }

    override func layoutSubviews() {
        let palette = ChillPalette.of(theme)
        background.frame = bounds
        background.cornerRadius = 6
        background.color = isSelected ? palette.selectionActive : (hovered ? palette.hover : .zero)
        badge.frame = CGRect(x: 10, y: ((bounds.height - 16) / 2).rounded(), width: 16, height: 16)
        // Glyphs are template images; file icons keep their own colors.
        if template == .empty { badge.color = ChillPalette.of(theme).textSecondary }
        badge.layout()
        let titleW = ceil(title.layoutSize(CGSize(width: 240, height: bounds.height)).width) + 2
        title.frame = CGRect(x: 36, y: 0, width: titleW, height: bounds.height)
        title.layout()
        summary.frame = CGRect(x: 36 + titleW + 10, y: 0, width: max(0, bounds.width - titleW - 56), height: bounds.height)
        summary.layout()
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
