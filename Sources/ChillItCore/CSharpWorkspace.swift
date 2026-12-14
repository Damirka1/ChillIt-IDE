import Foundation

public struct CSharpWorkspace: Equatable, Sendable {
    public let root: URL
    public let solution: String?
    public let hasProject: Bool

    /// Only consider ancestors inside the opened workspace. A neighbouring
    /// solution may deliberately exclude this project.
    public static func resolve(file: URL, workspace: URL) -> Self {
        var directory = file.deletingLastPathComponent()
        var project: URL?
        var solutionDirectory: URL?
        guard WorkspacePaths.relative(file, to: workspace) != nil else {
            // Files outside the folder can belong to a project via linked sources.
            return Self(root: workspace, solution: nil, hasProject: true)
        }
        while true {
            let entries = (try? FileManager.default.contentsOfDirectory(atPath: WorkspacePaths.display(directory))) ?? []
            if solutionDirectory == nil, entries.contains(where: { ["sln", "slnx"].contains(($0 as NSString).pathExtension.lowercased()) }) {
                solutionDirectory = directory
            }
            if project == nil {
                let projects = entries.filter { $0.lowercased().hasSuffix(".csproj") }
                if projects.count > 1 { return Self(root: directory, solution: nil, hasProject: true) }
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
                if matches.count == 1 { return Self(root: directory, solution: matches.first, hasProject: true) }
                if matches.count > 1 { break }
            }
            if WorkspacePaths.relative(directory, to: workspace) == nil { break }
            directory = directory.deletingLastPathComponent()
        }
        return Self(root: project?.deletingLastPathComponent() ?? solutionDirectory ?? workspace,
                    solution: nil, hasProject: project != nil || solutionDirectory != nil)
    }
}
