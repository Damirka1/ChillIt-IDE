import AlloyApp
import ChillItCore
import Foundation
#if os(macOS)
import Metal
#endif

/// With CHILLIT_STARTUP_PROFILE=<file>, writes milliseconds since process start for each
/// startup phase to that file. Unset in normal use.
@MainActor
enum StartupProfile {
    private static let path = ProcessInfo.processInfo.environment["CHILLIT_STARTUP_PROFILE"]
    private static var lines: [String] = []
    private static var done = false

    static func mark(_ phase: String) {
        guard path != nil, !done else { return }
        let ms = Benchmark.millisecondsSinceProcessStart() ?? -1
        lines.append(String(format: "%8.1f ms  %@", ms, phase))
    }

    static func firstFrame() {
        guard let path, !done else { return }
        mark("first frame")
        done = true
        try? lines.joined(separator: "\n").write(toFile: path, atomically: true, encoding: .utf8)
    }
}

@main
struct ChillItIDE {
    @MainActor
    static func main() {
        // The installer runs `ChillItIDE.exe --warmup` once: Windows Defender checks a new
        // executable and its DLLs on first start (seconds for unsigned files), and this way that
        // happens during installation instead of the user's first launch.
        if CommandLine.arguments.contains("--warmup") { return }
        StartupProfile.mark("main")
        #if os(Windows)
        WindowsConsole.attachHiddenIfNeeded()
        #endif
        #if !os(Windows)
        // Writing to a program that has just ended must fail, not end the IDE. A handler and not
        // SIG_IGN: programs the IDE starts would inherit an ignored signal.
        signal(SIGPIPE) { _ in }
        #endif
        // Foundation on Windows reports GMT as the local zone; dates would show hours off.
        LocalTimeZone.install()
        // Widgets and menus keep the text they are made with, so the language comes first.
        let initialSettings = EditorSettings.load(from: UserDefaults.standard.data(forKey: WorkspaceWindow.settingsKey))
        Localization.language = initialSettings.language
        NetworkProxy.apply(initialSettings.proxy, password: Preferences.isReadOnly ? "" : NetworkProxy.loadSavedPassword())
        var window: WorkspaceWindow?
        let appearance = Appearance.saved
        let palette = ChillPalette.of(appearance)
        // `-previewInteractive YES` (debug builds) keeps the demo data of a capture run but stays open
        // and draws on demand like a normal session, for profiling and manual checks.
        #if DEBUG
        let interactivePreview = UserDefaults.standard.bool(forKey: "previewInteractive")
        #else
        let interactivePreview = false
        #endif
        let capturePath = interactivePreview ? nil : UserDefaults.standard.string(forKey: "capture.path")
        #if DEBUG
        // Demo runs never change the user's saved settings (zoom, view, column widths).
        if UserDefaults.standard.string(forKey: "capture.path") != nil { Preferences.isReadOnly = true }
        #endif
        let captureScale = UserDefaults.standard.double(forKey: "capture.scale")
        let qaDir = ProcessInfo.processInfo.environment["CHILLIT_QA_DIR"]
        var idleFrames = 0
        var captured = false
        let benchmark = BenchmarkRunner.Options.fromDefaults().map(BenchmarkRunner.init)
        let fontSource: WidgetFontSource = loadFontData(named: "IBMPlexSans-Regular")
            .map(WidgetFontSource.ttf) ?? .bundled
        let result = AlloyApplication.run(
            configuration: .init(
                title: "ChillIt IDE",
                initialWidth: (capturePath != nil || interactivePreview) && UserDefaults.standard.bool(forKey: "previewWide") ? 1580 : 1100,
                initialHeight: (capturePath != nil || interactivePreview) && UserDefaults.standard.bool(forKey: "previewWide") ? 900 : 740,
                minimumWidth: 640,
                darkTitleBar: appearance == .dark,
                titleBar: .custom,
                iconPath: ChillIcons.shared.windowsIconPath,
                fontSource: fontSource,
                clearColor: palette.clearColor,
                redrawPolicy: capturePath == nil && benchmark == nil && (qaDir == nil || interactivePreview) ? .onDemand : .automatic,
                splash: capturePath == nil && benchmark == nil && qaDir == nil ? Self.splash : nil,
                titleBarHeight: 40
            ),
            buildRoot: { context in
                StartupProfile.mark("renderer ready")
                guard let renderer = context.textRenderer else { return Widget() }
                ChillIcons.shared.configure(store: context.renderer.imageStore, scale: context.contentScale)
                registerFonts(device: context.renderer.device)
                StartupProfile.mark("fonts")
                let workspace = WorkspaceWindow(context: context, renderer: renderer, appearance: appearance)
                StartupProfile.mark("workspace window")
                window = workspace
                context.shouldClose = { [weak workspace] in workspace?.canClose() ?? true }
                // `-key value` pairs are UserDefaults overrides, not paths.
                if benchmark != nil {
                    // The benchmark opens its own folder and file.
                } else if let path = CommandLine.arguments.dropFirst().first, !path.hasPrefix("-") {
                    workspace.open(path: path)
                } else {
                    workspace.restoreSession()
                }
                if capturePath == nil && benchmark == nil { workspace.restoreSecrets() }
                if capturePath == nil && benchmark == nil && !Preferences.isReadOnly { workspace.updates.start() }
                StartupProfile.mark("project opened")
                return workspace.root
            },
            onFrame: { ctx, _ in
                StartupProfile.firstFrame()
                window?.update()
                if let benchmark, let window, benchmark.frame(window) {
                    ctx.requestQuit()
                }
                // QA hook: with CHILLIT_QA_DIR set, a `request` file there asks for a screenshot of
                // the next frame, written to the path the file names. Unset in normal use. Together
                // with `-previewInteractive YES` the window still draws on demand.
                if let qaDir {
                    // An `agent` file there sends its text to the AI agent.
                    let agentRequest = qaDir + "/agent"
                    if FileManager.default.fileExists(atPath: agentRequest),
                       let prompt = try? String(contentsOfFile: agentRequest, encoding: .utf8) {
                        try? FileManager.default.removeItem(atPath: agentRequest)
                        window?.qaRunAgent(prompt.trimmingCharacters(in: .whitespacesAndNewlines))
                    }
                    let request = qaDir + "/request"
                    if FileManager.default.fileExists(atPath: request),
                       let target = try? String(contentsOfFile: request, encoding: .utf8) {
                        try? FileManager.default.removeItem(atPath: request)
                        if let shot = Self.visualCapture(ctx, scaleOverride: nil) {
                            writeBMP(width: shot.width, height: shot.height, bgra: shot.bytes,
                                     to: target.trimmingCharacters(in: .whitespacesAndNewlines))
                        }
                    }
                }
                if let capturePath, !captured, let window, !window.isBusy {
                    idleFrames += 1
                    if idleFrames >= 8 {
                        captured = true
                        let scale: CGFloat? = captureScale > 0 ? CGFloat(captureScale) : nil
                        if let shot = Self.visualCapture(ctx, scaleOverride: scale) {
                            writeBMP(width: shot.width, height: shot.height, bgra: shot.bytes, to: capturePath)
                        }
                        ctx.requestQuit()
                    }
                }
            },
            // Close shells, running programs, language servers, emulators and the debugger.
            onTerminate: {
                MainActor.assumeIsolated {
                    window?.shutdown()
                    if window?.restartsAfterQuit == true { WorkspaceWindow.launchAgain() }
                    if let installer = window?.installerAfterQuit { UpdateController.launch(installer) }
                }
            }
        )
        if result != 0 { exit(result) }
    }

