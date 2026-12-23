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

    @Test func staysWithItsLineOfCode() {
        func moved(_ lines: [Int], _ old: String, _ new: String) -> [Int] {
            func split(_ text: String) -> [String] { text.split(separator: ",", omittingEmptySubsequences: false).map(String.init) }
            let items = Dictionary(uniqueKeysWithValues: lines.map { ($0, SourceBreakpoint(line: $0, condition: "c\($0)")) })
            let result = SourceBreakpoint.moved(items, from: split(old), to: split(new))
            #expect(result.allSatisfy { $0.key == $0.value.line })
            return result.keys.sorted()
        }
        #expect(moved([0, 2], "a,b,c", "a,x,y,b,c") == [0, 4])
        // Enter at the start of a line, in its middle and at its end.
        #expect(moved([1], "a,b,c", "a,,b,c") == [2])
        #expect(moved([1], "a,foobar,c", "a,foo,bar,c") == [1])
        #expect(moved([1], "a,b,c", "a,b,,c") == [1])
        // A deleted line takes its breakpoint along; joining two lines keeps one.
        #expect(moved([1, 2], "a,b,c", "a,c") == [1])
        #expect(moved([1, 2], "a,b,c", "a,bc") == [1])
        #expect(moved([1], "a,b,c", "a,x,c") == [1])
        #expect(moved([0, 1, 2], "a,b,c", "") == [0])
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
