import AlloyApp
import ChillItCore
import Foundation

/// Saved profiles contain no credentials. The browser connection is used for metadata only.
@MainActor
final class DatabaseWorkspace {
    typealias Menu = (CGPoint, CGFloat, [DropdownMenuOverlay.Item]) -> Void
    private static let key = "database.profiles.v1"
    private let secrets = SystemSecretStore(service: "ChillIt IDE Database")
    private let pane: DatabasePane
    private let renderer: TextRenderer
    let events: DatabaseEvents
    private var profiles: [DBProfile]
    private var tables: [String: [DBTable]] = [:]
    private var passwords: [String: String] = [:]
    private var busy = Set<String>()
    private var downloadHandle: DBDriverInstallHandle?
    private(set) var consoles: [String: SQLConsolePane] = [:]
    private var serial = 0
    var openTab: (String, String, SQLConsolePane) -> Void = { _,_,_ in }
    var closeTab: (String) -> Void = { _ in }
    var notify: (String) -> Void = { _ in }
    var pickFile: () -> String? = { nil }
    var showMenu: Menu = { _,_,_ in }
    var askAI: (String) -> Void = { _ in }
    var copy: (String) -> Void = { _ in }
    var export: (String, Data, @escaping () -> Void) -> Void = { _,_,_ in }
    var focus: (CodeEditorWidget) -> Void = { _ in }

    init(pane: DatabasePane, renderer: TextRenderer, wake: @escaping @Sendable () -> Void) {
        self.pane = pane
        self.renderer = renderer
        events = DatabaseEvents(wake: wake)
        profiles = UserDefaults.standard.data(forKey: Self.key).flatMap { try? JSONDecoder().decode([DBProfile].self, from: $0) } ?? []
        pane.onConnect = { [weak self] in self?.connect($0, password: $1, create: $2, test: $3) }
        pane.onSave = { [weak self] in self?.connect($0, password: $1, saveOnly: true) }
        pane.onDisconnect = { [weak self] in self?.disconnect($0) }
        pane.onRefresh = { [weak self] in self?.refresh($0) }
        pane.onDelete = { [weak self] in self?.disconnect($0, delete: true) }
        pane.onConsole = { [weak self] in self?.open($0) }
        pane.onTable = { [weak self] in self?.open($0, table: $1) }
        pane.onSQL = { [weak self] in self?.open($0, sql: $1) }
        pane.onAI = { [weak self] profile, table in
            self?.askAI(DatabaseAIAction.generate.draft(engine: profile.engine, table: table, sql: "", error: nil))
        }
        pane.onInstallDriver = { [weak self] engine, fromFile in
            guard let self else { return }
            if fromFile {
                if let path = self.pickFile() {
                    self.installDriver(engine: engine, from: URL(fileURLWithPath: path))
                }
            } else {
                self.installDriver(engine: engine, from: nil)
            }
        }
        pane.onCancelDownload = { [weak self] in
            self?.downloadHandle?.cancel()
        }
        pane.presentMenu = { [weak self] in self?.showMenu($0, $1, $2) }
        update("")
    }

    private func update(_ message: String) {
        pane.update(profiles: profiles, tables: tables, busy: busy, message: message)
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(profiles) { Preferences.set(data, forKey: Self.key) }
    }

    private func disconnect(_ profile: DBProfile, delete: Bool = false) {
        let id = profile.id
        guard !busy.contains(id) else { return }
        let related = consoles.filter { $0.value.profile.id == id }
        guard !related.values.contains(where: { $0.protected }) else {
            update(L("Finish running queries, save SQL and resolve pending changes first."))
            return
        }
        for key in related.keys { closeTab(key) }
        tables[id] = nil
        passwords[id] = nil
        if delete {
            profiles.removeAll { $0.id == id }
            if !Preferences.isReadOnly { secrets.delete(id) }
            persist()
        }
        update("")
    }

    private func installDriver(engine: DBEngine, from url: URL?, profileID: String? = nil, then: (() -> Void)? = nil) {
        guard let package = DBDriverPackage(engine: engine), downloadHandle == nil else { return }
        if let profileID { guard busy.insert(profileID).inserted else { return } }
        let handle = DBDriverInstallHandle()
        downloadHandle = handle
        let totalText = ByteCountFormatter.string(fromByteCount: Int64(package.byteCount), countStyle: .file)
        pane.setDownloadProgress(0, message: L("Downloading") + " " + package.name + " (0 / " + totalText + ")…")
        let events = self.events
        let report: @Sendable (Double, String) -> Void = { [weak self] fraction, label in
            events.post { self?.pane.setDownloadProgress(fraction, message: label) }
        }
        events.background({
            try package.install(from: url, handle: handle) { progress in
                let pct = Int((progress.fraction * 100).rounded())
                let got = ByteCountFormatter.string(fromByteCount: progress.received, countStyle: .file)
                let label = L("Downloading") + " \(package.name)… \(pct)% (\(got) / \(totalText))"
                report(progress.fraction, label)
            }
        }) { [weak self] result in
            guard let self else { return }
            self.downloadHandle = nil
            if let profileID { self.busy.remove(profileID) }
            switch result {
            case .failure(let error):
                let text = error is CancellationError ? L("Cancelled") : error.localizedDescription
                self.pane.setDownloadProgress(nil, message: text)
            case .success:
                self.pane.setDownloadProgress(nil, message: L("Driver installed"))
                then?()
            }
        }
    }

