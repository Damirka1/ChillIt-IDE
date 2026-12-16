import AlloyApp
import AlloyRHI
import AlloyUI
import ChillItCore
import Foundation
import Metal
@testable import ChillItIDE

/// The whole IDE window drawn into memory: no window on screen, no saved settings touched.
/// `run` plays the host's part, including going to sleep when nothing changes.
@MainActor
final class WindowHarness {
    let context: AlloyAppContext
    let window: WorkspaceWindow
    private(set) var frames = 0
    /// Who asked for a frame since the last `clearWakes`, most frequent first.
    private var wakes: [[NSNumber]: Int] = [:]
    private var recordsWakes = false
    /// The test itself occupies the main queue, so wakes from other threads arrive through a flag.
    private let backgroundWake = WakeFlag()

    init?(size: CGSize = CGSize(width: 1280, height: 800), appearance: Appearance = .dark) throws {
        guard let native = MTLCreateSystemDefaultDevice(), let device = MetalDevice(mtlDevice: native),
              let queue = device.makeCommandQueue() else { return nil }
        Preferences.isReadOnly = true
        // The OpenProject tab shows its built-in demo data instead of connecting.
        UserDefaults.standard.register(defaults: ["capture.path": "/dev/null", "previewList": true])
        // CHILLIT_LANGUAGE=russian draws the pictures in Russian; tests find widgets by their English text.
        Localization.language = ProcessInfo.processInfo.environment["CHILLIT_LANGUAGE"].flatMap(InterfaceLanguage.init) ?? .english
        let font = ChillItIDE.loadFontData(named: "IBMPlexSans-Regular").map(WidgetFontSource.ttf) ?? .bundled
        let session = try WidgetSurfaceSession(device: device, queue: queue,
                                               surface: MemorySurface(device: device, size: size), fontSource: font)
        context = AlloyAppContext(session: session, viewportSize: size, contentScale: 1)
        context.redrawPolicy = .onDemand
        let owner = Owner()
        context.onOpenWindow = { owner.harness?.openWindow($0, $1) }
        guard let renderer = context.textRenderer else { return nil }
        ChillIcons.shared.configure(store: context.renderer.imageStore, scale: 1)
        ChillItIDE.registerFonts(device: device)
        window = WorkspaceWindow(context: context, renderer: renderer, appearance: appearance)
        context.root = window.root
        context.onBackgroundWake = { [backgroundWake] in backgroundWake.set() }
        context.onWake = { [weak self] in self?.noteWake() }
        owner.harness = self
    }

    private final class Owner { weak var harness: WindowHarness? }

    /// The additional window that is open, such as a detached device screen.
    private(set) var second: (context: AlloyAppContext, title: String, onFrame: ((AlloyAppContext, Float) -> Void)?)?

    private func openWindow(_ configuration: AlloyWindowConfiguration, _ handlers: AlloyWindowHandlers) -> AlloyAppContext? {
        let size = CGSize(width: configuration.initialWidth ?? 400, height: configuration.initialHeight ?? 600)
        guard let session = try? WidgetSurfaceSession(sharing: context.session, surface: MemorySurface(device: context.session.device, size: size)) else { return nil }
        let opened = AlloyAppContext(session: session, viewportSize: size, contentScale: 1)
        opened.redrawPolicy = .onDemand
        opened.onBackgroundWake = { [backgroundWake] in backgroundWake.set() }
        opened.onCloseWindow = { [weak self] in
            self?.second = nil
            handlers.onClose()
            session.shutdown()
        }
        opened.root = handlers.buildRoot(opened)
        second = (opened, configuration.title, handlers.onFrame)
        return opened
    }

    func stepSecond() {
        guard let second else { return }
        second.context.stepAndRender(deltaTime: 1 / 60, onFrame: second.onFrame)
    }

    /// Runs the frame loop until `seconds` pass without a single frame. False: it never slept.
    func sleeps(for seconds: Double = 0.8, within limit: Double = 8) -> Bool {
        let end = Date().addingTimeInterval(limit)
        var lastFrame = Date()
        wakes = [:]
        while Date() < end {
            if context.isIdle {
                if Date().timeIntervalSince(lastFrame) >= seconds { return true }
            } else {
                step()
                lastFrame = Date()
            }
            pump()
            // Only what is still going on late in the wait is worth reporting.
            recordsWakes = end.timeIntervalSinceNow < limit / 4
        }
        recordsWakes = false
        return false
    }

    /// Between two frames: timers, then wakes from background threads.
    private func pump() {
        RunLoop.main.run(until: Date().addingTimeInterval(0.004))
        if backgroundWake.take() { context.requestRedraw() }
    }

