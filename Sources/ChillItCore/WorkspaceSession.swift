import Foundation

/// What ChillIt restores on the next launch: the folder, open files with their
/// caret positions, the active file and the panel layout.
public struct WorkspaceSession: Codable, Equatable, Sendable {
    public struct OpenFile: Codable, Equatable, Sendable {
        public var path: String
        public var line: Int
        public var column: Int
        /// Pinned tab (kept at the start of the tab bar).
        public var pinned: Bool

        public init(path: String, line: Int = 0, column: Int = 0, pinned: Bool = false) {
            self.path = path
            self.line = max(0, line)
            self.column = max(0, column)
            self.pinned = pinned
        }

        private enum CodingKeys: String, CodingKey { case path, line, column, pinned }

        public init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            self.init(path: try c.decode(String.self, forKey: .path),
                      line: try c.decodeIfPresent(Int.self, forKey: .line) ?? 0,
                      column: try c.decodeIfPresent(Int.self, forKey: .column) ?? 0,
                      pinned: try c.decodeIfPresent(Bool.self, forKey: .pinned) ?? false)
        }

        public func encode(to encoder: any Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(path, forKey: .path)
            try c.encode(line, forKey: .line)
            try c.encode(column, forKey: .column)
            if pinned { try c.encode(pinned, forKey: .pinned) }
        }
    }

    public var folder: String?
    public var openFiles: [OpenFile]
    public var activeFile: String?
    public var sidebarVisible: Bool
    public var sidebarFraction: Double
    public var bottomPanelVisible: Bool
    public var bottomPanelFraction: Double
    /// The chat was in the middle of the window instead of the editor.
    public var chatMode: Bool
    /// The file in the other half of a split editor.
    public var splitFile: String?
    public var splitIsVertical: Bool
    public var splitIsFirst: Bool
    public var splitFraction: Double

    public init(folder: String? = nil, openFiles: [OpenFile] = [], activeFile: String? = nil,
                sidebarVisible: Bool = true, sidebarFraction: Double = 0.24,
                bottomPanelVisible: Bool = false, bottomPanelFraction: Double = 0.72, chatMode: Bool = false,
                splitFile: String? = nil, splitIsVertical: Bool = false, splitIsFirst: Bool = true, splitFraction: Double = 0.5) {
        self.folder = folder
        self.openFiles = openFiles
        self.activeFile = activeFile
        self.sidebarVisible = sidebarVisible
        self.sidebarFraction = sidebarFraction
        self.bottomPanelVisible = bottomPanelVisible
        self.bottomPanelFraction = bottomPanelFraction
        self.chatMode = chatMode
        self.splitFile = splitFile
        self.splitIsVertical = splitIsVertical
        self.splitIsFirst = splitIsFirst
        self.splitFraction = splitFraction
        normalize()
    }

    /// Tolerates fields added later: a session of an earlier version still opens.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(folder: try c.decodeIfPresent(String.self, forKey: .folder),
                  openFiles: try c.decodeIfPresent([OpenFile].self, forKey: .openFiles) ?? [],
                  activeFile: try c.decodeIfPresent(String.self, forKey: .activeFile),
                  sidebarVisible: try c.decodeIfPresent(Bool.self, forKey: .sidebarVisible) ?? true,
                  sidebarFraction: try c.decodeIfPresent(Double.self, forKey: .sidebarFraction) ?? 0.24,
                  bottomPanelVisible: try c.decodeIfPresent(Bool.self, forKey: .bottomPanelVisible) ?? false,
                  bottomPanelFraction: try c.decodeIfPresent(Double.self, forKey: .bottomPanelFraction) ?? 0.72,
                  chatMode: try c.decodeIfPresent(Bool.self, forKey: .chatMode) ?? false,
                  splitFile: try c.decodeIfPresent(String.self, forKey: .splitFile),
                  splitIsVertical: try c.decodeIfPresent(Bool.self, forKey: .splitIsVertical) ?? false,
                  splitIsFirst: try c.decodeIfPresent(Bool.self, forKey: .splitIsFirst) ?? true,
                  splitFraction: try c.decodeIfPresent(Double.self, forKey: .splitFraction) ?? 0.5)
    }

    public static let maxOpenFiles = 30

    /// Keeps fractions usable, drops duplicates and caps the number of tabs.
    public mutating func normalize() {
        if !(0.1...0.6).contains(sidebarFraction) { sidebarFraction = 0.24 }
        if !(0.3...0.9).contains(bottomPanelFraction) { bottomPanelFraction = 0.72 }
        var seen = Set<String>()
        openFiles = openFiles.filter { seen.insert($0.path.lowercased()).inserted }
        if openFiles.count > Self.maxOpenFiles { openFiles = Array(openFiles.suffix(Self.maxOpenFiles)) }
        if let active = activeFile, !openFiles.contains(where: { $0.path == active }) {
            activeFile = openFiles.last?.path
        }
    }

    /// The session without files and folders that no longer exist.
    public func existingOnly(fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) -> WorkspaceSession {
        var copy = self
        if let folder = copy.folder, !fileExists(folder) { copy.folder = nil }
        copy.openFiles = copy.openFiles.filter { fileExists($0.path) }
        copy.normalize()
        return copy
    }

    public static func load(from data: Data?) -> WorkspaceSession? {
        guard let data, var session = try? JSONDecoder().decode(WorkspaceSession.self, from: data) else { return nil }
        session.normalize()
        return session
    }

    public func encoded() -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return (try? encoder.encode(self)) ?? Data()
    }
}
