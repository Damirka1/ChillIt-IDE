@testable import ChillItCore
import Foundation
import Testing

struct CustomRunConfigurationKindTests {
    private let root = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("kinds-\(UUID().uuidString)")

    @Test
    func readsConfigurationsSavedBeforeTypesExisted() throws {
        let json = #"[{"id":"6B1E3E5A-3C0A-4C55-9A57-1F1B0E2E9F11","name":"Dev","command":"swift","arguments":["run"],"workingDirectory":"","environment":{}}]"#
        let decoded = try JSONDecoder().decode([CustomRunConfiguration].self, from: Data(json.utf8))
        #expect(decoded.first?.kind == .shell)
        #expect(decoded.first?.toRunConfiguration(in: root).command == ["swift", "run"])
    }

    @Test
    func buildsDotnetCommands() {
        let project = CustomRunConfiguration(name: "API", kind: .dotnetProject, arguments: ["--seed"],
                                             target: "Api/Api.csproj", framework: "net10.0")
        let run = project.toRunConfiguration(in: root)
        #expect(run.kind == .dotnet)
        #expect(run.command == ["dotnet", "run", "--project", "Api/Api.csproj", "--framework", "net10.0",
                                "--no-launch-profile", "--", "--seed"])
        #expect(DebugPreparation.supports(run))

        let profile = CustomRunConfiguration(name: "API https", kind: .dotnetLaunchProfile,
                                             target: "Api/Api.csproj", profile: "https")
        #expect(profile.toRunConfiguration(in: root).command == ["dotnet", "run", "--project", "Api/Api.csproj",
                                                                 "--launch-profile", "https"])
        #expect(CustomRunConfiguration(name: "x", kind: .dotnetLaunchProfile, target: "a.csproj").problem != nil)
    }

    @Test
    func buildsNpmCommandsInThePackageFolder() throws {
        let web = root.appendingPathComponent("web")
        try FileManager.default.createDirectory(at: web, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileIOGate.write(Data(), to: web.appendingPathComponent("pnpm-lock.yaml"))
        let config = CustomRunConfiguration(name: "dev", kind: .npm, arguments: ["--port", "4000"],
                                            target: "web/package.json", profile: "dev")
        let run = config.toRunConfiguration(in: root)
        #expect(run.kind == .npm)
        #expect(run.command == ["pnpm", "run", "dev", "--", "--port", "4000"])
        #expect(run.directory.lastPathComponent == "web")
        var npm = config
        npm.packageManager = "npm"
        #expect(npm.toRunConfiguration(in: root).command.first == "npm")
    }

    @Test
    func readsPackageScriptsInFileOrder() throws {
        let json = #"{"name":"site","scripts":{"start":"ng serve","build":"ng build","test":"ng test"},"devDependencies":{"tailwindcss":"^4"}}"#
        let info = try #require(NpmPackage.parse(Data(json.utf8)))
        #expect(info.name == "site")
        #expect(info.scripts == ["start", "build", "test"])
        #expect(info.dependencies.contains("tailwindcss"))
    }
}
