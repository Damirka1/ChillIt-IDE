@testable import ChillItCore
import Foundation
import Testing

struct ProjectTreeTests {
    private func fixture(_ paths: [String]) throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        for path in paths {
            let file = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data().write(to: file)
        }
        return root
    }

    @Test func discoversProjectsAndKeepsAncestorFolders() throws {
        let root = try fixture([
            "Package.swift", "Sources/App/Main.swift", "Tests/AppTests/Run.swift",
            "backend/Time Keeping/App.csproj", "backend/Time Keeping/Sync.cs", "backend/Time Keeping/obj/Temp.cs",
            "backend/Time Keeping.Tests/App.Tests.csproj", "backend/Time Keeping.Tests/Sync.cs",
            "mobile/build.gradle.kts", "mobile/src/main/Main.kt", "mobile/src/androidTest/Smoke.kt",
            "java/pom.xml", "java/src/test/Api.java", "native/CMakeLists.txt", "native/main.cpp",
            "python/pyproject.toml", "python/requirements.txt", "python/test_app.py", "python/app.py",
            "web/package.json", "web/tsconfig.json", "web/src/index.ts", "web/src/view.spec.ts",
            "web/node_modules/other/package.json", "apple/App.xcodeproj/project.pbxproj",
            "docs/index.html", "docs/style.css", "docs/logo.png"
        ])
        defer { try? FileManager.default.removeItem(at: root) }
        let index = ProjectTreeIndex(.build(root: root))
        #expect(Set(index.projects) == ["", "backend/Time Keeping", "backend/Time Keeping.Tests",
                                        "mobile", "java", "native", "python", "web", "apple", "docs"])
        #expect(index.projects.count == 10)
        for path in ["Tests", "Tests/AppTests", "Tests/AppTests/Run.swift", "backend/Time Keeping.Tests/Sync.cs",
                     "mobile/src/androidTest/Smoke.kt", "java/src/test/Api.java", "python/test_app.py", "web/src/view.spec.ts"] {
            #expect(index.includes(path, in: .tests))
            #expect(!index.includes(path, in: .sources))
        }
        for path in ["Sources/App/Main.swift", "native/main.cpp", "backend/Time Keeping/Sync.cs",
                     "web/src/index.ts", "python/app.py", "mobile/src/main/Main.kt", "docs/style.css"] {
            #expect(index.includes(path, in: .sources))
            #expect(!index.includes(path, in: .tests))
        }
        #expect(index.includes("web/src", in: .sources))
        #expect(index.includes("web/src", in: .tests))
        #expect(!index.includes("backend/Time Keeping/obj", in: .sources))
        #expect(!index.includes("docs/logo.png", in: .sources))

        // Verify ProjectKind and isTest classification.
        #expect(index.projectInfo(for: "") == DiscoveredProject(path: "", kind: .swift, isTest: false))
        #expect(index.projectInfo(for: "backend/Time Keeping") == DiscoveredProject(path: "backend/Time Keeping", kind: .csharp, isTest: false))
        #expect(index.projectInfo(for: "backend/Time Keeping.Tests") == DiscoveredProject(path: "backend/Time Keeping.Tests", kind: .csharp, isTest: true))
        #expect(index.projectInfo(for: "mobile")?.kind == .gradle)
        #expect(index.projectInfo(for: "java")?.kind == .maven)
        #expect(index.projectInfo(for: "native")?.kind == .cpp)
        #expect(index.projectInfo(for: "python")?.kind == .python)
        #expect(index.projectInfo(for: "web")?.kind == .node)
        #expect(index.projectInfo(for: "apple")?.kind == .xcode)
        #expect(index.projectInfo(for: "docs")?.kind == .web)
    }

    @Test func detectsTestCsprojByPackageReferenceAndFormatsTitlesWithoutProjectPrefix() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let appDir = root.appendingPathComponent("TimeKeeping", isDirectory: true)
        let qaDir = root.appendingPathComponent("QualityCheck", isDirectory: true)
        try FileManager.default.createDirectory(at: appDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: qaDir, withIntermediateDirectories: true)
        try "<Project Sdk=\"Microsoft.NET.Sdk\"></Project>".write(
            to: appDir.appendingPathComponent("TimeKeeping.csproj"), atomically: false, encoding: .utf8
        )
        try "<Project Sdk=\"Microsoft.NET.Sdk\"><ItemGroup><PackageReference Include=\"xunit\" Version=\"2.9.0\" /></ItemGroup></Project>".write(
            to: qaDir.appendingPathComponent("QualityCheck.csproj"), atomically: false, encoding: .utf8
        )
        let index = ProjectTreeIndex(.build(root: root))
        #expect(index.projectInfo(for: "TimeKeeping") == DiscoveredProject(path: "TimeKeeping", kind: .csharp, isTest: false))
        #expect(index.projectInfo(for: "QualityCheck") == DiscoveredProject(path: "QualityCheck", kind: .csharp, isTest: true))

        // No "Project · " prefix; root / same-name project disambiguated with "(root)".
        #expect(ProjectTreeView.project("").title(workspace: "TimeKeeping") == "TimeKeeping (root)")
        #expect(ProjectTreeView.project("TimeKeeping").title(workspace: "TimeKeeping") == "TimeKeeping (root)")
        #expect(ProjectTreeView.project("TimeKeeping.Tests").title(workspace: "TimeKeeping") == "TimeKeeping.Tests")
    }

    @Test func allFilesAndFilteredViewsUseTheSameListing() throws {
        let root = try fixture([".git/config", "bin/app.dll", "obj/a.cs", "App/Model.cs", "Tests/ModelTests.cs", ".env"])
        defer { try? FileManager.default.removeItem(at: root) }
        guard case .directory(let folder, let entries) = try WorkspaceFiles.open(root, includeHidden: true) else {
            Issue.record("Missing fixture directory")
            return
        }
        let index = ProjectTreeIndex(.build(root: folder))
        func visible(_ view: ProjectTreeView) -> Set<String> {
            Set(entries.filter { view.shows($0, root: folder, index: index, excluded: ["bin", "obj"]) }
                .map { $0.url.lastPathComponent })
        }
        #expect(visible(.allFiles) == [".git", "bin", "obj", "App", "Tests", ".env"])
        #expect(!visible(.workspace).contains(".git"))
        #expect(visible(.workspace).contains("bin"))
        #expect(!visible(.project("")).contains("obj"))
        #expect(visible(.tests) == ["Tests"])
        #expect(visible(.sources) == ["App"])
    }

    @Test func projectScopeStaysInsideWorkspace() throws {
        let root = try fixture(["src/Мой проект/main.py"])
        defer { try? FileManager.default.removeItem(at: root) }
        let view = ProjectTreeView.project("src/Мой проект")
        let folder = try #require(view.directory(in: root))
        #expect(folder.lastPathComponent == "Мой проект")
        #expect(ProjectTreeView.workspace.directory(in: root) == root)
        for path in ["..", "src/..", "missing", "/src", "src\\..", "src/Мой проект/main.py", "C:/"] {
            #expect(ProjectTreeView.project(path).directory(in: root) == nil)
        }
    }

    @Test func restoresIndependentViewsAndReadsOldSessions() throws {
        var store = ProjectStateStore()
        store.set(ProjectState(treeView: .project("src/App")), for: "/workspace/A")
        store.set(ProjectState(treeView: .tests), for: "/workspace/B")
        let restored = ProjectStateStore.load(from: store.encoded())
        #expect(restored.state(for: "/workspace/A")?.treeView == .project("src/App"))
        #expect(restored.state(for: "/workspace/B")?.treeView == .tests)
        for json in [#"{"runConfiguration":"A"}"#, #"{"runConfiguration":"A","treeView":"future"}"#] {
            let state = try JSONDecoder().decode(ProjectState.self, from: Data(json.utf8))
            #expect(state.treeView == .workspace)
            #expect(state.runConfiguration == "A")
        }
    }
}
