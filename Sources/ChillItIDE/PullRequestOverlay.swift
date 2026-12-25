import AlloyApp
import ChillItCore
import Foundation

/// The last look before the changes of an agent's copy go to GitHub: what the pull request says and holds.
/// For one that is open it asks for the message of the next commit.
final class PullRequestOverlay: Widget {
    let chat: UUID
    let titleField: TextField
    let bodyField: TextField
    private let isUpdate: Bool
    private let target: String?
    private let submit: (_ title: String, _ body: String, _ isDraft: Bool, _ target: String?) -> Void
    private let onCancel: () -> Void
    private let scrim = RectangleWidget()
    private let shadow = ShadowWidget()
    private let border = RectangleWidget()
    private let card = RectangleWidget()
    private let heading: Label
    private let route: Label
    private let notes: [Label]
    private let status: Label
    private let titleBorder = RectangleWidget(), titleBack = RectangleWidget()
    private let bodyBorder = RectangleWidget(), bodyBack = RectangleWidget()
    private let draftToggle: TextToggle
    private let sendButton: PrimaryButton
    private let cancelButton: PrimaryButton
    private(set) var isSending = false
    private enum Field { case title, body }
    private var focus: Field?

    init(renderer: TextRenderer, chat: UUID, copy: GitCopy, proposal: GitCopyProposal, title: String, body: String, check: AgentCheck?,
         submit: @escaping (_ title: String, _ body: String, _ isDraft: Bool, _ target: String?) -> Void, onCancel: @escaping () -> Void) {
        self.chat = chat
        self.submit = submit
        self.onCancel = onCancel
        isUpdate = copy.request != nil
        target = proposal.target
        heading = Label(FontRegistry.shared.renderer(for: .custom("semibold")) ?? renderer, isUpdate ? L("Update the Pull Request") : L("New Pull Request"), size: 14)
        let added = proposal.files.reduce(0) { $0 + $1.added }, removed = proposal.files.reduce(0) { $0 + $1.removed }
        route = Label(renderer, copy.branch + (proposal.target.map { " → " + $0 } ?? "") + "  ·  " + L("Files: \(proposal.files.count)") + "  +\(added) −\(removed)",
                      size: 12, role: .secondary)
        var notes = [check.map { Label(renderer, $0.summary, size: 12, role: $0.failed > 0 ? .danger : $0.isGood ? .primary : .warning) }
            ?? Label(renderer, L("The agent did not run the tests."), size: 12, role: .warning)]
        if proposal.unpushed > 0, !isUpdate {
            notes.append(Label(renderer, L("Commits of \(proposal.target ?? "") that are not pushed yet come along: \(proposal.unpushed)"), size: 12, role: .warning))
        }
        self.notes = notes
        status = Label(renderer, "", size: 12, role: .danger)
        status.wrapsContent = true
        titleField = TextField(textRenderer: renderer, placeholder: isUpdate ? L("Commit message…") : L("Title"))
        bodyField = TextField(textRenderer: renderer, placeholder: L("Description"))
        draftToggle = TextToggle(renderer, L("Draft"), accessibility: L("Open as a draft"), onChange: { _ in })
        sendButton = PrimaryButton(renderer, title: isUpdate ? L("Commit and Push") : L("Push and Open")) {}
        cancelButton = PrimaryButton(renderer, title: L("Cancel"), style: .secondary, onPress: onCancel)
        super.init()
        accessibilityLabel = heading.string
        bodyField.isMultiline = true
        titleField.accessibilityLabel = isUpdate ? L("Commit message") : L("Title")
        bodyField.accessibilityLabel = L("Description")
        for field in [titleField, bodyField] { field.showsBackground = false; field.fontSize = 13 }
        titleField.text = title
        bodyField.text = body
        titleField.moveCursor(by: Int.max)
        for w in [scrim, border, card, heading, route, titleBorder, titleBack, bodyBorder, bodyBack, status] + notes as [Widget] { w.isHitTestVisible = false }
        for w in [scrim, shadow, border, card, heading, route, titleBorder, titleBack, titleField] + notes + [status, cancelButton, sendButton] as [Widget] { addChild(w) }
        if !isUpdate { for w in [bodyBorder, bodyBack, bodyField, draftToggle] as [Widget] { addChild(w) } }
        titleField.onSubmit = { [weak self] _ in self?.send() }
        titleField.onChange = { [weak self] _ in self?.update() }
        titleField.onFocusChange = { [weak self] in self?.focus = $0 ? .title : nil; self?.setNeedsLayout() }
        bodyField.onFocusChange = { [weak self] in self?.focus = $0 ? .body : nil; self?.setNeedsLayout() }
        sendButton.onPress = { [weak self] in self?.send() }
        update()
    }

