import AlloyApp
import ChillItCore
import Foundation
import Synchronization

/// Android tool window: the screen of an emulator or a phone, and the device's files.
final class AndroidPane: Widget {
    enum Tab: Int { case screen, files }

    /// Opens the device menu under the given window position.
    var onSelectDevice: (_ x: CGFloat, _ y: CGFloat) -> Void = { _, _ in }
    var onMenu: (CGPoint, [DropdownMenuOverlay.Item]) -> Void = { _, _ in }
    /// Title, message, name of the action, action.
    var onConfirm: (String, String, String, @escaping () -> Void) -> Void = { _, _, _, _ in }
    var onAskName: (String, @escaping (String) -> Void) -> Void = { _, _ in }
    var onMessage: (String) -> Void = { _ in }
    var onDevicesChanged: () -> Void = {}
    var pickFile: () -> String? = { nil }
    var pickFolder: () -> String? = { nil }
    /// Wakes the window from a background thread.
    var wake: @Sendable () -> Void {
        get { { [wakeTargets] in wakeTargets.wake() } }
        set { wakeTargets.setMain(newValue) }
    }
    private let wakeTargets = WakeTargets()

    var graphics: (any GfxDevice)?
    var sdk: AndroidSDK?
    /// Emulators started here have no window of their own.
    var hidesEmulator = true
    /// The screen is read only while somebody can see it.
    var isShown = false { didSet { if isShown != oldValue { sync() } } }
    /// Opens a window for the detached screen; nil where the program has only one window.
    var openWindow: ((AlloyWindowConfiguration, AlloyWindowHandlers) -> AlloyAppContext?)? { didSet { screenPanel.canDetach = openWindow != nil } }
    /// The window the screen was moved to.
    private(set) var screenWindow: AlloyAppContext?
    var isDetached: Bool { screenWindow != nil }
    private(set) var device: AndroidDevice?
    private(set) var tab: Tab = .screen

    private enum Link: Equatable { case none, connecting(String), live, failed(String) }

    private enum Event: Sendable {
        case screen(UUID, AndroidScreen.Event)
        case listed(UUID, String, Result<[AndroidFile], any Error>)
        case worked(UUID, String?, (any Error)?)
        case message(String)
        case devices
    }

    private final class Inbox: Sendable {
        private let events = Mutex<[Event]>([])
        func post(_ event: Event) { events.withLock { $0.append(event) } }
        func take() -> [Event] { events.withLock { events in defer { events = [] }; return events } }
    }

    private let renderer: TextRenderer
    private let inbox = Inbox()
    private let tabs: PaneTabs
    private let devicePill: RunConfigPill
    private let divider = Surface(.divider)

    // Screen
    let screenPanel: DeviceScreenPanel
    var screenView: DeviceScreenView { screenPanel.view }
    private var message: Label { screenPanel.message }
    private var startButton: PrimaryButton { screenPanel.startButton }
    private let detachedNote: Label
    private let attachButton: PrimaryButton
    private var screen: AndroidScreen?
    private var screenID = UUID()
    private var link: Link = .none { didSet { if link != oldValue { showLink() } } }
    private var watcher: AndroidDeviceWatcher?

    // Files
    private let upButton = IconButton(.arrowUp, glyph: "arrow-up-folder", side: 26, accessibility: L("Parent Folder")) {}
    private let pathLabel: Label
    private let newFolderButton = IconButton(.plus, glyph: "new-folder", side: 26, accessibility: L("New Folder on Device")) {}
    private let uploadButton = IconButton(.arrowUp, glyph: "push", side: 26, accessibility: L("Copy to Device")) {}
    private let downloadButton = IconButton(.arrowDown, glyph: "pull", side: 26, accessibility: L("Copy to Computer")) {}
    private let refreshButton = IconButton(.refresh, side: 26, accessibility: L("Refresh Files")) {}
    private let list: VirtualListWidget
    private let filesMessage: Label
    private let dropFill = RectangleWidget()
    private var isDropTarget = false { didSet { if isDropTarget != oldValue { setNeedsLayout() } } }
    /// What `upload` was asked to copy while the device already has files of that name.
    private var pendingUpload: (paths: [String], folder: String)?
    private(set) var path = AndroidFiles.home
    private(set) var files: [AndroidFile] = []
    private(set) var selectedFile: String?
    private var listing: UUID?
    private var work: UUID?
    private let queue = DispatchQueue(label: "ChillItIDE.androidFiles")

