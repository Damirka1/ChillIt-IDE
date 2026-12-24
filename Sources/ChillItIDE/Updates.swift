import AlloyApp
import ChillItCore
import Foundation
import Synchronization

/// Looks for a new version when the IDE starts and once a day, tells about it once, and brings its installer.
/// Until the update is installed the button in the title bar stays.
@MainActor final class UpdateController {
    enum State: Equatable {
        case none, available
        case downloading(percent: Int)
        case ready(URL)
    }

    /// Where versions and files come from; tests have their own.
    struct Source: Sendable {
        var installed = AppUpdate.installed
        var package = AppUpdate.package
        var latest: @Sendable () async throws -> AppRelease = { try await AppUpdate.latest() }
        var download: @Sendable (AppRelease.File, @escaping @Sendable (Int64) -> Void) async throws -> URL = {
            try await AppUpdate.download($0, progress: $1)
        }
    }

    private enum Event: Sendable {
        case time
        case checked(Result<AppRelease, any Error>, isAsked: Bool)
        case progress(Int)
        case downloaded(Result<URL, any Error>)
    }

    struct Message {
        var kind = NotificationBalloon.Kind.info
        var title: String
        var text: String
        var actions: [NotificationBalloon.Action] = []
        var staysOpen = false
    }

    let button = UpdateButton()
    var source = Source()
    /// The setting; a check from the menu does not ask it.
    var isEnabled: () -> Bool = { true }
    var onMessage: (Message) -> Void = { _ in }
    var onOpenPage: (URL) -> Void = { _ in }
    /// Quits the IDE and starts the installer.
    var onInstall: (URL) -> Void = { _ in }
    /// The file is an archive: shows it in its folder.
    var onReveal: (URL) -> Void = { _ in }
    /// Offers to cancel the download.
    var onDownloadMenu: () -> Void = {}

    private(set) var state = State.none { didSet { if state != oldValue { showState() } } }
    private(set) var release: AppRelease?
    var isRelease: Bool { source.installed != nil }

    private static let toldKey = "update.told"
    private var told = UserDefaults.standard.string(forKey: toldKey)
    private let events = Mutex<[Event]>([])
    private let wake: @Sendable () -> Void
    private var clock: Task<Void, Never>?
    private var download: Task<Void, Never>?

    init(wake: @escaping @Sendable () -> Void) {
        self.wake = wake
        button.onPress = { [weak self] in self?.press() }
    }

    private nonisolated func send(_ event: Event) {
        events.withLock { $0.append(event) }
        wake()
    }

    func start() {
        guard isRelease, clock == nil else { return }
        clock = Task.detached { [weak self] in
            // The project opens first.
            try? await Task.sleep(for: .seconds(5))
            while !Task.isCancelled {
                self?.send(.time)
                try? await Task.sleep(for: .seconds(24 * 60 * 60))
            }
        }
    }

    func shutdown() {
        clock?.cancel()
        download?.cancel()
    }

    func check(isAsked: Bool) {
        guard isRelease else { return }
        let latest = source.latest
        Task.detached { [weak self] in
            let result: Result<AppRelease, any Error>
            do { result = .success(try await latest()) } catch { result = .failure(error) }
            self?.send(.checked(result, isAsked: isAsked))
        }
    }

    /// Runs with every frame of the window.
    func tick() {
        for event in events.withLock({ let all = $0; $0 = []; return all }) {
            switch event {
            case .time: if isEnabled() { check(isAsked: false) }
            case .checked(.success(let found), let isAsked): checked(found, isAsked)
            case .checked(.failure(let error), let isAsked):
                // Without a network nobody wants to hear about it at every start.
                if isAsked { onMessage(Message(kind: .warning, title: L("Could not check for updates"), text: error.localizedDescription)) }
            case .progress(let percent): if case .downloading = state { state = .downloading(percent: percent) }
            case .downloaded(let result): downloaded(result)
            }
        }
    }

    private func checked(_ found: AppRelease, _ isAsked: Bool) {
        guard let installed = source.installed else { return }
        // A file on its way or waiting is not dropped for a newer one.
        switch state {
        case .downloading: return
        case .ready:
            if isAsked { offerInstall() }
            return
        case .none, .available: break
        }
        guard installed < found.version, found.files[source.package.rawValue] != nil else {
            release = nil
            state = .none
            if !Preferences.isReadOnly { DispatchQueue.global(qos: .utility).async { AppUpdate.removeUsedFiles() } }
            if isAsked { onMessage(Message(title: L("ChillIt IDE is up to date"), text: L("You have the latest version, \(installed.description)."))) }
            return
        }
        release = found
        state = .available
        showState()
        guard isAsked || told != found.version.description else { return }
        told = found.version.description
        Preferences.set(told, forKey: Self.toldKey)
        onMessage(Message(title: L("ChillIt IDE \(found.version.description) is available"), text: L("You have \(installed.description)."), actions: [
            .init(title: L("Download")) { [weak self] in self?.startDownload() },
            .init(title: L("What’s New")) { [weak self] in self?.openPage() }
        ], staysOpen: true))
    }

    func press() {
        switch state {
        case .none: break
        case .available: startDownload()
        case .downloading: onDownloadMenu()
        case .ready: offerInstall()
        }
    }

    func openPage() { if let page = release?.page { onOpenPage(page) } }

    private func startDownload() {
        guard state == .available, let file = release?.files[source.package.rawValue] else { return }
        state = .downloading(percent: 0)
        let load = source.download, last = Mutex(0)
        download = Task.detached { [weak self] in
            let result: Result<URL, any Error>
            do {
                result = .success(try await load(file) { [weak self] bytes in
                    let percent = Int(bytes * 100 / max(1, file.size))
                    let isNew = last.withLock { let isNew = $0 != percent; $0 = percent; return isNew }
                    if isNew { self?.send(.progress(percent)) }
                })
            } catch { result = .failure(error) }
            self?.send(.downloaded(result))
        }
    }

