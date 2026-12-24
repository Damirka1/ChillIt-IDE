#if os(macOS)
import AlloyApp
import AlloyUI
@testable import ChillItCore
@testable import ChillItIDE
import Foundation
import Testing

/// Pictures of the tool windows with much and long content, in a small light and a large dark window. They are for the eye:
/// `CHILLIT_SHOTS=<folder> CHILLIT_LANGUAGE=russian swift test --filter HeavyScreens`
@MainActor @Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["CHILLIT_SHOTS"] != nil))
struct HeavyScreens {
    enum Format: String, CaseIterable, Sendable {
        case small, large
        var size: CGSize { self == .small ? CGSize(width: 1000, height: 660) : CGSize(width: 2400, height: 1300) }
        var appearance: Appearance { self == .small ? .light : .dark }
    }

    private nonisolated static func git(_ folder: URL, _ commands: [[String]]) throws {
        for command in [["init", "-q", "-b", "main"], ["config", "user.name", "T"], ["config", "user.email", "t@t"], ["config", "commit.gpgsign", "false"]] + commands {
            _ = try ProcessRunner.run("git", command, in: folder)
        }
    }

    private nonisolated static let source = (0..<60).map { "    func calculateDeliveryPriceForRegion\($0)(order: CustomerOrder, discount: Decimal) -> Decimal { order.total * discount } // TODO: check the rounding of region \($0)" }