    init(renderer: TextRenderer) {
        self.renderer = renderer
        tabs = PaneTabs(renderer: renderer, titles: [L("Screen"), L("Files")])
        devicePill = RunConfigPill(label: Label(renderer, "", size: 12), purpose: L("Device"))
        screenPanel = DeviceScreenPanel(renderer: renderer)
        detachedNote = Label(renderer, L("The screen is in its own window"), size: 12, role: .muted)
        attachButton = PrimaryButton(renderer, title: L("Return It Here"), style: .secondary) {}
        pathLabel = Label(renderer, "", size: 12, role: .secondary)
        filesMessage = Label(renderer, "", size: 12, role: .muted)
        filesMessage.wrapsContent = true
        list = VirtualListWidget(itemCount: 0, rowHeight: 26, rowSpacing: 0) { _ in Widget() }
        super.init()
        clipsToBounds = true
        for widget in [divider, detachedNote, pathLabel, filesMessage, dropFill] as [Widget] { widget.isHitTestVisible = false }
        for widget in [tabs, devicePill, divider] as [Widget] { addChild(widget) }

        tabs.onSelect = { [weak self] index in self?.show(Tab(rawValue: index) ?? .screen) }
        devicePill.onPress = { [weak self] in
            guard let self else { return }
            let frame = self.devicePill.absoluteFrame
            self.onSelectDevice(frame.minX, frame.maxY + 2)
        }
        startButton.onPress = { [weak self] in self?.connect() }
        for (button, code) in zip(screenPanel.keys, [AndroidKey.back, AndroidKey.home, AndroidKey.overview, AndroidKey.volumeDown, AndroidKey.volumeUp]) {
            button.onPress = { [weak self] in self?.screen?.input?.key(code) }
        }
        screenPanel.keys[5].onPress = { [weak self] in
            guard let self, let device = self.device, let sdk = self.sdk else { return }
            self.queue.async { AndroidEmulator.rotate(device, sdk: sdk) }
        }
        screenPanel.keys[6].onPress = { [weak self] in self?.screen?.input?.key(AndroidKey.power) }
        screenView.input = { [weak self] in self?.screen?.input }
        screenView.onMessage = { [weak self] in self?.onMessage($0) }
        screenPanel.onWindowButton = { [weak self] in
            guard let self else { return }
            if self.isDetached { self.attach() } else { self.detach() }
        }
        screenPanel.acceptsFiles = { [weak self] in self?.device?.state == .ready }
        screenPanel.onFiles = { [weak self] in self?.dropOnScreen($0) }
        attachButton.onPress = { [weak self] in self?.attach() }

        upButton.onPress = { [weak self] in
            guard let self else { return }
            self.open(AndroidFiles.parent(of: self.path))
        }
        refreshButton.onPress = { [weak self] in self?.reloadFiles() }
        newFolderButton.onPress = { [weak self] in
            guard let self else { return }
            let folder = self.path
            self.onAskName(L("New Folder on \(self.device?.title ?? "Device")")) { [weak self] name in
                self?.perform(L("Creating \(name)…"), done: nil) { try $0.makeFolder(AndroidFiles.join(folder, name)) }
            }
        }
        uploadButton.onPress = { [weak self] in
            guard let self else { return }
            let frame = self.uploadButton.absoluteFrame
            self.onMenu(CGPoint(x: frame.minX, y: frame.maxY + 2), [
                .action(icon: .file, title: L("Copy File to Device…")) { [weak self] in self?.pickFile().map { self?.upload([$0]) } },
                .action(icon: .folder, title: L("Copy Folder to Device…")) { [weak self] in self?.pickFolder().map { self?.upload([$0]) } }
            ])
        }
        downloadButton.onPress = { [weak self] in
            guard let self, let name = self.selectedFile else { return }
            self.download(name)
        }
        show(.screen, force: true)
        showDevice()
    }

    // MARK: - Device

    func setDevice(_ device: AndroidDevice?, isKnown: Bool) {
        let old = self.device
        self.device = device
        if old?.id != device?.id {
            disconnect()
            files = []
            path = AndroidFiles.home
            selectedFile = nil
            listing = nil
        } else if old?.state != device?.state {
            // An emulator that was switched off ends its stream; that is no failure.
            if device?.state == .off || device == nil { disconnect() }
            else if case .failed = link { link = .none }
        }
        if old?.title != device?.title { screenWindow?.setTitle(device?.title ?? "Android") }
        guard old != device || !isKnown || message.string.isEmpty else { return }
        showDevice(isKnown: isKnown)
        sync()
    }

    private func showDevice(isKnown: Bool = true) {
        devicePill.title = device?.title ?? (isKnown ? L("No devices") : L("Devices…"))
        devicePill.isActive = device?.state == .ready
        reloadRows()
        showLink()
    }

    /// Follows what is visible: a device that is on connects by itself, one that is off waits for Start.
    private func sync() {
        let isActive = isShown || isDetached
        if isActive, watcher == nil, let sdk {
            watcher = AndroidDeviceWatcher(sdk: sdk) { [inbox, wake] in
                inbox.post(.devices)
                wake()
            }
        } else if !isActive {
            watcher?.stop()
            watcher = nil
        }
        if isShown, tab == .files, files.isEmpty, listing == nil { reloadFiles() }
        guard isDetached || (isShown && tab == .screen) else {
            if screen != nil { disconnect() }
            return
        }
        if screen == nil, link == .none, device?.state == .ready { connect() }
    }

    /// Shows the device's screen, turning a virtual device on first.
    func connect() {
        guard let sdk, let device, device.isUsable || device.avd != nil, screen == nil else { return }
        let id = UUID()
        screenID = id
        link = .connecting(device.state == .off ? L("Starting \(device.title)…") : L("Connecting to \(device.title)…"))
        let screen = AndroidScreen(deviceID: device.id, sdk: sdk, hidesEmulator: hidesEmulator) { [inbox, wake] event in
            inbox.post(.screen(id, event))
            wake()
        }
        self.screen = screen
        screen.start()
    }

    func disconnect() {
        screen?.stop()
        screen = nil
        screenID = UUID()
        screenView.clear()
        link = .none
    }

    // MARK: - Own window

