import Foundation

/// New Project wizard templates: each writes a minimal project its ecosystem's
/// own tools open and build (swift build, python, dotnet, cmake, gradle).
public enum ProjectTemplate: String, CaseIterable, Sendable {
    case swiftPackage, python, csharpConsole, cppCMake, kotlinGradle, javaGradle, empty

    public var title: String {
        switch self {
        case .swiftPackage: "Swift Package"
        case .python: "Python"
        case .csharpConsole: "C# Console (.NET)"
        case .cppCMake: "C++ (CMake)"
        case .kotlinGradle: "Kotlin (Gradle)"
        case .javaGradle: "Java (Gradle)"
        case .empty: "Empty Project"
        }
    }

    public var summary: String {
        switch self {
        case .swiftPackage: "Executable package with Package.swift"
        case .python: "pyproject.toml with a src layout and main.py"
        case .csharpConsole: "SDK-style console app in a .slnx solution"
        case .cppCMake: "CMakeLists.txt and src/main.cpp"
        case .kotlinGradle: "JVM application with the Kotlin plugin"
        case .javaGradle: "JVM application with the application plugin"
        case .empty: "Just a folder; add files from the Project tree"
        }
    }

    public enum Failure: LocalizedError, Equatable {
        case invalidName
        case folderNotEmpty(String)

        public var errorDescription: String? {
            switch self {
            case .invalidName: "Use letters, digits, '-' or '_', starting with a letter."
            case .folderNotEmpty(let path): "\(path) already exists and is not empty."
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
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        for (path, text) in files(name: name) {
            let url = root.appendingPathComponent(path)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileIOGate.write(Data(text.utf8), to: url)
        }
        return root
    }

    /// Relative path → contents.
    func files(name: String) -> [(String, String)] {
        let id = Self.identifier(name)
        let lower = id.lowercased()
        switch self {
        case .empty:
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
        }
    }
}
