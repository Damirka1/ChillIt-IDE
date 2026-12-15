@testable import ChillItCore
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing

private final class ProjectStub: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let url = request.url!
        let data: JSONValue
        var status = 200
        if url.host == "sso.example" {
            #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
            #expect(request.httpMethod == "POST")
            switch url.lastPathComponent {
            case "device":
                data = ["device_code":"secret", "user_code":"ABCD", "interval":1, "expires_in":20,
                        "verification_uri": .string(url.path.contains("invalid") ? "https://other.example/device" : "https://sso.example/realms/company/device")]
            case "token":
                data = ["access_token":"test-token","refresh_token":"test-refresh","expires_in":300]
            default: data = [:]
            }
        } else {
            #expect(url.host == "projects.example")
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer test-token")
            switch url.path {
            case "/op/api/v3/users/me": data = ["name":"Tester", "id":73]
            case "/op/api/v3/projects": data = ["total":1,"_embedded":["elements":[["id":1,"name":"Demo"]]]]
            case "/op/api/v3/work_packages/42/form", "/op/api/v3/work_packages/form":
                data = ["_embedded":["validationErrors":[:],"schema":["subject":["writable":true],"priority":["writable":false]]]]
            case "/op/api/v3/work_packages/42":
                if request.httpMethod == "PATCH" { status = 409 }
                data = ["id":42, "lockVersion":7, "subject":"Demo", "_links":["project":["href":"/op/api/v3/projects/1","title":"Demo"]]]
            case "/op/api/v3/work_packages":
                #expect(request.httpMethod == "POST")
                status = 201
                data = ["id":43]
            default: status = 404; data = [:]
            }
        }
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data.encoded())
        client?.urlProtocolDidFinishLoading(self)
    }
}

struct OpenProjectTests {
    private func api(_ realm: String = "company") throws -> OpenProjectClient {
        let profile = try OPProfile(issuer: "https://sso.example/realms/\(realm)/", server: "https://projects.example/op/", client: "chillit-ide")
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ProjectStub.self]
        return OpenProjectClient(profile, configuration: config)
    }

    @Test func trustedAddressesOnly() throws {
        let custom = try OPProfile(issuer: "https://login.example/auth/realms/engineering/",
                                   server: "https://tracker.example:8443/projects/", client: "desktop.custom")
        #expect(custom.issuer.absoluteString == "https://login.example/auth/realms/engineering")
        #expect(custom.server.absoluteString == "https://tracker.example:8443/projects")
        #expect(custom.client == "desktop.custom")
        #expect(throws: OPError.address) {
            try OPProfile(issuer: "https://login.example/auth/realms/engineering", server: "https://tracker.example", client: "")
        }
        for bad in ["http://example.org", "https://user@example.org", "https://example.org?x=y", "https://example.org/#a", "https://example.org/../bad"] {
            #expect(throws: OPError.address) { try OPProfile(issuer: "https://sso.example/realms/test", server: bad, client: "chillit-ide") }
        }
    }

    @Test func rejectUnexpectedVerificationPage() async throws {
        let client = try api("invalid")
        await #expect(throws: OPError.response) {
            try await client.login { _, _ in Issue.record("Unexpected URL") }
        }
    }

    @Test func filtersPreserveClosedTasks() {
        #expect(OpenProjectClient.filters(project: nil, text: "", state: "all") == [])
        let filters = OpenProjectClient.filters(project: 41, text: "index", state: "closed")
        #expect(filters[0]?["project"]?["values"] == ["41"])
        #expect(filters[1]?["subjectOrId"]?["values"] == ["index"])
        #expect(filters[2]?["status"]?["operator"] == "c")
        let mine = OpenProjectClient.filters(project: nil, text: "", state: "mine", currentUser: 73)
        #expect(mine[0]?["assigned_to"]?["values"] == ["73"])
    }

    @Test func originalVersionAndExplicitClear() throws {
        let task = try OPTask(["id":42,"lockVersion":7,"subject":"Keep","dueDate":"2026-01-01",
                               "_links":["project":["href":"/api/v3/projects/1"],"assignee":["href":"/api/v3/users/3"]]])
        var draft = OPDraft(task)
        draft.task.due = ""
        draft.task.links["assignee"] = nil
        let payload = try draft.payload(prefix: "/api/v3")
        #expect(payload["lockVersion"] == 7)
        #expect(payload["subject"] == nil)
        #expect(payload["dueDate"] == .null)
        #expect(payload["_links"]?["assignee"]?["href"] == .null)
    }

    @Test func signInCreateConflictAndConsent() async throws {
        let client = try api()
        let user = try await client.login { code, url in
            #expect(code == "ABCD")
            #expect(url.absoluteString == "https://sso.example/realms/company/device")
        }
        #expect(user == "Tester")
        #expect(await client.currentUserID == 73)
        let projects = try await client.projects()
        #expect(projects == [OPChoice(1, "Demo")])
        let task = try await client.task(42)
        var change = OPDraft(task)
        change.task.subject = "Edited"
        await #expect(throws: OPError.conflict) { try await client.save(change) }
        let agent = OpenProjectAgent(client: client, project: task.project)
        await #expect(throws: OPError.forbidden) {
            try await agent.run("op_draft", AgentArguments(values: ["subject":"Proposal","priority":2]))
        }
        let toolbox = AgentToolbox(root: FileManager.default.temporaryDirectory)
        #expect(!toolbox.specs.contains { $0.name.hasPrefix("op_") })
        toolbox.openProject = agent
        let call = AgentToolCall(id: "1", name: "op_draft", arguments: #"{"subject":"New"}"#)
        _ = await toolbox.execute(call, permissions: AgentPermissions(mode: .plan), offered: nil)
        #expect(agent.draft == nil)
        _ = await toolbox.execute(call, permissions: AgentPermissions(), offered: nil)
        let draft = try #require(agent.draft)
        #expect(draft.task.subject == "New")
        let created = try await client.save(draft)
        #expect(created == 43)
        agent.revoke()
        #expect(agent.draft == nil)
        #expect(!toolbox.specs.contains { $0.name.hasPrefix("op_") })
        let other = OpenProjectAgent(client: client, project: OPChoice(2, "Restricted"))
        await #expect(throws: OPError.consent) {
            try await other.run("op_form", AgentArguments(values: ["id":42]))
        }
        await client.disconnect()
        await #expect(throws: OPError.login) { try await client.projects() }
    }
}
