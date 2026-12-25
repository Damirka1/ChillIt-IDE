import AlloyApp
import ChillItCore
import Foundation

enum OpenProjectConnection {
    static var saved: OPProfile? {
        let defaults = UserDefaults.standard
        // No issuer means OpenProject's own sign-in.
        let issuer = defaults.string(forKey: "op.issuer")
        guard let server = defaults.string(forKey: "op.server"),
              let client = defaults.string(forKey: "op.client") else { return nil }
        return try? OPProfile(issuer: issuer, server: server, client: client)
    }

    static func persist(_ profile: OPProfile?) {
        Preferences.set(profile?.issuer?.absoluteString, forKey: "op.issuer")
        Preferences.set(profile?.server.absoluteString, forKey: "op.server")
        Preferences.set(profile?.client, forKey: "op.client")
    }

    static var favoriteProjects: Set<Int> {
        let raw = UserDefaults.standard.string(forKey: "op.favorites") ?? ""
        return Set(raw.split(separator: ",").compactMap { Int($0) })
    }

    static func saveFavorites(_ ids: Set<Int>) {
        let encoded = ids.sorted().map(String.init).joined(separator: ",")
        Preferences.set(encoded, forKey: "op.favorites")
    }
}

enum OPEvent: Sendable {
    case verify(String?, URL)
    case connected(String, Int?, [OPChoice], OPFilterCatalog)
    case notStored
    case page(OPPage)
    case editor(OPDraft)
    case extras(Int, OPTaskExtras)
    case commentAdded(OPActivity)
    case conflict(OPConflict)
    case validationFailed([String: String])
    case saved(Int)
    /// A card or a bar was dropped and the server took the change: the task as it is now.
    case planSaved(OPTask)
    /// The statuses the workflow allows for a task, asked for from its menu.
    case statuses(OPDraft)
    case imageLoaded(String, Data?)
    case failed(OPError)
}

private final class OPInbox: @unchecked Sendable {
    private let lock = NSLock()
    private var events: [OPEvent] = []
    func put(_ event: OPEvent) { lock.withLock { events.append(event) } }
    func take() -> [OPEvent] { lock.withLock { defer { events.removeAll() }; return events } }
}

final class OpenProjectOverlay: Widget {
    /// Inner corner radius of the editor island the panel sits in.
    static let islandRadius: Float = 7
    var close: () -> Void = {}
    var open: (URL) -> Void = { _ in }
    var onCopy: (String) -> Void = { _ in }
    var consent: (OpenProjectAgent?) -> Void = { _ in }
    var onDiscussWithAI: (OPTask) -> Void = { _ in }
    var onShowMenu: (_ anchor: CGPoint, _ anchorTop: CGFloat, _ width: CGFloat, _ items: [DropdownMenuOverlay.Item]) -> Void = { _, _, _, _ in }
    var resetFocus: () -> Void = {}
    var wake: @Sendable () -> Void = {}
    var imageStore: UIImageStore?
    private var imageTextures: [String: any GfxTexture] = [:]
    private var fetchingImages = Set<String>()
    private var imageInbox = OPInbox()
    private var failedImages = Set<String>()
    private var imageSession = UUID()

    let renderer: TextRenderer
    let boldRenderer: TextRenderer
    private let monoRenderer: TextRenderer
    private let surface = RectangleWidget()
    private let headerDivider = RectangleWidget()
    private let status: Label
    private let issuer: TextField
    private let server: TextField
    private let clientID: TextField
    private let projectFilter: TextField
    private let search: TextField
    private let subject: TextField
    private let details: TextField
    private let due: TextField

    var client: OpenProjectClient?
    var agent: OpenProjectAgent?
    var projects: [OPChoice] = []
    private var filterCatalog = OPFilterCatalog()
    private var selectedType: OPChoice?
    private var selectedStatus: OPChoice?
    private var selectedPriority: OPChoice?
    private var selectedProjectIDs = Set<Int>()
    private var favoriteProjects = OpenProjectConnection.favoriteProjects
    private var expandedProjects = Set<Int>()
    var taskExtras = OPTaskExtras()
    private var loadingExtras = false
    private var rightTab: OPTaskRightTab = .activity
    private let extrasInbox = OPInbox()

    var onAccountChange: (String) -> Void = { _ in }
    private(set) var account = "" { didSet { onAccountChange(account) } }
    var serverName: String { client?.profile.server.host ?? "" }
    private(set) var profileURL: URL?
    var canShowMine: Bool { !busy && draft == nil && conflict == nil && !account.isEmpty }
    var aiProject: String? { agent?.active == true ? agent?.project.name : nil }
    var hasPendingAIDraft: Bool { agent?.draft != nil || agent?.breakdown != nil }

    private var primaryProject: OPChoice? {
        guard selectedProjectIDs.count == 1, let id = selectedProjectIDs.first else { return nil }
        return projects.first { $0.id == id }
    }

    func showMine() {
        guard canShowMine else { return }
        selectedProjectIDs.removeAll()
        state = "mine"
        search.text = ""
        saved = nil
        reload(1)
    }

    func reviewAIDraft() {
        if let plan = agent?.breakdown {
            asking = false
            if breakdownView?.plan.id != plan.id { reviewBreakdown(plan) }
            return
        }
        guard let proposal = agent?.draft else { return }
        conflict = nil
        asking = false
        reviewing = true
        previewingMarkdown = false
        edit(proposal)
    }

    // Work on a task: see OpenProjectWork.swift.
    /// The open Git repository's root.
    var repository: () -> URL? = { nil }
    var onStartWork: (OPWorkPlan) -> Void = { _ in }
    /// The user gives the task to the agent.
    var onAssign: (OPWorkPlan) -> Void = { _ in }
    /// The chat where the agent works on a task; nil when there is none.
    var agentChat: (Int) -> UUID? = { _ in nil }
    var onShowChat: (UUID) -> Void = { _ in }
    var onNotice: (_ title: String, _ message: String, _ isError: Bool) -> Void = { _, _, _ in }
    /// The task of the checked-out branch.
    var branchTask: Int?
    let workInbox = OPWorkInbox()
    var taskCommits: [GitCommit] = []
    var focus = OpenProjectOverlay.savedFocus()
    var focusSavedAt = Date.distantPast
    var timeCard: OPTimeCard?
    var onBreakDown: (OPTask) -> Void = { _ in }
    var breakdownView: OPBreakdownView?
    var standupView: OPStandupView?
    /// The AI chosen for chats; nil when AI is off.
    var aiProfile: () -> AIModelProfile? = { nil }
    /// The task whose breakdown waits for the AI consent.
    var askingFor: OPTask?
    var workCalendar = OPWorkCalendar() { didSet { gantt.calendar = workCalendar } }

    /// The timeline of one project, without other filters.
    func showOnTimeline(_ project: OPChoice) {
        planningStore.invalidate()
        draft = nil
        standupView = nil
        state = "all"
        search.text = ""
        selectedType = nil
        selectedStatus = nil
        selectedPriority = nil
        selectedProjectIDs = [project.id]
        pageStale = true
        workspaceView = .gantt
        refreshPlanning()
        render()
    }

    /// Right click on a task in the table, the board or the timeline.
    func presentTaskMenu(_ id: Int, at point: CGPoint) {
        let task = planningStore.timeline[id] ?? planningStore.unscheduled.first { $0.id == id }
            ?? planningStore.lanes.values.lazy.compactMap { $0.tasks.first { $0.id == id } }.first
            ?? page?.items.first { $0.id == id }
        guard let task, let server = client?.profile.server else { return }
        let items: [DropdownMenuOverlay.Item] = [
            .action(icon: .file, title: L("Open #\(id)")) { [weak self] in self?.planningSelection = id; self?.openTask(id) },
            .action(title: L("Change status…"), enabled: !busy) { [weak self] in self?.askStatuses(of: id, at: point) },
            .separator,
            .action(icon: .play, title: L("Start work…")) { [weak self] in self?.prepareWork(on: id) },
            agentChat(id).map { chat in .action(icon: .code, title: L("Show the agent's chat")) { [weak self] in self?.onShowChat(chat) } }
                ?? .action(icon: .code, title: L("Give to the agent…")) { [weak self] in self?.prepareWork(on: id, forAgent: true) },
            .action(icon: .check, title: L("Log time…")) { [weak self] in self?.presentTimeCard(task) },
            .action(icon: .code, title: L("Break down with AI…")) { [weak self] in self?.breakDown(task) },
            .separator,
            .action(title: L("Copy number and title")) { [weak self] in self?.onCopy("#\(id) \(task.subject)") },
            .action(title: L("Copy Link")) { [weak self] in self?.onCopy(server.appendingPathComponent("work_packages/\(id)").absoluteString) },
            .action(title: L("Open in browser ↗")) { [weak self] in self?.open(server.appendingPathComponent("work_packages/\(id)")) }
        ]
        onShowMenu(point, point.y, 240, items)
    }

    /// The workflow decides which statuses to offer, so the menu opens once the server has answered.
    private func askStatuses(of id: Int, at point: CGPoint) {
        guard let api = client, !busy else { return }
        statusMenuPoint = point
        run { _ in .statuses(try await api.prepare(OPDraft(try await api.task(id)))) }
    }

    private func presentStatusMenu(_ draft: OPDraft) {
        let current = draft.original.links["status"]?.id
        let choices = draft.writable.contains("status") ? draft.choices["status"] ?? [] : []
        guard choices.contains(where: { $0.id != current }) else {
            status.string = Localization.text(OPError.transition.rawValue)
            return
        }
        onShowMenu(statusMenuPoint, statusMenuPoint.y, 240, choices.map { choice in
            .action(dot: OPVisualStyle.statusBadge(for: choice.name, theme: theme).dot, title: choice.name,
                    shortcut: choice.id == current ? "✓" : "", enabled: choice.id != current) { [weak self] in
                self?.change(draft, to: choice)
            }
        })
    }

    private func change(_ draft: OPDraft, to choice: OPChoice) {
        guard let api = client, !busy else { return }
        var draft = draft
        draft.task.links["status"] = choice
        let changed = draft
        saving = true
        run { _ in try await Self.savePlan(changed, api) }
    }

    /// Loads the open task again after a change made outside the editor.
    func reopen(_ id: Int) {
        guard draft?.original.id == id, !busy else { return }
        openTask(id)
    }
    func reloadList() { reload(offset) }

    private var usesKeycloak = false
    private var deviceCode = ""
    private var deviceURL: URL?
    private var copiedCode = false
    private var page: OPPage?
    private var lastUpdatedAt: Date?
    private var selectedRowIndex: Int?
    private(set) weak var taskTable: OPTaskTable?
    /// Where the table was scrolled to; kept while the same page is drawn again.
    private var tableOffset = CGPoint.zero
    private var statusMenuPoint = CGPoint.zero
    private var offset = 1
    private var state = "all"
    private var sort = "updatedAt"
    private var workspaceView = OPWorkspaceView(rawValue: UserDefaults.standard.string(forKey: "op.view") ?? "") ?? .table
    let planningStore = OPPlanningStore()
    lazy var board = makeBoard()
    private lazy var gantt = makeGantt()
    /// A board move or timeline change being saved, or completed in the editor when the server asks for more.
    private enum PendingPlan { case move(Int), reschedule(Int) }
    private var pendingPlan: PendingPlan?
    private var pageStale = false
    private var planningSelection: Int?
    private var timelineDeadline: Date?
    private var allowedStatuses: [Int: Set<Int>] = [:]
    private let allowedInbox = OPAllowedInbox()
    private var groupByProject = false
    private(set) var draft: OPDraft? {
        didSet {
            // The editor closed without a save: an unconfirmed move slides back.
            if draft == nil, oldValue != nil { settlePlan(accepted: false) }
        }
    }
    private var conflict: OPConflict?
    private var conflictUseLocal = Set<String>()
    private var inspectorOffset = CGPoint.zero
    private var inspectorSplitFraction: CGFloat?
    private var previewingMarkdown = false
    var reviewing = false
    private var comparing = false
    var asking = false
    private var saved: Int?
    var busy = false
    /// The stored sign-in: being continued, or kept for another try because the server was out of reach.
    private enum Restore { case idle, running, failed }
    private var restore = Restore.idle
    private let tokens = SystemSecretStore.openProject
    private var fetchingPage = false
    private var searchDeadline: Date?
    private weak var calendarPopup: DatePickerPopup?
    private var frozen = false
    private var saving = false
    private var job: Task<Void, Never>?
    private var inbox = OPInbox()
    private var lastSize = CGSize.zero
    private var content = Widget()

