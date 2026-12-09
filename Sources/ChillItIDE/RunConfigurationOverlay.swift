import AlloyApp
import ChillItCore
import Foundation

/// Modal dialog for adding or editing a project-scoped custom Run Configuration.
final class RunConfigurationOverlay: Widget {
    let nameField: TextField
    let commandField: TextField
    let argumentsField: TextField
    let directoryField: TextField
    let environmentField: TextField

    var onSave: (CustomRunConfiguration) -> Void = { _ in }
    var onDelete: ((UUID) -> Void)?
    var onDismiss: () -> Void = {}

    private let editingID: UUID?
    private let scrim = RectangleWidget()
    private let shadow = ShadowWidget()
    private let border = RectangleWidget()
    private let card = RectangleWidget()
    private let titleLabel: Label
    private let nameLabel: Label
    private let commandLabel: Label
    private let argumentsLabel: Label
    private let directoryLabel: Label
    private let environmentLabel: Label
    private let hintLabel: Label
    private let deleteButton: TextButton?
    private let cancelButton: TextButton
    private let saveButton: PrimaryButton

    init(renderer: TextRenderer, editing: CustomRunConfiguration? = nil) {
        self.editingID = editing?.id
        self.titleLabel = Label(renderer, editing == nil ? "Add Run Configuration" : "Edit Run Configuration",
                                size: 15, role: .primary)
        self.nameLabel = Label(renderer, "Name", size: 12, role: .secondary)
        self.commandLabel = Label(renderer, "Command", size: 12, role: .secondary)
        self.argumentsLabel = Label(renderer, "Arguments", size: 12, role: .secondary)
        self.directoryLabel = Label(renderer, "Working dir", size: 12, role: .secondary)
        self.environmentLabel = Label(renderer, "Environment", size: 12, role: .secondary)
        self.hintLabel = Label(renderer, "Saved to .chillit/run-configurations.json · KEY=VALUE separated by ;",
                               size: 11, role: .muted)

        self.nameField = TextField(textRenderer: renderer, placeholder: "Dev Server")
        self.commandField = TextField(textRenderer: renderer, placeholder: "swift, python3, ./script.sh")
        self.argumentsField = TextField(textRenderer: renderer, placeholder: "run --port 8080")
        self.directoryField = TextField(textRenderer: renderer, placeholder: "Leave empty for project root")
        self.environmentField = TextField(textRenderer: renderer, placeholder: "DEBUG=1; PORT=8080")

        self.deleteButton = editing == nil ? nil : TextButton(renderer, "Delete") {}
        self.cancelButton = TextButton(renderer, "Cancel") {}
        self.saveButton = PrimaryButton(renderer, title: editing == nil ? "Add" : "Save") {}

        super.init()
        _ = titleLabel.font(.custom("semibold"))

        for field in [nameField, commandField, argumentsField, directoryField, environmentField] {
            field.fontSize = 13
        }
        if let editing {
            nameField.text = editing.name
            commandField.text = editing.command
            argumentsField.text = CustomRunConfiguration.formatArguments(editing.arguments)
            directoryField.text = editing.workingDirectory
            environmentField.text = CustomRunConfiguration.formatEnvironment(editing.environment)
        }

        for w in [scrim, border, card, titleLabel, nameLabel, commandLabel,
                  argumentsLabel, directoryLabel, environmentLabel, hintLabel] as [Widget] {
            w.isHitTestVisible = false
        }
        for w in [scrim, shadow, border, card, titleLabel,
                  nameLabel, nameField,
                  commandLabel, commandField,
                  argumentsLabel, argumentsField,
                  directoryLabel, directoryField,
                  environmentLabel, environmentField,
                  hintLabel, cancelButton, saveButton] as [Widget] {
            addChild(w)
        }
        if let deleteButton { addChild(deleteButton) }

        nameField.onChange = { [weak self] _ in self?.refreshState() }
        commandField.onChange = { [weak self] _ in self?.refreshState() }
        for field in [nameField, commandField, argumentsField, directoryField, environmentField] {
            field.onSubmit = { [weak self] _ in self?.submit() }
        }
        deleteButton?.onPress = { [weak self] in
            guard let self, let id = self.editingID else { return }
            self.onDelete?(id)
        }
        cancelButton.onPress = { [weak self] in self?.onDismiss() }
        saveButton.onPress = { [weak self] in self?.submit() }
        refreshState()
    }

    private func refreshState() {
        let valid = !nameField.text.trimmingCharacters(in: .whitespaces).isEmpty
            && !commandField.text.trimmingCharacters(in: .whitespaces).isEmpty
        saveButton.isEnabled = valid
        setNeedsLayout()
    }

    private func submit() {
        let name = nameField.text.trimmingCharacters(in: .whitespaces)
        let command = commandField.text.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, !command.isEmpty else { return }
        let config = CustomRunConfiguration(
            id: editingID ?? UUID(),
            name: name,
            command: command,
            arguments: CustomRunConfiguration.parseArguments(argumentsField.text),
            workingDirectory: directoryField.text.trimmingCharacters(in: .whitespaces),
            environment: CustomRunConfiguration.parseEnvironment(environmentField.text)
        )
        onSave(config)
    }

    private var cardFrame: CGRect {
        let width = min(560, max(380, bounds.width - 48))
        let height: CGFloat = 312
        return CGRect(
            x: ((bounds.width - width) / 2).rounded(),
            y: max(24, ((bounds.height - height) * 0.34).rounded()),
            width: width,
            height: height
        )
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
        let labelW: CGFloat = 94
        let contentW = frame.width - inset * 2
        let fieldX = frame.minX + inset + labelW
        let fieldW = max(120, contentW - labelW)

        titleLabel.frame = CGRect(x: frame.minX + inset, y: frame.minY + 16, width: contentW, height: 24)
        titleLabel.layout()

        let rows: [(Label, TextField)] = [
            (nameLabel, nameField),
            (commandLabel, commandField),
            (argumentsLabel, argumentsField),
            (directoryLabel, directoryField),
            (environmentLabel, environmentField)
        ]
        var y = frame.minY + 52
        for (label, field) in rows {
            label.frame = CGRect(x: frame.minX + inset, y: y, width: labelW - 8, height: 28)
            label.layout()
            field.frame = CGRect(x: fieldX, y: y, width: fieldW, height: 28)
            field.layout()
            y += 36
        }

        hintLabel.frame = CGRect(x: frame.minX + inset, y: y + 2, width: contentW, height: 18)
        hintLabel.layout()

        let saveSize = saveButton.sizeThatFits(.zero)
        saveButton.frame = CGRect(x: frame.maxX - inset - saveSize.width, y: frame.maxY - 44,
                                  width: saveSize.width, height: 28)
        saveButton.layout()

        let cancelSize = cancelButton.sizeThatFits(.zero)
        cancelButton.frame = CGRect(x: saveButton.frame.minX - 8 - cancelSize.width, y: frame.maxY - 42,
                                    width: cancelSize.width, height: 24)
        cancelButton.layout()

        if let deleteButton {
            let delSize = deleteButton.sizeThatFits(.zero)
            deleteButton.frame = CGRect(x: frame.minX + inset, y: frame.maxY - 42,
                                        width: delSize.width, height: 24)
            deleteButton.layout()
        }
    }

    override func touchBegan(at localPoint: CGPoint) -> Bool {
        if !cardFrame.contains(localPoint) { onDismiss() }
        return true
    }
}
