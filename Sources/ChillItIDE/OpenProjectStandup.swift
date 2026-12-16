import AlloyApp
import ChillItCore
import Foundation

/// The morning view: tasks for today, late and stuck ones, yesterday's commits, and a text for the team chat.
final class OPStandupView: Widget {
    private final class Row: Widget {
        private let dot = RectangleWidget()
        private let hover = RectangleWidget()
        private let title: Label
        private let note: Label
        private let onOpen: (() -> Void)?

        init(_ renderer: TextRenderer, title text: String, note detail: String, dot color: SIMD4<Float>, late: Bool, onOpen: (() -> Void)?) {
            title = Label(renderer, text, size: 13, role: .primary)
            note = Label(renderer, detail, size: 11, role: late ? .danger : .muted)
            self.onOpen = onOpen
            super.init()
            dot.color = color
            dot.cornerRadius = 3
            hover.color = .zero
            hover.cornerRadius = 6
            for w in [hover, dot, title, note] as [Widget] { w.isHitTestVisible = false; w.clipsToBounds = true; addChild(w) }
            if onOpen != nil { cursor = .pointingHand }
            accessibilityLabel = text
        }
        override func layoutSubviews() {
            hover.frame = bounds
            dot.frame = CGRect(x: 10, y: 12, width: 6, height: 6)
            title.frame = CGRect(x: 26, y: 5, width: max(0, bounds.width - 34), height: 20)
            note.frame = CGRect(x: 26, y: 25, width: max(0, bounds.width - 34), height: 16)
            for child in children { child.layout() }
        }
        override var wantsHover: Bool { onOpen != nil }
        override func hoverBegan() { let c = theme.accent; hover.color = SIMD4(c.x, c.y, c.z, 0.08) }
        override func hoverEnded() { hover.color = .zero }
        override func touchBegan(at point: CGPoint) -> Bool { onOpen != nil }
        override func touchEnded(at point: CGPoint) -> Bool {
            if bounds.contains(point) { onOpen?() }
            return true
        }
    }

    private final class List: Widget {
        var items: [(widget: Widget, height: CGFloat)] = [] {
            didSet {
                for child in children { child.removeFromParent() }
                for item in items { addChild(item.widget) }
                setNeedsLayout()
            }
        }
        override func sizeThatFits(_ proposed: CGSize) -> CGSize {
            CGSize(width: proposed.width, height: items.reduce(8) { $0 + $1.height })
        }
        override func layoutSubviews() {
            var y: CGFloat = 0
            for item in items {
                item.widget.frame = CGRect(x: 0, y: y, width: bounds.width, height: item.height)
                item.widget.layout()
                y += item.height
            }
        }
    }

    private let renderer: TextRenderer
    private let bold: TextRenderer
    private let title: Label
    private let status: Label
    private let textTitle: Label
    private let back: PrimaryButton
    private let refresh: PrimaryButton
    private let write: PrimaryButton
    private let copy: PrimaryButton
    private let scroll = ScrollViewWidget()
    private let list = List()
    private let ring = RectangleWidget()
    private let lines = [RectangleWidget(), RectangleWidget()]
    let message: TextField

    private(set) var report: OPStandup?
    var onBack: () -> Void = {}
    var onRefresh: () -> Void = {}
    var onOpen: (Int) -> Void = { _ in }
    var onCopy: (String) -> Void = { _ in }
    /// The AI to write with, or nil when it is switched off.
    var profile: () -> AIModelProfile? = { nil }
    var wake: @Sendable () -> Void = {}

    private let stream = AIStreamBuffer()
    private var writing: Task<Void, Never>?
    private var written = ""

    init(renderer: TextRenderer, bold: TextRenderer) {
        self.renderer = renderer
        self.bold = bold
        title = Label(bold, L("Today"), size: 15, role: .primary)
        status = Label(renderer, L("Loading your tasks…"), size: 12, role: .secondary)
        textTitle = Label(bold, L("Text for the team chat"), size: 13, role: .primary)
        back = PrimaryButton(renderer, title: L("← Tasks"), style: .secondary) {}
        refresh = PrimaryButton(renderer, title: "↻", style: .secondary) {}
        refresh.accessibilityLabel = L("Refresh")
        write = PrimaryButton(renderer, title: L("Write with AI"), style: .secondary) {}
        copy = PrimaryButton(renderer, title: L("Copy"), style: .primary) {}
        message = TextField(textRenderer: renderer, placeholder: "")
        message.isMultiline = true
        message.accessibilityLabel = L("Text for the team chat")
        super.init()
        ring.isHitTestVisible = false
        for w in [title, status, textTitle] as [Widget] + lines { w.isHitTestVisible = false; w.clipsToBounds = true; addChild(w) }
        scroll.axes = .vertical
        scroll.setContent(list)
        for w in [ring, message, scroll, back, refresh, write, copy] as [Widget] { addChild(w) }
        back.onPress = { [weak self] in self?.onBack() }
        refresh.onPress = { [weak self] in self?.onRefresh() }
        copy.onPress = { [weak self] in self.map { $0.onCopy($0.message.text) } }
        write.onPress = { [weak self] in self?.toggleWriting() }
        updateButtons()
    }

