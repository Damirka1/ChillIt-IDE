import Foundation

/// The filters shared by the table, the board and the timeline, plus what one
/// request should fetch. Equal queries are equal cache keys.
public struct OPTaskQuery: Sendable, Hashable {
    public var projects: [Int]
    public var text: String
    public var state: String
    public var typeID: Int?
    public var statusID: Int?
    public var priorityID: Int?
    public var sort: String
    /// Tasks whose start..due range touches this ISO interval (inclusive).
    public var datesFrom: String?
    public var datesTo: String?
    /// Only tasks with neither a start nor a due date.
    public var unscheduled = false
    public var page = 1
    public var pageSize = 50

    public init(projects: [Int] = [], text: String = "", state: String = "all", typeID: Int? = nil,
                statusID: Int? = nil, priorityID: Int? = nil, sort: String = "updatedAt") {
        self.projects = Array(Set(projects)).sorted()
        self.text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        self.state = state
        self.typeID = typeID
        self.statusID = statusID
        self.priorityID = priorityID
        self.sort = sort
    }

    /// The same filters without paging, status or dates: the key a view caches under.
    public var filterKey: OPTaskQuery {
        var key = self
        key.page = 1
        key.pageSize = 0
        key.statusID = nil
        key.datesFrom = nil
        key.datesTo = nil
        key.unscheduled = false
        return key
    }

    var filters: JSONValue {
        let search = text.hasPrefix("#") ? String(text.dropFirst()) : text
        guard case .array(var list) = OpenProjectClient.filters(projects: projects, text: search, state: state,
                                                                typeID: typeID, statusID: statusID,
                                                                priorityID: priorityID) else { return .array([]) }
        func add(_ key: String, _ op: String, _ values: [String] = []) {
            list.append(.object([key: ["operator": .string(op), "values": .array(values.map(JSONValue.string))]]))
        }
        if let from = datesFrom, let to = datesTo { add("datesInterval", "<>d", [from, to]) }
        if unscheduled {
            add("startDate", "!*")
            add("dueDate", "!*")
        }
        return .array(list)
    }
}

/// A scheduling relation between two tasks ("from" follows / blocks / … "to").
public struct OPDependency: Sendable, Hashable {
    public let id: Int
    public let from: Int
    public let to: Int
    public let kind: String
    /// Working days left free between the two tasks.
    public let lag: Int
    public init(id: Int, from: Int, to: Int, kind: String, lag: Int = 0) {
        self.lag = lag
        self.id = id
        self.from = from
        self.to = to
        self.kind = kind
    }

    /// The task that has to finish first, and the one that waits for it.
    public var predecessor: Int { kind == "follows" ? to : from }
    public var successor: Int { kind == "follows" ? from : to }
    /// Relations that order work in time (drawn as arrows); others only highlight.
    public var isScheduling: Bool { ["follows", "precedes", "blocks", "blocked"].contains(kind) }
}

extension OPTask {
    public var parentID: Int? {
        properties["parent"]?["href"]?.stringValue?.split(separator: "/").last.flatMap { Int($0) }
    }

    /// Milestones have a single `date` instead of start and due dates.
    public var isMilestone: Bool {
        if properties["date"]?.stringValue?.isEmpty == false && properties["startDate"] == nil { return true }
        let type = links["type"]?.name.lowercased() ?? ""
        return type.contains("milestone") || type.contains("веха")
    }

    /// Start date as stored (milestones: their single date).
    public var scheduledStart: String {
        isMilestone ? (properties["date"]?.stringValue ?? due) : (properties["startDate"]?.stringValue ?? "")
    }

    /// Due date as stored (milestones: their single date).
    public var scheduledDue: String {
        isMilestone ? (properties["date"]?.stringValue ?? due) : due
    }

    /// False when OpenProject derives the dates from relations or children.
    public var schedulesManually: Bool { properties["scheduleManually"]?.boolValue ?? true }
}

extension OPDraft {
    /// Moves the draft to new dates, checking what the server form lets the user change.
    /// Milestones take one date; other tasks take start and due dates.
    public mutating func reschedule(start: String, due newDue: String) throws {
        if original.isMilestone || (writable.contains("date") && !writable.contains("startDate")) {
            guard writable.contains("date") else { throw OPError.forbidden }
            changes["date"] = newDue.isEmpty ? start : newDue
            return
        }
        if start != original.scheduledStart {
            guard writable.contains("startDate") else { throw OPError.forbidden }
            changes["startDate"] = start
        }
        if newDue != original.scheduledDue {
            guard writable.contains("dueDate") else { throw OPError.forbidden }
            task.due = newDue
        }
    }
}

