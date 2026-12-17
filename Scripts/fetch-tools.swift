// Downloads the language servers and debug adapters bundled with ChillIt IDE into
// Tools/<platform>/ (or --output DIR). Versions and checksums are pinned below; a file
// whose checksum does not match is rejected. SDKs (Python, .NET, JDK, CMake, Swift)
// are not bundled: users choose them in Settings → SDKs.
//
//   swift Scripts/fetch-tools.swift [--output DIR]
//
// Requires curl and tar (bsdtar), which ship with macOS and Windows 10 or later. On Linux,
// install bsdtar (libarchive-tools on Debian and Ubuntu): GNU tar cannot open zip files.

import Foundation

enum Digest {
    case sha256(String)
    case sha512Base64(String)
    case sha1(String)
}

struct Tool {
    let name: String
    let version: String
    let url: String
    let digest: Digest?
    /// Folder inside the bundle.
    let destination: String
    /// Store the download as this file instead of extracting it.
    var file: String? = nil
    /// Paths (relative to the extracted root) to keep; nil keeps everything.
    var keep: [String]? = nil
    /// Use `Contents/Home` of a macOS JDK bundle.
    var jdkHome = false
    /// Files that must be executable after extraction.
    var executables: [String] = []
}

#if os(macOS) && arch(arm64)
let platform = "macos-arm64"
let exe = ""
#elseif os(Windows) && arch(x86_64)
let platform = "windows-x64"
let exe = ".exe"
#elseif os(Linux) && arch(x86_64)
let platform = "linux-x64"
let exe = ""
#else
let platform = "unsupported"
let exe = ""
#endif

let common: [Tool] = [
    // Node.js debugging (DAP server started as `node dapDebugServer.js <port>`).
    Tool(name: "vscode-js-debug", version: "1.140.1",
         url: "https://github.com/microsoft/vscode-js-debug/releases/download/v1.140.1/js-debug-dap-v1.140.1.tar.gz",
         digest: .sha256("c72fab31bcbfdce6ad1f42adfd28eff8d4681dd3b03b5e2e6f9e72e6f9927faf"),
         destination: "js-debug"),
    Tool(name: "Pyright", version: "1.1.414",
         url: "https://registry.npmjs.org/pyright/-/pyright-1.1.414.tgz",
         digest: .sha512Base64("FPZZb51jepDX4eP7TEYDeNFtmE3WgwkkEcJpvH3/QmUSsj0EAy3LXu+xB4T/FWDejtsXlCfFr/rbWFjwuwuXww=="),
         destination: "pyright"),
    Tool(name: "Eclipse JDT LS", version: "1.64.0",
         url: "https://download.eclipse.org/jdtls/milestones/1.64.0/jdt-language-server-1.64.0-202612071418.tar.gz",
         digest: .sha256("3621cbc4649c676873676bfde8bcf07bf3ed08da19e04bd98ab8aff5debdf6fd"),
         destination: "jdtls"),
    Tool(name: "Java Debug Server", version: "0.53.1",
         url: "https://repo1.maven.org/maven2/com/microsoft/java/com.microsoft.java.debug.plugin/0.53.1/com.microsoft.java.debug.plugin-0.53.1.jar",
         digest: .sha1("dfc433d62cbb5bb71cfe87f1ee5363c549dccc92"),
         destination: "java-debug", file: "com.microsoft.java.debug.plugin.jar"),
    Tool(name: "Kotlin Language Server", version: "1.3.13",
         url: "https://github.com/fwcd/kotlin-language-server/releases/download/1.3.13/server.zip",
         // Not published by the project; recorded from the release asset on 2026-12-09.
         digest: .sha256("4fe7d71d087b307c7869036171bd9d8c6a4284cd7c25b89098b0a24eb2d9b6d2"), destination: "kotlin-language-server"),
    Tool(name: "Kotlin Debug Adapter", version: "0.4.4",
         url: "https://github.com/fwcd/kotlin-debug-adapter/releases/download/0.4.4/adapter.zip",
         // Not published by the project; recorded from the release asset on 2026-12-09.
         digest: .sha256("3874cbaded0fdb8229a381167895b0a6caf88b7adffabc690fcf5a6fb65d11b6"), destination: "kotlin-debug-adapter"),
    Tool(name: "debugpy", version: "1.8.22",
         url: "https://files.pythonhosted.org/packages/56/3d/c7dc9f35bc9e22cdb53679f844bee40fd5cff871862f60595869a433400d/debugpy-1.8.22-py2.py3-none-any.whl",
         digest: .sha256("a9e9d3550e15ca479c59333e90845029190531f0cacfedab3b815a57bd913947"),
         destination: "debugpy"),
    // 0.28 targets .NET 10 LTS; ChillIt starts it with roll-forward so newer runtimes work too.
    Tool(name: "csharp-ls", version: "0.28.0",
         url: "https://api.nuget.org/v3-flatcontainer/csharp-ls/0.28.0/csharp-ls.0.28.0.nupkg",
         digest: .sha512Base64("oTi5yPnendY0PpsNDI9NUWN7un44YGt8Kwix2R6O76OfEhIwV/ZiX0JYErQ2HlKEG9KFZwTsEn/1AUTOBRcKmQ=="),
         destination: "csharp-ls"),
]

