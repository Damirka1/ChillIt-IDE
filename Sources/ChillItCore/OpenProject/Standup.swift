import Foundation

/// What to say at the daily meeting: yesterday's commits, today's tasks, and what is stuck.
public struct OPStandup: Sendable {
    public struct Blocked: Sendable {
        public let task: OPTask
        /// Unfinished tasks it has to wait for.
        public let by: [OPTask]
    }
    public struct Tracked: Sendable, Equatable {
        public let task: Int
        public let seconds: Int
        public init(task: Int, seconds: Int) {
            self.task = task
            self.seconds = seconds
        }
    }

    public let today: Int
    /// First day of the report: the last working day before today.
    public let since: Int
    public var overdue: [OPTask] = []
    public var current: [OPTask] = []
    public var blocked: [Blocked] = []
    public var commits: [GitCommit] = []
    public var tracked: [Tracked] = []

    /// - Parameters:
    ///   - mine: open tasks assigned to the user.
    ///   - unfinished: open tasks among everything `mine` depends on.
    public init(mine: [OPTask], unfinished: [OPTask], dependencies: [OPDependency], commits: [GitCommit] = [],
                tracked: [Tracked] = [], today: Int, calendar: OPWorkCalendar) {
        self.today = today
        since = Self.since(today, calendar: calendar)
        self.commits = commits
        self.tracked = tracked
        let open = Dictionary((mine + unfinished).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        // An epic is reported through the subtasks the user has in it.
        let parents = Set(mine.compactMap(\.parentID))
        var listed = Set<Int>()
        for task in mine where !parents.contains(task.id) && listed.insert(task.id).inserted {
            let start = OPDay.parse(task.scheduledStart), due = OPDay.parse(task.scheduledDue)
            let late = due.map { $0 < today } ?? false
            let begun = OPWorkPlan.isInProgress(task.links["status"]?.name ?? "")
            let planned = (start ?? due).map { $0 <= today } ?? false
            guard late || begun || planned else { continue }
            let waits = Set(dependencies.filter { $0.isScheduling && $0.successor == task.id }.map(\.predecessor))
                .sorted().compactMap { open[$0] }
            if !waits.isEmpty { blocked.append(Blocked(task: task, by: waits)) }
            else if late { overdue.append(task) }
            else { current.append(task) }
        }
        func due(_ task: OPTask) -> String { task.scheduledDue.isEmpty ? "9999" : task.scheduledDue }
        overdue.sort { (due($0), $0.id) < (due($1), $1.id) }
        current.sort { (due($0), $0.id) < (due($1), $1.id) }
        blocked.sort { (due($0.task), $0.task.id) < (due($1.task), $1.task.id) }
    }

    public static func since(_ today: Int, calendar: OPWorkCalendar) -> Int {
        (1...30).lazy.map { today - $0 }.first(where: calendar.isWorking) ?? today - 1
    }

    /// Russian when the tasks or commits are, English otherwise.
    var isRussian: Bool {
        let text = (current + overdue + blocked.map(\.task)).map(\.subject) + commits.map(\.subject)
        return text.joined().unicodeScalars.contains { (0x400...0x4FF).contains($0.value) }
    }

    /// Ready to paste into a chat.
    public var text: String {
        let ru = isRussian
        var parts: [String] = []
        func section(_ title: String, _ lines: [String]) {
            if !lines.isEmpty { parts.append(title + "\n" + lines.map { "• " + $0 }.joined(separator: "\n")) }
        }
        func name(_ task: OPTask) -> String { "#\(task.id) \(task.subject)" }
        func date(_ task: OPTask) -> String { OPDay.parse(task.scheduledDue).map(OPDay.display) ?? "" }
        let yesterday = since == today - 1
        section(ru ? (yesterday ? "Вчера" : "С прошлого рабочего дня") : (yesterday ? "Yesterday" : "Since the last working day"), commits.map(\.subject))
        section(ru ? "Сегодня" : "Today", current.map(name))
        section(ru ? "Просрочено" : "Overdue", overdue.map { name($0) + (ru ? " (срок \(date($0)))" : " (due \(date($0)))") })
        section(ru ? "Ждёт других задач" : "Waiting", blocked.map {
            name($0.task) + (ru ? " ждёт " : " waits for ") + $0.by.map(name).joined(separator: ", ")
        })
        return parts.joined(separator: "\n\n")
    }

    public var messages: [AIChatMessage] {
        [AIChatMessage(role: .system, content: """
        You write a developer's daily stand-up message for the team chat. Use only the facts given; invent nothing. \
        Write in \(isRussian ? "Russian" : "English"), first person, plain text without Markdown, at most 120 words. \
        Say what was done, what is planned today, and what is blocked or late. Merge related commits into one result \
        instead of listing them. Keep task numbers like #123. Answer with the message only.
        """), AIChatMessage(role: .user, content: text)]
    }
}

extension OpenProjectClient {
    /// The user's open tasks and what they wait for.
    public func standupTasks() async throws -> (mine: [OPTask], unfinished: [OPTask], dependencies: [OPDependency]) {
        func open(_ filter: JSONValue, page: Int = 1) async throws -> (items: [OPTask], total: Int) {
            let filters: JSONValue = [["status": ["operator": "o", "values": []]], filter]
            let response = try await api("work_packages", query: [
                "filters": String(decoding: filters.encoded(), as: UTF8.self), "pageSize": "100", "offset": String(page),
                "sortBy": #"[["dueDate","asc"],["id","asc"]]"#
            ])
            guard let rows = response["_embedded"]?["elements"]?.arrayValue, let total = response["total"]?.intValue else { throw OPError.response }
            return (try rows.map(OPTask.init), total)
        }
        var mine: [OPTask] = []
        for page in 1...5 {
            let next = try await open(["assigned_to": ["operator": "=", "values": ["me"]]], page: page)
            mine += next.items
            if next.items.isEmpty || mine.count >= next.total { break }
        }
        // Without the right to see relations the rest of the report still holds.
        let links = ((try? await dependencies(among: mine.map(\.id))) ?? []).filter(\.isScheduling)
        let ids = Set(mine.map(\.id))
        let others = Set(links.filter { ids.contains($0.successor) }.map(\.predecessor)).subtracting(ids).sorted()
        var unfinished: [OPTask] = []
        for at in stride(from: 0, to: others.count, by: 100) {
            let chunk = others[at..<min(at + 100, others.count)].map { JSONValue.string(String($0)) }
            unfinished += try await open(["id": ["operator": "=", "values": .array(chunk)]]).items
        }
        return (mine, unfinished, links)
    }
}

extension GitClient {
    /// The user's own commits on any branch since a moment, newest first, without merges and stashes.
    public func myCommits(since: Date) throws -> [GitCommit] {
        let email = try git(["config", "user.email"]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !email.isEmpty else { return [] }
        var seen = Set<String>()
        return try history(limit: 200, since: since, author: "<\(email)>").commits
            .filter { $0.date >= since && $0.parents.count < 2 }
            .sorted { $0.date > $1.date }
            // A rebased commit also lives on under its old hash.
            .filter { seen.insert($0.subject).inserted }
    }
}

extension OPFocusTime {
    /// Time on every task since a day, longest first.
    public func tracked(server: String, since day: String) -> [OPStandup.Tracked] {
        tasks.compactMap { key, days in
            guard key.hasPrefix(server + "#"), let id = Int(key.dropFirst(server.count + 1)) else { return nil }
            let seconds = days.filter { $0.key >= day }.values.reduce(0, +)
            return seconds >= 60 ? OPStandup.Tracked(task: id, seconds: Int(seconds)) : nil
        }.sorted { ($1.seconds, $0.task) < ($0.seconds, $1.task) }
    }
}
