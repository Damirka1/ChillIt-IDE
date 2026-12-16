import Foundation

/// A Swift package, Gradle build or CMake project in a folder below the workspace root.
public struct NestedProject: Sendable, Equatable {
    public enum Kind: Sendable, Equatable {
        /// `products` are the executables; `[""]` when there are some but their names are computed.
        case swift(products: [String], hasTests: Bool)
        /// `runs` is false for Android builds, which have no `run` task.
        case gradle(runs: Bool)
        case cmake
    }

    public let kind: Kind
    public let directory: URL
    /// Path from the workspace root with `/` separators.
    public let path: String

    /// Folders with the code of others, and Gradle's own build logic.
    private static let skipped: Set<String> = [
        "Pods", "Carthage", "SourcePackages", "checkouts", "vendor", "third_party", "3rdparty", "external", "_deps", "buildSrc"
    ]

    /// Finds the projects among the indexed files. Every Swift package counts; of Gradle and CMake projects only
    /// the outermost, since the inner ones are its modules. Reads files; call it off the main thread.
    public static func find(in index: WorkspaceFileIndex) -> [NestedProject] {
        var files: [String: [String: URL]] = [:]
        let names: Set<String> = ["Package.swift", "CMakeLists.txt", "settings.gradle", "settings.gradle.kts", "build.gradle", "build.gradle.kts"]
        for entry in index.entries where names.contains(String(entry.name)) {
            let parts = entry.relativePath.split(separator: "/").map(String.init)
            guard !parts.contains(where: skipped.contains) else { continue }
            files[parts.dropLast().joined(separator: "/"), default: [:]][parts.last!] = entry.url
        }
        func text(_ folder: String, _ name: String) -> String? {
            files[folder]?[name].flatMap { try? String(contentsOf: $0, encoding: .utf8) }
        }
        /// Folders of `candidates` that are not inside another one; the root itself hides everything below it.
        func outermost(_ candidates: [String]) -> Set<String> {
            let all = Set(candidates)
            return all.filter { !parents(of: $0).contains(where: all.contains) }
        }

        let folders = files.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        let settings = folders.filter { files[$0]!.keys.contains { $0.hasPrefix("settings.gradle") } }
        // A build without settings is still a project, unless it is a module of one.
        let gradle = outermost(settings + folders.filter { files[$0]!.keys.contains { $0.hasPrefix("build.gradle") } })
        // Native code inside a Gradle build is built by Gradle.
        let cmake = outermost(folders.filter { folder in
            !parents(of: folder).contains(where: { !$0.isEmpty && gradle.contains($0) })
                && text(folder, "CMakeLists.txt")?.contains(/(?m)^\s*project\s*\(/.ignoresCase()) == true
        })
        let android = AndroidModule.find(in: index).map(\.gradleRoot.standardizedFileURL.path)

        return folders.filter { !$0.isEmpty }.flatMap { folder -> [NestedProject] in
            let directory = files[folder]!.values.first!.deletingLastPathComponent()
            var result: [NestedProject] = []
            if let manifest = text(folder, "Package.swift") {
                result.append(NestedProject(kind: swift(manifest: manifest), directory: directory, path: folder))
            }
            if gradle.contains(folder) {
                let runs = !android.contains(directory.standardizedFileURL.path)
                result.append(NestedProject(kind: .gradle(runs: runs), directory: directory, path: folder))
            }
            if cmake.contains(folder) {
                result.append(NestedProject(kind: .cmake, directory: directory, path: folder))
            }
            return result
        }
    }

    /// All folders above `path`, the root ("") included.
    private static func parents(of path: String) -> [String] {
        guard !path.isEmpty else { return [] }
        let parts = path.split(separator: "/")
        return parts.indices.map { parts[..<$0].joined(separator: "/") }
    }

    /// Reads the manifest as text: `swift package describe` may download dependencies, too much for every package.
    static func swift(manifest: String) -> Kind {
        let code = manifest.split(whereSeparator: \.isNewline)
            .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }.joined(separator: "\n")
        var products: [String] = [], covered = Set<String>()
        for match in code.matches(of: /\.executable\(\s*name:\s*"([^"]+)"(?:\s*,\s*targets:\s*\[([^\]]*)\])?/) {
            products.append(String(match.1))
            for target in (match.2 ?? "").matches(of: /"([^"]+)"/) { covered.insert(String(target.1)) }
        }
        // SwiftPM makes a product of every executable target that has none.
        for match in code.matches(of: /\.executableTarget\(\s*name:\s*"([^"]+)"/) {
            let name = String(match.1)
            if !covered.contains(name), !products.contains(name) { products.append(name) }
        }
        if products.isEmpty, code.contains(".executable") { products = [""] }
        return .swift(products: products, hasTests: code.contains(".testTarget("))
    }

    /// Configurations named like those of the root, with the folder added.
    public func runConfigurations(activeFile: URL? = nil) -> [RunConfiguration] {
        let found: [RunConfiguration]
        switch kind {
        case let .swift(products, hasTests):
            found = RunConfigurations.swift(in: directory, products: products.filter { !$0.isEmpty },
                                            runs: !products.isEmpty, tests: hasTests)
        case .gradle(let runs):
            let folder = directory.standardizedFileURL.path + "/"
            let active = activeFile.flatMap { $0.standardizedFileURL.path.hasPrefix(folder) ? $0 : nil }
            found = RunConfigurations.gradle(in: directory, activeFile: active, runs: runs)
        case .cmake:
            found = RunConfigurations.cmake(in: directory)
        }
        return found.map {
            RunConfiguration(name: "\($0.name) (\(path))", kind: $0.kind, command: $0.command, directory: $0.directory, file: $0.file)
        }
    }
}

extension RunConfigurations {
    static func swift(in folder: URL, products: [String], runs: Bool = true, tests: Bool = true) -> [RunConfiguration] {
        func make(_ name: String, _ arguments: [String]) -> RunConfiguration {
            RunConfiguration(name: name, kind: .swiftPackage, command: ["swift"] + arguments, directory: folder)
        }
        let run = !runs ? [] : products.isEmpty ? [make("swift run", ["run"])] : products.map { make($0, ["run", $0]) }
        return run + [make("swift build", ["build"])] + (tests ? [make("swift test", ["test"])] : [])
    }

    static func gradle(in folder: URL, activeFile: URL?, runs: Bool = true) -> [RunConfiguration] {
        let command = gradleCommand(in: folder)
        let source = activeFile.flatMap { file -> URL? in
            switch SourceLanguage(fileName: file.lastPathComponent) {
            case .java, .kotlin: file
            default: nil
            }
        }
        let run = RunConfiguration(name: "gradle run", kind: .gradle, command: command + ["run"], directory: folder, file: source)
        return (runs ? [run] : []) + [RunConfiguration(name: "gradle build", kind: .gradle, command: command + ["build"], directory: folder)]
    }

    static func cmake(in folder: URL) -> [RunConfiguration] {
        [RunConfiguration(name: "cmake run", kind: .cmake, command: ["cmake", "--build", "build"], directory: folder),
         RunConfiguration(name: "cmake build", kind: .cmake, command: ["cmake", "-S", ".", "-B", "build"], directory: folder)]
    }
}