    func step() {
        frames += 1
        context.stepAndRender(deltaTime: 1 / 60) { [window] _, _ in window.update() }
    }

    /// Like a real host: draws only while something asks for frames.
    func sleepsUntil(_ done: () -> Bool, limit: Double) -> Bool {
        let end = Date().addingTimeInterval(limit)
        while !done() {
            guard Date() < end else { return false }
            if !context.isIdle { step() }
            pump()
        }
        return true
    }

    /// A picture of the window in the folder CHILLIT_SHOTS names, to look at by eye.
    func shot(_ name: String) {
        guard let folder = ProcessInfo.processInfo.environment["CHILLIT_SHOTS"] else { return }
        for _ in 0..<30 { step(); pump() }
        guard let image = ChillItIDE.visualCapture(context, scaleOverride: 2) else { return }
        ChillItIDE.writeBMP(width: image.width, height: image.height, bgra: image.bytes, to: folder + "/\(name).bmp")
    }

    func run(until done: () -> Bool, limit: Double = 10) -> Bool {
        let end = Date().addingTimeInterval(limit)
        while !done() {
            guard Date() < end else { return false }
            step()
            pump()
        }
        return true
    }

    var wakeReport: String {
        let top = wakes.sorted { $0.value > $1.value }.prefix(4).map { "\($0.value)x\n\(Self.names(of: $0.key))" }
        let ticks = ticking(in: window.root).map { "Asks for animation ticks: \($0)\n" } ?? ""
        return ticks + (top.isEmpty ? "No invalidation recorded." : top.joined(separator: "\n"))
    }

    /// The innermost widget whose own `updateAnimation` requests another tick.
    private func ticking(in widget: AlloyUI.Widget) -> String? {
        let below = widget.children
        for child in below {
            if let found = ticking(in: child) { return found }
        }
        AlloyUI.Widget.animationTickRequested = false
        widget.updateAnimation(dt: 0)
        defer { AlloyUI.Widget.animationTickRequested = false }
        return AlloyUI.Widget.animationTickRequested ? "\(type(of: widget)) \(widget.accessibilityLabel ?? "")" : nil
    }

    private func noteWake() {
        guard recordsWakes else { return }
        // Addresses only: looking names up here would slow the loop it measures.
        wakes[Array(Thread.callStackReturnAddresses.prefix(40)), default: 0] += 1
    }

    private static func names(of stack: [NSNumber]) -> String {
        let names = stack.compactMap { address -> String? in
            var info = Dl_info()
            guard let pointer = UnsafeRawPointer(bitPattern: address.uintValue), dladdr(pointer, &info) != 0,
                  let name = info.dli_sname else { return nil }
            return demangled(String(cString: name))
        }
        // The walk up to the root says nothing about who started it.
        return names.filter { $0.contains("ChillItIDE.") || $0.contains("AlloyUI.") }
            .filter { !$0.hasSuffix("AlloyUI.Widget.setNeedsLayout() -> ()") && !$0.contains(".sleeps(") }
            .prefix(10).map { "  " + $0 }.joined(separator: "\n")
    }
}

@_silgen_name("swift_demangle")
private func swiftDemangle(_ name: UnsafePointer<CChar>?, _ length: UInt, _ buffer: UnsafeMutablePointer<CChar>?,
                           _ size: UnsafeMutablePointer<UInt>?, _ flags: UInt32) -> UnsafeMutablePointer<CChar>?

private func demangled(_ name: String) -> String {
    guard let text = swiftDemangle(name, UInt(name.utf8.count), nil, nil, 0) else { return name }
    defer { free(text) }
    return String(cString: text)
}

private final class WakeFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var isSet = false
    func set() { lock.withLock { isSet = true } }
    func take() -> Bool { lock.withLock { defer { isSet = false }; return isSet } }
}

private final class MemorySurface: GfxSurface, @unchecked Sendable {
    private final class Drawable: GfxDrawable {
        let colorTexture: any GfxTexture
        init(_ texture: any GfxTexture) { colorTexture = texture }
    }
    private let texture: (any GfxTexture)?
    let drawableSize: (width: Int, height: Int)
    let pixelFormat = GfxPixelFormat.bgra8Unorm
    var residencySet: (any GfxResidencySet)? { nil }

    init(device: any GfxDevice, size: CGSize) {
        drawableSize = (Int(size.width), Int(size.height))
        texture = device.makeTexture(descriptor: GfxTextureDescriptor(
            pixelFormat: .bgra8Unorm, width: drawableSize.width, height: drawableSize.height,
            usage: [.renderTarget, .shaderRead], storageMode: .shared))
    }

    func nextDrawable() -> (any GfxDrawable)? { texture.map(Drawable.init) }
}
