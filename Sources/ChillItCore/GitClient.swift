import Foundation

/// The state of one changed path in `git status`.
public struct GitFileStatus: Sendable, Equatable {
    public enum Kind: Sendable, Equatable {
        case modified, added, deleted, renamed, untracked, conflicted
    }

    /// Path relative to the repository root, `/` separated.
    public let path: String
    public let kind: Kind
    /// True when the change is already in the index.
    public let isStaged: Bool

    public init(path: String, kind: Kind, isStaged: Bool) {
        self.path = path
        self.kind = kind
        self.isStaged = isStaged
    }
}

public struct GitError: LocalizedError, Equatable {
    public let message: String
    public init(message: String) { self.message = message }
    public var errorDescription: String? { message }
}

/// Git operations through the `git` command line, rooted at a repository.
/// All calls block; run them off the main thread.
public struct GitClient: Sendable {
    public let root: URL

    public init(root: URL) {
        self.root = root
    }

    /// The repository containing `url`, or nil when it is not inside one.
    public static func repository(containing url: URL) -> GitClient? {
        guard let output = try? ProcessRunner.run("git", ["rev-parse", "--show-toplevel"], in: url),
              output.succeeded else { return nil }
        let path = output.stdoutText.trimmingCharacters(in: .whitespacesAndNewlines)
        return path.isEmpty ? nil : GitClient(root: URL(fileURLWithPath: path))
    }

    @discardableResult
    func git(_ arguments: [String]) throws -> String {
        let output = try ProcessRunner.run("git", ["-c", "core.quotepath=off"] + arguments, in: root)
        guard output.succeeded else {
            let message = output.stderrText.trimmingCharacters(in: .whitespacesAndNewlines)
            throw GitError(message: message.isEmpty ? "git \(arguments.first ?? "") failed" : message)
        }
        return output.stdoutText
    }

    public func status() throws -> [GitFileStatus] {
        Self.parseStatus(try git(["status", "--porcelain=v1", "-z", "--untracked-files=all"]))
    }

    /// Parses `git status --porcelain=v1 -z`.
    public static func parseStatus(_ raw: String) -> [GitFileStatus] {
        var result: [GitFileStatus] = []
        var fields = raw.split(separator: "\0", omittingEmptySubsequences: true).makeIterator()
        while let field = fields.next() {
            guard field.count > 3 else { continue }
            let x = field[field.startIndex]
            let y = field[field.index(after: field.startIndex)]
            let path = String(field.dropFirst(3))
            // Renames and copies are followed by the original path.
            if x == "R" || x == "C" { _ = fields.next() }
            let kind: GitFileStatus.Kind
            switch (x, y) {
            case ("?", "?"): kind = .untracked
            case ("U", _), (_, "U"), ("A", "A"), ("D", "D"): kind = .conflicted
            case ("R", _), (_, "R"): kind = .renamed
            case ("A", _): kind = .added
            case ("D", _), (_, "D"): kind = .deleted
            default: kind = .modified
            }
            let staged = x != " " && x != "?" && kind != .conflicted
            result.append(GitFileStatus(path: path, kind: kind, isStaged: staged))
        }
        return result.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }

    public func currentBranch() throws -> String {
        let name = try git(["rev-parse", "--abbrev-ref", "HEAD"]).trimmingCharacters(in: .whitespacesAndNewlines)
        if name == "HEAD" {
            return try git(["rev-parse", "--short", "HEAD"]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return name
    }

    public func localBranches() throws -> [String] {
        try git(["branch", "--format=%(refname:short)"])
            .split(whereSeparator: \.isNewline).map(String.init).filter { !$0.isEmpty }
    }

    public func checkout(_ branch: String) throws {
        try git(["checkout", branch])
    }

    public func createBranch(_ name: String, checkout: Bool = true) throws {
        try git(checkout ? ["checkout", "-b", name] : ["branch", name])
    }

    /// Unified diff of `path` against HEAD; untracked files show as fully added.
    public func diff(_ path: String) throws -> String {
        let statusLine = try git(["status", "--porcelain=v1", "--", path])
        if statusLine.hasPrefix("??") {
            let text = (try? String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)) ?? ""
            let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
            let body = lines.map { "+" + $0 }.joined(separator: "\n")
            return "new file: \(path)\n@@ -0,0 +1,\(lines.count) @@\n" + body
        }
        let hasHead = (try? git(["rev-parse", "--verify", "HEAD"])) != nil
        return try git(hasHead ? ["diff", "HEAD", "--", path] : ["diff", "--cached", "--", path])
    }

    /// Commits exactly `paths` (new files are added first) with `message`.
    public func commit(message: String, paths: [String]) throws {
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw GitError(message: "Enter a commit message.") }
        guard !paths.isEmpty else { throw GitError(message: "Select files to commit.") }
        try git(["add", "-A", "--"] + paths)
        try git(["commit", "-m", trimmed, "--only", "--"] + paths)
    }
}

/// Everything the UI shows about a repository, read in one background pass.
public struct GitSnapshot: Sendable {
    public let root: URL
    public let branch: String
    public let branches: [String]
    public let changes: [GitFileStatus]
}

extension GitClient {
    public func snapshot() throws -> GitSnapshot {
        GitSnapshot(root: root, branch: try currentBranch(), branches: (try? localBranches()) ?? [],
                    changes: try status())
    }
}
