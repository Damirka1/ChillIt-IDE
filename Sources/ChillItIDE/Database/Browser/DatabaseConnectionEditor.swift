import AlloyApp
import ChillItCore
import Foundation

/// A draft lives separately from saved profiles, including during failed connection attempts.
final class DatabaseConnectionEditor: Widget {
    enum Action { case test, save, connect }

    var onSubmit: (Action, DBProfile, String, Bool) -> Void = { _, _, _, _ in }
    var onChooseFile: (Bool, @escaping (String) -> Void) -> Void = { _, _ in }
    var onInstallDriver: (DBEngine, Bool) -> Void = { _, _ in }
    var onCancel: () -> Void = {}
    var onError: (String) -> Void = { _ in }
    var onFocus: (TextField) -> Void = { _ in }

    let original: DBProfile
    private let renderer: TextRenderer
    private let heading: Label
    private let close = IconButton(.close, accessibility: L("Cancel")) {}
    private let engine: Picker
    private let driverCard = RectangleWidget()
    private let driverBorder = RectangleWidget()
    private let driverInfo: Label
    private let downloadDriver: PrimaryButton
    private let importDriver: PrimaryButton
    private let name: TextField
    private let mode: Picker
    private let path: TextField
    private let browse = IconButton(.folderOpen, accessibility: L("Browse…")) {}
    private let host: TextField
    private let port: TextField
    private let database: TextField
    private let user: TextField
    private let password: TextField
    private let remember: CheckboxWidget
    private let tls: CheckboxWidget
    private let readOnly: CheckboxWidget
    private let timeout: TextField
    private let save: PrimaryButton
    private let test: PrimaryButton
    private let connect: PrimaryButton
    private var labels: [Label] = []
    private enum Row {
        case single(String?, Widget)
        case pair(String, Widget, String, Widget)
        case driverBanner
    }
    private var rows: [Row] = []
    private var downloadingDriver = false
    private var selectedEngine: DBEngine { DBEngine.allCases[engine.selectedIndex] }
    private var createsFile: Bool { selectedEngine == .sqlite && mode.selectedIndex == 1 }

    init(renderer: TextRenderer, profile: DBProfile, editing: Bool, create: Bool) {
        self.renderer = renderer
        original = profile
        let bold = FontRegistry.shared.renderer(for: .custom("semibold")) ?? renderer
        heading = Label(bold, editing ? L("Edit connection") : L("New connection"), size: 13)
        engine = Picker(textRenderer: renderer, label: "", items: DBEngine.allCases.map(\.rawValue),
                        selectedIndex: DBEngine.allCases.firstIndex(of: profile.engine) ?? 0)
        mode = Picker(textRenderer: renderer, label: "", items: [L("Open existing"), L("Create new")],
                      selectedIndex: create ? 1 : 0)
        driverInfo = Label(renderer, "", size: 11.5, role: .secondary)
        driverInfo.wrapsContent = true
        driverInfo.isHitTestVisible = false
        driverCard.isHitTestVisible = false
        driverBorder.isHitTestVisible = false
        downloadDriver = PrimaryButton(renderer, title: L("Download"), icon: "arrow-down") {}
        importDriver = PrimaryButton(renderer, title: L("From file…"), style: .secondary) {}
        func field(_ value: String, _ hint: String = "") -> TextField {
            let input = TextField(textRenderer: renderer, placeholder: hint)
            input.text = value
            input.fontSize = 12
            return input
        }
        func check(_ title: String, _ value: Bool) -> CheckboxWidget {
            let box = CheckboxWidget(textRenderer: renderer, isOn: value)
            box.label = title
            box.boxSize = 15
            return box
        }
        name = field(profile.name, L("Automatic"))
        path = field(profile.path, L("Path to SQLite file"))
        host = field(profile.host)
        port = field(String(profile.port))
        database = field(profile.database)
        user = field(profile.user)
        password = field("", profile.rememberPassword ? L("Use saved password") : "")
        password.inputTraits = .secret
        remember = check(L("Remember password"), profile.rememberPassword)
        tls = check(L("Verify TLS certificate"), profile.tls)
        readOnly = check(L("Read only"), profile.readOnly)
        timeout = field(String(profile.timeout))
        test = PrimaryButton(renderer, title: L("Test connection"), style: .secondary) {}
        save = PrimaryButton(renderer, title: L("Save"), style: .secondary) {}
        connect = PrimaryButton(renderer, title: L("Connect")) {}
        super.init()
        heading.isHitTestVisible = false
        close.onPress = { [weak self] in self?.onCancel() }
        engine.onChange = { [weak self] _ in
            guard let self else { return }
            self.port.text = String(self.selectedEngine.defaultPort)
            self.password.text = ""
            self.rebuild()
        }
        mode.onChange = { [weak self] _ in self?.rebuild() }
        browse.onPress = { [weak self] in self?.chooseFile() }
        downloadDriver.onPress = { [weak self] in
            if let self { self.onInstallDriver(self.selectedEngine, false) }
        }
        importDriver.onPress = { [weak self] in
            if let self { self.onInstallDriver(self.selectedEngine, true) }
        }
        test.onPress = { [weak self] in self?.submit(.test) }
        save.onPress = { [weak self] in self?.submit(.save) }
        connect.onPress = { [weak self] in self?.submit(.connect) }
        for field in [name, path, host, port, database, user, password, timeout] {
            field.onFocusChange = { [weak self, weak field] focused in
                if focused, let field { self?.onFocus(field) }
            }
        }
        rebuild()
    }