    /// Moves the screen out of the panel into a window of its own.
    func detach() {
        guard let openWindow, !isDetached else { return }
        let size = screenView.deviceSize
        let ratio = size.width > 0 && size.height > 0 ? Double(size.width) / Double(size.height) : 0.45
        let height = ratio > 1 ? 460.0 : 820, width = max(320, (height - 58) * ratio + 16)
        let palette = ChillPalette.of(theme), isDark = palette.island == ChillPalette.dark.island
        let root = DeviceWindowRoot()
        root.themeOverride = palette.widgetTheme
        let window = openWindow(
            .init(title: device?.title ?? "Android", initialWidth: Int(width), initialHeight: Int(height), minimumWidth: 240,
                  darkTitleBar: isDark, clearColor: palette.clearColor, redrawPolicy: .onDemand),
            .init(buildRoot: { [screenPanel] _ in
                screenPanel.removeFromParent()
                root.addChild(screenPanel)
                return root
            }, onFrame: { [weak self] _, _ in self?.tick() }, onClose: { [weak self] in self?.screenWindowClosed() }))
        guard let window else {
            show(tab, force: true)
            return
        }
        screenWindow = window
        wakeTargets.setWindow { [weak window] in window?.wakeFromBackground() }
        window.inputHandler.globalKeyInterceptor = { [weak window] event in
            guard event.phase == .down, event.modifiers == .primary, event.physicalKey == .character("w") else { return false }
            window?.closeWindow()
            return true
        }
        screenPanel.isDetached = true
        show(tab, force: true)
    }

    /// Closes the screen's window, which brings the screen back.
    func attach() { screenWindow?.closeWindow() }

    private func screenWindowClosed() {
        wakeTargets.setWindow(nil)
        screenWindow = nil
        screenPanel.removeFromParent()
        screenPanel.isDetached = false
        show(tab, force: true)
    }

    func updateTheme(_ palette: ChillPalette, isDark: Bool) {
        guard let screenWindow else { return }
        screenWindow.root?.themeOverride = palette.widgetTheme
        screenWindow.renderer.clearColor = palette.clearColor
        screenWindow.setDarkTitleBar(isDark)
    }

    func shutdown() {
        attach()
        isShown = false
        disconnect()
    }

    /// Takes what background threads reported; called on every frame of the window.
    func tick() {
        for event in inbox.take() {
            switch event {
            case .devices: onDevicesChanged()
            case .screen(let id, let event):
                guard id == screenID else { continue }
                switch event {
                case .status(let text): link = .connecting(text)
                case .connected(let width, let height): screenView.deviceSize = (width, height)
                case .frame:
                    if let graphics, let frame = screen?.takeFrame() {
                        screenView.show(frame, device: graphics)
                        link = .live
                    }
                case .failed(let text):
                    disconnect()
                    link = .failed(text)
                    onDevicesChanged()
                }
            case .listed(let id, let path, let result):
                guard id == listing else { continue }
                listing = nil
                switch result {
                case .success(let files):
                    self.path = path
                    self.files = files
                    if let selected = selectedFile, !files.contains(where: { $0.name == selected }) { selectedFile = nil }
                    filesMessage.string = files.isEmpty ? L("This folder is empty") : ""
                case .failure(let error):
                    // The folder that was open stays open.
                    if files.isEmpty { filesMessage.string = error.localizedDescription } else { onMessage(error.localizedDescription) }
                }
                reloadRows()
            case .worked(let id, let done, let error):
                guard id == work else { continue }
                work = nil
                if let conflict = error as? AndroidFiles.Conflict, let upload = pendingUpload {
                    askToReplace(conflict.names, upload.paths, in: upload.folder)
                } else if let error { onMessage(error.localizedDescription) } else if let done { onMessage(done) }
                pendingUpload = nil
                reloadFiles()
            case .message(let text): onMessage(text)
            }
        }
    }

    private func showLink() {
        switch link {
        case .none:
            switch device?.state {
            case .off: message.string = L("\(device?.title ?? "") is off")
            case .unauthorized: message.string = L("Allow USB debugging on the phone's screen")
            case .offline: message.string = L("\(device?.title ?? "") is offline")
            case .ready: message.string = ""
            case nil:
                message.string = sdk == nil ? L("Android SDK not found. Set its folder in Settings → SDKs.")
                    : L("Connect a phone with USB debugging on, or create a virtual device in Android Studio.")
            }
            startButton.title = L("Start")
        case .connecting(let text): message.string = text
        case .live: message.string = ""
        case .failed(let text):
            message.string = text
            startButton.title = L("Retry")
        }
        screenPanel.isLive = link == .live
        screenPanel.showsStart = showsStart
        screenPanel.canRotate = device?.avd != nil
        screenPanel.setNeedsLayout()
        setNeedsLayout()
    }

    private var showsStart: Bool {
        if case .failed = link { return device != nil }
        return link == .none && device?.state == .off
    }

    // MARK: - Tabs

    func show(_ next: Tab, force: Bool = false) {
        guard next != tab || force else { return }
        tab = next
        tabs.selectedIndex = next.rawValue
        let fileWidgets = [upButton, pathLabel, newFolderButton, uploadButton, downloadButton, refreshButton, list, filesMessage, dropFill] as [Widget]
        let noteWidgets = [detachedNote, attachButton] as [Widget]
        for widget in fileWidgets + noteWidgets { widget.removeFromParent() }
        if !isDetached { screenPanel.removeFromParent() }
        for widget in next == .files ? fileWidgets : isDetached ? noteWidgets : [screenPanel] { addChild(widget) }
        sync()
        setNeedsLayout()
    }

    // MARK: - Files

    private func reloadFiles() { open(path) }

