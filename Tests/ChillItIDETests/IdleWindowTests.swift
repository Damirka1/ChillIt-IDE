import ChillItCore
import Foundation
import Testing
@testable import ChillItIDE

/// With nothing happening the window must stop drawing. A widget that invalidates itself on every
/// layout or every frame keeps it drawing forever, which costs a good part of a core.
@MainActor
@Suite(.serialized)
struct IdleWindowTests {
    private func project() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("chillit-idle-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try "# Notes\n\nSome *text* with a [link](https://example.com).\n\n| A | B |\n|---|---|\n| 1 | 2 |\n\n```json\n{\"a\": 1}\n```\n"
            .write(to: folder.appendingPathComponent("Notes.md"), atomically: true, encoding: .utf8)
        try "{\n  \"name\": \"demo\",\n  \"items\": [1, 2, 3]\n}\n"
            .write(to: folder.appendingPathComponent("data.json"), atomically: true, encoding: .utf8)
        let large = (0..<60_000).map { "line \($0) of a large log file with some text" }.joined(separator: "\n")
        try large.write(to: folder.appendingPathComponent("large.log"), atomically: true, encoding: .utf8)
        // One empty page, with the offsets a PDF reader needs.
        var pdf = "%PDF-1.4\n", offsets: [Int] = []
        for body in ["<</Type/Catalog/Pages 2 0 R>>", "<</Type/Pages/Kids[3 0 R]/Count 1>>", "<</Type/Page/Parent 2 0 R/MediaBox[0 0 300 400]>>"] {
            offsets.append(pdf.utf8.count)
            pdf += "\(offsets.count) 0 obj\(body)endobj\n"
        }
        let table = pdf.utf8.count
        pdf += "xref\n0 4\n0000000000 65535 f \n" + offsets.map { String(format: "%010d 00000 n \n", $0) }.joined()
        try (pdf + "trailer<</Size 4/Root 1 0 R>>\nstartxref\n\(table)\n%%EOF").write(to: folder.appendingPathComponent("page.pdf"), atomically: true, encoding: .utf8)
        return folder
    }

    // `#expect` prints the objects named in its condition, and printing the window never ends:
    // conditions here are plain Bools.
    @Test(.timeLimit(.minutes(5))) func everyPanelLetsTheWindowSleep() throws {
        guard let harness = try WindowHarness() else { return }   // no Metal device
        let window = harness.window
        defer { window.shutdown() }
        let folder = try project()
        defer { try? FileManager.default.removeItem(at: folder) }

        func check(_ name: String, _ open: () -> Void = {}, close: () -> Void = {}) {
            open()
            // A focused text field blinks its caret, which is a reason to draw.
            for _ in 0..<3 { harness.step() }
            harness.context.inputHandler.resignFirstResponder()
            let slept = harness.sleeps()
            #expect(slept, "\(name) keeps the window drawing:\n\(harness.wakeReport)")
            close()
        }

        check("OpenProject table")   // the demo tab opens by itself
        check("Empty folder view", { window.open(path: folder.path) })
        let opened = harness.run(until: { window.openFolder != nil && !window.isOpening })
        #expect(opened)
        check("Project tree")
        for file in ["data.json", "Notes.md", "large.log", "page.pdf"] {
            window.open(path: folder.appendingPathComponent(file).path)
            let shown = harness.run(until: { window.displayedDocumentURL?.lastPathComponent == file })
            #expect(shown, "\(file) did not open")
            check(file)
        }
        check("Find", { window.openFind(replace: false) }, close: { window.closeFind() })
        check("Replace", { window.openFind(replace: true) }, close: { window.closeFind() })
        for tool in [RightToolPanel.Tool.ai, .notifications, .structure, .android] {
            check("Right panel: \(tool)", { window.showRightTool(tool) })
        }
        for tool in [BottomHost.Tool.problems, .run, .debug, .git, .tests, .packages, .terminal, .logcat] {
            check("Bottom panel: \(tool)", { window.showBottomTool(tool) })
        }
        check("Commit panel", { window.showSidebarTool(.commit) }, close: { window.showSidebarTool(.project) })
        check("Main menu", { window.toggleMainMenu() }, close: { window.dismissDropdown() })
        check("Project menu", { window.toggleProjectMenu() }, close: { window.dismissDropdown() })
        for mode in [QuickSearchOverlay.Mode.files, .text, .symbols, .recent] {
            check("Search: \(mode)", { window.presentSearchEverywhere(mode) }, close: { window.dismissSearchEverywhere() })
        }
        check("Settings", { window.presentSettings() }, close: { window.dismissSettings() })
        check("New project", { window.presentNewProject() }, close: { window.dismissNewProject() })
        check("Run configurations", { window.presentRunConfigurations(adding: true) },
              close: { window.dismissRunConfigurationEditor() })
        check("OpenProject with panels", { window.openOpenProjectTab() })
        let profile = try OPProfile(issuer: "https://login.example/realms/demo", server: "https://projects.example", client: "example")
        for view in [OPWorkspaceView.kanban, .gantt, .table] {
            check("OpenProject: \(view)", { window.openProject.showSample(profile, view: view) })
        }
        check("Light theme", { window.setAppearance(.light) })
        // A notification waits for its own timer, not by drawing until it is due.
        window.notifications.post(kind: .info, title: "Saved", message: "Done")
        check("Notification")
        let waiting = window.notifications.hasTimedBalloons
        let dismissed = harness.sleepsUntil({ !window.notifications.hasTimedBalloons }, limit: 12)
        #expect(waiting && dismissed)
    }
}
