import Foundation

public struct NuGetPackage: Sendable, Equatable {
    public let id: String
    public let version: String
    public let source: String?
}

public struct NuGetProjectState: Sendable, Equatable {
    public let packages: [NuGetPackage]
    public let usesCentralVersions: Bool
}

/// Uses the project's installed .NET SDK and configured NuGet sources. Commands block.
public struct NuGetClient: Sendable {
    public struct Failure: LocalizedError, Sendable {
        public let message: String
        public var errorDescription: String? { message }
    }

    public let project: URL

    public init(project: URL) { self.project = project }

    /// Reads evaluated package references without a restore, including conditional target frameworks.
    public func installed() throws -> NuGetProjectState {
        var projects = [try evaluate()]
        if projects[0]["Properties"]?["TargetFramework"]?.stringValue?.isEmpty != false,
           let frameworks = projects[0]["Properties"]?["TargetFrameworks"]?.stringValue {
            projects += try frameworks.split(separator: ";").map { try evaluate(framework: String($0)) }
        }
        return Self.installed(from: projects)
    }

    public func search(_ query: String) throws -> [NuGetPackage] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return [] }
        guard !query.hasPrefix("-") else { throw Failure(message: L("Enter a NuGet search term.")) }
        let result = try dotnet(["package", "search", query, "--format", "json", "--take", "30"])
        return try Self.searchResults(Self.json(result))
    }

    /// The CLI adds or updates PackageReference and writes shared PackageVersion entries when CPM is enabled.
    @discardableResult
    public func addOrUpdate(_ packageID: String, version: String? = nil) throws -> String {
        try validate(packageID)
        var args = ["add", WorkspacePaths.display(project), "package", packageID]
        if let version = version?.trimmingCharacters(in: .whitespacesAndNewlines), !version.isEmpty {
            guard !version.hasPrefix("-") else { throw Failure(message: L("Enter a NuGet package version.")) }
            args += ["--version", version]
        }
        return try dotnet(args).stdoutText
    }

    /// Removes the project's reference. Shared versions can still be used by other projects.
    @discardableResult
    public func remove(_ packageID: String) throws -> String {
        try validate(packageID)
        return try dotnet(["remove", WorkspacePaths.display(project), "package", packageID]).stdoutText
    }

    @discardableResult
    public func restore() throws -> String {
        try dotnet(["restore", WorkspacePaths.display(project)]).stdoutText
    }

    private func evaluate(framework: String? = nil) throws -> JSONValue {
        var args = ["msbuild", WorkspacePaths.display(project), "-nologo",
                    "-getProperty:ManagePackageVersionsCentrally,TargetFramework,TargetFrameworks",
                    "-getItem:PackageReference,PackageVersion"]
        if let framework { args.append("-property:TargetFramework=" + framework) }
        return try Self.json(dotnet(args))
    }

    static func installed(from projects: [JSONValue]) -> NuGetProjectState {
        var items: [String: (id: String, versions: Set<String>)] = [:]
        var isCentral = false
        for project in projects {
            let central = project["Properties"]?["ManagePackageVersionsCentrally"]?.stringValue?.lowercased() == "true"
            isCentral = isCentral || central
            let data = project["Items"]
            let versions = Dictionary((data?["PackageVersion"]?.arrayValue ?? []).compactMap { item -> (String, String)? in
                guard let id = item["Identity"]?.stringValue, let version = item["Version"]?.stringValue else { return nil }
                return (id.lowercased(), version)
            }, uniquingKeysWith: { _, last in last })
            for item in data?["PackageReference"]?.arrayValue ?? [] {
                guard let id = item["Identity"]?.stringValue else { continue }
                let key = id.lowercased()
                let version = [item["VersionOverride"]?.stringValue, item["Version"]?.stringValue,
                               central ? versions[key] : nil].compactMap { $0 }.first { !$0.isEmpty }
                if items[key] == nil { items[key] = (id, []) }
                if let version { items[key]?.versions.insert(version) }
            }
        }
        let packages = items.values.sorted { $0.id.localizedStandardCompare($1.id) == .orderedAscending }.map {
            NuGetPackage(id: $0.id, version: $0.versions.sorted().joined(separator: ", "), source: nil)
        }
        return NuGetProjectState(packages: packages, usesCentralVersions: isCentral)
    }

    static func searchResults(_ json: JSONValue) throws -> [NuGetPackage] {
        guard let sources = json["searchResult"]?.arrayValue else {
            throw Failure(message: L("NuGet did not return a package search response."))
        }
        var seen: Set<String> = []
        var results: [NuGetPackage] = []
        for source in sources {
            for item in source["packages"]?.arrayValue ?? [] {
                guard let id = item["id"]?.stringValue, let version = item["latestVersion"]?.stringValue,
                      seen.insert(id.lowercased() + "@" + version).inserted else { continue }
                results.append(NuGetPackage(id: id, version: version, source: source["sourceName"]?.stringValue))
            }
        }
        if results.isEmpty {
            let problems = (json["problems"]?.arrayValue ?? []) + sources.flatMap { $0["problems"]?.arrayValue ?? [] }
            let error = problems.compactMap { $0["text"]?.stringValue ?? $0["message"]?.stringValue }.joined(separator: "\n")
            if !error.isEmpty { throw Failure(message: error) }
        }
        return results
    }

    private func validate(_ id: String) throws {
        let chars = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_.-")
        guard !id.isEmpty, !id.hasPrefix("-"), id.unicodeScalars.allSatisfy(chars.contains) else {
            throw Failure(message: L("Invalid NuGet package ID."))
        }
    }

    private func dotnet(_ args: [String]) throws -> ProcessRunner.Output {
        let result = try ProcessRunner.run("dotnet", args, in: project.deletingLastPathComponent())
        guard result.succeeded else {
            let output = (result.stdoutText + "\n" + result.stderrText).trimmingCharacters(in: .whitespacesAndNewlines)
            throw Failure(message: output.isEmpty ? L("NuGet exited with code \(result.status).") : String(output.suffix(8_000)))
        }
        return result
    }

    private static func json(_ output: ProcessRunner.Output) throws -> JSONValue {
        if let json = JSONValue.decode(output.stdout) { return json }
        let text = output.stdoutText
        if let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}"), start < end,
           let json = JSONValue.decode(Data(text[start...end].utf8)) { return json }
        throw Failure(message: L("The .NET SDK did not return structured package data. NuGet search requires .NET SDK 8.0.2xx or newer."))
    }
}
