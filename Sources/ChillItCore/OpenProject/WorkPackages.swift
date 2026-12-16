import Foundation

public struct OPChoice: Sendable, Equatable {
    public let id: Int
    public let name: String
    public let parentID: Int?
    public init(_ id: Int, _ name: String, parentID: Int? = nil) {
        self.id = id
        self.name = name
        self.parentID = parentID
    }
    init?(_ item: JSONValue) {
        guard let id = item["id"]?.intValue, let name = item["name"]?.stringValue else { return nil }
        let parentHref = item["_links"]?["parent"]?["href"]?.stringValue
        let parent = parentHref?.split(separator: "/").last.flatMap { Int($0) }
        self.init(id, name, parentID: parent)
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
    var properties: [String: JSONValue] = [:]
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
        for (key, value) in json.objectValue ?? [:] where !key.hasPrefix("_") && !["id", "subject", "description", "lockVersion", "dueDate"].contains(key) {
            properties[key] = value
        }
        for (key, value) in json["_links"]?.objectValue ?? [:] where OPDraft.referenceFields.contains(key) || key.hasPrefix("customField") {
            properties[key] = value
        }
    }

    public var startDate: String { properties["startDate"]?.stringValue ?? properties["date"]?.stringValue ?? "" }
    public var storyPoints: Int? { properties["storyPoints"]?.intValue }
    public var percentageDone: Int? { properties["percentageDone"]?.intValue }

    /// Returns true if the task has a due date strictly earlier than today in the local calendar (no UTC shift).
    public func isOverdue(today: Date = Date(), calendar: Calendar = .current) -> Bool {
        guard !due.isEmpty else { return false }
        let comps = calendar.dateComponents([.year, .month, .day], from: today)
        guard let y = comps.year, let m = comps.month, let d = comps.day else { return false }
        let todayISO = String(format: "%04d-%02d-%02d", y, m, d)
        return due < todayISO
    }

    func json(full: Bool) -> JSONValue {
        var data = links.mapValues(\.json)
        data["id"] = .number(Double(id))
        data["project"] = project.json
        data["subject"] = .string(subject)
        data["dueDate"] = .string(due)
        if full {
            data["description"] = .string(String(details.prefix(8000)))
            data["parent"] = parent
            for key in OPDraft.planning { data[key] = properties[key] }
        }
        return .object(data)
    }
}

public struct OPDraft: Sendable {
    public let id: UUID
    public let original: OPTask
    public var task: OPTask
    public var choices: [String: [OPChoice]] = [:]
    public var writable = Set<String>()
    public var changes: [String: String] = [:]
    public var validationErrors: [String: String] = [:]
    /// The task a new one is created under.
    public var parentID: Int?
    var schema: [String: JSONValue] = [:]
    var defaults: [String: JSONValue] = [:]
    public init(_ task: OPTask, id: UUID = UUID()) {
        self.id = id
        self.task = task
        original = task
    }

    func payload(prefix: String) throws -> JSONValue {
        var data: [String: JSONValue] = [:], links: [String: JSONValue] = [:]
        if original.id == 0 {
            links["project"] = ["href": .string("\(prefix)/projects/\(original.project.id)")]
            if let parentID { links["parent"] = ["href": .string("\(prefix)/work_packages/\(parentID)")] }
        } else {
            guard let version = original.version else { throw OPError.conflict }
            data["lockVersion"] = .number(Double(version))
        }
        if task.subject != original.subject { data["subject"] = .string(task.subject) }
        if task.details != original.details { data["description"] = ["format": "markdown", "raw": .string(task.details)] }
        if task.due != original.due { data["dueDate"] = task.due.isEmpty ? .null : .string(task.due) }
        for (key, text) in changes where text != originalText(key) {
            guard writable.contains(key), supportsEditing(key) else { throw OPError.forbidden }
            if let options = options(key) {
                if text.isEmpty { links[key] = ["href": .null] }
                else {
                    guard let href = options.first(where: { $0.name == text })?.href else { throw OPError.invalid }
                    links[key] = ["href": .string(href)]
                }
            } else {
                data[key] = try encodedField(key, text)
            }
        }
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
    public init(items: [OPTask], total: Int, size: Int) {
        self.items = items
        self.total = total
        self.size = size
    }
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
        filters(projects: project.map { [$0] } ?? [], text: text, state: state, currentUser: currentUser)
    }

    public static func filters(projects: [Int], text: String, state: String, currentUser: Int? = nil,
                               typeID: Int? = nil, statusID: Int? = nil, priorityID: Int? = nil) -> JSONValue {
        var filters: [JSONValue] = []
        func add(_ key: String, _ op: String, _ values: [String] = []) {
            filters.append(.object([key: ["operator": .string(op), "values": .array(values.map(JSONValue.string))]]))
        }
        let uniqueProjects = Array(Set(projects)).sorted()
        if !uniqueProjects.isEmpty { add("project", "=", uniqueProjects.map(String.init)) }
        if !text.isEmpty { add("subjectOrId", "**", [text]) }
        if let typeID { add("type", "=", [String(typeID)]) }
        if let priorityID { add("priority", "=", [String(priorityID)]) }
        if let statusID {
            add("status", "=", [String(statusID)])
        } else {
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
        }
        if statusID != nil {
            if state == "mine" { add("assigned_to", "=", [currentUser.map(String.init) ?? "me"]) }
            else if state == "unassigned" { add("assigned_to", "!*") }
        }
        return .array(filters)
    }

