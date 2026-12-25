import AlloyApp
import ChillItCore
import Foundation

/// Results of background work around a task: starting it, its commits and its time.
enum OPWorkEvent: Sendable {
    /// What starting the task would do; `forAgent`: an agent starts it, not the user.
    case plan(OPWorkPlan, forAgent: Bool)
    case started(Int, changed: Bool)
    case notStarted(Int, String)
    case commits(Int, [GitCommit])
    case timeForm(Int, OPTimeForm)
    case timeLogged(Int, day: String, minutes: Int)
    case timeFailed(Int, String)
    case breakdown(OPBreakdownResult)
    case breakdownProgress(OPBreakdown, done: Int, of: Int)
    case calendar(OPWorkCalendar)
    case standup(OPStandup)
    case standupFailed(String)
}

final class OPWorkInbox: @unchecked Sendable {
    private let lock = NSLock()
    private var events: [OPWorkEvent] = []
    func put(_ event: OPWorkEvent) { lock.withLock { events.append(event) } }
    func take() -> [OPWorkEvent] { lock.withLock { defer { events.removeAll() }; return events } }
}

// MARK: - Start work, commits, time

extension OpenProjectOverlay {
    func post(_ work: @escaping @Sendable () async -> OPWorkEvent?) {
        let box = workInbox, wake = self.wake
        Task.detached {
            guard let event = await work() else { return }
            box.put(event)
            wake()
        }
    }

    /// Asks the server what "Start work" would change; the window then shows the plan.
    func prepareWork(on id: Int, forAgent: Bool = false) {
        guard let api = client, !busy else { return }
        guard repository() != nil else {
            onNotice(L("Open the project of this task first"), L("Starting work creates a branch, and no Git repository is open."), true)
            return
        }
        #if DEBUG
        if previewExtras, let draft { workInbox.put(.plan(OPWorkPlan(draft, user: nil), forAgent: forAgent)); wake(); return }
        #endif
        post {
            do { return .plan(try await api.workPlan(id), forAgent: forAgent) }
            catch { return .notStarted(id, (error as? OPError ?? .network).rawValue) }
        }
    }

    /// The branch exists: move the task to the status shown in the plan.
    func applyWork(_ plan: OPWorkPlan) {
        guard let api = client, plan.status != nil || plan.assignsMe else { return }
        let id = plan.task.id
        #if DEBUG
        if previewExtras { return }
        #endif
        post {
            do { return .started(id, changed: try await api.startWork(id)) }
            catch { return .notStarted(id, (error as? OPError ?? .network).rawValue) }
        }
    }

    func loadCommits(for id: Int) {
        taskCommits = []
        guard let root = repository() else { return }
        post { .commits(id, (try? GitClient(root: root).commits(ofTask: id)) ?? []) }
    }

    /// The server's activity with commits of the open repository among it.
    var shownExtras: OPTaskExtras {
        var extras = taskExtras
        extras.activities = OPActivity.merging(extras.activities, commits: taskCommits)
        return extras
    }

    // MARK: Time

    var serverKey: String { (client?.profile ?? OpenProjectConnection.saved)?.account ?? "" }

    /// Called on every input event; `branchTask` is the task of the checked-out branch.
    func noteActivity(now: Date = Date()) {
        guard let profile = client?.profile ?? OpenProjectConnection.saved else { return }
        focus.touch(server: profile.account, task: branchTask, now: now)
        guard branchTask != nil, now.timeIntervalSince(focusSavedAt) > 60 else { return }
        saveFocus(now: now)
    }

    func saveFocus(now: Date = Date()) {
        focusSavedAt = now
        Preferences.set(try? JSONEncoder().encode(focus), forKey: "op.focus")
    }

    static func savedFocus() -> OPFocusTime {
        var focus = UserDefaults.standard.data(forKey: "op.focus")
            .flatMap { try? JSONDecoder().decode(OPFocusTime.self, from: $0) } ?? OPFocusTime()
        focus.prune()
        return focus
    }

    func trackedDays(_ id: Int) -> [(day: String, seconds: Int)] { focus.days(server: serverKey, task: id) }

    func presentTimeCard(_ task: OPTask) {
        guard let api = client else { return }
        let card = OPTimeCard(renderer: renderer, bold: boldRenderer, task: task, tracked: trackedDays(task.id))
        let id = task.id, day = card.day
        card.onClose = { [weak self] in self?.timeCard = nil; self?.render() }
        card.onForget = { [weak self] day in
            guard let self else { return }
            self.focus.clear(server: self.serverKey, task: id, day: day)
            self.saveFocus()
            self.timeCard = nil
            self.render()
        }
        card.onMenu = { [weak self] anchor, items in
            let frame = anchor.absoluteFrame
            self?.onShowMenu(CGPoint(x: frame.minX, y: frame.maxY + 4), frame.minY - 4, max(220, frame.width), items)
        }
        card.onLog = { [weak self] day, minutes, activity, comment in
            self?.post {
                do {
                    try await api.logTime(task: id, day: day, minutes: minutes, activity: activity, comment: comment)
                    return .timeLogged(id, day: day, minutes: minutes)
                } catch { return .timeFailed(id, (error as? OPError ?? .network).rawValue) }
            }
        }
        timeCard = card
        render()
        #if DEBUG
        if previewExtras {
            card.use(OPTimeForm(activities: [OPChoice(1, "Management"), OPChoice(3, "Development")], activity: OPChoice(3, "Development")))
            return
        }
        #endif
        post {
            do { return .timeForm(id, try await api.timeForm(task: id, day: day)) }
            catch { return .timeFailed(id, (error as? OPError ?? .network).rawValue) }
        }
    }

