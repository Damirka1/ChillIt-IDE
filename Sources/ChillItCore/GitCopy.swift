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
    public func makeCopy(for id: UUID, in folder: URL) throws -> GitCopy {
        guard let top = try? git(["rev-parse", "--show-toplevel"]).trimmingCharacters(in: .newlines),
              WorkspacePaths.display(URL(fileURLWithPath: top).resolvingSymlinksInPath()) == WorkspacePaths.display(root.resolvingSymlinksInPath()) else {
            throw GitCopyError(L("A copy needs a project whose folder is a Git repository."))
        }
        guard let base = try? git(["rev-parse", "--verify", "HEAD"]).trimmingCharacters(in: .newlines) else {
            throw GitCopyError(L("A copy needs at least one commit."))
        }
        let branch = "chillit/" + id.uuidString.lowercased().prefix(8)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let target = folder.appendingPathComponent(root.lastPathComponent, isDirectory: true)
        _ = try git(["worktree", "add", "-b", branch, WorkspacePaths.display(target), base])
        return GitCopy(project: WorkspacePaths.display(root), path: WorkspacePaths.display(target), branch: branch, base: base)
    }

    /// Brings the changes of the copy to the project; returns the changed files. All or nothing.
    public static func bring(_ copy: inout GitCopy) throws -> [String] {
        let source = GitClient(root: copy.url), project = GitClient(root: URL(fileURLWithPath: copy.project, isDirectory: true))
        _ = try source.git(["add", "-A"])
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
            _ = try source.git(["add", "-A"])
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

    private func keep(message: String) throws {
        guard try !git(["status", "--porcelain"]).isEmpty else { return }
        _ = try git(Self.quietCommit + ["commit", "-q", "--no-verify", "-m", message])
    }
}

public struct GitCopyError: LocalizedError {
    public let errorDescription: String?
    init(_ text: String) { errorDescription = text }
}
