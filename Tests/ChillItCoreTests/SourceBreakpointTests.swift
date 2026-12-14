@testable import ChillItCore
import Testing

struct SourceBreakpointTests {
    @Test func cleansEmptySettings() {
        let breakpoint = SourceBreakpoint(line: 4, condition: "  ", hitCondition: "", logMessage: nil)
        #expect(breakpoint.condition == nil)
        #expect(breakpoint.hitCondition == nil)
        #expect(!breakpoint.hasSettings)
        #expect(SourceBreakpoint(line: 4, condition: " i == 3 ").condition == "i == 3")
        #expect(SourceBreakpoint(line: 4, logMessage: "x = {x}").hasSettings)
    }

    @Test func sendsOnlyEnabledBreakpointsWithTheirSettings() {
        let items = SourceBreakpoint.dapItems([
            SourceBreakpoint(line: 9, logMessage: "count = {count}"),
            SourceBreakpoint(line: 2, condition: "i == 3", hitCondition: ">= 2"),
            SourceBreakpoint(line: 5, isEnabled: false)
        ])
        #expect(items.count == 2)
        #expect(items[0]["line"]?.intValue == 3)
        #expect(items[0]["condition"]?.stringValue == "i == 3")
        #expect(items[0]["hitCondition"]?.stringValue == ">= 2")
        #expect(items[0]["logMessage"] == nil)
        #expect(items[1]["line"]?.intValue == 10)
        #expect(items[1]["logMessage"]?.stringValue == "count = {count}")
    }
}
