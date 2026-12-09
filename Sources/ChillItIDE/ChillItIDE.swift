import AlloyApp
import Foundation

@main
struct ChillItIDE {
    @MainActor
    static func main() {
        var window: WorkspaceWindow?
        let lightTheme = UserDefaults.standard.bool(forKey: WorkspaceWindow.lightThemeKey)
        let result = AlloyApplication.run(
            configuration: .init(
                title: "ChillIt IDE",
                initialWidth: 1100,
                initialHeight: 740,
                minimumWidth: 640,
                darkTitleBar: !lightTheme,
                redrawPolicy: .onDemand
            ),
            buildRoot: { context in
                guard let renderer = context.textRenderer else { return Widget() }
                let workspace = WorkspaceWindow(renderer: renderer, input: context.inputHandler)
                window = workspace
                if let path = CommandLine.arguments.dropFirst().first {
                    workspace.open(path: path)
                }
                return workspace.root
            },
            onFrame: { _, _ in window?.update() }
        )
        if result != 0 { exit(result) }
    }
}
