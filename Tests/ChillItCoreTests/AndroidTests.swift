@testable import ChillItCore
import Foundation
import Synchronization
import Testing

struct AndroidTests {
    private func folder(_ files: [String: String]) throws -> URL {
        let root = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("android-" + UUID().uuidString).standardizedFileURL
        for (path, text) in files {
            let file = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: file)
        }
        return root
    }

    @Test(arguments: [
        (#"plugins { id("com.android.application") version "9.1.0" }"#, true),
        ("    id 'com.android.application'", true),
        ("apply plugin: 'com.android.application'", true),
        (#"apply(plugin = "com.android.application")"#, true),
        ("    alias(libs.plugins.android.application)", true),
        ("    alias(libs.plugins.androidApplication)", true),
        ("    alias(libs.plugins.nowinandroid.android.application)", true),
        ("    alias(libs.plugins.android.application) apply false", false),
        (#"    id("com.android.application") version "8.1" apply false"#, false),
        (#"    // id("com.android.application")"#, false),
        ("    alias(libs.plugins.android.library)", false),
        (#"        id = "nowinandroid.android.application""#, false),
        (#"    id("application")"#, false)
    ])
    func recognizesApplicationModules(script: String, expected: Bool) {
        #expect(AndroidModule.isApplication(buildScript: "\n" + script + "\n") == expected)
    }

    @Test func findsModulesInNestedProjects() throws {
        let app = #"plugins { id("com.android.application") }"#
        let root = try folder([
            "android/settings.gradle.kts": "rootProject.name = \"Shop\"\ninclude(\":app\", \":wear\")",
            "android/build.gradle.kts": "plugins { alias(libs.plugins.android.application) apply false }",
            "android/app/build.gradle.kts": app,
            "android/features/wear/build.gradle.kts": app,
            "single/settings.gradle": "rootProject.name = 'Solo'",
            "single/build.gradle": "apply plugin: 'com.android.application'"
        ])
        defer { try? FileManager.default.removeItem(at: root) }
        let scripts = ["android/build.gradle.kts", "android/app/build.gradle.kts", "android/features/wear/build.gradle.kts", "single/build.gradle"]
        let modules = AndroidModule.find(buildScripts: scripts.map(root.appendingPathComponent), workspace: root)
        #expect(modules.map(\.name) == ["app", "wear", "Solo"])
        #expect(modules.map(\.assembleTask) == [":app:assembleDebug", ":features:wear:assembleDebug", ":assembleDebug"])
        #expect(modules.map(\.gradleRoot.lastPathComponent) == ["android", "android", "single"])
        #expect(AndroidModule.runConfigurations(for: modules, in: root).map(\.name) == ["app (Android)", "wear (Android)", "Solo (Android)"])
    }

    @Test func sameModuleNamesGetTheirFolder() throws {
        let app = "apply plugin: 'com.android.application'"
        let root = try folder(["one/settings.gradle": "", "one/app/build.gradle": app, "two/settings.gradle": "", "two/app/build.gradle": app])
        defer { try? FileManager.default.removeItem(at: root) }
        let modules = AndroidModule.find(buildScripts: ["one/app/build.gradle", "two/app/build.gradle"].map(root.appendingPathComponent), workspace: root)
        #expect(AndroidModule.runConfigurations(for: modules, in: root).map(\.name) == ["one/app (Android)", "two/app (Android)"])
    }

    @Test func androidAppsReplaceGradleRunInTheirOwnFolder() throws {
        let root = try folder(["settings.gradle": "", "app/build.gradle": "apply plugin: 'com.android.application'"])
        defer { try? FileManager.default.removeItem(at: root) }
        let android = AndroidModule.find(buildScripts: [root.appendingPathComponent("app/build.gradle")], workspace: root).map { $0.runConfiguration(named: $0.name) }
        let merged = RunConfigurations.merge(android: android, detected: RunConfigurations.detect(in: root), in: root)
        #expect(merged.map(\.name) == ["app (Android)", "gradle build"])
        // In a larger workspace the app is one of many.
        let parent = root.deletingLastPathComponent()
        let swift = RunConfiguration(name: "swift run", kind: .swiftPackage, command: ["swift", "run"], directory: parent)
        #expect(RunConfigurations.merge(android: android, detected: [swift], in: parent).map(\.name) == ["swift run", "app (Android)"])
    }

    @Test func readsDevices() {
        let output = """
        * daemon not running; starting now at tcp:5037
        List of devices attached
        emulator-5554          device product:sdk_gphone64_arm64 model:sdk_gphone64_arm64 device:emu64a transport_id:1
        R5CT10ABCDE            device usb:1-1 product:a52q model:SM_A525F device:a52q transport_id:2
        0A041FDD4003AB         unauthorized usb:1-2 transport_id:3

        """
        let devices = AndroidDevice.parse(devices: output) { $0 == "emulator-5554" ? "Medium_Phone" : nil }
        #expect(devices.map(\.title) == ["Medium Phone", "SM A525F", "0A041FDD4003AB"])
        #expect(devices.map(\.state) == [.ready, .ready, .unauthorized])
        let all = AndroidDevice.merge(devices, avds: ["Medium_Phone", "Tablet"])
        #expect(all.map(\.id) == ["device:R5CT10ABCDE", "device:0A041FDD4003AB", "avd:Medium_Phone", "avd:Tablet"])

        #expect(AndroidDevice.choose("avd:Tablet", from: all)?.title == "Tablet")
        #expect(AndroidDevice.choose("device:gone", from: all)?.title == "SM A525F")
        #expect(AndroidDevice.choose(nil, from: AndroidDevice.merge([], avds: ["Tablet"]))?.state == .off)
        #expect(AndroidDevice.choose(nil, from: []) == nil)
        #expect(AndroidDevice.parse(avdName: "Medium_Phone\r\nOK\r\n") == "Medium_Phone")
        #expect(AndroidDevice.parse(avds: "INFO    | Storing crashdata in: /tmp/x\nMedium_Phone\nPixel_9.1\n") == ["Medium_Phone", "Pixel_9.1"])
    }

    @Test func picksThePackageForTheDevice() throws {
        let plain = #"{"applicationId":"com.a.b","variantName":"debug","elements":[{"filters":[],"outputFile":"app-debug.apk"}]}"#
        let split = """
        {"applicationId":"com.a.b","variantName":"freeDebug","elements":[
          {"filters":[{"filterType":"ABI","value":"x86_64"}],"outputFile":"x86.apk"},
          {"filters":[{"filterType":"ABI","value":"arm64-v8a"}],"outputFile":"arm.apk"}]}
        """
        let release = #"{"applicationId":"com.a.b","variantName":"release","elements":[]}"#
        let root = try folder(["build/outputs/apk/debug/output-metadata.json": plain,
                               "build/outputs/apk/free/debug/output-metadata.json": split,
                               "build/outputs/apk/release/output-metadata.json": release])
        defer { try? FileManager.default.removeItem(at: root) }
        let packages = AndroidPackage.debugPackages(of: root)
        #expect(packages.map(\.variant) == ["debug", "freeDebug"])
        #expect(packages[0].file(for: ["arm64-v8a"])?.lastPathComponent == "app-debug.apk")
        #expect(packages[1].file(for: ["arm64-v8a", "armeabi-v7a"])?.lastPathComponent == "arm.apk")
        #expect(packages[1].file(for: ["armeabi-v7a"]) == nil)
    }

    @Test func locatesTheSDK() throws {
        let adb = "platform-tools/adb" + Toolchain.exeSuffix
        let root = try folder(["chosen/" + adb: "", "project/sdk/" + adb: "", "env/" + adb: "", "project/empty.txt": ""])
        defer { try? FileManager.default.removeItem(at: root) }
        let project = root.appendingPathComponent("project")
        let escaped = project.appendingPathComponent("sdk").path.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: ":", with: "\\:")
        try Data("# comment\nsdk.dir=\(escaped)\n".utf8).write(to: project.appendingPathComponent("local.properties"))
        let env = ["ANDROID_HOME": root.appendingPathComponent("env").path]
        func found(_ settings: SDKSettings, _ project: URL?, _ env: [String: String]) -> String? {
            AndroidSDK.locate(project: project, settings: settings, environment: env, home: root)?.root.lastPathComponent
        }
        #expect(found(SDKSettings(android: root.appendingPathComponent("chosen").path), project, env) == "chosen")
        #expect(found(SDKSettings(), project, env) == "sdk")
        #expect(found(SDKSettings(), nil, env) == "env")
        #expect(found(SDKSettings(), nil, [:]) == nil)
        #expect(AndroidSDK.sdkPath(inLocalProperties: #"sdk.dir=C\:\\Users\\me\\Android\\Sdk"#) == #"C:\Users\me\Android\Sdk"#)
    }

    @Test func gradleGetsTheSDKAndAUsableJava() {
        let sdk = AndroidSDK(root: URL(fileURLWithPath: "/sdk"))
        let studio = URL(fileURLWithPath: "/studio/jbr")
        let env = sdk.environment(base: ["ANDROID_SDK_ROOT": "/old"], studioJDK: studio)
        #expect(env["ANDROID_HOME"] == env["ANDROID_SDK_ROOT"])
        #expect(env["JAVA_HOME"] == WorkspacePaths.display(studio))
        #expect(sdk.environment(base: ["JAVA_HOME": "/mine"], studioJDK: studio)["JAVA_HOME"] == "/mine")
    }

    @Test func explainsAnswersFromTheDevice() {
        let resolved = "priority=0 preferredOrder=0 match=0x108000 specificIndex=-1 isDefault=false\ncom.a.b/.MainActivity\n"
        #expect(AndroidRun.launchActivity(resolved, applicationID: "com.a.b") == "com.a.b/.MainActivity")
        #expect(AndroidRun.launchActivity("No activity found\n", applicationID: "com.a.b") == nil)
        #expect(AndroidRun.installProblem("Performing Streamed Install\nSuccess\n", applicationID: "a") == nil)
        #expect(AndroidRun.installProblem("Failure [INSTALL_FAILED_UPDATE_INCOMPATIBLE: x]", applicationID: "com.a.b")?.contains("another key") == true)
        #expect(AndroidRun.installProblem("adb: boom", applicationID: "a")?.contains("boom") == true)
    }

    /// Runs the project at CHILLIT_ANDROID_PROJECT on a real device or emulator and stops it when
    /// its log shows CHILLIT_ANDROID_EXPECT.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["CHILLIT_ANDROID_PROJECT"] != nil), .timeLimit(.minutes(10)))
    func runsARealProject() throws {
        let env = ProcessInfo.processInfo.environment
        let root = URL(fileURLWithPath: try #require(env["CHILLIT_ANDROID_PROJECT"]))
        let scripts = ["build.gradle", "build.gradle.kts", "app/build.gradle", "app/build.gradle.kts"].map(root.appendingPathComponent)
        let module = try #require(AndroidModule.find(buildScripts: scripts, workspace: root).first)
        let log = Mutex("")
        let ended = Mutex<String??>(nil)
        let run = AndroidRun(module.runConfiguration(named: module.name), deviceID: env["CHILLIT_ANDROID_DEVICE"]) { event in
            switch event {
            case .output(let text):
                print(text, terminator: "")
                log.withLock { $0 += text }
            case .launched, .debuggable: break
            case .ended(let failure): ended.withLock { $0 = .some(failure) }
            }
        }
        run.start()
        let expected = env["CHILLIT_ANDROID_EXPECT"] ?? "Starting "
        while !log.withLock({ $0.contains(expected) }), ended.withLock({ $0 == nil }) { Thread.sleep(forTimeInterval: 0.2) }
        let failure = ended.withLock { $0 } ?? nil
        #expect(failure == nil)
        #expect(log.withLock { $0.contains(expected) })
        run.stop()
    }
}
