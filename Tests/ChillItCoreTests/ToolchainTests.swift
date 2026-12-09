@testable import ChillItCore
import Foundation
import Testing

struct ToolchainTests {
    private func temporaryFolder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("toolchain-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func touch(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileIOGate.write(Data(), to: url)
    }

    @Test
    func configuredSDKsLeadThePathAndSetHomes() throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let python = root.appendingPathComponent("py/bin/python3.12")
        let dotnet = root.appendingPathComponent("dotnet/dotnet" + Toolchain.exeSuffix)
        let jdk = root.appendingPathComponent("jdk", isDirectory: true)
        try touch(python)
        try touch(dotnet)
        try touch(jdk.appendingPathComponent("bin/java"))
        let sdks = SDKSettings(python: python.path, dotnet: dotnet.path, jdk: jdk.path, cmake: root.appendingPathComponent("missing").path)

        let env = Toolchain.environment(base: ["PATH": "/usr/bin"], sdks: sdks)
        let path = try #require(env["PATH"]).split(separator: Character(Toolchain.pathSeparator)).map(String.init)
        #expect(path == [python.deletingLastPathComponent(), dotnet.deletingLastPathComponent(),
                         jdk.appendingPathComponent("bin")].map(WorkspacePaths.display) + ["/usr/bin"])
        #expect(env["JAVA_HOME"] == WorkspacePaths.display(jdk))
        #expect(env["DOTNET_ROOT"] == WorkspacePaths.display(dotnet.deletingLastPathComponent()))
        #expect(Toolchain.override(for: "python3", sdks: sdks) == python)
        #expect(Toolchain.override(for: "cmake", sdks: sdks) == nil)

        let unchanged = Toolchain.environment(base: ["Path": "C:\\Windows"], sdks: SDKSettings())
        #expect(unchanged == ["Path": "C:\\Windows"])
    }

    @Test
    func sdkSettingsDecodeMissingKeysAsEmpty() {
        let settings = SDKSettings.load(from: Data(#"{"jdk":" /opt/jdk "}"#.utf8))
        #expect(settings == SDKSettings(jdk: "/opt/jdk"))
        #expect(SDKSettings.load(from: settings.encoded()) == settings)
        #expect(SDKSettings.load(from: Data("nope".utf8)) == SDKSettings())
    }

    @Test
    func findsBundleNextToTheExecutableOrInACheckout() {
        let executable = URL(fileURLWithPath: "/repo/.build/arm64-apple-macosx/debug", isDirectory: true)
        let locations = Toolchain.searchLocations(executableFolder: executable).map(\.path)
        #expect(locations.first == "/repo/.build/arm64-apple-macosx/debug/ChillItTools")
        #expect(locations.contains("/repo/.build/arm64-apple-macosx/Resources/ChillItTools"))
        #expect(locations.contains("/repo/Tools/" + Toolchain.platformID))
    }

    @Test
    func buildsCommandsForBundledTools() throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(Toolchain.pyrightCommand(in: root) == nil)
        #if os(Windows)
        try touch(root.appendingPathComponent("node/node.exe"))
        #else
        try touch(root.appendingPathComponent("node/bin/node"))
        #endif
        try touch(root.appendingPathComponent("pyright/langserver.index.js"))
        try touch(root.appendingPathComponent("jre/bin/java" + Toolchain.exeSuffix))
        try touch(root.appendingPathComponent("jre-kotlin/bin/java" + Toolchain.exeSuffix))
        try touch(root.appendingPathComponent("kotlin-language-server/lib/server.jar"))
        try touch(root.appendingPathComponent("jdtls/plugins/org.eclipse.equinox.launcher_1.7.0.jar"))
        #if os(macOS)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("jdtls/config_mac"), withIntermediateDirectories: true)
        #elseif os(Windows)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("jdtls/config_win"), withIntermediateDirectories: true)
        #else
        try FileManager.default.createDirectory(at: root.appendingPathComponent("jdtls/config_linux"), withIntermediateDirectories: true)
        #endif

        let pyright = try #require(Toolchain.pyrightCommand(in: root))
        #expect(pyright.last == "--stdio")
        #expect(pyright[1].hasSuffix("langserver.index.js"))

        let kotlin = try #require(Toolchain.kotlinServerCommand(in: root))
        #expect(kotlin.first?.contains("jre-kotlin") == true)
        #expect(kotlin.last == "org.javacs.kt.MainKt")

        let data = root.appendingPathComponent("data", isDirectory: true)
        let jdtls = try #require(Toolchain.jdtlsCommand(data: data, in: root))
        #expect(jdtls.contains { $0.hasSuffix("org.eclipse.equinox.launcher_1.7.0.jar") })
        #expect(jdtls.contains { $0.hasPrefix("-Dosgi.sharedConfiguration.area=") })
        #expect(jdtls.last == WorkspacePaths.display(data.appendingPathComponent("workspace", isDirectory: true)))
    }

    @Test
    func workspaceDataFoldersAreStablePerProject() {
        let first = Toolchain.workspaceData(tool: "JDT LS", root: URL(fileURLWithPath: "/work/App", isDirectory: true))
        let again = Toolchain.workspaceData(tool: "JDT LS", root: URL(fileURLWithPath: "/work/App", isDirectory: true))
        let other = Toolchain.workspaceData(tool: "JDT LS", root: URL(fileURLWithPath: "/other/App", isDirectory: true))
        #expect(first == again)
        #expect(first != other)
        #expect(first.lastPathComponent.hasPrefix("App-"))
        #expect(Toolchain.stableHash("abc") == "e71fa2190541574b")
    }

    @Test
    func prefersTheLoginShellPath() {
        let separator = Toolchain.pathSeparator
        let merged = Toolchain.mergePath(primary: ["/opt/homebrew/bin", "/usr/bin"].joined(separator: separator),
                                         fallback: ["/usr/bin", "/bin"].joined(separator: separator))
        #expect(merged == ["/opt/homebrew/bin", "/usr/bin", "/bin"].joined(separator: separator))
        #expect(Toolchain.parseShellPath("motd\n__CHILLIT_PATH__/a:/b__CHILLIT_END__") == "/a:/b")
        #expect(Toolchain.parseShellPath("no marker") == nil)
        let env = Toolchain.environment(base: ["PATH": "/usr/bin"], sdks: SDKSettings(), shellPath: "/opt/homebrew/bin")
        #expect(env["PATH"] == ["/opt/homebrew/bin", "/usr/bin"].joined(separator: separator))
    }
}