    init(_ renderer: TextRenderer) {
        self.renderer = renderer
        self.boldRenderer = FontRegistry.shared.renderer(for: .custom("semibold")) ?? renderer
        self.monoRenderer = FontRegistry.shared.renderer(for: .mono) ?? renderer
        issuer = TextField(textRenderer: renderer, placeholder: "https://sso.example.org/realms/company")
        server = TextField(textRenderer: renderer, placeholder: "https://projects.example.org")
        clientID = TextField(textRenderer: renderer, placeholder: L("Client ID from your administrator"))
        projectFilter = TextField(textRenderer: renderer, placeholder: L("Filter projects…"))
        subject = TextField(textRenderer: renderer, placeholder: L("Task subject"))
        details = TextField(textRenderer: renderer, placeholder: L("Add a description in Markdown…"))
        details.isMultiline = true
        due = DateTextField(textRenderer: renderer, placeholder: "YYYY.MM.DD")
        search = TextField(textRenderer: renderer, placeholder: L("Search by subject or #ID…"))
        status = Label(renderer, "", size: 12, role: .accent)
        super.init()
        fillConnection(OpenProjectConnection.saved)
        subject.onChange = { [weak self] text in
            guard let self, !self.comparing else { return }
            self.draft?.task.subject = text
        }
        search.onChange = { [weak self] _ in
            guard let self else { return }
            self.saved = nil
            self.searchDeadline = Date().addingTimeInterval(0.25)
            let wake = self.wake
            DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(265)) { wake() }
        }
        search.onSubmit = { [weak self] _ in self?.saved = nil; self?.reload(1) }
        projectFilter.onChange = { [weak self] _ in self?.render() }
        for item in [surface, headerDivider] {
            item.isHitTestVisible = false
            addChild(item)
        }
        addChild(content)
        #if DEBUG
        if UserDefaults.standard.string(forKey: "capture.path") != nil,
           let profile = try? OPProfile(issuer: "https://login.example/realms/demo", server: "https://projects.example", client: "example") {
            if UserDefaults.standard.bool(forKey: "previewTask"), let fixture = try? OPDraft.sampleForCapture(creating: UserDefaults.standard.bool(forKey: "previewNew")) {
                account = "Tester"
                client = OpenProjectClient(profile)
                taskExtras = OPDraft.sampleExtrasForCapture()
                previewExtras = true
                var sample = fixture
                if UserDefaults.standard.bool(forKey: "previewAttachment") {
                    sample.task.details = L("Attachment preview")
                }
                edit(sample)
            } else if UserDefaults.standard.bool(forKey: "previewList") {
                groupByProject = UserDefaults.standard.bool(forKey: "previewGrouped")
                showSample(profile, view: OPWorkspaceView(rawValue: UserDefaults.standard.string(forKey: "previewView") ?? "") ?? .table)
                previewDrag = previewPlanning ? UserDefaults.standard.string(forKey: "previewDrag") : nil
            } else if UserDefaults.standard.bool(forKey: "previewConflict"), let sample = try? OPDraft.sampleListForCapture() {
                account = "Tester"
                client = OpenProjectClient(profile)
                projects = sample.projects
                conflict = sample.conflict
                conflictUseLocal = Set(sample.conflict.fields.filter { !$0.isTrueConflict }.map(\.key))
            }
        }
        #endif
    }

    func run(_ action: @escaping @Sendable (@Sendable (OPEvent) -> Void) async throws -> OPEvent) {
        guard !busy else { return }
        busy = true
        status.role = .accent
        status.string = saving ? L("Validating and saving…") : L("Loading…")
        let box = OPInbox()
        inbox = box
        let wake = self.wake
        job = Task.detached {
            let post: @Sendable (OPEvent) -> Void = { box.put($0); wake() }
            do { post(try await action(post)) }
            catch { post(.failed(error as? OPError ?? .network)) }
        }
        render()
    }

    func tick() {
        if let deadline = searchDeadline, deadline <= Date(), (!busy || fetchingPage) {
            searchDeadline = nil
            if draft == nil && !account.isEmpty { reload(1) }
        }
        tickPlanning()
        tickWork()
        #if DEBUG
        if previewSubjectEdit, let handler = resolvedInputHandler, let root = handler.rootWidget,
           subject.parent != nil, subject.absoluteFrame.width > 0 {
            previewSubjectEdit = false
            let point = CGPoint(x: subject.absoluteFrame.maxX - 12, y: subject.absoluteFrame.midY)
            handler.handleTouchesBegan(at: point, viewportSize: root.bounds.size)
            handler.handleTouchesEnded(at: point)
            for char in " (edited)" { handler.handleCharacter(char) }
        }
        #endif
        var needsImageRefresh = false
        for event in imageInbox.take() {
            if case let .imageLoaded(path, data) = event {
                fetchingImages.remove(path)
                if let data, let tex = imageStore?.image(data: data, key: "op-img:" + imageSession.uuidString + path) {
                    imageTextures[path] = tex
                } else {
                    failedImages.insert(path)
                }
                needsImageRefresh = true
            }
        }
        if needsImageRefresh { render() }
        var needsExtrasRefresh = false
        for event in extrasInbox.take() {
            switch event {
            case let .extras(id, data):
                if draft?.original.id == id {
                    taskExtras = data
                    loadingExtras = false
                    needsExtrasRefresh = true
                }
            case let .commentAdded(act):
                taskExtras.activities.append(act)
                status.string = L("Comment added.")
                needsExtrasRefresh = true
            case let .failed(err):
                status.string = Localization.text(err.rawValue)
                needsExtrasRefresh = true
            default: break
            }
        }
        if needsExtrasRefresh { render() }
        for event in inbox.take() {
            if case let .verify(code, url) = event {
                deviceCode = code ?? ""
                deviceURL = url
                copiedCode = false
                status.string = code == nil ? L("Waiting for OpenProject…") : L("Waiting for Keycloak…")
                render()
                open(url)
                continue
            }
            busy = false
            fetchingPage = false
            saving = false
            status.string = ""
            switch event {
            case let .connected(name, id, list, catalog):
                profileURL = id.flatMap { client?.profile.server.appendingPathComponent("users/\($0)") }
                restore = .idle
                account = name
                projects = list
                filterCatalog = catalog
                expandedProjects = Set(list.compactMap(\.parentID))
                deviceCode = ""
        deviceURL = nil
        copiedCode = false
                if let client {
                    if let old = OpenProjectConnection.saved, old.account != client.profile.account { tokens.delete(old.account) }
                    OpenProjectConnection.persist(client.profile)
                }
                reload(1)
            case .notStored:
                disconnect(forget: false)
            case .page(let value):
                pageStale = false
                page = value
                lastUpdatedAt = Date()
                if let sel = selectedRowIndex, sel >= value.items.count { selectedRowIndex = value.items.isEmpty ? nil : value.items.count - 1 }
            case .editor(let value):
                conflict = nil
                edit(value)
            case .conflict(let value):
                conflict = value
                conflictUseLocal = Set(value.fields.filter { !$0.isTrueConflict }.map(\.key))
                status.string = L("Conflict detected — choose which changes to keep.")
            case .validationFailed(let errors):
                draft?.validationErrors = errors
                let summary = errors.sorted(by: { $0.key < $1.key }).map { "\($0.key): \($0.value)" }.joined(separator: "  ·  ")
                status.string = summary.isEmpty ? Localization.text(OPError.invalid.rawValue) : summary
            case .saved(let id):
                if reviewing { agent?.discard() }
                settlePlan(accepted: true)
                planningStore.invalidate()
                allowedStatuses.removeAll()
                draft = nil
                conflict = nil
                reviewing = false
                previewingMarkdown = false
                saved = id
                reload(1)
            case .planSaved(let task):
                allowedStatuses.removeAll()
                if let old = page {
                    page = OPPage(items: old.items.map { $0.id == task.id ? task : $0 }, total: old.total, size: old.size)
                }
                pageStale = workspaceView != .table
                // Only the dropped card changes; a reload would blank the whole board.
                let moved = pendingPlan
                planningStore.replace(task)
                settlePlan(accepted: true)
                if case .reschedule = moved { planningStore.refreshTimeline(visible: gantt.visibleDays) }
            case .statuses(let draft):
                presentStatusMenu(draft)
            case .failed(let error):
                let wasDropped = draft == nil && pendingPlan != nil
                if draft == nil { settlePlan(accepted: false) }
                if wasDropped, error == .uncertain || error == .conflict {
                    // What the board shows may be wrong now.
                    planningStore.invalidate()
                    refreshPlanning()
                }
                if account.isEmpty {
                    // Only a refused token ends a stored sign-in; without a connection it waits for another try.
                    let retry = restore == .running && error != .login
                    disconnect(forget: !retry)
                    if retry { restore = .failed }
                    status.role = .danger
                }
                if error == .uncertain, !wasDropped {
                    frozen = true
                    if reviewing { agent?.discard() }
                }
                status.string = Localization.text(error.rawValue)
            case .verify, .imageLoaded, .extras, .commentAdded: break
            }
            render()
        }
    }

    func revokeAI() {
        agent?.revoke()
        agent = nil
        consent(nil)
    }

    func refreshView() {
        if !busy && draft == nil && conflict == nil { status.string = "" }
        render()
    }

    func handleKey(_ event: KeyEvent) -> Bool {
        guard event.phase == .down else { return false }
        if let calendarPopup {
            calendarPopup.removeFromParent()
            if event.key == .escape { return true }
            if resolvedInputHandler?.focusedWidget is DateTextField { return false }
        }
        if event.key != .escape, let focused = resolvedInputHandler?.focusedWidget,
           focused === search || focused === projectFilter { return false }
        if event.key == .escape {
            if draft == nil && conflict == nil && timeCard == nil && breakdownView == nil && standupView == nil && !asking && workspaceView != .table && cancelPlanningDrag() { return true }
            escape()
            return true
        }
        if event.key == .return && event.modifiers.contains(.primary) {
            if draft != nil && !reviewing && !comparing && conflict == nil && !busy && !frozen {
                save()
                return true
            }
        }
        if !account.isEmpty && draft == nil && conflict == nil && timeCard == nil && breakdownView == nil && standupView == nil
            && !asking && !busy && workspaceView == .table,
           let items = page?.items, !items.isEmpty {
            if event.key == .down {
                selectRow(min(items.count - 1, (selectedRowIndex ?? -1) + 1), reveal: true)
                return true
            }
            if event.key == .up {
                selectRow(max(0, (selectedRowIndex ?? 1) - 1), reveal: true)
                return true
            }
            if event.key == .return, event.modifiers.isEmpty, let idx = selectedRowIndex, items.indices.contains(idx) {
                openTask(items[idx].id)
                return true
            }
        }
        return false
    }

    private func selectRow(_ index: Int, reveal: Bool = false) {
        selectedRowIndex = index
        taskTable?.select(index, reveal: reveal)
    }

    func escape() {
        guard !saving else { return }
        if timeCard != nil {
            timeCard = nil
            render()
        } else if asking {
            asking = false
            askingFor = nil
            render()
        } else if breakdownView != nil {
            breakdownView?.onBack()
        } else if standupView != nil, draft == nil, conflict == nil {
            closeStandup()
        } else if comparing {
            comparing = false
            if let draft { edit(draft) }
        } else if conflict != nil {
            conflict = nil
            render()
        } else if asking {
            asking = false
            render()
        } else if draft != nil {
            if reviewing { agent?.discard() }
            reviewing = false
            previewingMarkdown = false
            draft = nil
            status.string = ""
            render()
        } else if !search.text.isEmpty {
            search.text = ""
            reload(1)
        } else if account.isEmpty {
            disconnect()
            close()
        }
    }

    /// `forget` signs out: the token is revoked and deleted. Otherwise the next launch can still use it.
    func disconnect(forget: Bool = true) {
        fetchingPage = false
        searchDeadline = nil
        planningStore.invalidate()
        planningStore.fetch = nil
        planningStore.relations = nil
        allowedStatuses.removeAll()
        settlePlan(accepted: false)
        job?.cancel()
        inbox = OPInbox()
        restore = .idle
        if forget {
            // Deleted here too, so that quitting right after signing out leaves nothing behind.
            if let profile = client?.profile ?? OpenProjectConnection.saved { tokens.delete(profile.account) }
            if let client { Task.detached { await client.disconnect() } }
        }
        revokeAI()
        client = nil
        account = ""
        profileURL = nil
        deviceCode = ""
        deviceURL = nil
        copiedCode = false
        projects = []
        filterCatalog = OPFilterCatalog()
        selectedType = nil
        selectedStatus = nil
        selectedPriority = nil
        taskExtras = OPTaskExtras()
        loadingExtras = false
        rightTab = .activity
        selectedProjectIDs = []
        expandedProjects = []
        state = "all"
        sort = "updatedAt"
        groupByProject = false
        offset = 1
        page = nil
        lastUpdatedAt = nil
        selectedRowIndex = nil
        saved = nil
        timeCard = nil
        breakdownView = nil
        standupView?.stopWriting()
        standupView = nil
        askingFor = nil
        draft = nil
        conflict = nil
        conflictUseLocal = []
        asking = false
        reviewing = false
        comparing = false
        previewingMarkdown = false
        imageInbox = OPInbox()
        imageSession = UUID()
        failedImages.removeAll()
        imageTextures.removeAll()
        fetchingImages.removeAll()
        subject.text = ""
        details.text = ""
        due.text = ""
        search.text = ""
        projectFilter.text = ""
        busy = false
        status.string = ""
        render()
    }

    private func fillConnection(_ profile: OPProfile?) {
        usesKeycloak = profile?.issuer != nil
        issuer.text = profile?.issuer?.absoluteString ?? ""
        server.text = profile?.server.absoluteString ?? ""
        clientID.text = profile?.client ?? ""
    }

    func configure(_ profile: OPProfile?) {
        if let old = client?.profile ?? OpenProjectConnection.saved, old.account == profile?.account { return }
        disconnect()
        fillConnection(profile)
        OpenProjectConnection.persist(profile)
    }

    /// Continues the sign-in stored by the previous launch.
    func restoreSession() {
        guard account.isEmpty, !busy, !Preferences.isReadOnly, let profile = OpenProjectConnection.saved else { return }
        let api = OpenProjectClient(profile, store: tokens)
        client = api
        restore = .running
        run { _ in
            guard let name = try await api.resume() else { return .notStored }
            return try await Self.connected(api, name)
        }
    }

    private nonisolated static func connected(_ api: OpenProjectClient, _ name: String) async throws -> OPEvent {
        async let projs = api.projects()
        async let catalog = api.filterCatalog()
        return .connected(name, await api.currentUserID, try await projs, await catalog)
    }

    private func connect() {
        do {
            let profile = try OPProfile(issuer: usesKeycloak ? issuer.text : nil, server: server.text,
                                        client: clientID.text.trimmingCharacters(in: .whitespacesAndNewlines))
            let api = OpenProjectClient(profile, store: tokens)
            client = api
            run { post in try await Self.connected(api, try await api.login { post(.verify($0, $1)) }) }
        } catch { status.role = .danger; status.string = Localization.text(OPError.address.rawValue); render() }
    }

    private func reload(_ number: Int) {
        if workspaceView != .table {
            // The board and the timeline load their own data; the table page waits until shown.
            pageStale = true
            searchDeadline = nil
            if number == 1 { offset = 1 }
            refreshPlanning()
            render()
            return
        }
        if fetchingPage { job?.cancel(); busy = false }
        guard let client, !busy else { return }
        fetchingPage = true
        searchDeadline = nil
        selectedRowIndex = nil
        tableOffset = .zero
        offset = number
        let query = search.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let projectIDs = Array(selectedProjectIDs).sorted()
        let filter = state, order = sort, grouped = groupByProject
        let tID = selectedType?.id, sID = selectedStatus?.id, pID = selectedPriority?.id
        run { _ in
            .page(try await client.tasks(projects: projectIDs, text: query, state: filter, page: number, sort: order,
                                         groupByProject: grouped, typeID: tID, statusID: sID, priorityID: pID))
        }
    }

    private func proposeMove(_ taskID: Int, to statusID: Int) {
        // One change at a time, also after switching between the board and the timeline.
        guard pendingPlan == nil else { board.revertPending(); return }
        pendingPlan = .move(taskID)
        guard let api = client, !busy else { settlePlan(accepted: false); return }
        planningSelection = taskID
        saving = true
        run { _ in
            // The current form decides: the workflow may have changed since the drag started.
            let task = try await api.task(taskID)
            var draft = try await api.prepare(OPDraft(task))
            guard draft.writable.contains("status"),
                  let next = draft.choices["status"]?.first(where: { $0.id == statusID }) else {
                throw OPError.transition
            }
            draft.task.links["status"] = next
            return try await Self.savePlan(draft, api)
        }
    }

    /// Saves a dropped card or bar without the editor. It opens only when the server needs more
    /// from the user, such as a field this status requires.
    private nonisolated static func savePlan(_ draft: OPDraft, _ api: OpenProjectClient) async throws -> OPEvent {
        let checked = try await api.prepare(draft)
        guard checked.validationErrors.isEmpty else { return .editor(checked) }
        let id = try await api.submit(checked)
        guard let task = try? await api.task(id) else { return .saved(id) }
        return .planSaved(task)
    }

    private func proposeReschedule(_ taskID: Int, start: Int?, due: Int?) {
        guard pendingPlan == nil else { gantt.revertPending(); return }
        pendingPlan = .reschedule(taskID)
        guard let api = client, !busy else { settlePlan(accepted: false); return }
        planningSelection = taskID
        saving = true
        let startText = start.map(OPDay.iso) ?? "", dueText = due.map(OPDay.iso) ?? ""
        run { _ in
            let task = try await api.task(taskID)
            var draft = try await api.prepare(OPDraft(task))
            do { try draft.reschedule(start: startText, due: dueText) } catch { throw OPError.schedule }
            return try await Self.savePlan(draft, api)
        }
    }

    func openTask(_ id: Int) {
        guard let api = client, !busy else { return }
        run { _ in
            let task = try await api.task(id)
            return .editor((try? await api.prepare(OPDraft(task))) ?? OPDraft(task))
        }
    }

    /// Other tasks that move with the draft's dates, as far as the timeline has loaded them.
    private func scheduleEffects(of value: OPDraft) -> [OPShift] {
        let old = OPSchedule(value.original)
        guard planningStore.timeline[value.original.id] != nil else { return [] }
        let milestone = value.original.isMilestone
        let due = OPDay.parse(milestone ? value.text("date") : value.task.due)
        let start = milestone ? due : OPDay.parse(value.text("startDate"))
        guard start != old.start || due != old.due else { return [] }
        return OPScheduleShift.effects(of: value.original.id, start: start, due: due, tasks: Array(planningStore.timeline.values),
                                       dependencies: planningStore.dependencies, calendar: workCalendar)
    }

    private func startNewTask(in project: OPChoice) {
        guard let api = client, !busy else { return }
        previewingMarkdown = false
        run { _ in .editor(try await api.prepare(OPDraft(OPTask(project: project)))) }
    }

    private func edit(_ value: OPDraft) {
        let isOpening = (draft?.original.id != value.original.id)
        if isOpening {
            inspectorOffset = .zero
            previewingMarkdown = (value.original.id > 0)
            rightTab = .activity
            failedImages.removeAll()
            timeCard = nil
            taskCommits = []
            if value.original.id > 0 {
                loadCommits(for: value.original.id)
                loadExtras(for: value.original)
            } else if value.original.id == 0 {
                taskExtras = OPTaskExtras()
                loadingExtras = false
            }
        }
        draft = value
        subject.text = value.task.subject
        details.text = value.task.details
        due.text = opDisplayDates(value.task.due)
        frozen = false
        render()
    }

    private func loadExtras(for task: OPTask) {
        #if DEBUG
        if previewExtras { return }
        #endif
        guard let api = client, task.id > 0 else { return }
        taskExtras = OPTaskExtras()
        loadingExtras = true
        let box = extrasInbox
        let wake = self.wake
        let id = task.id
        Task.detached {
            let data = await api.taskExtras(id, task: task)
            box.put(.extras(id, data))
            wake()
        }
    }

    private func postComment(_ text: String) {
        guard let api = client, let id = draft?.original.id, id > 0 else { return }
        let box = extrasInbox
        let wake = self.wake
        Task.detached {
            do {
                let item = try await api.addComment(id, text: text)
                box.put(.commentAdded(item))
            } catch {
                box.put(.failed(error as? OPError ?? .network))
            }
            wake()
        }
    }

    private func filterTint(_ title: String, _ name: String) -> SIMD4<Float> {
        switch title {
        case L("Type"): return OPVisualStyle.typeDotColor(for: name, theme: theme)
        case L("Priority"): return OPVisualStyle.priorityColor(for: name, theme: theme)
        default: return OPVisualStyle.statusBadge(for: name, theme: theme).dot
        }
    }

    private func presentListFilterMenu(title: String, choices: [OPChoice], current: OPChoice?, anchor: Widget,
                                       onPick: @escaping (OPChoice?) -> Void) {
        let frame = anchor.absoluteFrame
        var items: [DropdownMenuOverlay.Item] = [
            .action(title: L("Any ") + title.lowercased(), shortcut: current == nil ? "✓" : "") { onPick(nil) }
        ]
        for choice in choices {
            items.append(.action(dot: filterTint(title, choice.name), title: choice.name, shortcut: current?.id == choice.id ? "✓" : "") { onPick(choice) })
        }
        onShowMenu(CGPoint(x: frame.minX, y: frame.maxY + 4), frame.minY - 4, max(190, frame.width + 40), items)
    }

    private func capture() {
        draft?.task.subject = subject.text
        draft?.task.details = details.text
        draft?.task.due = opWireDate(due.text)
    }

    private func save() {
        capture()
        guard let draft, let client, !busy, !frozen else { return }
        if reviewing && agent?.draft == nil { status.string = L("Draft expired. Request a new proposal."); render(); return }
        guard !draft.task.subject.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            status.string = L("Subject is required.")
            render()
            return
        }
        saving = true
        run { _ in
            let validationErrors = try await client.validate(draft)
            if !validationErrors.isEmpty { return .validationFailed(validationErrors) }
            do {
                return .saved(try await client.submit(draft))
            } catch let err as OPError where err == .conflict && draft.original.id > 0 {
                let latest = try await client.task(draft.original.id)
                return .conflict(OPConflict(localDraft: draft, serverTask: latest))
            }
        }
    }

    private func requestRemoteImage(_ path: String) {
        guard let api = client, imageTextures[path] == nil, !failedImages.contains(path),
              !fetchingImages.contains(path) else { return }
        #if DEBUG
        if previewExtras {
            guard path == "/api/v3/attachments/10/content" else { return }
            let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            fetchingImages.insert(path)
            imageInbox.put(.imageLoaded(path, try? Data(contentsOf: root.appendingPathComponent("Assets/preview.png"))))
            wake()
            return
        }
        #endif
        fetchingImages.insert(path)
        let box = imageInbox
        let wake = self.wake
        Task.detached {
            let data = try? await api.fetchImageData(for: path)
            box.put(.imageLoaded(path, data))
            wake()
        }
    }

    private func toggleFavorite(_ id: Int) {
        if favoriteProjects.contains(id) { favoriteProjects.remove(id) }
        else { favoriteProjects.insert(id) }
        OpenProjectConnection.saveFavorites(favoriteProjects)
        render()
    }

    private func toggleExpand(_ id: Int) {
        if expandedProjects.contains(id) { expandedProjects.remove(id) }
        else { expandedProjects.insert(id) }
        render()
    }

    private func breadcrumbTitle() -> String {
        if selectedProjectIDs.isEmpty { return L("All projects") }
        if selectedProjectIDs.count == 1, let p = primaryProject { return p.name }
        return L("\(selectedProjectIDs.count) projects")
    }

    private func presentFieldDropdown(for key: String, value: OPDraft, api: OpenProjectClient, anchorWidget: Widget) {
        capture()
        let frame = anchorWidget.absoluteFrame
        let menuW = max(210, frame.width)
        var items: [DropdownMenuOverlay.Item] = []

        if OPTask.fields.contains(key) {
            var options = value.choices[key] ?? []
            if key == "assignee" { options.insert(OPChoice(0, L("Unassigned")), at: 0) }
            let currentID = value.task.links[key]?.id ?? 0
            for opt in options {
                let mark = opt.id == currentID ? "✓" : ""
                let dot: SIMD4<Float>? = switch key {
                case "type": OPVisualStyle.typeDotColor(for: opt.name, theme: theme)
                case "priority": OPVisualStyle.priorityColor(for: opt.name, theme: theme)
                case "status": OPVisualStyle.statusBadge(for: opt.name, theme: theme).dot
                default: nil
                }
                items.append(.action(dot: dot, avatar: key == "assignee" && opt.id != 0 ? opt.name : nil, title: opt.name, shortcut: mark) { [weak self] in
                    guard let self else { return }
                    self.draft?.task.links[key] = opt.id == 0 ? nil : opt
                    if key == "type", let changed = self.draft {
                        self.run { _ in .editor(try await api.prepare(changed)) }
                    } else {
                        self.render()
                    }
                })
            }
        } else if value.kind(key) == "Boolean" {
            let current = value.text(key)
            for (raw, label) in [("true", L("Yes")), ("false", L("No"))] {
                items.append(.action(title: label, shortcut: current == raw ? "✓" : "") { [weak self] in
                    self?.draft?.changes[key] = raw
                    self?.render()
                })
            }
        } else if let options = value.options(key) {
            let current = value.text(key)
            if !value.required(key) {
                items.append(.action(title: L("None"), shortcut: current.isEmpty ? "✓" : "") { [weak self] in
                    self?.draft?.changes[key] = ""
                    self?.render()
                })
            }
            for opt in options {
                items.append(.action(title: opt.name, shortcut: current == opt.name ? "✓" : "") { [weak self] in
                    self?.draft?.changes[key] = opt.name
                    self?.render()
                })
            }
        }
        guard !items.isEmpty else { return }
        onShowMenu(CGPoint(x: frame.minX, y: frame.maxY + 4), frame.minY - 4, menuW, items)
    }

    private func presentNewTaskProjectMenu(anchorWidget: Widget) {
        let frame = anchorWidget.absoluteFrame
        let sorted = projects.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        let items: [DropdownMenuOverlay.Item] = sorted.prefix(25).map { proj in
            .action(icon: .folder, title: proj.name) { [weak self] in
                self?.startNewTask(in: proj)
            }
        }
        guard !items.isEmpty else { return }
        onShowMenu(CGPoint(x: max(12, frame.maxX - 240), y: frame.maxY + 4), frame.minY - 4, 240, items)
    }

    override func touchBegan(at localPoint: CGPoint) -> Bool { true }

    override func environmentDidChange() {
        super.environmentDidChange()
        render()
    }

    override func layoutSubviews() {
        let palette = ChillPalette.of(theme)
        surface.frame = bounds
        surface.color = palette.island
        // The panel fills the editor island down to its rounded bottom corners.
        surface.cornerRadius = Self.islandRadius
        headerDivider.frame = account.isEmpty ? .zero : CGRect(x: 0, y: 48, width: bounds.width, height: 1)
        headerDivider.color = palette.border
        content.frame = bounds
        if lastSize != bounds.size { lastSize = bounds.size; render() }
        content.layout()
        if let calendarPopup, calendarPopup.needsLayout { calendarPopup.layout() }
        #if DEBUG
        if UserDefaults.standard.string(forKey: "capture.path") != nil,
           UserDefaults.standard.bool(forKey: "previewCalendar"), calendarPopup == nil {
            previewDateField?.onOpenCalendar?()
        }
        #endif
    }

    #if DEBUG
    var previewExtras = false
    var previewPlanning = false
    private var previewDrag: String?
    private var previewStep = 0
    private var previewSettle = 0
    private var previewWaited = 0
    private var previewPath: (CGPoint, CGPoint)?
    var timelineChart: OPGanttChart? { workspaceView == .gantt ? gantt : nil }

    /// One made-up task in the editor.
    func showSampleTask(_ profile: OPProfile, _ sample: OPDraft) {
        account = "Tester"
        client = OpenProjectClient(profile)
        taskExtras = OPDraft.sampleExtrasForCapture()
        previewExtras = true
        edit(sample)
    }

    /// Made-up tasks for screenshots and tests; nothing is sent anywhere.
    func showSample(_ profile: OPProfile, view: OPWorkspaceView) {
        guard let sample = try? OPDraft.sampleListForCapture() else { return }
        account = "Tester"
        client = OpenProjectClient(profile)
        projects = sample.projects
        favoriteProjects = [1, 4]
        expandedProjects = [1, 2]
        workspaceView = view
        if let demo = try? OPDraft.samplePlanningForCapture() {
            let sample = OPPlanningStore.sample(demo.tasks, dependencies: demo.dependencies)
            planningStore.fetch = sample.0
            planningStore.relations = sample.1
            previewPlanning = true
        }
        page = sample.page
        let demoStatuses = [OPChoice(1, "New"), OPChoice(2, "In progress"), OPChoice(3, "In review"), OPChoice(5, "On hold"), OPChoice(4, "Closed")]
        filterCatalog = OPFilterCatalog(statuses: previewPlanning ? demoStatuses : sample.page.items.compactMap { $0.links["status"] }.sorted { $0.id < $1.id },
                                        types: sample.page.items.compactMap { $0.links["type"] },
                                        priorities: sample.page.items.compactMap { $0.links["priority"] })
        lastUpdatedAt = Date()
        selectedRowIndex = 0
        if lastSize.width > 0 {
            refreshPlanning()
            render()
        }
    }

    private var previewSubjectEdit = UserDefaults.standard.string(forKey: "capture.path") != nil &&
        UserDefaults.standard.bool(forKey: "previewSubjectEdit")
    private weak var previewDateField: DateTextField?
    #endif

    func render() {
        setNeedsLayout()
        guard lastSize.width > 0, lastSize.height > 0 else { return }
        let focused = resolvedInputHandler?.focusedWidget
        defer {
            if let field = focused as? TextField, field.parent != nil, field === search || field === projectFilter || (field === subject && draft != nil && field.isEnabled) {
                resolvedInputHandler?.becomeFirstResponder(field)
            }
        }
        if focused !== search && focused !== projectFilter && focused !== subject,
           timeCard == nil || (focused !== timeCard?.hours && focused !== timeCard?.note) { resetFocus() }
        calendarPopup?.removeFromParent()
        content.removeAllChildren()
        let palette = ChillPalette.of(theme)
        let w = lastSize.width, h = lastSize.height
        let container = content

        func place(_ widget: Widget, _ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat = 30) {
            widget.frame = CGRect(x: x, y: y, width: max(0, width), height: max(0, height))
            if widget is TextField {
                let ring = RectangleWidget()
                opFieldBorder(ring, widget.frame, theme)
                container.addChild(ring)
            }
            container.addChild(widget)
            widget.layout()
        }
        @discardableResult
        func block(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat, _ color: SIMD4<Float>, _ radius: Float = 0) -> RectangleWidget {
            let bg = RectangleWidget()
            bg.isHitTestVisible = false
            bg.color = color
            bg.cornerRadius = radius
            place(bg, x, y, width, height)
            return bg
        }
        func caption(_ title: String, _ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ role: Label.Role = .secondary, _ size: Float = 12, bold: Bool = false) {
            let label = Label(bold ? boldRenderer : renderer, title, size: size, role: role)
            label.clipsToBounds = true
            place(label, x, y, width, max(20, CGFloat(size) + 8))
        }
        @discardableResult
        func button(_ title: String, _ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ primary: Bool = false, height: CGFloat = 30,
                    _ action: @escaping (OpenProjectOverlay) -> Void) -> PrimaryButton {
            let control = PrimaryButton(renderer, title: title, style: primary ? .primary : .secondary) { [weak self] in
                if let self { action(self) }
            }
            control.clipsToBounds = true
            place(control, x, y, width, height)
            return control
        }
        func chip(_ title: String, _ x: CGFloat, _ y: CGFloat, _ width: CGFloat, active: Bool, accentDanger: Bool = false,
                  _ action: @escaping (OpenProjectOverlay) -> Void) {
            let pill = OPChip(renderer, title: title, active: active, danger: accentDanger) { [weak self] in
                if let self { action(self) }
            }
            place(pill, x, y, width, 26)
        }

        // MARK: - Sign-in Screen
        if account.isEmpty {
            let cardW = min(540, max(300, w - 40))
            let cardH: CGFloat = restore != .idle ? 150 : busy ? (usesKeycloak ? 310 : 190) : (usesKeycloak ? 416 : 370)
            let cx = ((w - cardW) / 2).rounded()
            let cy = max(24, ((h - cardH) / 2).rounded())
            block(cx, cy, cardW, cardH, palette.border, 12)
            block(cx + 1, cy + 1, cardW - 2, cardH - 2, palette.islandAlt, 11)
            caption(L("Connect OpenProject"), cx + 24, cy + 22, cardW - 48, .primary, 17, bold: true)
            if restore != .idle {
                let failed = restore == .failed
                caption(failed ? L("You are still signed in, but the server could not be reached.") : L("Continuing your previous sign-in…"),
                        cx + 24, cy + 48, cardW - 48, .secondary, 12)
                if failed { button(L("Try again"), cx + 24, cy + 92, 110, true) { $0.restoreSession() } }
                button(failed ? L("Sign in again") : L("Cancel"), cx + (failed ? 144 : 24), cy + 92, 120) { $0.disconnect(forget: false) }
                place(status, cx + 24, cy + cardH + 10, cardW - 48, 22)
                return
            }
            caption(usesKeycloak ? L("Sign in with your corporate Keycloak account via Device Authorization.")
                        : L("Sign in on your OpenProject page. The browser returns you here."), cx + 24, cy + 48, cardW - 48, .secondary, 12)
            if busy && !usesKeycloak {
                caption(L("Allow access for ChillIt IDE in the browser window."), cx + 24, cy + 84, cardW - 48, .primary, 13)
                button(L("Cancel sign-in"), cx + 24, cy + 130, 132) { $0.disconnect() }
                if let url = deviceURL {
                    button(L("Open page again ↗"), cx + 166, cy + 130, 152) { $0.open(url) }
                }
            } else if busy {
                caption(L("Enter only the code shown here on your Keycloak page:"), cx + 24, cy + 92, cardW - 48, .primary, 13)
                let codeText = deviceCode.isEmpty ? "…" : deviceCode
                let codeLabel = Label(monoRenderer, codeText, size: 22, role: .accent)
                let codeW = max(130, ceil(codeLabel.width(of: codeText)) + 28)
                block(cx + 24, cy + 122, codeW, 40, palette.border, 8)
                block(cx + 25, cy + 123, codeW - 2, 38, palette.island, 7)
                placeVerticallyCentered(codeLabel, x: cx + 38, width: codeW - 28, in: 40)
                codeLabel.frame.origin.y += cy + 122
                container.addChild(codeLabel)
                let copyBtn = IconButton(.file, glyph: copiedCode ? "check" : "copy", side: 34, iconSize: 16, accessibility: L("Copy code")) { [weak self] in
                    guard let self, !self.deviceCode.isEmpty else { return }
                    self.onCopy(self.deviceCode)
                    self.copiedCode = true
                    self.render()
                }
                if copiedCode { copyBtn.iconTint = palette.success }
                place(copyBtn, cx + 24 + codeW + 8, cy + 125, 34, 34)
                caption(client?.profile.issuer?.absoluteString ?? "", cx + 24, cy + 176, cardW - 48, .secondary, 11)
                caption(L("Never approve a code someone else sent you."), cx + 24, cy + 200, cardW - 48, .muted, 11)
                button(L("Cancel sign-in"), cx + 24, cy + 242, 132) { $0.disconnect() }
                if let url = deviceURL {
                    button(L("Open Keycloak ↗"), cx + 166, cy + 242, 152) { $0.open(url) }
                }
            } else {
                chip("OpenProject", cx + 24, cy + 80, 110, active: !usesKeycloak) { $0.usesKeycloak = false; $0.render() }
                chip("Keycloak", cx + 142, cy + 80, 96, active: usesKeycloak) { $0.usesKeycloak = true; $0.render() }
                let fields = (usesKeycloak ? [(L("Keycloak issuer"), issuer)] : []) + [(L("OpenProject URL"), server), (L("Public client ID"), clientID)]
                for (i, pair) in fields.enumerated() {
                    let y = cy + 120 + CGFloat(i * 64)
                    caption(pair.0, cx + 24, y, cardW - 48, .secondary, 12)
                    place(pair.1, cx + 24, y + 22, cardW - 48, 32)
                }
                if usesKeycloak {
                    caption(L("Use trusted company addresses only. OpenProject receives your access token."), cx + 24, cy + 318, cardW - 48, .muted, 11)
                    button(L("Sign in with Keycloak"), cx + 24, cy + 352, 190, true, height: 32) { $0.connect() }
                } else {
                    caption(L("Redirect URI to register in OpenProject:"), cx + 24, cy + 252, cardW - 48, .muted, 11)
                    caption(OPProfile.redirectURI, cx + 24, cy + 270, cardW - 90, .secondary, 12)
                    let copy = IconButton(.file, glyph: copiedCode ? "check" : "copy", side: 28, iconSize: 14, accessibility: L("Copy redirect URI")) { [weak self] in
                        guard let self else { return }
                        self.onCopy(OPProfile.redirectURI)
                        self.copiedCode = true
                        self.render()
                    }
                    if copiedCode { copy.iconTint = palette.success }
                    place(copy, cx + cardW - 52, cy + 264, 28, 28)
                    button(L("Sign in with OpenProject"), cx + 24, cy + 310, 200, true, height: 32) { $0.connect() }
                }
            }
            place(status, cx + 24, cy + cardH + 10, cardW - 48, 22)
            return
        }

        // MARK: - Conflict Resolution View
        if let activeConflict = conflict {
            caption(L("Tasks"), 20, 12, 70, .primary, 15, bold: true)
            caption(L("/   #\(activeConflict.serverTask.id)   ·   Conflict"), 74, 14, max(120, w - 240), .warning, 13)
            renderConflict(activeConflict, w: w, h: h, palette: palette)
            return
        }

        if let timeCard {
            caption(L("Tasks   /   #\(timeCard.taskID)"), 20, 14, w - 40, .secondary, 13)
            place(timeCard, 0, 0, w, h)
            return
        }

        // MARK: - AI Consent Prompt
        if asking {
            caption("OpenProject", 20, 12, 120, .primary, 15, bold: true)
            caption(L("/   AI Assistant access"), 132, 14, max(120, w - 200), .secondary, 13)
            let target = askingFor?.project ?? primaryProject ?? projects.first
            let cardW = min(560, w - 48)
            let cx = ((w - cardW) / 2).rounded()
            let cy: CGFloat = 92
            block(cx, cy, cardW, 210, palette.border, 12)
            block(cx + 1, cy + 1, cardW - 2, 208, palette.islandAlt, 11)
            caption(L("Allow AI access to ") + (target?.name ?? "") + L(" for 30 minutes?"), cx + 24, cy + 22, cardW - 48, .primary, 15, bold: true)
            caption(L("Task data, including descriptions, may be sent to your AI provider and stored in chat history."), cx + 24, cy + 56, cardW - 48)
            caption(L("AI can read tasks and draft changes in this window. You review and save them."), cx + 24, cy + 84, cardW - 48, .muted)
            button(L("Cancel"), cx + 24, cy + 144, 100) { $0.asking = false; $0.askingFor = nil; $0.render() }
            button(L("Allow access"), cx + 136, cy + 144, 140, true) { panel in
                guard let client = panel.client, let target else { return }
                panel.revokeAI()
                panel.agent = OpenProjectAgent(client: client, project: target)
                panel.consent(panel.agent)
                panel.asking = false
                let task = panel.askingFor
                panel.askingFor = nil
                panel.refreshView()
                if let task { panel.onBreakDown(task) }
            }
            return
        }

        if let breakdownView {
            place(breakdownView, 0, 0, w, h)
            return
        }

        // MARK: - Task Inspector (Unified Header + Clean Two-Column Layout)
        if let value = draft, let api = client {
            renderInspector(value: value, api: api, w: w, h: h, palette: palette)
            return
        }

        if let standupView {
            place(standupView, 0, 0, w, h)
            return
        }

        guard let api = client else { return }

        // MARK: - Main Workspace Header (Clean — NO Sign out button, it's in the OP profile menu!)
        let tasksW = opFittingWidth(renderer, L("Tasks"), 44, size: 15, padding: 14)
        caption(L("Tasks"), 20, 12, tasksW, .primary, 15, bold: true)
        let stackedViews = w < 580
        let newTaskW = opFittingWidth(renderer, L("New task"), 112, size: 13, padding: 50)
        caption("/   " + breadcrumbTitle(), 20 + tasksW, 14, max(0, w - newTaskW - tasksW - (stackedViews ? 89 : 400)), .secondary, 13)
        var viewX: CGFloat = stackedViews ? 12 : w - 288 - newTaskW
        for view in OPWorkspaceView.allCases {
            let width: CGFloat = view == .kanban ? 80 : 64
            chip(Localization.text(view.rawValue), viewX, stackedViews ? 46 : 11, width, active: workspaceView == view) { panel in
                panel.switchView(to: view)
            }
            viewX += width + 5
        }

        chip(L("Today"), stackedViews ? viewX + 4 : w - 362 - newTaskW, stackedViews ? 46 : 11, 64, active: false) { $0.presentStandup() }

        weak var newTaskBtn: PrimaryButton?
        let newTask = PrimaryButton(renderer, title: L("New task"), style: .primary, icon: "plus") { [weak self] in
            guard let panel = self else { return }
            if let p = panel.primaryProject {
                panel.startNewTask(in: p)
            } else if panel.projects.count == 1, let only = panel.projects.first {
                panel.startNewTask(in: only)
            } else if let anchor = newTaskBtn {
                self?.presentNewTaskProjectMenu(anchorWidget: anchor)
            }
        }
        newTask.clipsToBounds = true
        place(newTask, w - 16 - newTaskW, 9, newTaskW, 30)
        newTaskBtn = newTask
        let reload = button("↻", w - 58 - newTaskW, 9, 34) { panel in
            if panel.workspaceView != .table {
                panel.planningStore.invalidate()
                panel.allowedStatuses.removeAll()
            }
            panel.reload(panel.offset)
        }
        reload.accessibilityLabel = L("Refresh tasks")

        // MARK: - Sidebar Project Tree + Pixel-Aligned Task Table
        let showSidebar = w >= 680
        let sideW: CGFloat = showSidebar ? (w >= 960 ? 220 : 184) : 0
        let bodyTop: CGFloat = stackedViews ? 80 : 49
        let footerH: CGFloat = 42

        if showSidebar {
            // Down to the island's bottom edge, rounding only the bottom-left corner.
            let r = CGFloat(Self.islandRadius)
            block(0, bodyTop, sideW, h - bodyTop - r, palette.islandAlt)
            block(0, h - 2 * r, sideW, 2 * r, palette.islandAlt, Self.islandRadius)
            block(r, h - 2 * r, sideW - r, 2 * r, palette.islandAlt)
            block(sideW, bodyTop, 1, h - bodyTop, palette.border)
            caption(L("PROJECTS"), 14, bodyTop + 10, sideW - 28, .muted, 11, bold: true)
            place(projectFilter, 12, bodyTop + 32, sideW - 24, 28)

            let treeRows = OPProjectTree.build(projects: projects, favorites: favoriteProjects,
                                               expanded: expandedProjects, query: projectFilter.text)
            let treeItemsCount = 1 + treeRows.count
            let treeListH = max(60, h - bodyTop - 122)
            let treeWidget = VirtualListWidget(itemCount: treeItemsCount, rowHeight: 30, rowSpacing: 2) { [weak self] idx in
                guard let self else { return Widget() }
                if idx == 0 {
                    let isAll = self.selectedProjectIDs.isEmpty
                    return OPProjectRow(self.renderer, title: L("All projects"), depth: 0, hasChildren: false,
                                        isExpanded: false, isFavorite: false, showStar: false, selected: isAll,
                                        onSelect: { [weak self] _ in
                                            guard let self, !self.busy else { return }
                                            self.selectedProjectIDs.removeAll()
                                            self.saved = nil
                                            self.reload(1)
                                        },
                                        onToggleExpand: {}, onToggleFavorite: {})
                }
                let row = treeRows[idx - 1]
                let isSelected = self.selectedProjectIDs.contains(row.project.id)
                let label = row.isPinnedSection ? "★ " + row.project.name : row.project.name
                return OPProjectRow(self.renderer, title: label, depth: row.depth, hasChildren: row.hasChildren,
                                    isExpanded: row.isExpanded, isFavorite: row.isFavorite, showStar: !row.isPinnedSection,
                                    selected: isSelected,
                                    onSelect: { [weak self] additive in
                                        guard let self, !self.busy else { return }
                                        if additive {
                                            if self.selectedProjectIDs.contains(row.project.id) { self.selectedProjectIDs.remove(row.project.id) }
                                            else { self.selectedProjectIDs.insert(row.project.id) }
                                        } else {
                                            self.selectedProjectIDs = [row.project.id]
                                        }
                                        self.saved = nil
                                        self.reload(1)
                                    },
                                    onToggleExpand: { [weak self] in self?.toggleExpand(row.project.id) },
                                    onToggleFavorite: { [weak self] in self?.toggleFavorite(row.project.id) })
            }
            place(treeWidget, 8, bodyTop + 68, sideW - 16, treeListH)

            block(0, h - footerH, sideW, 1, palette.border)
            if agent?.active == true {
                button(L("Disable AI · ") + (agent?.project.name ?? ""), 12, h - 36, sideW - 24) { $0.revokeAI(); $0.refreshView() }
            } else if primaryProject != nil {
                button(L("Allow AI task access…"), 12, h - 36, sideW - 24) { $0.asking = true; $0.render() }
            } else {
                caption(L("Select 1 project for AI"), 14, h - 31, sideW - 28, .muted, 11)
            }
        }

        // Main content area
        let mainX = showSidebar ? sideW + 16 : 16
        let mainW = max(200, w - mainX - 16)

        // Row 1: Search + View Controls
        let sortW: CGFloat = 104
        let groupW: CGFloat = 96
        let searchW = max(120, mainW - sortW - groupW - 16)
        place(search, mainX, bodyTop + 12, searchW, 30)
        chip(groupByProject ? L("By project") : L("Flat list"), mainX + searchW + 8, bodyTop + 14, groupW, active: groupByProject) {
            $0.groupByProject.toggle()
            $0.reload(1)
        }
        let sortTitle = sort == "updatedAt" ? L("Updated ↓") : sort == "dueDate" ? L("Due date ↑") : "ID ↑"
        chip(sortTitle, mainX + searchW + groupW + 16, bodyTop + 14, sortW, active: sort != "updatedAt") { panel in
            panel.sort = panel.sort == "updatedAt" ? "dueDate" : panel.sort == "dueDate" ? "id" : "updatedAt"
            panel.reload(1)
        }

        // Row 2: Quick Filter Chips + Type / Status / Priority Filter Dropdowns
        let filterDefs: [(String, String, CGFloat)] = [
            ("all", L("All"), 42), ("mine", L("Mine"), 52), ("open", L("Open", context: "filter"), 54),
            ("closed", L("Closed", context: "filter"), 60), ("overdue", L("Overdue"), 70), ("unassigned", L("Unassigned"), 86)
        ]
        var fx = mainX
        let filterY = bodyTop + 50
        let rightReserve: CGFloat = (hasPendingAIDraft || saved != nil) ? 150 : 0
        for (key, title, minimum) in filterDefs {
            let chipW = opFittingWidth(renderer, title, minimum)
            if fx + chipW > mainX + mainW - rightReserve { break }
            chip(title, fx, filterY, chipW, active: state == key, accentDanger: key == "overdue" && state == key) { panel in
                panel.state = key
                panel.reload(1)
            }
            fx += chipW + 5
        }

        // Dropdown filters: Type, Status, Priority
        fx += 6
        let filterDropdowns: [(String, [OPChoice], OPChoice?, (OpenProjectOverlay, OPChoice?) -> Void)] = [
            (L("Type"), filterCatalog.types, selectedType, { $0.selectedType = $1; $0.reload(1) }),
            (L("Status"), filterCatalog.statuses, selectedStatus, { $0.selectedStatus = $1; $0.reload(1) }),
            (L("Priority"), filterCatalog.priorities, selectedPriority, { $0.selectedPriority = $1; $0.reload(1) })
        ]
        var menuY = filterY
        for (name, choices, current, apply) in filterDropdowns where !choices.isEmpty {
            let btnTitle = current.map { "\(name): \($0.name)" } ?? name
            let btnW = min(148, max(78, CGFloat(btnTitle.count) * 7 + (current == nil ? 30 : 44)))
            if fx + btnW > mainX + mainW - (menuY == filterY ? rightReserve : 0) {
                menuY += 32
                fx = mainX
            }
            let tint = current.map { filterTint(name, $0.name) }
            let btn = OPSelectButton(renderer, title: btnTitle, dotColor: tint,
                                     fill: current != nil ? palette.tabSelected : nil,
                                     textColor: tint, enabled: true)
            btn.onPress = { [weak self] sender in
                guard let self else { return }
                self.presentListFilterMenu(title: name, choices: choices, current: current, anchor: sender) { picked in
                    apply(self, picked)
                }
            }
            place(btn, fx, menuY, btnW, 26)
            fx += btnW + 6
        }
        if selectedType != nil || selectedStatus != nil || selectedPriority != nil {
            let clear = L("✕ Clear"), clearW = opFittingWidth(renderer, clear, 62)
            if fx + clearW <= mainX + mainW - (menuY == filterY ? rightReserve : 0) {
                chip(clear, fx, menuY, clearW, active: false, accentDanger: true) { panel in
                    panel.selectedType = nil
                    panel.selectedStatus = nil
                    panel.selectedPriority = nil
                    panel.reload(1)
                }
            }
        }

        if agent?.breakdown != nil {
            button(L("Review AI plan"), mainX + mainW - 142, filterY - 2, 142, true, height: 28) { $0.reviewAIDraft() }
        } else if let proposal = agent?.draft {
            button(L("Review AI draft"), mainX + mainW - 142, filterY - 2, 142, true, height: 28) { $0.reviewing = true; $0.edit(proposal) }
        } else if let saved {
            button(L("Saved #\(saved) ↗"), mainX + mainW - 134, filterY - 2, 134, height: 28) {
                $0.open(api.profile.server.appendingPathComponent("work_packages/\(saved)"))
            }
        }

        // Horizontally & Vertically Scrollable Full-Column Table
        let tableTop = menuY + 36
        if workspaceView != .table {
            let view: Widget = workspaceView == .kanban ? board : gantt
            place(view, mainX, tableTop, mainW, max(60, h - tableTop - footerH - 6))
            refreshPlanning()
            updatePlanningViews()
        } else if busy && page == nil {
            caption(L("Loading tasks from OpenProject…"), mainX + 4, tableTop + 12, mainW - 8, .secondary, 13)
        } else if let page {
            if page.items.isEmpty {
                caption(projects.isEmpty ? L("No accessible projects found.") : L("No tasks match this view."), mainX + 4, tableTop + 14, mainW - 8, .secondary, 13)
                if state != "all" || !search.text.isEmpty || !selectedProjectIDs.isEmpty {
                    button(L("Reset filters"), mainX + 4, tableTop + 44, 132) { panel in
                        panel.state = "all"
                        panel.search.text = ""
                        panel.selectedProjectIDs.removeAll()
                        panel.reload(1)
                    }
                }
            } else {
                let entries = OPTaskGrouping.entries(from: page.items, grouped: groupByProject)
                var taskIndexForEntry: [Int: Int] = [:]
                var ti = 0
                for (ei, entry) in entries.enumerated() {
                    if case .task = entry { taskIndexForEntry[ei] = ti; ti += 1 }
                }
                let showProjectSubtitle = !groupByProject && selectedProjectIDs.count != 1
                let tableH = max(60, h - tableTop - footerH - 6)
                let table = OPTaskTable(
                    renderer: renderer, bold: boldRenderer, mono: monoRenderer,
                    entries: entries, taskIndexForEntry: taskIndexForEntry,
                    selectedRowIndex: selectedRowIndex, showProject: showProjectSubtitle,
                    closedFilter: state == "closed", viewportWidth: mainW,
                    onSelectTask: { [weak self] index in self?.selectRow(index) },
                    onOpenTask: { [weak self] id in self?.openTask(id) },
                    onContextMenu: { [weak self] id, index, point in
                        if let index { self?.selectRow(index) }
                        self?.presentTaskMenu(id, at: point)
                    }
                )
                place(table, mainX, tableTop, mainW, tableH)
                table.scrollOffset = tableOffset
                table.onScroll = { [weak self] in self?.tableOffset = $0 }
                taskTable = table
            }
        }

        // Footer bar
        block(showSidebar ? sideW + 1 : 0, h - footerH, showSidebar ? w - sideW - 1 : w, 1, palette.border)
        var footerText = ""
        if workspaceView != .table {
            footerText = planningFooter()
        } else if let page {
            let start = page.items.isEmpty ? 0 : (offset - 1) * page.size + 1
            let end = min(page.total, start + page.items.count - 1)
            footerText = page.items.isEmpty ? L("0 tasks") : L("\(start)–\(end) of \(page.total)   ·   Page \(offset)")
            if let ts = lastUpdatedAt {
                let fmt = DateFormatter()
                fmt.dateFormat = "HH:mm"
                fmt.timeZone = LocalTimeZone.resolved
                footerText += L("   ·   Updated \(fmt.string(from: ts))")
            }
        }
        if !status.string.isEmpty {
            place(status, mainX, h - 31, max(120, mainW - 210), 22)
        } else {
            caption(footerText, mainX, h - 31, max(120, mainW - 210), .secondary, 12)
        }
        if let page, workspaceView == .table {
            if offset > 1 { button(L("Previous"), w - 188, h - 35, 86, height: 28) { $0.reload($0.offset - 1) } }
            if offset * page.size < page.total { button(L("Next"), w - 94, h - 35, 78, height: 28) { $0.reload($0.offset + 1) } }
        }
    }

    // MARK: - Redesigned Task Inspector (Clean Linear / JetBrains Layout + Native Popover Dropdowns)
    private func renderInspector(
        value: OPDraft, api: OpenProjectClient, w: CGFloat, h: CGFloat, palette: ChillPalette
    ) {
        var container = content
        func place(_ widget: Widget, _ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat = 30) {
            widget.frame = CGRect(x: x, y: y, width: max(0, width), height: max(0, height))
            if widget is TextField {
                let ring = RectangleWidget()
                opFieldBorder(ring, widget.frame, theme)
                container.addChild(ring)
            }
            container.addChild(widget)
            widget.layout()
        }
        @discardableResult
        func block(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat, _ color: SIMD4<Float>, _ radius: Float = 0) -> RectangleWidget {
            let bg = RectangleWidget()
            bg.isHitTestVisible = false
            bg.color = color
            bg.cornerRadius = radius
            place(bg, x, y, width, height)
            return bg
        }
        func caption(_ title: String, _ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ role: Label.Role = .secondary, _ size: Float = 12, _ bold: Bool = false) {
            let label = Label(bold ? boldRenderer : renderer, title, size: size, role: role)
            label.clipsToBounds = true
            place(label, x, y, width, max(20, CGFloat(size) + 8))
        }
        func button(_ title: String, _ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ primary: Bool = false, _ height: CGFloat = 30,
                    _ action: @escaping (OpenProjectOverlay) -> Void) {
            let control = PrimaryButton(renderer, title: title, style: primary ? .primary : .secondary) { [weak self] in
                if let self { action(self) }
            }
            control.clipsToBounds = true
            place(control, x, y, width, height)
        }
        func chip(_ title: String, _ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ active: Bool, _ danger: Bool = false,
                  _ action: @escaping (OpenProjectOverlay) -> Void) {
            let pill = OPChip(renderer, title: title, active: active, danger: danger) { [weak self] in
                if let self { action(self) }
            }
            place(pill, x, y, width, 26)
        }

        let item = comparing ? value.original : value.task
        let locked = comparing || value.writable.isEmpty
        let idTitle = item.id == 0 ? L("New task") : "#\(item.id)"

        // Single clean top bar (no redundant second breadcrumb!)
        button(L("← Tasks"), 16, 10, 78, false, 28) { $0.escape() }
        caption("/   " + item.project.name + "   /   " + idTitle, 104, 14, max(120, w - 298), .secondary, 13, false)
        if reviewing {
            caption(L("AI Proposal"), w - 310, 13, 110, .accent, 12, true)
        } else if comparing {
            caption(L("Original"), w - 310, 13, 110, .warning, 12, true)
        }
        if item.id > 0 {
            button(L("Open in browser ↗"), w - 156, 10, 140, false, 28) {
                $0.open(api.profile.server.appendingPathComponent("work_packages/\(item.id)"))
            }
        }

        // Two-pane OpenProject layout: Left = compact task content + all parameters; Right = Activity / Files / Relations!
        let split = w >= 720 && item.id > 0
        let usable = max(1, w - 6)
        let sidebar = min(340, max(268, (usable * 0.24).rounded()))
        let fraction = inspectorSplitFraction ?? (1 - sidebar / usable)
        let leftW = split ? max(300, min(usable - 240, (usable * fraction).rounded())) : w
        // Dates changed on the timeline: what else moves once they are saved.
        let effects = scheduleEffects(of: value)
        let bannerRows = min(4, effects.count)
        let bannerH: CGFloat = effects.isEmpty || comparing ? 0 : 38 + CGFloat(bannerRows) * 18
        if bannerH > 0 {
            let moved = effects.filter { $0.effect == .moves }.count
            block(0, 49, w, bannerH, SIMD4(palette.accent.x, palette.accent.y, palette.accent.z, 0.1))
            block(0, 49 + bannerH - 1, w, 1, palette.border)
            caption(moved > 0 ? L("Saving also moves \(moved) task\(moved == 1 ? "" : "s")") : L("Tasks scheduled by hand would overlap"),
                    18, 56, w - 36, .primary, 13, true)
            for (row, shift) in effects.prefix(bannerRows).enumerated() {
                let name = "#\(shift.task)  " + (planningStore.timeline[shift.task]?.subject ?? "")
                let what = shift.effect == .moves
                    ? "\(OPGanttChart.days(shift.days))   ·   \(OPDay.display(shift.start)) → \(OPDay.display(shift.due))"
                    : L("stays, begins \(OPGanttChart.days(shift.days).dropFirst()) too early")
                let y = 78 + CGFloat(row) * 18
                caption(what, 18, y, 260, shift.effect == .moves ? .accent : .warning, 12, false)
                let more = row == bannerRows - 1 && effects.count > bannerRows ? L("   ·   and \(effects.count - bannerRows) more") : ""
                caption(name + more, 286, y, w - 300, .secondary, 12, false)
            }
        }
        let available = h - 109 - bannerH

        let panel = OPInspectorBody()
        let viewport = ScrollViewWidget()
        viewport.axes = .vertical
        viewport.setContent(panel)

        // Attach viewport / SplitViewWidget to `content` BEFORE placing children so every TextField inherits the real window theme!
        if split {
            let actPanel = OPTaskActivityPanel(
                renderer: renderer, boldRenderer: boldRenderer, monoRenderer: monoRenderer,
                tab: rightTab, extras: shownExtras,
                canComment: !comparing && item.id > 0, loading: loadingExtras
            )
            actPanel.onSelectTab = { [weak self] tab in self?.rightTab = tab; self?.render() }
            actPanel.onSendComment = { [weak self] text in self?.postComment(text) }
            actPanel.onOpenAttachment = { [weak self] att in
                guard let self, let base = self.client?.profile.server else { return }
                let url = URL(string: att.downloadHref, relativeTo: base)?.absoluteURL ?? base
                self.open(url)
            }
            actPanel.onOpenRelatedTask = { [weak self] targetID in
                self?.draft = nil
                self?.taskExtras = OPTaskExtras()
                self?.openTask(targetID)
            }
            let splitView = SplitViewWidget(axis: .horizontal, fraction: fraction, first: viewport, second: actPanel)
            splitView.minFirst = 300
            splitView.minSecond = 240
            splitView.dividerThickness = 6
            splitView.dividerLineThickness = 1
            splitView.dividerColor = palette.border
            splitView.onFractionChange = { share in
                populateLeftPane(width: (usable * share).rounded())
                viewport.setNeedsLayout()
            }
            splitView.onDragEnded = { [weak self] fraction in
                self?.inspectorSplitFraction = fraction
            }
            place(splitView, 0, 49 + bannerH, w, available)
        } else {
            place(viewport, 0, 49 + bannerH, w, available)
        }

        // Populate & reflow `panel` dynamically whenever `viewport` width changes (smooth 60fps live drag!)
        func populateLeftPane(width paneW: CGFloat) {
            panel.removeAllChildren()
            container = panel
            let wideCreate = item.id == 0 && paneW >= 920
            var pad: CGFloat = 18
            let split = (paneW * 0.52).rounded()
            var span = max(160, (wideCreate ? split : paneW) - 2 * pad)

            func sectionHeader(_ name: String, _ yPos: CGFloat) -> CGFloat {
                _ = block(pad, yPos, span, 1, palette.border, 0)
                caption(name, pad, yPos + 11, span, .primary, 14, true)
                return yPos + 42
            }

            // Row 1: Compact Type badge dropdown + Subject on ONE line
            let typeName = item.links["type"]?.name ?? L("Task")
            let canPickType = !locked && value.choices["type"]?.isEmpty == false
            let typeW: CGFloat = 112
            let typeBtn = OPSelectButton(boldRenderer, title: typeName.uppercased(),
                                         dotColor: OPVisualStyle.typeDotColor(for: typeName, theme: theme),
                                         textColor: OPVisualStyle.typeDotColor(for: typeName, theme: theme),
                                         enabled: canPickType)
            typeBtn.onPress = { [weak self] sender in
                self?.presentFieldDropdown(for: "type", value: value, api: api, anchorWidget: sender)
            }
            place(typeBtn, pad, 12, typeW, 30)

            subject.isEnabled = !comparing && value.writable.contains("subject")
            details.isEnabled = !comparing && value.writable.contains("description")
            due.isEnabled = !comparing && value.writable.contains("dueDate")
            subject.fontSize = 14
            subject.accessibilityLabel = L("Subject")
            details.accessibilityLabel = L("Description")
            due.accessibilityLabel = L("Due date")
            place(subject, pad + typeW + 8, 12, span - typeW - 8, 30)

            // Row 2: Compact Status dropdown pill + Author/Updated meta strip on ONE line
            let statusName = item.links["status"]?.name ?? "—"
            let badge = OPVisualStyle.statusBadge(for: statusName, theme: theme)
            let canPickStatus = !locked && value.choices["status"]?.isEmpty == false
            let statusW = min(144, (span - 10) / 2)
            let statusBtn = OPSelectButton(boldRenderer, title: statusName, dotColor: badge.dot,
                                           fill: badge.fill, textColor: badge.text, enabled: canPickStatus)
            statusBtn.onPress = { [weak self] sender in
                self?.presentFieldDropdown(for: "status", value: value, api: api, anchorWidget: sender)
            }
            place(statusBtn, pad, 54, statusW, 28)
            let priority = item.links["priority"]?.name ?? "—"
            let ink = OPVisualStyle.priorityColor(for: priority, theme: theme)
            let priorityButton = OPSelectButton(boldRenderer, title: priority, dotColor: ink,
                fill: SIMD4(ink.x, ink.y, ink.z, 0.12), textColor: ink,
                enabled: !locked && value.choices["priority"]?.isEmpty == false)
            priorityButton.accessibilityLabel = L("Priority · ") + priority
            priorityButton.onPress = { [weak self] sender in
                self?.presentFieldDropdown(for: "priority", value: value, api: api, anchorWidget: sender)
            }
            place(priorityButton, pad + statusW + 10, 54, statusW, 28)

            let keys = Set(value.extraKeys)
            let metaText = (["author", "createdAt", "updatedAt"].compactMap { k -> String? in
                guard keys.contains(k) else { return nil }
                let v = k == "author" ? value.originalText(k) : opDisplayDates(value.originalText(k))
                return v.isEmpty ? nil : "\(value.fieldName(k)): \(v)"
            }).compactMap { $0 }.joined(separator: "  ·  ")
            let meta = Label(renderer, metaText, size: 11, role: .secondary)
            let inlineMeta = span >= 340 + meta.width(of: metaText)
            meta.wrapsContent = !inlineMeta
            let metaW = inlineMeta ? span - 320 : span
            let metaH = metaText.isEmpty ? 0 : ceil(meta.layoutSize(CGSize(width: metaW, height: 80)).height)
            place(meta, inlineMeta ? pad + 320 : pad, inlineMeta ? 54 : 90, metaW, inlineMeta ? 28 : metaH)

            // Description section (Preview by default, compact & natural height)
            var y: CGFloat = inlineMeta ? max(98, 70 + metaH) : 100 + metaH
            let parent = value.parentID.map { "#\($0)" } ?? value.originalText("parent")
            if !parent.isEmpty {
                caption("↳   " + value.fieldName("parent") + "   ·   " + parent, pad, y, span, .accent, 12, true)
                y += 32
            }
            var summaryLabels: [String: Label] = [:]
            var progressFill: RectangleWidget?
            let summaryKeys = ["percentageDone", "storyPoints", "estimatedTime", "spentTime", "remainingTime"].filter { keys.contains($0) }
            let metrics = item.id == 0 ? [] : summaryKeys
            let count = max(1, min(metrics.count, Int(span / 84)))
            let unit = span / CGFloat(count)
            let compact = unit < 155
            let shortNames = ["percentageDone":L("Done"), "storyPoints":L("Points"), "estimatedTime":L("Estimate"), "spentTime":L("Spent"), "remainingTime":L("Left")]
            func metricText(_ key: String, _ raw: String) -> String {
                raw.isEmpty ? "—" : raw + (key == "percentageDone" ? "%" : "")
            }
            for (index, key) in metrics.enumerated() {
                let x = pad + CGFloat(index % count) * unit
                let top = y + CGFloat(index / count) * 88
                let raw = comparing ? value.originalText(key) : (self.draft ?? value).text(key)
                _ = block(x, top, unit - 6, 80, palette.islandAlt, 8)
                caption(compact ? shortNames[key] ?? key : value.fieldName(key), x + 10, top + 6, unit - 18, .secondary, compact ? 11 : 12, false)
                let label = Label(boldRenderer, metricText(key, raw), size: compact ? 15 : 19, role: .primary)
                summaryLabels[key] = label
                place(label, x + 10, top + 29, unit - 18, 29)
                if key == "percentageDone" {
                    let fraction = CGFloat(min(100, max(0, Int(raw) ?? 0))) / 100
                    _ = block(x + 12, top + 65, unit - 30, 4, palette.border, 2)
                    progressFill = block(x + 12, top + 65, (unit - 30) * fraction, 4, palette.accent, 2)
                }
            }
            y += CGFloat((metrics.count + count - 1) / count) * 88 + 8
            caption(L("Description"), pad, y + 2, span - 140, .primary, 14, true)
            chip(L("Edit", context: "tab"), pad + span - 126, y, 56, !previewingMarkdown, false) {
                $0.previewingMarkdown = false
                $0.render()
            }
            chip(L("Preview"), pad + span - 66, y, 66, previewingMarkdown, false) {
                $0.capture()
                $0.previewingMarkdown = true
                $0.render()
            }
            y += 30

            if previewingMarkdown {
                let mdBody = MarkdownBody()
                mdBody.renderer = renderer
                mdBody.failedRemoteImages = failedImages
                mdBody.remoteImageTexture = { [weak self] in self?.imageTextures[$0] }
                mdBody.onRequestRemoteImage = { [weak self] path in self?.requestRemoteImage(path) }
                mdBody.openLink = { [weak self] url in self?.open(url) }
                let rawText = comparing ? value.original.details : details.text
                let preview = opDescriptionPreview(rawText, attachments: taskExtras.attachments)
                mdBody.update(preview.isEmpty ? L("_No description — click Edit to add details._") : preview)
                let measured = mdBody.sizeThatFits(CGSize(width: max(120, span - 16), height: .greatestFiniteMagnitude)).height
                let descH = max(88, measured + 16)
                _ = block(pad, y, span, descH, palette.border, 7)
                _ = block(pad + 1, y + 1, span - 2, descH - 2, palette.islandAlt, 6)
                place(mdBody, pad + 8, y + 6, span - 16, descH - 12)
                y += descH + 14
            } else {
                let descH: CGFloat = wideCreate ? min(344, max(220, available - y - 36)) : 156
                _ = block(pad, y, span, descH, palette.border, 7)
                _ = block(pad + 1, y + 1, span - 2, descH - 2, palette.island, 6)
                place(details, pad + 4, y + 4, span - 8, descH - 8)
                y += descH + 14
            }

            let descriptionEnd = y
            if wideCreate {
                block(split, 0, 1, max(available, y), palette.border)
                pad = split + 18
                span = paneW - pad - 18
                y = 12
            }
            let useTwoCols = span >= 620 && !wideCreate
            let pairGap: CGFloat = 20
            let pairW = useTwoCols ? (span - pairGap) / 2 : span
            let labelW = min(164, (pairW * 0.46).rounded())
            let ctrlW = max(80, pairW - labelW - 8)

            func dateInput(_ field: TextField, _ key: String, _ x: CGFloat, _ row: CGFloat) {
                place(field, x, row, ctrlW, 28)
                guard let field = field as? DateTextField, field.isEnabled && !locked else { return }
                field.onOpenCalendar = { [weak self, weak field] in
                    guard let self, let field else { return }
                    self.calendarPopup?.removeFromParent()
                    let anchor = field.absoluteFrame
                    let popup = DatePickerPopup(textRenderer: self.renderer, anchor: anchor, value: opWireDate(field.text)) { [weak self, weak field] date in
                        field?.text = opDisplayDates(date)
                        if key == "dueDate" { self?.draft?.task.due = date }
                        else { self?.draft?.changes[key] = date }
                    }
                    self.calendarPopup = popup
                    self.addChild(popup)
                    popup.frame = self.bounds
                    popup.layout()
                }
                #if DEBUG
                if key == "startDate" { previewDateField = field }
                #endif
            }

            func cellLabel(_ text: String, _ x: CGFloat, _ ry: CGFloat, _ role: Label.Role) {
                let lbl = Label(renderer, text, size: 12, role: role)
                lbl.wrapsContent = true
                lbl.clipsToBounds = true
                let sz = lbl.layoutSize(CGSize(width: labelW, height: 32))
                let lh = min(30, max(16, ceil(sz.height)))
                let ly = ry + ((28 - lh) / 2).rounded()
                place(lbl, x, ly, labelW, lh)
            }

            func renderCompactCell(_ key: String, _ x: CGFloat, _ ry: CGFloat) {
                let fieldErr = value.validationErrors[key]
                if key == "assignee" || key == "priority" {
                    let name = item.links[key]?.name ?? (key == "assignee" ? L("Unassigned") : "—")
                    let canPick = !locked && value.choices[key]?.isEmpty == false
                    cellLabel(value.fieldName(key) + (value.required(key) ? " *" : ""), x, ry, fieldErr != nil ? .danger : .secondary)
                    let btn: OPSelectButton
                    if key == "priority" {
                        let pc = OPVisualStyle.priorityColor(for: name, theme: theme)
                        btn = OPSelectButton(renderer, title: name, dotColor: pc, textColor: pc, enabled: canPick)
                    } else {
                        btn = OPSelectButton(renderer, title: name, avatar: item.links["assignee"]?.name, dotColor: item.links["assignee"] != nil ? opAvatarColor(for: name) : nil, enabled: canPick)
                    }
                    btn.onPress = { [weak self] sender in
                        self?.presentFieldDropdown(for: key, value: value, api: api, anchorWidget: sender)
                    }
                    place(btn, x + labelW + 8, ry, ctrlW, 28)
                    return
                }
                if key == "dueDate" {
                    cellLabel(L("Due date") + (value.required("dueDate") ? " *" : ""), x, ry, fieldErr != nil ? .danger : .secondary)
                    due.fontSize = 12
                    dateInput(due, key, x + labelW + 8, ry)
                    return
                }
                let original = value.originalText(key)
                let current = comparing ? original : (self.draft ?? value).text(key)
                let titleText = value.fieldName(key) + (value.required(key) ? " *" : "")
                let changed = original != current
                cellLabel(titleText, x, ry, fieldErr != nil ? .danger : (changed ? .accent : .secondary))
                if !locked && value.supportsEditing(key) {
                    if value.options(key) != nil || value.kind(key) == "Boolean" {
                        let displayVal = value.kind(key) == "Boolean"
                            ? (current == "true" ? L("Yes") : current == "false" ? L("No") : "—")
                            : (current.isEmpty ? L("None") : current)
                        let btn = OPSelectButton(renderer, title: displayVal, enabled: true)
                        btn.onPress = { [weak self] sender in
                            self?.presentFieldDropdown(for: key, value: value, api: api, anchorWidget: sender)
                        }
                        place(btn, x + labelW + 8, ry, ctrlW, 28)
                    } else {
                        let hint = value.kind(key) == "Duration" ? "4h 30m" : value.kind(key) == "Date" ? "YYYY.MM.DD" : "—"
                        let field = value.kind(key) == "Date" ? DateTextField(textRenderer: renderer, placeholder: hint) : TextField(textRenderer: renderer, placeholder: hint)
                        field.accessibilityLabel = titleText
                        let isDate = value.kind(key) == "Date"
                        field.text = isDate ? opDisplayDates(current) : current
                        field.fontSize = 12
                        let metric = summaryLabels[key]
                        field.onChange = { [weak self, weak metric, weak progressFill] text in
                            self?.draft?.changes[key] = isDate ? opWireDate(text) : text
                            metric?.string = metricText(key, text)
                            if key == "percentageDone" {
                                progressFill?.frame.size.width = (unit - 30) * CGFloat(min(100, max(0, Int(text) ?? 0))) / 100
                            }
                        }
                        if value.kind(key) == "Date" { dateInput(field, key, x + labelW + 8, ry) }
                        else { place(field, x + labelW + 8, ry, ctrlW, 28) }
                    }
                } else {
                    let displayVal = value.kind(key) == "Boolean"
                        ? (current == "true" ? L("Yes") : current == "false" ? L("No") : "—")
                        : (current.isEmpty ? "—" : (["Date","DateTime"].contains(value.kind(key)) ? opDisplayDates(current) : current) + (key == "percentageDone" ? "%" : ""))
                    caption(displayVal, x + labelW + 8, ry + 5, ctrlW, current.isEmpty ? .muted : .primary, 12, false)
                }
            }

            func renderCompactGroup(_ title: String, _ groupKeys: [String]) {
                guard !groupKeys.isEmpty else { return }
                y = sectionHeader(title, y)
                if useTwoCols {
                    for (i, key) in groupKeys.enumerated() {
                        let col = i % 2
                        let x = pad + CGFloat(col) * (pairW + pairGap)
                        renderCompactCell(key, x, y)
                        if col == 1 || i == groupKeys.count - 1 { y += 36 }
                    }
                } else {
                    for key in groupKeys {
                        renderCompactCell(key, pad, y)
                        y += 36
                    }
                }
                y += 6
            }

            let startKey = keys.contains("date") && !keys.contains("startDate") ? "date" : "startDate"
            let peopleKeys = ["assignee"] + ["responsible"].filter { keys.contains($0) && (value.supportsEditing($0) || !value.text($0).isEmpty) }
            let estimateKeys = ["storyPoints", "estimatedTime", "percentageDone", "remainingTime"].filter { keys.contains($0) && value.supportsEditing($0) }
            let detailKeys = [startKey, "dueDate"] + ["duration", "scheduleManually", "category", "version", "sprint", "budget"].filter {
                keys.contains($0) && (value.supportsEditing($0) || !value.text($0).isEmpty)
            }
            let usedKeys = Set(peopleKeys + summaryKeys + detailKeys + ["priority", "author", "createdAt", "updatedAt", "parent", "children", "ancestors"])
            let otherKeys = value.extraKeys.filter { !usedKeys.contains($0) }
            let customKeys = otherKeys.filter { $0.hasPrefix("customField") && $0 != "customFields" && (value.supportsEditing($0) || !value.text($0).isEmpty) }
            let extraKeys = otherKeys.filter { !$0.hasPrefix("customField") && (value.supportsEditing($0) || !value.text($0).isEmpty) }

            renderCompactGroup(L("Assignment"), peopleKeys)
            renderCompactGroup(L("Schedule & estimates"), Array(detailKeys.prefix(2)) + estimateKeys + detailKeys.dropFirst(2))
            renderCompactGroup(L("Project Fields"), customKeys)
            renderCompactGroup(L("Additional"), extraKeys)

            panel.height = max(available, descriptionEnd, y + 18)
            container = content
        }

        populateLeftPane(width: leftW)
        viewport.setNeedsLayout()
        viewport.contentOffset = inspectorOffset
        viewport.onContentOffsetChange = { [weak self] in self?.inspectorOffset = $0 }
        viewport.layout()

        _ = block(0, h - 60, w, 1, palette.border, 0)

        // Bottom inspector action bar
        var leftActionX: CGFloat = 18
        if comparing {
            button(L("Back to proposal"), leftActionX, h - 44, 156, true, 30) { $0.escape() }
            return
        }
        if reviewing && item.id > 0 {
            button(L("View original"), leftActionX, h - 44, 130, false, 30) { panel in
                panel.capture()
                panel.comparing = true
                panel.subject.text = value.original.subject
                panel.details.text = value.original.details
                panel.due.text = opDisplayDates(value.original.due)
                panel.render()
            }
            leftActionX += 140
        } else if item.id > 0 {
            var actions: [(title: String, width: CGFloat, primary: Bool, run: (OpenProjectOverlay) -> Void)] = []
            if branchTask != item.id {
                actions.append((L("Start work"), 100, true, { $0.prepareWork(on: item.id) }))
            }
            if let chat = agentChat(item.id) {
                actions.append((L("Show the agent's chat"), 150, false, { $0.onShowChat(chat) }))
            } else {
                actions.append((L("Give to the agent"), 140, false, { $0.prepareWork(on: item.id, forAgent: true) }))
            }
            let tracked = trackedDays(item.id).reduce(0) { $0 + $1.seconds }
            let timeTitle = tracked > 0 ? L("Log time · ") + OPFocusTime.text(tracked) : L("Log time")
            actions.append((timeTitle, tracked > 0 ? 148 : 90, false, { $0.capture(); $0.presentTimeCard(item) }))
            actions.append((L("Break down with AI"), 152, false, { $0.breakDown(item) }))
            actions.append((L("Discuss with AI"), 136, false, { $0.onDiscussWithAI(item) }))
            actions = actions.map { ($0.title, opFittingWidth(renderer, $0.title, $0.width, size: 13, padding: 28), $0.primary, $0.run) }
            // Whatever does not fit beside the status line goes into a menu.
            let limit = w - 310 - 90
            var shown = actions.count
            func width(_ count: Int) -> CGFloat {
                actions.prefix(count).reduce(18) { $0 + $1.width + 8 } + (count < actions.count ? 78 : 0)
            }
            while shown > 0, width(shown) > limit { shown -= 1 }
            for action in actions.prefix(shown) {
                button(action.title, leftActionX, h - 44, action.width, action.primary, 30, action.run)
                leftActionX += action.width + 8
            }
            if shown < actions.count {
                let hidden = actions.dropFirst(shown)
                let more = OPSelectButton(renderer, title: L("More"))
                more.onPress = { [weak self] anchor in
                    let frame = anchor.absoluteFrame
                    self?.onShowMenu(CGPoint(x: frame.minX, y: frame.maxY + 4), frame.minY - 4, 220, hidden.map { action in
                        .action(title: action.title) { [weak self] in if let self { action.run(self) } }
                    })
                }
                place(more, leftActionX, h - 44, 70, 30)
                leftActionX += 78
            }
        }
        place(status, leftActionX, h - 40, max(0, w - leftActionX - 310), 22)
        button(reviewing ? L("Discard draft") : L("Cancel"), w - 294, h - 44, 122, false, 30) { panel in
            if panel.reviewing { panel.agent?.discard() }
            panel.reviewing = false
            panel.previewingMarkdown = false
            panel.draft = nil
            panel.status.string = ""
            panel.render()
        }
        if !frozen && !value.writable.isEmpty {
            let busyTitle = saving ? L("Saving…") : reviewing ? L("Apply AI draft") : L("Save task")
            if saving { place(OPBusyLine(), 0, h - 60, w, 3) }
            button(busyTitle, w - 162, h - 44, 140, true, 30) { $0.save() }
        }
    }

    // MARK: - 409 Conflict Resolution View
    private func renderConflict(_ active: OPConflict, w: CGFloat, h: CGFloat, palette: ChillPalette) {
        let container = content
        func place(_ widget: Widget, _ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat = 30) {
            widget.frame = CGRect(x: x, y: y, width: max(0, width), height: max(0, height))
            container.addChild(widget)
            widget.layout()
        }
        func block(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat, _ color: SIMD4<Float>) {
            let bg = RectangleWidget(); bg.isHitTestVisible = false; bg.color = color
            place(bg, x, y, width, height)
        }
        func caption(_ title: String, _ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ role: Label.Role = .secondary, _ size: Float = 12, _ bold: Bool = false) {
            let label = Label(bold ? boldRenderer : renderer, title, size: size, role: role)
            label.clipsToBounds = true
            place(label, x, y, width, max(20, CGFloat(size) + 8))
        }
        func button(_ title: String, _ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ primary: Bool = false, _ action: @escaping (OpenProjectOverlay) -> Void) {
            let control = PrimaryButton(renderer, title: title, style: primary ? .primary : .secondary) { [weak self] in
                if let self { action(self) }
            }
            place(control, x, y, width, 30)
        }

        let pad: CGFloat = 24
        caption(L("Conflict on #\(active.serverTask.id) — updated on server (v\(active.serverTask.version ?? 0))"), pad, 64, w - 48, .warning, 15, true)
        caption(L("Choose which value to keep for each field, then merge onto the latest server version."), pad, 90, w - 48, .secondary, 12, false)

        let colW = max(120, (w - pad * 2 - 260) / 2)
        caption(L("FIELD"), pad + 8, 122, 130, .muted, 11, true)
        caption(L("ON SERVER"), pad + 148, 122, colW, .muted, 11, true)
        caption(L("YOUR VERSION"), pad + 158 + colW, 122, colW, .muted, 11, true)

        let rows = VirtualListWidget(itemCount: active.fields.count, rowHeight: 48, rowSpacing: 4) { [weak self] i in
            guard let self, active.fields.indices.contains(i) else { return Widget() }
            let field = active.fields[i]
            let useMine = self.conflictUseLocal.contains(field.key)
            return OPConflictRow(self.renderer, bold: self.boldRenderer, field: field, useLocal: useMine) { [weak self] in
                guard let self else { return }
                if self.conflictUseLocal.contains(field.key) { self.conflictUseLocal.remove(field.key) }
                else { self.conflictUseLocal.insert(field.key) }
                self.render()
            }
        }
        place(rows, pad, 146, w - pad * 2, max(80, h - 216))

        block(0, h - 60, w, 1, palette.border)
        place(status, pad, h - 40, max(0, w - 340), 22)
        button(L("Discard my edits"), w - 316, h - 44, 142, false) { panel in
            panel.conflict = nil
            panel.edit(OPDraft(active.serverTask))
        }
        button(L("Merge & review"), w - 164, h - 44, 142, true) { panel in
            let merged = active.resolve(useLocal: panel.conflictUseLocal)
            panel.conflict = nil
            if let api = panel.client {
                panel.run { _ in .editor((try? await api.prepare(merged)) ?? merged) }
            } else {
                panel.edit(merged)
            }
        }
    }
}

