// swift-tools-version: 6.3
import PackageDescription

let package = Package(
    name: "ChillItIDE",
    platforms: [.macOS("26.0")],
    products: [
        .executable(name: "ChillItIDE", targets: ["ChillItIDE"])
    ],
    dependencies: [
        .package(path: "../AlloyUI")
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
