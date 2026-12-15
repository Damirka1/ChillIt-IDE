@testable import ChillItCore
import Foundation
import Testing

struct OpenProjectPlanningTests {
    private func filters(_ query: OPTaskQuery) -> String {
        String(decoding: query.filters.encoded(), as: UTF8.self)
    }

    @Test func dateRangeAndUnscheduledFiltersAreEncoded() {
        var query = OPTaskQuery(projects: [3, 1, 3], text: "  login ", state: "open")
        query.datesFrom = "2026-12-01"
        query.datesTo = "2026-12-31"
        let text = filters(query)
        #expect(text.contains("\"datesInterval\""))
        #expect(text.contains("\"<>d\""))
        #expect(text.contains("2026-12-01") && text.contains("2026-12-31"))
        #expect(text.contains("\"subjectOrId\""))
        #expect(query.projects == [1, 3])
        #expect(query.text == "login")

        var unscheduled = OPTaskQuery()
        unscheduled.unscheduled = true
        let empty = filters(unscheduled)
        #expect(empty.contains("\"startDate\"") && empty.contains("\"dueDate\"") && empty.contains("\"!*\""))
    }

    @Test func filterKeyIgnoresPagingStatusAndDates() {
        var a = OPTaskQuery(projects: [1], text: "x")
        var b = a
        a.page = 3
        a.statusID = 7
        a.datesFrom = "2026-01-01"
        b.pageSize = 200
        #expect(a.filterKey == b.filterKey)
        b.text = "y"
        #expect(b.filterKey != a.filterKey)
    }

    @Test func relationsParseAndOrderPredecessors() throws {
        let json: JSONValue = ["id": 5, "type": "follows",
                               "_links": ["from": ["href": "/api/v3/work_packages/20"], "to": ["href": "/api/v3/work_packages/10"]]]
        let relation = try #require(OPDependency(json))
        #expect(relation.predecessor == 10)
        #expect(relation.successor == 20)
        #expect(relation.isScheduling)
        let blocks = OPDependency(id: 6, from: 1, to: 2, kind: "blocks")
        #expect(blocks.predecessor == 1 && blocks.successor == 2)
        #expect(!OPDependency(id: 7, from: 1, to: 2, kind: "relates").isScheduling)
        #expect(OPDependency(["id": 8, "type": "follows"]) == nil)
    }

    @Test func milestonesParentsAndManualScheduling() throws {
        let milestone = try OPTask(["id": 1, "subject": "Release", "date": "2026-12-24", "scheduleManually": false,
                                    "_links": ["project": ["href": "/api/v3/projects/1", "title": "P"],
                                               "parent": ["href": "/api/v3/work_packages/9", "title": "Epic"],
                                               "type": ["href": "/api/v3/types/4", "title": "Milestone"]]])
        #expect(milestone.isMilestone)
        #expect(milestone.scheduledStart == "2026-12-24")
        #expect(milestone.scheduledDue == "2026-12-24")
        #expect(milestone.parentID == 9)
        #expect(!milestone.schedulesManually)

        let task = try OPTask(["id": 2, "subject": "Work", "startDate": "2026-12-01", "dueDate": "2026-12-05",
                               "_links": ["project": ["href": "/api/v3/projects/1", "title": "P"]]])
        #expect(!task.isMilestone)
        #expect(task.parentID == nil)
        #expect(task.schedulesManually)
    }

    @Test func rescheduleRespectsWritableDates() throws {
        let task = try OPTask(["id": 2, "lockVersion": 1, "subject": "Work", "startDate": "2026-12-01", "dueDate": "2026-12-05",
                               "_links": ["project": ["href": "/api/v3/projects/1", "title": "P"]]])
        var draft = OPDraft(task)
        draft.writable = ["startDate", "dueDate"]
        try draft.reschedule(start: "2026-12-03", due: "2026-12-07")
        #expect(draft.changes["startDate"] == "2026-12-03")
        #expect(draft.task.due == "2026-12-07")

        // Automatic scheduling: the form makes the start date read-only.
        var derived = OPDraft(task)
        derived.writable = ["dueDate"]
        #expect(throws: OPError.forbidden) { try derived.reschedule(start: "2026-12-02", due: "2026-12-05") }
        // Only the due date changes: allowed.
        try derived.reschedule(start: "2026-12-01", due: "2026-12-09")
        #expect(derived.task.due == "2026-12-09")
        #expect(derived.changes["startDate"] == nil)
    }

    @Test func milestoneRescheduleUsesItsSingleDate() throws {
        let milestone = try OPTask(["id": 3, "lockVersion": 1, "subject": "Go live", "date": "2026-12-24",
                                    "_links": ["project": ["href": "/api/v3/projects/1", "title": "P"],
                                               "type": ["href": "/api/v3/types/4", "title": "Milestone"]]])
        var draft = OPDraft(milestone)
        draft.writable = ["date"]
        try draft.reschedule(start: "2026-12-26", due: "2026-12-26")
        #expect(draft.changes["date"] == "2026-12-26")
        var locked = OPDraft(milestone)
        #expect(throws: OPError.forbidden) { try locked.reschedule(start: "2026-12-26", due: "2026-12-26") }
    }

    @Test func demoPlanningDataCoversEveryTimelineCase() throws {
        let today = Date()
        let demo = try OPDraft.samplePlanningForCapture(today: today)
        #expect(demo.tasks.count >= 30)
        #expect(demo.tasks.contains { $0.isMilestone })
        #expect(demo.tasks.contains { $0.scheduledStart.isEmpty && $0.scheduledDue.isEmpty })
        #expect(demo.tasks.contains { !$0.scheduledStart.isEmpty && $0.scheduledDue.isEmpty })
        #expect(demo.tasks.contains { $0.parentID != nil })
        let ids = Set(demo.tasks.map(\.id))
        #expect(demo.dependencies.allSatisfy { ids.contains($0.from) && ids.contains($0.to) })
    }
}

struct OpenProjectActivityTests {
    @Test func activityKeepsTheLinkedUserForNaming() throws {
        let linked = try #require(OPActivity(["id": 1, "createdAt": "2026-12-02T05:04:00Z",
                                              "details": [["raw": "Status set to New"]],
                                              "_links": ["user": ["href": "/api/v3/users/7"]]]))
        #expect(linked.author.isEmpty)
        #expect(linked.authorID == 7)
        let titled = try #require(OPActivity(["id": 2, "details": [["raw": "x"]],
                                              "_links": ["user": ["href": "/api/v3/users/7", "title": "Damir"]]]))
        #expect(titled.author == "Damir")
        let system = try #require(OPActivity(["id": 3, "details": [["raw": "x"]]]))
        #expect(system.author == "System")
        #expect(system.authorID == nil)
    }

    @Test func activityTimesUseTheLocalZoneNotUTC() {
        let shown = OPActivity.formatDate("2026-12-02T05:04:00Z")
        let fmt = DateFormatter()
        fmt.dateFormat = "dd.MM.yyyy HH:mm"
        fmt.timeZone = LocalTimeZone.resolved
        let date = ISO8601DateFormatter().date(from: "2026-12-02T05:04:00Z")!
        #expect(shown == fmt.string(from: date))
        #if os(Windows)
        // Windows: the offset must match the C runtime's view of local time.
        var t = time(nil)
        var g = tm()
        gmtime_s(&g, &t)
        #expect(LocalTimeZone.resolved.secondsFromGMT() == Int(t) - Int(mktime(&g)))
        #endif
    }
}
