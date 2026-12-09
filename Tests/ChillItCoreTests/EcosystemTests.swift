@testable import ChillItCore
import Foundation
import Testing

struct EcosystemTests {
    @Test
    func readsNuGetFrameworkVersionsAndCentralOverrides() throws {
        let first: JSONValue = [
            "Properties": ["ManagePackageVersionsCentrally": "true"],
            "Items": [
                "PackageReference": [["Identity": "Common"], ["Identity": "Override", "VersionOverride": "4.0.1"]],
                "PackageVersion": [["Identity": "common", "Version": "2.0.0"],
                                   ["Identity": "Override", "Version": "3.0.0"]]
            ]
        ]
        let second: JSONValue = [
            "Properties": ["ManagePackageVersionsCentrally": "true"],
            "Items": [
                "PackageReference": [["Identity": "Common"]],
                "PackageVersion": [["Identity": "Common", "Version": "2.1.0"]]
            ]
        ]
        let state = NuGetClient.installed(from: [first, second])
        #expect(state.usesCentralVersions)
        #expect(state.packages.map(\.id) == ["Common", "Override"])
        #expect(state.packages.map(\.version) == ["2.0.0, 2.1.0", "4.0.1"])

        let plain = NuGetClient.installed(from: [
            ["Items": ["PackageReference": [["Identity": "Plain", "Version": "1.2.3"]]]]
        ])
        #expect(!plain.usesCentralVersions)
        #expect(plain.packages.first?.version == "1.2.3")
    }

    @Test
    func deduplicatesSearchResultsAcrossFeeds() throws {
        let results = try NuGetClient.searchResults([
            "searchResult": [
                ["sourceName": "one", "packages": [["id": "Package", "latestVersion": "2.0.0"]]],
                ["sourceName": "two", "packages": [["id": "package", "latestVersion": "2.0.0"],
                                                   ["id": "Package", "latestVersion": "1.0.0"]]]
            ]
        ])
        #expect(results.map(\.version) == ["2.0.0", "1.0.0"])
        #expect(results.map(\.source) == ["one", "two"])
    }

    #if os(macOS)
    @Test
    func convertsXcodeSchemesAndTargetsToConfigurations() throws {
        let location = URL(fileURLWithPath: "/tmp/project/Example.xcodeproj", isDirectory: true)
        let metadata = try XcodeProject.metadata(from: """
        Resolve Package Graph
        {"project":{"schemes":["App"],"targets":["App","Helper"],"configurations":["Release","Debug"]}}
        """, location: location)
        #expect(metadata.schemes == ["App"])
        #expect(metadata.targets == ["App", "Helper"])
        #expect(metadata.runConfigurations.map(\.kind) == [.xcodeRun, .xcodeBuild, .xcodeBuild])
        #expect(metadata.runConfigurations[0].command.contains("platform=macOS"))
        #expect(metadata.runConfigurations[2].command.contains("Helper"))
    }

    @Test
    func picksExecutableFromXcodeBuildSettings() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("xcode-product-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let executable = directory.appendingPathComponent("Tool")
        try FileIOGate.write(Data("#!/bin/sh\n".utf8), to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
        let settings: JSONValue = [
            ["buildSettings": ["TARGET_NAME": "Library", "MACH_O_TYPE": "mh_dylib"]],
            ["buildSettings": ["TARGET_NAME": "App", "MACH_O_TYPE": "mh_execute", "PLATFORM_NAME": "iphoneos"]],
            ["buildSettings": ["TARGET_NAME": "Tool", "MACH_O_TYPE": "mh_execute", "PLATFORM_NAME": "macosx",
                               "EXECUTABLE_PATH": "Tool", "TARGET_BUILD_DIR": .string(directory.path)]]
        ]
        let selected = try XcodeProject.executable(from: String(decoding: settings.encoded(), as: UTF8.self), preferredTarget: "App")
        #expect(selected == executable)
    }
    #endif
}