extension OpenProjectClient {
    public func tasks(_ query: OPTaskQuery) async throws -> OPPage {
        var sortTerms: [JSONValue] = [[.string(query.sort), .string(query.sort == "updatedAt" ? "desc" : "asc")]]
        if query.sort != "id" { sortTerms.append(["id", "asc"]) }
        let response = try await api("work_packages", query: [
            "filters": String(decoding: query.filters.encoded(), as: UTF8.self),
            "sortBy": String(decoding: JSONValue.array(sortTerms).encoded(), as: UTF8.self),
            "pageSize": String(max(1, query.pageSize)), "offset": String(query.page)
        ])
        guard let rows = response["_embedded"]?["elements"]?.arrayValue, let total = response["total"]?.intValue else {
            throw OPError.response
        }
        var seen = Set<Int>()
        let items = try rows.map(OPTask.init).filter { seen.insert($0.id).inserted }
        if !query.projects.isEmpty {
            let allowed = Set(query.projects)
            if items.contains(where: { !allowed.contains($0.project.id) }) { throw OPError.forbidden }
        }
        return OPPage(items: items, total: total, size: response["pageSize"]?.intValue ?? query.pageSize)
    }

    /// All relations touching any of `ids`, in as few requests as the server's page size allows.
    public func dependencies(among ids: [Int]) async throws -> [OPDependency] {
        let wanted = Array(Set(ids)).sorted()
        guard !wanted.isEmpty else { return [] }
        var result: [OPDependency] = []
        // Keep the filter URL short: a few hundred IDs per request.
        for chunk in stride(from: 0, to: wanted.count, by: 200).map({ Array(wanted[$0..<min($0 + 200, wanted.count)]) }) {
            let filters: JSONValue = [["involved": ["operator": "=", "values": .array(chunk.map { .string(String($0)) })]]]
            for page in 1...20 {
                let response = try await api("relations", query: [
                    "filters": String(decoding: filters.encoded(), as: UTF8.self),
                    "pageSize": "500", "offset": String(page)
                ])
                guard let rows = response["_embedded"]?["elements"]?.arrayValue else { throw OPError.response }
                result += rows.compactMap(OPDependency.init)
                if rows.isEmpty || page * 500 >= (response["total"]?.intValue ?? 0) { break }
            }
        }
        var seen = Set<Int>()
        return result.filter { seen.insert($0.id).inserted }
    }
}

extension OPDependency {
    init?(_ json: JSONValue) {
        func target(_ key: String) -> Int? {
            json["_links"]?[key]?["href"]?.stringValue?.split(separator: "/").last.flatMap { Int($0) }
        }
        guard let id = json["id"]?.intValue, let from = target("from"), let to = target("to"),
              let kind = json["type"]?.stringValue else { return nil }
        self.init(id: id, from: from, to: to, kind: kind, lag: json["lag"]?.intValue ?? 0)
    }
}

