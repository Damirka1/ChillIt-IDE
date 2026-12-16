import Foundation

/// New Project wizard templates: each writes a minimal project its ecosystem's
/// own tools open and build (swift build, python, dotnet, cmake, gradle).
public enum ProjectTemplate: String, CaseIterable, Sendable {
    case swiftPackage, python, csharpConsole, cppCMake, kotlinGradle, javaGradle, xcodeMacApp, react, angular, vanillaTS, empty

    /// Templates offered on this platform: Xcode projects need Xcode, so macOS only.
    public static var available: [ProjectTemplate] {
        #if os(macOS)
        allCases
        #else
        allCases.filter { $0 != .xcodeMacApp }
        #endif
    }

    public var title: String {
        switch self {
        case .swiftPackage: L("Swift Package")
        case .python: "Python"
        case .csharpConsole: "C# Console (.NET)"
        case .cppCMake: "C++ (CMake)"
        case .kotlinGradle: "Kotlin (Gradle)"
        case .javaGradle: "Java (Gradle)"
        case .xcodeMacApp: "macOS App (Xcode)"
        case .react: "React (Vite)"
        case .angular: "Angular"
        case .vanillaTS: "Vanilla TypeScript (Vite)"
        case .empty: L("Empty Project")
        }
    }

    public var summary: String {
        switch self {
        case .swiftPackage: L("Executable package with Package.swift")
        case .python: L("pyproject.toml with a src layout and main.py")
        case .csharpConsole: L("SDK-style console app in a .slnx solution")
        case .cppCMake: L("CMakeLists.txt and src/main.cpp")
        case .kotlinGradle: L("JVM application with the Kotlin plugin")
        case .javaGradle: L("JVM application with the application plugin")
        case .xcodeMacApp: L("SwiftUI app in an .xcodeproj")
        case .react: L("Vite app with React and TypeScript")
        case .angular: L("Application generated with Angular CLI")
        case .vanillaTS: L("Vite app with TypeScript")
        case .empty: L("Just a folder; add files from the Project tree")
        }
    }

    public enum Failure: LocalizedError, Equatable {
        case invalidName
        case folderNotEmpty(String)

        public var errorDescription: String? {
            switch self {
            case .invalidName: L("Use letters, digits, '-' or '_', starting with a letter.")
            case .folderNotEmpty(let path): L("\(path) already exists and is not empty.")
            }
        }
    }

