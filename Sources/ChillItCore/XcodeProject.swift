#if os(macOS)
import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

public struct XcodeProject: Sendable, Equatable {
    public let location: URL
    public let schemes: [String]
    public let targets: [String]
    public let configurations: [String]

    public static func locations(in index: WorkspaceFileIndex) -> [URL] {
        if index.root.pathExtension == "xcodeproj" { return [index.root] }
        let names = Set(index.entries.compactMap { entry -> String? in
            let components = entry.relativePath.split(separator: "/")
            guard let end = components.firstIndex(where: { $0.hasSuffix(".xcodeproj") }), end < components.count - 1 else {
                return nil
            }
            return components[...end].joined(separator: "/")
        })
        return names.sorted().map { index.root.appendingPathComponent($0, isDirectory: true) }
    }

    public static func read(_ location: URL) throws -> XcodeProject {
        let result = try DebugPreparation.command("xcodebuild", ["-list", "-json", "-project", location.path],
                                                  in: location.deletingLastPathComponent())
        return try metadata(from: result.stdoutText, location: location)
    }

    static func metadata(from text: String, location: URL) throws -> XcodeProject {
        guard let values = json(in: text, begin: "{", end: "}")?["project"] else {
            throw DebugPreparation.Failure(L("xcodebuild did not report project metadata for \(location.lastPathComponent)."))
        }
        return XcodeProject(location: location, schemes: values["schemes"]?.arrayValue?.compactMap(\.stringValue) ?? [],
                            targets: values["targets"]?.arrayValue?.compactMap(\.stringValue) ?? [],
                            configurations: values["configurations"]?.arrayValue?.compactMap(\.stringValue) ?? [])
    }

    private var defaultConfiguration: String {
        configurations.first(where: { $0.caseInsensitiveCompare("debug") == .orderedSame }) ?? configurations.first ?? "Debug"
    }

    public var runConfigurations: [RunConfiguration] {
        let directory = location.deletingLastPathComponent()
        let project = location.deletingPathExtension().lastPathComponent
        let prefix = ["xcodebuild", "-project", location.path]
        var result: [RunConfiguration] = []
        for scheme in schemes {
            let selection = prefix + ["-scheme", scheme]
            let launch = launchSettings(for: scheme)
            let config = launch?.configuration ?? defaultConfiguration
            let build = selection + ["-configuration", config, "build"]
            let run = selection + ["-configuration", config, "-destination", "platform=macOS", "build"]
            result.append(RunConfiguration(name: "\(scheme) · \(project)", kind: .xcodeRun, command: run, directory: directory))
            result.append(RunConfiguration(name: L("Build \(scheme) · \(project)"), kind: .xcodeBuild, command: build, directory: directory))
        }
        for target in targets where !schemes.contains(target) {
            let args = prefix + ["-target", target, "-configuration", defaultConfiguration, "build"]
            result.append(RunConfiguration(name: L("Build target \(target) · \(project)"), kind: .xcodeBuild,
                                           command: args, directory: directory))
        }
        return result
    }

    static func executable(for config: RunConfiguration) throws -> URL {
        let args = Array(config.command.dropFirst().dropLast())
        try DebugPreparation.command("xcodebuild", args + ["build"], in: config.directory)
        let result = try DebugPreparation.command("xcodebuild", args + ["-showBuildSettings", "-json"], in: config.directory)
        let scheme = argument(after: "-scheme", in: args)
        let project = argument(after: "-project", in: args).map { URL(fileURLWithPath: $0) }
        let preferred = scheme.flatMap { scheme in project.flatMap { schemeSettings(scheme, project: $0)?.target } } ?? scheme
        return try executable(from: result.stdoutText, preferredTarget: preferred)
    }

    static func executable(from text: String, preferredTarget: String?) throws -> URL {
        guard let products = json(in: text, begin: "[", end: "]")?.arrayValue else {
            throw DebugPreparation.Failure(L("xcodebuild did not return build settings."))
        }
        let candidates: [(target: String, app: Bool, url: URL)] = products.compactMap { product in
            guard let settings = product["buildSettings"], settings["MACH_O_TYPE"]?.stringValue == "mh_execute",
                  let directory = settings["TARGET_BUILD_DIR"]?.stringValue,
                  let executable = settings["EXECUTABLE_PATH"]?.stringValue else { return nil }
            let platform = settings["PLATFORM_NAME"]?.stringValue
            let product = settings["PRODUCT_TYPE"]?.stringValue ?? ""
            guard platform == nil || platform == "macosx" || platform == "maccatalyst",
                  !product.contains("unit-test") && !product.contains("ui-testing") else { return nil }
            let base = URL(fileURLWithPath: directory, isDirectory: true)
            return (settings["TARGET_NAME"]?.stringValue ?? "", product == "com.apple.product-type.application",
                    base.appendingPathComponent(executable))
        }
        let target = candidates.first { $0.target == preferredTarget }
            ?? candidates.first { $0.app }
            ?? candidates.first
        guard let target else {
            throw DebugPreparation.Failure(L("This scheme did not produce a runnable macOS app or command-line tool."))
        }
        guard FileManager.default.isExecutableFile(atPath: target.url.path) else {
            throw DebugPreparation.Failure(L("The Xcode executable was not found at \(target.url.path)."))
        }
        return target.url
    }

    private func launchSettings(for scheme: String) -> SchemeLaunch? { Self.schemeSettings(scheme, project: location) }

    private static func schemeSettings(_ scheme: String, project: URL) -> SchemeLaunch? {
        let paths = ["xcshareddata/xcschemes", "xcuserdata/\(NSUserName()).xcuserdatad/xcschemes"]
        for folder in paths {
            let path = project.appendingPathComponent(folder).appendingPathComponent(scheme + ".xcscheme")
            guard let data = try? FileIOGate.read(path) else { continue }
            let result = SchemeLaunch()
            let parser = XMLParser(data: data)
            parser.delegate = result
            parser.shouldResolveExternalEntities = false
            if parser.parse() { return result }
        }
        return nil
    }

    private static func argument(after flag: String, in arguments: [String]) -> String? {
        guard let index = arguments.firstIndex(of: flag), arguments.indices.contains(index + 1) else { return nil }
        return arguments[index + 1]
    }

    private static func json(in text: String, begin: Character, end: Character) -> JSONValue? {
        if let value = JSONValue.decode(Data(text.utf8)) { return value }
        let lines = text.split(whereSeparator: \.isNewline)
        for (index, line) in lines.enumerated() where line.trimmingCharacters(in: .whitespaces).first == begin {
            let candidate = lines[index...].joined(separator: "\n")
            guard let last = candidate.lastIndex(of: end) else { continue }
            if let value = JSONValue.decode(Data(candidate[...last].utf8)) { return value }
        }
        return nil
    }

    private final class SchemeLaunch: NSObject, XMLParserDelegate {
        var configuration: String?
        var target: String?
        private var inLaunch = false
        private var inRunnable = false

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                    qualifiedName: String?, attributes: [String: String]) {
            if name == "LaunchAction" {
                configuration = attributes["buildConfiguration"]
                inLaunch = true
            } else if inLaunch && name == "BuildableProductRunnable" {
                inRunnable = true
            } else if inRunnable && name == "BuildableReference" {
                target = attributes["BlueprintName"]
            }
        }

        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            if name == "LaunchAction" { inLaunch = false }
            if name == "BuildableProductRunnable" { inRunnable = false }
        }
    }
}
#endif
