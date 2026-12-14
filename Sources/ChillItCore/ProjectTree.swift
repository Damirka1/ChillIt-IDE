import Foundation

/// A presentation choice only. All workspace services keep their original root.
public enum ProjectTreeView: Codable, Equatable, Sendable {
    case workspace, allFiles, sources, tests
    /// A workspace-relative directory. The empty path denotes the root project.
    case project(String)

    public var usesIndex: Bool { self == .sources || self == .tests }

    private static let toolFolders: Set<String> = [
        ".git", ".build", ".swiftpm", ".vs", ".idea", ".gradle", "node_modules", "DerivedData", "__pycache__"
    ]

    public func shows(_ entry: WorkspaceEntry, root: URL, index: ProjectTreeIndex?, excluded: [String]) -> Bool {
        if self == .allFiles { return true }
        if usesIndex {
            guard let path = WorkspacePaths.relative(entry.url, to: root) else { return false }
            return index?.includes(path, in: self) == true
        }
        if entry.isHidden { return false }
        if !entry.isDirectory { return true }
        let name = entry.url.lastPathComponent
        if case .project = self, excluded.contains(name) { return false }
        return !Self.toolFolders.contains(name)
    }

    public func directory(in root: URL) -> URL? {
        guard case .project(let path) = self, !path.isEmpty else { return root }
        let components = path.split(separator: "/", omittingEmptySubsequences: false)
        guard !path.contains("\\"), !path.contains(":"),
              components.allSatisfy({ !$0.isEmpty && $0 != ".." && $0 != "." }) else { return nil }
        let url = root.appendingPathComponent(path, isDirectory: true)
        var directory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: WorkspacePaths.display(url), isDirectory: &directory), directory.boolValue,
              WorkspacePaths.relative(url.resolvingSymlinksInPath(), to: root.resolvingSymlinksInPath()) != nil
        else { return nil }
        return url
    }

    public func title(workspace: String) -> String {
        switch self {
        case .workspace: workspace
        case .allFiles: "All Files"
        case .sources: "Sources"
        case .tests: "Tests"
        case .project(let path): "Project · " + (path.isEmpty ? workspace : path)
        }
    }
}

/// Build the filtered branches on the indexing queue, not during tree layout.
public struct ProjectTreeIndex: Sendable {
    public let projects: [String]
    private var sources: Set<String> = []
    private var tests: Set<String> = []

    private static let manifests: Set<String> = [
        "package.swift", "pom.xml", "build.gradle", "build.gradle.kts", "settings.gradle",
        "settings.gradle.kts", "cmakelists.txt", "meson.build", "makefile", "pyproject.toml",
        "setup.py", "requirements.txt", "pipfile", "package.json", "tsconfig.json", "jsconfig.json",
        "deno.json", "index.html"
    ]
    private static let testFolders: Set<String> = [
        "test", "tests", "__tests__", "spec", "specs", "androidtest", "uitests",
        "unittests", "integrationtests", "testfixtures", "e2e", "cypress"
    ]

    public init(_ index: WorkspaceFileIndex) {
        var roots = Set<String>()
        for entry in index.entries {
            let path = entry.relativePath
            let name = entry.name.lowercased()
            let directory = String(path.dropLast(entry.name.count).dropLast())
            if Self.manifests.contains(name) || name.hasSuffix(".csproj") || name.hasSuffix(".fsproj")
                || name.hasSuffix(".vcxproj") || name.hasSuffix(".vbproj") {
                roots.insert(directory)
            } else if name == "project.pbxproj", directory.lowercased().hasSuffix(".xcodeproj") {
                roots.insert(directory.split(separator: "/").dropLast().joined(separator: "/"))
            }
            let language = SourceLanguage(fileName: name)
            guard language != .plainText else { continue }
            if Self.isTest(path, language: language) {
                Self.insert(path, into: &tests)
            } else {
                Self.insert(path, into: &sources)
            }
        }
        projects = roots.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    private static func insert(_ path: String, into paths: inout Set<String>) {
        var part = path[...]
        while paths.insert(String(part)).inserted, let slash = part.lastIndex(of: "/") {
            part = part[..<slash]
        }
    }

    private static func isTest(_ path: String, language: SourceLanguage) -> Bool {
        let parts = path.split(separator: "/")
        if parts.dropLast().contains(where: {
            let name = $0.lowercased()
            return testFolders.contains(name) || name.hasSuffix(".tests") || name.hasSuffix(".test")
                || $0.hasSuffix("Tests") || $0.hasSuffix("Specs")
        }) { return true }
        guard let file = parts.last else { return false }
        let stem = (String(file) as NSString).deletingPathExtension
        let lower = stem.lowercased()
        if lower == "test" || lower == "tests" || lower.hasPrefix("test_") ||
            [".test", ".tests", ".spec", "_test", "_tests", "_spec", "-test", "-spec"].contains(where: lower.hasSuffix) {
            return true
        }
        if language == .python && lower == "conftest" { return true }
        return ["Test", "Tests", "Spec", "Specs"].contains(where: stem.hasSuffix) ||
            (stem.hasPrefix("Test") && stem.dropFirst(4).first?.isUppercase == true)
    }

    public func includes(_ path: String, in view: ProjectTreeView) -> Bool {
        switch view {
        case .tests: tests.contains(path)
        case .sources: sources.contains(path)
        default: true
        }
    }
}
