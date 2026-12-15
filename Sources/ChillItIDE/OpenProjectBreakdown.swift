import AlloyApp
import ChillItCore
import Foundation

/// Reviews the subtasks an AI proposed for a task: pick, rename, re-estimate, then create them all.
final class OPBreakdownView: Widget {
    private(set) var plan: OPBreakdown
    private let calendar: OPWorkCalendar
    private let first: Int
    var onCreate: (OPBreakdown, [Int: ClosedRange<Int>]) -> Void = { _, _ in }
    var onDiscard: () -> Void = {}
    var onBack: () -> Void = {}

    private final class Row: Widget {
        let check: RectangleWidget
        let tick: Label
        let subject: TextField
        let estimate: TextField
        let dates: Label
        let detail: Label
        let rings = [RectangleWidget(), RectangleWidget()]
        let number: Label
        let line = RectangleWidget()
        var onToggle: () -> Void = {}

        init(_ renderer: TextRenderer, bold: TextRenderer, number index: Int, item: OPBreakdown.Item) {
            check = RectangleWidget()
            tick = Label(bold, "✓", size: 12, role: .primary)
            subject = TextField(textRenderer: renderer, placeholder: "Subject")
            estimate = TextField(textRenderer: renderer, placeholder: "—")
            dates = Label(renderer, "", size: 11, role: .secondary)
            detail = Label(renderer, "", size: 11, role: .muted)
            number = Label(bold, "\(index + 1)", size: 12, role: .muted)
            super.init()
            subject.text = item.subject
            subject.accessibilityLabel = "Subject \(index + 1)"
            estimate.text = item.minutes > 0 ? OPFocusTime.text(item.minutes * 60) : ""
            estimate.accessibilityLabel = "Estimate \(index + 1)"
            for w in rings + [check, tick, dates, detail, number, line] as [Widget] { w.isHitTestVisible = false; addChild(w) }
            dates.clipsToBounds = true
            detail.clipsToBounds = true
            addChild(subject)
            addChild(estimate)
        }

        override func layoutSubviews() {
            let w = bounds.width
            let palette = ChillPalette.of(theme)
            number.frame = CGRect(x: 36, y: 14, width: 24, height: 20)
            check.frame = CGRect(x: 8, y: 14, width: 18, height: 18)
            check.cornerRadius = 5
            tick.frame = CGRect(x: 12, y: 13, width: 14, height: 18)
            let dateW: CGFloat = w >= 620 ? 186 : 0
            let estimateX = w - dateW - 82
            subject.frame = CGRect(x: 62, y: 8, width: max(60, estimateX - 72), height: 30)
            estimate.frame = CGRect(x: estimateX, y: 8, width: 74, height: 30)
            dates.frame = CGRect(x: w - dateW + 6, y: 13, width: max(0, dateW - 10), height: 20)
            detail.frame = CGRect(x: 66, y: 42, width: max(0, w - 76), height: 17)
            opFieldBorder(rings[0], subject.frame, theme)
            opFieldBorder(rings[1], estimate.frame, theme)
            line.frame = CGRect(x: 0, y: bounds.height - 1, width: w, height: 1)
            line.color = SIMD4(palette.border.x, palette.border.y, palette.border.z, 0.6)
            for w in children { w.layout() }
        }

        override func touchBegan(at point: CGPoint) -> Bool { point.x < 58 }
        override func touchEnded(at point: CGPoint) -> Bool {
            if bounds.contains(point), point.x < 58 { onToggle() }
            return true
        }
        override func cursor(at point: CGPoint) -> UICursor? { point.x < 58 ? .pointingHand : .arrow }
    }

    private final class Body: Widget {
        var height: CGFloat = 0
        override func sizeThatFits(_ proposed: CGSize) -> CGSize { CGSize(width: proposed.width, height: height) }
        override func layoutSubviews() {
            for (index, row) in children.enumerated() {
                row.frame = CGRect(x: 0, y: CGFloat(index) * 66, width: bounds.width, height: 66)
                row.layout()
            }
        }
    }