#if os(macOS)
let specific: [Tool] = [
    Tool(name: "Node.js (for language servers)", version: "26.15.0",
         url: "https://nodejs.org/dist/v26.15.0/node-v26.15.0-darwin-arm64.tar.gz",
         digest: .sha256("6de622de10ad1bd66a25d6d5d9cef09aafc9b9985a79e83dfa0d52f0c93be406"),
         destination: "node", keep: ["bin/node", "LICENSE", "bin/npm", "bin/npx", "lib/node_modules/npm"], executables: ["bin/node"]),
    // JDT LS 1.64 requires Java 25.
    Tool(name: "Temurin JRE (for JVM tools)", version: "25.0.5+8",
         url: "https://github.com/adoptium/temurin25-binaries/releases/download/jdk-25.0.5%2B8/OpenJDK25U-jre_aarch64_mac_hotspot_25.0.5_8.tar.gz",
         digest: .sha256("72ebd76b502c849e88dea39afae51baf5f82f2b5b1b6389c28ea707b20451bce"),
         destination: "jre", jdkHome: true, executables: ["bin/java"]),
    // The Kotlin compiler inside Kotlin LS 1.3.13 rejects Java 25, so the Kotlin tools get Java 21.
    Tool(name: "Temurin JRE (for Kotlin tools)", version: "21.0.13.1+2",
         url: "https://github.com/adoptium/temurin21-binaries/releases/download/jdk-21.0.13.1%2B2/OpenJDK21U-jre_aarch64_mac_hotspot_21.0.13.1_2.tar.gz",
         digest: .sha256("848feb1906c7de79de4f8391636042193fbd46eff86e26299506c4656f62c260"),
         destination: "jre-kotlin", jdkHome: true, executables: ["bin/java"]),
    Tool(name: "clangd", version: "23.1.0",
         url: "https://github.com/clangd/clangd/releases/download/23.1.0/clangd-mac-23.1.0.zip",
         digest: .sha256("1082e6638223b785ca2daf0939f13afcd0bb95c84ee9a4bbaff4745365159253"),
         destination: "clangd", executables: ["bin/clangd"]),
    Tool(name: "netcoredbg", version: "3.2.0-1092",
         url: "https://github.com/Samsung/netcoredbg/releases/download/3.2.0-1092/netcoredbg-osx-arm64.zip",
         digest: .sha256("f4fa33b3ff874910cc184b4bb3b9c56d0abdf5c6521cee0b144d7c6e4a6e59ea"),
         destination: "netcoredbg", executables: ["netcoredbg"]),
]
#elseif os(Linux)
let specific: [Tool] = [
    Tool(name: "Node.js (for language servers)", version: "26.15.0",
         url: "https://nodejs.org/dist/v26.15.0/node-v26.15.0-linux-x64.tar.gz",
         digest: .sha256("a531f5c08156828506cb0db029ef0ed4c4411482a2961763bcb1408ff2dbc0c0"),
         destination: "node", keep: ["bin/node", "LICENSE", "bin/npm", "bin/npx", "lib/node_modules/npm"], executables: ["bin/node"]),
    // JDT LS 1.64 requires Java 25.
    Tool(name: "Temurin JRE (for JVM tools)", version: "25.0.5+8",
         url: "https://github.com/adoptium/temurin25-binaries/releases/download/jdk-25.0.5%2B8/OpenJDK25U-jre_x64_linux_hotspot_25.0.5_8.tar.gz",
         digest: .sha256("6fac98f0c8202efc3135a9e9e42aa61963ec42d1c5cbb40caf231e7b14a24ef6"),
         destination: "jre", executables: ["bin/java"]),
    // The Kotlin compiler inside Kotlin LS 1.3.13 rejects Java 25, so the Kotlin tools get Java 21.
    Tool(name: "Temurin JRE (for Kotlin tools)", version: "21.0.13.1+2",
         url: "https://github.com/adoptium/temurin21-binaries/releases/download/jdk-21.0.13.1%2B2/OpenJDK21U-jre_x64_linux_hotspot_21.0.13.1_2.tar.gz",
         digest: .sha256("18f44fab9065217f3ba61d0eef8a7b5f3c3713aa7293001b0d4ac10ede3850f0"),
         destination: "jre-kotlin", executables: ["bin/java"]),
    Tool(name: "clangd", version: "23.1.0",
         url: "https://github.com/clangd/clangd/releases/download/23.1.0/clangd-linux-23.1.0.zip",
         digest: .sha256("e53b1a96196095faedb7642cf64964f7fb9ad4a0c1f00dd2c172a3d9dcbafdfd"),
         destination: "clangd", executables: ["bin/clangd"]),
    Tool(name: "netcoredbg", version: "3.2.0-1092",
         url: "https://github.com/Samsung/netcoredbg/releases/download/3.2.0-1092/netcoredbg-linux-amd64.tar.gz",
         digest: .sha256("080eb3b2d2152465f599d3b33d1ee6e747794e11cc0a3773ec689f5e5f2c5afa"),
         destination: "netcoredbg", executables: ["netcoredbg"]),
]
#else
let specific: [Tool] = [
    Tool(name: "Node.js (for language servers)", version: "26.15.0",
         url: "https://nodejs.org/dist/v26.15.0/node-v26.15.0-win-x64.zip",
         digest: .sha256("879421a4c4fc4c77a55c8e12ac1e1dadb3c4d4a52292d89d86a853468ba97f53"),
         destination: "node", keep: ["node.exe", "LICENSE", "node_modules/npm", "npm.cmd", "npx.cmd"]),
    // JDT LS 1.64 requires Java 25.
    Tool(name: "Temurin JRE (for JVM tools)", version: "25.0.5+8",
         url: "https://github.com/adoptium/temurin25-binaries/releases/download/jdk-25.0.5%2B8/OpenJDK25U-jre_x64_windows_hotspot_25.0.5_8.zip",
         digest: .sha256("da78d54a2fcdbba1e92d5e3f07dd30236f96297891c4a21a781c3f38f5c0beae"),
         destination: "jre"),
    // The Kotlin compiler inside Kotlin LS 1.3.13 rejects Java 25, so the Kotlin tools get Java 21.
    Tool(name: "Temurin JRE (for Kotlin tools)", version: "21.0.13.1+2",
         url: "https://github.com/adoptium/temurin21-binaries/releases/download/jdk-21.0.13.1%2B2/OpenJDK21U-jre_x64_windows_hotspot_21.0.13.1_2.zip",
         digest: .sha256("e15ee1e54a5a3b38027a09cedfa87bc3348d7dd3ce50866dd3d9671d7fffc6c1"),
         destination: "jre-kotlin"),
    Tool(name: "clangd", version: "23.1.0",
         url: "https://github.com/clangd/clangd/releases/download/23.1.0/clangd-windows-23.1.0.zip",
         digest: .sha256("23412a240756a162e7b98a282f36aa2a23a88db5ce16a0cbc4fef7253768c810"),
         destination: "clangd"),
    Tool(name: "netcoredbg", version: "3.2.0-1092",
         url: "https://github.com/Samsung/netcoredbg/releases/download/3.2.0-1092/netcoredbg-win64.zip",
         digest: .sha256("3c410a45fa502415203a94fcb88654af65bf8e3dac158a5527a722e7a6b9274a"),
         destination: "netcoredbg"),
]
#endif

