import AlloyApp
import ChillItCore
import Foundation

/// Builds grouped, icon-decorated `PickerItem` entries for the Project Tree view selector
/// ("Views" + "Projects" with per-ecosystem icons and test-project flask badges).
@MainActor
enum ProjectTreePickerPresenter {
    struct Result {
        let options: [ProjectTreeView]
        let items: [PickerItem]
        let selectedOptionIndex: Int
    }

    static func build(
        workspaceName: String,
        selectedView: ProjectTreeView,
        index: ProjectTreeIndex?,
        appearance: Appearance
    ) -> Result {
        let dark = appearance == .dark
        let palette = ChillPalette.of(appearance)
        let icons = ChillIcons.shared
        let testFlaskTex = icons.uiGlyph("tool-tests")

        var options: [ProjectTreeView] = [.workspace, .allFiles, .sources, .tests]
        let projects = index?.projectInfos ?? []
        var projectViews = projects.map { ProjectTreeView.project($0.path) }
        if !options.contains(selectedView) && !projectViews.contains(selectedView) {
            projectViews.append(selectedView)
        }
        options += projectViews

        var items: [PickerItem] = [.sectionHeader(L("Views"))]
        items.append(PickerItem(
            title: ProjectTreeView.workspace.title(workspace: workspaceName),
            icon: .folder,
            iconColor: palette.accent,
            iconTexture: icons.uiGlyph("tool-project"),
            iconIsTemplate: true
        ))
        items.append(PickerItem(
            title: ProjectTreeView.allFiles.title(workspace: workspaceName),
            icon: .file,
            iconColor: palette.textSecondary,
            iconTexture: icons.uiGlyph("new-file"),
            iconIsTemplate: true
        ))
        items.append(PickerItem(
            title: ProjectTreeView.sources.title(workspace: workspaceName),
            icon: .code,
            iconColor: palette.info,
            iconTexture: icons.folderIcon(forFolderName: "src", isOpen: false, dark: dark) ?? icons.uiGlyph("tool-structure"),
            iconIsTemplate: icons.folderIcon(forFolderName: "src", isOpen: false, dark: dark) == nil
        ))
        items.append(PickerItem(
            title: ProjectTreeView.tests.title(workspace: workspaceName),
            icon: .check,
            iconColor: palette.success,
            iconTexture: testFlaskTex,
            iconIsTemplate: true
        ))

        if !projectViews.isEmpty {
            items.append(.divider())
            items.append(.sectionHeader(L("Projects")))
            for view in projectViews {
                guard case .project(let path) = view else { continue }
                let info = index?.projectInfo(for: path)
                let kind = info?.kind ?? .unknown
                let isTest = info?.isTest ?? false
                let sampleFile = representativeFileName(for: kind)
                let badge = ChillPalette.fileBadge(for: sampleFile)
                let tex = icons.fileIcon(forFileName: sampleFile, dark: dark)
                items.append(PickerItem(
                    title: view.title(workspace: workspaceName),
                    icon: badge.icon,
                    iconColor: badge.color,
                    iconTexture: tex,
                    iconIsTemplate: false,
                    badgeTexture: isTest ? testFlaskTex : nil,
                    badgeIcon: isTest ? .check : nil,
                    badgeColor: isTest ? palette.success : nil
                ))
            }
        }

        let selectedIdx = options.firstIndex(of: selectedView) ?? 0
        return Result(options: options, items: items, selectedOptionIndex: selectedIdx)
    }

    /// Maps each `ProjectKind` to a canonical file name so `ChillIcons` and `ChillPalette.fileBadge`
    /// render the exact same ecosystem icon as the file tree.
    static func representativeFileName(for kind: ProjectKind) -> String {
        switch kind {
        case .csharp: "App.csproj"
        case .fsharp: "App.fsproj"
        case .vb: "App.vbproj"
        case .cpp: "CMakeLists.txt"
        case .swift: "Package.swift"
        case .xcode: "App.xcodeproj"
        case .gradle: "build.gradle.kts"
        case .maven: "pom.xml"
        case .python: "main.py"
        case .node: "package.json"
        case .meson: "meson.build"
        case .make: "Makefile"
        case .web: "index.html"
        case .unknown: "project.txt"
        }
    }
}
