import Foundation

/// A profile from a .NET project's `Properties/launchSettings.json`, as `dotnet run` applies it.
public struct DotnetLaunchProfile: Sendable, Equatable, Hashable {
    public let name: String
    /// `Project`, `IISExpress`, `Executable`, `Docker`…; only `Project` profiles run through `dotnet run`.
    public let commandName: String
    public let environment: [String: String]
    public let applicationURL: String?
    public let commandLineArgs: String?
    public let launchBrowser: Bool
    public let launchURL: String?

    public init(name: String, commandName: String = "Project", environment: [String: String] = [:],
                applicationURL: String? = nil, commandLineArgs: String? = nil,
                launchBrowser: Bool = false, launchURL: String? = nil) {
        self.name = name
        self.commandName = commandName
        self.environment = environment
        self.applicationURL = applicationURL
        self.commandLineArgs = commandLineArgs
        self.launchBrowser = launchBrowser
        self.launchURL = launchURL
    }

    public var runsWithDotnetRun: Bool { commandName.caseInsensitiveCompare("Project") == .orderedSame }

    /// The variables `dotnet run --launch-profile` sets for the program.
    public var effectiveEnvironment: [String: String] {
        var env = environment
        if let applicationURL, !applicationURL.isEmpty, env["ASPNETCORE_URLS"] == nil {
            env["ASPNETCORE_URLS"] = applicationURL
        }
        env["DOTNET_LAUNCH_PROFILE"] = name
        return env
    }

    /// `commandLineArgs` split like a command line (double quotes group words).
    public var arguments: [String] { Self.split(commandLineArgs ?? "") }

    /// The page to open in a browser: `launchUrl` resolved against the first application URL.
    public var browserURL: String? {
        guard launchBrowser else { return nil }
        let base = applicationURL?.split(separator: ";").first.map(String.init) ?? "http://localhost:5000"
        guard let launchURL, !launchURL.isEmpty else { return base }
        if launchURL.contains("://") { return launchURL }
        return base.hasSuffix("/") ? base + launchURL : base + "/" + launchURL
    }

    static func split(_ line: String) -> [String] {
        var result: [String] = []
        var current = ""
        var quoted = false
        var hasToken = false
        for char in line {
            if char == "\"" {
                quoted.toggle()
                hasToken = true
            } else if char == " " && !quoted {
                if hasToken { result.append(current) }
                current = ""
                hasToken = false
            } else {
                current.append(char)
                hasToken = true
            }
        }
        if hasToken { result.append(current) }
        return result
    }
}

public enum DotnetLaunchSettings {
    /// `Properties/launchSettings.json` next to `project` (a .csproj/.fsproj path or its folder).
    public static func file(forProject project: URL) -> URL {
        let folder = ["csproj", "fsproj", "vbproj"].contains(project.pathExtension.lowercased())
            ? project.deletingLastPathComponent() : project
        return folder.appendingPathComponent("Properties", isDirectory: true)
            .appendingPathComponent("launchSettings.json")
    }

    /// Profiles in file order; empty when the project has no launch settings.
    public static func profiles(forProject project: URL) -> [DotnetLaunchProfile] {
        guard let data = try? FileIOGate.read(file(forProject: project)) else { return [] }
        return parse(data)
    }

    public static func parse(_ data: Data) -> [DotnetLaunchProfile] {
        // launchSettings.json is usually written with a BOM and may contain comments.
        guard var text = String(data: data, encoding: .utf8) else { return [] }
        if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
        text = stripComments(text)
        guard let object = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
              let profiles = object["profiles"] as? [String: Any] else { return [] }
        let order = keyOrder(in: text, of: Array(profiles.keys))
        return order.compactMap { name in
            guard let profile = profiles[name] as? [String: Any] else { return nil }
            var env: [String: String] = [:]
            for (key, value) in profile["environmentVariables"] as? [String: Any] ?? [:] {
                env[key] = value as? String ?? "\(value)"
            }
            return DotnetLaunchProfile(
                name: name,
                commandName: profile["commandName"] as? String ?? "Project",
                environment: env,
                applicationURL: profile["applicationUrl"] as? String,
                commandLineArgs: profile["commandLineArgs"] as? String,
                launchBrowser: profile["launchBrowser"] as? Bool ?? false,
                launchURL: profile["launchUrl"] as? String
            )
        }
    }

    /// The profile `dotnet run` picks without `--launch-profile`: the first `Project` profile.
    public static func defaultProfile(forProject project: URL) -> DotnetLaunchProfile? {
        profiles(forProject: project).first { $0.runsWithDotnetRun }
    }

    /// JSONSerialization loses key order; recover it from the text.
    private static func keyOrder(in text: String, of keys: [String]) -> [String] {
        keys.sorted { lhs, rhs in
            let l = text.range(of: "\"\(lhs)\"")?.lowerBound ?? text.endIndex
            let r = text.range(of: "\"\(rhs)\"")?.lowerBound ?? text.endIndex
            return l < r
        }
    }

    private static func stripComments(_ text: String) -> String {
        var out = ""
        var chars = Array(text)[...]
        var inString = false
        while let c = chars.first {
            chars = chars.dropFirst()
            if inString {
                out.append(c)
                if c == "\\", let next = chars.first { out.append(next); chars = chars.dropFirst() }
                else if c == "\"" { inString = false }
            } else if c == "\"" {
                inString = true
                out.append(c)
            } else if c == "/", chars.first == "/" {
                while let n = chars.first, n != "\n" { chars = chars.dropFirst() }
            } else if c == "/", chars.first == "*" {
                chars = chars.dropFirst()
                while let n = chars.first {
                    chars = chars.dropFirst()
                    if n == "*", chars.first == "/" { chars = chars.dropFirst(); break }
                }
            } else {
                out.append(c)
            }
        }
        return out
    }
}
