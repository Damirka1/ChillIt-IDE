@testable import ChillItCore
import Foundation
import Testing

struct DebugPreparationTests {
    @Test(.enabled(if: ProcessRunner.locate("cmake") != nil && ProcessRunner.locate("clang++") != nil))
    func buildsAndRunsCMakeExecutableFromCodemodel() throws {
        let parent = FileManager.default.temporaryDirectory.appendingPathComponent("native-debug-\(UUID())")
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: parent) }
        let root = try ProjectTemplate.cppCMake.create(name: "Fixture", in: parent)
        let config = try #require(RunConfigurations.detect(in: root).first { $0.name == "cmake run" })
        let launch = try DebugPreparation.prepare(config)
        #expect(launch.adapter == .lldb)
        #expect(launch.program.deletingPathExtension().lastPathComponent == "Fixture")
        let result = try ProcessRunner.run(launch.program.path, [], in: root)
        #expect(result.succeeded)
        #expect(result.stdoutText.contains("Fixture"))
    }

    @Test
    func configuresManagedLaunchAndLocalJVMJoin() {
        let root = URL(fileURLWithPath: "/tmp/work")
        let assembly = root.appendingPathComponent("bin/Debug/net10.0/App.dll")
        let dotnet = DebugLaunch(adapter: .netcoredbg, program: assembly, directory: root)
        #expect(dotnet.launchArguments["type"] == "coreclr")
        #expect(dotnet.launchArguments["request"] == "launch")
        #expect(dotnet.launchArguments["program"]?.stringValue?.hasSuffix("App.dll") == true)
        let java = DebugLaunch(adapter: .java, program: root, directory: root).jvmAttachArguments(port: 37_001)
        #expect(java["request"] == "attach")
        #expect(java["hostName"] == "127.0.0.1")
        #expect(java["port"] == 37_001)
        #expect(java["sourcePaths"]?.arrayValue?.count == 2)
        #expect(GradleDebugRuntime.jdwpPort(in: "Listening for transport dt_socket at address: 37001\r") == 37_001)
        #expect(GradleDebugRuntime.jdwpPort(in: "Listening for transport dt_socket at address: 90000") == nil)
    }
}
