@testable import ChillItCore
import Foundation
import Testing

struct StandupTests {
    private func task(_ id: Int, _ subject: String, status: String = "New", start: String? = nil, due: String? = nil, parent: Int? = nil) throws -> OPTask {
        var links: [String: JSONValue] = ["project": ["href": "/api/v3/projects/1", "title": "Demo"],
                                          "status": ["href": "/api/v3/statuses/1", "title": .string(status)]]
        if let parent { links["parent"] = ["href": .string("/api/v3/work_packages/\(parent)")] }
        return try OPTask(.object(["id": .number(Double(id)), "subject": .string(subject), "_links": .object(links),
                                   "startDate": start.map(JSONValue.string) ?? .null, "dueDate": due.map(JSONValue.string) ?? .null]))
    }

    @Test func sortsTasksIntoTodayOverdueAndBlocked() throws {
        let monday = OPDay.parse("2026-12-14")!
        let mine = [
            try task(1, "Epic", start: "2026-12-01", due: "2026-12-30"),
            try task(2, "Runs today", start: "2026-12-14", due: "2026-12-15", parent: 1),
            try task(3, "Late", due: "2026-12-11"),
            try task(4, "Next week", start: "2026-12-21", due: "2026-12-22"),
            try task(5, "Begun without dates", status: "In progress"),
            try task(6, "Stuck", start: "2026-12-14", due: "2026-12-16"),
            try task(7, "Free again", start: "2026-12-14", due: "2026-12-14"),
            try task(8, "Someday")
        ]
        // 9 is still open; 10 is not among the open ones, so it is done.
        let links = [OPDependency(id: 1, from: 6, to: 9, kind: "follows"), OPDependency(id: 2, from: 10, to: 7, kind: "blocks"),
                     OPDependency(id: 3, from: 3, to: 9, kind: "relates")]
        let report = OPStandup(mine: mine, unfinished: [try task(9, "Their API")], dependencies: links, today: monday, calendar: OPWorkCalendar())
        #expect(report.current.map(\.id) == [7, 2, 5])
        #expect(report.overdue.map(\.id) == [3])
        #expect(report.blocked.map(\.task.id) == [6] && report.blocked[0].by.map(\.id) == [9])
        // Monday reports since Friday.
        #expect(OPDay.iso(report.since) == "2026-12-11")
        #expect(report.text.contains("#6 Stuck waits for #9 Their API"))
        #expect(!report.text.contains("Epic") && !report.text.contains("Since"))
        let russian = OPStandup(mine: [try task(2, "Отчёт", status: "В работе")], unfinished: [], dependencies: [], today: monday, calendar: OPWorkCalendar())
        #expect(russian.text == "Сегодня\n• #2 Отчёт")
    }

    @Test func findsOwnCommits() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("standup-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let git = GitClient(root: root)
        try git.git(["init", "-q", "-b", "main"])
        try git.git(["config", "user.name", "Tester"])
        try git.git(["config", "user.email", "tester@example.com"])
        func commit(_ subject: String, author: String = "Tester <tester@example.com>") throws {
            try git.git(["commit", "-q", "--allow-empty", "--author", author, "-m", subject])
        }
        try commit("Mine")
        try commit("Theirs", author: "Other <other@example.com>")
        try git.git(["checkout", "-q", "-b", "side"])
        try commit("On a branch")
        try Data("a".utf8).write(to: root.appendingPathComponent("a.txt"))
        try git.git(["add", "a.txt"])
        try git.git(["stash", "-q"])
        #expect(Set(try git.myCommits(since: Date().addingTimeInterval(-3600)).map(\.subject)) == ["Mine", "On a branch"])
        #expect(try git.myCommits(since: Date().addingTimeInterval(3600)).isEmpty)
        #expect(try git.history().commits.count >= 3)
    }

    @Test func sumsMeasuredTime() {
        var focus = OPFocusTime()
        let start = Date(timeIntervalSince1970: 1_790_000_000)
        for minute in 0...10 { focus.touch(server: "s", task: 5, now: start.addingTimeInterval(Double(minute) * 60)) }
        #expect(focus.tracked(server: "s", since: "2000-01-01") == [.init(task: 5, seconds: 600)])
        #expect(focus.tracked(server: "other", since: "2000-01-01").isEmpty)
        #expect(focus.tracked(server: "s", since: "2999-01-01").isEmpty)
    }
}
