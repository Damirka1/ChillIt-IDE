import Foundation

public enum TabTitles {
    /// Names for the tabs of open files. Files with the same name also show their folder, so two
    /// `appsettings.json` are told apart; as little of it as makes them differ.
    public static func titles(for files: [URL], in root: URL?) -> [String] {
        let folders = files.map { file -> [Substring] in
            let folder = file.deletingLastPathComponent()
            if let root {
                if let relative = WorkspacePaths.relative(folder, to: root) { return relative.split(separator: "/") }
                if WorkspacePaths.relative(file, to: root) == file.lastPathComponent { return [] }
            }
            return WorkspacePaths.display(folder).split(separator: "/")
        }
        let groups = Dictionary(grouping: files.indices) { files[$0].lastPathComponent }
        return files.indices.map { index in
            let name = files[index].lastPathComponent
            let others = (groups[name] ?? []).filter { $0 != index && folders[$0] != folders[index] }
            guard !others.isEmpty else { return name }
            let own = folders[index]
            guard !own.isEmpty else { return name + "  ./" }
            let length = (1...own.count).first { length in
                !others.contains { folders[$0].suffix(length).elementsEqual(own.suffix(length)) }
            } ?? own.count
            return name + "  " + (length < own.count ? "…/" : "") + own.suffix(length).joined(separator: "/") + "/"
        }
    }
}