    func chooseFile() {
        onChooseFile(createsFile) { [weak self] choice in
            if !choice.isEmpty { self?.path.text = choice }
        }
    }

    func setBusy(_ busy: Bool) {
        for button in [test, connect, save] {
            button.isEnabled = !busy
            button.setNeedsLayout()
        }
    }

    func refreshDriverStatus(downloading: Bool = false) {
        downloadingDriver = downloading
        rebuild()
        setNeedsLayout()
    }

    private func rebuild() {
        rows = [.single(L("Driver"), engine)]
        let pkg = DBDriverPackage(engine: selectedEngine)
        if pkg != nil {
            rows.append(.driverBanner)
        }
        rows.append(.single(L("Name"), name))
        if selectedEngine == .sqlite {
            rows += [.single(L("File"), mode), .single(L("Path"), path), .single(L("Timeout (seconds)"), timeout)]
        } else {
            rows += [
                .pair(L("Host"), host, L("Port"), port),
                .pair(L("Database"), database, L("Timeout (s)"), timeout),
                .single(L("User"), user),
                .single(L("Password"), password),
                .single(nil, remember),
                .single(nil, tls)
            ]
        }
        if !createsFile { rows += [.single(nil, readOnly), .single(nil, test)] }
        connect.title = createsFile ? L("Create") : L("Connect")
        labels.removeAll()
        var widgets: [Widget] = [heading, close, connect]
        if !createsFile { widgets.append(save) }
        func addCaption(_ text: String, for control: Widget) {
            let label = Label(renderer, text, size: 12, role: .secondary)
            label.isHitTestVisible = false
            labels.append(label)
            widgets.append(label)
            control.accessibilityLabel = text
        }
        for row in rows {
            switch row {
            case .driverBanner:
                if let pkg {
                    let size = ByteCountFormatter.string(fromByteCount: Int64(pkg.byteCount), countStyle: .file)
                    if pkg.installed {
                        driverInfo.role = .secondary
                        driverInfo.string = "✓ " + pkg.name
                        widgets.append(driverInfo)
                    } else {
                        driverInfo.role = .secondary
                        driverInfo.string = [pkg.name, size, pkg.license].joined(separator: " · ")
                        downloadDriver.isEnabled = !downloadingDriver
                        importDriver.isEnabled = !downloadingDriver
                        widgets += [driverBorder, driverCard, driverInfo, downloadDriver, importDriver]
                    }
                }
            case .single(let caption, let control):
                if let caption { addCaption(caption, for: control) }
                widgets.append(control)
                if control === path { widgets.append(browse) }
            case .pair(let leftCaption, let leftControl, let rightCaption, let rightControl):
                addCaption(leftCaption, for: leftControl)
                addCaption(rightCaption, for: rightControl)
                widgets += [leftControl, rightControl]
            }
        }
        replaceChildren(widgets)
    }