    public func tasks(project: Int?, text: String, state: String, page: Int, sort: String = "updatedAt") async throws -> OPPage {
        try await tasks(projects: project.map { [$0] } ?? [], text: text, state: state, page: page, sort: sort, groupByProject: false)
    }

    public func tasks(projects: [Int], text: String, state: String, page: Int, sort: String = "updatedAt",
                      groupByProject: Bool = false, typeID: Int? = nil, statusID: Int? = nil, priorityID: Int? = nil) async throws -> OPPage {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // Direct #ID lookup when searching by exact task ID on page 1 with "all" state.
        if page == 1, state == "all", typeID == nil, statusID == nil, priorityID == nil,
           trimmed.hasPrefix("#"), let directID = Int(trimmed.dropFirst()), directID > 0 {
            if let found = try? await task(directID) {
                if projects.isEmpty || projects.contains(found.project.id) {
                    return OPPage(items: [found], total: 1, size: 50)
                }
                return OPPage(items: [], total: 0, size: 50)
            }
        }
        let searchText = trimmed.hasPrefix("#") ? String(trimmed.dropFirst()) : trimmed
        let filters = Self.filters(projects: projects, text: searchText, state: state, currentUser: currentUserID,
                                   typeID: typeID, statusID: statusID, priorityID: priorityID)
        var sortTerms: [JSONValue] = []
        if groupByProject { sortTerms.append(["project", "asc"]) }
        sortTerms.append([.string(sort), .string(sort == "updatedAt" ? "desc" : "asc")])
        if sort != "id" { sortTerms.append(["id", "asc"]) }
        let sortBy: JSONValue = .array(sortTerms)
        let response = try await api("work_packages", query: [
            "filters": String(decoding: filters.encoded(), as: UTF8.self),
            "sortBy": String(decoding: sortBy.encoded(), as: UTF8.self),
            "pageSize": "50", "offset": String(page)
        ])
        guard let rows = response["_embedded"]?["elements"]?.arrayValue, let total = response["total"]?.intValue else { throw OPError.response }
        var seen = Set<Int>()
        let items = try rows.map(OPTask.init).filter { seen.insert($0.id).inserted }
        if !projects.isEmpty {
            let allowed = Set(projects)
            if items.contains(where: { !allowed.contains($0.project.id) }) { throw OPError.forbidden }
        }
        return OPPage(items: items, total: total, size: response["pageSize"]?.intValue ?? 50)
    }

    public func task(_ id: Int) async throws -> OPTask {
        try await OPTask(api("work_packages/\(id)"))
    }

    // The reverse proxy prefix belongs to the HTTP request,
    // while embedded resource references are relative to OpenProject's API root.
    private var prefix: String { "/api/v3" }

    func formFor(_ draft: OPDraft) async throws -> JSONValue {
        let path = draft.original.id == 0 ? "work_packages" : "work_packages/\(draft.original.id)"
        let form = try await api(path + "/form", method: "POST", payload: draft.payload(prefix: prefix))
        guard let embedded = form["_embedded"] else { throw OPError.response }
        return embedded
    }

    static func parseValidationErrors(_ form: JSONValue) -> [String: String] {
        guard case .object(let errors) = form["validationErrors"] else { return [:] }
        var result: [String: String] = [:]
        for (key, value) in errors {
            let msg = value["message"]?.stringValue ?? "Invalid value"
            result[key] = msg
        }
        return result
    }

    public func prepare(_ draft: OPDraft) async throws -> OPDraft {
        let form = try await formFor(draft)
        var result = draft
        result.applySchema(form)
        result.validationErrors = Self.parseValidationErrors(form)
        result.writable = Set(result.schema.compactMap { key, value in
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

    func assignees(_ project: Int) async throws -> [OPChoice] {
        var choices = [OPChoice]()
        for page in 1...100 {
            let users = try await api("projects/\(project)/available_assignees", query: ["pageSize": "100", "offset": String(page)])
            guard let rows = users["_embedded"]?["elements"]?.arrayValue else { throw OPError.response }
            choices += rows.compactMap(OPChoice.init)
            if rows.isEmpty || choices.count >= (users["total"]?.intValue ?? rows.count) { break }
        }
        return choices
    }

    public func validate(_ draft: OPDraft) async throws -> [String: String] {
        let form = try await formFor(draft)
        return Self.parseValidationErrors(form)
    }

    public func save(_ draft: OPDraft) async throws -> Int {
        guard !draft.task.subject.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw OPError.invalid }
        let form = try await formFor(draft)
        guard Self.parseValidationErrors(form).isEmpty else { throw OPError.invalid }
        return try await submit(draft)
    }

    /// Saves without asking the server's form first; for drafts that were just validated.
    public func submit(_ draft: OPDraft) async throws -> Int {
        let create = draft.original.id == 0
        let result = try await api(create ? "work_packages" : "work_packages/\(draft.original.id)",
                                   method: create ? "POST" : "PATCH", payload: draft.payload(prefix: prefix), writing: true)
        guard let id = result["id"]?.intValue else { throw OPError.uncertain }
        return id
    }
}