    private var subject: String { titleField.text.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func update() {
        sendButton.isEnabled = !isSending && !subject.isEmpty
        for field in [titleField, bodyField] { field.isEnabled = !isSending }
        setNeedsLayout()
    }

    private func send() {
        guard !isSending, !subject.isEmpty else { return }
        isSending = true
        status.role = .muted
        status.string = L("Committing and pushing…")
        update()
        submit(subject, bodyField.text.trimmingCharacters(in: .whitespacesAndNewlines), draftToggle.isOn, target)
    }

    /// The text stays, so it can be sent again.
    func fail(_ reason: String) {
        isSending = false
        status.role = .danger
        status.string = reason
        update()
    }

    /// Escape closes, Tab goes to the other field, Ctrl+Enter sends. The rest is for the fields.
    func handleKey(_ event: KeyEvent, moveFocus: (TextField) -> Void) -> Bool {
        guard event.phase == .down else { return false }
        switch event.key {
        case .escape: onCancel()
        case .tab where !isUpdate: moveFocus(focus == .title ? bodyField : titleField)
        case .return where event.modifiers.contains(.primary): send()
        default: return false
        }
        return true
    }

    override func sizeThatFits(_ proposed: CGSize) -> CGSize { proposed }

    override func environmentDidChange() {
        super.environmentDidChange()
        setNeedsLayout()
    }

    override func layoutSubviews() {
        let palette = ChillPalette.of(theme)
        let width = min(600, max(320, bounds.width - 48)), inner = width - 36
        let statusH = status.string.isEmpty ? 0 : min(96, ceil(status.layoutSize(CGSize(width: inner, height: .greatestFiniteMagnitude)).height)) + 6
        let chrome = 68 + 34 + CGFloat(notes.count) * 20 + 8 + statusH + 58
        let bodyH: CGFloat = isUpdate ? 0 : min(240, max(80, bounds.height - 80 - chrome - 10))
        let height = chrome + (isUpdate ? 0 : bodyH + 10)
        let frame = CGRect(x: ((bounds.width - width) / 2).rounded(), y: max(24, ((bounds.height - height) * 0.35).rounded()), width: width, height: height)
        let left = frame.minX + 18
        scrim.frame = bounds
        scrim.color = palette.scrim
        shadow.frame = frame
        shadow.cornerRadius = 10
        shadow.blurRadius = 20
        shadow.offsetY = 6
        shadow.color = SIMD4(0, 0, 0, palette.island == ChillPalette.dark.island ? 0.42 : 0.16)
        border.frame = frame
        border.cornerRadius = 10
        border.color = palette.border
        card.frame = frame.insetBy(dx: 1, dy: 1)
        card.cornerRadius = 9
        card.color = palette.overlay
        heading.frame = CGRect(x: left, y: frame.minY + 14, width: inner, height: 22)
        route.frame = CGRect(x: left, y: frame.minY + 38, width: inner, height: 18)
        var y = frame.minY + 68
        func place(_ field: TextField, _ edge: RectangleWidget, _ back: RectangleWidget, _ height: CGFloat, isFocused: Bool) {
            let box = CGRect(x: left, y: y, width: inner, height: height)
            edge.frame = box
            edge.cornerRadius = 6
            edge.color = isFocused ? palette.accent : palette.border
            back.frame = box.insetBy(dx: 1, dy: 1)
            back.cornerRadius = 5
            back.color = palette.island
            field.frame = box.insetBy(dx: 2, dy: 2)
            y += height + 10
        }
        place(titleField, titleBorder, titleBack, 30, isFocused: focus == .title)
        if !isUpdate { place(bodyField, bodyBorder, bodyBack, bodyH, isFocused: focus == .body) }
        for note in notes {
            note.frame = CGRect(x: left, y: y, width: inner, height: 18)
            y += 20
        }
        status.frame = statusH > 0 ? CGRect(x: left, y: y + 4, width: inner, height: statusH) : .zero
        let sendSize = sendButton.sizeThatFits(.zero), cancelSize = cancelButton.sizeThatFits(.zero)
        sendButton.frame = CGRect(x: frame.maxX - 18 - sendSize.width, y: frame.maxY - 44, width: sendSize.width, height: 28)
        cancelButton.frame = CGRect(x: sendButton.frame.minX - 8 - cancelSize.width, y: frame.maxY - 44, width: cancelSize.width, height: 28)
        if !isUpdate {
            let size = draftToggle.sizeThatFits(.zero)
            draftToggle.frame = CGRect(x: left, y: frame.maxY - 42, width: size.width, height: size.height)
        }
        for child in children { child.layout() }
    }

    override func touchBegan(at localPoint: CGPoint) -> Bool { true }
    override func touchEnded(at localPoint: CGPoint) -> Bool { true }
}