    @Test(.timeLimit(.minutes(5)), arguments: Format.allCases) func toolWindows(_ format: Format) throws {
        let long = "Sources/Warehouse/Infrastructure/Persistence/Repositories/CustomerOrderDeliveryPriceRepository.swift"
        guard let project = try WindowProject(size: format.size, appearance: format.appearance, { folder in
            let files = [long: (["struct CustomerOrderDeliveryPriceRepository {"] + Self.source + ["}"]).joined(separator: "\n"),
                         "Package.swift": "// swift-tools-version: 6.0\nimport PackageDescription\nlet package = Package(name: \"Warehouse\", targets: [.target(name: \"Warehouse\"), .testTarget(name: \"WarehouseTests\")])\n",
                         "Tests/WarehouseTests/A.swift": "import Testing\n@Test func a() {}\n",
                         "api.http": "### Orders of a customer with everything that belongs to them, page by page\nGET https://api.example.com/v2/customers/18446744073709551615/orders?include=items,delivery,payments&sort=-created&page=2&size=100\nAccept: application/json\n"]
            for (name, text) in files {
                let url = folder.appendingPathComponent(name)
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try FileIOGate.write(Data(text.utf8), to: url)
            }
            try Self.git(folder, [["add", "-A"], ["commit", "-qm", "First"], ["checkout", "-qb", "feature/OPS-1842-recalculate-delivery-price-for-remote-regions"]])
        }) else { return }
        defer { project.close() }
        let window = project.window
        func shot(_ name: String) { project.steps(); project.harness.shot("\(format.rawValue)-\(name)") }
        _ = project.run(until: { window.gitSnapshot != nil })
        try project.show(long)

        let pulls = window.pullsPane
        let requests = (0..<30).map { index in
            ###"{"number":\###(1200 - index),"title":"\###(index % 3 == 0 ? "Пересчитать стоимость доставки в удалённые регионы и показать её покупателю до оформления заказа" : "Fix rounding \(index)")","author":{"login":"konstantin-konstantinopolsky"},"headRefName":"\###(index == 0 ? "feature/OPS-1842-recalculate-delivery-price-for-remote-regions" : "fix/\(index)")","baseRefName":"main","url":"https://github.com/o/r/pull/1","isDraft":\###(index % 4 == 1),"reviewDecision":"CHANGES_REQUESTED","body":"## Что сделано\r\n\r\n- Стоимость считается по **региону** и весу, правила лежат в `DeliveryRules.swift`\r\n- Добавлены [тесты](https://example.com)\r\n\r\n```swift\r\nlet price = rules.price(for: order)\r\n```\r\n\r\n- [x] Проверено на стенде\r\n- [ ] Документация","updatedAt":"2026-12-20T10:00:00Z","statusCheckRollup":[{"name":"Build and test on macOS (arm64)","status":"COMPLETED","conclusion":"\###(index % 2 == 0 ? "FAILURE" : "SUCCESS")"},{"name":"Build and test on Windows (x64)","status":"COMPLETED","conclusion":"\###(index % 2 == 0 ? "FAILURE" : "SUCCESS")"}]}"###
        }
        let list = try PullRequest.list(Data("[\(requests.joined(separator: ","))]".utf8))
        window.showBottomTool(.pulls)
        // The real answer first: this folder has no repository on GitHub.
        _ = project.run(until: { false }, limit: 3)
        pulls.show(.success(list), branch: list[0].branch)
        pulls.show(files: [long, "Package.swift", "Sources/Warehouse/Domain/DeliveryRules.swift", "Sources/Warehouse/Domain/CustomerOrder.swift"].map { ($0, "") }, of: 1200)
        pulls.tree.expandedIDs.insert(1200)
        shot("pulls")
        pulls.show(.failure(HTTPRequestError("gh: To use GitHub CLI in a non-interactive environment, set the GH_TOKEN environment variable. Alternatively run gh auth login and choose the account that can read this repository.")), branch: "")
        shot("pulls-failed")

        let http = window.httpPane
        window.showBottomTool(.http)
        http.environmentName = "production-eu-central"
        http.begin("Orders of a customer with everything that belongs to them, page by page")
        let body = "[" + (0..<80).map { #"{"id":\#($0),"customer":"Константин","note":"\#(String(repeating: "a long note ", count: 30))","items":[1,2,3],"paid":true}"# }.joined(separator: ",") + "]"
        http.finish(.success(HTTPResponse(status: 422, headers: [.init(name: "Content-Type", value: "application/json; charset=utf-8"),
            .init(name: "Set-Cookie", value: String(repeating: "session=0123456789abcdef;", count: 20))], body: Data(body.utf8), seconds: 1.234, isCut: false)))
        shot("http")
        http.finish(.failure(HTTPRequestError("A server with the specified hostname could not be found: api.example.com. Check the address and the connection to the network, then try again.")))
        shot("http-failed")

        let hierarchy = window.hierarchyPane
        window.showBottomTool(.hierarchy)
        let place = LSPLocation(url: project.folder.appendingPathComponent(long), line: 1, character: 4)
        func item(_ name: String, _ count: Int) -> LSPHierarchy.Item {
            .init(name: name, detail: "Warehouse.Infrastructure.Persistence.CustomerOrderDeliveryPriceRepository", kind: 6, place: place, count: count, raw: ["uri": .string(name)])
        }
        hierarchy.start([item("calculateDeliveryPriceForRegion(order:discount:options:completionHandler:)", 1)])
        hierarchy.add((0..<14).map { item("recalculateEverythingForCustomer\($0)(order:discount:)", $0) }, under: 0)
        shot("hierarchy")

        let tests = window.testsPane
        window.showBottomTool(.tests)
        _ = project.run(until: { tests.activeTarget != nil }, limit: 20)
        if let target = tests.activeTarget {
            let trace = "Expectation failed: (repository.price(for: order) → 1234.56) == (rules.price(for: order) → 1234.57)\n" + String(repeating: "at line of the stack trace\n", count: 20)
            var results: [TestCaseResult] = []
            for index in 0..<40 {
                let status: TestCaseResult.Status = index == 3 ? .failed : index % 7 == 5 ? .skipped : .passed
                results.append(TestCaseResult(scope: "a", suite: "CustomerOrderDeliveryPriceRepositoryTests\(index / 10)",
                                              name: "calculatesTheDeliveryPriceForRemoteRegionsWithDiscount\(index)()", selector: "a", status: status, duration: Double(index) / 9, output: index == 3 ? trace : "", location: nil))
            }
            var report = TestRunReport(tests: results, output: "ok", error: nil)
            var files = [project.folder.path + "/" + long: [1: 1, 2: 1, 3: 0]]
            for index in 1..<25 { files[project.folder.path + "/Sources/Warehouse/Infrastructure/Persistence/Part\(index).swift"] = [1: index % 3, 2: 1, 3: index % 2] }
            report.coverage = TestCoverage(files: files)
            tests.finish(tests.begin(.runAllWithCoverage, target: target), .success(report))
        }
        shot("tests")
        window.showBottomTool(.todo)
        _ = project.run(until: { window.todoPane.todos.count >= 60 })
        shot("todo")
        window.showBottomTool(.debug)
        shot("debug")
    }

    private nonisolated static func prices(_ word: String) -> String {
        let comment = String(repeating: "price ", count: 25)
        return (0..<40).map { $0 % 8 == 3 ? "let deliveryPriceForRegion\($0) = \(word) // \(comment)" : "let line\($0) = price" }.joined(separator: "\n") + "\n"
    }

    @Test(.timeLimit(.minutes(5)), arguments: Format.allCases) func conflictsAndReplace(_ format: Format) throws {
        let branch = "feature/OPS-1842-recalculate-delivery-price-for-remote-regions"
        guard let project = try WindowProject(size: format.size, appearance: format.appearance, { folder in
            func write(_ word: String) throws { for name in ["CustomerOrderDeliveryPrice.swift", "Other.swift"] { try FileIOGate.write(Data(Self.prices(word).utf8), to: folder.appendingPathComponent(name)) } }
            try write("base")
            try Self.git(folder, [["add", "-A"], ["commit", "-qm", "Base"], ["checkout", "-qb", branch]])
            try write("theirs")
            _ = try ProcessRunner.run("git", ["commit", "-qam", "Theirs"], in: folder)
            _ = try ProcessRunner.run("git", ["checkout", "-q", "main"], in: folder)
            try write("mine")
            for index in 0..<12 {
                try FileIOGate.write(Data("\(index)".utf8), to: folder.appendingPathComponent("n.txt"))
                _ = try ProcessRunner.run("git", ["add", "-A"], in: folder)
                _ = try ProcessRunner.run("git", ["commit", "-qm", "OPS-18\(index): recalculate the delivery price for remote regions and show it before the order is placed"], in: folder)
            }
            _ = try? GitClient(root: folder).git(["merge", branch])
        }) else { return }
        defer { project.close() }
        let window = project.window
        func shot(_ name: String) { project.steps(); project.harness.shot("\(format.rawValue)-\(name)") }
        _ = project.run(until: { window.gitSnapshot?.operation != nil })
        window.showSidebarTool(.commit)
        try project.show("CustomerOrderDeliveryPrice.swift")
        _ = project.run(until: { project.all(ConflictBar.self).first?.blocks.isEmpty == false })
        project.all(ConflictBar.self).first?.showFirst()
        shot("conflict")
        window.showBottomTool(.git)
        _ = project.run(until: { false }, limit: 1.5)
        shot("git-log")

        window.presentSearchEverywhere(.text)
        project.steps()
        if let overlay = project.all(QuickSearchOverlay.self).first {
            for (field, text) in zip(project.all(TextField.self, in: overlay), ["price", "deliveryPriceOfTheOrder"]) {
                project.click(at: CGPoint(x: field.absoluteFrame.midX, y: field.absoluteFrame.midY))
                for character in text { field.insertCharacter(character) }
            }
            _ = project.run(until: { false }, limit: 1.5)
            shot("replace")
        }
    }

    private nonisolated static let answer = """
    ## Как считается доставка

    Метод `calculateDeliveryPrice` берёт **регион** и вес, а затем применяет правила из `DeliveryRules.swift`:

    1.  Находит правило по региону. Если его нет, берётся **правило по умолчанию (`DeliveryRules.fallback`)**, поэтому цена есть всегда.
    2.  Умножает вес на тариф:
        *   до 5 кг тариф обычный;
        *   дальше действует надбавка.

    | Регион | Тариф | Надбавка | Комментарий |
    |---|---|---|---|
    | Центр | 120 | 0 | Доставка на следующий день, если заказ оформлен до обеда |
    | Север | 480 | 95 | Только авиа |

    ```swift
    func calculateDeliveryPrice(order: CustomerOrder, discount: Decimal, options: DeliveryOptions = .default) throws -> Decimal {
        guard let rule = rules.first(where: { $0.region == order.region }) else { return fallback.price(for: order) }
        return rule.price * order.weight // без округления
    }
    ```

    > Округление здесь не делается, это задача кассы.
    """

    @Test(.timeLimit(.minutes(5)), arguments: Format.allCases) func chat(_ format: Format) throws {
        guard let project = try WindowProject(size: format.size, appearance: format.appearance, { try Data("let a = 1\n".utf8).write(to: $0.appendingPathComponent("CustomerOrderDeliveryPriceRepository.swift")) }) else { return }
        defer { project.close() }
        let window = project.window, pane = window.rightPanel.aiPane
        let server = try FakeAI(respond: { _ in [FakeAI.text(Self.answer)] })
        ChatLibraryTests.use(server, agent: true, in: project)
        try project.show("CustomerOrderDeliveryPriceRepository.swift")
        window.showRightTool(.ai)
        project.steps()
        if pane.absoluteFrame.width < 10 { window.showRightTool(.ai) }
        pane.sendPrompt("Объясни, как считается стоимость доставки, и что будет, если для региона нет правила?")
        _ = project.run(until: { !pane.isStreaming })
        project.steps()
        project.harness.shot("\(format.rawValue)-chat-panel")
        project.press(.character("3"), .command, characters: "3")
        project.steps()
        project.harness.shot("\(format.rawValue)-chat-mode")
    }
}
#endif