    var isWriting: Bool { writing != nil }

    func show(_ report: OPStandup) {
        stopWriting()
        self.report = report
        message.text = report.text
        rebuild()
    }

    func fail(_ text: String) {
        status.string = text
        status.role = .danger
        setNeedsLayout()
    }

    func loading() {
        stopWriting()
        status.role = .secondary
        status.string = L("Loading your tasks…")
    }

    // MARK: AI

    func toggleWriting() {
        if isWriting {
            stopWriting()
            message.text = report?.text ?? ""
            return
        }
        guard let report else { return }
        guard let profile = profile() else { fail(L("Turn the AI assistant on in Settings to use this.")); return }
        rebuild()
        written = ""
        let buffer = stream, wake = self.wake, run = buffer.reset()
        writing = AIClient.shared.streamChat(profile: profile, messages: report.messages, thinking: false) { event in
            buffer.append(event, generation: run)
            wake()
        }
        updateButtons()
    }

    func stopWriting() {
        writing?.cancel()
        writing = nil
        _ = stream.reset()
        updateButtons()
    }

    /// Takes what the AI wrote since the last frame.
    func tick() {
        guard isWriting, let part = stream.drainIfReady(forceIntervalReached: true) else { return }
        written += part.content
        let text = written.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.isEmpty { message.text = text }
        guard part.finished else { return }
        writing = nil
        if let error = part.error {
            message.text = report?.text ?? ""
            fail(error)
        } else if text.isEmpty {
            fail(L("The AI returned no text."))
        }
        updateButtons()
    }

    private func updateButtons() {
        write.title = isWriting ? L("Stop") : L("Write with AI")
        write.isEnabled = report?.text.isEmpty == false
        copy.isEnabled = write.isEnabled && !isWriting
        message.isEnabled = !isWriting
        setNeedsLayout()
    }

    // MARK: List

    private func rebuild() {
        guard let report else { return }
        let palette = ChillPalette.of(theme)
        var items: [(Widget, CGFloat)] = []
        func section(_ title: String, _ rows: [Widget]) {
            guard !rows.isEmpty else { return }
            let label = Label(bold, "\(title)  \(rows.count)", size: 12, role: .secondary)
            label.isHitTestVisible = false
            items.append((label, 24))
            items += rows.map { ($0, 46) }
            items.append((Widget(), 12))
        }
        func row(_ task: OPTask, note: String? = nil) -> Row {
            let due = OPDay.parse(task.scheduledDue)
            let late = due.map { $0 < report.today } ?? false
            let when = due.map { late ? L("Due \(OPDay.display($0))") : $0 == report.today ? L("Due today") : L("Until \(OPDay.display($0))") }
            let status = task.links["status"]?.name ?? ""
            let id = task.id
            return Row(renderer, title: "#\(id)  \(task.subject)", note: [note ?? status, when ?? "", task.project.name].filter { !$0.isEmpty }.joined(separator: "  ·  "),
                       dot: OPVisualStyle.statusBadge(for: status, theme: theme).dot, late: late) { [weak self] in self?.onOpen(id) }
        }
        section(L("Overdue"), report.overdue.map { row($0) })
        section(L("Waiting for other tasks"), report.blocked.map { item in
            row(item.task, note: L("Waits for ") + item.by.map { "#\($0.id) \($0.subject)" }.joined(separator: ", "))
        })
        section(L("Today"), report.current.map { row($0) })
        let sinceYesterday = report.since == report.today - 1
        section(sinceYesterday ? L("Your commits since yesterday") : L("Your commits since \(OPDay.display(report.since))"), report.commits.map {
            Row(renderer, title: $0.subject, note: "\($0.hash.prefix(8))  ·  \(Localization.dateAndTime($0.date))",
                dot: palette.accent, late: false, onOpen: nil)
        })
        let names = Dictionary((report.overdue + report.current + report.blocked.map(\.task)).map { ($0.id, $0.subject) }, uniquingKeysWith: { a, _ in a })
        section(sinceYesterday ? L("Time on task branches since yesterday") : L("Time on task branches since \(OPDay.display(report.since))"), report.tracked.map { entry in
            Row(renderer, title: "#\(entry.task)  \(names[entry.task] ?? "")", note: OPFocusTime.text(entry.seconds) + L(", not logged yet"), dot: palette.accent,
                late: false) { [weak self] in self?.onOpen(entry.task) }
        })
        list.items = items
        status.role = .secondary
        status.string = items.isEmpty ? L("Nothing is planned for today, and there are no new commits.")
            : L("\(OPDay.display(report.today))  ·  \(report.current.count) for today  ·  \(report.overdue.count) overdue  ·  \(report.blocked.count) waiting")
        updateButtons()
        scroll.setNeedsLayout()
    }

