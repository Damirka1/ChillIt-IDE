#if os(macOS)
import AlloyApp
import AlloyUI
@testable import ChillItCore
@testable import ChillItIDE
import Foundation
import Testing

/// macOS draws these over the window; a picture from memory has none.
private final class WindowButtons: AlloyUI.Widget {
    override init() {
        super.init()
        isHitTestVisible = false
        for color in [SIMD4<Float>(1, 0.37, 0.34, 1), SIMD4(1, 0.74, 0.18, 1), SIMD4(0.16, 0.78, 0.25, 1)] {
            let light = RectangleWidget()
            light.color = color
            light.cornerRadius = 6
            addChild(light)
        }
    }
    override func layoutSubviews() {
        for (index, light) in children.enumerated() { light.frame = CGRect(x: 10 + CGFloat(index) * 23, y: 14, width: 12, height: 12) }
    }
}

/// Draws the pictures of the README from made-up data:
/// CHILLIT_README=1 CHILLIT_SHOTS=<folder> swift test --filter ReadmeScreenshots
@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["CHILLIT_README"] != nil))
struct ReadmeScreenshots {
    private let size = CGSize(width: 1440, height: 860)

    private func harness(_ appearance: Appearance = .light) throws -> WindowHarness {
        let harness = try #require(try WindowHarness(size: size, appearance: appearance))
        harness.window.root.addChild(WindowButtons())
        return harness
    }

    /// A small Swift package with a server, an Android app and a native library next to it.
    private func project() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("readme-" + UUID().uuidString).appendingPathComponent("Orders")
        let calculator = """
        import Foundation

        /// Adds up an order: lines, tax and shipping.
        struct OrderCalculator {
            let taxRate: Decimal

            func subtotal(_ order: Order) -> Decimal {
                order.lines.reduce(0) { $0 + $1.total }
            }

            func tax(_ order: Order) -> Decimal {
                subtotal(order) * taxRate
            }

            /// What the customer pays.
            func grandTotal(_ order: Order) -> Decimal {
                let subtotal = subtotal(order)
                let shipping: Decimal = subtotal > 100 ? 0 : 9.90
                return subtotal + tax(order) + shipping
            }
        }

        """
        let files = [
            "Package.swift": "// swift-tools-version: 6.2\nimport PackageDescription\n\nlet package = Package(name: \"Orders\", targets: [.executableTarget(name: \"Orders\")])\n",
            "Sources/Orders/OrderCalculator.swift": calculator,
            "Sources/Orders/Order.swift": "import Foundation\n\nstruct Order {\n    struct Line {\n        let name: String\n        let price: Decimal\n        let count: Int\n        var total: Decimal { price * Decimal(count) }\n    }\n\n    var lines: [Line] = []\n}\n",
            "Sources/Orders/main.swift": "import Foundation\n\nlet order = Order(lines: [.init(name: \"Keyboard\", price: 79, count: 1)])\nprint(OrderCalculator(taxRate: 0.12).grandTotal(order))\n",
            "android/settings.gradle.kts": "rootProject.name = \"OrdersMobile\"\ninclude(\":app\")\n",
            "android/app/build.gradle.kts": "plugins { id(\"com.android.application\") }\n",
            "server/settings.gradle.kts": "rootProject.name = \"orders-server\"\n",
            "server/build.gradle.kts": "plugins { kotlin(\"jvm\"); application }\n",
            "native/CMakeLists.txt": "cmake_minimum_required(VERSION 3.20)\nproject(pricing C)\n",
            ".gitignore": ".build/\n", "README.md": "# Orders\n"
        ]
        for (path, text) in files {
            let url = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        let git = try GitClient.initializeRepository(at: root)
        try git.git(["config", "user.name", "Alex M."])
        try git.git(["config", "user.email", "alex@example.com"])
        try git.git(["add", "-A"])
        try git.git(["commit", "-q", "-m", "Calculate orders"])
        return root
    }

    private func wait(_ harness: WindowHarness, _ seconds: Double) { _ = harness.run(until: { false }, limit: seconds) }

    private func open(_ harness: WindowHarness, _ root: URL, file: String? = nil) {
        harness.window.open(path: root.path)
        _ = harness.run(until: { harness.window.gitSnapshot != nil && !harness.window.runConfigurations.isEmpty })
        if let file { harness.window.open(path: root.appendingPathComponent(file).path) }
        wait(harness, 1)
    }

