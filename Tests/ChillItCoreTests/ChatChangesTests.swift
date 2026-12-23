@testable import ChillItCore
import Foundation
import Testing

@Suite struct ChatChangesTests {
    private func change(_ path: String, from: String? = nil, _ before: String?, _ after: String?) -> AgentFileChange {
        AgentFileChange(id: UUID().uuidString, path: path, movedFrom: from, before: before.map { Data($0.utf8) }, after: after.map { Data($0.utf8) }, diff: "")
    }

    @Test func severalStepsBecomeOneChange() {
        let files = ChatFileChange.files([
            change("a", "1\n", "2\n"), change("b", nil, "x\n"), change("a", "2\n", "3\n4\n"),
            change("c", from: "a", "3\n4\n", "3\n4\n"), change("b", "x\n", nil), change("d", "1\n", "2\n"), change("d", "2\n", "1\n"),
        ])
        #expect(files.map(\.path) == ["c"])
        #expect(files.first?.movedFrom == "a" && files.first?.kind == .moved)
        #expect(files.first?.added == 2 && files.first?.removed == 1)
    }

    @Test func aSessionOfAnEarlierVersionStillOpens() {
        let old = Data(#"{"folder":"/p","openFiles":[],"sidebarVisible":true,"sidebarFraction":0.3,"bottomPanelVisible":false,"bottomPanelFraction":0.7}"#.utf8)
        let session = WorkspaceSession.load(from: old)
        #expect(session?.folder == "/p" && session?.chatMode == false)
    }
}
