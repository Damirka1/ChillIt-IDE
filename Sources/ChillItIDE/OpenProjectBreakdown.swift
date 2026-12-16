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
    var onMenu: (Widget, [DropdownMenuOverlay.Item]) -> Void = { _, _ in }

    /// Where the columns stand for a given width; narrow panels drop the dates, then the type.
    private struct Columns {
        var type: CGRect = .zero, points: CGRect = .zero, estimate: CGRect = .zero, dates: CGRect = .zero, subject: CGRect = .zero
        init(width: CGFloat, types: Bool, points hasPoints: Bool) {
            var right = width - 6
            func take(_ w: CGFloat) -> CGRect { right -= w; defer { right -= 8 }; return CGRect(x: right, y: 8, width: w, height: 30) }
            if width >= 780 { dates = take(172) }
            estimate = take(78)
            if hasPoints { points = take(58) }
            if types, width >= 560 { type = take(118) }
            subject = CGRect(x: 60, y: 8, width: max(60, right - 60), height: 30)
        }
    }

    private final class Row: Widget {
        let check = RectangleWidget()
        let tick: Label
        let number: Label
        let subject: TextField
        let points: TextField
        let estimate: TextField
        let dates: Label
        let after: Label
        let detail: Label
        let details: TextField
        let line = RectangleWidget()
        private let rings = (0..<4).map { _ in RectangleWidget() }
        private(set) var type: OPSelectButton
        private let renderer: TextRenderer
        var columns = Columns(width: 800, types: true, points: true)
        var expanded = false
        var onToggle: () -> Void = {}
        var onExpand: () -> Void = {}
        var onType: (OPSelectButton) -> Void = { _ in }

        init(_ renderer: TextRenderer, bold: TextRenderer, number index: Int, item: OPBreakdown.Item) {
            self.renderer = renderer
            tick = Label(bold, "✓", size: 12, role: .primary)
            number = Label(bold, "\(index + 1)", size: 12, role: .muted)
            subject = TextField(textRenderer: renderer, placeholder: L("Subject"))
            points = TextField(textRenderer: renderer, placeholder: "—")
            estimate = TextField(textRenderer: renderer, placeholder: "—")
            details = TextField(textRenderer: renderer, placeholder: L("Description in Markdown…"))
            details.isMultiline = true
            dates = Label(renderer, "", size: 12, role: .secondary)
            after = Label(renderer, "", size: 11, role: .accent)
            detail = Label(renderer, "", size: 12, role: .secondary)
            type = OPSelectButton(renderer, title: "")
            super.init()
            subject.text = item.subject
            subject.accessibilityLabel = L("Subject \(index + 1)")
            points.text = item.points.map(String.init) ?? ""
            points.accessibilityLabel = L("Story points \(index + 1)")
            estimate.text = item.minutes > 0 ? OPFocusTime.text(item.minutes * 60) : ""
            estimate.accessibilityLabel = L("Estimate \(index + 1)")
            details.text = item.details
            details.accessibilityLabel = L("Description \(index + 1)")
            for w in rings + [check, tick, dates, after, detail, number, line] as [Widget] {
                w.isHitTestVisible = false
                w.clipsToBounds = true
                addChild(w)
            }
            for w in [subject, points, estimate, details, type] as [Widget] { addChild(w) }
        }

        func setType(_ title: String, enabled: Bool) {
            type.removeFromParent()
            type = OPSelectButton(renderer, title: title, enabled: enabled)
            type.onPress = { [weak self] in self?.onType($0) }
            addChild(type)
        }

        var height: CGFloat { expanded ? 206 : detail.string.isEmpty && after.string.isEmpty ? 48 : 70 }

        override func layoutSubviews() {
            let w = bounds.width, palette = ChillPalette.of(theme)
            check.frame = CGRect(x: 8, y: 14, width: 18, height: 18)
            check.cornerRadius = 5
            tick.frame = CGRect(x: 12, y: 13, width: 14, height: 18)
            number.frame = CGRect(x: 34, y: 14, width: 24, height: 20)
            subject.frame = columns.subject
            points.frame = columns.points
            estimate.frame = columns.estimate
            type.frame = columns.type
            dates.frame = columns.dates.isEmpty ? .zero : CGRect(x: columns.dates.minX + 6, y: 14, width: columns.dates.width - 6, height: 20)
            let afterW = after.string.isEmpty ? 0 : ceil(after.width(of: after.string)) + 14
            after.frame = CGRect(x: 64, y: 45, width: afterW, height: 17)
            detail.frame = CGRect(x: 64 + afterW, y: 44, width: max(0, w - 72 - afterW), height: 18)
            details.frame = expanded ? CGRect(x: 60, y: 68, width: max(0, w - 66), height: 126) : .zero
            for (ring, field) in zip(rings, [subject, points, estimate, details]) {
                field.frame.isEmpty ? (ring.frame = .zero) : opFieldBorder(ring, field.frame, theme)
                ring.opacity = field.isEnabled ? 1 : 0.35
            }
            line.frame = CGRect(x: 0, y: bounds.height - 1, width: w, height: 1)
            line.color = SIMD4(palette.border.x, palette.border.y, palette.border.z, 0.6)
            for w in children { w.layout() }
        }

        /// The check mark on the left, the description under the fields.
        private func zone(_ point: CGPoint) -> Int { point.x < 56 && point.y < 44 ? 1 : point.y >= 40 && point.y < 68 ? 2 : 0 }
        override func touchBegan(at point: CGPoint) -> Bool { zone(point) != 0 }
        override func touchEnded(at point: CGPoint) -> Bool {
            guard bounds.contains(point) else { return true }
            switch zone(point) {
            case 1: onToggle()
            case 2: onExpand()
            default: break
            }
            return true
        }
        override func cursor(at point: CGPoint) -> UICursor? { zone(point) == 0 ? .arrow : .pointingHand }
    }

    private final class Body: Widget {
        var rows: [Row] { children.compactMap { $0 as? Row } }
        override func sizeThatFits(_ proposed: CGSize) -> CGSize {
            CGSize(width: proposed.width, height: rows.reduce(8) { $0 + $1.height })
        }
        override func layoutSubviews() {
            var y: CGFloat = 0
            for row in rows {
                row.frame = CGRect(x: 0, y: y, width: bounds.width, height: row.height)
                row.layout()
                y += row.height
            }
        }
    }

    private let title: Label
    private let summary: Label
    private let status: Label
    private let heads: [Label]
    private let back: PrimaryButton
    private let create: PrimaryButton
    private let discard: PrimaryButton
    private let scroll = ScrollViewWidget()
    private let body = Body()
    private let progress = ProgressBar()
    private var rows: [Row] = []
    private let lines = [RectangleWidget(), RectangleWidget(), RectangleWidget()]
    private(set) var sending = false
    private var steps = (done: 0, all: 1)

    init(renderer: TextRenderer, bold: TextRenderer, plan: OPBreakdown, calendar: OPWorkCalendar, first: Int = OPDay.today) {
        self.plan = plan
        self.calendar = calendar
        self.first = first
        title = Label(bold, L("Subtasks for #\(plan.parent.id)  \(plan.parent.subject)"), size: 15, role: .primary)
        summary = Label(renderer, "", size: 12, role: .secondary)
        status = Label(renderer, "", size: 12, role: .danger)
        heads = [L("SUBTASK"), L("TYPE"), L("POINTS"), L("ESTIMATE"), L("DATES")].map { Label(bold, $0, size: 11, role: .muted) }
        back = PrimaryButton(renderer, title: L("← Tasks"), style: .secondary) {}
        create = PrimaryButton(renderer, title: L("Create"), style: .primary) {}
        discard = PrimaryButton(renderer, title: L("Discard"), style: .secondary) {}
        super.init()
        progress.isHitTestVisible = false
        for w in [title, summary, status, progress] as [Widget] + lines + heads { w.isHitTestVisible = false; w.clipsToBounds = true; addChild(w) }
        scroll.axes = .vertical
        scroll.setContent(body)
        for w in [scroll, back, create, discard] as [Widget] { addChild(w) }
        back.onPress = { [weak self] in if self?.sending == false { self?.onBack() } }
        discard.onPress = { [weak self] in if self?.sending == false { self?.onDiscard() } }
        create.onPress = { [weak self] in self?.submit() }
        for (index, item) in plan.items.enumerated() {
            let row = Row(renderer, bold: bold, number: index, item: item)
            row.onToggle = { [weak self] in self?.toggle(index) }
            row.onExpand = { [weak self] in self?.expand(index) }
            row.onType = { [weak self] in self?.chooseType(index, from: $0) }
            row.subject.onChange = { [weak self] text in self?.plan.items[index].subject = text }
            row.details.onChange = { [weak self] text in self?.plan.items[index].details = text }
            row.points.onChange = { [weak self] text in
                self?.plan.items[index].points = Int(text.trimmingCharacters(in: .whitespaces)).flatMap { $0 >= 0 ? $0 : nil }
                self?.refresh()
            }
            row.estimate.onChange = { [weak self] text in
                guard let self else { return }
                self.plan.items[index].minutes = OPFocusTime.minutes(text, limit: OPBreakdown.maxMinutes) ?? 0
                self.refresh()
            }
            rows.append(row)
            body.addChild(row)
        }
        refresh(types: true)
    }

    var dates: [Int: ClosedRange<Int>] { plan.schedule(from: first, calendar: calendar) }

    func toggle(_ index: Int) {
        guard !sending, plan.items[index].created == nil else { return }
        plan.items[index].included.toggle()
        refresh()
    }

    func expand(_ index: Int) {
        rows[index].expanded.toggle()
        refresh()
    }

    private func chooseType(_ index: Int, from anchor: Widget) {
        guard !sending, plan.items[index].created == nil else { return }
        onMenu(anchor, plan.types.map { type in
            .action(icon: type.id == plan.items[index].type?.id ? .check : nil, title: type.name) { [weak self] in
                self?.plan.items[index].type = type
                self?.refresh(types: true)
            }
        })
    }

    func submit() {
        guard !sending, !plan.chosen.isEmpty else { return }
        func refuse(_ text: String) { status.role = .danger; status.string = text; setNeedsLayout() }
        for index in plan.chosen where plan.items[index].created == nil {
            if plan.items[index].subject.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return refuse(L("Subtask \(index + 1) needs a subject."))
            }
            if !rows[index].estimate.text.isEmpty, plan.items[index].minutes == 0 {
                return refuse(L("Subtask \(index + 1): enter the estimate as 4h or 1h 30m."))
            }
            if plan.allowsPoints(index), !rows[index].points.text.isEmpty, plan.items[index].points == nil {
                return refuse(L("Subtask \(index + 1): story points are a whole number."))
            }
        }
        sending = true
        steps = (0, 1)
        progress.animated = false
        progress.progress = 0
        progress.animated = true
        status.role = .secondary
        status.string = L("Asking the server which fields it allows…")
        refresh(types: true)
        onCreate(plan, dates)
    }

    /// One more subtask or relation exists.
    func advance(_ plan: OPBreakdown, done: Int, of all: Int) {
        guard sending else { return }
        self.plan = plan
        steps = (done, max(1, all))
        progress.progress = Float(done) / Float(steps.all)
        let left = plan.chosen.filter { plan.items[$0].created == nil }.count
        if done > 0 {
            status.string = left > 0 ? L("Creating subtasks: \(plan.chosen.count - left) of \(plan.chosen.count)") : L("Linking subtasks in order…")
        }
        refresh()
    }

    /// Creation stopped halfway: what exists keeps its number, the rest can be tried again.
    func stopped(_ result: OPBreakdownResult) {
        plan = result.breakdown
        sending = false
        status.role = .danger
        status.string = result.error ?? ""
        refresh(types: true)
    }

    private func refresh(types: Bool = false) {
        let dates = self.dates
        let palette = ChillPalette.of(theme)
        let current = sending ? plan.chosen.first { plan.items[$0].created == nil } : nil
        for (index, row) in rows.enumerated() {
            let item = plan.items[index], open = item.included && item.created == nil && !sending
            row.check.color = item.included ? palette.accent : palette.border
            row.tick.string = item.included ? "✓" : ""
            row.tick.color = palette.onAccent
            row.subject.isEnabled = open
            row.estimate.isEnabled = open
            row.details.isEnabled = open
            row.points.isEnabled = open && plan.allowsPoints(index)
            row.points.placeholder = plan.allowsPoints(index) ? "—" : ""
            if types { row.setType(item.type?.name ?? L("Default"), enabled: open) }
            row.opacity = item.included ? 1 : 0.5
            let range = dates[index]
            row.dates.role = item.created != nil || index == current ? .accent : .secondary
            row.dates.string = item.created.map { L("✓ Created  #\($0)") } ?? (index == current ? L("Creating…") : nil)
                ?? range.map { $0.lowerBound == $0.upperBound ? OPDay.display($0.lowerBound) : "\(OPDay.display($0.lowerBound)) → \(OPDay.display($0.upperBound))" } ?? L("Left out")
            let after = item.included ? plan.predecessors(of: index) : []
            row.after.string = after.isEmpty ? "" : L("After ") + after.map { String($0 + 1) }.joined(separator: ", ")
            let text = item.details.split(whereSeparator: \.isNewline).joined(separator: " ")
            row.detail.string = row.expanded ? L("Hide description") : text.isEmpty ? L("Add a description…") : text
            row.setNeedsLayout()
        }
        let left = plan.chosen.filter { plan.items[$0].created == nil }.count
        let total = plan.totalMinutes
        var parts = [L("\(plan.chosen.count) subtask\(plan.chosen.count == 1 ? "" : "s")")]
        if !plan.pointTypes.isEmpty { parts.append(L("\(plan.totalPoints) story points")) }
        if total > 0 { parts.append(L("\(OPFocusTime.text(total * 60)) of work")) }
        if let last = dates.values.map(\.upperBound).max() { parts.append(L("done by \(OPDay.display(last)) at 8 hours a day")) }
        summary.string = parts.joined(separator: "  ·  ")
        create.title = sending ? L("Creating…") : L("Create \(left) subtask\(left == 1 ? "" : "s")")
        create.isEnabled = !sending && left > 0
        discard.isEnabled = !sending
        back.isEnabled = !sending
        setNeedsLayout()
        body.setNeedsLayout()
        scroll.setNeedsLayout()
    }

    override func environmentDidChange() { super.environmentDidChange(); refresh() }

    override func layoutSubviews() {
        let w = bounds.width, h = bounds.height
        let palette = ChillPalette.of(theme)
        back.frame = CGRect(x: 16, y: 10, width: 78, height: 28)
        title.frame = CGRect(x: 108, y: 12, width: max(0, w - 128), height: 24)
        lines[0].frame = CGRect(x: 0, y: 48, width: w, height: 1)
        summary.frame = CGRect(x: 18, y: 60, width: max(0, w - 36), height: 20)
        let listW = max(0, w - 24)
        // The bar of the scroll view lies over its right edge.
        let columns = Columns(width: listW - 10, types: !plan.types.isEmpty, points: !plan.pointTypes.isEmpty)
        for row in rows { row.columns = columns }
        for (head, column) in zip(heads, [columns.subject, columns.type, columns.points, columns.estimate, columns.dates]) {
            head.frame = column.isEmpty ? .zero : CGRect(x: 12 + column.minX + 4, y: 90, width: column.width, height: 16)
        }
        lines[2].frame = CGRect(x: 12, y: 112, width: listW, height: 1)
        scroll.frame = CGRect(x: 12, y: 113, width: listW, height: max(0, h - 113 - 62))
        lines[1].frame = CGRect(x: 0, y: h - 60, width: w, height: 1)
        for line in lines { line.color = palette.border }
        progress.frame = sending ? CGRect(x: 0, y: h - 61, width: w, height: 3) : .zero
        progress.tint = palette.accent
        progress.trackColor = palette.border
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
        1. Read it with op_read and op_form (id \(task.id)); look at its existing subtasks so that nothing is proposed twice.
        2. Look at the code of this project to make the subtasks concrete. Do not change any files.
        3. Propose all of them in one op_breakdown call: 3 to 10 subtasks in the order of work, each with a clear subject, a short description of the result, a realistic estimate (at most 16h), and storyPoints wherever the type has them (compare with similar tasks from op_search). Set type when the default one does not fit. Use "after" only where one subtask really needs another.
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
            guard let box = self?.workInbox, let wake = self?.wake else { return }
            self?.post {
                .breakdown(await api.create(plan, dates: dates) { plan, done, all in
                    box.put(.breakdownProgress(plan, done: done, of: all))
                    wake()
                })
            }
        }
        view.onMenu = { [weak self] anchor, items in
            let frame = anchor.absoluteFrame
            self?.onShowMenu(CGPoint(x: frame.minX, y: frame.maxY + 4), frame.minY - 4, max(180, frame.width), items)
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
        var message = L("Under #\(result.breakdown.parent.id) \(result.breakdown.parent.subject)")
        if result.missingRelations > 0 { message += L(". \(result.missingRelations) relations were refused by the server.") }
        onNotice(L("\(count) subtask\(count == 1 ? "" : "s") created"), message, result.missingRelations > 0)
        showOnTimeline(result.breakdown.parent.project)
    }
}