    func open(_ path: String) {
        guard let sdk, let device, device.state == .ready else {
            files = []
            filesMessage.string = device.map { L("\($0.title) is not running") } ?? L("No device")
            reloadRows()
            return
        }
        let id = UUID()
        listing = id
        if files.isEmpty { filesMessage.string = L("Reading files…") }
        let files = AndroidFiles(sdk: sdk, deviceID: device.id)
        queue.async { [inbox, wake] in
            inbox.post(.listed(id, path, Result { try files.list(path) }))
            wake()
        }
        setNeedsLayout()
    }

    private func perform(_ title: String, done: String?, _ body: @escaping @Sendable (AndroidFiles) throws -> Void) {
        guard let sdk, let device, device.state == .ready else { return }
        guard work == nil else {
            onMessage(L("Wait until the current copy is done"))
            return
        }
        let id = UUID()
        work = id
        onMessage(title)
        let files = AndroidFiles(sdk: sdk, deviceID: device.id)
        queue.async { [inbox, wake] in
            let error: (any Error)?
            do { try body(files); error = nil } catch let failure { error = failure }
            inbox.post(.worked(id, done, error))
            wake()
        }
    }

    /// Copies files and folders into `folder`, by default the open one; asks before replacing anything.
    func upload(_ paths: [String], to folder: String? = nil, replacing: Bool = false) {
        guard !paths.isEmpty, work == nil || device?.state != .ready else {
            if work != nil { onMessage(L("Wait until the current copy is done")) }
            return
        }
        let urls = paths.map { URL(fileURLWithPath: $0) }, folder = folder ?? path
        let what = urls.count == 1 ? urls[0].lastPathComponent : L("\(urls.count) items")
        pendingUpload = (paths, folder)
        perform(L("Copying \(what) to the device…"), done: L("\(what) copied to \(folder)")) { try $0.push(urls, to: folder, replacing: replacing) }
    }

    private func askToReplace(_ names: [String], _ paths: [String], in folder: String) {
        let what = names.count == 1 ? names[0] : L("\(names.count) items")
        let list = names.prefix(5).joined(separator: ", ") + (names.count > 5 ? "…" : "")
        onConfirm(L("Replace \(what) on \(device?.title ?? "the device")?"), L("\(folder) already has \(list)."), L("Replace")) { [weak self] in
            self?.upload(paths, to: folder, replacing: true)
        }
    }

    /// Files dropped on the picture of the device: apps are installed, the rest goes to Download.
    private func dropOnScreen(_ paths: [String]) {
        let apps = paths.filter { $0.lowercased().hasSuffix(".apk") }
        guard !apps.isEmpty else {
            upload(paths, to: "/sdcard/Download")
            return
        }
        let urls = apps.map { URL(fileURLWithPath: $0) }
        let what = urls.count == 1 ? urls[0].lastPathComponent : L("\(urls.count) apps")
        let others = paths.count - apps.count
        perform(L("Installing \(what)…"), done: L("\(what) installed") + (others > 0 ? L("; drop the other files separately") : "")) { files in
            for url in urls { try files.install(url) }
        }
    }

    // MARK: - Files dropped from other programs

    override func fileDragMoved(to point: CGPoint) -> Bool {
        guard tab == .files, device?.state == .ready, list.frame.contains(point) || filesMessage.frame.contains(point) else { return false }
        isDropTarget = true
        return true
    }

    override func fileDragEnded() { isDropTarget = false }

    override func filesDropped(_ paths: [String], at point: CGPoint) -> Bool {
        guard tab == .files, device?.state == .ready, point.y > 36 else { return false }
        upload(paths)
        return true
    }

    /// Hands a file of the device to the program it is dropped on.
    private func dragOut(_ file: AndroidFile, from row: Widget) {
        guard let sdk, let device, device.state == .ready else { return }
        let files = AndroidFiles(sdk: sdk, deviceID: device.id), source = AndroidFiles.join(path, file.name)
        row.resolvedInputHandler?.beginFileDrag([UIFilePromise(name: file.name, isDirectory: file.isDirectory) { [inbox, wake] target in
            defer { wake() }
            inbox.post(.message(L("Copying \(file.name)…")))
            wake()
            do {
                try files.pull(source, to: target)
                inbox.post(.message(L("\(target.lastPathComponent) copied to \(WorkspacePaths.display(target.deletingLastPathComponent()))")))
            } catch {
                inbox.post(.message(error.localizedDescription))
                throw error
            }
        }])
    }

    private func download(_ name: String) {
        guard let folder = pickFolder() else { return }
        let source = AndroidFiles.join(path, name)
        perform(L("Copying \(name)…"), done: L("\(name) copied to \(folder)")) { try $0.pull(source, to: URL(fileURLWithPath: folder)) }
    }

    private func delete(_ name: String) {
        let target = AndroidFiles.join(path, name)
        onConfirm(L("Delete \(name) from \(device?.title ?? "the device")?"), L("\(target) is deleted for good: Android has no trash here."), L("Delete")) { [weak self] in
            self?.perform(L("Deleting \(name)…"), done: L("\(name) deleted")) { try $0.delete(target) }
        }
    }

