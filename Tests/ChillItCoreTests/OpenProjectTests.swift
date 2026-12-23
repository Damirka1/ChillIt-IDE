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
    /// URLSession hands the body to a protocol as a stream.
    private static func body(_ request: URLRequest) -> String {
        if let data = request.httpBody { return String(decoding: data, as: UTF8.self) }
        guard let stream = request.httpBodyStream else { return "" }
        stream.open()
        defer { stream.close() }
        var bytes = [UInt8](repeating: 0, count: 4096)
        let count = stream.read(&bytes, maxLength: bytes.count)
        return String(decoding: bytes.prefix(max(0, count)), as: UTF8.self)
    }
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
        } else if url.path.hasPrefix("/locked/oauth/") {
            // A confidential application: the token endpoint wants a client secret.
            status = 401
            data = ["error":"invalid_client"]
        } else if url.path.hasPrefix("/rotating/oauth/") {
            // Accepts only the latest refresh token, as OpenProject does.
            if url.lastPathComponent == "token" {
                let good = Self.body(request).contains("refresh_token=current")
                status = good ? 200 : 400
                data = good ? ["access_token":"test-token","refresh_token":"next","expires_in":7200] : ["error":"invalid_grant"]
            } else { data = [:] }
        } else if url.path.hasPrefix("/down/") {
            status = 503
            data = [:]
        } else if url.path.hasPrefix("/op/oauth/") {
            #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
            #expect(request.httpMethod == "POST")
            data = url.lastPathComponent == "token"
                ? ["access_token":"test-token","refresh_token":"test-refresh","expires_in":7200] : [:]
        } else {
            #expect(url.host == "projects.example")
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer test-token")
            switch url.path {
            case "/op/api/v3/users/me", "/rotating/api/v3/users/me": data = ["name":"Tester", "id":73]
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
            case "/op/api/v3/time_entries/form", "/op/api/v3/time_entries":
                let sent = JSONValue.decode(Data(Self.body(request).utf8))
                #expect(sent?["_links"]?["entity"]?["href"]?.stringValue == "/api/v3/work_packages/42")
                #expect(sent?["spentOn"]?.stringValue == "2026-12-16")
                if url.lastPathComponent == "form" {
                    data = ["_embedded": ["payload": ["_links": ["activity": ["href": "/api/v3/time_entries/activities/3"]]],
                                          "schema": ["activity": ["_embedded": ["allowedValues": [["id": 1, "name": "Management"], ["id": 3, "name": "Development"]]]]]]]
                } else {
                    #expect(sent?["hours"]?.stringValue == "PT1H25M")
                    #expect(sent?["_links"]?["activity"]?["href"]?.stringValue == "/api/v3/time_entries/activities/3")
                    status = 201
                    data = ["id": 9]
                }
            case "/op/api/v3/relations":
                #expect(request.url?.query?.removingPercentEncoding?.contains(#""involved":{"operator":"=","values":["42"]"#) == true)
                func relation(_ from: Int, _ to: Int) -> JSONValue {
                    ["id": 1, "name": "follows", "type": "follows", "reverseType": "precedes",
                     "_links": ["from": ["href": .string("/op/api/v3/work_packages/\(from)"), "title": .string("Task \(from)")],
                                "to": ["href": .string("/op/api/v3/work_packages/\(to)"), "title": .string("Task \(to)")]]]
                }
                data = ["_embedded": ["elements": [relation(42, 41), relation(44, 42)]]]
            default: status = 404; data = [:]
            }
        }
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data.encoded())
        client?.urlProtocolDidFinishLoading(self)
    }
}