private final class OPInspectorBody: Widget {
    var height: CGFloat = 0
    override func sizeThatFits(_ proposed: CGSize) -> CGSize { CGSize(width: proposed.width, height: height) }
}

/// Statuses the workflow allows per task, answered off the UI thread.
private final class OPAllowedInbox: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [(Int, Set<Int>)] = []
    func put(_ id: Int, _ set: Set<Int>) { lock.withLock { items.append((id, set)) } }
    func take() -> [(Int, Set<Int>)] { lock.withLock { defer { items.removeAll() }; return items } }
}

// MARK: - Board and timeline

extension OpenProjectOverlay {
    private var planningQuery: OPTaskQuery {
        OPTaskQuery(projects: Array(selectedProjectIDs), text: search.text, state: state,
                    typeID: selectedType?.id, statusID: selectedStatus?.id, priorityID: selectedPriority?.id, sort: sort)
    }

    /// Lanes follow the server's statuses; Open / Closed keep the matching lanes only.
    private var boardStatuses: [OPChoice] {
        var list = filterCatalog.statuses
        if list.isEmpty {
            var seen = Set<Int>()
            list = (page?.items ?? []).compactMap { $0.links["status"] }.filter { seen.insert($0.id).inserted }
        }
        if let only = selectedStatus { return list.filter { $0.id == only.id }.isEmpty ? [only] : list.filter { $0.id == only.id } }
        func closed(_ s: OPChoice) -> Bool {
            let n = s.name.lowercased()
            return ["closed", "done", "resolved", "rejected", "закрыт", "выполн", "готов", "решен", "отклон"].contains { n.contains($0) }
        }
        switch state {
        case "open", "overdue": return list.filter { !closed($0) }
        case "closed": return list.filter(closed)
        default: return list
        }
    }