    func cancelDownload() { download?.cancel() }

    private func downloaded(_ result: Result<URL, any Error>) {
        let isCancelled = download?.isCancelled == true
        download = nil
        switch result {
        case .success(let file) where !isCancelled:
            state = .ready(file)
            offerInstall()
        case .failure(let error) where !isCancelled:
            state = .available
            onMessage(Message(kind: .error, title: L("The update was not downloaded"), text: error.localizedDescription, actions: [
                .init(title: L("Try Again")) { [weak self] in self?.startDownload() }
            ]))
        default: state = .available
        }
    }

    private func offerInstall() {
        guard case .ready(let file) = state, let version = release?.version.description else { return }
        guard source.package.isInstaller else {
            onReveal(file)
            onMessage(Message(title: L("ChillIt IDE \(version) is downloaded"), text: L("Unpack \(file.lastPathComponent) and use it instead of this copy.")))
            return
        }
        let text = switch source.package {
        case .disk: L("The IDE quits and the disk image opens: drag ChillIt IDE to Applications and replace the old one.")
        case .appImage: L("The IDE quits and the new version starts. It is beside the old one, which you can delete.")
        default: L("The IDE quits and the setup starts.")
        }
        onMessage(Message(title: L("ChillIt IDE \(version) is downloaded"), text: text, actions: [
            .init(title: L("Quit and Install")) { [weak self] in self?.onInstall(file) },
            .init(title: L("What’s New")) { [weak self] in self?.openPage() }
        ], staysOpen: true))
    }

    private func showState() {
        let version = release?.version.description ?? ""
        switch state {
        case .none: button.show(nil, progress: nil)
        case .available: button.show(L("Update to \(version)"), progress: nil)
        case .downloading(let percent): button.show(L("Downloading \(version): \(percent) %"), progress: Double(percent) / 100)
        case .ready: button.show(L("Install \(version)"), progress: 1)
        }
    }

    /// Starts what was downloaded, after the IDE has shut down.
    static func launch(_ file: URL) {
        let process = Process()
        #if os(macOS)
        process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        process.arguments = [file.path]
        #elseif os(Windows)
        // Explorer starts it like a double click, with the question about administrator rights.
        process.executableURL = URL(fileURLWithPath: "C:\\Windows\\explorer.exe")
        process.arguments = [file.withUnsafeFileSystemRepresentation { String(cString: $0!) }.replacingOccurrences(of: "/", with: "\\")]
        #else
        process.executableURL = file
        #endif
        try? FileIOGate.start(process)
    }
}

/// In the title bar while there is a newer version. During the download the tray below the arrow is a line that fills up.
final class UpdateButton: Widget {
    override var hoverHintText: String? { HoverHint.of(accessibilityLabel) }
    var onPress: () -> Void = {}
    private let background = RectangleWidget()
    private let icon = AssetIcon(.glyph("download"), size: 16, fallbackSymbol: .chevronDown)
    private let track = RectangleWidget()
    private let bar = RectangleWidget()
    private var progress: Double?
    private var isShown = false
    private var hovered = false { didSet { setNeedsLayout() } }

    override init() {
        super.init()
        cursor = .pointingHand
        for part in [background, icon, track, bar] as [Widget] {
            part.isHitTestVisible = false
            addChild(part)
        }
    }

    func show(_ hint: String?, progress: Double?) {
        isShown = hint != nil
        accessibilityLabel = hint ?? ""
        self.progress = progress
        setNeedsLayout()
        parent?.setNeedsLayout()
    }

    override func sizeThatFits(_ proposed: CGSize) -> CGSize { isShown ? CGSize(width: 28, height: 28) : .zero }
    override var wantsHover: Bool { isShown }
    override func hoverBegan() { hovered = true }
    override func hoverEnded() { hovered = false }
    override func touchBegan(at localPoint: CGPoint) -> Bool { true }
    override func touchEnded(at localPoint: CGPoint) -> Bool {
        if bounds.contains(localPoint) { onPress() }
        return true
    }
    override var isAccessibilityElement: Bool { isShown }
    override func accessibilityActivate() -> Bool {
        onPress()
        return true
    }
    override func environmentDidChange() {
        super.environmentDidChange()
        setNeedsLayout()
    }

    override func layoutSubviews() {
        guard isShown else {
            for part in [background, icon, track, bar] as [Widget] { part.frame = .zero }
            return
        }
        let palette = ChillPalette.of(theme), isReady = progress == 1
        let color = isReady ? palette.success : palette.accent
        background.frame = bounds.insetBy(dx: 1, dy: 1)
        background.cornerRadius = 7
        background.color = SIMD4(color.x, color.y, color.z, hovered ? 0.28 : 0.16)
        let isLoading = progress != nil && !isReady
        icon.source = .glyph(isLoading ? "arrow-down" : "download")
        icon.color = color
        icon.frame = CGRect(x: (bounds.width - 16) / 2, y: (bounds.height - 16) / 2 - (isLoading ? 3 : 0), width: 16, height: 16)
        icon.layout()
        let line = CGRect(x: 6, y: bounds.height - 7, width: bounds.width - 12, height: 3)
        track.frame = isLoading ? line : .zero
        track.cornerRadius = 1.5
        track.color = SIMD4(color.x, color.y, color.z, 0.25)
        bar.frame = isLoading ? CGRect(x: line.minX, y: line.minY, width: max(3, line.width * (progress ?? 0)), height: 3) : .zero
        bar.cornerRadius = 1.5
        bar.color = color
    }
}
