// swift-tools-version: 6.3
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
        .target(name: "ChillItCore"),
        .executableTarget(
            name: "ChillItIDE",
            dependencies: [
                "ChillItCore",
                .product(name: "AlloyApp", package: "AlloyUI")
            ],
            resources: [.copy("Resources/Fonts")]
        ),
        .testTarget(name: "ChillItCoreTests", dependencies: ["ChillItCore"])
    ]
)
