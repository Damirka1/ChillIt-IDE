import Foundation

/// A task split into subtasks with estimates and an order of work. Nothing exists on the server
/// until the user has looked at the whole list and confirmed it.
public struct OPBreakdown: Sendable {
    public struct Item: Sendable, Equatable {
        public var subject: String
        public var details: String
        /// Estimated work in minutes; 0 when unknown.
        public var minutes: Int
        /// Earlier items (by index) that have to be finished first.
        public var after: [Int]
        public var included = true
        /// Set once the subtask exists, so a second try creates only what is missing.
        public internal(set) var created: Int?

        public init(subject: String, details: String = "", minutes: Int = 0, after: [Int] = []) {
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

    public init(parent: OPTask, items: [Item], id: UUID = UUID()) {
        self.id = id
        self.parent = parent
        self.items = items
    }

    /// Reads what the model proposed; `after` counts from 1 there.
    init(parent: OPTask, proposal: [JSONValue]) throws {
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
            items.append(Item(subject: String(subject.prefix(255)), details: raw["description"]?.stringValue ?? "",
                              minutes: minutes, after: Array(Set(after.map { $0 - 1 })).sorted()))
        }
        self.init(parent: parent, items: items)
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
    /// Creates the chosen subtasks under the parent, then the relations between them.
    /// Stops at the first subtask that fails and reports what was created so far.
    public func create(_ plan: OPBreakdown, dates: [Int: ClosedRange<Int>]) async -> OPBreakdownResult {
        var plan = plan
        var missing = 0
        for index in plan.chosen {
            let isNew = plan.items[index].created == nil
            if isNew {
                do { plan.items[index].created = try await create(plan.items[index], under: plan.parent, dates: dates[index]) }
                catch {
                    let reason = (error as? OPError ?? .network).rawValue
                    return OPBreakdownResult(breakdown: plan, error: "“\(plan.items[index].subject)”: \(reason)", missingRelations: missing)
                }
            }
            guard isNew, let id = plan.items[index].created else { continue }
            for before in plan.predecessors(of: index) {
                guard let target = plan.items[before].created else { continue }
                do { try await follow(id, after: target) } catch { missing += 1 }
            }
        }
        return OPBreakdownResult(breakdown: plan, error: nil, missingRelations: missing)
    }

    private func create(_ item: OPBreakdown.Item, under parent: OPTask, dates: ClosedRange<Int>?) async throws -> Int {
        var draft = OPDraft(OPTask(project: parent.project))
        draft.parentID = parent.id
        draft.task.subject = item.subject
        draft.task.details = item.details
        draft = try await prepare(draft)
        if item.minutes > 0, draft.writable.contains("estimatedTime") {
            draft.changes["estimatedTime"] = "\(item.minutes / 60)h \(item.minutes % 60)m"
        }
        if let dates {
            if draft.writable.contains("startDate") { draft.changes["startDate"] = OPDay.iso(dates.lowerBound) }
            if draft.writable.contains("dueDate") { draft.task.due = OPDay.iso(dates.upperBound) }
        }
        return try await save(draft)
    }

    func follow(_ id: Int, after target: Int) async throws {
        _ = try await api("work_packages/\(id)/relations", method: "POST",
                          payload: ["type": "follows", "_links": ["to": ["href": .string("/api/v3/work_packages/\(target)")]]], writing: true)
    }
}
