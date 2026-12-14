import Foundation

public struct CSharpWorkspace: Equatable, Sendable {
    public let root: URL
    public let solution: String?

    /// Only consider ancestors inside the opened workspace. A neighbouring
    /// solution may deliberately exclude this project.
    public static func resolve(file: URL, workspace: URL) -> Self {
        var directory = file.deletingLastPathComponent()
        var project: URL?
        guard WorkspacePaths.relative(file, to: workspace) != nil else {
            return Self(root: workspace, solution: nil)
        }
        while true {
            let entries = (try? FileManager.default.contentsOfDirectory(atPath: WorkspacePaths.display(directory))) ?? []
            if project == nil {
                let projects = entries.filter { $0.lowercased().hasSuffix(".csproj") }
                if projects.count > 1 { return Self(root: directory, solution: nil) }
                if let name = projects.first { project = directory.appendingPathComponent(name) }
            }
            if let project, let relative = WorkspacePaths.relative(project, to: directory) {
                let matches = entries.filter { name in
                    guard ["sln", "slnx"].contains((name as NSString).pathExtension.lowercased()),
                          let source = try? String(contentsOf: directory.appendingPathComponent(name), encoding: .utf8)
                    else { return false }
                    return source.replacingOccurrences(of: "\\", with: "/")
                        .replacingOccurrences(of: "\"./", with: "\"")
                        .localizedCaseInsensitiveContains("\"\(relative)\"")
                }
                if matches.count == 1 { return Self(root: directory, solution: matches.first) }
                if matches.count > 1 { break }
            }
            if WorkspacePaths.relative(directory, to: workspace) == nil { break }
            directory = directory.deletingLastPathComponent()
        }
        return Self(root: project?.deletingLastPathComponent() ?? workspace, solution: nil)
    }
}