    public static func isValidName(_ name: String) -> Bool {
        guard let first = name.first, first.isLetter, first.isASCII, name.count <= 64 else { return false }
        return name.allSatisfy { ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") && $0.isASCII }
    }

    /// An identifier form of the name for code (module, package, class).
    static func identifier(_ name: String) -> String {
        var result = name.replacingOccurrences(of: "-", with: "_")
        if let first = result.first, !first.isLetter { result = "App" + result }
        return result
    }

    /// Creates `location/name` with the template's files; refuses a non-empty folder.
    @discardableResult
    public func create(name: String, in location: URL) throws -> URL {
        guard Self.isValidName(name) else { throw Failure.invalidName }
        let root = location.appendingPathComponent(name)
        let fm = FileManager.default
        if fm.fileExists(atPath: root.path), !((try? fm.contentsOfDirectory(atPath: root.path)) ?? []).isEmpty {
            throw Failure.folderNotEmpty(WorkspacePaths.display(root))
        }
        if let generator = generator(name: name) {
            try fm.createDirectory(at: location, withIntermediateDirectories: true)
            let command = try Toolchain.npmCommand(generator.tool)
            let output = try ProcessRunner.run(command[0], Array(command.dropFirst()) + generator.arguments, in: location,
                                               input: Data())
            guard output.succeeded, fm.fileExists(atPath: root.appendingPathComponent("package.json").path) else {
                throw DebugPreparation.Failure(L("Project generation failed. ") + (output.stderrText + output.stdoutText).suffix(1000))
            }
            return root
        }
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        for (path, text) in files(name: name) {
            let url = root.appendingPathComponent(path)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileIOGate.write(Data(text.utf8), to: url)
        }
        return root
    }

    func generator(name: String) -> (tool: String, arguments: [String])? {
        switch self {
        case .angular: ("npx", ["--yes", "@angular/cli", "new", name, "--defaults", "--skip-git"])
        case .react, .vanillaTS: ("npm", ["--yes", "create", "vite@latest", name, "--", "--template",
                                         self == .react ? "react-ts" : "vanilla-ts", "--no-interactive"])
        default: nil
        }
    }

    /// Relative path → contents.
    func files(name: String) -> [(String, String)] {
        let id = Self.identifier(name)
        let lower = id.lowercased()
        switch self {
        case .empty, .angular, .react, .vanillaTS:
            return []
        case .swiftPackage:
            return [
                ("Package.swift", """
                // swift-tools-version: 6.0
                import PackageDescription

                let package = Package(
                    name: "\(name)",
                    targets: [
                        .executableTarget(name: "\(id)")
                    ]
                )

                """),
                ("Sources/\(id)/main.swift", "print(\"Hello from \(name)!\")\n"),
                (".gitignore", "/.build/\n/.swiftpm/\n")
            ]
        case .python:
            return [
                ("pyproject.toml", """
                [project]
                name = "\(lower.replacingOccurrences(of: "_", with: "-"))"
                version = "0.1.0"
                requires-python = ">=3.9"

                [build-system]
                requires = ["setuptools>=61"]
                build-backend = "setuptools.build_meta"

                """),
                ("src/\(lower)/__init__.py", ""),
                ("main.py", """
                def main() -> None:
                    print("Hello from \(name)!")


                if __name__ == "__main__":
                    main()

                """),
                (".gitignore", "__pycache__/\n.venv/\n*.egg-info/\n")
            ]
        case .csharpConsole:
            return [
                ("\(name).slnx", """
                <Solution>
                  <Project Path="\(name)/\(name).csproj" />
                </Solution>

                """),
                ("\(name)/\(name).csproj", """
                <Project Sdk="Microsoft.NET.Sdk">

                  <PropertyGroup>
                    <OutputType>Exe</OutputType>
                    <TargetFramework>net8.0</TargetFramework>
                    <ImplicitUsings>enable</ImplicitUsings>
                    <Nullable>enable</Nullable>
                    <RootNamespace>\(id)</RootNamespace>
                  </PropertyGroup>

                </Project>

                """),
                ("\(name)/Program.cs", "Console.WriteLine(\"Hello from \(name)!\");\n"),
                (".gitignore", "bin/\nobj/\n")
            ]
        case .cppCMake:
            return [
                ("CMakeLists.txt", """
                cmake_minimum_required(VERSION 3.20)
                project(\(id) LANGUAGES CXX)

                set(CMAKE_CXX_STANDARD 20)
                set(CMAKE_CXX_STANDARD_REQUIRED ON)
                set(CMAKE_EXPORT_COMPILE_COMMANDS ON)

                add_executable(\(id) src/main.cpp)

                """),
                ("src/main.cpp", """
                #include <iostream>

                int main() {
                    std::cout << "Hello from \(name)!" << std::endl;
                    return 0;
                }

                """),
                (".gitignore", "/build/\n")
            ]
        case .kotlinGradle:
            return [
                ("settings.gradle.kts", "rootProject.name = \"\(name)\"\n"),
                ("build.gradle.kts", """
                plugins {
                    kotlin("jvm") version "2.0.21"
                    application
                }

                repositories {
                    mavenCentral()
                }

                kotlin {
                    jvmToolchain(17)
                }

                application {
                    mainClass.set("MainKt")
                }

                """),
                ("src/main/kotlin/Main.kt", "fun main() {\n    println(\"Hello from \(name)!\")\n}\n"),
                (".gitignore", ".gradle/\nbuild/\n")
            ]
        case .javaGradle:
            return [
                ("settings.gradle.kts", "rootProject.name = \"\(name)\"\n"),
                ("build.gradle.kts", """
                plugins {
                    application
                }

                repositories {
                    mavenCentral()
                }

                java {
                    toolchain {
                        languageVersion.set(JavaLanguageVersion.of(17))
                    }
                }

                application {
                    mainClass.set("\(lower).Main")
                }

                """),
                ("src/main/java/\(lower)/Main.java", """
                package \(lower);

                public class Main {
                    public static void main(String[] args) {
                        System.out.println("Hello from \(name)!");
                    }
                }

                """),
                (".gitignore", ".gradle/\nbuild/\n")
            ]
        case .xcodeMacApp:
            return XcodeAppTemplate.files(name: name, identifier: id)
        }
    }
}

/// A macOS SwiftUI app project. The target uses a synchronized folder (Xcode 16 and
/// later), so files added to `<name>/` on disk join the target without editing the project.
enum XcodeAppTemplate {
    static func files(name: String, identifier id: String) -> [(String, String)] {
        let bundleID = "com.example." + id.lowercased().replacingOccurrences(of: "_", with: "-")
        return [
            ("\(name).xcodeproj/project.pbxproj", project(name: name, bundleID: bundleID)),
            ("\(name).xcodeproj/xcshareddata/xcschemes/\(name).xcscheme", scheme(name: name)),
            ("\(name)/\(id)App.swift", """
            import SwiftUI

            @main
            struct \(id)App: App {
                var body: some Scene {
                    WindowGroup {
                        ContentView()
                    }
                }
            }

            """),
            ("\(name)/ContentView.swift", """
            import SwiftUI

            struct ContentView: View {
                @State private var count = 0

                var body: some View {
                    VStack(spacing: 12) {
                        Text("Hello from \(name)!")
                            .font(.title)
                        Button("Clicked \\(count) times") { count += 1 }
                    }
                    .padding(40)
                }
            }

            """),
            (".gitignore", "build/\nDerivedData/\nxcuserdata/\n*.xcuserstate\n")
        ]
    }

