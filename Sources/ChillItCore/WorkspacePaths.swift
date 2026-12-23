import Foundation

public enum WorkspacePaths {
    /// A file path as people write it on this platform: `D:/Swift/App` on
    /// Windows, where `URL.path` yields `/D:/Swift/App`.
    public static func display(_ url: URL) -> String {
        display(path: url.path(percentEncoded: false))
    }

    /// The path without the links of macOS, for programs that compare it with paths they resolved themselves:
    /// clangd adds no `#include` for a file it was given as `/tmp/…`.
    static func physical(_ url: URL) -> String {
        let path = display(url)
        #if os(macOS)
        if ["/tmp", "/var", "/etc"].contains(where: { path == $0 || path.hasPrefix($0 + "/") }) { return "/private" + path }
        #endif
        return path
    }

    static func display(path: String) -> String {
        var path = path
        #if os(macOS)
        // `/tmp`, `/var` and `/etc` are links into `/private`. Folder listings, Git and language servers give
        // the real path, Foundation resolves links to the short one: the short one counts everywhere.
        if path.hasPrefix("/private/"), ["/private/tmp", "/private/var", "/private/etc"].contains(where: { path == $0 || path.hasPrefix($0 + "/") }) {
            path.removeFirst("/private".count)
        }
        #endif
        let chars = Array(path)
        if chars.count >= 3, chars[0] == "/", chars[1].isLetter, chars[2] == ":" {
            path.removeFirst()
        }
        if path.count > 3, path.hasSuffix("/") { path.removeLast() }
        return path
    }

    /// System scratch space rather than someone's project: interfaces sourcekit-lsp generates for libraries,
    /// and the per-user temporary folders of macOS with everything above them.
    public static func isTemporary(_ url: URL) -> Bool {
        let path = display(url).replacingOccurrences(of: "\\", with: "/")
        if path.contains("/sourcekit-lsp/GeneratedInterfaces") { return true }
        #if os(macOS)
        return ["/var/folders", "/private/var/folders"].contains { path == $0 || path.hasPrefix($0 + "/") }
        #else
        return false
        #endif
    }

    /// `url`'s path relative to `folder`, or nil when it lies outside it.
    public static func relative(_ url: URL, to folder: URL) -> String? {
        if let direct = relativePath(display(url), to: display(folder)) {
            return direct
        }
        return relativePath(
            display(url.resolvingSymlinksInPath()),
            to: display(folder.resolvingSymlinksInPath())
        )
    }

    private static func relativePath(_ full: String, to base: String) -> String? {
        guard full.count > base.count, full.lowercased().hasPrefix(base.lowercased()) else { return nil }
        let rest = full.dropFirst(base.count)
        guard rest.first == "/" else { return nil }
        return String(rest.dropFirst())
    }
}

public enum WorkspaceGit {
    /// The checked-out branch of the repository containing `url`, read from
    /// `.git/HEAD`; a short commit hash when HEAD is detached; nil outside a repository.
    public static func branch(containing url: URL) -> String? {
        var folder = url.standardizedFileURL
        let fm = FileManager.default
        while true {
            let dotGit = folder.appendingPathComponent(".git")
            var isDirectory: ObjCBool = false
            if fm.fileExists(atPath: dotGit.path, isDirectory: &isDirectory) {
                let gitDir: URL
                if isDirectory.boolValue {
                    gitDir = dotGit
                } else if let link = try? String(contentsOf: dotGit, encoding: .utf8),
                          let target = link.split(separator: "\n").first?
                              .trimmingCharacters(in: .whitespaces),
                          target.hasPrefix("gitdir:") {
                    // Worktrees and submodules point at their git dir from a `.git` file.
                    let path = target.dropFirst("gitdir:".count).trimmingCharacters(in: .whitespaces)
                    gitDir = URL(fileURLWithPath: path, relativeTo: folder).standardizedFileURL
                } else {
                    return nil
                }
                guard let head = try? String(contentsOf: gitDir.appendingPathComponent("HEAD"), encoding: .utf8)
                else { return nil }
                return parseHead(head)
            }
            let parent = folder.deletingLastPathComponent()
            if parent.path == folder.path { return nil }
            folder = parent
        }
    }

    public static func parseHead(_ head: String) -> String? {
        let line = head.trimmingCharacters(in: .whitespacesAndNewlines)
        if line.hasPrefix("ref: refs/heads/") { return String(line.dropFirst("ref: refs/heads/".count)) }
        if line.hasPrefix("ref: ") { return String(line.dropFirst("ref: ".count)) }
        return line.count >= 7 ? String(line.prefix(7)) : nil
    }
}