    private func reloadRows() {
        pathLabel.string = path
        let files = files, selected = selectedFile
        list.reloadData(itemCount: files.count) { [weak self] index in
            guard let self, files.indices.contains(index) else { return Widget() }
            let file = files[index]
            let row = DeviceFileRow(renderer: self.renderer, file: file, isSelected: file.name == selected)
            row.onTap = { [weak self] clicks in
                guard let self else { return }
                if clicks > 1, file.isDirectory {
                    self.open(AndroidFiles.join(self.path, file.name))
                } else {
                    self.selectedFile = file.name
                    self.reloadRows()
                }
            }
            if file.isDirectory {
                row.onFiles = { [weak self] paths in
                    guard let self else { return }
                    self.upload(paths, to: AndroidFiles.join(self.path, file.name))
                }
            }
            row.onDrag = { [weak self, weak row] in if let row { self?.dragOut(file, from: row) } }
            row.onMenu = { [weak self] point in
                guard let self else { return }
                self.selectedFile = file.name
                self.reloadRows()
                var items: [DropdownMenuOverlay.Item] = []
                if file.isDirectory {
                    items.append(.action(icon: .folderOpen, title: L("Open")) { [weak self] in
                        guard let self else { return }
                        self.open(AndroidFiles.join(self.path, file.name))
                    })
                }
                items.append(.action(icon: .arrowDown, title: L("Copy to Computer…")) { [weak self] in self?.download(file.name) })
                items.append(.separator)
                items.append(.action(icon: .trash, title: L("Delete…")) { [weak self] in self?.delete(file.name) })
                self.onMenu(point, items)
            }
            return row
        }
        setNeedsLayout()
    }

    // MARK: - Layout

    override func sizeThatFits(_ proposed: CGSize) -> CGSize { proposed }

    override func environmentDidChange() {
        super.environmentDidChange()
        setNeedsLayout()
    }

    override func layoutSubviews() {
        let width = bounds.width
        let tabsWidth = tabs.sizeThatFits(bounds.size).width
        tabs.frame = CGRect(x: 4, y: 3, width: tabsWidth, height: 30)
        let pillWidth = min(devicePill.sizeThatFits(bounds.size).width, max(0, width - tabsWidth - 16))
        devicePill.frame = CGRect(x: width - pillWidth - 6, y: 4, width: pillWidth, height: 28)
        divider.frame = CGRect(x: 0, y: 35, width: width, height: 1)
        let content = CGRect(x: 0, y: 36, width: width, height: max(0, bounds.height - 36))
        if tab == .files { layoutFiles(content) } else if isDetached { layoutNote(content) } else { screenPanel.frame = content }
        for child in children { child.layout() }
    }

    private func layoutNote(_ area: CGRect) {
        let size = detachedNote.layoutSize(CGSize(width: max(0, area.width - 24), height: 40))
        let top = area.minY + max(20, area.height * 0.38)
        detachedNote.frame = CGRect(x: ((area.width - size.width) / 2).rounded(), y: top, width: size.width, height: size.height)
        let button = attachButton.sizeThatFits(CGSize(width: 200, height: 28)).width
        attachButton.frame = CGRect(x: ((area.width - button) / 2).rounded(), y: top + size.height + 12, width: button, height: 28)
    }

    private func layoutFiles(_ area: CGRect) {
        upButton.frame = CGRect(x: 6, y: area.minY + 5, width: 26, height: 26)
        upButton.isEnabled = path != "/"
        downloadButton.isEnabled = selectedFile != nil
        var x = area.width - 6
        for button in [refreshButton, downloadButton, uploadButton, newFolderButton] {
            x -= 28
            button.frame = CGRect(x: x, y: area.minY + 5, width: 26, height: 26)
        }
        pathLabel.frame = CGRect(x: 38, y: area.minY + 5, width: max(0, x - 42), height: 26)
        pathLabel.setString(path, truncatingTo: max(0, x - 42))
        list.frame = CGRect(x: 0, y: area.minY + 36, width: area.width, height: max(0, area.height - 36))
        var tint = ChillPalette.of(theme).accent
        tint.w = 0.14
        dropFill.color = tint
        dropFill.cornerRadius = 8
        dropFill.frame = isDropTarget ? list.frame.insetBy(dx: 4, dy: 2) : .zero
        let textWidth = max(0, area.width - 40)
        filesMessage.frame = files.isEmpty && !filesMessage.string.isEmpty
            ? CGRect(x: 20, y: area.minY + 56, width: textWidth, height: filesMessage.layoutSize(CGSize(width: textWidth, height: 120)).height) : .zero
    }
}

/// Wakes the first window and, while the screen has one, its own window from any thread.
private final class WakeTargets: Sendable {
    private let targets = Mutex<(main: (@Sendable () -> Void)?, window: (@Sendable () -> Void)?)>((nil, nil))
    func setMain(_ wake: @escaping @Sendable () -> Void) { targets.withLock { $0.main = wake } }
    func setWindow(_ wake: (@Sendable () -> Void)?) { targets.withLock { $0.window = wake } }
    func wake() {
        let (main, window) = targets.withLock { $0 }
        main?()
        window?()
    }
}

private final class DeviceWindowRoot: OverlayHost {
    private let background = Surface(.panel)
    override init() {
        super.init()
        hoverTooltip.style = { [weak self] in HoverHint.style(self?.theme) }
        addChild(background)
    }
    override func layoutSubviews() {
        for child in children {
            child.frame = bounds
            child.layout()
        }
    }
}

/// The device's picture with its buttons. It lives in the Android panel or in a window of its own.
final class DeviceScreenPanel: Widget {
    let view = DeviceScreenView()
    let message: Label
    let startButton: PrimaryButton
    /// Back, home, recent apps, volume down and up, rotate, power.
    let keys: [IconButton]
    private let detachButton = IconButton(.arrowUp, glyph: "window-detach", side: 28, accessibility: L("Open in Its Own Window")) {}
    private let attachButton = IconButton(.arrowDown, glyph: "window-attach", side: 28, accessibility: L("Return to the IDE")) {}
    var windowButton: IconButton { isDetached ? attachButton : detachButton }

