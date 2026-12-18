import AlloyApp
import AlloyUI
@testable import ChillItCore
import Foundation
import Synchronization
import Testing
@testable import ChillItIDE

/// A server with one editable task: every request is answered from `state`.
private final class PlanStub: URLProtocol {
    struct State { var task = 0; var status = 1; var patches = 0; var invalid = false }
    static let state = Mutex(State())

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    private var sent: JSONValue? {
        if let data = request.httpBody { return JSONValue.decode(data) }
        guard let stream = request.httpBodyStream else { return nil }
        stream.open()
        defer { stream.close() }
        var data = Data(), bytes = [UInt8](repeating: 0, count: 4096)
        while case let count = stream.read(&bytes, maxLength: bytes.count), count > 0 { data.append(contentsOf: bytes.prefix(count)) }
        return JSONValue.decode(data)
    }
    override func startLoading() {
        let url = request.url!, path = url.path, body = sent
        var status = 200
        let data: JSONValue = Self.state.withLock { state in
            func task() -> JSONValue {
                ["id": .number(Double(state.task)), "lockVersion": 1, "subject": "Dropped",
                 "_links": ["project": ["href": "/api/v3/projects/1", "title": "Demo"],
                            "status": ["href": .string("/api/v3/statuses/\(state.status)"), "title": .string("Status \(state.status)")]]]
            }
            if path.hasSuffix("/oauth/token") { return ["access_token": "a", "refresh_token": "b", "expires_in": 7200] }
            if path.hasSuffix("/users/me") { return ["name": "Tester", "id": 1] }
            if path.hasSuffix("/work_packages/\(state.task)/form") {
                let moved = body?["_links"]?["status"]?["href"]?.stringValue?.hasSuffix("/1") == false
                let errors: JSONValue = state.invalid && moved ? ["assignee": ["message": "Assignee must be set."]] : [:]
                return ["_embedded": ["validationErrors": errors, "payload": body ?? [:],
                                      "schema": ["subject": ["writable": true],
                                                 "status": ["writable": true, "_embedded": ["allowedValues": [["id": 1, "name": "New", "_links": ["self": ["href": "/api/v3/statuses/1"]]],
                                                                                                              ["id": 2, "name": "In progress", "_links": ["self": ["href": "/api/v3/statuses/2"]]]]]]]]]
            }
            if path.hasSuffix("/work_packages/\(state.task)") {
                if request.httpMethod == "PATCH" {
                    state.patches += 1
                    if let last = body?["_links"]?["status"]?["href"]?.stringValue?.split(separator: "/").last, let id = Int(last) { state.status = id }
                }
                return task()
            }
            status = 404
            return [:]
        }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data.encoded())
        client?.urlProtocolDidFinishLoading(self)
    }
}

private struct OneToken: SecretStore {
    func load(_ account: String) -> String? { "refresh" }
    func save(_ secret: String, _ account: String) -> Bool { true }
    func delete(_ account: String) {}
}

/// Dropping a card saves it; the editor opens only when the server wants more.
@MainActor @Suite(.serialized) struct PlanDropTests {
    private func all<T: Widget>(_ type: T.Type, in widget: Widget) -> [T] {
        ((widget as? T).map { [$0] } ?? []) + widget.children.flatMap { all(type, in: $0) }
    }

    private func drop(invalid: Bool, _ check: (WindowHarness, OpenProjectOverlay, OPKanbanBoard, Int) throws -> Void) async throws {
        guard let harness = try WindowHarness(size: CGSize(width: 1500, height: 900)) else { return }
        let window = harness.window
        defer { window.shutdown() }
        let profile = try OPProfile(issuer: nil, server: "https://projects.example", client: "app")
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [PlanStub.self]
        let api = OpenProjectClient(profile, store: OneToken(), configuration: config)
        _ = try await api.resume()
        window.openOpenProjectTab()
        for _ in 0..<10 { harness.step() }
        window.openProject.showSample(profile, view: .kanban)
        window.openProject.client = api
        for _ in 0..<40 { harness.step() }
        let board = try #require(all(OPKanbanBoard.self, in: window.root).first)
        let loaded = harness.run(until: { board.canvasCards.contains { $0.task.links["status"]?.id == 1 } }, limit: 5)
        #expect(loaded, "cards: \(board.canvasCards.map { $0.task.links["status"]?.id ?? -1 }) lanes: \(window.openProject.planningStore.lanes.mapValues(\.tasks.count)) frame: \(board.absoluteFrame)")
        let card = try #require(board.canvasCards.first { $0.task.links["status"]?.id == 1 })
        let id = card.task.id
        PlanStub.state.withLock { $0 = .init(task: id, status: 1, patches: 0, invalid: invalid) }
        let start = board.convertedCentre(of: card)
        board.press(card, at: start)
        for step in 1...6 {
            board.dragMoved(to: CGPoint(x: start.x + board.lanePitch * CGFloat(step) / 6, y: start.y))
            harness.step()
        }
        harness.shot(invalid ? "drop-invalid" : "drop-drag")
        board.release(at: CGPoint(x: start.x + board.lanePitch, y: start.y))
        try check(harness, window.openProject, board, id)
    }

