import Foundation

/// Ecosystem / build-system kind of a discovered project directory.
public enum ProjectKind: String, Codable, Equatable, Sendable {
    case csharp
    case fsharp
    case vb
    case cpp
    case swift
    case xcode
    case gradle
    case maven
    case python
    case node
    case meson
    case make
    case web
    case unknown

    /// Higher priority wins when multiple manifests exist in the same directory.
    var priority: Int {
        switch self {
        case .csharp, .fsharp, .vb: 100
        case .swift, .xcode: 95
        case .gradle, .maven: 90
        case .cpp: 85
        case .node: 80
        case .python: 75
        case .meson: 70
        case .make: 50
        case .web: 30
        case .unknown: 0
        }
    }
}

/// Metadata for one project root discovered inside the workspace.
public struct DiscoveredProject: Equatable, Sendable {
    public let path: String
    public let kind: ProjectKind
    public let isTest: Bool

    public init(path: String, kind: ProjectKind, isTest: Bool) {
        self.path = path
        self.kind = kind
        self.isTest = isTest
    }
}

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
        case .workspace: return workspace
        case .allFiles: return L("All Files")
        case .sources: return L("Sources")
        case .tests: return L("Tests")
        case .project(let path):
            if path.isEmpty { return L("\(workspace) (root)") }
            if path.caseInsensitiveCompare(workspace) == .orderedSame { return L("\(path) (root)") }
            return path
        }
    }
}

/// Build the filtered branches on the indexing queue, not during tree layout.
public struct ProjectTreeIndex: Sendable {
    public let projects: [String]
    public let projectInfos: [DiscoveredProject]
    private var sources: Set<String> = []
    private var tests: Set<String> = []

    private static let testFolders: Set<String> = [
        "test", "tests", "__tests__", "spec", "specs", "androidtest", "uitests",
        "unittests", "integrationtests", "testfixtures", "e2e", "cypress"
    ]

    public init(_ index: WorkspaceFileIndex) {
        var detected: [String: (kind: ProjectKind, isTest: Bool)] = [:]
        for entry in index.entries {
            let path = entry.relativePath
            let name = entry.name.lowercased()
            let directory = String(path.dropLast(entry.name.count).dropLast())

            var matchedDir: String?
            var matchedKind: ProjectKind?
            var manifestSuggestsTest = false

            if let kind = Self.kind(forManifest: name) {
                matchedDir = directory
                matchedKind = kind
                if kind == .csharp || kind == .fsharp || kind == .vb {
                    let manifestURL = index.root.appendingPathComponent(path)
                    manifestSuggestsTest = Self.dotnetProjectReferencesTestFramework(at: manifestURL)
                        || Self.isTestProjectName((entry.name as NSString).deletingPathExtension)
                }
            } else if name == "project.pbxproj", directory.lowercased().hasSuffix(".xcodeproj") {
                matchedDir = directory.split(separator: "/").dropLast().joined(separator: "/")
                matchedKind = .xcode
            }

            if let dir = matchedDir, let kind = matchedKind {
                let dirName = dir.isEmpty ? index.root.lastPathComponent : (dir as NSString).lastPathComponent
                let isTest = manifestSuggestsTest || Self.isTestProjectName(dirName)
                if let existing = detected[dir] {
                    let bestKind = kind.priority > existing.kind.priority ? kind : existing.kind
                    detected[dir] = (bestKind, existing.isTest || isTest)
                } else {
                    detected[dir] = (kind, isTest)
                }
            }

            let language = SourceLanguage(fileName: name)
            guard language != .plainText else { continue }
            if Self.isTest(path, language: language) {
                Self.insert(path, into: &tests)
            } else {
                Self.insert(path, into: &sources)
            }
        }
        let sortedPaths = detected.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        projects = sortedPaths
        projectInfos = sortedPaths.map { path in
            let info = detected[path]!
            return DiscoveredProject(path: path, kind: info.kind, isTest: info.isTest)
        }
    }

    public func projectInfo(for path: String) -> DiscoveredProject? {
        projectInfos.first { $0.path == path }
    }

    private static func kind(forManifest lowerName: String) -> ProjectKind? {
        if lowerName.hasSuffix(".csproj") { return .csharp }
        if lowerName.hasSuffix(".fsproj") { return .fsharp }
        if lowerName.hasSuffix(".vbproj") { return .vb }
        if lowerName.hasSuffix(".vcxproj") || lowerName == "cmakelists.txt" { return .cpp }
        switch lowerName {
        case "package.swift": return .swift
        case "pom.xml": return .maven
        case "build.gradle", "build.gradle.kts", "settings.gradle", "settings.gradle.kts": return .gradle
        case "meson.build": return .meson
        case "makefile": return .make
        case "pyproject.toml", "setup.py", "requirements.txt", "pipfile": return .python
        case "package.json", "tsconfig.json", "jsconfig.json", "deno.json": return .node
        case "index.html": return .web
        default: return nil
        }
    }

    private static func isTestProjectName(_ name: String) -> Bool {
        let lower = name.lowercased()
        return lower.hasSuffix(".tests") || lower.hasSuffix(".test")
            || lower.hasSuffix("tests") || lower.hasSuffix("specs")
            || lower.hasSuffix(".specs") || testFolders.contains(lower)
    }

    private static func dotnetProjectReferencesTestFramework(at url: URL) -> Bool {
        guard let values = try? url.resourceValues(forKeys: [.fileSizeKey]),
              (values.fileSize ?? 0) <= 512 * 1024,
              let data = try? Data(contentsOf: url),
              let text = String(data: data, encoding: .utf8)?.lowercased() else {
            return false
        }
        return text.contains("xunit")
            || text.contains("nunit")
            || text.contains("mstest")
            || text.contains("microsoft.net.test.sdk")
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
        return ["Test", L("Tests"), "Spec", "Specs"].contains(where: stem.hasSuffix) ||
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