    private let title: Label
    private let summary: Label
    private let status: Label
    private let back: PrimaryButton
    private let create: PrimaryButton
    private let discard: PrimaryButton
    private let scroll = ScrollViewWidget()
    private let body = Body()
    private var rows: [Row] = []
    private let lines = [RectangleWidget(), RectangleWidget()]
    private var sending = false

    init(renderer: TextRenderer, bold: TextRenderer, plan: OPBreakdown, calendar: OPWorkCalendar, first: Int = OPDay.today) {
        self.plan = plan
        self.calendar = calendar
        self.first = first
        title = Label(bold, "Subtasks for #\(plan.parent.id)  \(plan.parent.subject)", size: 15, role: .primary)
        summary = Label(renderer, "", size: 12, role: .secondary)
        status = Label(renderer, "", size: 12, role: .danger)
        back = PrimaryButton(renderer, title: "← Tasks", style: .secondary) {}
        create = PrimaryButton(renderer, title: "Create", style: .primary) {}
        discard = PrimaryButton(renderer, title: "Discard", style: .secondary) {}
        super.init()
        for w in [title, summary, status] + lines as [Widget] { w.isHitTestVisible = false; w.clipsToBounds = true; addChild(w) }
        scroll.axes = .vertical
        scroll.setContent(body)
        for w in [scroll, back, create, discard] as [Widget] { addChild(w) }
        back.onPress = { [weak self] in if self?.sending == false { self?.onBack() } }
        discard.onPress = { [weak self] in if self?.sending == false { self?.onDiscard() } }
        create.onPress = { [weak self] in self?.submit() }
        for (index, item) in plan.items.enumerated() {
            let row = Row(renderer, bold: bold, number: index, item: item)
            row.onToggle = { [weak self] in self?.toggle(index) }
            row.subject.onChange = { [weak self] text in self?.plan.items[index].subject = text }
            row.estimate.onChange = { [weak self] text in
                guard let self else { return }
                self.plan.items[index].minutes = OPFocusTime.minutes(text, limit: OPBreakdown.maxMinutes) ?? 0
                self.refresh()
            }
            rows.append(row)
            body.addChild(row)
        }
        body.height = CGFloat(rows.count) * 66
        refresh()
    }

    var dates: [Int: ClosedRange<Int>] { plan.schedule(from: first, calendar: calendar) }

    func toggle(_ index: Int) {
        guard !sending, plan.items[index].created == nil else { return }
        plan.items[index].included.toggle()
        refresh()
    }

