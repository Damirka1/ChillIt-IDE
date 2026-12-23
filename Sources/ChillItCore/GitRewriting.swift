import Foundation

/// Changes put aside with `git stash`.
public struct GitStash: Sendable, Equatable {
    public let hash: String
    public let date: Date
    public let message: String

    /// The message without Git's "On main: ".
    public var title: String {
        guard message.hasPrefix("On "), let colon = message.range(of: ": ") else { return message }
        return String(message[colon.upperBound...])
    }
}

/// What an interactive rebase does with one commit.
public struct GitRebaseStep: Sendable, Equatable {
    public enum Action: Sendable, Equatable, CaseIterable {
        case pick
        /// Joins the commit before it; both messages stay.
        case squash
        /// Joins the commit before it; its own message goes.
        case fixup
        case drop
    }

    public let commit: GitCommit
    public var action: Action
    /// A new message; nil keeps the commit's own.
    public var message: String?

    public init(_ commit: GitCommit, action: Action = .pick, message: String? = nil) {
        self.commit = commit
        self.action = action
        self.message = message
    }

    /// Why these steps cannot run, or nil.
    public static func problem(_ steps: [GitRebaseStep]) -> String? {
        let kept = steps.filter { $0.action != .drop }
        guard let first = kept.first else { return L("At least one commit has to stay.") }
        if first.action != .pick { return L("The first commit has nothing before it to join.") }
        return nil
    }
}

extension GitClient {
    private static let messageFolder = "chillit-rebase"

    // MARK: Amend

