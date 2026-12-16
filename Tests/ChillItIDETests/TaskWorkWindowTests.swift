import AlloyApp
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

    @Test(.timeLimit(.minutes(5))) func breakdownIsReviewedBeforeAnythingIsCreated() throws {
        guard let harness = try WindowHarness() else { return }
        let window = harness.window
        defer { window.shutdown() }
        let profile = try OPProfile(issuer: nil, server: "https://projects.example", client: "example")
        window.openOpenProjectTab()
        harness.step()
        let panel = window.openProject
        let task = try OPDraft.sampleToStart()
        panel.showSampleTask(profile, task)
        // The first time the user is asked for access, and the agent starts only then.
        var asked: OPTask?
        panel.onBreakDown = { asked = $0 }
        panel.breakDown(task.original)
        harness.step()
        harness.shot("plan-1-consent")
        let waits = panel.asking && asked == nil
        #expect(waits)
        panel.asking = false

        let story = OPChoice(2, "User story"), chore = OPChoice(1, "Task")
        var plan = OPBreakdown(parent: task.original, items: [
            .init(subject: "Create the employee_time_logs table", details: "A migration with indexes on user and date.\nRuns without locking the old table.", minutes: 240, points: 3, type: story),
            .init(subject: "Move historical entries", details: "A repeatable script, checked on a copy.", minutes: 600, after: [0], points: 5, type: story),
            .init(subject: "Calculate absences in their own service", details: "Without reading time entries.", minutes: 960, after: [0], points: 8, type: story),
            .init(subject: "Switch the reports over", minutes: 300, after: [1, 2], points: 3, type: story),
            .init(subject: "Remove the old columns", minutes: 60, after: [3], type: chore)
        ])
        plan.types = [chore, story]
        plan.pointTypes = [2]
        panel.reviewBreakdown(plan)
        harness.step()
        harness.shot("plan-2-review")
        let view = try #require(panel.breakdownView)
        var created: OPBreakdown?
        view.onCreate = { plan, _ in created = plan }
        view.toggle(1)
        let days = view.dates.count
        #expect(days == 4)
        view.submit()
        let chosen = created?.chosen
        #expect(chosen == [0, 2, 3, 4])
        harness.step()
        view.advance(view.plan, done: 1, of: 8)
        for _ in 0..<30 { harness.step() }
        harness.shot("plan-3-creating")
        view.stopped(OPBreakdownResult(breakdown: view.plan, error: "Connection failed", missingRelations: 0))
        harness.step()
        view.expand(0)
        harness.step()
        harness.shot("plan-4-stopped")
    }

    @Test(.timeLimit(.minutes(5))) func draggingShowsWhatElseMoves() throws {
        guard let harness = try WindowHarness(size: CGSize(width: 1500, height: 900)) else { return }
        let window = harness.window
        defer { window.shutdown() }
        let profile = try OPProfile(issuer: nil, server: "https://projects.example", client: "example")
        window.openOpenProjectTab()
        harness.step()
        let panel = window.openProject
        panel.showSample(profile, view: .gantt)
        let loaded = harness.run(until: { panel.planningStore.timeline[2012] != nil && !panel.planningStore.dependencies.isEmpty })
        #expect(loaded)
        for _ in 0..<60 { harness.step() }
        let chart = try #require(panel.timelineChart)
        for _ in 0..<40 where (chart.barCenter(2011)?.y ?? .infinity) > 400 {   // the list starts above this task
            _ = chart.scroll(by: CGPoint(x: 0, y: 40))
            harness.step()
        }
        let points = chart.previewDragPoints(task: 2011, days: 4)
        let (from, to) = try #require(points)
        let input = harness.context.inputHandler
        input.handleTouchesBegan(at: from, viewportSize: CGSize(width: 1500, height: 900))
        for step in 1...10 {
            input.handleTouchesMoved(at: CGPoint(x: from.x + (to.x - from.x) * CGFloat(step) / 10, y: from.y))
            harness.step()
        }
        let moved = Set(chart.shifts.keys)
        #expect(moved == [2010, 2012, 2013, 2014])   // the chain and the parent around it
        harness.shot("shift-1-drag")
        input.handleTouchesCancelled()
        harness.step()
        let left = chart.shifts.count
        #expect(left == 0)

        // Right click on a bar.
        input.handlePointerDown(PointerEvent(position: from, button: .secondary), viewportSize: CGSize(width: 1500, height: 900))
        harness.step()
        harness.shot("shift-2-menu")
        window.dismissDropdown()

        // The same dates in the editor, before saving.
        var draft = OPDraft(try #require(panel.planningStore.timeline[2011]))
        draft.writable = ["startDate", "dueDate"]
        let due = try #require(OPDay.parse(draft.original.due))
        draft.task.due = OPDay.iso(due + 4)
        panel.showSampleTask(profile, draft)
        harness.step()
        harness.shot("shift-3-review")
    }

    @Test(.timeLimit(.minutes(5))) func todayShowsWhatToSayAtTheStandup() throws {
        guard let harness = try WindowHarness(size: CGSize(width: 1500, height: 900)) else { return }
        let window = harness.window
        defer { window.shutdown() }
        let profile = try OPProfile(issuer: nil, server: "https://projects.example", client: "example")
        window.openOpenProjectTab()
        harness.step()
        let panel = window.openProject
        panel.showSample(profile, view: .table)
        harness.step()
        harness.shot("today-0-table")
        panel.presentStandup()
        harness.step()
        harness.shot("today-1")
        let view = try #require(panel.standupView)
        let text = view.message.text
        let says = text.contains("Today") && text.contains("waits for")
        #expect(says)
        // Nobody listens there: the AI fails, and the plain text stays.
        panel.aiProfile = {
            var ai = AISettings().activeChatProfile
            ai.baseURL = "http://127.0.0.1:9/v1"
            return ai
        }
        view.toggleWriting()
        let began = view.isWriting
        #expect(began)
        let ended = harness.run(until: { !view.isWriting })
        #expect(ended)
        let kept = view.message.text == text
        #expect(kept)
        harness.shot("today-2-no-ai")
        panel.closeStandup()
        let closed = panel.standupView == nil
        #expect(closed)
    }
}
