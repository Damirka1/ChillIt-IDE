#if os(macOS)
import AlloyApp
import AlloyUI
@testable import ChillItCore
@testable import ChillItIDE
import Foundation
import Testing

/// Git conflicts from the bar above the editor to the finished merge or rebase.
@MainActor @Suite(.serialized, .enabled(if: ProcessRunner.locate("git") != nil))
struct ConflictWindowTests {
    /// Git joins conflicts with three lines or fewer between them, so these two are further apart.
    private nonisolated static func text(_ second: String, _ eighth: String) -> String {
        "one\n\(second)\nthree\nfour\nfive\nsix\nseven\n\(eighth)\nnine\n"
    }

    /// `main` and `side` changed the second and the eighth line of a.txt; `start` runs what stops at them.
    private func conflict(_ start: [String], on branch: String) throws -> (project: WindowProject, git: GitClient)? {
        var client: GitClient?
        let project = try WindowProject { folder in
            let git = GitClient(root: folder)
            try git.git(["init", "-q", "-b", "main"])
            for (key, value) in ["user.name": "ChillIt Tests", "user.email": "tests@example.invalid", "commit.gpgsign": "false",
                                 "core.autocrlf": "false", "merge.conflictStyle": "merge", "rerere.enabled": "false",
                                 "core.hooksPath": ".git/hooks"] { try git.git(["config", key, value]) }
            func commit(_ text: String, _ message: String) throws {
                try FileIOGate.write(Data(text.utf8), to: folder.appendingPathComponent("a.txt"))
                try git.commit(message: message, paths: ["a.txt"])
            }
            try commit(Self.text("two", "eight"), "base")
            try git.createBranch("side")
            try commit(Self.text("two side", "eight side"), "side")
            try git.checkout("main")
            try commit(Self.text("two main", "eight main"), "main")
            try git.checkout(branch)
            #expect(throws: GitError.self) { try git.git(start) }
            client = git
        }
        guard let project, let client else { return nil }
        let isKnown = project.run(until: { project.window.gitSnapshot?.operation != nil })
        #expect(isKnown, "The window did not notice the conflict")
        return (project, client)
    }

