import Foundation

/// A working copy of a project for one chat (`git worktree`), so several agents can change the project at once.
/// Its changes come to the project only as an exact patch.
public struct GitCopy: Codable, Sendable, Equatable {
    /// The project folder.
    public let project: String
    public let path: String
    public let branch: String
    /// The commit after which the changes are not in the project yet.
    public internal(set) var base: String
    /// The commit the branch began with, and the project's branch at that moment. Nil in copies of older versions.
    public private(set) var start: String?
    public private(set) var origin: String?
    /// The OpenProject task the copy was made for.
    public private(set) var task: Int?
    /// The address of the pull request with the copy's changes.
    public internal(set) var request: String?

    init(project: String, path: String, branch: String, base: String, origin: String? = nil, task: Int? = nil) {
        self.project = project
        self.path = path
        self.branch = branch
        self.base = base
        start = base
        self.origin = origin
        self.task = task
    }

    public var url: URL { URL(fileURLWithPath: path, isDirectory: true) }

    /// Where copies are kept.
    public static func folder(of id: UUID, in support: URL) -> URL {
        support.appendingPathComponent("Worktrees", isDirectory: true).appendingPathComponent(id.uuidString.lowercased(), isDirectory: true)
    }
}

extension GitClient {
    // Neither the user's hooks nor their signing key are needed for the copy's own commits.
    private static let quietCommit = ["-c", "commit.gpgsign=false", "-c", "core.hooksPath=/dev/null", "-c", "user.name=ChillIt", "-c", "user.email=chillit@localhost"]

    /// Starts from the last commit: what is not committed yet stays in the project.
    /// `branch`: a new branch for the copy's changes; without one it is named after the chat.
    public func makeCopy(for id: UUID, in folder: URL, branch: String? = nil, task: Int? = nil) throws -> GitCopy {
        // The path from the top of the repository to here: none at the top itself.
        guard let prefix = try? git(["rev-parse", "--show-prefix"]), prefix.trimmingCharacters(in: .newlines).isEmpty else {
            throw GitCopyError(L("A copy needs a project whose folder is a Git repository."))
        }
        guard let base = try? git(["rev-parse", "--verify", "HEAD"]).trimmingCharacters(in: .newlines) else {
            throw GitCopyError(L("A copy needs at least one commit."))
        }
        let branch = branch ?? "chillit/" + id.uuidString.lowercased().prefix(8)
        guard try !localBranches().contains(branch) else { throw GitCopyError(L("The branch \(branch) exists already: choose another name.")) }
        let origin = try? git(["symbolic-ref", "--quiet", "--short", "HEAD"]).trimmingCharacters(in: .whitespacesAndNewlines)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let target = folder.appendingPathComponent(root.lastPathComponent, isDirectory: true)
        _ = try git(["worktree", "add", "-b", branch, WorkspacePaths.display(target), base])
        return GitCopy(project: WorkspacePaths.display(root), path: WorkspacePaths.display(target), branch: branch, base: base, origin: origin, task: task)
    }

    /// Brings the changes of the copy to the project; returns the changed files. All or nothing.
    public static func bring(_ copy: inout GitCopy) throws -> [String] {
        let source = GitClient(root: copy.url), project = GitClient(root: URL(fileURLWithPath: copy.project, isDirectory: true))
        try source.stage(since: copy.base)
        let files = try source.git(["diff", "--cached", "--name-only", "-z", copy.base]).split(separator: "\0").map(String.init)
        guard !files.isEmpty else { return [] }
        let patch = try source.output(of: ["diff", "--cached", "--binary", "--no-ext-diff", "--no-color", "--no-renames", copy.base], environment: [:]).stdout
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("chillit-\(UUID().uuidString).patch")
        try FileIOGate.write(patch, to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        do {
            _ = try project.git(["apply", "--check", "--binary", WorkspacePaths.display(file)])
        } catch {
            throw GitCopyError(L("The project changed in the same places, so nothing was taken. The changes are on the branch \(copy.branch)."))
        }
        _ = try project.git(["apply", "--binary", WorkspacePaths.display(file)])
        try source.keep(message: "Changes taken into the project")
        copy.base = try source.git(["rev-parse", "HEAD"]).trimmingCharacters(in: .newlines)
        return files
    }

    /// Removes the folder. Changes that are not in the project stay on the branch; without any the branch goes too.
    /// Returns whether the branch stayed.
    public static func remove(_ copy: GitCopy) throws -> Bool {
        let source = GitClient(root: copy.url), project = GitClient(root: URL(fileURLWithPath: copy.project, isDirectory: true))
        var hasWork = true
        if FileManager.default.fileExists(atPath: copy.path) {
            try source.stage(since: copy.base)
            hasWork = try !source.git(["diff", "--cached", "--name-only", copy.base]).isEmpty
            if hasWork { try source.keep(message: "Changes of a deleted chat") }
            _ = try project.git(["worktree", "remove", "--force", copy.path])
        } else {
            _ = try? project.git(["worktree", "prune"])
        }
        try? FileManager.default.removeItem(at: copy.url.deletingLastPathComponent())
        if !hasWork { _ = try? project.git(["branch", "-D", copy.branch]) }
        return hasWork
    }

    /// Everything the agent did, without what its programs left behind where the project does not ignore it.
    func stage(since base: String) throws {
        _ = try git(["add", "-A"])
        let caches = WorkspaceFileIndex.cacheFolders(of: root)
        let new = try git(["diff", "--cached", "--name-only", "--no-renames", "--diff-filter=A", "-z", base]).split(separator: "\0")
        let left = Set(new.compactMap { path -> String? in
            let folders = path.split(separator: "/").dropLast()
            return folders.firstIndex { caches.contains(String($0)) }.map { folders[...$0].joined(separator: "/") }
        })
        if !left.isEmpty { _ = try git(["rm", "-r", "-q", "-f", "--cached", "--"] + left.sorted()) }
    }

    private func keep(message: String) throws {
        guard try !git(["diff", "--cached", "--name-only", "HEAD"]).isEmpty else { return }
        _ = try git(Self.quietCommit + ["commit", "-q", "--no-verify", "-m", message])
    }
}

public struct GitCopyError: LocalizedError {
    public let errorDescription: String?
    init(_ text: String) { errorDescription = text }
}
