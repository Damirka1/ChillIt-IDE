#if os(macOS)
import AlloyApp
import AlloyUI
@testable import ChillItCore
@testable import ChillItIDE
import Foundation
import Testing

/// Pull requests with a script in place of `gh`: nothing goes to GitHub.
@MainActor @Suite(.serialized) struct PullRequestsWindowTests {
    private static let list = #"""
    [{"number":12,"title":"Take a discount","author":{"login":"anna"},"headRefName":"discount","baseRefName":"main","url":"https://github.com/o/r/pull/12","isDraft":false,"reviewDecision":"APPROVED","body":"Adds a discount.\r\n\r\n- tests","updatedAt":"2026-12-20T10:00:00Z","statusCheckRollup":[{"name":"build","status":"COMPLETED","conclusion":"SUCCESS"}]},
     {"number":9,"title":"New receipt","author":{"login":"ivan"},"headRefName":"receipt","baseRefName":"main","url":"https://github.com/o/r/pull/9","isDraft":true,"reviewDecision":"","body":"","updatedAt":"2026-12-19T10:00:00Z","statusCheckRollup":[{"name":"lint","status":"COMPLETED","conclusion":"FAILURE"},{"context":"ci","state":"PENDING"}]}]
    """#

    @Test func readsTheState() throws {
        let all = try PullRequest.list(Data(Self.list.utf8))
        #expect(all.map(\.checks) == [.passed, .failed] && all[1].failed == ["lint"] && all[0].body == "Adds a discount.\n\n- tests")
        let files = GitHubCLI.split("diff --git a/x b/x\n+1\ndiff --git a/имя b.txt b/имя b.txt\n-2\n")
        #expect(files.map(\.path) == ["x", "имя b.txt"] && files[0].diff == "diff --git a/x b/x\n+1\n")
        #expect(GitHubCLI.split("diff --git a/x b/x\n+1\r\ndiff --git a/y b/y\n-2\r\n").map(\.path) == ["x", "y"], "files with Windows line ends stay apart")
    }

    @Test(.timeLimit(.minutes(2))) func showsAndOpensThem() throws {
        guard let project = try WindowProject({ folder in
            try Data("let price = 10\n".utf8).write(to: folder.appendingPathComponent("a.swift"))
            for command in [["init", "-q", "-b", "discount"], ["config", "user.name", "T"], ["config", "user.email", "t@t"], ["config", "commit.gpgsign", "false"],
                            ["add", "-A"], ["commit", "-qm", "First line"]] {
                _ = try ProcessRunner.run("git", command, in: folder)
            }
        }) else { return }
        let tools = FileManager.default.temporaryDirectory.appendingPathComponent("gh-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: tools, withIntermediateDirectories: true)
        defer { project.close(); GitHubCLI.tool = "gh"; try? FileManager.default.removeItem(at: tools) }
        try FileIOGate.write(Data(Self.list.utf8), to: tools.appendingPathComponent("list.json"))
        let script = tools.appendingPathComponent("gh")
        try FileIOGate.write(Data("""
        #!/bin/sh
        echo "$@" >> "\(tools.path)/log"
        case "$2" in
        list) cat "\(tools.path)/list.json";;
        diff) printf 'diff --git a/a.swift b/a.swift\\n--- a/a.swift\\n+++ b/a.swift\\n@@ -1 +1,2 @@\\n let price = 10\\n+let discount = 2\\n';;
        checkout) git checkout -q -b receipt;;
        esac
        """.utf8), to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        GitHubCLI.tool = script.path

        let window = project.window, pane = window.pullsPane
        let hasGit = project.run(until: { project.isShown("Branch menu") || !project.texts().filter { $0 == "discount" }.isEmpty })
        #expect(hasGit)
        window.showBottomTool(.pulls)
        let isListed = project.run(until: { pane.requests.count == 2 })
        #expect(isListed)
        pane.tree.expandedIDs.insert(12)
        pane.tree.onExpansionChange?(12, true)
        let hasFiles = project.run(until: { pane.files[12] != nil })
        #expect(hasFiles)
        if let file = pane.tree.nodes.first?.children.first?.id { pane.tree.onActivate?(file) }
        project.steps()
        project.harness.shot("pulls")
        let isDiffShown = project.texts().contains { $0.contains("#12: a.swift") }
        #expect(isDiffShown)

        pane.tree.onSelect?(9)
        project.steps()
        try project.click("Check Out", in: pane)
        let isOut = project.run(until: { (try? GitClient(root: project.folder).git(["rev-parse", "--abbrev-ref", "HEAD"])) == "receipt\n" })
        #expect(isOut)
        let log = String(decoding: try FileIOGate.read(tools.appendingPathComponent("log")), as: UTF8.self)
        #expect(log.contains("pr checkout 9") && log.contains("pr diff 12"))
    }
}
#endif
