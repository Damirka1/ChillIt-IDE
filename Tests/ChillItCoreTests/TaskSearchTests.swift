@testable import ChillItCore
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing

/// A small OpenProject: #71 with subtasks #86 and #87; story points exist only for type 2.
private final class SmallServer: URLProtocol {
    nonisolated(unsafe) static var log: [(method: String, path: String, filters: String, body: JSONValue)] = []
    static let lock = NSLock()
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    private static func task(_ id: Int, _ subject: String, parent: Int? = nil, text: String = "") -> JSONValue {
        var links: [String: JSONValue] = ["project": ["href": "/api/v3/projects/1", "title": "Demo"], "status": ["href": "/api/v3/statuses/1", "title": "New"]]
        if let parent { links["parent"] = ["href": .string("/api/v3/work_packages/\(parent)"), "title": "Skeletal animation"] }
        return ["id": .number(Double(id)), "lockVersion": 1, "subject": .string(subject), "description": ["raw": .string(text)],
                "percentageDone": 10, "updatedAt": "2026-12-16T08:00:00Z", "_links": .object(links)]
    }

    override func startLoading() {
        let url = request.url!
        var sent = Data()
        if let stream = request.httpBodyStream {
            stream.open()
            var bytes = [UInt8](repeating: 0, count: 8192)
            while case let count = stream.read(&bytes, maxLength: bytes.count), count > 0 { sent.append(contentsOf: bytes.prefix(count)) }
            stream.close()
        } else { sent = request.httpBody ?? Data() }
        let body = JSONValue.decode(sent) ?? .null
        let filters = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "filters" }?.value ?? ""
        let path = url.path.replacingOccurrences(of: "/op/api/v3/", with: "")
        let created = Self.lock.withLock { () -> Int in
            Self.log.append((request.httpMethod ?? "", path, filters, body))
            return Self.log.filter { $0.method == "POST" && $0.path == "work_packages" }.count
        }
        var status = 200
        let data: JSONValue
        func list(_ rows: [JSONValue]) -> JSONValue { ["total": .number(Double(rows.count)), "pageSize": 50, "_embedded": ["elements": .array(rows)]] }
        switch (request.httpMethod ?? "", path) {
        case (_, "/op/oauth/token"): data = ["access_token": "a", "refresh_token": "r", "expires_in": 7200]
        case (_, "users/me"): data = ["name": "Tester", "id": 73]
        case ("GET", "work_packages/71"): data = Self.task(71, "Skeletal animation")
        case (_, "work_packages/form"):
            let type = body["_links"]?["type"]?["href"]?.stringValue ?? "/api/v3/types/1"
            func named(_ id: Int, _ name: String) -> JSONValue { ["id": .number(Double(id)), "name": .string(name)] }
            var schema: [String: JSONValue] = [
                "subject": ["writable": true], "description": ["writable": true], "dueDate": ["writable": true, "type": "Date"],
                "startDate": ["writable": true, "type": "Date"], "estimatedTime": ["writable": true, "type": "Duration"],
                "type": ["writable": true, "_embedded": ["allowedValues": [named(1, "Task"), named(2, "Story")]]]
            ]
            if type.hasSuffix("/2") { schema["storyPoints"] = ["writable": true, "type": "Integer"] }
            data = ["_embedded": ["validationErrors": [:], "schema": .object(schema), "payload": ["_links": ["type": ["href": .string(type)]]]]]
        case ("POST", "work_packages"): status = 201; data = ["id": .number(Double(100 + created))]
        case ("POST", _): status = 201; data = ["id": 5]
        case (_, "relations"): data = list([])
        case (_, "work_packages"):
            if filters.contains("\"ancestor\"") { status = 400; data = ["message": "Ancestor filter does not exist."] }
            else if filters.contains("\"parent\"") && !filters.contains("\"71\"") { data = list([]) }
            else if filters.contains("\"parent\"") { data = list([Self.task(86, "Crew rig", parent: 71, text: "Bones of the crew"), Self.task(87, "Sitting pose", parent: 71)]) }
            else { data = list([Self.task(71, "Skeletal animation")]) }
        default: status = 404; data = [:]
        }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data.encoded())
        client?.urlProtocolDidFinishLoading(self)
    }
}

