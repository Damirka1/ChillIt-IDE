@testable import ChillItCore
import Foundation
import Testing

struct CommitMessagePromptTests {
    @Test func sendsChangesButNotSecrets() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("message-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let git = GitClient(root: root)
        try git.git(["init", "-q"])
        try git.git(["config", "user.name", "Tester"])
        try git.git(["config", "user.email", "tester@example.com"])
        try git.git(["commit", "-q", "--allow-empty", "-m", "feat: begin"])
        func write(_ name: String, _ text: String) throws { try Data(text.utf8).write(to: root.appendingPathComponent(name)) }
        try write("main.swift", "let answer = 42")
        try write(".env", "TOKEN=abc123")
        try write("big.txt", String(repeating: "long line\n", count: 5_000))
        let text = CommitMessagePrompt.messages(git: git, paths: ["main.swift", ".env", "big.txt"]).map(\.content).joined()
        #expect(text.contains("let answer = 42") && text.contains("- feat: begin") && text.contains("=== .env"))
        #expect(!text.contains("abc123"))
        #expect(text.count < 8_000)
        for path in [".env.local", "a/server.pem", "app/google-credentials.json", "release.keystore"] { #expect(CommitMessagePrompt.holdsSecrets(path)) }
        for path in ["Sources/Environment.swift", "KeyMap.swift", "README.md"] { #expect(!CommitMessagePrompt.holdsSecrets(path)) }
    }

    @Test func cleansTheAnswer() {
        #expect(CommitMessagePrompt.clean("```\nfix: a\n\nWhy\n```\n") == "fix: a\n\nWhy")
        #expect(CommitMessagePrompt.clean("\"fix: a\"") == "fix: a")
        #expect(CommitMessagePrompt.clean("fix: `a`") == "fix: `a`")
    }
}
