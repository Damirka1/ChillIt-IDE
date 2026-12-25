import Foundation

/// A pull request on GitHub, as the GitHub CLI gives it.
public struct PullRequest: Sendable, Equatable {
    public enum Checks: Sendable, Equatable { case none, running, passed, failed }
    public let number: Int
    public let title: String
    public let author: String
    public let branch: String
    public let base: String
    public let url: String
    public let isDraft: Bool
    /// `APPROVED`, `CHANGES_REQUESTED`, `REVIEW_REQUIRED` or empty.
    public let review: String
    public let body: String
    public let checks: Checks
    /// Names of checks that failed.
    public let failed: [String]
    public let updated: Date?

    static func list(_ data: Data) throws -> [PullRequest] {
        (try JSONDecoder().decode(JSONValue.self, from: data).arrayValue ?? []).compactMap(PullRequest.init)
    }

    init?(_ value: JSONValue) {
        guard let number = value["number"]?.intValue, let title = value["title"]?.stringValue else { return nil }
        self.number = number
        self.title = title
        author = value["author"]?["login"]?.stringValue ?? ""
        branch = value["headRefName"]?.stringValue ?? ""
        base = value["baseRefName"]?.stringValue ?? ""
        url = value["url"]?.stringValue ?? ""
        isDraft = value["isDraft"]?.boolValue == true
        review = value["reviewDecision"]?.stringValue ?? ""
        body = (value["body"]?.stringValue ?? "").replacingOccurrences(of: "\r\n", with: "\n")
        updated = value["updatedAt"]?.stringValue.flatMap { ISO8601DateFormatter().date(from: $0) }
        // Actions report a status and a conclusion, other services only a state.
        var failed: [String] = [], isRunning = false
        let all = value["statusCheckRollup"]?.arrayValue ?? []
        for check in all {
            let name = check["name"]?.stringValue ?? check["context"]?.stringValue ?? ""
            let state = check["state"]?.stringValue ?? (check["status"]?.stringValue == "COMPLETED" ? check["conclusion"]?.stringValue : "PENDING") ?? ""
            switch state {
            case "SUCCESS", "NEUTRAL", "SKIPPED": break
            case "PENDING", "EXPECTED", "": isRunning = true
            default: failed.append(name)
            }
        }
        self.failed = failed
        checks = all.isEmpty ? .none : !failed.isEmpty ? .failed : isRunning ? .running : .passed
    }
}

/// Pull requests through the `gh` program, which keeps the user signed in: the IDE never sees the token.
public struct GitHubCLI: Sendable {
    /// Another program in tests.
    nonisolated(unsafe) public static var tool = "gh"
    public let root: URL
    public init(root: URL) { self.root = root }

    public struct Failure: LocalizedError { public let errorDescription: String? }

    private static let fields = "number,title,author,headRefName,baseRefName,url,isDraft,reviewDecision,body,updatedAt,statusCheckRollup"

    @discardableResult private func run(_ arguments: [String]) throws -> ProcessRunner.Output {
        let output: ProcessRunner.Output
        do {
            output = try ProcessRunner.run(Self.tool, arguments, in: root, environment: ["GH_PROMPT_DISABLED": "1", "NO_COLOR": "1", "GH_NO_UPDATE_NOTIFIER": "1"])
        } catch ProcessRunner.Failure.toolNotFound {
            throw Failure(errorDescription: L("Pull requests need the GitHub CLI: install gh from cli.github.com, then run “gh auth login” in the terminal."))
        }
        guard output.succeeded else {
            let text = output.stderrText.trimmingCharacters(in: .whitespacesAndNewlines)
            if text.contains("no git remotes") || text.contains("none of the git remotes") {
                throw Failure(errorDescription: L("This project has no repository on GitHub: add a remote and refresh."))
            }
            throw Failure(errorDescription: text.isEmpty ? L("gh exited with code \(output.status)") : text)
        }
        return output
    }

    public func open() throws -> [PullRequest] {
        try PullRequest.list(run(["pr", "list", "--state", "open", "--limit", "50", "--json", Self.fields]).stdout)
    }

    /// The changes of a pull request by file.
    public func diff(_ number: Int) throws -> [(path: String, diff: String)] {
        Self.split(try run(["pr", "diff", String(number), "--color", "never"]).stdoutText)
    }

    static func split(_ diff: String) -> [(path: String, diff: String)] {
        var files: [(path: String, diff: String)] = []
        // By bytes: "\r\n" is one character, and a file with such line ends would swallow the next one.
        for bytes in diff.utf8.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: false) {
            let line = Substring(bytes)
            if line.hasPrefix("diff --git ") {
                let name = line.range(of: " b/", options: .backwards).map { String(line[$0.upperBound...]) } ?? String(line)
                files.append((name.trimmingCharacters(in: CharacterSet(charactersIn: "\"\r")), ""))
            }
            if !files.isEmpty { files[files.count - 1].diff += line + "\n" }
        }
        return files
    }

    public func checkOut(_ number: Int) throws { try run(["pr", "checkout", String(number)]) }

    /// Pushes the current branch and asks to merge it into `base`, or into the default one. Returns the address.
    public func create(title: String, body: String, isDraft: Bool, base: String? = nil) throws -> String {
        let git = GitClient(root: root)
        let branch = try git.git(["rev-parse", "--abbrev-ref", "HEAD"]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard branch != "HEAD" else { throw Failure(errorDescription: L("Check out a branch first.")) }
        _ = try git.git(["push", "-u", "origin", "HEAD"])
        // One argument with its value: Foundation drops an empty one on Windows, and gh would take "--draft" for the text.
        let output = try run(["pr", "create", "--head", branch, "--title=\(title)", "--body=\(body)"]
            + (base.map { ["--base=\($0)"] } ?? []) + (isDraft ? ["--draft"] : []))
        return output.stdoutText.split(whereSeparator: \.isNewline).last.map(String.init) ?? ""
    }

    /// The messages of the commits a new pull request would have.
    public func suggestion() -> (title: String, body: String) {
        let git = GitClient(root: root)
        let base = (try? git.git(["symbolic-ref", "--short", "refs/remotes/origin/HEAD"]))?.trimmingCharacters(in: .whitespacesAndNewlines)
        let range = base.map { "\($0)..HEAD" } ?? "HEAD~1..HEAD"
        let titles = ((try? git.git(["log", "--reverse", "--format=%s", "-n", "50", range])) ?? "").split(separator: "\n").map(String.init)
        return (titles.count == 1 ? titles[0] : titles.last ?? "", titles.count > 1 ? titles.map { "- " + $0 }.joined(separator: "\n") : "")
    }
}