    func submit() {
        guard !sending, !plan.chosen.isEmpty else { return }
        for index in plan.chosen where plan.items[index].created == nil {
            if plan.items[index].subject.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                status.string = "Subtask \(index + 1) needs a subject."
                return
            }
            let text = rows[index].estimate.text
            if !text.isEmpty, plan.items[index].minutes == 0 {
                status.string = "Subtask \(index + 1): enter the estimate as 4h or 1h 30m."
                return
            }
        }
        sending = true
        status.string = ""
        refresh()
        onCreate(plan, dates)
    }

    /// Creation stopped halfway: what exists keeps its number, the rest can be tried again.
    func stopped(_ result: OPBreakdownResult) {
        plan = result.breakdown
        sending = false
        status.string = result.error ?? ""
        refresh()
    }

    private func refresh() {
        let dates = self.dates
        let palette = ChillPalette.of(theme)
        for (index, row) in rows.enumerated() {
            let item = plan.items[index]
            row.check.color = item.included ? palette.accent : palette.border
            row.tick.string = item.included ? "✓" : ""
            row.tick.color = palette.onAccent
            row.subject.isEnabled = item.included && item.created == nil && !sending
            row.estimate.isEnabled = row.subject.isEnabled
            row.opacity = item.included ? 1 : 0.5
            for ring in row.rings { ring.opacity = item.included ? 1 : 0.2 }
            let range = dates[index]
            row.dates.string = item.created.map { "Created · #\($0)" }
                ?? range.map { $0.lowerBound == $0.upperBound ? OPDay.display($0.lowerBound) : "\(OPDay.display($0.lowerBound)) → \(OPDay.display($0.upperBound))" } ?? "Left out"
            let after = item.included ? plan.predecessors(of: index) : []
            let text = item.details.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
            row.detail.string = [after.isEmpty ? "" : "After " + after.map { String($0 + 1) }.joined(separator: ", "), text]
                .filter { !$0.isEmpty }.joined(separator: "  ·  ")
        }
        let left = plan.chosen.filter { plan.items[$0].created == nil }.count
        let total = plan.totalMinutes
        var parts = ["\(plan.chosen.count) subtask\(plan.chosen.count == 1 ? "" : "s")"]
        if total > 0 { parts.append("\(OPFocusTime.text(total * 60)) of work") }
        if let last = dates.values.map(\.upperBound).max() { parts.append("done by \(OPDay.display(last)) at 8 hours a day") }
        summary.string = parts.joined(separator: "  ·  ")
        create.title = sending ? "Creating…" : "Create \(left) subtask\(left == 1 ? "" : "s")"
        create.isEnabled = !sending && left > 0
        setNeedsLayout()
        body.setNeedsLayout()
    }

    override func environmentDidChange() { super.environmentDidChange(); refresh() }

    override func layoutSubviews() {
        let w = bounds.width, h = bounds.height
        let palette = ChillPalette.of(theme)
        back.frame = CGRect(x: 16, y: 10, width: 70, height: 28)
        title.frame = CGRect(x: 100, y: 12, width: max(0, w - 120), height: 24)
        lines[0].frame = CGRect(x: 0, y: 48, width: w, height: 1)
        summary.frame = CGRect(x: 18, y: 60, width: max(0, w - 36), height: 20)
        scroll.frame = CGRect(x: 10, y: 88, width: max(0, w - 20), height: max(0, h - 88 - 62))
        lines[1].frame = CGRect(x: 0, y: h - 60, width: w, height: 1)
        for line in lines { line.color = palette.border }
        status.frame = CGRect(x: 18, y: h - 40, width: max(0, w - 320), height: 20)
        discard.frame = CGRect(x: w - 282, y: h - 44, width: 100, height: 30)
        create.frame = CGRect(x: w - 174, y: h - 44, width: 156, height: 30)
        for child in children { child.layout() }
    }
}

extension OpenProjectOverlay {
    /// Asks the AI to split a task; the user allows AI access to its project first.
    func breakDown(_ task: OPTask) {
        if agent?.active == true, agent?.project.id == task.project.id {
            onBreakDown(task)
        } else {
            askingFor = task
            asking = true
            render()
        }
    }

    static func breakdownPrompt(_ task: OPTask) -> String {
        """
        Break OpenProject task #\(task.id) "\(task.subject)" down into subtasks.
        1. Read it with op_form (id \(task.id)).
        2. Look at the code of this project to make the subtasks concrete. Do not change any files.
        3. Propose all of them in one op_breakdown call: 3 to 10 subtasks in the order of work, each with a clear subject, a short description of the result, and a realistic estimate (at most 16h). Use "after" only where one subtask really needs another.
        Write in the language of the task. Finish with two sentences about the risks.
        """
    }

    func reviewBreakdown(_ plan: OPBreakdown) {
        let view = OPBreakdownView(renderer: renderer, bold: boldRenderer, plan: plan, calendar: workCalendar)
        view.onBack = { [weak self] in self?.breakdownView = nil; self?.render() }
        view.onDiscard = { [weak self] in
            self?.agent?.discard()
            self?.breakdownView = nil
            self?.render()
        }
        view.onCreate = { [weak self] plan, dates in
            guard let api = self?.client else { return }
            self?.post { .breakdown(await api.create(plan, dates: dates)) }
        }
        breakdownView = view
        render()
    }

    func finishBreakdown(_ result: OPBreakdownResult) {
        guard result.error == nil else {
            breakdownView?.stopped(result)
            planningStore.invalidate()
            return
        }
        agent?.discard()
        breakdownView = nil
        let count = result.breakdown.createdIDs.count
        var message = "Under #\(result.breakdown.parent.id) \(result.breakdown.parent.subject)"
        if result.missingRelations > 0 { message += ". \(result.missingRelations) relations were refused by the server." }
        onNotice("\(count) subtask\(count == 1 ? "" : "s") created", message, result.missingRelations > 0)
        showOnTimeline(result.breakdown.parent.project)
    }
}