    fileprivate func makeBoard() -> OPKanbanBoard {
        let view = OPKanbanBoard(font: renderer, bold: boldRenderer)
        view.onOpen = { [weak self] id in
            self?.planningSelection = id
            self?.openTask(id)
        }
        view.onContextMenu = { [weak self] id, point in self?.presentTaskMenu(id, at: point) }
        view.onSelect = { [weak self] id in self?.selectPlanned(id) }
        view.onMove = { [weak self] id, status in self?.proposeMove(id, to: status) }
        view.onDragStart = { [weak self] id in self?.loadAllowedStatuses(id) }
        view.onLoadMore = { [weak self] status in
            self?.planningStore.loadMore(status: status)
            self?.updatePlanningViews()
        }
        view.onRetry = { [weak self] status in
            self?.planningStore.retryLane(status)
            self?.updatePlanningViews()
        }
        return view
    }

    private func selectPlanned(_ id: Int) {
        guard planningSelection != id else { return }
        planningSelection = id
        updatePlanningViews()
    }

    fileprivate func makeGantt() -> OPGanttChart {
        let view = OPGanttChart(font: renderer, bold: boldRenderer)
        view.onOpen = { [weak self] id in
            self?.planningSelection = id
            self?.openTask(id)
        }
        view.onSelect = { [weak self] id in self?.selectPlanned(id) }
        view.calendar = workCalendar
        view.onContextMenu = { [weak self] id, point in self?.presentTaskMenu(id, at: point) }
        view.onReschedule = { [weak self] id, start, due in self?.proposeReschedule(id, start: start, due: due) }
        view.onVisibleRange = { [weak self] range in
            guard let self, self.workspaceView == .gantt else { return }
            if let covered = self.planningStore.covered, covered.contains(range.lowerBound), covered.contains(range.upperBound) { return }
            if self.planningStore.covered == nil && !self.planningStore.timelineLoading {
                self.planningStore.showTimeline(self.planningQuery, visible: range)
                return
            }
            // Wait until scrolling pauses before asking the server for more days.
            self.timelineDeadline = Date().addingTimeInterval(0.3)
            let wake = self.wake
            DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(320)) { wake() }
        }
        return view
    }

    fileprivate func switchView(to view: OPWorkspaceView) {
        guard view != workspaceView else { return }
        if board.isInteracting || gantt.isInteracting { return }
        workspaceView = view
        Preferences.set(view.rawValue, forKey: "op.view")
        if view == .table && (pageStale || page == nil) {
            reload(offset)
        } else {
            refreshPlanning()
            render()
        }
    }

    fileprivate func refreshPlanning() {
        if planningStore.fetch == nil, let api = client {
            planningStore.fetch = { query in try await api.tasks(query) }
            planningStore.relations = { ids in try await api.dependencies(among: ids) }
            post { .calendar(await api.workCalendar(around: OPDay.today)) }
        }
        planningStore.wake = wake
        switch workspaceView {
        case .kanban: planningStore.showBoard(planningQuery, statuses: boardStatuses)
        case .gantt:
            // Before its first layout the chart does not know its visible days yet.
            if gantt.bounds.width > 0 { planningStore.showTimeline(planningQuery, visible: gantt.visibleDays) }
        case .table: break
        }
    }

    /// Feeds the store's data to the visible planning view without rebuilding the panel.
    fileprivate func updatePlanningViews() {
        switch workspaceView {
        case .kanban:
            let lanes = boardStatuses.compactMap { status in
                planningStore.lanes[status.id].map {
                    OPKanbanBoard.LaneData(status: status, tasks: $0.tasks, total: $0.total, loading: $0.loading, failed: $0.failed)
                }
            }
            board.update(lanes: lanes, selected: planningSelection, revision: planningStore.boardRevision, size: board.bounds.size)
        case .gantt:
            var tasks = Array(planningStore.timeline.values)
            let scheduled = Set(tasks.map(\.id))
            tasks += planningStore.unscheduled.filter { !scheduled.contains($0.id) }
            gantt.update(tasks: tasks, dependencies: planningStore.dependencies, revision: planningStore.timelineRevision,
                         selected: planningSelection, status: ganttStatus())
        case .table: break
        }
    }

    private func ganttStatus() -> String {
        if let error = planningStore.timelineError { return error }
        if planningStore.timelineLoading { return L("Loading tasks for these dates…") }
        if planningStore.truncated { return L("Showing the first \(OPPlanningStore.rangePageSize * OPPlanningStore.rangePageLimit) tasks per range. Narrow the filters to see the rest.") }
        return ""
    }

    fileprivate func planningFooter() -> String {
        switch workspaceView {
        case .kanban:
            let lanes = boardStatuses.compactMap { planningStore.lanes[$0.id] }
            if lanes.contains(where: { $0.loading && $0.tasks.isEmpty }) { return L("Loading the board…") }
            let shown = lanes.reduce(0) { $0 + $1.tasks.count }, total = lanes.reduce(0) { $0 + $1.total }
            return L("\(shown) of \(total) tasks on the board   ·   \(OPPlanningStore.lanePageSize) per status, load more at the end of a lane")
        case .gantt:
            let scheduled = planningStore.timeline.count
            var text = L("\(scheduled) scheduled task\(scheduled == 1 ? "" : "s") loaded")
            if let covered = planningStore.covered { text += L(" for \(OPDay.display(covered.lowerBound)) – \(OPDay.display(covered.upperBound))") }
            if planningStore.unscheduledTotal > 0 { text += L("   ·   \(planningStore.unscheduledTotal) unscheduled") }
            return text + L("   ·   Ctrl + wheel to zoom")
        case .table: return ""
        }
    }

    fileprivate func tickPlanning() {
        let changes = planningStore.drain()
        for (id, set) in allowedInbox.take() {
            allowedStatuses[id] = set
            board.setAllowed(set, for: id)
        }
        if let deadline = timelineDeadline, deadline <= Date() {
            timelineDeadline = nil
            if workspaceView == .gantt { planningStore.showTimeline(planningQuery, visible: gantt.visibleDays) }
            updatePlanningViews()
        }
        if (changes.board && workspaceView == .kanban) || (changes.timeline && workspaceView == .gantt) {
            // Only the footer and the view change: no need to rebuild the whole panel.
            if draft == nil && conflict == nil && !account.isEmpty { render() }
        }
        #if DEBUG
        runPreviewDrag()
        #endif
    }

    /// Asks the task's edit form which statuses the workflow allows, once per drag target task.
    fileprivate func loadAllowedStatuses(_ id: Int) {
        if let known = allowedStatuses[id] { board.setAllowed(known, for: id); return }
        let inbox = allowedInbox, wake = self.wake
        #if DEBUG
        if previewPlanning {
            // Demo workflow: New → In progress / On hold, In review → Closed, …
            let flow: [Int: Set<Int>] = [1: [1, 2, 5], 2: [1, 2, 3, 5], 3: [2, 3, 4], 5: [1, 2, 5], 4: [3, 4]]
            let status = planningStore.lanes.first { $0.value.tasks.contains { $0.id == id } }?.key ?? 0
            let allowed = flow[status] ?? []
            DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(150)) { inbox.put(id, allowed); wake() }
            return
        }
        #endif
        guard let api = client,
              let task = planningStore.lanes.values.lazy.compactMap({ $0.tasks.first { $0.id == id } }).first else { return }
        Task.detached {
            // One form request with the task as loaded; the drop checks the fresh form again.
            guard let draft = try? await api.prepare(OPDraft(task)) else { return }
            let allowed = draft.writable.contains("status") ? Set(draft.choices["status"]?.map(\.id) ?? []) : []
            inbox.put(id, allowed)
            wake()
        }
    }

    fileprivate func cancelPlanningDrag() -> Bool {
        workspaceView == .kanban ? board.cancelDrag() : gantt.cancelInteraction()
    }

    /// Resolves a pending move: accepted after a save, otherwise the card or bar goes back.
    fileprivate func settlePlan(accepted: Bool) {
        guard let plan = pendingPlan else { return }
        pendingPlan = nil
        switch (plan, accepted) {
        case (.move, true): board.acceptPending()
        case (.move, false): board.revertPending()
        case (.reschedule, true): gantt.acceptPending()
        case (.reschedule, false): gantt.revertPending()
        }
    }
}

