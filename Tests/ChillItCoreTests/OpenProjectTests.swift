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
        let multi = OpenProjectClient.filters(projects: [12, 3, 12], text: "", state: "all")
        #expect(multi[0]?["project"]?["values"] == ["3", "12"])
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

    @Test func planningAndCustomFields() throws {
        let task = try OPTask(["id": 43, "subject": "Sprint", "lockVersion": 9,
                               "startDate":"2026-12-10", "storyPoints": 5, "estimatedTime":"PT2H30M",
                               "percentageDone":40, "spentTime":"PT1H", "customField18":true,
                               "_links":["project":["href":"/api/v3/projects/7"],"author":["title":"Tester"]]])
        var draft = OPDraft(task)
        draft.applySchema(["schema":["customField18":["name":"Approved","type":"Boolean","writable":true]]])
        draft.writable = ["startDate", "storyPoints", "estimatedTime", "percentageDone", "customField18"]
        #expect(draft.originalText("author") == "Tester")
        #expect(draft.originalText("estimatedTime") == "2h 30m")
        #expect(draft.fieldName("customField18") == "Approved")
        draft.changes = ["startDate":"", "storyPoints":"0", "estimatedTime":"3h 15m", "percentageDone":"40", "customField18":"false"]
        let payload = try draft.payload(prefix: "/api/v3")
        #expect(payload["startDate"] == .null)
        #expect(payload["storyPoints"] == 0)
        #expect(payload["estimatedTime"] == "PT3H15M")
        #expect(payload["percentageDone"] == nil)
        #expect(payload["customField18"] == false)
        draft.changes = ["spentTime":"12h"]
        #expect(throws: OPError.forbidden) { try draft.payload(prefix: "/api/v3") }
        for (key, text) in [("storyPoints","-1"), ("percentageDone","101"), ("startDate","2026-02-30"), ("estimatedTime","oops")] {
            #expect(throws: OPError.invalid) { try draft.encodedField(key, text) }
        }
    }

    @Test func customListUsesOnlyChoicesFromForm() throws {
        var draft = OPDraft(OPTask(project: OPChoice(2, "Test")))
        draft.applySchema(["schema":["customField9":[
            "type":"CustomOption", "name":"Release", "writable":true,
            "_embedded":["allowedValues":[["value":"Pilot","_links":["self":["href":"/api/v3/custom_options/5"]]]]]
        ]]])
        draft.writable = ["customField9"]
        draft.changes["customField9"] = "Pilot"
        let payload = try draft.payload(prefix: "/api/v3")
        #expect(payload["_links"]?["customField9"]?["href"] == "/api/v3/custom_options/5")
        draft.changes["customField9"] = "Unknown"
        #expect(throws: OPError.invalid) { try draft.payload(prefix: "/api/v3") }
    }

    @Test func projectTreeHierarchyFavoritesAndSearch() {
        let projects = [
            OPChoice(1, "Platform"),
            OPChoice(2, "Backend", parentID: 1),
            OPChoice(3, "Mobile"),
            OPChoice(4, "Auth", parentID: 2)
        ]
        // Collapsed parent hides children, favorites pinned at top
        let collapsed = OPProjectTree.build(projects: projects, favorites: [3], expanded: [], query: "")
        #expect(collapsed.map(\.project.id) == [3, 3, 1])
        #expect(collapsed[0].isPinnedSection == true)
        #expect(collapsed[2].hasChildren == true)
        #expect(collapsed[2].isExpanded == false)

        // Expanded hierarchy shows nested depths
        let expanded = OPProjectTree.build(projects: projects, favorites: [], expanded: [1, 2], query: "")
        #expect(expanded.map(\.project.id) == [3, 1, 2, 4])
        #expect(expanded.map(\.depth) == [0, 0, 1, 2])

        // Search filters flat by name or #ID
        let byName = OPProjectTree.build(projects: projects, favorites: [3], expanded: [], query: "auth")
        #expect(byName.map(\.project.id) == [4])
        let byID = OPProjectTree.build(projects: projects, favorites: [], expanded: [], query: "#2")
        #expect(byID.map(\.project.id) == [2])
    }

    @Test func draftChangeSummaryAndConflictMerge() throws {
        let base = try OPTask([
            "id": 100, "lockVersion": 4, "subject": "Initial", "dueDate": "2026-12-10",
            "_links": ["project": ["href": "/api/v3/projects/1", "title": "Core"],
                       "status": ["href": "/api/v3/statuses/1", "title": "New"]]
        ])
        let server = try OPTask([
            "id": 100, "lockVersion": 5, "subject": "Server title", "dueDate": "2026-12-10",
            "_links": ["project": ["href": "/api/v3/projects/1", "title": "Core"],
                       "status": ["href": "/api/v3/statuses/2", "title": "In progress"]]
        ])
        var local = OPDraft(base)
        local.task.subject = "Local title"
        local.task.due = "2026-12-20"

        let summary = local.changeSummary()
        #expect(summary.map(\.key) == ["subject", "dueDate"])
        #expect(summary[0].before == "Initial")
        #expect(summary[0].after == "Local title")

        let conflict = OPConflict(localDraft: local, serverTask: server)
        let subjectField = try #require(conflict.fields.first { $0.key == "subject" })
        let dueField = try #require(conflict.fields.first { $0.key == "dueDate" })
        let statusField = try #require(conflict.fields.first { $0.key == "status" })
        #expect(subjectField.isTrueConflict == true)
        #expect(dueField.isTrueConflict == false)
        #expect(statusField.isTrueConflict == false)

        // Keep server subject & status, apply local dueDate
        let merged = conflict.resolve(useLocal: ["dueDate"])
        let payload = try merged.payload(prefix: "/api/v3")
        #expect(payload["lockVersion"] == 5)
        #expect(payload["subject"] == nil)
        #expect(payload["dueDate"] == "2026-12-20")
    }

    @Test func taskGroupingAndOverdueLocalCalendar() throws {
        let p1 = OPChoice(1, "Alpha")
        let p2 = OPChoice(2, "Beta")
        var t1 = OPTask(project: p1); t1.due = "2026-12-14"
        var t2 = OPTask(project: p1); t2.due = "2026-12-15"
        var t3 = OPTask(project: p2); t3.due = "2026-12-16"

        let entries = OPTaskGrouping.entries(from: [t1, t2, t3], grouped: true)
        #expect(entries.count == 5)
        if case let .groupHeader(proj, count) = entries[0] {
            #expect(proj == p1 && count == 2)
        } else { Issue.record("Expected group header") }

        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 5 * 3600)!
        let today = cal.date(from: DateComponents(year: 2026, month: 12, day: 15, hour: 1, minute: 0))!
        #expect(t1.isOverdue(today: today, calendar: cal) == true)
        #expect(t2.isOverdue(today: today, calendar: cal) == false)
        #expect(t3.isOverdue(today: today, calendar: cal) == false)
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
        let listed = try await agent.run("op_list_projects", AgentArguments(values: [:]))
        #expect(listed.ok == true)
        #expect(listed.data["projects"]?[0]?["id"] == 1)
        await #expect(throws: OPError.forbidden) {
            try await agent.run("op_draft", AgentArguments(values: ["subject":"Proposal","priority":2]))
        }
        let toolbox = AgentToolbox(root: FileManager.default.temporaryDirectory)
        #expect(!toolbox.specs.contains { $0.name.hasPrefix("op_") })
        toolbox.openProject = agent
        let listCall = AgentToolCall(id: "projects", name: "op_list_projects", arguments: "{}")
        let authorized = await toolbox.execute(listCall, permissions: AgentPermissions(mode: .plan), offered: nil)
        #expect(authorized.ok && authorized.data["projects"]?[0]?["id"] == 1)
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