    var isLive = false
    var showsStart = false
    var canRotate = false
    var canDetach = false { didSet { setNeedsLayout() } }
    var isDetached = false { didSet { setNeedsLayout() } }
    var onWindowButton: () -> Void = {}
    var acceptsFiles: () -> Bool = { false }
    var onFiles: ([String]) -> Void = { _ in }
    private let dropFill = RectangleWidget()
    private var isDropTarget = false { didSet { if isDropTarget != oldValue { setNeedsLayout() } } }

    init(renderer: TextRenderer) {
        message = Label(renderer, "", size: 12, role: .muted)
        message.wrapsContent = true
        startButton = PrimaryButton(renderer, title: L("Start")) {}
        keys = [
            IconButton(.chevronDown, glyph: "device-back", side: 28, accessibility: L("Android Back (Esc)")) {},
            IconButton(.chevronDown, glyph: "device-home", side: 28, accessibility: L("Android Home")) {},
            IconButton(.chevronDown, glyph: "device-overview", side: 28, accessibility: L("Recent Apps")) {},
            IconButton(.minus, glyph: "volume-down", side: 28, accessibility: L("Volume Down")) {},
            IconButton(.plus, glyph: "volume-up", side: 28, accessibility: L("Volume Up")) {},
            IconButton(.refresh, glyph: "device-rotate", side: 28, accessibility: L("Rotate Emulator")) {},
            IconButton(.stop, glyph: "device-power", side: 28, accessibility: L("Power Button")) {}
        ]
        super.init()
        message.isHitTestVisible = false
        dropFill.isHitTestVisible = false
        for widget in [view, message, startButton, dropFill] as [Widget] + keys + [detachButton, attachButton] { addChild(widget) }
        for button in [detachButton, attachButton] { button.onPress = { [weak self] in self?.onWindowButton() } }
    }

    override func layoutSubviews() {
        let area = bounds, bar: CGFloat = 40
        view.frame = CGRect(x: 8, y: 8, width: max(0, area.width - 16), height: max(0, area.height - bar - 10))
        for button in keys + [detachButton, attachButton] { button.frame = .zero }
        if canDetach { windowButton.frame = CGRect(x: area.width - 36, y: area.maxY - bar + 5, width: 28, height: 28) }
        if isLive {
            let shown = keys.enumerated().filter { $0.offset != 5 || canRotate }.map(\.element)
            // The same room on both sides keeps the keys under the middle of the picture where it fits.
            let free = area.width - 8 - (canDetach ? 32 : 0)
            let step = min(36, free / CGFloat(shown.count)), total = step * CGFloat(shown.count)
            var x = (min((area.width - total) / 2, free - total + 4) + (step - 28) / 2).rounded()
            for key in shown {
                key.frame = CGRect(x: x, y: area.maxY - bar + 5, width: 28, height: 28)
                x += step
            }
        }
        let textWidth = max(0, area.width - 40)
        let messageWidth = min(textWidth, ceil(message.width(of: message.string)) + 2)
        let size = message.layoutSize(CGSize(width: messageWidth, height: 160))
        let top = max(20, area.height * 0.38)
        message.frame = message.string.isEmpty ? .zero
            : CGRect(x: ((area.width - messageWidth) / 2).rounded(), y: top, width: messageWidth, height: size.height)
        let button = startButton.sizeThatFits(CGSize(width: 160, height: 28))
        startButton.frame = showsStart
            ? CGRect(x: ((area.width - button.width) / 2).rounded(), y: top + size.height + 12, width: button.width, height: 28) : .zero
        var tint = ChillPalette.of(theme).accent
        tint.w = 0.2
        dropFill.color = tint
        dropFill.cornerRadius = 10
        dropFill.frame = isDropTarget ? view.frame : .zero
        for child in children { child.layout() }
    }

    override func fileDragMoved(to point: CGPoint) -> Bool {
        guard acceptsFiles(), view.frame.contains(point) else { return false }
        isDropTarget = true
        return true
    }

    override func fileDragEnded() { isDropTarget = false }

    override func filesDropped(_ paths: [String], at point: CGPoint) -> Bool {
        guard acceptsFiles() else { return false }
        onFiles(paths)
        return true
    }
}

/// Values of Android's `KEYCODE_…`.
enum AndroidKey {
    static let home = 3, back = 4, volumeUp = 24, volumeDown = 25, power = 26, overview = 187

    static func code(for key: Key) -> Int? {
        switch key {
        case .return: 66
        case .backspace: 67
        case .delete: 112
        case .tab: 61
        case .escape: back
        case .up: 19
        case .down: 20
        case .left: 21
        case .right: 22
        case .home: 122
        case .end: 123
        case .pageUp: 92
        case .pageDown: 93
        default: nil
        }
    }
}

/// The picture of a device. The pointer is a finger, the wheel drags the content, the right button
/// is Back and the keyboard types.
final class DeviceScreenView: Widget, KeyInputReceiver {
    var input: () -> AndroidInput? = { nil }
    var onMessage: (String) -> Void = { _ in }
    /// Touches are sent in these pixels.
    var deviceSize = (width: 0, height: 0)