    // MARK: Results

    func tickWork() {
        standupView?.tick()
        for event in workInbox.take() {
            switch event {
            case let .plan(plan, forAgent): if forAgent { onAssign(plan) } else { onStartWork(plan) }
            case let .started(id, changed):
                guard changed else { break }
                planningStore.invalidate()
                // Show the new status, but never over edits that are not saved.
                if let draft, draft.original.id == id, !draft.hasChanges { reopen(id) } else if draft == nil { reloadList() }
            case let .notStarted(id, message): onNotice(L("Task #\(id) was not changed"), message, true)
            case let .commits(id, list):
                guard draft?.original.id == id, !list.isEmpty else { break }
                taskCommits = list
                render()
            case let .timeForm(id, form):
                if timeCard?.taskID == id { timeCard?.use(form) }
            case let .timeLogged(id, day, minutes):
                focus.clear(server: serverKey, task: id, day: day)
                saveFocus()
                if timeCard?.taskID == id { timeCard = nil }
                onNotice(L("Time logged"), "\(OPFocusTime.text(minutes * 60)) on #\(id), \(opDisplayDates(day))", false)
                if let draft, draft.original.id == id, !draft.hasChanges { reopen(id) } else { render() }
            case .breakdown(let result): finishBreakdown(result)
            case let .breakdownProgress(plan, done, all): breakdownView?.advance(plan, done: done, of: all)
            case .calendar(let days): workCalendar = days
            case .standup(let report): standupView?.show(report)
            case .standupFailed(let message): standupView?.fail(message)
            case let .timeFailed(id, message):
                if timeCard?.taskID == id { timeCard?.fail(message) }
            }
        }
    }
}

/// Logs time on a task: one day at a time, starting from what was measured on its branch.
final class OPTimeCard: Widget {
    let taskID: Int
    private(set) var day: String
    var onClose: () -> Void = {}
    var onForget: (String) -> Void = { _ in }
    var onMenu: (Widget, [DropdownMenuOverlay.Item]) -> Void = { _, _ in }
    var onLog: (_ day: String, _ minutes: Int, _ activity: Int?, _ comment: String) -> Void = { _, _, _, _ in }

    private let renderer: TextRenderer
    private let bold: TextRenderer
    private let subject: String
    private let days: [(day: String, seconds: Int)]
    let hours: TextField
    let note: TextField
    private let status: Label
    private var form: OPTimeForm?
    private var activity: OPChoice?
    private var sending = false
    private let content = Widget()
    private var builtSize = CGSize.zero

    init(renderer: TextRenderer, bold: TextRenderer, task: OPTask, tracked: [(day: String, seconds: Int)]) {
        self.renderer = renderer
        self.bold = bold
        taskID = task.id
        subject = task.subject
        let today = OPFocusTime.day(Date())
        days = (tracked.contains { $0.day == today } ? tracked : [(today, 0)] + tracked).prefix(5).map { $0 }
        day = tracked.first?.day ?? today
        hours = TextField(textRenderer: renderer, placeholder: "1h 30m")
        note = TextField(textRenderer: renderer, placeholder: L("What was done (optional)"))
        status = Label(renderer, "", size: 12, role: .danger)
        super.init()
        hours.accessibilityLabel = L("Time")
        note.accessibilityLabel = L("Comment")
        hours.text = tracked.first.map { OPFocusTime.text($0.seconds) } ?? ""
        hours.onSubmit = { [weak self] _ in self?.submit() }
        note.onSubmit = { [weak self] _ in self?.submit() }
        addChild(content)
    }

    func use(_ form: OPTimeForm) {
        self.form = form
        activity = form.activity ?? form.activities.first
        rebuild()
    }

    func fail(_ message: String) {
        sending = false
        status.string = message
        rebuild()
    }