    public func lastMessage() throws -> String {
        try git(["log", "-1", "--format=%B"]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Some remote branch already has this commit: others may have built on it.
    public func isPushed(_ revision: String = "HEAD") -> Bool {
        let branches = (try? git(["branch", "-r", "--contains", revision])) ?? ""
        return !branches.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Adds the files to the last commit and gives it this message. Without files only the message changes.
    public func amend(message: String, paths: [String]) throws {
        let message = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !message.isEmpty else { throw GitError(message: L("Enter a commit message.")) }
        guard operation() == nil else { throw GitError(message: L("Finish the merge or rebase first.")) }
        if !paths.isEmpty { try git(["add", "-A", "--"] + paths) }
        try git(["commit", "--amend", "-m", message, "--only"] + (paths.isEmpty ? [] : ["--"] + paths))
    }

    // MARK: Stash

    public func stashes() throws -> [GitStash] {
        try git(["stash", "list", "--format=%H%x00%ct%x00%gs"]).split(whereSeparator: \.isNewline).compactMap { line in
            let parts = line.split(separator: "\0", omittingEmptySubsequences: false)
            guard parts.count == 3 else { return nil }
            return GitStash(hash: String(parts[0]), date: Date(timeIntervalSince1970: Double(parts[1]) ?? 0), message: String(parts[2]))
        }
    }

    /// Puts the changes in these files aside, new files too.
    public func stash(message: String, paths: [String]) throws {
        guard !paths.isEmpty else { throw GitError(message: L("There is nothing to stash.")) }
        let message = message.trimmingCharacters(in: .whitespacesAndNewlines)
        try git(["stash", "push", "--include-untracked"] + (message.isEmpty ? [] : ["-m", message]) + ["--"] + paths)
    }

    /// Brings the changes back; with `dropping` the stash is gone afterwards, unless there were conflicts.
    /// True when some files have conflicts now.
    public func apply(_ stash: GitStash, dropping: Bool) throws -> Bool {
        do {
            try git(["stash", dropping ? "pop" : "apply", try name(of: stash)])
            return false
        } catch let error as GitError {
            guard try !conflicts().isEmpty else { throw error }
            return true
        }
    }

    public func drop(_ stash: GitStash) throws { try git(["stash", "drop", try name(of: stash)]) }

    /// Stashes are numbered from the newest, so a number seen earlier may mean another one now.
    private func name(of stash: GitStash) throws -> String {
        guard let index = try stashes().firstIndex(where: { $0.hash == stash.hash }) else {
            throw GitError(message: L("This stash is not there any more."))
        }
        return "stash@{\(index)}"
    }

    // MARK: Cherry-pick and revert

    /// Repeats a commit on the current branch. Returns the operation when it stopped at conflicts.
    @discardableResult public func cherryPick(_ commit: GitCommit) throws -> GitOperation? {
        try rewrite(["cherry-pick"] + (commit.parents.count > 1 ? ["-m", "1"] : []) + [commit.hash])
    }

    /// Adds a commit that takes this one back.
    @discardableResult public func revert(_ commit: GitCommit) throws -> GitOperation? {
        try rewrite(["revert", "--no-edit"] + (commit.parents.count > 1 ? ["-m", "1"] : []) + [commit.hash])
    }

    private func rewrite(_ arguments: [String], environment: [String: String] = [:]) throws -> GitOperation? {
        guard operation() == nil else { throw GitError(message: L("Finish the merge or rebase first.")) }
        do {
            try git(arguments, environment: ["GIT_EDITOR": ":"].merging(environment) { $1 })
            return nil
        } catch let error as GitError {
            let stopped = operation()
            if try !conflicts().isEmpty { return stopped }
            // Nothing to decide (the change is there already, say): leave no half-done operation behind.
            if stopped != nil { try? abortOperation() }
            throw error
        }
    }

    // MARK: Interactive rebase

    /// The commits from `first` up to the last one, oldest first, each picked as it is.
    public func rebaseSteps(from first: GitCommit) throws -> [GitRebaseStep] {
        guard (try? git(["merge-base", "--is-ancestor", first.hash, "HEAD"])) != nil else {
            throw GitError(message: L("This commit is not in the current branch."))
        }
        let range = first.parents.isEmpty ? "HEAD" : first.parents[0] + "..HEAD"
        let hashes = try git(["rev-list", "--reverse", range]).split(whereSeparator: \.isNewline).map(String.init)
        guard try git(["rev-list", "--merges", range]).isEmpty else {
            throw GitError(message: L("There are merges after this commit; a rebase would flatten them."))
        }
        guard hashes.count <= 200 else { throw GitError(message: L("More than 200 commits: choose a later one.")) }
        var commits: [String: GitCommit] = [:]
        for commit in try history(limit: hashes.count).commits { commits[commit.hash] = commit }
        return try hashes.map { hash in
            guard let commit = commits[hash] else { throw GitError(message: L("The branch changed meanwhile. Try again.")) }
            return GitRebaseStep(commit)
        }
    }

    /// Runs the steps in this order on top of what is before `first`. Unsaved changes are put aside meanwhile.
    /// Returns the operation when it stopped at conflicts.
    public func rebase(_ steps: [GitRebaseStep], from first: GitCommit) throws -> GitOperation? {
        if let problem = GitRebaseStep.problem(steps) { throw GitError(message: problem) }
        guard operation() == nil else { throw GitError(message: L("Finish the merge or rebase first.")) }
        let now = Set(try rebaseSteps(from: first).map(\.commit.hash))
        guard now == Set(steps.map(\.commit.hash)) else { throw GitError(message: L("The branch changed meanwhile. Try again.")) }

        let folder = URL(fileURLWithPath: try git(["rev-parse", "--path-format=absolute", "--git-path", Self.messageFolder])
            .trimmingCharacters(in: .whitespacesAndNewlines))
        try? FileManager.default.removeItem(at: folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // Git runs these lines with its own shell, also on Windows.
        func quoted(_ url: URL) -> String { "'" + WorkspacePaths.display(url).replacingOccurrences(of: "\\", with: "/")
            .replacingOccurrences(of: "'", with: "'\\''") + "'" }

        var lines: [String] = []
        var message: String?
        var texts: [String] = []
        func finishCommit() throws {
            defer { message = nil; texts = [] }
            guard let text = message ?? (texts.count > 1 ? texts.joined(separator: "\n\n") : nil) else { return }
            let file = folder.appendingPathComponent("\(lines.count).txt")
            try FileIOGate.write(Data((text + "\n").utf8), to: file)
            lines.append("exec git commit --amend --no-verify -q -F \(quoted(file))")
        }
        for step in steps {
            switch step.action {
            case .pick:
                try finishCommit()
                lines.append("pick " + step.commit.hash)
                message = step.message
                texts = [step.message ?? step.commit.message]
            case .squash:
                lines.append("fixup " + step.commit.hash)
                texts.append(step.message ?? step.commit.message)
                message = message == nil ? nil : texts.joined(separator: "\n\n")
            case .fixup: lines.append("fixup " + step.commit.hash)
            case .drop: lines.append("drop " + step.commit.hash)
            }
        }
        try finishCommit()
        let todo = folder.appendingPathComponent("todo")
        try FileIOGate.write(Data((lines.joined(separator: "\n") + "\n").utf8), to: todo)
        let base = first.parents.first.map { [$0] } ?? ["--root"]
        return try rewrite(["-c", "rebase.autosquash=false", "-c", "rebase.missingCommitsCheck=ignore", "rebase", "--interactive", "--autostash"] + base,
                           environment: ["GIT_SEQUENCE_EDITOR": "cp \(quoted(todo))"])
    }

    /// The stopped commit is left out, so its new message must not go to the one before it.
    func dropMessageOfStoppedCommit() {
        guard let path = try? git(["rev-parse", "--path-format=absolute", "--git-path", "rebase-merge/git-rebase-todo"]) else { return }
        let url = URL(fileURLWithPath: path.trimmingCharacters(in: .whitespacesAndNewlines))
        guard let data = try? FileIOGate.read(url) else { return }
        var lines = String(decoding: data, as: UTF8.self).components(separatedBy: "\n")
        guard let first = lines.first, first.hasPrefix("exec "), first.contains(Self.messageFolder) else { return }
        lines.removeFirst()
        try? FileIOGate.write(Data(lines.joined(separator: "\n").utf8), to: url)
    }
}
