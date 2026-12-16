import AlloyApp
import ChillItCore
import Foundation

/// Compact confirmation card docked in AIPane when the agent has a pending OpenProject draft.
final class OpenProjectDraftCard: Widget {
    var onReview: () -> Void = {}
    var onDiscard: () -> Void = {}

    private let border = RectangleWidget()
    private let bg = RectangleWidget()
    private let header: Label
    private let title: Label
    private let summary: Label
    private let reviewBtn: PrimaryButton
    private let discardBtn: PrimaryButton
    private(set) var draftID: UUID?

    init(renderer: TextRenderer, boldRenderer: TextRenderer) {
        header = Label(boldRenderer, "", size: 11, role: .accent)
        title = Label(boldRenderer, "", size: 12, role: .primary)
        summary = Label(renderer, "", size: 11, role: .secondary)
        reviewBtn = PrimaryButton(renderer, title: L("Review & apply"), style: .primary) {}
        discardBtn = PrimaryButton(renderer, title: L("Discard"), style: .secondary) {}
        super.init()
        clipsToBounds = true
        for w in [border, bg, header, title, summary] as [Widget] {
            w.isHitTestVisible = false
            w.clipsToBounds = true
            addChild(w)
        }
        addChild(reviewBtn)
        addChild(discardBtn)
        reviewBtn.onPress = { [weak self] in self?.onReview() }
        discardBtn.onPress = { [weak self] in self?.onDiscard() }
    }

    @discardableResult
    func update(agent: OpenProjectAgent?) -> Bool {
        let draft = agent?.draft, plan = agent?.breakdown
        let nextID = draft?.id ?? plan?.id
        guard nextID != draftID else { return false }
        draftID = nextID
        if let plan, let agent {
            header.string = L("OpenProject plan · \(agent.project.name)")
            title.string = "#\(plan.parent.id)  \(plan.parent.subject)"
            let points = plan.totalPoints > 0 ? L("  ·  \(plan.totalPoints) points") : ""
            let work = points + (plan.totalMinutes > 0 ? "  ·  \(OPFocusTime.text(plan.totalMinutes * 60))" : "")
            summary.string = L("\(plan.items.count) subtask\(plan.items.count == 1 ? "" : "s")\(work)  ·  ") + plan.items.prefix(2).map(\.subject).joined(separator: ", ")
            setNeedsLayout()
            return true
        }
        guard let draft, let agent else {
            header.string = ""
            title.string = ""
            summary.string = ""
            setNeedsLayout()
            return true
        }
        let host = agent.serverHost.isEmpty ? "" : " · " + agent.serverHost
        header.string = L("OpenProject draft · \(agent.project.name)\(host)")
        let prefix = draft.original.id == 0 ? L("New task") : "#\(draft.original.id)"
        title.string = "\(prefix)  \(draft.task.subject)"
        let diffs = draft.changeSummary().prefix(3).map { item -> String in
            let from = item.before.isEmpty ? "—" : opDisplayDates(item.before)
            let to = item.after.isEmpty ? "—" : opDisplayDates(item.after)
            return "\(item.label): \(from) → \(to)"
        }
        summary.string = diffs.isEmpty ? L("Ready to review in OpenProject tab.") : diffs.joined(separator: "  ·  ")
        setNeedsLayout()
        return true
    }

    var isVisible: Bool { draftID != nil }
    static let preferredHeight: CGFloat = 94

    override func layoutSubviews() {
        let palette = ChillPalette.of(theme)
        guard isVisible, bounds.width > 40 else {
            for c in children { c.frame = .zero }
            return
        }
        border.frame = bounds
        border.cornerRadius = 10
        border.color = palette.tabSelectedBorder
        bg.frame = bounds.insetBy(dx: 1, dy: 1)
        bg.cornerRadius = 9
        bg.color = palette.tabSelected

        let pad: CGFloat = 10
        let w = max(0, bounds.width - pad * 2)
        header.frame = CGRect(x: pad, y: 7, width: w, height: 15)
        title.frame = CGRect(x: pad, y: 23, width: w, height: 17)
        summary.frame = CGRect(x: pad, y: 41, width: w, height: 15)
        let btnY = bounds.height - 32
        let reviewW = min(124, max(90, w * 0.54))
        let discardW = min(78, max(64, w - reviewW - 8))
        reviewBtn.frame = CGRect(x: pad, y: btnY, width: reviewW, height: 24)
        discardBtn.frame = CGRect(x: pad + reviewW + 8, y: btnY, width: discardW, height: 24)
        for w in [header, title, summary, reviewBtn, discardBtn] as [Widget] { w.layout() }
    }
}