    private func submit(_ action: Action) {
        func value(_ field: TextField) -> String { field.text.trimmingCharacters(in: .whitespacesAndNewlines) }
        func fail(_ field: TextField, _ message: String) {
            onError(message)
            resolvedInputHandler?.becomeFirstResponder(field)
            field.selectAll()
        }
        var profile = DBProfile(engine: selectedEngine)
        profile.id = original.id
        profile.name = value(name)
        profile.readOnly = !createsFile && readOnly.isOn
        guard let seconds = Int(value(timeout)), (1...3600).contains(seconds) else {
            return fail(timeout, L("Timeout must be 1–3600 seconds."))
        }
        profile.timeout = seconds
        if selectedEngine == .sqlite {
            profile.path = value(path)
            guard !profile.path.isEmpty else { return fail(path, L("Choose a SQLite file.")) }
            if profile.name.isEmpty { profile.name = URL(fileURLWithPath: profile.path).lastPathComponent }
        } else {
            profile.host = value(host)
            guard !profile.host.isEmpty else { return fail(host, L("Enter a host.")) }
            guard let number = Int(value(port)), (1...65535).contains(number) else {
                return fail(port, L("Port must be 1–65535."))
            }
            profile.port = number
            profile.database = value(database)
            profile.user = value(user)
            profile.tls = tls.isOn
            profile.rememberPassword = remember.isOn
            if profile.name.isEmpty {
                profile.name = (profile.database.isEmpty ? selectedEngine.rawValue : profile.database) + " @ " + profile.host
            }
            if original.rememberPassword && password.text.isEmpty &&
                (profile.engine != original.engine || profile.host != original.host || profile.port != original.port ||
                 profile.user != original.user || profile.tls != original.tls) {
                return fail(password, L("Re-enter the password for this connection."))
            }
        }
        onSubmit(action, profile, selectedEngine == .sqlite ? "" : password.text, createsFile)
    }

    private func stackButtons(_ width: CGFloat) -> Bool {
        !createsFile && save.sizeThatFits(.zero).width + connect.sizeThatFits(.zero).width + 32 > width
    }

    override func sizeThatFits(_ proposed: CGSize) -> CGSize {
        let installed = DBDriverPackage(engine: selectedEngine)?.installed ?? true
        let formHeight = rows.reduce(CGFloat(42)) { total, row in
            switch row {
            case .driverBanner: total + (installed ? 24 : 74)
            case .single(nil, _): total + 32
            case .single, .pair: total + 56
            }
        }
        return CGSize(width: proposed.width, height: formHeight + (stackButtons(proposed.width) ? 84 : 48))
    }

    override func layoutSubviews() {
        let w = max(0, bounds.width - 24)
        let palette = ChillPalette.of(theme)
        func place(_ widget: Widget, _ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat) {
            widget.frame = CGRect(x: x, y: y, width: max(0, width), height: height)
            widget.layout()
        }
        place(heading, 12, 5, w - 30, 28)
        place(close, w - 16, 5, 28, 28)
        var y: CGFloat = 42
        var captions = labels.makeIterator()
        for row in rows {
            switch row {
            case .driverBanner:
                let installed = DBDriverPackage(engine: selectedEngine)?.installed ?? true
                if installed {
                    place(driverInfo, 12, y, w, 18)
                    y += 24
                } else {
                    let cardH: CGFloat = 66
                    driverBorder.cornerRadius = 7
                    driverBorder.color = palette.border
                    place(driverBorder, 12, y, w, cardH)
                    driverCard.cornerRadius = 6
                    driverCard.color = palette.islandAlt
                    place(driverCard, 13, y + 1, w - 2, cardH - 2)
                    place(driverInfo, 20, y + 7, w - 16, 18)
                    let btnW = max(0, (w - 22) / 2)
                    place(downloadDriver, 20, y + 31, btnW, 26)
                    place(importDriver, 20 + btnW + 6, y + 31, btnW, 26)
                    y += cardH + 8
                }
            case .single(let caption, let control):
                if caption != nil, let label = captions.next() {
                    place(label, 12, y, w, 18)
                    y += 19
                }
                if control === path { place(browse, w - 16, y, 28, 28) }
                if let box = control as? CheckboxWidget { box.tint = palette.accent }
                place(control, 12, y, control === path ? w - 34 : w, 28)
                y += caption == nil ? 32 : 37
            case .pair(_, let leftControl, _, let rightControl):
                let rightW = min(84, max(64, w * 0.28))
                let leftW = max(0, w - rightW - 8)
                if let leftLabel = captions.next() { place(leftLabel, 12, y, leftW, 18) }
                if let rightLabel = captions.next() { place(rightLabel, 12 + leftW + 8, y, rightW, 18) }
                y += 19
                place(leftControl, 12, y, leftW, 28)
                place(rightControl, 12 + leftW + 8, y, rightW, 28)
                y += 37
            }
        }
        y += 4
        var left: CGFloat = 12
        if !createsFile {
            if stackButtons(bounds.width) {
                place(save, left, y, w, 28)
                y += 36
            } else {
                let width = max(save.sizeThatFits(.zero).width, min((w - 8) / 2, w - connect.sizeThatFits(.zero).width - 8))
                place(save, left, y, width, 28)
                left += width + 8
            }
        }
        place(connect, left, y, w + 12 - left, 28)
    }
}