    private let image = ImageWidget()
    private let focusRing = RectangleWidget()
    /// The GPU may still read the last pictures while the next is written.
    private var textures: [any GfxTexture] = []
    private var next = 0
    private var isFocused = false { didSet { setNeedsLayout() } }
    private var isDragging = false
    private var pointer = CGPoint.zero
    private var wheelRest: CGFloat = 0

    override init() {
        super.init()
        accessibilityLabel = L("Android Screen")
        image.contentMode = .stretch
        image.cornerRadius = 10
        for widget in [focusRing, image] as [Widget] {
            widget.isHitTestVisible = false
            addChild(widget)
        }
    }

    var hasPicture: Bool { image.texture != nil }

    func show(_ frame: VideoFrame, device: any GfxDevice) {
        if textures.first?.width != frame.width || textures.first?.height != frame.height {
            let descriptor = GfxTextureDescriptor(pixelFormat: .bgra8Unorm, width: frame.width, height: frame.height,
                                                  usage: .shaderRead, storageMode: .shared)
            textures = (0..<3).compactMap { _ in device.makeTexture(descriptor: descriptor) }
            next = 0
        }
        guard textures.count == 3 else { return }
        let texture = textures[next]
        next = (next + 1) % 3
        frame.bytes.withUnsafeBytes {
            texture.replaceRegion(x: 0, y: 0, width: frame.width, height: frame.height, bytes: $0.baseAddress!, bytesPerRow: frame.width * 4, slice: 0)
        }
        image.texture = texture
        setNeedsLayout()
    }

    func clear() {
        image.texture = nil
        textures = []
        isDragging = false
        setNeedsLayout()
    }

    override func layoutSubviews() {
        guard let texture = image.texture, texture.height > 0, bounds.height > 0 else {
            image.frame = .zero
            focusRing.frame = .zero
            return
        }
        let scale = min(bounds.width / CGFloat(texture.width), bounds.height / CGFloat(texture.height))
        let size = CGSize(width: (CGFloat(texture.width) * scale).rounded(), height: (CGFloat(texture.height) * scale).rounded())
        image.frame = CGRect(x: ((bounds.width - size.width) / 2).rounded(), y: ((bounds.height - size.height) / 2).rounded(),
                             width: size.width, height: size.height)
        focusRing.frame = image.frame.insetBy(dx: -2, dy: -2)
        focusRing.cornerRadius = 12
        focusRing.color = isFocused ? ChillPalette.of(theme).accent : .zero
        focusRing.layout()
        image.layout()
    }

    /// The device pixel under a point; nil outside of the picture unless `clamped`.
    func devicePoint(_ point: CGPoint, clamped: Bool = false) -> (x: Int, y: Int)? {
        let frame = image.frame
        guard frame.width > 0, frame.height > 0, deviceSize.width > 0, clamped || frame.contains(point) else { return nil }
        func map(_ value: CGFloat, _ length: CGFloat, _ pixels: Int) -> Int { min(pixels - 1, max(0, Int(value / length * CGFloat(pixels)))) }
        return (map(point.x - frame.minX, frame.width, deviceSize.width), map(point.y - frame.minY, frame.height, deviceSize.height))
    }

    // MARK: - Pointer

    override var preventsScrollSteal: Bool { true }

    override func pointerDown(_ event: PointerEvent) -> Bool {
        guard hasPicture else { return false }
        resolvedInputHandler?.becomeFirstResponder(self)
        switch event.button {
        case .secondary: input()?.key(AndroidKey.back)
        case .middle: input()?.key(AndroidKey.home)
        case .primary:
            guard let point = devicePoint(event.position) else { return true }
            isDragging = true
            input()?.touch(.down, x: point.x, y: point.y)
        }
        return true
    }

    override func pointerMoved(_ event: PointerEvent) -> Bool {
        pointer = event.position
        guard isDragging, let point = devicePoint(event.position, clamped: true) else { return isDragging }
        input()?.touch(.move, x: point.x, y: point.y)
        return true
    }

    override func pointerUp(_ event: PointerEvent) -> Bool {
        if isDragging, let point = devicePoint(event.position, clamped: true) { input()?.touch(.up, x: point.x, y: point.y) }
        isDragging = false
        return true
    }

    override func touchCancelled() {
        if isDragging, let point = devicePoint(pointer, clamped: true) { input()?.touch(.up, x: point.x, y: point.y) }
        isDragging = false
    }

    override var wantsHover: Bool { true }
    override func hoverMoved(to localPoint: CGPoint) { pointer = localPoint }

    override func scroll(by delta: CGPoint) -> Bool {
        guard hasPicture, image.frame.height > 0, let point = devicePoint(pointer, clamped: true) else { return false }
        // The wheel gives the way of the content; the finger goes the other way.
        wheelRest -= delta.y * CGFloat(deviceSize.height) / image.frame.height
        let step = Int(wheelRest)
        wheelRest -= CGFloat(step)
        input()?.scroll(x: point.x, y: point.y, by: step, in: deviceSize)
        return true
    }

    // MARK: - Keyboard

    var isMultiline: Bool { true }
    var consumesTabKey: Bool { true }
    var consumesEscapeKey: Bool { true }
    func didBecomeFirstResponder() { isFocused = true }
    func didResignFirstResponder() { isFocused = false }

