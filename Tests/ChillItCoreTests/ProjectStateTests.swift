@testable import ChillItCore
import Foundation
import Testing

struct ProjectStateTests {
    @Test
    func keepsOneStatePerProjectMostRecentFirst() {
        var store = ProjectStateStore()
        store.set(ProjectState(runConfiguration: "api"), for: "D:/Work/Api")
        store.set(ProjectState(runConfiguration: "web"), for: "D:/Work/Web")
        // Same folder, other spelling: replaces and moves to the front.
        store.set(ProjectState(runConfiguration: "api https"), for: "d:\\work\\api\\")
        #expect(store.folders.count == 2)
        #expect(store.state(for: "D:/Work/Api")?.runConfiguration == "api https")
        #expect(store.folders.first == "d:\\work\\api\\")

        let decoded = ProjectStateStore.load(from: store.encoded())
        #expect(decoded == store)
        #expect(ProjectStateStore.load(from: Data("garbage".utf8)).folders.isEmpty)
    }

    @Test
    func dropsTheOldestProjects() {
        var store = ProjectStateStore()
        for i in 0..<(ProjectStateStore.maxProjects + 5) { store.set(ProjectState(), for: "D:/P\(i)") }
        #expect(store.folders.count == ProjectStateStore.maxProjects)
        #expect(store.state(for: "D:/P0") == nil)
        #expect(store.state(for: "D:/P\(ProjectStateStore.maxProjects + 4)") != nil)
    }

    @Test
    func forgetsFilesThatAreGone() {
        let state = ProjectState(openFiles: [.init(path: "/a"), .init(path: "/b")], activeFile: "/b",
                                 expandedFolders: ["/src", "/gone"],
                                 breakpoints: ["/a": [SourceBreakpoint(line: 3, condition: "i == 2", isEnabled: false)], "/gone": []], chat: UUID())
        let existing = state.existingOnly { $0 != "/b" && $0 != "/gone" }
        #expect(existing.openFiles.map(\.path) == ["/a"])
        #expect(existing.activeFile == "/a")
        #expect(existing.expandedFolders == ["/src"])
        #expect(Array(existing.breakpoints.keys) == ["/a"])
        #expect(existing.chat == state.chat)
        var store = ProjectStateStore()
        store.set(existing, for: "/p")
        #expect(ProjectStateStore.load(from: store.encoded()).state(for: "/p") == existing)
    }
}
