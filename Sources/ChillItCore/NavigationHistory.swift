import Foundation

/// A place in an open document: the tab's id and the caret.
public struct NavigationLocation: Equatable, Sendable {
    public var id: String
    public var line: Int
    public var column: Int

    public init(id: String, line: Int, column: Int) {
        self.id = id
        self.line = line
        self.column = column
    }
}

/// Back and forward through the places the caret jumped from (Ctrl+Alt+Left/Right), as in JetBrains IDEs:
/// a jump records where it came from; going back keeps the place left so forward can return to it.
public struct NavigationHistory: Sendable {
    public private(set) var backStack: [NavigationLocation] = []
    public private(set) var forwardStack: [NavigationLocation] = []
    public var limit = 100

    public init() {}

    /// Called before a jump with the place being left. A new jump drops the forward places.
    public mutating func record(_ location: NavigationLocation) {
        if backStack.last != location { backStack.append(location) }
        if backStack.count > limit { backStack.removeFirst(backStack.count - limit) }
        forwardStack.removeAll()
    }

    /// The place to go back to from `current`, skipping places equal to it.
    public mutating func goBack(from current: NavigationLocation?) -> NavigationLocation? {
        while let target = backStack.popLast() {
            guard target != current else { continue }
            if let current { forwardStack.append(current) }
            return target
        }
        return nil
    }

    public mutating func goForward(from current: NavigationLocation?) -> NavigationLocation? {
        while let target = forwardStack.popLast() {
            guard target != current else { continue }
            if let current { backStack.append(current) }
            return target
        }
        return nil
    }
}
