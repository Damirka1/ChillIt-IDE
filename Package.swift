// swift-tools-version: 6.4
import Foundation
import PackageDescription

let packageDir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
let alloyUIPath: String = {
    if let env = ProcessInfo.processInfo.environment["ALLOYUI_PATH"], !env.isEmpty {
        return env
    }
    for candidate in ["../AlloyUI", "../Mobile/IOS/AlloyUI"] {
        let resolved = packageDir.appendingPathComponent(candidate).standardizedFileURL.path
        if FileManager.default.fileExists(atPath: resolved) {
            return candidate
        }
    }
    return "../AlloyUI"
}()

// The window tests draw with Metal into memory, so they exist on macOS only.
#if os(macOS)
let windowTests: [Target] = [
    .testTarget(name: "ChillItIDETests", dependencies: ["ChillItIDE", "ChillItCore",
                                                        .product(name: "AlloyApp", package: "AlloyUI")])
]
#else
let windowTests: [Target] = []
#endif

let package = Package(
    name: "ChillItIDE",
    platforms: [.macOS("26.0")],
    products: [
        .executable(name: "ChillItIDE", targets: ["ChillItIDE"])
    ],
    dependencies: [
        .package(path: alloyUIPath)
    ],
    targets: [
        // The video decoder for Windows (Media Foundation) and Linux (FFmpeg, loaded at run time).
        .target(name: "CVideoDecoder", linkerSettings: [
            .linkedLibrary("dl", .when(platforms: [.linux])),
            .linkedLibrary("mfplat", .when(platforms: [.windows])),
            .linkedLibrary("mfuuid", .when(platforms: [.windows])),
            .linkedLibrary("ole32", .when(platforms: [.windows]))
        ]),
        .target(name: "CSystemSQLite", linkerSettings: [
            .linkedLibrary("winsqlite3", .when(platforms: [.windows])),
            .linkedLibrary("sqlite3", .when(platforms: [.macOS, .linux]))
        ]),
        .target(name: "ChillItCore", dependencies: ["CVideoDecoder", "CSystemSQLite"]),
        .executableTarget(
            name: "ChillItIDE",
            dependencies: [
                "ChillItCore",
                .product(name: "AlloyApp", package: "AlloyUI")
            ],
            resources: [.copy("Resources/Fonts")]
        ),
        .testTarget(name: "ChillItCoreTests", dependencies: ["ChillItCore"])
    ] + windowTests
)
