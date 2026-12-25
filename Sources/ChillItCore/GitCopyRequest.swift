import Foundation

/// What a pull request from the agent's copy would hold, shown before anything is committed or pushed.
public struct GitCopyProposal: Sendable {
    public let files: [FileDiff]
    /// The branch to merge into: the one the copy was made from when the server has it, or the default one.
    public let target: String?
    /// Commits of the project that are not on the server yet and would come along.
    public let unpushed: Int
    /// The pull request is open and has all of it already.
    public let isPublished: Bool
}

extension GitClient {
    private static let remote = "origin"

    private func hash(_ revision: String) -> String? {
        (try? git(["rev-parse", "--verify", "--quiet", revision + "^{commit}"]))?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Everything the copy changed since it was made.
    public static func changes(of copy: GitCopy) throws -> [FileDiff] {
        let source = GitClient(root: copy.url), start = copy.start ?? copy.base
        try source.stage(since: start)
        return FileDiff.list(try source.git(["diff", "--cached", "--no-color", "--no-ext-diff", "--no-textconv", "-M", "--src-prefix=a/", "--dst-prefix=b/", start]))
    }

    public static func proposal(of copy: GitCopy) throws -> GitCopyProposal {
        let source = GitClient(root: copy.url), start = copy.start ?? copy.base
        guard source.remotes().contains(remote) else { throw GitHubCLI.Failure(errorDescription: L("This project has no repository on GitHub: add a remote and refresh.")) }
        let files = try changes(of: copy)
        guard !files.isEmpty else { throw GitCopyError(L("The copy has nothing new.")) }
        let known = copy.origin.flatMap { source.hash("refs/remotes/\(remote)/\($0)") == nil ? nil : $0 }
        let target = known ?? (try? source.git(["symbolic-ref", "--short", "refs/remotes/\(remote)/HEAD"]))
            .map { String($0.trimmingCharacters(in: .whitespacesAndNewlines).dropFirst(remote.count + 1)) }
        let unpushed = target.flatMap { try? source.git(["rev-list", "--count", "refs/remotes/\(remote)/\($0)..\(start)"]) }
            .flatMap { Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) } ?? 0
        let pushed = source.hash("refs/remotes/\(remote)/\(copy.branch)")
        let isPublished = try copy.request != nil && pushed.map { try source.git(["diff", "--cached", "--name-only", $0]).isEmpty } == true
        return GitCopyProposal(files: files, target: target, unpushed: unpushed, isPublished: isPublished)
    }

    /// Commits the changes in the user's name, pushes the branch and opens the pull request; one that is open gets another
    /// commit. After an error it can be tried again: what is done already is not done twice. Returns the address.
    public static func publish(_ copy: inout GitCopy, title: String, body: String, isDraft: Bool, into target: String?) throws -> String {
        let source = GitClient(root: copy.url), start = copy.start ?? copy.base
        let current = try source.currentBranch()
        guard current == copy.branch else { throw GitCopyError(L("The copy has \(current) checked out instead of \(copy.branch).")) }
        try source.stage(since: start)
        // The agent's own commits and those of changes taken earlier become one, but never what the server has.
        let parent = source.hash("refs/remotes/\(remote)/\(copy.branch)") ?? start
        if source.headCommitHash() != parent { _ = try source.git(["reset", "-q", "--soft", parent]) }
        if try !source.git(["diff", "--cached", "--name-only", "HEAD"]).isEmpty {
            _ = try source.git(["commit", "-q", "-m", copy.task.map { OPTaskBranch.commitMessage(title, task: $0) } ?? title])
        }
        // The same files under a commit that stays: the old one is on no branch any more.
        if let head = source.headCommitHash(), try source.git(["diff", "--name-only", copy.base, head]).isEmpty { copy.base = head }
        if let open = copy.request {
            _ = try source.git(["push", "-q", "-u", remote, "HEAD"])
            return open
        }
        let address = try GitHubCLI(root: copy.url).create(title: title, body: body, isDraft: isDraft, base: target)
        copy.request = address
        return address
    }
}

/// The last run of the tests in a chat, for whoever reviews its changes.
public struct AgentCheck: Codable, Sendable, Equatable {
    public var passed: Int
    public var failed: Int
    /// Only some of the tests were run.
    public var isPartial: Bool
    /// Files were changed after the run.
    public var isOutdated = false

    /// The result of run_tests; nil when no test ran.
    public init?(_ data: JSONValue) {
        guard let passed = data["passed"]?.intValue, let failed = data["failed"]?.intValue else { return nil }
        // A build that broke has no results, only an error.
        guard passed + failed > 0 || data["error"] != nil else { return nil }
        self.passed = passed
        self.failed = max(failed, data["error"] == nil ? 0 : 1)
        isPartial = data["filter"] != nil
    }

    public var isGood: Bool { failed == 0 && !isOutdated }

    public var summary: String {
        if failed > 0 { return L("Tests failed in the last run: \(failed), passed: \(passed)") }
        if isOutdated { return L("Tests passed: \(passed), but files changed after that") }
        return isPartial ? L("Tests passed: \(passed), not all were run") : L("Tests passed: \(passed)")
    }
}

/// A task from OpenProject for the agent, in the language of the interface: the agent answers in it.
public enum TaskAssignment {
    public static func title(_ task: OPTask) -> String { "#\(task.id) " + task.subject }

    /// The text of the task goes with the message as `AIAttachedTask`.
    public static func prompt(for task: OPTask) -> String {
        [L("Do the task #\(task.id) “\(task.subject)”."),
         L("You work in a copy of the project on a branch of its own, so the user's files stay as they are. The copy has only what is in Git: install the dependencies if the tests need them."),
         L("Look at the code first. When the task leaves something open that the code does not answer, ask. Make the change, add tests for it and run the tests. Do not commit and do not push: the user does that after a review."),
         L("End with a summary for the reviewer: what changed and why, how it was checked and what was not. It becomes the text of the pull request.")]
            .joined(separator: "\n\n")
    }

    /// The last answer with a mention that OpenProject links to the task.
    public static func requestBody(_ answer: String, task: Int?) -> String {
        [answer.trimmingCharacters(in: .whitespacesAndNewlines), task.map { "OP#\($0)" } ?? ""].filter { !$0.isEmpty }.joined(separator: "\n\n")
    }
}