    private func connect(_ profile: DBProfile, password: String, create: Bool = false,
                         test: Bool = false, saveOnly: Bool = false) {
        let id = profile.id
        guard !busy.contains(id) else { return }
        if !test, let existing = profiles.first(where: { $0.id == id }), existing != profile || !password.isEmpty,
           consoles.values.contains(where: { $0.profile.id == id }) {
            update(L("Close the SQL tabs for this connection before editing it."))
            return
        }
        if !saveOnly, let package = DBDriverPackage(engine: profile.engine), !package.installed {
            let frame = pane.absoluteFrame
            let install: (URL?) -> Void = { [weak self] url in
                self?.installDriver(engine: profile.engine, from: url, profileID: id) { [weak self] in
                    self?.connect(profile, password: password, create: create, test: test)
                }
            }
            let size = ByteCountFormatter.string(fromByteCount: Int64(package.byteCount), countStyle: .file)
            showMenu(CGPoint(x: frame.minX, y: frame.minY + 20), 360, [
                .action(title: package.name, enabled: false) {},
                .action(title: [package.url.host ?? "", size, package.license].joined(separator: " · "), enabled: false) {},
                .action(icon: .arrowDown, title: L("Download driver and continue")) { install(nil) },
                .action(icon: .folder, title: L("Install from file…")) { [weak self] in
                    if let path = self?.pickFile() { install(URL(fileURLWithPath: path)) }
                },
                .action(icon: .close, title: L("Cancel")) {}
            ])
            return
        }
        let previous = profiles.first { $0.id == id }
        let sameTarget = previous.map {
            $0.engine == profile.engine && $0.host == profile.host && $0.port == profile.port
                && $0.user == profile.user && $0.database == profile.database && $0.tls == profile.tls
        } ?? false
        let cached = sameTarget ? passwords[id] : nil
        let allowStore = !Preferences.isReadOnly
        busy.insert(id)
        update(saveOnly ? L("Saving…") : L("Connecting…"))
        events.background({ [secrets] in
            var secret = password
            if password.isEmpty && sameTarget {
                secret = cached ?? ((previous?.rememberPassword == true && allowStore) ? secrets.load(id) : nil) ?? ""
            }
            var catalog: [DBTable]?
            if !saveOnly {
                let db = try DBConnection(profile: profile, password: secret, create: create)
                defer { db.close() }
                if !test { catalog = try db.tables() }
            }
            var saved = profile
            if !test && allowStore {
                if profile.rememberPassword && !secret.isEmpty {
                    saved.rememberPassword = secrets.save(secret, id)
                } else {
                    saved.rememberPassword = false
                    if previous?.rememberPassword == true { secrets.delete(id) }
                }
            }
            return (saved, secret, catalog)
        }) { [weak self] result in
            guard let self else { return }
            self.busy.remove(id)
            switch result {
            case .failure(let error): self.update(error.localizedDescription)
            case .success(let (saved, secret, catalog)):
                if test { self.update(L("Connection successful")); return }
                if let index = self.profiles.firstIndex(where: { $0.id == id }) { self.profiles[index] = saved }
                else { self.profiles.append(saved) }
                self.persist()
                self.passwords[id] = secret
                self.tables[id] = catalog
                self.update(profile.rememberPassword && !saved.rememberPassword
                    ? L("Password was not saved.") : (saveOnly ? L("Saved") : L("Connected")))
                self.pane.didConnect(id)
            }
        }
    }

    private func refresh(_ profile: DBProfile) {
        guard tables[profile.id] != nil else { return }
        connect(profile, password: "")
    }

    func connections() -> [DBProfile] { profiles.filter { tables[$0.id] != nil } }

    func open(_ profile: DBProfile, sql: String = "", table: DBTable? = nil) {
        guard tables[profile.id] != nil else { return }
        serial += 1
        let id = "database:" + UUID().uuidString
        let worker = DatabaseWorker(profile: profile, password: passwords[profile.id] ?? "", events: events)
        let console = SQLConsolePane(renderer: renderer, worker: worker, sql: sql, table: table)
        console.presentMenu = showMenu
        console.grid.onCopy = copy
        console.grid.onExport = { [weak self] name, data in self?.export(name, data, {}) }
        console.onSave = { [weak self] text, done in self?.export("query.sql", Data(text.utf8), done) }
        console.onAI = askAI
        console.onFocus = focus
        console.catalog = { [weak self] in self?.tables[profile.id] ?? [] }
        console.onSchemaChange = { [weak self] in self?.refresh(profile) }
        consoles[id] = console
        console.submit = { [weak self] request in
            worker.submit(request) { [weak self] reply in self?.consoles[id]?.finish(reply) }
        }
        let title = table?.name ?? L("SQL Console") + " \(serial)"
        openTab(id, title + " · " + profile.name, console)
        if table != nil { console.loadTable() }
    }

    func remove(_ id: String) { consoles.removeValue(forKey: id)?.worker.close() }
    func shutdown() {
        downloadHandle?.cancel()
        downloadHandle = nil
        for console in consoles.values { console.worker.close() }
        consoles.removeAll()
        passwords.removeAll()
    }
}