    static func visualCapture(_ context: AlloyAppContext, scaleOverride: CGFloat?) -> (width: Int, height: Int, bytes: [UInt8])? {
        #if os(macOS)
        let renderer = context.renderer
        let session = context.session
        let scale = scaleOverride ?? context.contentScale
        let width = Int((context.viewportSize.width * scale).rounded())
        let height = Int((context.viewportSize.height * scale).rounded())
        let descriptor = GfxTextureDescriptor(pixelFormat: renderer.drawablePixelFormat, width: width, height: height,
                                              usage: [.renderTarget, .shaderRead], storageMode: .shared)
        guard width > 0, height > 0, let texture = session.device.makeTexture(descriptor: descriptor) as? MetalTexture else {
            return nil
        }
        let previous = renderer.contentScale
        renderer.contentScale = scale
        defer { renderer.contentScale = previous }
        session.queue.waitUntilIdle()
        session.queue.beginFrame()
        guard let command = session.queue.makeCommandBuffer() else { return nil }
        renderer.draw(into: command, colorTexture: texture, frameSlot: session.queue.currentFrameSlot, loadAction: .clear)
        command.commit()
        session.queue.waitUntilIdle()
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        bytes.withUnsafeMutableBytes { buffer in
            if let address = buffer.baseAddress {
                texture.mtlTexture.getBytes(address, bytesPerRow: width * 4,
                                            from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
            }
        }
        return (width, height, bytes)
        #else
        return context.captureOffscreenBGRA(scaleOverride: scaleOverride)
        #endif
    }

    /// Startup splash: the art from Assets/Splash and the app's IBM Plex fonts. On Windows the
    /// version comes from the executable's VERSIONINFO; on macOS from the bundle.
    private static var splash: AlloySplash {
        let image = ChillIcons.shared.assetsRoot?.appendingPathComponent("Splash/splash.png")
        let fonts = Bundle.chillItResources.resourceURL?.appendingPathComponent("Fonts")
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        return AlloySplash(
            imagePath: image.flatMap { FileManager.default.fileExists(atPath: $0.path) ? WorkspacePaths.display($0) : nil },
            title: "ChillIt IDE",
            subtitle: version,
            tagline: L("Calm, fast editing for every project"),
            fontDirectory: fonts.map(WorkspacePaths.display))
    }

    static func loadFontData(named name: String) -> Data? {
        guard let url = Bundle.chillItResources.url(forResource: name, withExtension: "ttf", subdirectory: "Fonts") else {
            return nil
        }
        return try? Data(contentsOf: url)
    }

    /// Registers IBM Plex Mono as `.mono` (used by `CodeEditorWidget`) and
    /// IBM Plex Sans SemiBold as `.custom("semibold")` for headings and alerts.
    static func registerFonts(device: any GfxDevice) {
        #if os(Windows)
        let italicPath = (ProcessInfo.processInfo.environment["SystemRoot"] ?? "C:\\Windows") + "/Fonts/segoeuii.ttf"
        #elseif os(macOS)
        let italicPath = "/System/Library/Fonts/Supplemental/Arial Italic.ttf"
        #endif
        #if os(Windows) || os(macOS)
        if let data = try? Data(contentsOf: URL(fileURLWithPath: italicPath)) {
            _ = try? FontRegistry.shared.register(ttfData: data, for: .custom("italic"), device: device, atlasSize: 1024)
        }
        #endif
        if let monoData = loadFontData(named: "IBMPlexMono-Regular") {
            do {
                try FontRegistry.shared.register(ttfData: monoData, for: .mono, device: device, atlasSize: 2048)
            } catch {
                print("ChillIt: could not load IBM Plex Mono: \(error)")
            }
        } else {
            print("ChillIt: IBM Plex Mono is missing from the bundle; code uses the UI font.")
        }

        if let semiBoldData = loadFontData(named: "IBMPlexSans-SemiBold") {
            do {
                try FontRegistry.shared.register(ttfData: semiBoldData, for: .custom("semibold"),
                                                 device: device, atlasSize: 1024)
            } catch {
                print("ChillIt: could not load IBM Plex Sans SemiBold: \(error)")
            }
        }
    }

    static func writeBMP(width: Int, height: Int, bgra: [UInt8], to path: String) {
        let pixelBytes = width * height * 4
        guard bgra.count >= pixelBytes else { return }
        let fileSize = UInt32(54 + pixelBytes)
        var data = Data(capacity: Int(fileSize))
        func u16(_ v: UInt16) { var x = v.littleEndian; withUnsafeBytes(of: &x) { data.append(contentsOf: $0) } }
        func u32(_ v: UInt32) { var x = v.littleEndian; withUnsafeBytes(of: &x) { data.append(contentsOf: $0) } }
        func i32(_ v: Int32) { var x = v.littleEndian; withUnsafeBytes(of: &x) { data.append(contentsOf: $0) } }
        // BITMAPFILEHEADER (14 bytes)
        data.append(contentsOf: [0x42, 0x4D])
        u32(fileSize); u16(0); u16(0); u32(54)
        // BITMAPINFOHEADER (40 bytes), negative height = top-down BGRA
        u32(40); i32(Int32(width)); i32(-Int32(height))
        u16(1); u16(32); u32(0); u32(UInt32(pixelBytes))
        i32(2835); i32(2835); u32(0); u32(0)
        data.append(contentsOf: bgra.prefix(pixelBytes))
        try? data.write(to: URL(fileURLWithPath: path))
    }
}
