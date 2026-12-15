import Foundation

public struct OPChoice: Sendable, Equatable {
    public let id: Int
    public let name: String
    public init(_ id: Int, _ name: String) { self.id = id; self.name = name }
    init?(_ item: JSONValue) {
        guard let id = item["id"]?.intValue, let name = item["name"]?.stringValue else { return nil }
        self.init(id, name)
    }
    var json: JSONValue { ["id": .number(Double(id)), "name": .string(name)] }
}

public struct OPTask: Sendable {
    public let id: Int
    public let version: Int?
    public let project: OPChoice
    public var subject: String
    public var details: String
    public var due: String
    public var links: [String: OPChoice]
    public static let fields = ["type", "status", "priority", "assignee"]

    public init(project: OPChoice) {
        self.project = project
        id = 0
        version = nil
        subject = ""
        details = ""
        due = ""
        links = [:]
    }

    init(_ json: JSONValue) throws {
        func link(_ key: String) -> OPChoice? {
            guard let value = json["_links"]?[key], let href = value["href"]?.stringValue,
                  let last = href.split(separator: "/").last, let id = Int(last) else { return nil }
            return OPChoice(id, value["title"]?.stringValue ?? "#\(id)")
        }
        guard let id = json["id"]?.intValue, let title = json["subject"]?.stringValue,
              let project = link("project") else { throw OPError.response }
        self.id = id
        self.project = project
        version = json["lockVersion"]?.intValue
        subject = title
        details = json["description"]?["raw"]?.stringValue ?? ""
        due = json["dueDate"]?.stringValue ?? ""
        links = [:]
        for key in Self.fields { links[key] = link(key) }
    }

    func json(full: Bool) -> JSONValue {
        var data = links.mapValues(\.json)
        data["id"] = .number(Double(id))
        data["project"] = project.json
        data["subject"] = .string(subject)
        data["dueDate"] = .string(due)
        if full { data["description"] = .string(String(details.prefix(8000))) }
        return .object(data)
    }
}

public struct OPDraft: Sendable {
    public let original: OPTask
    public var task: OPTask
    public var choices: [String: [OPChoice]] = [:]
    public var writable = Set<String>()
    public init(_ task: OPTask) { self.task = task; original = task }

    func payload(prefix: String) throws -> JSONValue {
        var data: [String: JSONValue] = [:], links: [String: JSONValue] = [:]
        if original.id == 0 {
            links["project"] = ["href": .string("\(prefix)/projects/\(original.project.id)")]
        } else {
            guard let version = original.version else { throw OPError.conflict }
            data["lockVersion"] = .number(Double(version))
        }
        if task.subject != original.subject { data["subject"] = .string(task.subject) }
        if task.details != original.details { data["description"] = ["format": "markdown", "raw": .string(task.details)] }
        if task.due != original.due { data["dueDate"] = task.due.isEmpty ? .null : .string(task.due) }
        for key in OPTask.fields where task.links[key]?.id != original.links[key]?.id {
            let resource = key == "assignee" ? "users" : key == "priority" ? "priorities" : key == "status" ? "statuses" : "types"
            let href = task.links[key].map { JSONValue.string("\(prefix)/\(resource)/\($0.id)") } ?? .null
            links[key] = ["href": href]
        }
        if !links.isEmpty { data["_links"] = .object(links) }
        return .object(data)
    }
}

public struct OPPage: Sendable {
    public let items: [OPTask]
    public let total: Int
    public let size: Int
}

