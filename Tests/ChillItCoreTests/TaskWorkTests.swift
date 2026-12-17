@testable import ChillItCore
import Foundation
import Testing

struct TaskWorkTests {
    private func task(_ id: Int, _ subject: String, type: String = "Feature", status: Int = 1) throws -> OPTask {
        try OPTask(["id": .number(Double(id)), "lockVersion": 1, "subject": .string(subject),
                    "_links": ["project": ["title": "Demo", "href": "/api/v3/projects/1"],
                               "status": ["title": .string(status == 1 ? "New" : "In progress"), "href": .string("/api/v3/statuses/\(status)")],
                               "type": ["title": .string(type), "href": "/api/v3/types/1"]]])
    }

    @Test func branchNames() throws {
        #expect(OPTaskBranch.name(for: try task(1842, "Separate time tracking, from absence records!")) == "feature/1842-separate-time-tracking-from-absence-records")
        #expect(OPTaskBranch.name(for: try task(7, "Не открывается файл с пробелом", type: "Ошибка")) == "bugfix/7-ne-otkryvaetsya-fayl-s-probelom")
        #expect(OPTaskBranch.name(for: try task(9, "日本語")) == "feature/9")
        #expect(OPTaskBranch.slug(String(repeating: "word ", count: 40)).count <= 48)
        #expect(OPTaskBranch.slug(String(repeating: "x", count: 90)).count == 48)
        for text in ["a..b", "x~y^z:", "end.lock", "@{now}", "back\\slash"] {
            #expect(OPTaskBranch.slug(text).allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") })
        }
    }

    @Test func taskOfABranch() {
        #expect(OPTaskBranch.taskID(in: "feature/1842-separate-time") == 1842)
        #expect(OPTaskBranch.taskID(in: "damir/fix/12") == 12)
        #expect(OPTaskBranch.taskID(in: "1842-separate-time") == 1842)
        for other in ["dev", "master", "release/2026-12", "feature/dark-theme", "feature/3d-view", "1234567", "2026-12-16", "feature/0"] {
            #expect(OPTaskBranch.taskID(in: other) == nil, "\(other)")
        }
    }

    @Test func commitMessages() {
        #expect(OPTaskBranch.commitMessage("fix: crash\n\nDetails", task: 18) == "fix: crash (#18)\n\nDetails")
        #expect(OPTaskBranch.commitMessage("fix #18: crash", task: 18) == "fix #18: crash")
        #expect(OPTaskBranch.commitMessage("fix #180", task: 18) == "fix #180 (#18)")
        #expect(OPTaskBranch.commitMessage("  ", task: 18) == "  ")
    }

    @Test func commitsJoinTheActivity() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("chillit-task-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let git = try GitClient.initializeRepository(at: folder)
        try git.git(["config", "user.name", "Tester"])
        try git.git(["config", "user.email", "tester@example.com"])
        for (n, text) in ["one (#18)", "two (#180)", "three"].enumerated() {
            // Not atomically: on Windows the rename onto the new file can hit a sharing violation.
            try text.write(to: folder.appendingPathComponent("\(n).txt"), atomically: false, encoding: .utf8)
            try git.commit(message: text, paths: ["\(n).txt"])
        }
        let commits = try git.commits(ofTask: 18)
        #expect(commits.map(\.subject) == ["one (#18)"])

        let old = OPActivity(id: 1, author: "A", createdAt: "31.12.2020 23:59", comment: "old", details: [])
        let future = OPActivity(id: 2, author: "A", createdAt: "01.01.2999 00:00", comment: "new", details: [])
        #expect(OPActivity.merging([old, future], commits: commits).map(\.comment) == ["old", "one (#18)", "new"])
    }

    @Test func planTakesAnUnassignedTask() throws {
        var draft = OPDraft(try task(5, "Task"))
        draft.writable = ["status", "assignee"]
        draft.choices = ["status": [OPChoice(1, "New"), OPChoice(2, "In progress")], "assignee": [OPChoice(73, "Me")]]
        let plan = OPWorkPlan(draft, user: 73)
        #expect(plan.status?.id == 2 && plan.assignsMe)
        #expect(try plan.draft.payload(prefix: "/api/v3")["_links"]?["assignee"]?["href"]?.stringValue == "/api/v3/users/73")

        draft.writable = ["assignee"]
        #expect(OPWorkPlan(draft, user: 1).status == nil)
        #expect(!OPWorkPlan(draft, user: 1).assignsMe)
        var started = OPDraft(try task(5, "Task", status: 2))
        started.writable = draft.writable.union(["status"])
        started.choices = draft.choices
        #expect(OPWorkPlan(started, user: nil).status == nil)
    }

    @Test func focusTimeCountsWorkNotBreaks() {
        var time = OPFocusTime()
        let start = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 16, hour: 10))!
        func touch(_ minute: Double, _ task: Int?) { time.touch(server: "s", task: task, now: start.addingTimeInterval(minute * 60)) }
        touch(0, 1); touch(2, 1); touch(4, 1)     // 4 minutes
        touch(60, 1); touch(61, 1)                // a break, then 1 minute
        touch(62, 2); touch(64, 2)                // another branch: 2 minutes
        touch(65, nil); touch(66, nil); touch(67, 1)
        #expect(time.days(server: "s", task: 1).map(\.seconds) == [300])
        #expect(time.days(server: "s", task: 2).map(\.seconds) == [120])
        #expect(time.days(server: "other", task: 1).isEmpty)
        time.clear(server: "s", task: 1, day: "2026-12-16")
        #expect(time.days(server: "s", task: 1).isEmpty)
        time.prune(now: start.addingTimeInterval(40 * 86400))
        #expect(time.tasks.isEmpty)
    }

    @Test func durations() {
        #expect(OPFocusTime.text(5100) == "1h 25m")
        #expect(OPFocusTime.text(20) == "1m")
        #expect(OPFocusTime.text(7200) == "2h")
        for (text, minutes) in [("1h 25m", 85), ("1:25", 85), ("1.5h", 90), ("1,5 ч", 90), ("90m", 90), ("2h", 120)] {
            #expect(OPFocusTime.minutes(text) == minutes, "\(text)")
        }
        for bad in ["", "abc", "1:75", "-2h", "0m", "25h", "nanh", "90"] { #expect(OPFocusTime.minutes(bad) == nil, "\(bad)") }
    }
}