    @Test(.timeLimit(.minutes(5))) func dropSavesWithoutTheEditor() async throws {
        try await drop(invalid: false) { harness, overlay, board, id in
            let saved = harness.run(until: { PlanStub.state.withLock { $0.patches } == 1 && board.pending == nil && !board.isInteracting }, limit: 10)
            #expect(saved)
            #expect(PlanStub.state.withLock { $0.status } == 2)
            let stayed = overlay.draft == nil
            #expect(stayed)
            let lane = overlay.planningStore.lanes.first { $0.value.tasks.contains { $0.id == id } }?.key
            #expect(lane == 2)
            harness.shot("drop-saved")
        }
    }

    @Test(.timeLimit(.minutes(5))) func missingFieldsOpenTheEditor() async throws {
        try await drop(invalid: true) { harness, overlay, _, _ in
            let opened = harness.run(until: { overlay.draft != nil }, limit: 10)
            #expect(opened)
            #expect(PlanStub.state.withLock { $0.patches } == 0)
        }
    }

    @Test(.timeLimit(.minutes(5))) func tableAndTimelineSelectOnClickAndOpenOnDoubleClick() throws {
        guard let harness = try WindowHarness(size: CGSize(width: 1500, height: 900)) else { return }
        let window = harness.window, input = harness.context.inputHandler
        defer { window.shutdown() }
        let profile = try OPProfile(issuer: nil, server: "https://projects.example", client: "app")
        window.openOpenProjectTab()
        window.openProject.showSample(profile, view: .table)
        for _ in 0..<40 { harness.step() }
        func click(_ point: CGPoint, _ count: Int) {
            input.handlePointerDown(PointerEvent(position: point, clickCount: count), viewportSize: CGSize(width: 1500, height: 900))
            input.handlePointerUp(PointerEvent(position: point, clickCount: count))
        }
        let rows = all(OPTaskRow.self, in: window.root).filter { !$0.frame.isEmpty }
        let row = try #require(rows.dropFirst(2).first)
        let centre = CGPoint(x: row.absoluteFrame.midX, y: row.absoluteFrame.midY)
        click(centre, 1)
        let selected = all(OPTaskRow.self, in: window.root).filter(\.selected).count, opensAtOnce = window.openProject.busy
        #expect(selected == 1 && !opensAtOnce)
        harness.shot("table-selected")
        click(centre, 2)
        let opens = window.openProject.busy   // the task is being fetched for the editor
        #expect(opens)

        window.openProject.showSample(profile, view: .gantt)
        for _ in 0..<60 { harness.step() }
        harness.shot("gantt")
        // Quick movement re-lays out the chart on every frame: the arrows keep their size.
        let chart = try #require(window.openProject.timelineChart)
        var largest: CGFloat = 0
        for step in 0..<40 {
            let point = CGPoint(x: chart.absoluteFrame.minX + CGFloat(step * 97 % 900) + 60, y: chart.absoluteFrame.minY + CGFloat(step * 53 % 500) + 90)
            input.handleHover(at: point)
            input.handleScroll(at: point, delta: CGPoint(x: step % 2 == 0 ? 90 : -90, y: step % 3 == 0 ? -120 : 60))
            chart.setNeedsLayout()
            harness.step()
            largest = max(largest, all(AssetIcon.self, in: chart).map { max($0.frame.width, $0.frame.height) }.max() ?? 0)
        }
        #expect(largest > 0 && largest <= 24, "\(largest)")
    }
}

private extension OPKanbanBoard {
    func convertedCentre(of card: OPKanbanCard) -> CGPoint {
        CGPoint(x: card.absoluteFrame.midX - absoluteFrame.minX, y: card.absoluteFrame.midY - absoluteFrame.minY)
    }
}
