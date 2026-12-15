import AlloyApp
import ChillItCore
import Foundation

enum OpenProjectConnection {
    static var saved: OPProfile? {
        let defaults = UserDefaults.standard
        guard let issuer = defaults.string(forKey: "op.issuer"),
              let server = defaults.string(forKey: "op.server"),
              let client = defaults.string(forKey: "op.client") else { return nil }
        return try? OPProfile(issuer: issuer, server: server, client: client)
    }

    static func persist(_ profile: OPProfile?) {
        Preferences.set(profile?.issuer.absoluteString, forKey: "op.issuer")
        Preferences.set(profile?.server.absoluteString, forKey: "op.server")
        Preferences.set(profile?.client, forKey: "op.client")
    }
}

private enum OPEvent: Sendable {
    case verify(String, URL)
    case connected(String, Int?, [OPChoice])
    case page(OPPage)
    case editor(OPDraft)
    case saved(Int)
    case failed(OPError)
}

private final class OPInbox: @unchecked Sendable {
    private let lock = NSLock()
    private var events: [OPEvent] = []
    func put(_ event: OPEvent) { lock.withLock { events.append(event) } }
    func take() -> [OPEvent] { lock.withLock { defer { events.removeAll() }; return events } }
}

final class OpenProjectOverlay: Widget {
    var close: () -> Void = {}
    var open: (URL) -> Void = { _ in }
    var consent: (OpenProjectAgent?) -> Void = { _ in }
    var resetFocus: () -> Void = {}
    var wake: @Sendable () -> Void = {}
    private let renderer: TextRenderer
    private let scrim = RectangleWidget()
    private let card = RectangleWidget()
    private let line = RectangleWidget()
    private let status: Label
    private let issuer: TextField
    private let server: TextField
    private let clientID: TextField
    private let search: TextField
    private let subject: TextField
    private let details: TextField
    private let due: TextField
    private var client: OpenProjectClient?
    private var agent: OpenProjectAgent?
    private var projects: [OPChoice] = []
    private var project: OPChoice?
    var onAccountChange: (String) -> Void = { _ in }
    private(set) var account = "" { didSet { onAccountChange(account) } }
    var serverName: String { client?.profile.server.host ?? "" }
    private(set) var profileURL: URL?
    var canShowMine: Bool { !busy && draft == nil && !account.isEmpty }
    var aiProject: String? { agent?.active == true ? agent?.project.name : nil }

    func showMine() {
        guard canShowMine else { return }
        project = nil
        state = "mine"
        search.text = ""
        saved = nil
        reload(1)
    }
    private var deviceCode = ""
    private var page: OPPage?
    private var offset = 1
    private var state = "all"
    private var sort = "updatedAt"
    private var draft: OPDraft?
    private var reviewing = false
    private var comparing = false
    private var choosingFilter = false
    private var picking: String?
    private var asking = false
    private var saved: Int?
    private var busy = false
    private var frozen = false
    private var saving = false
    private var job: Task<Void, Never>?
    private var inbox = OPInbox()
    private var lastSize = CGSize.zero
    private var content = Widget()

    init(_ renderer: TextRenderer) {
        self.renderer = renderer
        issuer = TextField(textRenderer: renderer, placeholder: "https://sso.example.org/realms/company")
        server = TextField(textRenderer: renderer, placeholder: "https://projects.example.org")
        clientID = TextField(textRenderer: renderer, placeholder: "chillit-ide")
        subject = TextField(textRenderer: renderer, placeholder: "Task subject")
        details = TextField(textRenderer: renderer, placeholder: "Description in Markdown")
        details.isMultiline = true
        due = TextField(textRenderer: renderer, placeholder: "YYYY-MM-DD")
        search = TextField(textRenderer: renderer, placeholder: "Subject or #ID")
        status = Label(renderer, "", size: 12, role: .accent)
        super.init()
        fillConnection(OpenProjectConnection.saved)
        search.onSubmit = { [weak self] _ in self?.reload(1) }
        for item in [scrim, card, line] {
            item.isHitTestVisible = false
            addChild(item)
        }
        card.cornerRadius = 12
        addChild(content)
    }

