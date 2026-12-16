import Foundation

/// What the AI may ask for when it looks for tasks. Every condition narrows the result; none lists everything.
struct OPTaskSearch: Sendable, Equatable {
    enum Scope: String, Sendable { case subject, everywhere }
    static let sorts = ["updated", "due", "created", "id"]

    var query = ""
    var scope = Scope.subject
    var state = "all"
    var statuses: [Int] = []
    var types: [Int] = []
    /// 0: nobody.
    var assignee: Int?
    var parents: [Int] = []
    var ancestor: Int?
    var ids: [Int] = []
    var dueAfter = ""
    var dueBefore = ""
    var updatedAfter = ""
    var sort = "updated"
    var page = 1
    var limit = 50

    init() {}

    init(_ args: AgentArguments) throws {
        func ids(_ key: String) -> [Int] { Array(Set(args.array(key).compactMap(\.intValue))).sorted() }
        func day(_ key: String) throws -> String {
            let text = args.string(key, default: "")
            guard text.isEmpty || OPDay.parse(text) != nil else {
                throw AgentToolError("INVALID_ARGUMENTS", "\(key) must be a date", recovery: "Use YYYY-MM-DD")
            }
            return text
        }
        query = args.string("query", default: "").trimmingCharacters(in: .whitespacesAndNewlines)
        scope = Scope(rawValue: args.string("search_in", default: "subject")) ?? .subject
        state = args.string("state", default: "all")
        statuses = ids("statuses")
        types = ids("types")
        assignee = args.optionalInt("assignee")
        parents = args.optionalInt("parent").map { [$0] } ?? []
        ancestor = args.optionalInt("ancestor")
        (dueAfter, dueBefore, updatedAfter) = (try day("due_after"), try day("due_before"), try day("updated_after"))
        sort = args.string("sort", default: "updated")
        page = args.int("page", 1)
        limit = min(100, max(1, args.int("limit", 50)))
    }

    func filters(project: Int, user: Int?) -> JSONValue {
        guard case .array(var list) = OpenProjectClient.filters(projects: [project], text: "", state: state, currentUser: user) else { return [] }
        func add(_ key: String, _ op: String, _ values: [String] = []) {
            list.append(.object([key: ["operator": .string(op), "values": .array(values.map(JSONValue.string))]]))
        }
        if !query.isEmpty {
            let text = query.hasPrefix("#") && Int(query.dropFirst()) != nil ? String(query.dropFirst()) : query
            add(scope == .subject ? "subjectOrId" : "search", "**", [text])
        }
        if !statuses.isEmpty {
            // Exact statuses take the place of the open/closed group: the server reads one status filter.
            list.removeAll { $0["status"] != nil }
            add("status", "=", statuses.map(String.init))
        }
        if !types.isEmpty { add("type", "=", types.map(String.init)) }
        if let assignee { assignee == 0 ? add("assigned_to", "!*") : add("assigned_to", "=", [String(assignee)]) }
        if !parents.isEmpty { add("parent", "=", parents.map(String.init)) }
        if let ancestor { add("ancestor", "=", [String(ancestor)]) }
        if !ids.isEmpty { add("id", "=", ids.map(String.init)) }
        if !dueAfter.isEmpty || !dueBefore.isEmpty { add("dueDate", "<>d", [dueAfter, dueBefore]) }
        if !updatedAfter.isEmpty { add("updatedAt", "<>d", [updatedAfter + "T00:00:00Z", ""]) }
        return .array(list)
    }

    var sortBy: JSONValue {
        switch sort {
        case "due": [["dueDate", "asc"], ["id", "asc"]]
        case "created": [["createdAt", "desc"], ["id", "asc"]]
        case "id": [["id", "asc"]]
        default: [["updatedAt", "desc"], ["id", "asc"]]
        }
    }

    /// Where the words were found, as far as the answer tells.
    func match(_ task: OPTask) -> String? {
        let words = query.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else { return nil }
        func has(_ text: String) -> Bool { let text = text.lowercased(); return words.allSatisfy { text.contains($0) } }
        if has(task.subject) { return "subject" }
        if scope == .subject { return query.contains(String(task.id)) ? "id" : "subject" }
        return has(task.details) ? "description" : "comments, attachments or several fields"
    }

    /// The description around the first found word, or its beginning.
    func snippet(_ task: OPTask) -> String {
        let text = task.details.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let words = scope == .everywhere ? query.split(whereSeparator: \.isWhitespace) : []
        let hit = words.lazy.compactMap { text.range(of: $0, options: .caseInsensitive) }.first?.lowerBound
        let start = hit.map { text.index($0, offsetBy: -60, limitedBy: text.startIndex) ?? text.startIndex } ?? text.startIndex
        let part = text[start...].prefix(200)
        return (start > text.startIndex ? "…" : "") + part + (part.endIndex < text.endIndex ? "…" : "")
    }

    static let wordRules = "All words must occur, in any order and inside longer words, ignoring case; word forms are not matched, so search by the stem."
}

extension OPTask {
    /// Everything a reader needs to place the task, without its whole description.
    func summary(_ search: OPTaskSearch = OPTaskSearch()) -> JSONValue {
        guard case .object(var data) = json(full: false) else { return .null }
        data["parent"] = parent
        for key in ["startDate", "percentageDone", "storyPoints", "estimatedTime", "updatedAt"] {
            if let value = properties[key], !value.isNull { data[key] = value }
        }
        let text = search.snippet(self)
        if !text.isEmpty { data["snippet"] = .string(text) }
        if let match = search.match(self) { data["matched"] = .string(match) }
        return .object(data)
    }

    /// `{id, subject}` of the parent, null for a top-level task.
    var parent: JSONValue {
        guard let parentID else { return .null }
        return ["id": .number(Double(parentID)), "subject": .string(properties["parent"]?["title"]?.stringValue ?? "")]
    }
}

extension OpenProjectClient {
    func search(_ search: OPTaskSearch, project: Int) async throws -> OPPage {
        do { return try await find(search, project: project) }
        catch OPError.invalid where search.ancestor != nil {
            // Servers without the ancestor filter: collect the parents level by level.
            var all = Set([search.ancestor!]), level = all
            for _ in 0..<8 {
                var children = OPTaskSearch()
                children.parents = level.sorted()
                children.limit = 100
                level = Set(try await find(children, project: project).items.map(\.id)).subtracting(all)
                if level.isEmpty || all.count > 300 { break }
                all.formUnion(level)
            }
            var direct = search
            direct.ancestor = nil
            direct.parents = all.sorted()
            return try await find(direct, project: project)
        }
    }

    private func find(_ search: OPTaskSearch, project: Int) async throws -> OPPage {
        let response = try await api("work_packages", query: [
            "filters": String(decoding: search.filters(project: project, user: currentUserID).encoded(), as: UTF8.self),
            "sortBy": String(decoding: search.sortBy.encoded(), as: UTF8.self),
            "pageSize": String(search.limit), "offset": String(search.page)
        ])
        guard let rows = response["_embedded"]?["elements"]?.arrayValue, let total = response["total"]?.intValue else { throw OPError.response }
        let items = try rows.map(OPTask.init)
        guard items.allSatisfy({ $0.project.id == project }) else { throw OPError.forbidden }
        return OPPage(items: items, total: total, size: response["pageSize"]?.intValue ?? search.limit)
    }
}