#if DEBUG
extension OPDraft {
    /// Demo board and timeline for screenshots: dates are relative to `today`, so the
    /// timeline always opens on current work. No network, no real data.
    public static func samplePlanningForCapture(today: Date = Date()) throws -> (tasks: [OPTask], dependencies: [OPDependency]) {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = LocalTimeZone.resolved
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.calendar = cal
        fmt.dateFormat = "yyyy-MM-dd"
        let base = cal.startOfDay(for: today)
        func day(_ n: Int?) -> String? { n.flatMap { cal.date(byAdding: .day, value: $0, to: base) }.map(fmt.string) }
        let statuses = [(1, "New"), (2, "In progress"), (3, "In review"), (5, "On hold"), (4, "Closed")]
        let projects = [(1, "Platform"), (2, "Backend API"), (4, "Analytics"), (5, "Mobile")]
        let people = ["Alex M.", "Sam R.", "Irina Li", "Anna K.", nil]
        let priorities = [(2, "Normal"), (3, "High"), (4, "Urgent"), (1, "Low")]
        // id, subject, status, start, due, type, parent, progress
        let rows: [(Int, String, Int, Int?, Int?, String, Int?, Int)] = [
            (2001, "Keycloak device sign-in for the IDE", 2, -12, 9, "Epic", nil, 55),
            (2002, "Device code screen and polling", 4, -12, -6, "Feature", 2001, 100),
            (2003, "Refresh tokens without logging out", 3, -5, 1, "Feature", 2001, 80),
            (2004, "Show account menu in the title bar", 2, -1, 4, "Feature", 2001, 40),
            (2005, "Sign-in ready for beta", 1, nil, 9, "Milestone", 2001, 0),
            (2010, "Planning views for tasks", 2, -3, 20, "Epic", nil, 25),
            (2011, "Kanban board with drag and drop", 2, -3, 3, "Feature", 2010, 60),
            (2012, "Gantt zoom levels and frozen columns", 1, 2, 10, "Feature", 2010, 0),
            (2013, "Drag bars to change dates", 1, 9, 15, "Feature", 2010, 0),
            (2014, "Dependency arrows", 1, 14, 20, "Feature", 2010, 0),
            (2015, "Load tasks per status and date range", 3, -2, 2, "Task", 2010, 90),
            (2020, "Fix refresh token race condition", 3, -2, -2, "Bug", nil, 80),
            (2021, "Crash when the server returns an empty page", 2, 0, 0, "Bug", nil, 30),
            (2022, "Index task descriptions for instant search", 1, 3, 12, "Task", nil, 0),
            (2023, "Export sprint velocity to CSV", 4, -20, -9, "Task", nil, 100),
            (2024, "Weekly report draft", 5, -8, -3, "Task", nil, 20),
            (2025, "Release 1.4", 1, nil, 24, "Milestone", nil, 0),
            (2026, "Translate settings screen", 1, 6, nil, "Task", nil, 0),
            (2027, "Audit log retention", 5, nil, -4, "Task", nil, 0),
            (2028, "Spike: offline task cache", 1, nil, nil, "Task", nil, 0),
            (2029, "Dark theme contrast pass", 2, -6, 5, "Task", nil, 50),
            (2030, "Mobile push for due tasks", 1, 18, 40, "Feature", nil, 0),
            (2031, "Quarterly planning review", 1, nil, 45, "Milestone", nil, 0),
            (2032, "Migrate reports to new schema", 2, -30, 30, "Epic", nil, 35),
            (2033, "Schema design", 4, -30, -16, "Task", 2032, 100),
            (2034, "Backfill historical entries", 2, -15, 6, "Task", 2032, 45),
            (2035, "Switch dashboards over", 1, 7, 30, "Task", 2032, 0),
            (2036, "Rate limits for the public API", 3, -4, 3, "Task", nil, 70),
            (2037, "Accessibility labels for charts", 1, 11, 13, "Task", nil, 0),
            (2038, "Customer interview notes", 4, -9, -9, "Task", nil, 100),
            (2039, "Upgrade TLS certificates", 1, 1, 1, "Task", nil, 0),
            (2040, "Holiday freeze", 5, 8, 21, "Task", nil, 0),
        ]
        var tasks: [OPTask] = []
        for (n, row) in rows.enumerated() {
            let status = statuses.first { $0.0 == row.2 }!
            let project = projects[n % projects.count]
            let priority = priorities[n % priorities.count]
            var links: [String: JSONValue] = [
                "project": ["title": .string(project.1), "href": .string("/api/v3/projects/\(project.0)")],
                "status": ["title": .string(status.1), "href": .string("/api/v3/statuses/\(status.0)")],
                "priority": ["title": .string(priority.1), "href": .string("/api/v3/priorities/\(priority.0)")],
                "type": ["title": .string(row.5), "href": .string("/api/v3/types/\(["Feature": 1, "Bug": 2, "Task": 3, "Milestone": 4, "Epic": 5][row.5] ?? 3)")]
            ]
            if let person = people[n % people.count] {
                links["assignee"] = ["title": .string(person), "href": .string("/api/v3/users/\(n % 4 + 2)")]
            }
            if let parent = row.6 { links["parent"] = ["title": "", "href": .string("/api/v3/work_packages/\(parent)")] }
            var json: [String: JSONValue] = [
                "id": .number(Double(row.0)), "lockVersion": 1, "subject": .string(row.1),
                "percentageDone": .number(Double(row.7)), "storyPoints": .number(Double([1, 2, 3, 5, 8][n % 5])),
                "scheduleManually": .bool(![2001, 2010, 2032, 2003, 2004, 2005, 2012, 2013, 2014].contains(row.0)), "_links": .object(links)
            ]
            if row.5 == "Milestone" {
                json["date"] = day(row.4).map(JSONValue.string) ?? .null
            } else {
                json["startDate"] = day(row.3).map(JSONValue.string) ?? .null
                json["dueDate"] = day(row.4).map(JSONValue.string) ?? .null
            }
            tasks.append(try OPTask(.object(json)))
        }
        let dependencies = [
            OPDependency(id: 1, from: 2003, to: 2002, kind: "follows"),
            OPDependency(id: 2, from: 2004, to: 2003, kind: "follows"),
            OPDependency(id: 3, from: 2005, to: 2004, kind: "follows"),
            OPDependency(id: 4, from: 2012, to: 2011, kind: "follows"),
            OPDependency(id: 5, from: 2013, to: 2012, kind: "follows"),
            OPDependency(id: 6, from: 2014, to: 2013, kind: "follows"),
            OPDependency(id: 7, from: 2020, to: 2021, kind: "blocks"),
            OPDependency(id: 8, from: 2035, to: 2034, kind: "follows"),
            OPDependency(id: 9, from: 2022, to: 2015, kind: "relates"),
        ]
        return (tasks, dependencies)
    }
}
#endif
