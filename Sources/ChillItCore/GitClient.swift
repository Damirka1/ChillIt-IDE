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
    /// The path before a rename or copy.
    public let originalPath: String?

    public init(path: String, kind: Kind, isStaged: Bool, originalPath: String? = nil) {
        self.path = path
        self.kind = kind
        self.isStaged = isStaged
        self.originalPath = originalPath
    }
}

public struct GitError: LocalizedError, Equatable {
    public let message: String
    public init(message: String) { self.message = message }
    public var errorDescription: String? { message }
}

public struct GitCommit: Sendable, Equatable {
    public let hash: String
    public let parents: [String]
    public let author: String
    public let date: Date
    public let refs: [String]
    public let subject: String
    public let message: String
}

public struct GitHistoryPage: Sendable, Equatable {
    public let commits: [GitCommit]
    public let hasMore: Bool
}

public struct GitCommitFile: Sendable, Equatable {
    /// Git's name-status code, including the similarity score for a rename.
    public let status: String
    public let path: String
    public let oldPath: String?
}

public struct GitAheadBehind: Sendable, Equatable {
    public let ahead: Int
    public let behind: Int
    public let upstream: String?

    public init(ahead: Int = 0, behind: Int = 0, upstream: String? = nil) {
        self.ahead = ahead
        self.behind = behind
        self.upstream = upstream
    }
}

public enum GitPullStrategy: Sendable, Equatable {
    case fastForwardOnly
    case merge
    case rebase
}

public enum GitPullOutcome: Sendable, Equatable {
    case updated
    case diverged(String)
    /// The merge or rebase stopped at conflicts.
    case conflicts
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

    /// Initializes a new Git repository in `directory` with `defaultBranch` (defaults to `master`).
    @discardableResult
    public static func initializeRepository(at directory: URL, defaultBranch: String = "master") throws -> GitClient {
        let trimmed = defaultBranch.trimmingCharacters(in: .whitespacesAndNewlines)
        let branch = trimmed.isEmpty ? "master" : trimmed
        let withBranch = try ProcessRunner.run("git", ["init", "-b", branch], in: directory)
        if !withBranch.succeeded {
            let fallback = try ProcessRunner.run("git", ["init"], in: directory)
            guard fallback.succeeded else {
                let message = fallback.stderrText.trimmingCharacters(in: .whitespacesAndNewlines)
                throw GitError(message: message.isEmpty ? L("git init failed") : message)
            }
            _ = try? ProcessRunner.run("git", ["symbolic-ref", "HEAD", "refs/heads/\(branch)"], in: directory)
        }
        return GitClient(root: directory)
    }

    @discardableResult
    func git(_ arguments: [String], environment: [String: String] = [:]) throws -> String {
        try output(of: arguments, environment: environment).stdoutText
    }

    /// Paths are names, never patterns: rolling back `[id].tsx` must not touch `i.tsx`.
    private static let baseArguments = ["-c", "core.quotepath=off", "--literal-pathspecs"]

    private func output(of arguments: [String], environment: [String: String] = [:]) throws -> ProcessRunner.Output {
        var output = try ProcessRunner.run("git", Self.baseArguments + arguments, in: root, environment: environment)
        // Git before 2.38 (Ubuntu 22.04 has 2.34) does not know --clear-decorations; without it
        // log.excludeDecoration may hide some refs, which is all it changes.
        if !output.succeeded, arguments.contains("--clear-decorations"),
           output.stderrText.contains("--clear-decorations") {
            output = try ProcessRunner.run("git", Self.baseArguments + arguments.filter { $0 != "--clear-decorations" }, in: root)
        }
        guard output.succeeded else {
            let message = output.stderrText.trimmingCharacters(in: .whitespacesAndNewlines)
            throw GitError(message: message.isEmpty ? L("git \(arguments.first ?? "") failed") : message)
        }
        return output
    }