    // Fixed object ids keep generated projects identical; they only need to be unique within the file.
    private static let ids = (
        project: "C1A0000000000000000000A1", mainGroup: "C1A0000000000000000000A2",
        productsGroup: "C1A0000000000000000000A3", sources: "C1A0000000000000000000A4",
        product: "C1A0000000000000000000A5", target: "C1A0000000000000000000A6",
        sourcesPhase: "C1A0000000000000000000A7", frameworksPhase: "C1A0000000000000000000A8",
        resourcesPhase: "C1A0000000000000000000A9", projectConfigs: "C1A0000000000000000000B1",
        targetConfigs: "C1A0000000000000000000B2", projectDebug: "C1A0000000000000000000B3",
        projectRelease: "C1A0000000000000000000B4", targetDebug: "C1A0000000000000000000B5",
        targetRelease: "C1A0000000000000000000B6"
    )

    static func project(name: String, bundleID: String) -> String {
        let i = ids
        func projectConfig(_ id: String, _ config: String, _ extra: String) -> String {
            """
                    \(id) /* \(config) */ = {
                        isa = XCBuildConfiguration;
                        buildSettings = {
                            ALWAYS_SEARCH_USER_PATHS = NO;
                            CLANG_ENABLE_MODULES = YES;
                            CLANG_ENABLE_OBJC_ARC = YES;
                            COPY_PHASE_STRIP = NO;
                            ENABLE_USER_SCRIPT_SANDBOXING = YES;
                            GCC_C_LANGUAGE_STANDARD = gnu17;
                            MACOSX_DEPLOYMENT_TARGET = 15.0;
                            SDKROOT = macosx;
                            SWIFT_VERSION = 6.0;
            \(extra)            };
                        name = \(config);
                    };

            """
        }
        func targetConfig(_ id: String, _ config: String) -> String {
            """
                    \(id) /* \(config) */ = {
                        isa = XCBuildConfiguration;
                        buildSettings = {
                            ASSETCATALOG_COMPILER_APPICON_NAME = AppIcon;
                            CODE_SIGN_IDENTITY = "-";
                            CODE_SIGN_STYLE = Manual;
                            COMBINE_HIDPI_IMAGES = YES;
                            CURRENT_PROJECT_VERSION = 1;
                            ENABLE_HARDENED_RUNTIME = YES;
                            GENERATE_INFOPLIST_FILE = YES;
                            INFOPLIST_KEY_NSHumanReadableCopyright = "";
                            LD_RUNPATH_SEARCH_PATHS = (
                                "$(inherited)",
                                "@executable_path/../Frameworks",
                            );
                            MARKETING_VERSION = 1.0;
                            PRODUCT_BUNDLE_IDENTIFIER = \(bundleID);
                            PRODUCT_NAME = "$(TARGET_NAME)";
                            SWIFT_EMIT_LOC_STRINGS = YES;
                        };
                        name = \(config);
                    };

            """
        }
        return """
        // !$*UTF8*$!
        {
            archiveVersion = 1;
            classes = {
            };
            objectVersion = 77;
            objects = {

        /* Begin PBXFileReference section */
                \(i.product) /* \(name).app */ = {isa = PBXFileReference; explicitFileType = wrapper.application; includeInIndex = 0; path = "\(name).app"; sourceTree = BUILT_PRODUCTS_DIR; };
        /* End PBXFileReference section */

        /* Begin PBXFileSystemSynchronizedRootGroup section */
                \(i.sources) /* \(name) */ = {
                    isa = PBXFileSystemSynchronizedRootGroup;
                    path = "\(name)";
                    sourceTree = "<group>";
                };
        /* End PBXFileSystemSynchronizedRootGroup section */

        /* Begin PBXFrameworksBuildPhase section */
                \(i.frameworksPhase) /* Frameworks */ = {
                    isa = PBXFrameworksBuildPhase;
                    buildActionMask = 2147483647;
                    files = (
                    );
                    runOnlyForDeploymentPostprocessing = 0;
                };
        /* End PBXFrameworksBuildPhase section */

        /* Begin PBXGroup section */
                \(i.mainGroup) = {
                    isa = PBXGroup;
                    children = (
                        \(i.sources) /* \(name) */,
                        \(i.productsGroup) /* Products */,
                    );
                    sourceTree = "<group>";
                };
                \(i.productsGroup) /* Products */ = {
                    isa = PBXGroup;
                    children = (
                        \(i.product) /* \(name).app */,
                    );
                    name = Products;
                    sourceTree = "<group>";
                };
        /* End PBXGroup section */

        /* Begin PBXNativeTarget section */
                \(i.target) /* \(name) */ = {
                    isa = PBXNativeTarget;
                    buildConfigurationList = \(i.targetConfigs) /* Build configuration list for PBXNativeTarget "\(name)" */;
                    buildPhases = (
                        \(i.sourcesPhase) /* Sources */,
                        \(i.frameworksPhase) /* Frameworks */,
                        \(i.resourcesPhase) /* Resources */,
                    );
                    buildRules = (
                    );
                    dependencies = (
                    );
                    fileSystemSynchronizedGroups = (
                        \(i.sources) /* \(name) */,
                    );
                    name = "\(name)";
                    productName = "\(name)";
                    productReference = \(i.product) /* \(name).app */;
                    productType = "com.apple.product-type.application";
                };
        /* End PBXNativeTarget section */

        /* Begin PBXProject section */
                \(i.project) /* Project object */ = {
                    isa = PBXProject;
                    attributes = {
                        BuildIndependentTargetsInParallel = 1;
                        LastSwiftUpdateCheck = 1600;
                        LastUpgradeCheck = 1600;
                    };
                    buildConfigurationList = \(i.projectConfigs) /* Build configuration list for PBXProject "\(name)" */;
                    developmentRegion = en;
                    hasScannedForEncodings = 0;
                    knownRegions = (
                        en,
                        Base,
                    );
                    mainGroup = \(i.mainGroup);
                    minimizedProjectReferenceProxies = 1;
                    preferredProjectObjectVersion = 77;
                    productRefGroup = \(i.productsGroup) /* Products */;
                    projectDirPath = "";
                    projectRoot = "";
                    targets = (
                        \(i.target) /* \(name) */,
                    );
                };
        /* End PBXProject section */

        /* Begin PBXResourcesBuildPhase section */
                \(i.resourcesPhase) /* Resources */ = {
                    isa = PBXResourcesBuildPhase;
                    buildActionMask = 2147483647;
                    files = (
                    );
                    runOnlyForDeploymentPostprocessing = 0;
                };
        /* End PBXResourcesBuildPhase section */

        /* Begin PBXSourcesBuildPhase section */
                \(i.sourcesPhase) /* Sources */ = {
                    isa = PBXSourcesBuildPhase;
                    buildActionMask = 2147483647;
                    files = (
                    );
                    runOnlyForDeploymentPostprocessing = 0;
                };
        /* End PBXSourcesBuildPhase section */

        /* Begin XCBuildConfiguration section */
        \(projectConfig(i.projectDebug, "Debug", """
                            DEBUG_INFORMATION_FORMAT = dwarf;
                            ENABLE_TESTABILITY = YES;
                            GCC_OPTIMIZATION_LEVEL = 0;
                            ONLY_ACTIVE_ARCH = YES;
                            SWIFT_ACTIVE_COMPILATION_CONDITIONS = "DEBUG $(inherited)";
                            SWIFT_OPTIMIZATION_LEVEL = "-Onone";

        """))\(projectConfig(i.projectRelease, "Release", """
                            DEBUG_INFORMATION_FORMAT = "dwarf-with-dsym";
                            SWIFT_COMPILATION_MODE = wholemodule;

        """))\(targetConfig(i.targetDebug, "Debug"))\(targetConfig(i.targetRelease, "Release"))/* End XCBuildConfiguration section */

        /* Begin XCConfigurationList section */
                \(i.projectConfigs) /* Build configuration list for PBXProject "\(name)" */ = {
                    isa = XCConfigurationList;
                    buildConfigurations = (
                        \(i.projectDebug) /* Debug */,
                        \(i.projectRelease) /* Release */,
                    );
                    defaultConfigurationIsVisible = 0;
                    defaultConfigurationName = Release;
                };
                \(i.targetConfigs) /* Build configuration list for PBXNativeTarget "\(name)" */ = {
                    isa = XCConfigurationList;
                    buildConfigurations = (
                        \(i.targetDebug) /* Debug */,
                        \(i.targetRelease) /* Release */,
                    );
                    defaultConfigurationIsVisible = 0;
                    defaultConfigurationName = Release;
                };
        /* End XCConfigurationList section */
            };
            rootObject = \(i.project) /* Project object */;
        }

        """
    }

