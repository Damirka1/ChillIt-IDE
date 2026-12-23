import Foundation

/// What a project looked like when you last left it: reopened when you switch back to it.
public struct ProjectState: Codable, Equatable, Sendable {
    public struct Bookmark: Codable, Equatable, Sendable {
        public var line: Int
        /// What was on the line, for the list.
        public var text: String

        public init(line: Int, text: String) {
            self.line = line
            self.text = text
        }
    }

    public var openFiles: [WorkspaceSession.OpenFile]
    public var activeFile: String?
    /// Name of the selected run configuration.
    public var runConfiguration: String?
    /// `AndroidDevice.id` of the device Android apps run on.
    public var androidDevice: String?
    /// Folders expanded in the project tree (absolute paths).
    public var expandedFolders: [String]
    public var treeView: ProjectTreeView
    public var bottomPanelVisible: Bool
    /// Bottom tool window: "run", "debug", "terminal", "git", "tests", "packages", "problems".
    public var bottomTool: String?
    /// Breakpoints by file (absolute path).
    public var breakpoints: [String: [SourceBreakpoint]]
    /// Bookmarks by file (absolute path).
    public var bookmarks: [String: [Bookmark]]
    /// The chat with the AI Assistant that was open.
    public var chat: UUID?

    public init(openFiles: [WorkspaceSession.OpenFile] = [], activeFile: String? = nil, runConfiguration: String? = nil,
                expandedFolders: [String] = [], treeView: ProjectTreeView = .workspace,
                bottomPanelVisible: Bool = false, bottomTool: String? = nil, androidDevice: String? = nil,
                breakpoints: [String: [SourceBreakpoint]] = [:], bookmarks: [String: [Bookmark]] = [:], chat: UUID? = nil) {
        self.bookmarks = bookmarks
        self.openFiles = openFiles
        self.activeFile = activeFile
        self.runConfiguration = runConfiguration
        self.expandedFolders = expandedFolders
        self.treeView = treeView
        self.bottomPanelVisible = bottomPanelVisible
        self.bottomTool = bottomTool
        self.androidDevice = androidDevice
        self.breakpoints = breakpoints
        self.chat = chat
    }

    private enum CodingKeys: String, CodingKey {
        case openFiles, activeFile, runConfiguration, expandedFolders, treeView, bottomPanelVisible, bottomTool, androidDevice, breakpoints, bookmarks, chat
    }

    /// Tolerates fields added later.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        openFiles = try c.decodeIfPresent([WorkspaceSession.OpenFile].self, forKey: .openFiles) ?? []
        activeFile = try c.decodeIfPresent(String.self, forKey: .activeFile)
        runConfiguration = try c.decodeIfPresent(String.self, forKey: .runConfiguration)
        expandedFolders = try c.decodeIfPresent([String].self, forKey: .expandedFolders) ?? []
        treeView = (try? c.decode(ProjectTreeView.self, forKey: .treeView)) ?? .workspace
        bottomPanelVisible = try c.decodeIfPresent(Bool.self, forKey: .bottomPanelVisible) ?? false
        bottomTool = try c.decodeIfPresent(String.self, forKey: .bottomTool)
        androidDevice = try c.decodeIfPresent(String.self, forKey: .androidDevice)
        breakpoints = (try? c.decodeIfPresent([String: [SourceBreakpoint]].self, forKey: .breakpoints)) ?? [:]
        bookmarks = (try? c.decodeIfPresent([String: [Bookmark]].self, forKey: .bookmarks)) ?? [:]
        chat = try? c.decodeIfPresent(UUID.self, forKey: .chat)
    }

    /// The state without files and folders that no longer exist.
    public func existingOnly(fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) -> ProjectState {
        var copy = self
        copy.openFiles = copy.openFiles.filter { fileExists($0.path) }
        copy.expandedFolders = copy.expandedFolders.filter(fileExists)
        copy.breakpoints = copy.breakpoints.filter { fileExists($0.key) }
        copy.bookmarks = copy.bookmarks.filter { fileExists($0.key) }
        if let active = copy.activeFile, !copy.openFiles.contains(where: { $0.path == active }) {
            copy.activeFile = copy.openFiles.last?.path
        }
        return copy
    }
}

/// Per-project states, keyed by the project folder (case-insensitive), most recent first.
public struct ProjectStateStore: Codable, Equatable, Sendable {
    public static let maxProjects = 30

    private var entries: [Entry]

    private struct Entry: Codable, Equatable, Sendable {
        var folder: String
        var state: ProjectState
    }

    public init() { entries = [] }

    private static func key(_ folder: String) -> String {
        var path = folder.replacingOccurrences(of: "\\", with: "/").lowercased()
        while path.count > 1, path.hasSuffix("/") { path.removeLast() }
        return path
    }

    public func state(for folder: String) -> ProjectState? {
        let key = Self.key(folder)
        return entries.first { Self.key($0.folder) == key }?.state
    }

    /// Stores `state` for `folder` and moves it to the front; the oldest projects drop off.
    public mutating func set(_ state: ProjectState, for folder: String) {
        let key = Self.key(folder)
        entries.removeAll { Self.key($0.folder) == key }
        entries.insert(Entry(folder: folder, state: state), at: 0)
        if entries.count > Self.maxProjects { entries.removeLast(entries.count - Self.maxProjects) }
    }

    public var folders: [String] { entries.map(\.folder) }

    public static func load(from data: Data?) -> ProjectStateStore {
        guard let data, let store = try? JSONDecoder().decode(ProjectStateStore.self, from: data) else { return .init() }
        return store
    }

    public func encoded() -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return (try? encoder.encode(self)) ?? Data()
    }
}