    public func status() throws -> [GitFileStatus] {
        // Looking must not take the index lock from a git command the user runs meanwhile.
        Self.parseStatus(try git(["--no-optional-locks", "status", "--porcelain=v1", "-z", "--untracked-files=all"]))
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
            let original = (x == "R" || x == "C") ? fields.next().map(String.init) : nil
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
            result.append(GitFileStatus(path: path, kind: kind, isStaged: staged, originalPath: original))
        }
        return result.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }

    public func currentBranch() throws -> String {
        // Works before the first commit too, when HEAD names a branch that does not exist yet.
        if let name = try? git(["symbolic-ref", "--quiet", "--short", "HEAD"]).trimmingCharacters(in: .whitespacesAndNewlines),
           !name.isEmpty {
            return name
        }
        return try git(["rev-parse", "--short", "HEAD"]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public func localBranches() throws -> [String] {
        try git(["branch", "--format=%(refname:short)"])
            .split(whereSeparator: \.isNewline).map(String.init).filter { !$0.isEmpty }
    }

    /// Full ref names keep branch filters unambiguous when a tag has the same name.
    public func historyBranches() throws -> [String] {
        try git(["for-each-ref", "--format=%(refname)%00%(symref)", "refs/heads", "refs/remotes"])
            .split(whereSeparator: \.isNewline).compactMap { line in
                // Skip aliases such as refs/remotes/origin/HEAD.
                line.hasSuffix("\0") ? String(line.dropLast()) : nil
            }
    }

    /// Reads commits reachable from a full branch ref, or all refs and HEAD.
    /// The search matches a literal substring of the commit message, including its body.
    /// With `path`, only commits that touched that file or folder.
    /// `since` and `author` (a literal part of "Name <email>") narrow it down; stashes are left out then.
    public func history(branch: String? = nil, search: String = "", path: String? = nil, offset: Int = 0,
                        limit: Int = 100, since: Date? = nil, author: String? = nil) throws -> GitHistoryPage {
        guard offset >= 0, limit > 0, limit < Int.max else {
            throw GitError(message: "Invalid Git history page.")
        }
        var args = ["log", "--topo-order", "--no-patch", "--no-color", "--no-notes", "--no-show-signature",
                    "--clear-decorations", "--decorate=short", "--encoding=UTF-8", "-z",
                    "--format=%H%x00%P%x00%an%x00%at%x00%D%x00%s%x00%B", "--skip=\(offset)", "--max-count=\(limit + 1)"]
        if !search.isEmpty {
            args += ["--fixed-strings", "--regexp-ignore-case", "--grep=\(search)"]
        }
        if let since { args.append("--since=@\(Int(since.timeIntervalSince1970))") }
        if let author {
            if search.isEmpty { args.append("--fixed-strings") }
            args += ["--author=\(author)", "--exclude=refs/stash"]
        }
        if let branch {
            guard branch.hasPrefix("refs/heads/") || branch.hasPrefix("refs/remotes/") else {
                throw GitError(message: "Expected a full Git branch ref.")
            }
            let hash = try git(["show-ref", "--verify", "--hash", "--", branch])
                .trimmingCharacters(in: .newlines)
            args.append(hash)
        } else {
            args.append("--all")
        }
        let raw = try git(args + ["--"] + (path.map { [$0] } ?? []))
        guard !raw.isEmpty else { return GitHistoryPage(commits: [], hasMore: false) }
        let fields = raw.dropLast().split(separator: "\0", omittingEmptySubsequences: false)
        guard raw.hasSuffix("\0"), fields.count.isMultiple(of: 7) else {
            throw GitError(message: "Unexpected Git history output.")
        }
        let commits = try stride(from: 0, to: fields.count, by: 7).map { i in
            guard let timestamp = TimeInterval(fields[i + 3]) else {
                throw GitError(message: "Invalid Git commit date.")
            }
            return GitCommit(hash: String(fields[i]), parents: fields[i + 1].split(separator: " ").map(String.init),
                             author: String(fields[i + 2]),
                             date: Date(timeIntervalSince1970: timestamp),
                             refs: fields[i + 4].components(separatedBy: ", ").filter { !$0.isEmpty },
                             subject: String(fields[i + 5]), message: String(fields[i + 6]))
        }
        return GitHistoryPage(commits: Array(commits.prefix(limit)), hasMore: commits.count > limit)
    }

    /// Paths changed by a commit, relative to its first parent (or the empty tree for a root commit).
    public func commitFiles(_ commit: GitCommit) throws -> [GitCommitFile] {
        let raw = try git(Self.commitDiffArguments + ["--name-status", "-z", commit.hash, "--"])
        var fields = raw.split(separator: "\0").makeIterator()
        var files: [GitCommitFile] = []
        while let status = fields.next() {
            guard let firstPath = fields.next() else { throw GitError(message: "Missing Git change path.") }
            if status.hasPrefix("R") || status.hasPrefix("C") {
                guard let path = fields.next() else { throw GitError(message: "Missing Git rename destination.") }
                files.append(GitCommitFile(status: String(status), path: String(path), oldPath: String(firstPath)))
            } else {
                files.append(GitCommitFile(status: String(status), path: String(firstPath), oldPath: nil))
            }
        }
        return files
    }

    /// The commit's unified patch, optionally scoped to one changed file.
    public func commitDiff(_ commit: GitCommit, file: GitCommitFile? = nil) throws -> String {
        let paths = file.map { [$0.oldPath, $0.path].compactMap { $0 } } ?? []
        return try git(Self.commitDiffArguments + ["--patch",
                       "--no-color", "--no-ext-diff", "--no-textconv", commit.hash, "--"] + paths)
    }

    private static let commitDiffArguments = ["diff-tree", "--no-commit-id", "--root",
                                              "--diff-merges=first-parent", "-r", "-M"]

    public func checkout(_ branch: String) throws {
        try git(["checkout", branch])
    }

    public func createBranch(_ name: String, checkout: Bool = true, from start: String? = nil) throws {
        try git((checkout ? ["checkout", "-b", name] : ["branch", name]) + (start.map { [$0] } ?? []))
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
        guard !trimmed.isEmpty else { throw GitError(message: L("Enter a commit message.")) }
        guard !paths.isEmpty else { throw GitError(message: L("Select files to commit.")) }
        let marked = try conflictedPaths().filter { paths.contains($0) && hasConflictMarkers($0) }
        guard marked.isEmpty else {
            throw GitError(message: L("Resolve the conflicts first: \(marked.joined(separator: ", "))"))
        }
        try git(["add", "-A", "--"] + paths)
        if operation() != nil {
            // Git takes no part of a merge, rebase or cherry-pick: the commit holds everything it brought in.
            try git(["commit", "-m", trimmed])
        } else {
            try git(["commit", "-m", trimmed, "--only", "--"] + paths)
        }
    }

    private func conflictedPaths() throws -> [String] {
        try git(["diff", "--name-only", "--diff-filter=U", "-z"]).split(separator: "\0").map(String.init)
    }

    func hasConflictMarkers(_ path: String) -> Bool {
        guard let data = try? FileIOGate.read(root.appendingPathComponent(path)) else { return false }
        let lines = data.split(separator: 0x0A)
        return lines.contains { $0.starts(with: "<<<<<<< ".utf8) } && lines.contains { $0.starts(with: ">>>>>>> ".utf8) }
    }

    private var hasHead: Bool { (try? git(["rev-parse", "--verify", "--quiet", "HEAD"])) != nil }

    /// Adds `paths` (new, changed or deleted) to the index.
    public func stage(_ paths: [String]) throws {
        guard !paths.isEmpty else { return }
        try git(["add", "-A", "--"] + paths)
    }

    /// Takes `paths` out of the index and keeps the working tree as it is.
    public func unstage(_ paths: [String]) throws {
        guard !paths.isEmpty else { return }
        if hasHead {
            try git(["restore", "--staged", "--"] + paths)
        } else {
            try git(["rm", "--cached", "-r", "-q", "--"] + paths)
        }
    }

    /// Puts tracked `paths` back to HEAD in both the index and the working tree.
    public func rollback(_ paths: [String]) throws {
        guard !paths.isEmpty else { return }
        try git(["restore", "--source=HEAD", "--staged", "--worktree", "--"] + paths)
    }

    /// Appends `pattern` to the repository's top-level .gitignore unless it is already there.
    /// Returns false when it was already listed.
    @discardableResult
    public func addToGitignore(_ pattern: String) throws -> Bool {
        let trimmed = pattern.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw GitError(message: L("Nothing to ignore.")) }
        let url = root.appendingPathComponent(".gitignore")
        var text = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        let lines = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        if lines.contains(trimmed) { return false }
        let newline = text.unicodeScalars.contains("\r") ? "\r\n" : "\n"
        if !text.isEmpty && text.unicodeScalars.last != "\n" { text += newline }
        text += trimmed + newline
        try FileIOGate.write(Data(text.utf8), to: url, options: .atomic)
        return true
    }

    public func remotes() -> [String] {
        (try? git(["remote"]))?
            .split(whereSeparator: \.isNewline)
            .map(String.init)
            .filter { !$0.isEmpty } ?? []
    }

    /// Ahead/behind counts relative to the current branch's upstream, if configured.
    public func aheadBehind() -> GitAheadBehind {
        guard let upstream = try? git(["rev-parse", "--abbrev-ref", "--symbolic-full-name", "@{u}"])
            .trimmingCharacters(in: .whitespacesAndNewlines), !upstream.isEmpty else {
            return GitAheadBehind()
        }
        guard let raw = try? git(["rev-list", "--left-right", "--count", "HEAD...@{u}"])
            .trimmingCharacters(in: .whitespacesAndNewlines) else {
            return GitAheadBehind(ahead: 0, behind: 0, upstream: upstream)
        }
        let parts = raw.split(whereSeparator: \.isWhitespace)
        let ahead = parts.first.flatMap { Int($0) } ?? 0
        let behind = parts.dropFirst().first.flatMap { Int($0) } ?? 0
        return GitAheadBehind(ahead: ahead, behind: behind, upstream: upstream)
    }

    public func fetch() throws {
        guard !remotes().isEmpty else {
            throw GitError(message: L("No Git remote is configured."))
        }
        try git(["fetch", "--prune"])
    }

    @discardableResult
    public func pull(strategy: GitPullStrategy = .fastForwardOnly) throws -> GitPullOutcome {
        guard !remotes().isEmpty else {
            throw GitError(message: L("No Git remote is configured."))
        }
        switch strategy {
        case .fastForwardOnly:
            do {
                try git(["pull", "--ff-only"])
                return .updated
            } catch let error as GitError {
                // Git's text depends on its language; the counts do not.
                let position = aheadBehind()
                if position.ahead > 0, position.behind > 0 { return .diverged(error.message) }
                throw error
            }
        case .merge:
            return try pullStoppingAtConflicts(["pull", "--no-rebase"])
        case .rebase:
            return try pullStoppingAtConflicts(["pull", "--rebase"])
        }
    }

    private func pullStoppingAtConflicts(_ arguments: [String]) throws -> GitPullOutcome {
        do {
            // A merge prepares its message; there is no terminal to edit it in.
            try git(arguments, environment: ["GIT_EDITOR": ":"])
            return .updated
        } catch let error as GitError {
            guard try !conflicts().isEmpty else { throw error }
            return .conflicts
        }
    }

    public func push() throws {
        let configuredRemotes = remotes()
        guard !configuredRemotes.isEmpty else {
            throw GitError(message: L("No Git remote is configured."))
        }
        if aheadBehind().upstream != nil {
            try git(["push"])
            return
        }
        let branch = try git(["symbolic-ref", "--short", "HEAD"])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !branch.isEmpty else {
            throw GitError(message: L("Cannot push from a detached HEAD."))
        }
        let remote = configuredRemotes.contains("origin") ? "origin" : configuredRemotes[0]
        try git(["push", "-u", remote, branch])
    }

    public func commitAndPush(message: String, paths: [String]) throws {
        try commit(message: message, paths: paths)
        try push()
    }

    /// Returns the full HEAD commit SHA, or nil if the repository has no commits yet.
    public func headCommitHash() -> String? {
        guard let raw = try? git(["rev-parse", "HEAD"]) else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// Reads the file content at a git revision (e.g. `"HEAD"` or `""` for the index).
    public func fileContent(at revision: String = "HEAD", path: String) throws -> String {
        let normalized = path.replacingOccurrences(of: "\\", with: "/")
        let output = try output(of: ["show", "\(revision):\(normalized)"])
        return WorkspaceDocument.text(of: output.stdout) ?? output.stdoutText
    }

    /// Stages a unified diff patch into the Git index via `git apply --cached`.
    public func stagePatch(_ patch: String) throws {
        let output = try ProcessRunner.run(
            "git",
            ["-c", "core.quotepath=off", "apply", "--cached", "--unidiff-zero", "-"],
            in: root,
            input: Data(patch.utf8)
        )
        guard output.succeeded else {
            let message = output.stderrText.trimmingCharacters(in: .whitespacesAndNewlines)
            throw GitError(message: message.isEmpty ? "git apply --cached failed" : message)
        }
    }

    /// Runs `git blame --porcelain` on `path` and returns per-line blame metadata (0-based line keys).
    public func blame(path: String) throws -> [Int: GitBlameLine] {
        let normalized = path.replacingOccurrences(of: "\\", with: "/")
        let raw = try git(["blame", "--porcelain", "--", normalized])
        return GitBlameLine.parsePorcelain(raw)
    }
}

/// Blame metadata for a single line of a tracked file.
public struct GitBlameLine: Sendable, Equatable {
    public let line: Int
    public let hash: String
    public let author: String
    public let date: Date
    public let summary: String

    public var isUncommitted: Bool {
        hash.allSatisfy { $0 == "0" }
    }

    public init(line: Int, hash: String, author: String, date: Date, summary: String) {
        self.line = line
        self.hash = hash
        self.author = author
        self.date = date
        self.summary = summary
    }

    /// Parses `git blame --porcelain` output into a `[zeroBasedLine: GitBlameLine]` dictionary.
    public static func parsePorcelain(_ raw: String) -> [Int: GitBlameLine] {
        var result: [Int: GitBlameLine] = [:]
        var commitMeta: [String: (author: String, date: Date, summary: String)] = [:]
        var currentHash: String?
        var currentLine: Int?
        var author = ""
        var timestamp: TimeInterval = 0
        var summary = ""

        let lines = raw.replacingOccurrences(of: "\r\n", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: false)
        for sub in lines {
            let line = String(sub)
            if line.hasPrefix("\t") {
                if let hash = currentHash, let lineNum = currentLine {
                    if let cached = commitMeta[hash] {
                        result[lineNum] = GitBlameLine(
                            line: lineNum, hash: hash,
                            author: cached.author, date: cached.date, summary: cached.summary
                        )
                    } else {
                        let meta = (author: author, date: Date(timeIntervalSince1970: timestamp), summary: summary)
                        commitMeta[hash] = meta
                        result[lineNum] = GitBlameLine(
                            line: lineNum, hash: hash,
                            author: meta.author, date: meta.date, summary: meta.summary
                        )
                    }
                }
                currentHash = nil
                currentLine = nil
                continue
            }
            if currentHash == nil {
                let parts = line.split(separator: " ")
                if parts.count >= 3, parts[0].count == 40, let finalLine = Int(parts[2]), finalLine > 0 {
                    currentHash = String(parts[0])
                    currentLine = finalLine - 1
                    author = ""
                    timestamp = 0
                    summary = ""
                }
            } else if line.hasPrefix("author ") {
                author = String(line.dropFirst("author ".count))
            } else if line.hasPrefix("author-time ") {
                timestamp = TimeInterval(line.dropFirst("author-time ".count)) ?? 0
            } else if line.hasPrefix("summary ") {
                summary = String(line.dropFirst("summary ".count))
            }
        }
        return result
    }

    /// Formats a compact relative age string (e.g. "just now", "3 days ago", "2 months ago").
    public static func relativeDate(from date: Date, to now: Date = Date()) -> String {
        let seconds = max(0, Int(now.timeIntervalSince(date)))
        if seconds < 60 { return L("just now") }
        let minutes = seconds / 60
        if minutes < 60 { return minutes == 1 ? L("1 min ago") : L("\(minutes) mins ago") }
        let hours = minutes / 60
        if hours < 24 { return hours == 1 ? L("1 hour ago") : L("\(hours) hours ago") }
        let days = hours / 24
        if days < 30 { return days == 1 ? L("1 day ago") : L("\(days) days ago") }
        let months = days / 30
        if months < 12 { return months == 1 ? L("1 month ago") : L("\(months) months ago") }
        let years = days / 365
        return years == 1 ? L("1 year ago") : L("\(years) years ago")
    }
}

/// Everything the UI shows about a repository, read in one background pass.
public struct GitSnapshot: Sendable {
    public let root: URL
    public let branch: String
    public let branches: [String]
    public let changes: [GitFileStatus]
    public let tracking: GitAheadBehind
    public let operation: GitOperation?

    public init(root: URL, branch: String, branches: [String],
                changes: [GitFileStatus], tracking: GitAheadBehind = GitAheadBehind(), operation: GitOperation? = nil) {
        self.root = root
        self.branch = branch
        self.branches = branches
        self.changes = changes
        self.tracking = tracking
        self.operation = operation
    }
}

extension GitClient {
    public func snapshot() throws -> GitSnapshot {
        GitSnapshot(root: root, branch: try currentBranch(), branches: (try? localBranches()) ?? [],
                    changes: try status(), tracking: aheadBehind(), operation: operation())
    }
}
