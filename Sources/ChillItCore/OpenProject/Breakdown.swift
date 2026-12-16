import Foundation

/// A task split into subtasks with estimates and an order of work. Nothing exists on the server
/// until the user has looked at the whole list and confirmed it.
public struct OPBreakdown: Sendable {
    public struct Item: Sendable, Equatable {
        public var subject: String
        public var details: String
        /// Estimated work in minutes; 0 when unknown.
        public var minutes: Int
        public var points: Int?
        /// nil: the project's default type.
        public var type: OPChoice?
        /// Earlier items (by index) that have to be finished first.
        public var after: [Int]
        public var included = true
        /// Set once the subtask exists, so a second try creates only what is missing.
        public internal(set) var created: Int?

        public init(subject: String, details: String = "", minutes: Int = 0, after: [Int] = [], points: Int? = nil, type: OPChoice? = nil) {
            self.points = points
            self.type = type
            self.subject = subject
            self.details = details
            self.minutes = minutes
            self.after = after
        }
    }

    public static let maxItems = 20
    public static let maxMinutes = 400 * 60
    public let id: UUID
    public let parent: OPTask
    public var items: [Item]
    /// Types a subtask may have, the project's default first.
    public var types: [OPChoice] = []
    /// Types with story points.
    public var pointTypes: Set<Int> = []

    public func allowsPoints(_ index: Int) -> Bool { (items[index].type ?? types.first).map { pointTypes.contains($0.id) } ?? false }
    public var totalPoints: Int { chosen.reduce(0) { $0 + (allowsPoints($1) ? items[$1].points ?? 0 : 0) } }

    public init(parent: OPTask, items: [Item], id: UUID = UUID()) {
        self.id = id
        self.parent = parent
        self.items = items
    }

    /// Reads what the model proposed; `after` counts from 1 there.
    init(parent: OPTask, proposal: [JSONValue], types: [OPChoice] = [], pointTypes: Set<Int> = []) throws {
        guard (1...Self.maxItems).contains(proposal.count) else {
            throw AgentToolError("INVALID_ARGUMENTS", "Send 1 to \(Self.maxItems) subtasks")
        }
        var items: [Item] = []
        for (index, raw) in proposal.enumerated() {
            let subject = raw["subject"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !subject.isEmpty else { throw AgentToolError("INVALID_ARGUMENTS", "Subtask \(index + 1) has no subject") }
            var minutes = 0
            if let text = raw["estimate"]?.stringValue, !text.isEmpty {
                guard let value = OPFocusTime.minutes(text, limit: Self.maxMinutes) else {
                    throw AgentToolError("INVALID_ARGUMENTS", "Subtask \(index + 1): estimate \"\(text.prefix(20))\" is not a duration", recovery: "Use 4h or 1h 30m")
                }
                minutes = value
            }
            let after = (raw["after"]?.arrayValue ?? []).compactMap(\.intValue)
            guard after.allSatisfy({ (1...max(1, index)).contains($0) && index > 0 }) else {
                throw AgentToolError("INVALID_ARGUMENTS", "Subtask \(index + 1) may only follow earlier ones",
                                     recovery: "List the subtasks in the order of work; after holds positions from 1 to \(index)")
            }
            var type = types.first
            if let wanted = raw["type"]?.intValue {
                guard let known = types.first(where: { $0.id == wanted }) else {
                    throw AgentToolError("INVALID_ARGUMENTS", "Subtask \(index + 1): type \(wanted) is not allowed here",
                                         recovery: "Allowed types: " + types.map { "\($0.id) \($0.name)" }.joined(separator: ", "))
                }
                type = known
            }
            let points = raw["storyPoints"]?.intValue
            if let type, pointTypes.contains(type.id), points == nil {
                throw AgentToolError("INVALID_ARGUMENTS", "Subtask \(index + 1) has no storyPoints, and type \(type.name) uses them",
                                     recovery: "Send storyPoints for every subtask of these types: " + types.filter { pointTypes.contains($0.id) }.map(\.name).joined(separator: ", "))
            }
            items.append(Item(subject: String(subject.prefix(255)), details: raw["description"]?.stringValue ?? "",
                              minutes: minutes, after: Array(Set(after.map { $0 - 1 })).sorted(),
                              points: points, type: type))
        }
        self.init(parent: parent, items: items)
        self.types = types
        self.pointTypes = pointTypes
    }

    public var chosen: [Int] { items.indices.filter { items[$0].included } }
    public var totalMinutes: Int { chosen.reduce(0) { $0 + items[$1].minutes } }
    public var createdIDs: [Int] { items.compactMap(\.created) }

    /// What an item waits for once excluded items are gone: their own predecessors take their place.
    public func predecessors(of index: Int) -> [Int] {
        var result = Set<Int>()
        func add(_ list: [Int]) { for i in list { if items[i].included { result.insert(i) } else { add(items[i].after) } } }
        add(items[index].after)
        return result.sorted()
    }

    /// Dates from `first` on: eight working hours a day, each item after the last one it waits for.
    public func schedule(from first: Int, calendar: OPWorkCalendar) -> [Int: ClosedRange<Int>] {
        var dates: [Int: ClosedRange<Int>] = [:]
        for index in chosen {
            let ready = predecessors(of: index).compactMap { dates[$0]?.upperBound }.max().map { $0 + 1 } ?? first
            let start = calendar.next(from: ready)
            dates[index] = start...calendar.finish(from: start, count: max(1, (items[index].minutes + 479) / 480))
        }
        return dates
    }
}

public struct OPBreakdownResult: Sendable {
    /// The breakdown with the IDs of what exists now.
    public let breakdown: OPBreakdown
    public let error: String?
    /// Relations the server refused; the subtasks themselves exist.
    public let missingRelations: Int
}

extension OpenProjectClient {
    /// The types a subtask of `parent` may have, the default first, and which of them use story points.
    func subtaskTypes(of parent: OPTask) async throws -> (types: [OPChoice], points: Set<Int>) {
        var draft = OPDraft(OPTask(project: parent.project))
        draft.parentID = parent.id
        let form = try await prepare(draft)
        let chosen = form.task.links["type"]
        var types = form.choices["type"] ?? []
        if let chosen { types = [chosen] + types.filter { $0.id != chosen.id } }
        var points = Set<Int>()
        if let chosen, form.writable.contains("storyPoints") { points.insert(chosen.id) }
        // Fields depend on the type, and only its form tells them.
        try await withThrowingTaskGroup(of: Int?.self) { group in
            for type in types.prefix(12) where type.id != chosen?.id {
                var variant = draft
                variant.task.links["type"] = type
                let other = variant, id = type.id
                group.addTask { try await self.allows("storyPoints", other) ? id : nil }
            }
            for try await id in group { if let id { points.insert(id) } }
        }
        return (types, points)
    }

