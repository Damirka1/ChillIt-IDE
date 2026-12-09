import AlloyApp
import Foundation

@main
struct ChillItIDE {
    @MainActor
    static func main() {
        var window: WorkspaceWindow?
        let appearance = Appearance.saved
        let palette = ChillPalette.of(appearance)
        let capturePath = UserDefaults.standard.string(forKey: "capture.path")
        let captureScale = UserDefaults.standard.double(forKey: "capture.scale")
        var idleFrames = 0
        var captured = false
        let fontSource: WidgetFontSource = loadFontData(named: "IBMPlexSans-Regular")
            .map(WidgetFontSource.ttf) ?? .bundled
        let result = AlloyApplication.run(
            configuration: .init(
                title: "ChillIt IDE",
                initialWidth: 1100,
                initialHeight: 740,
                minimumWidth: 640,
                darkTitleBar: appearance == .dark,
                titleBar: .custom,
                iconPath: ChillIcons.shared.windowsIconPath,
                fontSource: fontSource,
                clearColor: palette.clearColor,
                redrawPolicy: capturePath == nil ? .onDemand : .automatic
            ),
            buildRoot: { context in
                guard let renderer = context.textRenderer else { return Widget() }
                ChillIcons.shared.configure(store: context.renderer.imageStore, scale: context.contentScale)
                registerFonts(device: context.renderer.device)
                let workspace = WorkspaceWindow(context: context, renderer: renderer, appearance: appearance)
                window = workspace
                // `-key value` pairs are UserDefaults overrides, not paths.
                if let path = CommandLine.arguments.dropFirst().first, !path.hasPrefix("-") {
                    workspace.open(path: path)
                } else {
                    workspace.restoreSession()
                }
                return workspace.root
            },
            onFrame: { ctx, _ in
                window?.update()
                if let capturePath, !captured, let window, !window.isBusy {
                    idleFrames += 1
                    if idleFrames >= 8 {
                        captured = true
                        let scale: CGFloat? = captureScale > 0 ? CGFloat(captureScale) : nil
                        if let shot = ctx.captureOffscreenBGRA(scaleOverride: scale) {
                            writeBMP(width: shot.width, height: shot.height, bgra: shot.bytes, to: capturePath)
                        }
                        ctx.requestQuit()
                    }
                }
            }
        )
        // Close shells, running programs, language servers and the debugger with the window.
        window?.shutdown()
        if result != 0 { exit(result) }
    }

    private static func loadFontData(named name: String) -> Data? {
        guard let url = Bundle.module.url(forResource: name, withExtension: "ttf", subdirectory: "Fonts") else {
            return nil
        }
        return try? Data(contentsOf: url)
    }

    /// Registers IBM Plex Mono as `.mono` (used by `CodeEditorWidget`) and
    /// IBM Plex Sans SemiBold as `.custom("semibold")` for headings and alerts.
    private static func registerFonts(device: any GfxDevice) {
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

    private static func writeBMP(width: Int, height: Int, bgra: [UInt8], to path: String) {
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
