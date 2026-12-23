import Foundation

/// Detected build systems and ecosystems in a workspace folder, used to show
/// context-specific tool panels (such as NuGet or Git) only where they apply.
public struct ProjectEcosystem: OptionSet, Sendable, Equatable, Hashable {
    public let rawValue: UInt

    public init(rawValue: UInt) {
        self.rawValue = rawValue
    }

    public static let dotnet = ProjectEcosystem(rawValue: 1 << 0)
    public static let swift  = ProjectEcosystem(rawValue: 1 << 1)
    public static let gradle = ProjectEcosystem(rawValue: 1 << 2)
    public static let cmake  = ProjectEcosystem(rawValue: 1 << 3)
    public static let python = ProjectEcosystem(rawValue: 1 << 4)
    public static let git    = ProjectEcosystem(rawValue: 1 << 5)

    /// True when the project uses .NET (C#/F#), so NuGet package management is relevant.
    public var usesNuGet: Bool { contains(.dotnet) }

    /// True when the folder is inside a Git repository.
    public var usesGit: Bool { contains(.git) }

    /// Inspects `folder` (its root and immediate non-hidden child folders) to detect ecosystems.
    public static func detect(in folder: URL?) -> ProjectEcosystem {
        guard let folder else { return [] }
        let fm = FileManager.default
        var detected: ProjectEcosystem = []

        if hasGitRepository(at: folder, fileManager: fm) {
            detected.insert(.git)
        }

        let rootEntries = (try? fm.contentsOfDirectory(atPath: folder.path)) ?? []
        inspect(entries: rootEntries, into: &detected)

        // Check one directory level down for nested project files (e.g. src/App/App.csproj)
        // while skipping build/cache folders.
        let skipped = WorkspaceFileIndex.skippedFolders
        for name in rootEntries where !name.hasPrefix(".") && !skipped.contains(name) {
            let child = folder.appendingPathComponent(name)
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: child.path, isDirectory: &isDir), isDir.boolValue else { continue }
            if let subEntries = try? fm.contentsOfDirectory(atPath: child.path) {
                inspect(entries: subEntries, into: &detected)
            }
        }

        return detected
    }

    private static func inspect(entries: [String], into result: inout ProjectEcosystem) {
        for name in entries {
            let lower = name.lowercased()
            if lower.hasSuffix(".csproj") || lower.hasSuffix(".sln") || lower.hasSuffix(".slnx")
                || lower.hasSuffix(".fsproj") || lower == "directory.packages.props" {
                result.insert(.dotnet)
            }
            if lower == "package.swift" || lower.hasSuffix(".xcodeproj") || lower.hasSuffix(".xcworkspace") {
                result.insert(.swift)
            }
            if lower == "build.gradle" || lower == "build.gradle.kts"
                || lower == "settings.gradle" || lower == "settings.gradle.kts" {
                result.insert(.gradle)
            }
            if lower == "cmakelists.txt" {
                result.insert(.cmake)
            }
            if lower == "pyproject.toml" || lower == "requirements.txt"
                || lower == "setup.py" || lower.hasSuffix(".py") {
                result.insert(.python)
            }
        }
    }

    private static func hasGitRepository(at folder: URL, fileManager fm: FileManager) -> Bool {
        var current = folder.standardizedFileURL
        while true {
            if fm.fileExists(atPath: current.appendingPathComponent(".git").path) {
                return true
            }
            let parent = current.deletingLastPathComponent()
            // Above the root a folder URL goes on as "/..", "/../..".
            if parent.path.count >= current.path.count { return false }
            current = parent
        }
    }
}