/// Serialized: signing in listens on the fixed loopback port 47821, so two sign-ins at once collide.
@Suite(.serialized)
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
        #expect(custom.issuer?.absoluteString == "https://login.example/auth/realms/engineering")
        #expect(custom.server.absoluteString == "https://tracker.example:8443/projects")
        #expect(custom.client == "desktop.custom")
        #expect(throws: OPError.address) {
            try OPProfile(issuer: "https://login.example/auth/realms/engineering", server: "https://tracker.example", client: "")
        }
        for bad in ["http://example.org", "https://user@example.org", "https://example.org?x=y", "https://example.org/#a", "https://example.org/../bad"] {
            #expect(throws: OPError.address) { try OPProfile(issuer: "https://sso.example/realms/test", server: bad, client: "chillit-ide") }
        }
    }

    /// The per-task relations address redirects, and redirects are refused; the direction depends on the side.
    @Test func relationsOfATask() async throws {
        let client = try api()
        _ = try await client.login { _, _ in }
        let extras = await client.taskExtras(42, task: OPTask(project: OPChoice(1, "Demo")))
        #expect(extras.relations == [OPRelation(kind: "Follows", targetID: 41, targetTitle: "Task 41"),
                                     OPRelation(kind: "Precedes", targetID: 44, targetTitle: "Task 44")])
    }

    @Test func timeIsLoggedOnTheTask() async throws {
        let client = try api()
        _ = try await client.login { _, _ in }
        let form = try await client.timeForm(task: 42, day: "2026-12-16")
        #expect(form.activities.map(\.name) == ["Management", "Development"])
        #expect(form.activity?.id == 3)
        try await client.logTime(task: 42, day: "2026-12-16", minutes: 85, activity: 3, comment: "Work")
    }

    @Test func rejectUnexpectedVerificationPage() async throws {
        let client = try api("invalid")
        await #expect(throws: OPError.response) {
            try await client.login { _, _ in Issue.record("Unexpected URL") }
        }
    }

    @Test func signInThroughOpenProject() async throws {
        let profile = try OPProfile(issuer: nil, server: "https://projects.example/op", client: "public-app")
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ProjectStub.self]
        let client = OpenProjectClient(profile, configuration: config)
        let user = try await client.login { code, url in
            #expect(code == nil)
            let parts = URLComponents(url: url, resolvingAgainstBaseURL: false)!
            let query = Dictionary(uniqueKeysWithValues: parts.queryItems!.map { ($0.name, $0.value ?? "") })
            #expect(parts.path == "/op/oauth/authorize")
            #expect(query["client_id"] == "public-app")
            #expect(query["scope"] == "api_v3")
            #expect(query["code_challenge_method"] == "S256")
            #expect(query["code_challenge"]?.count == 43)
            // The browser: a stray request, a forged redirect, then the real one.
            Task {
                for path in ["/favicon.ico", "/callback?code=bad&state=forged", "/callback?code=good&state=\(query["state"]!)"] {
                    let target = URL(string: "http://127.0.0.1:47821" + path)!
                    let reply = try await URLSession.shared.data(from: target)
                    #expect((reply.1 as? HTTPURLResponse)?.statusCode == (path.contains("good") ? 200 : 404))
                }
            }
        }
        #expect(user == "Tester")
        #expect(try await client.projects() == [OPChoice(1, "Demo")])
        await client.disconnect()

        let locked = OpenProjectClient(try OPProfile(issuer: nil, server: "https://projects.example/locked", client: "secret-app"), configuration: config)
        await #expect(throws: OPError.confidential) {
            try await locked.login { _, url in
                let state = URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!.first { $0.name == "state" }!.value!
                Task { try await URLSession.shared.data(from: URL(string: "http://127.0.0.1:47821/callback?code=good&state=" + state)!) }
            }
        }

        // Cancelling frees the port for the next attempt.
        let first = try await OPLoopback.open()
        let waiting = Task { try await first.code(state: "x", timeout: 30) }
        waiting.cancel()
        await #expect(throws: CancellationError.self) { try await waiting.value }
    }

    /// A language server started during a sign-in would otherwise hold the port for as long as it runs.
    @Test func programsDoNotInheritTheSignInPort() async throws {
        let child = Process()
        #if os(Windows)
        child.executableURL = try #require(ProcessRunner.locate("ping"))
        child.arguments = ["-n", "30", "127.0.0.1"]
        #else
        child.executableURL = URL(fileURLWithPath: "/bin/sleep")
        child.arguments = ["30"]
        #endif
        var loopback: OPLoopback? = try await OPLoopback.open()
        #expect(loopback != nil)
        _ = try FileIOGate.launch(child, input: false, captureError: false)
        defer { child.terminate() }
        loopback = nil
        _ = try await OPLoopback.open()
        #expect(child.isRunning)
    }

    @Test func signInSurvivesARestart() async throws {
        func client(_ path: String, _ store: SecretStore) throws -> OpenProjectClient {
            let config = URLSessionConfiguration.ephemeral
            config.protocolClasses = [ProjectStub.self]
            return OpenProjectClient(try OPProfile(issuer: nil, server: "https://projects.example/" + path, client: "app"), store: store, configuration: config)
        }
        let store = MemorySecretStore()
        let first = try client("rotating", store)
        let account = first.profile.account
        #expect(try await first.resume() == nil)

        // Each refresh token works once, so the next one replaces it in the store.
        store.save("current", account)
        #expect(try await first.resume() == "Tester")
        #expect(store.load(account) == "next")
        await first.disconnect()
        #expect(store.load(account) == nil)

        // A refused token is forgotten.
        store.save("revoked", account)
        let refused = try client("rotating", store)
        await #expect(throws: OPError.login) { try await refused.resume() }
        #expect(store.load(account) == nil)

        // A server that is down keeps it for the next try.
        let down = try client("down", store)
        store.save("kept", down.profile.account)
        await #expect(throws: OPError.response) { try await down.resume() }
        #expect(store.load(down.profile.account) == "kept")
    }

    @Test func loopbackAcceptsOnlyItsOwnRedirect() {
        #expect(OPLoopback.parse("GET /callback?code=a%2Bb&state=s HTTP/1.1", state: "s") == .code("a+b"))
        #expect(OPLoopback.parse("GET /callback?error=access_denied&state=s HTTP/1.1", state: "s") == .denied)
        for bad in ["GET /callback?code=a&state=t HTTP/1.1", "GET /callback?code=a HTTP/1.1", "POST /callback?code=a&state=s HTTP/1.1",
                    "GET /other?code=a&state=s HTTP/1.1", "GET /callback?code=a&state=s&state=t HTTP/1.1", ""] {
            #expect(OPLoopback.parse(bad, state: "s") == .other)
        }
        // RFC 7636, appendix B.
        #expect(OpenProjectClient.challenge("dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk") == "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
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
