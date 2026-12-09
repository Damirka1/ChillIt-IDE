import AlloyApp
import Foundation

@main
struct ChillItIDE {
    @MainActor
    static func main() {
        var window: WorkspaceWindow?
        let appearance = Appearance.saved
        let palette = ChillPalette.of(appearance)
        let result = AlloyApplication.run(
            configuration: .init(
                title: "ChillIt IDE",
                initialWidth: 1100,
                initialHeight: 740,
                minimumWidth: 640,
                darkTitleBar: appearance == .dark,
                clearColor: palette.clearColor,
                redrawPolicy: .onDemand
            ),
            buildRoot: { context in
                guard let renderer = context.textRenderer else { return Widget() }
                registerCodeFont(device: context.renderer.device)
                let workspace = WorkspaceWindow(context: context, renderer: renderer, appearance: appearance)
                window = workspace
                // `-key value` pairs are UserDefaults overrides, not paths.
                if let path = CommandLine.arguments.dropFirst().first, !path.hasPrefix("-") {
                    workspace.open(path: path)
                }
                return workspace.root
            },
            onFrame: { _, _ in window?.update() }
        )
        if result != 0 { exit(result) }
    }

    /// IBM Plex Mono becomes the `.mono` font, which `CodeEditorWidget` uses for code.
    private static func registerCodeFont(device: any GfxDevice) {
        guard let url = Bundle.module.url(forResource: "IBMPlexMono-Regular", withExtension: "ttf",
                                          subdirectory: "Fonts"),
              let data = try? Data(contentsOf: url) else {
            print("ChillIt: IBM Plex Mono is missing from the bundle; code uses the UI font.")
            return
        }
        do {
            try FontRegistry.shared.register(ttfData: data, for: .mono, device: device, atlasSize: 2048)
        } catch {
            print("ChillIt: could not load IBM Plex Mono: \(error)")
        }
    }
}