// MARK: - Helpers

struct Failure: Error, CustomStringConvertible {
    let description: String
}

let fm = FileManager.default

func which(_ name: String) -> URL? {
    let env = ProcessInfo.processInfo.environment
    let path = env["PATH"] ?? env["Path"] ?? ""
    #if os(Windows)
    let separator: Character = ";"
    let names = [name + ".exe", name]
    #else
    let separator: Character = ":"
    let names = [name]
    #endif
    for folder in path.split(separator: separator) {
        for candidate in names {
            let url = URL(fileURLWithPath: String(folder)).appendingPathComponent(candidate)
            if fm.isExecutableFile(atPath: url.path) { return url }
        }
    }
    return nil
}

@discardableResult
func run(_ tool: String, _ arguments: [String], quiet: Bool = false, path prefix: URL? = nil) throws -> String {
    guard let executable = tool.contains("/") ? URL(fileURLWithPath: tool) : which(tool) else {
        throw Failure(description: "\(tool) was not found on PATH.")
    }
    let process = Process()
    process.executableURL = executable
    process.arguments = arguments
    if let prefix {
        // Put a folder first on PATH, for child processes that look a tool up by name.
        var env = ProcessInfo.processInfo.environment
        #if os(Windows)
        let key = env.keys.first { $0.uppercased() == "PATH" } ?? "Path"
        let separator = ";"
        #else
        let key = "PATH"
        let separator = ":"
        #endif
        env[key] = prefix.path + separator + (env[key] ?? "")
        process.environment = env
    }
    let output = Pipe()
    process.standardOutput = output
    if quiet { process.standardError = FileHandle.nullDevice }
    try process.run()
    let data = output.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else {
        throw Failure(description: "\(tool) \(arguments.first ?? "") exited with \(process.terminationStatus).")
    }
    return String(decoding: data, as: UTF8.self)
}