    override func environmentDidChange() { super.environmentDidChange(); rebuild() }

    override func layoutSubviews() {
        let w = bounds.width, h = bounds.height
        let palette = ChillPalette.of(theme)
        for line in lines { line.color = palette.border }
        back.frame = CGRect(x: 16, y: 10, width: 78, height: 28)
        let titleWidth = ceil(title.layoutSize(CGSize(width: 200, height: 24)).width) + 4
        title.frame = CGRect(x: 108, y: 12, width: titleWidth, height: 24)
        status.frame = CGRect(x: 116 + titleWidth, y: 14, width: max(0, w - 180 - titleWidth), height: 20)
        refresh.frame = CGRect(x: w - 50, y: 9, width: 34, height: 30)
        lines[0].frame = CGRect(x: 0, y: 48, width: w, height: 1)
        // Side by side when there is room, the text under the list otherwise.
        let wide = w >= 760
        let side = wide ? CGRect(x: (w * 0.56).rounded(), y: 49, width: w - (w * 0.56).rounded(), height: h - 49)
            : CGRect(x: 0, y: 49 + ((h - 49) * 0.55).rounded(), width: w, height: h - 49 - ((h - 49) * 0.55).rounded())
        scroll.frame = CGRect(x: 14, y: 60, width: max(0, (wide ? side.minX : w) - 24), height: max(0, (wide ? h : side.minY) - 66))
        lines[1].frame = wide ? CGRect(x: side.minX, y: side.minY, width: 1, height: side.height) : CGRect(x: 0, y: side.minY, width: w, height: 1)
        textTitle.frame = CGRect(x: side.minX + 18, y: side.minY + 14, width: max(0, side.width - 36), height: 20)
        let field = CGRect(x: side.minX + 18, y: side.minY + 42, width: max(0, side.width - 36), height: max(40, side.height - 42 - 62))
        message.frame = field
        opFieldBorder(ring, field, theme)
        copy.frame = CGRect(x: side.maxX - 118, y: h - 46, width: 100, height: 30)
        write.frame = CGRect(x: side.maxX - 246, y: h - 46, width: 120, height: 30)
        for child in children { child.layout() }
    }
}

extension OpenProjectOverlay {
    func presentStandup() {
        let view = OPStandupView(renderer: renderer, bold: boldRenderer)
        view.wake = wake
        view.profile = { [weak self] in self?.aiProfile() }
        view.onBack = { [weak self] in self?.closeStandup() }
        view.onOpen = { [weak self] id in self?.openTask(id) }
        view.onRefresh = { [weak self] in self?.loadStandup() }
        view.onCopy = { [weak self] text in
            self?.resolvedInputHandler?.platform.clipboardString = text
            self?.onNotice(L("Copied"), L("The text is ready to paste into the team chat."), false)
        }
        standupView = view
        loadStandup()
        render()
    }

    func closeStandup() {
        standupView?.stopWriting()
        standupView = nil
        render()
    }

    private func loadStandup() {
        guard let api = client, let view = standupView else { return }
        view.loading()
        let today = OPDay.today, calendar = workCalendar, root = repository()
        let since = OPStandup.since(today, calendar: calendar)
        let tracked = focus.tracked(server: serverKey, since: OPDay.iso(since))
        let parts = OPDay.civil(since)
        let moment = Calendar.current.date(from: DateComponents(year: parts.year, month: parts.month, day: parts.day)) ?? Date()
        #if DEBUG
        if previewPlanning, let demo = try? OPDraft.samplePlanningForCapture() {
            let open = demo.tasks.filter { $0.links["status"]?.name != "Closed" }
            view.show(OPStandup(mine: open.filter { $0.links["assignee"]?.name == "Alex M." || $0.id == 2021 }, unfinished: open, dependencies: demo.dependencies,
                                commits: root.flatMap { try? GitClient(root: $0).myCommits(since: moment) } ?? [], tracked: tracked, today: today, calendar: calendar))
            return
        }
        #endif
        post {
            do {
                let tasks = try await api.standupTasks()
                let commits = root.flatMap { try? GitClient(root: $0).myCommits(since: moment) } ?? []
                return .standup(OPStandup(mine: tasks.mine, unfinished: tasks.unfinished, dependencies: tasks.dependencies,
                                          commits: commits, tracked: tracked, today: today, calendar: calendar))
            } catch { return .standupFailed((error as? OPError ?? .network).rawValue) }
        }
    }
}
