#if os(macOS)
import AlloyApp
import AlloyUI
@testable import ChillItCore
@testable import ChillItIDE
import Foundation
import Testing

/// Amend and stash from the Commit window; cherry-pick, revert and rebase from the log.
@MainActor @Suite(.serialized, .enabled(if: ProcessRunner.locate("git") != nil))
struct GitRewritingWindowTests {
    private func open() throws -> (WindowProject, GitClient)? {
        var client: GitClient?
        let project = try WindowProject { folder in
            let git = GitClient(root: folder)
            try git.git(["init", "-q", "-b", "main"])
            for (key, value) in ["user.name": "ChillIt Tests", "user.email": "tests@example.invalid", "commit.gpgsign": "false",
                                 "core.autocrlf": "false", "core.hooksPath": ".git/hooks"] { try git.git(["config", key, value]) }
            for name in ["Add the parser", "Fix a typo", "Speed up the parser", "Write the docs"] {
                let file = name.split(separator: " ").last! + "-\(name.count).txt"
                try FileIOGate.write(Data((name + "\n").utf8), to: folder.appendingPathComponent(String(file)))
                try git.commit(message: name, paths: [String(file)])
            }
            client = git
        }
        guard let project, let git = client else { return nil }
        let isKnown = project.run(until: { project.window.gitSnapshot != nil })
        #expect(isKnown)
        return (project, git)
    }

    private func subjects(_ git: GitClient) -> [String] { (try? git.history().commits.map(\.subject)) ?? [] }

    /// The label of a commit's row in the log, or nothing.
    private func row(_ subject: String, _ project: WindowProject) -> String {
        project.all(Widget.self).compactMap(\.accessibilityLabel).first { $0.hasPrefix(subject + ", ") } ?? ""
    }

    @Test(.timeLimit(.minutes(2))) func amendsAndStashes() throws {
        guard let (project, git) = try open() else { return }
        defer { project.close() }
        let window = project.window
        window.showSidebarTool(.commit)
        project.steps()
        let pane = window.commitPane
        // Only the message: no file has changed.
        try project.click("Change the last commit instead of adding one", in: pane)
        let hasMessage = project.run(until: { pane.messageField.text == "Write the docs" })
        #expect(hasMessage)
        pane.messageField.text = "Write the manual"
        project.steps()
        project.harness.shot("git-amend")
        try project.click("Amend Commit", in: pane)
        let isAmended = project.run(until: { subjects(git).first == "Write the manual" && !pane.isAmending })
        #expect(isAmended)
        project.expect(subjects(git).count, 4)

        try project.write("new.txt", "later\n")
        pane.onRefresh()
        let isSeen = project.run(until: { pane.selectedPaths == ["new.txt"] })
        #expect(isSeen)
        project.steps()
        try project.click("Stash", in: pane)
        let isMenu = project.run(until: { project.isShown("Stash 1 selected…") })
        #expect(isMenu)
        try project.click("Stash 1 selected…")
        project.steps()
        window.promptOverlay?.field.text = "for later"
        project.press(.return)
        let isStashed = project.run(until: { project.read("new.txt") == nil && pane.selectedPaths.isEmpty })
        #expect(isStashed)
        project.steps()
        try project.click("Stash", in: pane)
        let isListed = project.run(until: { project.texts().contains { $0.contains("for later") } })
        #expect(isListed)
        project.steps()
        project.harness.shot("git-stash")
        let name = try #require(project.texts().first { $0.contains("for later") })
        try project.click(name)
        project.steps()
        try project.click("Apply and Remove")
        let isBack = project.run(until: { project.read("new.txt") == "later\n" })
        #expect(isBack)
    }

    @Test(.timeLimit(.minutes(2))) func revertsAndRebasesFromTheLog() throws {
        guard let (project, git) = try open() else { return }
        defer { project.close() }
        let window = project.window
        window.showBottomTool(.git)
        let isLoaded = project.run(until: { !row("Fix a typo", project).isEmpty })
        #expect(isLoaded)
        project.steps()
        try project.click(row("Fix a typo", project), button: .secondary)
        project.steps()
        project.harness.shot("git-log-menu")
        try project.click("Revert Commit")
        let isReverted = project.run(until: { subjects(git).first == "Revert \"Fix a typo\"" })
        #expect(isReverted)
        let isIdle = project.run(until: { !row("Revert \"Fix a typo\"", project).isEmpty })
        #expect(isIdle)
        project.steps()

        try project.click(row("Fix a typo", project), button: .secondary)
        project.steps()
        try project.click("Interactive Rebase from Here…")
        let isAsked = project.run(until: { window.rebaseOverlay != nil })
        #expect(isAsked)
        project.steps()
        // Typo and its revert go; the docs join the parser under a new name.
        project.press(.character("d"), characters: "d")
        project.press(.down); project.press(.down)
        project.press(.character("s"), characters: "s")
        project.press(.down)
        project.press(.character("d"), characters: "d")
        project.press(.up); project.press(.up)
        project.press(.character("r"), characters: "r")
        project.steps()
        window.promptOverlay?.field.text = "Make the parser fast"
        project.press(.return)
        project.steps()
        project.harness.shot("git-rebase")
        let actions = window.rebaseOverlay?.steps.map(\.action) ?? []
        #expect(actions == [.drop, .pick, .squash, .drop])
        try project.click("Start Rebase")
        let isDone = project.run(until: { subjects(git) == ["Make the parser fast", "Add the parser"] })
        #expect(isDone)
        project.expect(try git.lastMessage(), "Make the parser fast\n\nWrite the docs")
        project.expect(window.rebaseOverlay == nil)
    }
}
#endif
