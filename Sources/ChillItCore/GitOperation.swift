import Foundation

/// A merge, rebase, cherry-pick or revert that stopped and waits for the user.
public struct GitOperation: Sendable, Equatable {
    public enum Kind: Sendable, Equatable { case merge, rebase, cherryPick, revert }

    public let kind: Kind
    /// The commit a rebase stopped at and how many it moves; zero when unknown.
    public let step: Int
    public let total: Int

    public init(kind: Kind, step: Int = 0, total: Int = 0) {
        self.kind = kind
        self.step = step
        self.total = total
    }

    /// A merge is one commit: there is nothing to go on with after leaving it out.
    public var canSkip: Bool { kind != .merge }
    /// A rebase puts the user's commits on top of the other branch, so Git's "ours" is the other side.
    public var swapsSides: Bool { kind == .rebase }

    var command: String {
        switch kind {
        case .merge: "merge"
        case .rebase: "rebase"
        case .cherryPick: "cherry-pick"
        case .revert: "revert"
        }
    }
}

public enum GitConflictSide: Sendable { case mine, theirs }

/// A path Git could not merge, with the versions of both sides; nil where a side deleted it.
struct GitConflict: Equatable {
    let path: String
    var ours: String?
    var theirs: String?
}

extension GitClient {
    /// What waits to be continued or aborted, or nil.
    public func operation() -> GitOperation? {
        let names = ["rebase-merge", "rebase-apply", "MERGE_HEAD", "CHERRY_PICK_HEAD", "REVERT_HEAD", "sequencer"]
        guard let raw = try? git(["rev-parse", "--path-format=absolute"] + names.flatMap { ["--git-path", $0] }) else { return nil }
        let paths = raw.split(whereSeparator: \.isNewline).map { URL(fileURLWithPath: String($0)) }
        guard paths.count == names.count else { return nil }
        func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }
        func text(_ url: URL) -> String {
            guard exists(url), let data = try? FileIOGate.read(url) else { return "" }
            return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        func number(_ url: URL) -> Int { Int(text(url)) ?? 0 }
        if exists(paths[0]) {
            return GitOperation(kind: .rebase, step: number(paths[0].appendingPathComponent("msgnum")),
                                total: number(paths[0].appendingPathComponent("end")))
        }
        // `git am` uses the same folder and marks it with this file.
        if exists(paths[1]), !exists(paths[1].appendingPathComponent("applying")) {
            return GitOperation(kind: .rebase, step: number(paths[1].appendingPathComponent("next")),
                                total: number(paths[1].appendingPathComponent("last")))
        }
        if exists(paths[2]) { return GitOperation(kind: .merge) }
        if exists(paths[3]) { return GitOperation(kind: .cherryPick) }
        if exists(paths[4]) { return GitOperation(kind: .revert) }
        // Between two commits of a longer cherry-pick or revert only the list of the remaining ones is left.
        let todo = text(paths[5].appendingPathComponent("todo"))
        if todo.hasPrefix("pick") { return GitOperation(kind: .cherryPick) }
        if todo.hasPrefix("revert") { return GitOperation(kind: .revert) }
        return nil
    }

    func conflicts() throws -> [GitConflict] {
        var result: [GitConflict] = []
        // "mode hash stage<tab>path", stage 1 is the common ancestor, 2 ours and 3 theirs.
        for entry in try git(["ls-files", "-u", "-z"]).split(separator: "\0") {
            guard let tab = entry.firstIndex(of: "\t") else { continue }
            let fields = entry[..<tab].split(separator: " "), path = String(entry[entry.index(after: tab)...])
            guard fields.count == 3 else { continue }
            if result.last?.path != path { result.append(GitConflict(path: path)) }
            if fields[2] == "2" { result[result.count - 1].ours = String(fields[1]) }
            if fields[2] == "3" { result[result.count - 1].theirs = String(fields[1]) }
        }
        return result
    }

    /// Takes one side's version of a file as a whole; a side that deleted the file deletes it.
    public func resolveConflict(_ path: String, keeping side: GitConflictSide) throws {
        guard let conflict = try conflicts().first(where: { $0.path == path }) else {
            throw GitError(message: L("\(path) has no conflict."))
        }
        let takesOurs = (side == .mine) != (operation()?.swapsSides ?? false)
        if (takesOurs ? conflict.ours : conflict.theirs) == nil {
            try git(["rm", "-q", "-f", "--", path])
        } else {
            try git(["checkout", takesOurs ? "--ours" : "--theirs", "--", path])
            try stage([path])
        }
    }

    /// Accepts the file as it is on disk.
    public func markResolved(_ path: String) throws {
        guard !hasConflictMarkers(path) else { throw GitError(message: L("Resolve the conflicts first: \(path)")) }
        try stage([path])
    }

    /// Finishes the stopped commit and goes on. Returns where it stopped again, nil when all is done.
    @discardableResult
    public func continueOperation() throws -> GitOperation? {
        guard let operation = operation() else { throw GitError(message: L("There is nothing to continue.")) }
        let conflicts = try conflicts()
        let open = conflicts.filter { !isResolvedByHand($0) }.map(\.path)
        guard open.isEmpty else {
            throw GitError(message: L("Resolve the conflicts first: \(open.joined(separator: ", "))"))
        }
        try stage(conflicts.map(\.path))
        return try proceed(operation, "--continue")
    }

    /// Leaves out the commit that a rebase, cherry-pick or revert stopped at.
    @discardableResult
    public func skipCommit() throws -> GitOperation? {
        guard let operation = operation(), operation.canSkip else { throw GitError(message: L("There is nothing to skip.")) }
        if operation.kind == .rebase { dropMessageOfStoppedCommit() }
        return try proceed(operation, "--skip")
    }

    /// Puts the branch and the files back to how they were before the operation.
    public func abortOperation() throws {
        guard let operation = operation() else { throw GitError(message: L("There is nothing to abort.")) }
        try git([operation.command, "--abort"])
    }

    private func proceed(_ operation: GitOperation, _ argument: String) throws -> GitOperation? {
        do {
            // Git takes ":" as an editor that accepts the prepared message and is never started.
            try git([operation.command, argument], environment: ["GIT_EDITOR": ":"])
        } catch let error as GitError {
            // No conflict was left before, so these come from the next commit.
            guard try !conflicts().isEmpty else { throw error }
        }
        return self.operation()
    }

    /// Git leaves a file it cannot mark (binary, or deleted by one side) as our version or as it was.
    /// Such a file waits for a decision; it must not be taken for one the user has edited.
    private func isResolvedByHand(_ conflict: GitConflict) -> Bool {
        guard let ours = conflict.ours, conflict.theirs != nil, !hasConflictMarkers(conflict.path),
              let hash = try? git(["hash-object", "--", conflict.path]) else { return false }
        return hash.trimmingCharacters(in: .whitespacesAndNewlines) != ours
    }
}