    private func answer(_ harness: WindowHarness, _ text: [String]) throws -> FakeAI {
        let server = try FakeAI(answer: text)
        _ = harness.run(until: { server.port != 0 })
        var ai = harness.window.settings.ai
        ai.enabled = true
        ai.agentMode = false
        let id = ai.activeChatProfile.id
        if let index = ai.profiles.firstIndex(where: { $0.id == id }) {
            ai.profiles[index].baseURL = "http://127.0.0.1:\(server.port)/v1"
            ai.profiles[index].name = "Local model"
        }
        harness.window.settings.ai = ai
        harness.window.rightPanel.aiPane.syncSettings(ai)
        return server
    }

    private var profile: OPProfile { get throws { try OPProfile(issuer: nil, server: "https://projects.example", client: "example") } }

    @Test(.timeLimit(.minutes(5))) func assistantAndRunMenu() throws {
        let harness = try harness(), window = harness.window, root = try project()
        defer { window.shutdown(); try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
        open(harness, root, file: "Sources/Orders/OrderCalculator.swift")
        wait(harness, 12)   // the language server
        window.toggleRunMenu()
        harness.shot("run-configurations")
        window.dismissDropdown()

        let server = try answer(harness, ["""
        `grandTotal` adds the lines of the order, the tax and the shipping. Shipping is **free above 100** and costs 9.90 otherwise.

        One improvement: give both numbers a name, so that a change of the rule is one line.

        ```swift
        private static let freeShippingFrom: Decimal = 100
        private static let shippingPrice: Decimal = 9.90

        func shipping(_ subtotal: Decimal) -> Decimal {
            subtotal > Self.freeShippingFrom ? 0 : Self.shippingPrice
        }
        ```
        """])
        window.showRightTool(.ai)
        wait(harness, 1)
        window.rightPanel.aiPane.sendPrompt("What does grandTotal do, and what would you improve?")
        _ = harness.run(until: { !window.rightPanel.aiPane.isStreaming })
        harness.context.inputHandler.resignFirstResponder()
        harness.shot("ai-assistant")
        _ = server.port
    }

    @Test(.timeLimit(.minutes(5))) func commitMessage() throws {
        let harness = try harness(), window = harness.window, root = try project()
        defer { window.shutdown(); try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
        let file = root.appendingPathComponent("Sources/Orders/OrderCalculator.swift")
        let text = try String(contentsOf: file, encoding: .utf8)
            .replacingOccurrences(of: "    let taxRate: Decimal\n", with: "    let taxRate: Decimal\n    var freeShippingFrom: Decimal = 100\n    var shippingPrice: Decimal = 9.90\n")
            .replacingOccurrences(of: "subtotal > 100 ? 0 : 9.90", with: "subtotal > freeShippingFrom ? 0 : shippingPrice")
        try Data(text.utf8).write(to: file)
        open(harness, root, file: "Sources/Orders/OrderCalculator.swift")
        window.showSidebarTool(.commit)
        _ = harness.run(until: { !window.commitPane.selectedPaths.isEmpty })
        let server = try answer(harness, ["Make the shipping rule configurable\n\n", "The free shipping limit and the price were numbers inside grandTotal."])
        window.commitPane.onWriteMessage("", window.commitPane.selectedPaths)
        _ = harness.run(until: { !window.commitPane.isWriting })
        wait(harness, 8)
        harness.shot("commit-message")
        _ = server.port
    }

    @Test(.timeLimit(.minutes(5)), arguments: ["kanban", "kanban-drag", "gantt", "gantt-dark"]) func planning(_ name: String) throws {
        let harness = try harness(name == "gantt-dark" ? .dark : .light), window = harness.window, root = try project()
        defer { window.shutdown(); try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
        open(harness, root)
        window.showSidebarTool(.project)   // the board needs the room
        window.openOpenProjectTab()
        harness.step()
        let panel = window.openProject
        panel.showSample(try profile, view: name.hasPrefix("gantt") ? .gantt : .kanban)
        _ = harness.run(until: { !panel.planningStore.isLoading && !panel.planningStore.lanes.isEmpty || !panel.planningStore.dependencies.isEmpty })
        wait(harness, 2)
        let input = harness.context.inputHandler
        func drag(_ points: (CGPoint, CGPoint)) {
            let (from, to) = points
            input.handleTouchesBegan(at: from, viewportSize: size)
            for step in 1...12 {
                input.handleTouchesMoved(at: CGPoint(x: from.x + (to.x - from.x) * CGFloat(step) / 12, y: from.y + (to.y - from.y) * CGFloat(step) / 12))
                harness.step()
            }
            wait(harness, 1)
        }
        if name == "kanban-drag" { drag(try #require(panel.board.previewDragPoints(toLane: 1))) }
        if name.hasPrefix("gantt") {
            let chart = try #require(panel.timelineChart)
            for _ in 0..<40 where (chart.barCenter(2011)?.y ?? .infinity) > 420 {
                _ = chart.scroll(by: CGPoint(x: 0, y: 40))
                harness.step()
            }
            if name == "gantt" { drag(try #require(chart.previewDragPoints(task: 2011, days: 4))) }
        }
        harness.shot("openproject-" + name)
        input.handleTouchesCancelled()
    }

    @Test(.timeLimit(.minutes(5))) func breakdownAndToday() throws {
        let harness = try harness(), window = harness.window, root = try project()
        defer { window.shutdown(); try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
        open(harness, root)
        window.openOpenProjectTab()
        harness.step()
        let panel = window.openProject, task = try OPDraft.sampleToStart()
        panel.showSampleTask(try profile, task)
        let story = OPChoice(2, "User story"), chore = OPChoice(1, "Task")
        var plan = OPBreakdown(parent: task.original, items: [
            .init(subject: "Create the employee_time_logs table", details: "A migration with indexes on user and date.", minutes: 240, points: 3, type: story),
            .init(subject: "Move historical entries", details: "A repeatable script, checked on a copy.", minutes: 600, after: [0], points: 5, type: story),
            .init(subject: "Calculate absences in their own service", details: "Without reading time entries.", minutes: 960, after: [0], points: 8, type: story),
            .init(subject: "Switch the reports over", details: "Both reports read the new table.", minutes: 300, after: [1, 2], points: 3, type: story),
            .init(subject: "Remove the old columns", details: "After one release without errors.", minutes: 60, after: [3], type: chore)
        ])
        plan.types = [chore, story]
        plan.pointTypes = [2]
        panel.reviewBreakdown(plan)
        harness.shot("openproject-breakdown")
    }

    /// Runs the app of the Android project CHILLIT_README_ANDROID on an emulator.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["CHILLIT_README_ANDROID"] != nil), .timeLimit(.minutes(10))) func android() throws {
        let root = URL(fileURLWithPath: ProcessInfo.processInfo.environment["CHILLIT_README_ANDROID"] ?? "")
        let harness = try harness(), window = harness.window
        defer { window.shutdown() }
        window.open(path: root.path)
        let ready = harness.run(until: { !(window.runToolbarGroup.device?.name ?? "…").hasSuffix("…") }, limit: 30)
        #expect(ready)
        let source = FileManager.default.enumerator(at: root.appendingPathComponent("app/src"), includingPropertiesForKeys: nil)?
            .compactMap { $0 as? URL }.first { $0.lastPathComponent == "MainActivity.kt" }
        if let source { window.open(path: source.path) }
        window.runSelected()
        let shown = harness.run(until: { window.rightPanel.androidPane.screenView.hasPicture }, limit: 400)
        #expect(shown)
        wait(harness, 12)
        window.showBottomTool(.logcat)
        wait(harness, 6)
        harness.shot("android")
        window.stopRun()
    }

    @Test(.timeLimit(.minutes(5))) func today() throws {
        let harness = try harness(), window = harness.window, root = try project()
        defer { window.shutdown(); try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
        open(harness, root)
        window.openOpenProjectTab()
        harness.step()
        window.openProject.showSample(try profile, view: .table)
        harness.step()
        window.openProject.presentStandup()
        harness.shot("openproject-today")
    }

    /// Every page of the settings and the start screen, to look through after a change of texts.
    @Test(.timeLimit(.minutes(5))) func settings() throws {
        let harness = try harness(), window = harness.window
        defer { window.shutdown() }
        harness.step()
        harness.shot("start")
        for page in 0..<14 {
            window.settingsCategory = page
            window.presentSettings()
            window.settingsOverlay?.showImmediately()
            wait(harness, 0.5)
            harness.shot("settings-\(page)")
            window.dismissSettings()
            wait(harness, 0.5)
        }
    }
}
#endif
