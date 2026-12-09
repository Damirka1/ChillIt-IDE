import ChillItCore
import Foundation
import Testing

struct WorkspaceSessionTests {
    @Test
    func roundTripsThroughJSON() {
        let session = WorkspaceSession(
            folder: "D:/Swift/App",
            openFiles: [.init(path: "D:/Swift/App/a.swift", line: 12, column: 4), .init(path: "D:/Swift/App/b.swift")],
            activeFile: "D:/Swift/App/a.swift",
            sidebarVisible: false, sidebarFraction: 0.3, bottomPanelVisible: true, bottomPanelFraction: 0.65)
        #expect(WorkspaceSession.load(from: session.encoded()) == session)
        #expect(WorkspaceSession.load(from: nil) == nil)
        #expect(WorkspaceSession.load(from: Data("{".utf8)) == nil)
    }

    @Test
    func normalizesBrokenValues() {
        let session = WorkspaceSession(
            openFiles: [.init(path: "C:/a.swift", line: -3), .init(path: "c:/A.swift"), .init(path: "C:/b.swift")],
            activeFile: "C:/missing.swift", sidebarFraction: 5, bottomPanelFraction: -1)
        #expect(session.openFiles.map(\.path) == ["C:/a.swift", "C:/b.swift"])
        #expect(session.openFiles[0].line == 0)
        #expect(session.activeFile == "C:/b.swift")
        #expect(session.sidebarFraction == 0.24)
        #expect(session.bottomPanelFraction == 0.72)
    }

    @Test
    func dropsFilesThatNoLongerExist() {
        let session = WorkspaceSession(folder: "C:/gone", openFiles: [.init(path: "C:/keep.swift"), .init(path: "C:/gone.swift")],
                                       activeFile: "C:/gone.swift")
        let existing = session.existingOnly { $0 == "C:/keep.swift" }
        #expect(existing.folder == nil)
        #expect(existing.openFiles.map(\.path) == ["C:/keep.swift"])
        #expect(existing.activeFile == "C:/keep.swift")
    }

    @Test
    func capsOpenFiles() {
        let files = (0..<40).map { WorkspaceSession.OpenFile(path: "C:/f\($0).swift") }
        let session = WorkspaceSession(openFiles: files)
        #expect(session.openFiles.count == WorkspaceSession.maxOpenFiles)
        #expect(session.openFiles.last?.path == "C:/f39.swift")
    }
}
