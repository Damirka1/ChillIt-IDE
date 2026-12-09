import ChillItCore
import Foundation
import Testing

struct ProjectEcosystemTests {
    private func makeTempFolder(_ files: [String]) throws -> URL {
        let root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("ecosystem-" + UUID().uuidString)
        let fm = FileManager.default
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        for relative in files {
            let url = root.appendingPathComponent(relative)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            if relative.hasSuffix("/") {
                try fm.createDirectory(at: url, withIntermediateDirectories: true)
            } else {
                try Data().write(to: url)
            }
        }
        return root
    }

    @Test
    func detectsDotnetProjectsForNuGet() throws {
        for marker in ["App.csproj", "Solution.sln", "Solution.slnx", "Lib.fsproj", "src/App.csproj"] {
            let root = try makeTempFolder([marker])
            defer { try? FileManager.default.removeItem(at: root) }
            let eco = ProjectEcosystem.detect(in: root)
            #expect(eco.usesNuGet)
            #expect(eco.contains(.dotnet))
        }
    }

    @Test
    func hidesNuGetInNonDotnetProjects() throws {
        let root = try makeTempFolder(["Package.swift", "Sources/main.swift"])
        defer { try? FileManager.default.removeItem(at: root) }
        let eco = ProjectEcosystem.detect(in: root)
        #expect(eco.contains(.swift))
        #expect(!eco.usesNuGet)
    }

    @Test
    func detectsGitGradleCMakeAndPython() throws {
        let root = try makeTempFolder([".git/", "build.gradle.kts", "CMakeLists.txt", "pyproject.toml"])
        defer { try? FileManager.default.removeItem(at: root) }
        let eco = ProjectEcosystem.detect(in: root)
        #expect(eco.usesGit)
        #expect(eco.contains(.gradle))
        #expect(eco.contains(.cmake))
        #expect(eco.contains(.python))
        #expect(!eco.usesNuGet)
    }

    @Test
    func nilFolderReturnsEmptyEcosystem() {
        let eco = ProjectEcosystem.detect(in: nil)
        #expect(eco.isEmpty)
        #expect(!eco.usesNuGet)
        #expect(!eco.usesGit)
    }
}