    private func allows(_ key: String, _ draft: OPDraft) async throws -> Bool {
        try await formFor(draft)["schema"]?[key]?["writable"]?.boolValue == true
    }

    /// Creates the chosen subtasks under the parent, then the relations between them.
    /// Stops at the first subtask that fails and reports what was created so far.
    /// `progress` hears about every finished step: the plan so far, and how many steps of how many are done.
    public func create(_ plan: OPBreakdown, dates: [Int: ClosedRange<Int>],
                       progress: @Sendable (OPBreakdown, Int, Int) -> Void = { _, _, _ in }) async -> OPBreakdownResult {
        var plan = plan
        var missing = 0, done = 0
        let fresh = plan.chosen.filter { plan.items[$0].created == nil }
        let links = fresh.reduce(0) { $0 + plan.predecessors(of: $1).count }
        // The form is asked once per type, not once per subtask.
        var forms: [Int: OPDraft] = [:]
        progress(plan, 0, fresh.count + links)
        for index in fresh {
            do {
                let type = plan.items[index].type
                let form: OPDraft
                if let known = forms[type?.id ?? 0] { form = known } else {
                    var draft = OPDraft(OPTask(project: plan.parent.project))
                    draft.parentID = plan.parent.id
                    if let type { draft.task.links["type"] = type }
                    form = try await prepare(draft)
                    forms[type?.id ?? 0] = form
                }
                plan.items[index].created = try await create(plan.items[index], from: form, dates: dates[index])
            } catch {
                let reason = (error as? OPError ?? .network).rawValue
                return OPBreakdownResult(breakdown: plan, error: "“\(plan.items[index].subject)”: \(reason)", missingRelations: missing)
            }
            done += 1
            progress(plan, done, fresh.count + links)
            guard let id = plan.items[index].created else { continue }
            for before in plan.predecessors(of: index) {
                if let target = plan.items[before].created {
                    do { try await follow(id, after: target) } catch { missing += 1 }
                }
                done += 1
                progress(plan, done, fresh.count + links)
            }
        }
        return OPBreakdownResult(breakdown: plan, error: nil, missingRelations: missing)
    }

    private func create(_ item: OPBreakdown.Item, from form: OPDraft, dates: ClosedRange<Int>?) async throws -> Int {
        var draft = form
        draft.task.subject = item.subject
        draft.task.details = item.details
        if item.minutes > 0, draft.writable.contains("estimatedTime") {
            draft.changes["estimatedTime"] = "\(item.minutes / 60)h \(item.minutes % 60)m"
        }
        if let points = item.points, draft.writable.contains("storyPoints") { draft.changes["storyPoints"] = String(points) }
        if let dates {
            if draft.writable.contains("startDate") { draft.changes["startDate"] = OPDay.iso(dates.lowerBound) }
            if draft.writable.contains("dueDate") { draft.task.due = OPDay.iso(dates.upperBound) }
        }
        return try await submit(draft)
    }

    func follow(_ id: Int, after target: Int) async throws {
        _ = try await api("work_packages/\(id)/relations", method: "POST",
                          payload: ["type": "follows", "_links": ["to": ["href": .string("/api/v3/work_packages/\(target)")]]], writing: true)
    }
}