    func submit() {
        guard !sending else { return }
        guard let minutes = OPFocusTime.minutes(hours.text) else { fail(L("Enter the time as 1h 30m, 1:30 or 90m.")); return }
        guard form != nil else { return }
        sending = true
        status.string = ""
        rebuild()
        onLog(day, minutes, activity?.id, note.text.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private func rebuild() { builtSize = .zero; setNeedsLayout() }

    override func environmentDidChange() { super.environmentDidChange(); rebuild() }

    override func layoutSubviews() {
        guard builtSize != bounds.size, bounds.width > 0 else { return }
        builtSize = bounds.size
        content.frame = bounds
        content.removeAllChildren()
        let palette = ChillPalette.of(theme)
        let w = min(520, bounds.width - 32), h: CGFloat = 330
        let x = ((bounds.width - w) / 2).rounded(), y = max(20, min(92, ((bounds.height - h) / 2).rounded()))
        let left = x + 24, inner = w - 48
        func place(_ widget: Widget, _ frame: CGRect) {
            if widget is TextField {
                let ring = RectangleWidget()
                opFieldBorder(ring, frame, theme)
                content.addChild(ring)
            }
            widget.frame = frame
            content.addChild(widget)
            widget.layout()
        }
        func card(_ frame: CGRect, _ color: SIMD4<Float>, _ radius: Float) {
            let rect = RectangleWidget()
            rect.isHitTestVisible = false
            rect.color = color
            rect.cornerRadius = radius
            place(rect, frame)
        }
        func caption(_ text: String, _ top: CGFloat, _ role: Label.Role = .secondary, size: Float = 12, strong: Bool = false, x: CGFloat? = nil, width: CGFloat? = nil) {
            let label = Label(strong ? bold : renderer, text, size: size, role: role)
            label.clipsToBounds = true
            place(label, CGRect(x: x ?? left, y: y + top, width: width ?? inner, height: CGFloat(size) + 8))
        }
        card(CGRect(x: x, y: y, width: w, height: h), palette.border, 12)
        card(CGRect(x: x + 1, y: y + 1, width: w - 2, height: h - 2), palette.islandAlt, 11)
        caption(L("Log time on #\(taskID)"), 20, .primary, size: 16, strong: true)
        caption(subject, 46)
        var cx = left
        for entry in days {
            let name = entry.day == OPFocusTime.day(Date()) ? L("Today") : opDisplayDates(entry.day)
            let title = entry.seconds > 0 ? "\(name) · \(OPFocusTime.text(entry.seconds))" : name
            let width = ceil(renderer.measure(title).width) * 12 / max(1, renderer.pointSize) + 26
            guard cx + width <= left + inner else { break }
            place(OPChip(renderer, title: title, active: entry.day == day) { [weak self] in
                guard let self, !self.sending else { return }
                self.day = entry.day
                if entry.seconds > 0 { self.hours.text = OPFocusTime.text(entry.seconds) }
                self.rebuild()
            }, CGRect(x: cx, y: y + 76, width: width, height: 26))
            cx += width + 6
        }
        let tracked = days.contains { $0.seconds > 0 }
        caption(tracked ? L("Measured while you worked on the task's branch. Pauses over 5 minutes are left out.")
                        : L("Time is measured by itself while the task's branch is checked out."), 108, .muted, size: 11)
        let half = (inner - 12) / 2
        caption(L("Time"), 134, width: half)
        caption(L("Activity"), 134, x: left + half + 12, width: half)
        hours.isEnabled = !sending
        note.isEnabled = !sending
        place(hours, CGRect(x: left, y: y + 156, width: half, height: 30))
        let choices = form?.activities ?? []
        let select = OPSelectButton(renderer, title: form == nil ? L("Loading…") : activity?.name ?? "—", enabled: !choices.isEmpty && !sending)
        select.onPress = { [weak self] sender in
            self?.onMenu(sender, choices.map { choice in
                .action(title: choice.name, shortcut: choice.id == self?.activity?.id ? "✓" : "") { [weak self] in
                    self?.activity = choice
                    self?.rebuild()
                }
            })
        }
        place(select, CGRect(x: left + half + 12, y: y + 156, width: half, height: 30))
        caption(L("Comment"), 198)
        place(note, CGRect(x: left, y: y + 220, width: inner, height: 30))
        place(status, CGRect(x: left, y: y + 256, width: inner, height: 20))
        let log = PrimaryButton(renderer, title: sending ? L("Logging…") : L("Log time"), style: .primary) { [weak self] in self?.submit() }
        log.isEnabled = !sending && form != nil
        place(log, CGRect(x: left + inner - 124, y: y + h - 48, width: 124, height: 30))
        place(PrimaryButton(renderer, title: L("Cancel"), style: .secondary) { [weak self] in self?.onClose() },
              CGRect(x: left + inner - 230, y: y + h - 48, width: 96, height: 30))
        if days.contains(where: { $0.day == day && $0.seconds > 0 }) {
            place(PrimaryButton(renderer, title: L("Forget this day"), style: .secondary) { [weak self] in
                if let self, !self.sending { self.onForget(self.day) }
            }, CGRect(x: left, y: y + h - 48, width: 124, height: 30))
        }
    }
}