@Suite(.serialized) struct TaskSearchTests {
    @Test func buildsFilters() throws {
        func text(_ values: [String: JSONValue]) throws -> String {
            String(decoding: try OPTaskSearch(AgentArguments(values: values)).filters(project: 1, user: 73).encoded(), as: UTF8.self)
        }
        // No words: simply everything in the project.
        #expect(try text([:]) == #"[{"project":{"operator":"=","values":["1"]}}]"#)
        let all = try text(["query": "rig", "statuses": [7, 1], "state": "open", "types": [2], "assignee": 0, "ancestor": 71, "due_before": "2026-12-31"])
        #expect(all.contains(#""subjectOrId":{"operator":"**","values":["rig"]}"#))
        #expect(all.contains(#""status":{"operator":"=","values":["1","7"]}"#) && !all.contains(#""o""#))
        #expect(all.contains(#""ancestor":{"operator":"=","values":["71"]}"#) && all.contains(#""assigned_to":{"operator":"!*""#))
        #expect(all.contains(#""dueDate":{"operator":"<>d","values":["","2026-12-31"]}"#))
        #expect(try text(["query": "rig", "search_in": "everywhere"]).contains(#""search":{"operator":"**""#))
        #expect(throws: AgentToolError.self) { try text(["due_after": "tomorrow"]) }
    }

    private func agent() async throws -> (OpenProjectClient, OpenProjectAgent) {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [SmallServer.self]
        let client = OpenProjectClient(try OPProfile(issuer: nil, server: "https://small.example/op/", client: "ide"), configuration: config)
        await client.useForTests(access: "a")
        SmallServer.lock.withLock { SmallServer.log = [] }
        return (client, OpenProjectAgent(client: client, project: OPChoice(1, "Demo")))
    }

    @Test func findsSubtasksAndReadsThemTogether() async throws {
        let (_, agent) = try await agent()
        // This server has no ancestor filter: the levels are walked instead.
        let found = try await agent.run("op_search", AgentArguments(values: ["ancestor": 71]))
        #expect(found.data["items"]?.arrayValue?.compactMap { $0["id"]?.intValue } == [86, 87])
        #expect(found.data["items"]?[0]?["parent"] == ["id": 71, "subject": "Skeletal animation"])
        #expect(found.data["items"]?[0]?["snippet"] == "Bones of the crew" && found.data["hasMore"] == false)
        let read = try await agent.run("op_read", AgentArguments(values: ["ids": [71, 99]]))
        #expect(read.data["items"]?[0]?["children"]?.arrayValue?.count == 2)
        #expect(read.data["notFound"] == [99])
    }

    @Test func subtasksGetStoryPoints() async throws {
        let (client, agent) = try await agent()
        // The model forgot the points of a type that has them.
        await #expect(throws: AgentToolError.self) {
            try await agent.run("op_breakdown", AgentArguments(values: ["id": 71, "subtasks": [["subject": "Rig", "type": 2]]]))
        }
        _ = try await agent.run("op_breakdown", AgentArguments(values: ["id": 71, "subtasks": [
            ["subject": "Rig", "type": 2, "storyPoints": 5, "estimate": "4h"], ["subject": "Pose", "type": 2, "storyPoints": 3, "after": [1]], ["subject": "Notes"]
        ]]))
        let plan = try #require(agent.breakdown)
        #expect(plan.types.map(\.name) == ["Task", "Story"] && plan.pointTypes == [2] && plan.totalPoints == 8)
        SmallServer.lock.withLock { SmallServer.log = [] }
        let heard = Steps()
        let result = await client.create(plan, dates: [0: 20_000...20_001]) { _, done, all in heard.add(done, all) }
        #expect(result.error == nil && result.missingRelations == 0 && result.breakdown.createdIDs == [101, 102, 103])
        #expect(heard.list == ["0/4", "1/4", "2/4", "3/4", "4/4"])
        let log = SmallServer.lock.withLock { SmallServer.log }
        let sent = log.filter { $0.method == "POST" && $0.path == "work_packages" }.map(\.body)
        #expect(sent.map { $0["storyPoints"] } == [5, 3, nil])
        #expect(sent.allSatisfy { $0["_links"]?["parent"]?["href"] == "/api/v3/work_packages/71" })
        // One form per type, not per subtask.
        #expect(log.filter { $0.path == "work_packages/form" }.count == 2)
    }
}

private final class Steps: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String] = []
    var list: [String] { lock.withLock { values } }
    func add(_ done: Int, _ all: Int) { lock.withLock { values.append("\(done)/\(all)") } }
}
