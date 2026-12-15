@testable import ChillItCore
import Foundation
import Testing
@testable import ChillItIDE

/// From a task to its branch, its commits and its time, in a real window with a real repository
/// and made-up tasks. Nothing is sent to a server.
@MainActor
@Suite(.serialized)
struct TaskWorkWindowTests {
    private func repository() throws -> GitClient {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("chillit-work-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let git = try GitClient.initializeRepository(at: folder)
        try git.git(["config", "user.name", "Tester"])
        try git.git(["config", "user.email", "tester@example.com"])
        try "one\n".write(to: folder.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        try git.commit(message: "Start", paths: ["a.txt"])
        return git
    }

    @Test(.timeLimit(.minutes(5))) func taskToBranchToCommitToTime() throws {
        guard let harness = try WindowHarness() else { return }   // no Metal device
        let window = harness.window
        defer { window.shutdown() }
        let git = try repository()
        defer { try? FileManager.default.removeItem(at: git.root) }
        window.open(path: git.root.path)
        let opened = harness.run(until: { window.gitSnapshot != nil })
        #expect(opened)

        let profile = try OPProfile(issuer: nil, server: "https://projects.example", client: "example")
        window.openOpenProjectTab()
        harness.step()
        window.openProject.showSampleTask(profile, try OPDraft.sampleToStart())
        harness.shot("work-1-task")

        window.openProject.prepareWork(on: 1842)
        let asked = harness.run(until: { window.promptOverlay != nil })
        #expect(asked)
        let name = window.promptOverlay?.field.text
        #expect(name == "feature/1842-separate-time-tracking-from-absence-records")
        harness.shot("work-2-start")
        window.promptOverlay?.field.onSubmit?(name ?? "")
        let started = harness.run(until: { window.openProject.branchTask == 1842 })
        let attached = window.rightPanel.aiPane.attachedTask?.id
        #expect(started && attached == 1842)
        #expect(try git.currentBranch() == name)

        // The commit gets the number, and the task's activity shows the commit.
        window.commitPane.taskID = 1842   // set only when a server is connected
        try "two\n".write(to: git.root.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        window.commitPane.onCommit("Split the tables", ["a.txt"])
        let committed = harness.run(until: { (try? git.commits(ofTask: 1842).count) == 1 })
        #expect(committed)
        #expect(try git.commits(ofTask: 1842).first?.subject == "Split the tables (#1842)")
        window.openProject.loadCommits(for: 1842)
        let listed = harness.run(until: { window.openProject.shownExtras.activities.contains { $0.details == ["Commit " + ((try? git.commits(ofTask: 1842).first?.hash.prefix(8)) ?? "?")] } })
        #expect(listed)

        // An hour of work, offered for logging.
        let start = Date().addingTimeInterval(-3600)
        var focus = OPFocusTime()
        for minute in stride(from: 0, through: 60, by: 4) {
            focus.touch(server: profile.account, task: 1842, now: start.addingTimeInterval(Double(minute) * 60))
        }
        window.openProject.focus = focus
        let tracked = window.openProject.trackedDays(1842).reduce(0) { $0 + $1.seconds }
        #expect(tracked == 3600)
        window.openProject.render()
        window.showRightTool(.ai)
        harness.shot("work-3-started")
        window.openProject.presentTimeCard(try OPDraft.sampleToStart().original)
        harness.step()
        harness.shot("work-4-time")
        let card = window.openProject.timeCard
        var logged: (String, Int, Int?)?
        card?.onLog = { day, minutes, activity, _ in logged = (day, minutes, activity) }
        card?.hours.text = "soon"
        card?.submit()
        #expect(logged == nil)
        card?.hours.text = "45m"
        card?.submit()
        let minutes = logged?.1, activity = logged?.2
        #expect(minutes == 45 && activity == 3)
    }
}