func hexDigest(_ file: URL, bits: Int) throws -> String {
    #if os(Windows)
    let name = bits == 1 ? "SHA1" : "SHA\(bits)"
    let lines = try run("certutil", ["-hashfile", file.path, name]).split(whereSeparator: \.isNewline)
    guard lines.count > 1 else { throw Failure(description: "certutil returned no hash for \(file.lastPathComponent).") }
    return lines[1].replacingOccurrences(of: " ", with: "").lowercased()
    #elseif os(Linux)
    let output = try run("sha\(bits)sum", [file.path])
    return String(output.prefix { !$0.isWhitespace }).lowercased()
    #else
    let output = try run("/usr/bin/shasum", ["-a", String(bits), file.path])
    return String(output.prefix { !$0.isWhitespace }).lowercased()
    #endif
}

func base64(hex: String) -> String {
    var bytes: [UInt8] = []
    var index = hex.startIndex
    while index < hex.endIndex {
        let next = hex.index(index, offsetBy: 2)
        bytes.append(UInt8(hex[index..<next], radix: 16) ?? 0)
        index = next
    }
    return Data(bytes).base64EncodedString()
}

/// Returns nil when the file matches; otherwise a description of the problem.
func verify(_ file: URL, _ digest: Digest?) throws -> String? {
    switch digest {
    case .sha256(let expected):
        let actual = try hexDigest(file, bits: 256)
        return actual == expected.lowercased() ? nil : "SHA-256 \(actual), expected \(expected)"
    case .sha1(let expected):
        let actual = try hexDigest(file, bits: 1)
        return actual == expected.lowercased() ? nil : "SHA-1 \(actual), expected \(expected)"
    case .sha512Base64(let expected):
        let actual = base64(hex: try hexDigest(file, bits: 512))
        return actual == expected ? nil : "SHA-512 \(actual), expected \(expected)"
    case nil:
        print("    ! no published checksum; SHA-256 is \(try hexDigest(file, bits: 256))")
        return nil
    }
}

/// The single top-level folder of an archive, or the folder itself.
func contentRoot(_ folder: URL) throws -> URL {
    let entries = try fm.contentsOfDirectory(atPath: folder.path).filter { !$0.hasPrefix(".") && $0 != "__MACOSX" }
    var isDirectory: ObjCBool = false
    if entries.count == 1, fm.fileExists(atPath: folder.appendingPathComponent(entries[0]).path, isDirectory: &isDirectory),
       isDirectory.boolValue {
        return folder.appendingPathComponent(entries[0], isDirectory: true)
    }
    return folder
}