#if DEBUG
// MARK: - Screenshot scripts

extension OpenProjectOverlay {
    /// Holds the screenshot until demo data has loaded and a scripted drag has settled.
    var previewInProgress: Bool {
        guard previewPlanning, workspaceView != .table else { return false }
        return planningStore.isLoading || timelineDeadline != nil || previewDrag != nil || previewSettle > 0
    }

    /// `-previewDrag kanban | blocked | gantt | hover` drives real pointer events
    /// through the input handler and keeps the button held for the screenshot.
    fileprivate func runPreviewDrag() {
        if previewSettle > 0 { previewSettle -= 1 }
        guard let mode = previewDrag, let handler = resolvedInputHandler, let root = handler.rootWidget,
              !planningStore.isLoading else { return }
        var points: (CGPoint, CGPoint)? = previewPath
        if points == nil {
        switch mode {
        case "kanban": points = board.previewDragPoints(toLane: 1)
        case "blocked": points = board.previewDragPoints(toLane: 4)
        case "gantt": points = gantt.previewDragPoints(task: 2029, days: 3)
        case "hover": points = gantt.previewDragPoints(task: 2003, days: 0)
        default: points = nil
        }
        }
        // Fixed at the first step: the bar or card moves under the pointer afterwards.
        previewPath = points
        guard let (from, to) = points else {
            // Give up rather than hold the screenshot forever.
            previewWaited += 1
            if previewWaited > 300 { previewDrag = nil }
            return
        }
        let steps = 14
        if mode == "hover" {
            handler.handleHover(at: from)
            previewDrag = nil
            previewSettle = 12
            return
        }
        if previewStep == 0 {
            handler.handleTouchesBegan(at: from, viewportSize: root.bounds.size)
        } else if previewStep <= steps {
            let t = CGFloat(previewStep) / CGFloat(steps)
            handler.handleTouchesMoved(at: CGPoint(x: from.x + (to.x - from.x) * t, y: from.y + (to.y - from.y) * t))
        } else {
            previewDrag = nil
            previewSettle = 24
        }
        previewStep += 1
    }
}

extension OPKanbanBoard {
    /// Window points for dragging the first card of lane 0 into `toLane`.
    func previewDragPoints(toLane: Int) -> (CGPoint, CGPoint)? {
        guard let card = canvasCards.first(where: { $0.frame.minX < 20 }) else { return nil }
        let a = card.absoluteFrame
        let from = CGPoint(x: a.midX, y: a.minY + 40)
        let lane = absoluteFrame.minX + CGFloat(toLane) * lanePitch + 40 - scrollOffset.x
        return (from, CGPoint(x: lane + 60, y: from.y + 90))
    }
}

extension OPGanttChart {
    /// Window points for dragging `task`'s bar by `days` (or hovering it when 0).
    func previewDragPoints(task: Int, days: Int) -> (CGPoint, CGPoint)? {
        guard let center = barCenter(task) else { return nil }
        let a = absoluteFrame.origin
        let from = CGPoint(x: a.x + center.x, y: a.y + center.y)
        return (from, CGPoint(x: from.x + CGFloat(days) * pixelsPerDay, y: from.y))
    }
}
#endif