extension OpenProjectClient {
    public func projects() async throws -> [OPChoice] {
        var items: [OPChoice] = []
        var page = 1
        while true {
            let data = try await api("projects", query: ["offset": String(page), "pageSize": "100"])
            guard let rows = data["_embedded"]?["elements"]?.arrayValue, let total = data["total"]?.intValue else { throw OPError.response }
            items += rows.compactMap(OPChoice.init)
            if rows.isEmpty || items.count >= total { return items.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending } }
            guard page < 1000, rows.allSatisfy({ OPChoice($0) != nil }) else { throw OPError.response }
            page += 1
        }
    }

    static func filters(project: Int?, text: String, state: String, currentUser: Int? = nil) -> JSONValue {
        var filters: [JSONValue] = []
        func add(_ key: String, _ op: String, _ values: [String] = []) {
            filters.append(.object([key: ["operator": .string(op), "values": .array(values.map(JSONValue.string))]]))
        }
        if let project { add("project", "=", [String(project)]) }
        if !text.isEmpty { add("subjectOrId", "**", [text]) }
        switch state {
        case "open": add("status", "o")
        case "closed": add("status", "c")
        case "mine": add("assigned_to", "=", [currentUser.map(String.init) ?? "me"])
        case "unassigned": add("assigned_to", "!*")
        case "overdue":
            add("status", "o")
            let date = DateFormatter()
            date.locale = Locale(identifier: "en_US_POSIX")
            date.dateFormat = "yyyy-MM-dd"
            add("dueDate", "<>d", ["", date.string(from: Calendar.current.date(byAdding: .day, value: -1, to: Date()) ?? Date())])
        default: break
        }
        return .array(filters)
    }

    public func tasks(project: Int?, text: String, state: String, page: Int, sort: String = "updatedAt") async throws -> OPPage {
        let filters = Self.filters(project: project, text: text, state: state, currentUser: currentUserID)
        let sortBy: JSONValue = [[.string(sort), .string(sort == "updatedAt" ? "desc" : "asc")], ["id", "asc"]]
        let response = try await api("work_packages", query: [
            "filters": String(decoding: filters.encoded(), as: UTF8.self),
            "sortBy": String(decoding: sortBy.encoded(), as: UTF8.self),
            "pageSize": "50", "offset": String(page)
        ])
        guard let rows = response["_embedded"]?["elements"]?.arrayValue, let total = response["total"]?.intValue else { throw OPError.response }
        let items = try rows.map(OPTask.init)
        if let project, items.contains(where: { $0.project.id != project }) { throw OPError.forbidden }
        return OPPage(items: items, total: total, size: response["pageSize"]?.intValue ?? 50)
    }

    public func task(_ id: Int) async throws -> OPTask {
        try await OPTask(api("work_packages/\(id)"))
    }

    // The reverse proxy prefix belongs to the HTTP request,
    // while embedded resource references are relative to OpenProject's API root.
    private var prefix: String { "/api/v3" }

    private func formFor(_ draft: OPDraft) async throws -> JSONValue {
        let path = draft.original.id == 0 ? "work_packages" : "work_packages/\(draft.original.id)"
        let form = try await api(path + "/form", method: "POST", payload: draft.payload(prefix: prefix))
        guard let embedded = form["_embedded"] else { throw OPError.response }
        return embedded
    }

    public func prepare(_ draft: OPDraft) async throws -> OPDraft {
        let form = try await formFor(draft)
        var result = draft
        result.writable = Set((form["schema"]?.objectValue ?? [:]).compactMap { key, value in
            value["writable"]?.boolValue == true ? key : nil
        })
        result.choices = [:]
        for key in OPTask.fields {
            let schema = form["schema"]?[key]
            guard result.writable.contains(key) else { continue }
            if let rows = schema?["_embedded"]?["allowedValues"]?.arrayValue {
                result.choices[key] = rows.compactMap(OPChoice.init)
            } else if key == "assignee", schema != nil {
                result.choices[key] = try? await assignees(draft.original.project.id)
            }
            if draft.original.id == 0, result.task.links[key] == nil,
               let href = form["payload"]?["_links"]?[key]?["href"]?.stringValue,
               let end = href.split(separator: "/").last, let id = Int(end) {
                result.task.links[key] = result.choices[key]?.first { $0.id == id }
            }
        }
        return result
    }

    private func assignees(_ project: Int) async throws -> [OPChoice] {
        var choices = [OPChoice]()
        for page in 1...100 {
            let users = try await api("projects/\(project)/available_assignees", query: ["pageSize": "100", "offset": String(page)])
            guard let rows = users["_embedded"]?["elements"]?.arrayValue else { throw OPError.response }
            choices += rows.compactMap(OPChoice.init)
            if rows.isEmpty || choices.count >= (users["total"]?.intValue ?? rows.count) { break }
        }
        return choices
    }

    public func save(_ draft: OPDraft) async throws -> Int {
        guard !draft.task.subject.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw OPError.invalid }
        let form = try await formFor(draft)
        guard case .object(let errors) = form["validationErrors"], errors.isEmpty else { throw OPError.invalid }
        let create = draft.original.id == 0
        let result = try await api(create ? "work_packages" : "work_packages/\(draft.original.id)",
                                   method: create ? "POST" : "PATCH", payload: draft.payload(prefix: prefix), writing: true)
        guard let id = result["id"]?.intValue else { throw OPError.uncertain }
        return id
    }
}