func install(_ tool: Tool, into bundle: URL, downloads: URL) throws {
    print("• \(tool.name) \(tool.version)")
    let archive = downloads.appendingPathComponent(URL(string: tool.url)!.lastPathComponent.removingPercentEncoding!)
    if fm.fileExists(atPath: archive.path), try verify(archive, tool.digest) == nil {
        print("    cached")
    } else {
        try? fm.removeItem(at: archive)
        try run("curl", ["-fL", "--retry", "3", "--progress-bar", "-o", archive.path, tool.url])
        if let problem = try verify(archive, tool.digest) {
            try? fm.removeItem(at: archive)
            throw Failure(description: "\(tool.name): checksum mismatch (\(problem)).")
        }
    }

    let destination = bundle.appendingPathComponent(tool.destination, isDirectory: true)
    try? fm.removeItem(at: destination)
    if let file = tool.file {
        try fm.createDirectory(at: destination, withIntermediateDirectories: true)
        try fm.copyItem(at: archive, to: destination.appendingPathComponent(file))
        return
    }

    let scratch = bundle.appendingPathComponent(".extract-\(tool.destination)", isDirectory: true)
    try? fm.removeItem(at: scratch)
    try fm.createDirectory(at: scratch, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: scratch) }
    #if os(Linux)
    try run("bsdtar", ["-xf", archive.path, "-C", scratch.path])
    #else
    try run("tar", ["-xf", archive.path, "-C", scratch.path])
    #endif
    var root = try contentRoot(scratch)
    if tool.jdkHome {
        let home = root.appendingPathComponent("Contents/Home", isDirectory: true)
        if fm.fileExists(atPath: home.path) { root = home }
    }
    if let keep = tool.keep {
        for path in keep {
            let source = root.appendingPathComponent(path)
            guard fm.fileExists(atPath: source.path) else { throw Failure(description: "\(tool.name): \(path) is missing.") }
            let target = destination.appendingPathComponent(path)
            try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.moveItem(at: source, to: target)
        }
    } else {
        try fm.moveItem(at: root, to: destination)
    }
    #if !os(Windows)
    for path in tool.executables {
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: destination.appendingPathComponent(path).path)
    }
    #endif
}

// MARK: - Web language servers

/// npm packages installed into `web/node_modules` with the bundled Node.js and npm.
/// npm checks each package against the registry's integrity hash.
let webPackages: [(name: String, version: String)] = [
    // TypeScript 7 is the native compiler without tsserver; the language server drives 5.x.
    ("typescript", "5.9.3"),
    ("typescript-language-server", "6.1.0"),
    ("vscode-langservers-extracted", "4.10.0"),
    ("@tailwindcss/language-server", "0.16.0"),
]

func installWebServers(into bundle: URL) throws {
    print("• Web language servers (npm)")
    #if os(Windows)
    let node = bundle.appendingPathComponent("node/node.exe")
    let npm = bundle.appendingPathComponent("node/node_modules/npm/bin/npm-cli.js")
    #else
    let node = bundle.appendingPathComponent("node/bin/node")
    let npm = bundle.appendingPathComponent("node/lib/node_modules/npm/bin/npm-cli.js")
    #endif
    let web = bundle.appendingPathComponent("web", isDirectory: true)
    try? fm.removeItem(at: web)
    try fm.createDirectory(at: web, withIntermediateDirectories: true)
    // A package.json keeps npm from walking up into a parent folder's project.
    try Data(#"{ "name": "chillit-web-tools", "private": true }"#.utf8).write(to: web.appendingPathComponent("package.json"))
    // Install scripts of the packages call `node` by name: they get the bundled one, not whatever is on PATH.
    _ = try run(node.path, [npm.path, "install", "--prefix", web.path, "--no-audit", "--no-fund", "--omit=dev",
                            "--no-package-lock", "--loglevel=error"] + webPackages.map { "\($0.name)@\($0.version)" },
                path: node.deletingLastPathComponent())
}

// MARK: - Main

guard platform != "unsupported" else {
    print("Bundled tools are available for macOS on Apple Silicon, Windows x64 and Linux x64.")
    exit(1)
}

let scriptFolder = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
var bundle = scriptFolder.deletingLastPathComponent().appendingPathComponent("Tools/\(platform)", isDirectory: true)
if let flag = CommandLine.arguments.firstIndex(of: "--output"), CommandLine.arguments.indices.contains(flag + 1) {
    bundle = URL(fileURLWithPath: CommandLine.arguments[flag + 1], isDirectory: true)
}
let downloads = bundle.deletingLastPathComponent().appendingPathComponent(".downloads", isDirectory: true)
let manifest = bundle.appendingPathComponent("tools.json")

do {
    try fm.createDirectory(at: bundle, withIntermediateDirectories: true)
    try fm.createDirectory(at: downloads, withIntermediateDirectories: true)
    // The manifest marks a complete bundle; ChillIt ignores the folder until it is written.
    try? fm.removeItem(at: manifest)
    let tools = common + specific
    for tool in tools { try install(tool, into: bundle, downloads: downloads) }
    try installWebServers(into: bundle)
    let entries = tools.map { ["name": $0.name, "version": $0.version, "folder": $0.destination] }
        + webPackages.map { ["name": $0.name, "version": $0.version, "folder": "web"] }
    let data = try JSONSerialization.data(withJSONObject: ["platform": platform, "tools": entries],
                                          options: [.prettyPrinted, .sortedKeys])
    try data.write(to: manifest)
    print("Bundled tools are ready in \(bundle.path)")
} catch {
    print("error: \(error)")
    exit(1)
}
