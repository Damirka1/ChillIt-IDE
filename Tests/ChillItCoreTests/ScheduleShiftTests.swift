@testable import ChillItCore
import Foundation
import Testing

struct ScheduleShiftTests {
    // 2026-12-14 is a Monday.
    private let monday = OPDay.parse("2026-12-14")!

    private func task(_ id: Int, _ start: Int, _ due: Int, manual: Bool = false, parent: Int? = nil) throws -> OPTask {
        var links: [String: JSONValue] = ["project": ["title": "Demo", "href": "/api/v3/projects/1"]]
        if let parent { links["parent"] = ["href": .string("/api/v3/work_packages/\(parent)")] }
        return try OPTask(["id": .number(Double(id)), "subject": "T", "scheduleManually": .bool(manual),
                           "startDate": .string(OPDay.iso(monday + start)), "dueDate": .string(OPDay.iso(monday + due)),
                           "_links": .object(links)])
    }
    private func after(_ a: Int, _ b: Int, lag: Int = 0) -> OPDependency { OPDependency(id: a * 100 + b, from: b, to: a, kind: "follows", lag: lag) }
    private func effects(_ id: Int, _ start: Int, _ due: Int, _ tasks: [OPTask], _ links: [OPDependency]) -> [OPShift] {
        OPScheduleShift.effects(of: id, start: monday + start, due: monday + due, tasks: tasks, dependencies: links, calendar: OPWorkCalendar())
    }

    @Test func calendar() {
        let days = OPWorkCalendar(holidays: [monday + 2])
        #expect(days.next(from: monday + 5) == monday + 7)
        #expect(days.finish(from: monday, count: 3) == monday + 3)   // Wednesday is free
        #expect(days.finish(from: monday, count: 1) == monday)
        #expect(days.count(monday...(monday + 6)) == 4)
        #expect(OPWorkCalendar(weekdays: []).isWorking(monday + 6))
    }

    @Test func aChainMovesOverTheWeekend() throws {
        // Mon–Tue, Wed–Thu, Fri. The first now ends on Thursday.
        let tasks = [try task(1, 0, 1), try task(2, 2, 3), try task(3, 4, 4)]
        let result = effects(1, 0, 3, tasks, [after(1, 2), after(2, 3)])
        #expect(result.map(\.task) == [2, 3])
        #expect(result.map(\.start) == [monday + 4, monday + 8])
        #expect(result.map(\.due) == [monday + 7, monday + 8])
        #expect(result.map(\.days) == [2, 4])
        // Back again: successors come earlier too.
        let earlier = effects(1, 0, 0, tasks, [after(1, 2), after(2, 3)])
        #expect(earlier.map(\.days) == [-1, -1])
        #expect(effects(1, 0, 1, tasks, [after(1, 2), after(2, 3)]).isEmpty)
    }

    @Test func gapsManualTasksAndOtherLinks() throws {
        let tasks = [try task(1, 0, 1), try task(2, 4, 4), try task(3, 2, 3, manual: true), try task(4, 2, 2)]
        let links = [after(1, 2), after(1, 3), OPDependency(id: 9, from: 1, to: 4, kind: "blocks")]
        // Task 2 has room until Friday; task 3 is fixed and gets overlapped; "blocks" moves nothing.
        let result = effects(1, 0, 2, tasks, links)
        #expect(result == [OPShift(task: 3, start: monday + 3, due: monday + 4, days: 1, effect: .overlaps)])
        #expect(effects(1, 0, 4, tasks, links).first { $0.task == 2 }?.days == 3)
    }

    @Test func lagParentsAndCycles() throws {
        let lagged = effects(1, 0, 1, [try task(1, 0, 0), try task(2, 2, 2)], [after(1, 2, lag: 1)])
        #expect(lagged.map(\.start) == [monday + 3])
        // Task 3 waits for parent 10, whose child 2 moves.
        let family = [try task(1, 0, 0), try task(10, 1, 1), try task(2, 1, 1, parent: 10), try task(3, 2, 2)]
        let result = effects(1, 1, 1, family, [after(1, 2), after(10, 3)])
        #expect(Set(result.map(\.task)) == [2, 10, 3])
        #expect(result.allSatisfy { $0.days == 1 })
        // A loop in the data ends.
        _ = effects(1, 3, 3, [try task(1, 0, 0), try task(2, 1, 1)], [after(1, 2), after(2, 1)])
    }
}