    private func bar(_ project: WindowProject) throws -> ConflictBar { try #require(project.all(ConflictBar.self).first) }

    /// Waits for Git and for the window to read its new state.
    private func waits(_ project: WindowProject, until done: () -> Bool) -> Bool { project.run(until: done, limit: 15) }

    @Test(.timeLimit(.minutes(5))) func mergesWithTheBarAndContinues() throws {
        guard let (project, git) = try conflict(["merge", "side"], on: "main") else { return }
        defer { project.close() }
        project.window.showSidebarTool(.commit)
        project.steps()
        // A click on the conflicted file opens it at the first conflict.
        try project.click("a.txt", in: project.window.commitPane)
        let bar = try bar(project)
        let isOpen = waits(project) { bar.isOpen && bar.blocks.count == 2 }
        #expect(isOpen)
        project.steps()
        project.harness.shot("conflict-merge")
        let editor = try project.editor()
        project.expect(editor.cursorLine, 1)
        project.expect(project.texts(in: bar).contains("Conflict 1 of 2  ·  mine: HEAD  ·  theirs: side"))
        project.expect(!project.isShown("Mark as Resolved", in: bar))
        let card = project.window.commitPane.operationCard
        project.expect(project.texts(in: card).contains("Merge in progress"))
        project.expect(project.texts(in: card).contains("1 file with conflicts"))
        project.expect(!project.isShown("Skip Commit", in: card))

        // The arrows go round.
        try project.click("Next conflict", in: bar)
        project.expect(project.texts(in: bar).contains { $0.hasPrefix("Conflict 2 of 2") })
        try project.click("Next conflict", in: bar)
        project.expect(project.texts(in: bar).contains { $0.hasPrefix("Conflict 1 of 2") })
        try project.click("Previous conflict", in: bar)
        project.expect(project.texts(in: bar).contains { $0.hasPrefix("Conflict 2 of 2") })
        try project.click("Previous conflict", in: bar)

        try project.click("Take Mine", in: bar)
        project.expect(bar.blocks.count == 1)
        project.expect(editor.lines[1], "two main")
        try project.click("Take Both", in: bar)
        project.expect(bar.blocks.isEmpty)
        project.expect(editor.text, Self.text("two main", "eight main\neight side"))
        project.expect(project.texts(in: bar).contains("No conflicts left in this file"))
        project.expect(!project.isShown("Take Mine", in: bar))

        // Undo brings the conflict back, and the bar with it.
        editor.undo()
        project.steps(3)
        project.expect(bar.blocks.count == 1)
        try project.click("Take Theirs", in: bar)
        let result = Self.text("two main", "eight side")
        project.expect(editor.text, result)
        project.expect(project.read("a.txt")?.contains("<<<<<<<") == true)

        // The edits are written before Git takes the file.
        try project.click("Mark as Resolved", in: bar)
        let isResolved = waits(project) { !bar.isOpen }
        #expect(isResolved)
        project.expect(project.read("a.txt"), result)
        #expect(try git.conflicts().isEmpty)
        let isCounted = waits(project) { project.texts(in: card).contains("No conflicts left") }
        #expect(isCounted)
        project.harness.shot("conflict-resolved")
        try project.click("Continue", in: card)
        let isDone = waits(project) { project.window.gitSnapshot?.operation == nil }
        #expect(isDone)
        #expect(git.operation() == nil)
        #expect(try git.git(["show", "HEAD:a.txt"]) == result)
        #expect(try git.git(["rev-list", "--parents", "-n", "1", "HEAD"]).split(separator: " ").count == 3)
        project.expect(!project.isShown("Continue", in: project.window.commitPane))
    }

    /// Git's "ours" is the other branch in a rebase; the user's own version must still be "mine".
    @Test(.timeLimit(.minutes(5))) func mineIsTheUsersOwnVersionInARebase() throws {
        guard let (project, git) = try conflict(["rebase", "main"], on: "side") else { return }
        defer { project.close() }
        project.window.showSidebarTool(.commit)
        try project.show("a.txt")
        let bar = try bar(project), card = project.window.commitPane.operationCard
        let isOpen = waits(project) { bar.isOpen && bar.blocks.count == 2 }
        #expect(isOpen)
        project.expect(project.texts(in: card).contains("Rebase: commit 1 of 1"))
        project.expect(project.texts(in: bar).contains { $0.hasSuffix("theirs: HEAD") })
        let editor = try project.editor()
        try project.click("Take Mine", in: bar)
        project.expect(editor.lines[1], "two side")
        try project.click("Take Theirs", in: bar)
        let result = Self.text("two side", "eight main")
        project.expect(editor.text, result)
        // Continue alone is enough: it saves the file and accepts it.
        try project.click("Continue", in: card)
        let isDone = waits(project) { project.window.gitSnapshot?.operation == nil }
        #expect(isDone)
        project.expect(project.read("a.txt"), result)
        #expect(try git.currentBranch() == "side")
        #expect(try git.git(["show", "HEAD:a.txt"]) == result)
        project.expect(!bar.isOpen)
    }

    @Test(.timeLimit(.minutes(5))) func doesNotContinueWithConflictsLeft() throws {
        guard let (project, git) = try conflict(["merge", "side"], on: "main") else { return }
        defer { project.close() }
        project.window.showSidebarTool(.commit)
        try project.show("a.txt")
        let bar = try bar(project)
        let isOpen = waits(project) { bar.blocks.count == 2 }
        #expect(isOpen)
        try project.click("Take Mine", in: bar)
        try project.click("Continue", in: project.window.commitPane.operationCard)
        let isRefused = waits(project) { project.texts().contains("Cannot continue") }
        #expect(isRefused)
        #expect(git.operation()?.kind == .merge)
        #expect(try git.conflicts().map(\.path) == ["a.txt"])
        project.expect(bar.isOpen && bar.blocks.count == 1)
    }

    /// Right click on the file: one version of the whole file, also for files without markers.
    @Test(.timeLimit(.minutes(5))) func takesAWholeVersionFromTheMenu() throws {
        guard let (project, git) = try conflict(["merge", "side"], on: "main") else { return }
        defer { project.close() }
        project.window.showSidebarTool(.commit)
        let editor = try project.show("a.txt")
        try project.click("a.txt", in: project.window.commitPane, button: .secondary)
        try project.click("Take Their Version")
        let theirs = Self.text("two side", "eight side")
        let isTaken = waits(project) { editor.text == theirs }
        #expect(isTaken, "The open editor still shows the old text")
        project.expect(project.read("a.txt"), theirs)
        #expect(try git.conflicts().isEmpty)
        let bar = try bar(project)
        let isClosed = waits(project) { !bar.isOpen }
        #expect(isClosed)
    }

    @Test(.timeLimit(.minutes(5))) func abortAsksFirstAndRestoresTheFile() throws {
        guard let (project, git) = try conflict(["rebase", "main"], on: "side") else { return }
        defer { project.close() }
        project.window.showSidebarTool(.commit)
        let editor = try project.show("a.txt")
        let bar = try bar(project), card = project.window.commitPane.operationCard
        let isOpen = waits(project) { bar.blocks.count == 2 }
        #expect(isOpen)
        try project.click("Abort…", in: card)
        #expect(git.operation() != nil)
        try project.click("Cancel")
        project.steps()
        #expect(git.operation() != nil)

        try project.click("Abort…", in: card)
        try project.click("Abort")
        let isDone = waits(project) { project.window.gitSnapshot?.operation == nil && !bar.isOpen }
        #expect(isDone)
        #expect(git.operation() == nil)
        let mine = Self.text("two side", "eight side")
        project.expect(project.read("a.txt"), mine)
        let isReloaded = waits(project) { editor.text == mine }
        #expect(isReloaded)
    }
}
#endif