    func handleKey(_ event: KeyEvent) -> Bool {
        guard event.phase == .down, hasPicture else { return false }
        #if os(macOS)
        let paste = event.modifiers.contains(.command)
        #else
        let paste = event.modifiers.contains(.control)
        #endif
        if paste, event.physicalKey == .character("v"), let text = resolvedInputHandler?.platform.clipboardString {
            type(text)
            return true
        }
        guard event.modifiers.intersection([.command, .control]).isEmpty else { return false }
        if let code = AndroidKey.code(for: event.key) {
            input()?.key(code)
            return true
        }
        let text = event.characters.filter { $0.unicodeScalars.allSatisfy { $0.properties.generalCategory != .control && !(0xF700...0xF8FF).contains($0.value) } }
        guard !text.isEmpty else { return false }
        type(text)
        return true
    }

    private func type(_ text: String) {
        guard let input = input(), !input.type(text) else { return }
        onMessage(L("Android takes only English letters, digits and signs from here. Use the phone's own keyboard for the rest."))
    }

    func insertCharacter(_ char: Character) { type(String(char)) }
    func deleteBackward() { input()?.key(67) }
    func moveCursor(by delta: Int) { input()?.key(delta < 0 ? 21 : 22) }
    func moveCursorUp() { input()?.key(19) }
    func moveCursorDown() { input()?.key(20) }
    func submit() { input()?.key(66) }
}

private final class DeviceFileRow: Widget {
    var onTap: (_ clicks: Int) -> Void = { _ in }
    var onMenu: (CGPoint) -> Void = { _ in }
    /// The row is being dragged out of the window.
    var onDrag: () -> Void = {}
    /// Set for a folder: files dropped on the row go into it.
    var onFiles: (([String]) -> Void)?
    private var pressed: CGPoint?
    private var isDropTarget = false { didSet { if isDropTarget != oldValue { setNeedsLayout() } } }

    private let background = RectangleWidget()
    private let icon: AssetIcon
    private let name: Label
    private let detail: Label
    private let isFolder: Bool
    private let isSelected: Bool
    private let title: String
    private var hovered = false { didSet { setNeedsLayout() } }

    init(renderer: TextRenderer, file: AndroidFile, isSelected: Bool) {
        isFolder = file.isDirectory
        title = file.name
        icon = AssetIcon(file.isDirectory ? .glyph("tool-project") : .file(file.name), size: 16, fallbackSymbol: file.isDirectory ? .folder : .file)
        name = Label(renderer, file.name, size: 13)
        detail = Label(renderer, file.isDirectory ? "" : Self.size(file.size), size: 11, role: .muted)
        self.isSelected = isSelected
        super.init()
        accessibilityLabel = file.name
        for widget in [background, icon, name, detail] as [Widget] {
            widget.isHitTestVisible = false
            addChild(widget)
        }
    }

    static func size(_ bytes: Int64) -> String {
        bytes < 1000 ? "\(bytes) B" : bytes < 1_000_000 ? String(format: "%.1f KB", Double(bytes) / 1000)
            : bytes < 1_000_000_000 ? String(format: "%.1f MB", Double(bytes) / 1_000_000) : String(format: "%.2f GB", Double(bytes) / 1_000_000_000)
    }

    override func layoutSubviews() {
        let palette = ChillPalette.of(theme)
        background.frame = CGRect(x: 4, y: 1, width: max(0, bounds.width - 8), height: max(0, bounds.height - 2))
        background.cornerRadius = 5
        background.color = isSelected || isDropTarget ? palette.selectionActive : (hovered ? palette.hover : .zero)
        icon.color = palette.textSecondary
        icon.frame = CGRect(x: 12, y: ((bounds.height - 16) / 2).rounded(), width: 16, height: 16)
        let detailW = ceil(detail.layoutSize(CGSize(width: 120, height: bounds.height)).width)
        detail.frame = CGRect(x: bounds.width - 18 - detailW, y: 0, width: detailW, height: bounds.height)
        let nameW = max(0, detail.frame.minX - 44)
        name.setString(title, truncatingTo: nameW)
        name.frame = CGRect(x: 34, y: 0, width: nameW, height: bounds.height)
        for child in children { child.layout() }
    }

    override var wantsHover: Bool { true }
    override func hoverBegan() { hovered = true }
    override func hoverEnded() { hovered = false }
    override func pointerDown(_ event: PointerEvent) -> Bool {
        if event.button == .secondary {
            onMenu(CGPoint(x: absoluteFrame.minX + event.position.x, y: absoluteFrame.minY + event.position.y))
        } else if event.button == .primary {
            pressed = event.position
        }
        return true
    }
    #if os(macOS)
    // A drag takes the file along instead of scrolling the list.
    override var preventsScrollSteal: Bool { true }
    override func pointerMoved(_ event: PointerEvent) -> Bool {
        guard let start = pressed else { return true }
        if hypot(event.position.x - start.x, event.position.y - start.y) > 5 {
            pressed = nil
            onDrag()
        }
        return true
    }
    #endif
    override func touchCancelled() { pressed = nil }

    override func fileDragMoved(to localPoint: CGPoint) -> Bool {
        guard onFiles != nil else { return false }
        isDropTarget = true
        return true
    }
    override func fileDragEnded() { isDropTarget = false }
    override func filesDropped(_ paths: [String], at localPoint: CGPoint) -> Bool {
        guard let onFiles else { return false }
        onFiles(paths)
        return true
    }

    override func pointerUp(_ event: PointerEvent) -> Bool {
        pressed = nil
        if event.button == .primary, bounds.contains(event.position) { onTap(event.clickCount) }
        return true
    }
}
