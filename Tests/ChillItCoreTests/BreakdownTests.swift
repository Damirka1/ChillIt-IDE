@testable import ChillItCore
import Foundation
import Testing

struct BreakdownTests {
    private let parent = OPTask(project: OPChoice(1, "Demo"))

    @Test func readsAProposal() throws {
        let plan = try OPBreakdown(parent: parent, proposal: [
            ["subject": " Schema ", "estimate": "4h"], ["subject": "API", "estimate": "1h 30m", "after": [1, 1]], ["subject": "Notes"]
        ])
        #expect(plan.items.map(\.subject) == ["Schema", "API", "Notes"])
        #expect(plan.items.map(\.minutes) == [240, 90, 0])
        #expect(plan.items[1].after == [0])
        #expect(plan.totalMinutes == 330)
        for bad: [JSONValue] in [[], [["subject": " "]], [["subject": "A", "after": [1]]], [["subject": "A"], ["subject": "B", "after": [2]]],
                                 [["subject": "A", "estimate": "soon"]], Array(repeating: ["subject": "A"], count: 21)] {
            #expect(throws: AgentToolError.self) { try OPBreakdown(parent: parent, proposal: bad) }
        }
    }

    @Test func datesFollowTheOrder() {
        let monday = OPDay.parse("2026-12-14")!
        var plan = OPBreakdown(parent: parent, items: [
            .init(subject: "A", minutes: 16 * 60), .init(subject: "B", minutes: 60, after: [0]),
            .init(subject: "C", minutes: 24 * 60, after: [1]), .init(subject: "D", minutes: 30)
        ])
        var dates = plan.schedule(from: monday, calendar: OPWorkCalendar())
        #expect(dates == [0: monday...(monday + 1), 1: (monday + 2)...(monday + 2), 2: (monday + 3)...(monday + 7), 3: monday...monday])
        // Without B, C follows A.
        plan.items[1].included = false
        dates = plan.schedule(from: monday, calendar: OPWorkCalendar())
        #expect(plan.predecessors(of: 2) == [0])
        #expect(dates[1] == nil && dates[2]?.lowerBound == monday + 2)
    }
}
