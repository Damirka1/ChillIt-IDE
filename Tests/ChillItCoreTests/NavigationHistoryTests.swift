import ChillItCore
import Testing

struct NavigationHistoryTests {
    private func at(_ id: String, _ line: Int) -> NavigationLocation { NavigationLocation(id: id, line: line, column: 0) }

    @Test
    func goesBackAndForwardThroughJumps() {
        var history = NavigationHistory()
        history.record(at("a", 1))   // a:1 -> b:5
        history.record(at("b", 5))   // b:5 -> c:9
        #expect(history.goBack(from: at("c", 9)) == at("b", 5))
        #expect(history.goBack(from: at("b", 5)) == at("a", 1))
        #expect(history.goBack(from: at("a", 1)) == nil)
        #expect(history.goForward(from: at("a", 1)) == at("b", 5))
        #expect(history.goForward(from: at("b", 5)) == at("c", 9))
        #expect(history.goForward(from: at("c", 9)) == nil)
    }

    @Test
    func aNewJumpDropsTheForwardPlaces() {
        var history = NavigationHistory()
        history.record(at("a", 1))
        _ = history.goBack(from: at("b", 2))
        #expect(!history.forwardStack.isEmpty)
        history.record(at("a", 1))
        #expect(history.forwardStack.isEmpty)
        // The same place twice in a row is kept once.
        #expect(history.backStack == [at("a", 1)])
    }

    @Test
    func skipsThePlaceItIsAlreadyAt() {
        var history = NavigationHistory()
        history.record(at("a", 1))
        history.record(at("b", 2))
        #expect(history.goBack(from: at("b", 2)) == at("a", 1))
    }

    @Test
    func keepsAtMostTheLimit() {
        var history = NavigationHistory()
        history.limit = 3
        for line in 0..<5 { history.record(at("a", line)) }
        #expect(history.backStack.map(\.line) == [2, 3, 4])
    }
}