    static func scheme(name: String) -> String {
        let reference = """
                    <BuildableReference
                       BuildableIdentifier = "primary"
                       BlueprintIdentifier = "\(ids.target)"
                       BuildableName = "\(name).app"
                       BlueprintName = "\(name)"
                       ReferencedContainer = "container:\(name).xcodeproj">
                    </BuildableReference>
        """
        return """
        <?xml version="1.0" encoding="UTF-8"?>
        <Scheme LastUpgradeVersion = "1600" version = "1.7">
           <BuildAction parallelizeBuildables = "YES" buildImplicitDependencies = "YES">
              <BuildActionEntries>
                 <BuildActionEntry buildForTesting = "YES" buildForRunning = "YES" buildForProfiling = "YES" buildForArchiving = "YES" buildForAnalyzing = "YES">
        \(reference)
                 </BuildActionEntry>
              </BuildActionEntries>
           </BuildAction>
           <TestAction buildConfiguration = "Debug" selectedDebuggerIdentifier = "Xcode.DebuggerFoundation.Debugger.LLDB" selectedLauncherIdentifier = "Xcode.DebuggerFoundation.Launcher.LLDB" shouldUseLaunchSchemeArgsEnv = "YES">
           </TestAction>
           <LaunchAction buildConfiguration = "Debug" selectedDebuggerIdentifier = "Xcode.DebuggerFoundation.Debugger.LLDB" selectedLauncherIdentifier = "Xcode.DebuggerFoundation.Launcher.LLDB" launchStyle = "0" useCustomWorkingDirectory = "NO" ignoresPersistentStateOnLaunch = "NO" debugDocumentVersioning = "YES" debugServiceExtension = "internal" allowLocationSimulation = "YES">
              <BuildableProductRunnable runnableDebuggingMode = "0">
        \(reference)
              </BuildableProductRunnable>
           </LaunchAction>
           <ProfileAction buildConfiguration = "Release" shouldUseLaunchSchemeArgsEnv = "YES" savedToolIdentifier = "" useCustomWorkingDirectory = "NO" debugDocumentVersioning = "YES">
           </ProfileAction>
           <AnalyzeAction buildConfiguration = "Debug">
           </AnalyzeAction>
           <ArchiveAction buildConfiguration = "Release" revealArchiveInOrganizer = "YES">
           </ArchiveAction>
        </Scheme>

        """
    }
}