    private func run(_ action: @escaping @Sendable (@Sendable (OPEvent) -> Void) async throws -> OPEvent) {
        guard !busy else { return }
        busy = true
        status.string = saving ? "Saving…" : "Loading…"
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
        for event in inbox.take() {
            if case let .verify(code, url) = event {
                deviceCode = code
                status.string = "Waiting for Keycloak…"
                render()
                open(url)
                continue
            }
            busy = false
            saving = false
            status.string = ""
            switch event {
            case let .connected(name, id, list):
                profileURL = id.flatMap { client?.profile.server.appendingPathComponent("users/\($0)") }
                account = name
                projects = list
                deviceCode = ""
                if let client { OpenProjectConnection.persist(client.profile) }
                reload(1)
            case .page(let value): page = value
            case .editor(let value): edit(value)
            case .saved(let id):
                if reviewing { agent?.discard() }
                draft = nil
                reviewing = false
                saved = id
                reload(1)
            case .failed(let error):
                if account.isEmpty { disconnect() }
                if error == .uncertain || error == .conflict {
                    frozen = true
                    if reviewing { agent?.discard() }
                }
                status.string = error.rawValue
            case .verify: break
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
        if !busy && draft == nil { status.string = "" }
        render()
    }

    func escape() {
        guard !saving else { return }
        if comparing {
            comparing = false
            if let draft { edit(draft) }
        } else if picking != nil || asking || choosingFilter {
            picking = nil
            asking = false
            choosingFilter = false
            render()
        } else if draft == nil {
            if account.isEmpty { disconnect() }
            close()
        }
    }

    func disconnect() {
        job?.cancel()
        inbox = OPInbox()
        if let client { Task.detached { await client.disconnect() } }
        revokeAI()
        client = nil
        account = ""
        profileURL = nil
        deviceCode = ""
        projects = []
        project = nil
        state = "all"
        sort = "updatedAt"
        offset = 1
        page = nil
        saved = nil
        draft = nil
        asking = false
        reviewing = false
        comparing = false
        choosingFilter = false
        picking = nil
        subject.text = ""
        details.text = ""
        due.text = ""
        search.text = ""
        busy = false
        status.string = ""
        render()
    }

    private func fillConnection(_ profile: OPProfile?) {
        issuer.text = profile?.issuer.absoluteString ?? ""
        server.text = profile?.server.absoluteString ?? ""
        clientID.text = profile?.client ?? ""
    }

    func configure(_ profile: OPProfile?) {
        if let old = client?.profile, let profile,
           old.server == profile.server && old.issuer == profile.issuer && old.client == profile.client { return }
        disconnect()
        fillConnection(profile)
        OpenProjectConnection.persist(profile)
    }

    private func connect() {
        do {
            let profile = try OPProfile(issuer: issuer.text, server: server.text, client: clientID.text)
            let api = OpenProjectClient(profile)
            client = api
            run { post in
                let name = try await api.login { post(.verify($0, $1)) }
                return .connected(name, await api.currentUserID, try await api.projects())
            }
        } catch { status.string = OPError.address.rawValue }
    }

    private func reload(_ number: Int) {
        guard let client, !busy else { return }
        offset = number
        page = nil
        let query = search.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let text = query.hasPrefix("#") ? String(query.dropFirst()) : query
        let projectID = project?.id, filter = state, order = sort
        run { _ in .page(try await client.tasks(project: projectID, text: text, state: filter, page: number, sort: order)) }
    }

    private func edit(_ value: OPDraft) {
        draft = value
        subject.text = value.task.subject
        details.text = value.task.details
        due.text = value.task.due
        frozen = false
        render()
    }

    private func capture() {
        draft?.task.subject = subject.text
        draft?.task.details = details.text
        draft?.task.due = due.text
    }

    private func save() {
        capture()
        guard let draft, let client, !busy, !frozen else { return }
        if reviewing && agent?.draft == nil { status.string = "Draft expired. Request a new proposal."; return }
        saving = true
        run { _ in .saved(try await client.save(draft)) }
    }

    override func touchBegan(at localPoint: CGPoint) -> Bool { true }
    override func layoutSubviews() {
        let palette = ChillPalette.of(theme)
        scrim.frame = bounds
        scrim.color = palette.scrim
        let w = min(account.isEmpty ? 590 : 1120, max(320, bounds.width - 36))
        let h = min(account.isEmpty ? 430 : 730, max(390, bounds.height - 36))
        card.frame = CGRect(x: (bounds.width - w)/2, y: (bounds.height - h)/2, width: w, height: h)
        card.color = palette.overlay
        line.frame = CGRect(x: card.frame.minX, y: card.frame.minY + 54, width: w, height: 1)
        line.color = palette.border
        content.frame = card.frame
        if lastSize != card.frame.size { lastSize = card.frame.size; render() }
        content.layout()
    }

    private func render() {
        setNeedsLayout()
        guard lastSize.width > 0 else { return }
        resetFocus()
        content.removeAllChildren()
        let w = lastSize.width, h = lastSize.height
        func place(_ widget: Widget, _ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat = 30) {
            widget.frame = CGRect(x: x, y: y, width: max(0, width), height: max(0, height))
            content.addChild(widget)
            widget.layout()
        }
        func caption(_ title: String, _ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ role: Label.Role = .secondary, _ size: Float = 12) {
            let label = Label(renderer, title, size: size, role: role)
            label.clipsToBounds = true
            place(label, x, y, width, 22)
        }
        func button(_ title: String, _ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ primary: Bool = false,
                    _ action: @escaping (OpenProjectOverlay) -> Void) {
            let control = PrimaryButton(renderer, title: title, style: primary ? .primary : .secondary) { [weak self] in
                if let self { action(self) }
            }
            control.clipsToBounds = true
            place(control, x, y, width)
        }
        func list(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat,
                  _ items: [(String, String)], _ selected: Int? = nil, _ choose: @escaping (OpenProjectOverlay, Int) -> Void) {
            let rows = VirtualListWidget(itemCount: items.count, rowHeight: 44, rowSpacing: 2) { [weak self] index in
                guard let self, items.indices.contains(index) else { return Widget() }
                return OPRow(self.renderer, items[index], index == selected) { [weak self] in
                    if let self, !self.busy { choose(self, index) }
                }
            }
            place(rows, x, y, width, height)
        }

        caption("OpenProject", 22, 16, 137, .primary, 17)
        caption(account.isEmpty ? "Keycloak" : account + "   /   " + serverName, 161, 17, w - 365)
        if !saving && draft == nil {
            button("Close", w - 92, 12, 72) { panel in
                if panel.account.isEmpty { panel.disconnect() }
                panel.close()
            }
        }
        place(status, 22, h - 36, w - 44, 22)

        if account.isEmpty {
            if busy {
                caption("Enter only the code shown here on your Keycloak page", 28, 84, w - 56, .primary, 15)
                caption(deviceCode, 28, 139, w - 56, .accent, 21)
                caption(client?.profile.issuer.absoluteString ?? "", 28, 184, w - 56)
                caption("Never approve a code someone sent you.", 28, 222, w - 56)
                button("Cancel sign-in", 28, 285, 150) { $0.disconnect() }
            } else {
                for (i, pair) in [("Keycloak issuer", issuer), ("OpenProject URL", server), ("Public client ID", clientID)].enumerated() {
                    let y = CGFloat(i * 67 + 67)
                    caption(pair.0, 26, y, w - 52)
                    place(pair.1, 26, y + 24, w - 52, 34)
                }
                caption("Use trusted company addresses only. OpenProject receives your access token.", 26, 272, w - 52)
                button("Sign in with Keycloak", 26, 315, 193, true) { $0.connect() }
            }
            return
        }
        if busy { caption(saving ? "Validating and saving…" : "Loading OpenProject…", 24, 82, w - 48); return }
        if let value = draft, let api = client {
            let item = comparing ? value.original : value.task
            if let key = picking {
                caption("Choose " + key, 22, 68, w - 160, .primary, 15)
                button("Back", w - 108, 65, 86) { $0.picking = nil; $0.render() }
                var options = value.choices[key] ?? []
                if key == "assignee" { options.insert(OPChoice(0, "Unassigned"), at: 0) }
                let choices = options
                list(20, 106, w - 40, h - 152, choices.map { ($0.name, "#\($0.id)") }) { panel, i in
                    panel.draft?.task.links[key] = choices[i].id == 0 ? nil : choices[i]
                    panel.picking = nil
                    if key == "type", let changed = panel.draft {
                        panel.run { _ in .editor(try await api.prepare(changed)) }
                    } else { panel.render() }
                }
                return
            }
            let title = item.id == 0 ? "New task" : "#\(item.id)"
            let prefix = comparing ? "Original    /    " : reviewing ? "AI draft    /    " : value.writable.isEmpty ? "Read only    /    " : ""
            caption(prefix + item.project.name + "    /    " + title, 22, 67, w - 215, .primary, 15)
            subject.isEnabled = !comparing && value.writable.contains("subject")
            details.isEnabled = !comparing && value.writable.contains("description")
            due.isEnabled = !comparing && value.writable.contains("dueDate")
            if item.id > 0 {
                button("Open in browser", w - 172, 63, 150) { $0.open(api.profile.server.appendingPathComponent("work_packages/\(item.id)")) }
            }
            let left = w > 740 ? w * 0.68 : w * 0.58
            caption("Subject", 22, 104, left - 40)
            place(subject, 22, 130, left - 42, 34)
            caption("Description    /    Markdown", 22, 174, left - 42)
            place(details, 22, 201, left - 42, h - 310)
            let step = min(68, (h - 205) / 5)
            for (i, key) in OPTask.fields.enumerated() {
                let y = 104 + CGFloat(i) * step
                let old = value.original.links[key]?.name ?? "—"
                caption(key.capitalized + (reviewing ? "   ·   was " + old : ""), left, y, w - left - 22)
                let name = item.links[key]?.name ?? "—"
                if !comparing && value.choices[key]?.isEmpty == false {
                    button(name + "  ▾", left, y + 22, w - left - 22) { $0.capture(); $0.picking = key; $0.render() }
                } else { caption(name, left, y + 22, w - left - 22, .primary) }
            }
            caption("Due date" + (reviewing ? "   ·   was " + value.original.due : ""), left, 104 + 4 * step, w - left - 22)
            place(due, left, 126 + 4 * step, w - left - 22)
            if comparing {
                button("Back to proposal", 22, h - 82, 156, true) { $0.escape() }
                return
            }
            if reviewing && item.id > 0 {
                button("View original", 22, h - 82, 138) { panel in
                    panel.capture()
                    panel.comparing = true
                    panel.subject.text = value.original.subject
                    panel.details.text = value.original.details
                    panel.due.text = value.original.due
                    panel.render()
                }
            }
            button(reviewing ? "Discard draft" : "Cancel", w - 305, h - 82, 127) { panel in
                if panel.reviewing { panel.agent?.discard() }
                panel.reviewing = false
                panel.draft = nil
                panel.status.string = ""
                panel.render()
            }
            if !frozen && !value.writable.isEmpty { button(reviewing ? "Apply AI draft" : "Save task", w - 168, h - 82, 146, true) { $0.save() } }
            return
        }
        if asking {
            caption("Allow AI access to " + (project?.name ?? "") + " for 30 minutes?", 24, 85, w - 48, .primary, 16)
            caption("Task data, including descriptions, may be sent to your AI provider and stored in chat history.", 24, 126, w - 48)
            caption("Applies to agent chats in this window. Saving always requires your review.", 24, 154, w - 48)
            button("Cancel", 24, 212, 100) { $0.asking = false; $0.render() }
            button("Allow access", 136, 212, 147, true) { panel in
                guard let client = panel.client, let project = panel.project else { return }
                panel.revokeAI()
                panel.agent = OpenProjectAgent(client: client, project: project)
                panel.consent(panel.agent)
                panel.asking = false
                panel.refreshView()
            }
            return
        }
        guard let api = client else { return }
        let states = ["all","mine","open","closed","overdue","unassigned"]
        if choosingFilter {
            caption("Filter tasks", 22, 68, w - 160, .primary, 15)
            button("Back", w - 108, 65, 86) { $0.escape() }
            let hints = ["Any status", "Assigned to me", "Active tasks", "Completed tasks", "Open and past due", "No assignee"]
            list(20, 106, w - 40, h - 152, states.enumerated().map { ($0.element.capitalized, hints[$0.offset]) },
                 states.firstIndex(of: state)) { panel, i in
                panel.choosingFilter = false
                panel.state = states[i]
                panel.reload(1)
            }
            return
        }
        button("Sign out", w - 194, 12, 94) { $0.disconnect() }
        let side: CGFloat = w > 850 ? 242 : 178
        caption("PROJECTS", 22, 72, side - 32, .muted, 11)
        let all = [OPChoice(0, "All projects")] + projects
        list(14, 104, side - 25, h - 215, all.map { ($0.name, $0.id == 0 ? "All visible tasks" : "Project #\($0.id)") },
             all.firstIndex { $0.id == (project?.id ?? 0) }) { panel, i in
            panel.project = i == 0 ? nil : all[i]
            panel.saved = nil
            panel.reload(1)
        }
        if agent?.active == true {
            button("Disable AI", 16, h - 82, side - 29) { $0.revokeAI(); $0.refreshView() }
        } else if project != nil {
            button("Enable AI…", 16, h - 82, side - 29) { $0.asking = true; $0.render() }
        }
        place(search, side, 68, w - side - 251, 32)
        button("Search", w - 218, 69, 84) { $0.saved = nil; $0.reload(1) }
        if let project {
            button("+ New task", w - 126, 69, 106, true) { panel in
                panel.run { _ in .editor(try await api.prepare(OPDraft(OPTask(project: project)))) }
            }
        }
        button("Filter: " + state.capitalized + " ▾", side, 112, 157) { panel in
            panel.choosingFilter = true
            panel.render()
        }
        button(sort == "updatedAt" ? "Recent first" : "Due date ↑", side + 166, 112, 116) { panel in
            panel.sort = panel.sort == "updatedAt" ? "dueDate" : "updatedAt"
            panel.reload(1)
        }
        if let proposal = agent?.draft {
            button("Review AI draft", w - 171, 112, 151, true) { $0.reviewing = true; $0.edit(proposal) }
        } else if let saved {
            button("Saved #\(saved) ↗", w - 171, 112, 151) { $0.open(api.profile.server.appendingPathComponent("work_packages/\(saved)")) }
        }
        if let page {
            if page.items.isEmpty { caption("No tasks match this view.", side, 166, w - side - 32) }
            let wide = w - side >= 660
            let right = w - 20
            if wide && !page.items.isEmpty {
                caption("TASK", side + 10, 155, 130, .secondary, 11)
                caption("STATUS", right - 365, 155, 110, .secondary, 11)
                caption("ASSIGNEE", right - 245, 155, 130, .secondary, 11)
                caption("DUE DATE", right - 103, 155, 100, .secondary, 11)
            }
            let rows = VirtualListWidget(itemCount: page.items.count, rowHeight: 44, rowSpacing: 2) { [weak self] i in
                let task = page.items[i]
                let info = [task.links["status"]?.name ?? "—", task.links["assignee"]?.name ?? "Unassigned", task.due.isEmpty ? "—" : task.due]
                let detail = wide ? task.project.name : info.joined(separator: "   ·   ")
                guard let self else { return Widget() }
                return OPRow(self.renderer, ("#\(task.id)    " + task.subject, detail), false, columns: wide ? info : []) { [weak self] in
                    self?.run { _ in
                        let task = try await api.task(task.id)
                        return .editor((try? await api.prepare(OPDraft(task))) ?? OPDraft(task))
                    }
                }
            }
            let y: CGFloat = wide ? 182 : 155
            place(rows, side, y, right - side, h - y - 99)
            caption("\(page.total) tasks    /    Page \(offset)", side, h - 77, w - side - 208)
            if offset > 1 { button("Previous", w - 201, h - 82, 92) { $0.reload($0.offset - 1) } }
            if offset * page.size < page.total { button("Next", w - 101, h - 82, 80) { $0.reload($0.offset + 1) } }
        }
        if status.string.isEmpty {
            status.string = agent?.active == true ? "AI access   ·   " + (agent?.project.name ?? "") :
                (project == nil ? "Select a project to create tasks or enable AI." : "AI access is off for this project.")
        }
    }
}

private final class OPRow: Widget {
    private let background = RectangleWidget()
    private let title: Label
    private let subtitle: Label
    private let columns: [Label]
    private let selected: Bool
    private let action: () -> Void
    private var hover = false

    init(_ renderer: TextRenderer, _ text: (String, String), _ selected: Bool, columns values: [String] = [], _ action: @escaping () -> Void) {
        title = Label(renderer, text.0, size: 13, role: .primary)
        subtitle = Label(renderer, text.1, size: 11, role: .secondary)
        columns = values.enumerated().map { Label(renderer, $0.element, size: 12, role: $0.offset == 0 ? .accent : .primary) }
        self.selected = selected
        self.action = action
        super.init()
        clipsToBounds = true
        cursor = .pointingHand
        accessibilityLabel = text.0
        for w in [background, title, subtitle] as [Widget] { w.isHitTestVisible = false; addChild(w) }
        for label in columns { label.isHitTestVisible = false; label.clipsToBounds = true; addChild(label) }
        title.clipsToBounds = true
        subtitle.clipsToBounds = true
    }
    override func layoutSubviews() {
        let palette = ChillPalette.of(theme)
        background.frame = bounds
        background.cornerRadius = 6
        background.color = selected ? palette.selectionActive : (hover ? palette.hover : .zero)
        let width = bounds.width - (columns.isEmpty ? 18 : 385)
        title.frame = CGRect(x: 10, y: 3, width: width, height: 19)
        subtitle.frame = CGRect(x: 10, y: 23, width: width, height: 17)
        for (label, position) in zip(columns, [(365, 112), (245, 132), (103, 96)]) {
            label.frame = CGRect(x: bounds.width - CGFloat(position.0), y: 10, width: CGFloat(position.1), height: 24)
            label.layout()
        }
        title.layout()
        subtitle.layout()
    }
    override var wantsHover: Bool { true }
    override func hoverBegan() { hover = true; setNeedsLayout() }
    override func hoverEnded() { hover = false; setNeedsLayout() }
    override func touchBegan(at localPoint: CGPoint) -> Bool { true }
    override func touchEnded(at localPoint: CGPoint) -> Bool {
        if bounds.contains(localPoint) { action() }
        return true
    }
}
