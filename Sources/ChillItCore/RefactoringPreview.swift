import Foundation

/// A single file edit or file-system resource operation in a refactoring preview plan.
public struct RefactoringFileChange: Sendable, Equatable, Identifiable {
    public enum Kind: Sendable, Equatable {
        case textEdit
        case createFile
        case renameFile(to: URL)
        case deleteFile
    }

    public let id: String
    public let url: URL
    public let kind: Kind
    public let oldText: String
    public let newText: String
    public let unifiedDiff: String
    public let edits: [LSPTextEdit]
    public let resourceOperation: LSPWorkspaceEdit.ResourceOperation?
    public var isIncluded: Bool

    public var displayTitle: String {
        switch kind {
        case .textEdit:
            L("\(url.lastPathComponent) (\(edits.count) edit\(edits.count == 1 ? "" : "s"))")
        case .createFile:
            L("Create \(url.lastPathComponent)")
        case .renameFile(let to):
            L("Rename \(url.lastPathComponent) → \(to.lastPathComponent)")
        case .deleteFile:
            L("Delete \(url.lastPathComponent)")
        }
    }

    public init(
        id: String,
        url: URL,
        kind: Kind,
        oldText: String,
        newText: String,
        unifiedDiff: String,
        edits: [LSPTextEdit] = [],
        resourceOperation: LSPWorkspaceEdit.ResourceOperation? = nil,
        isIncluded: Bool = true
    ) {
        self.id = id
        self.url = url
        self.kind = kind
        self.oldText = oldText
        self.newText = newText
        self.unifiedDiff = unifiedDiff
        self.edits = edits
        self.resourceOperation = resourceOperation
        self.isIncluded = isIncluded
    }
}

/// Builds previewable diffs for an `LSPWorkspaceEdit`, filters by user selection,
/// and executes file-system resource operations.
public enum RefactoringPlan {
    /// Returns true when the preview dialog should be skipped for this edit.
    public static func shouldSkipPreview(
        edit: LSPWorkspaceEdit,
        currentFileURL: URL?,
        previewEnabled: Bool,
        skipSingleFile: Bool
    ) -> Bool {
        guard previewEnabled else { return true }
        guard skipSingleFile, edit.resourceOperations.isEmpty, edit.changes.count == 1,
              let currentFileURL,
              let onlyURL = edit.changes.keys.first else {
            return false
        }
        return WorkspacePaths.display(onlyURL).lowercased() == WorkspacePaths.display(currentFileURL).lowercased()
    }

    /// Computes preview items with unified diffs for every text edit and resource operation.
    /// `openTexts` maps lowercased display paths of open buffers to their current text.
    public static func build(
        edit: LSPWorkspaceEdit,
        openTexts: [String: String] = [:]
    ) -> [RefactoringFileChange] {
        var items: [RefactoringFileChange] = []

        for (url, edits) in edit.changes.sorted(by: { $0.key.path < $1.key.path }) {
            let key = WorkspacePaths.display(url).lowercased()
            let oldText: String
            if let open = openTexts[key] {
                oldText = open
            } else if let data = try? FileIOGate.read(url), let str = String(data: data, encoding: .utf8) {
                oldText = str.replacingOccurrences(of: "\r\n", with: "\n")
            } else {
                oldText = ""
            }
            let newText = LSPTextEdit.apply(edits, to: oldText)
            let diff = ParsedDiff.generateUnified(
                old: oldText,
                new: newText,
                oldLabel: "a/\(url.lastPathComponent)",
                newLabel: "b/\(url.lastPathComponent)"
            )
            items.append(RefactoringFileChange(
                id: "edit:\(key)",
                url: url,
                kind: .textEdit,
                oldText: oldText,
                newText: newText,
                unifiedDiff: diff,
                edits: edits
            ))
        }

        for (index, op) in edit.resourceOperations.enumerated() {
            switch op {
            case .create(let url, _, _):
                items.append(RefactoringFileChange(
                    id: "op:\(index):create:\(url.path)",
                    url: url,
                    kind: .createFile,
                    oldText: "",
                    newText: "",
                    unifiedDiff: "",
                    resourceOperation: op
                ))
            case .rename(let old, let new, _, _):
                items.append(RefactoringFileChange(
                    id: "op:\(index):rename:\(old.path)",
                    url: old,
                    kind: .renameFile(to: new),
                    oldText: "",
                    newText: "",
                    unifiedDiff: "",
                    resourceOperation: op
                ))
            case .delete(let url, _, _):
                let oldText = (try? FileIOGate.read(url)).flatMap { String(data: $0, encoding: .utf8) } ?? ""
                let diff = ParsedDiff.generateUnified(old: oldText, new: "", oldLabel: "a/\(url.lastPathComponent)", newLabel: "/dev/null")
                items.append(RefactoringFileChange(
                    id: "op:\(index):delete:\(url.path)",
                    url: url,
                    kind: .deleteFile,
                    oldText: oldText,
                    newText: "",
                    unifiedDiff: diff,
                    resourceOperation: op
                ))
            }
        }
        return items
    }

    /// Reconstructs an `LSPWorkspaceEdit` containing only the checked `RefactoringFileChange` items.
    public static func filteredEdit(from changes: [RefactoringFileChange]) -> LSPWorkspaceEdit {
        var result = LSPWorkspaceEdit()
        for item in changes where item.isIncluded {
            if let op = item.resourceOperation {
                result.resourceOperations.append(op)
            } else if !item.edits.isEmpty {
                result.changes[item.url, default: []] += item.edits
            }
        }
        return result
    }

    /// Executes a single LSP file resource operation on disk.
    public static func executeResourceOperation(_ op: LSPWorkspaceEdit.ResourceOperation) throws {
        let fm = FileManager.default
        switch op {
        case .create(let url, let overwrite, let ignoreIfExists):
            if fm.fileExists(atPath: url.path) {
                if ignoreIfExists && !overwrite { return }
                if !overwrite { throw WorkspaceFileOperations.Failure.alreadyExists(url.lastPathComponent) }
            }
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileIOGate.write(Data(), to: url, options: .atomic)

        case .rename(let old, let new, let overwrite, let ignoreIfExists):
            if fm.fileExists(atPath: new.path) {
                if ignoreIfExists && !overwrite { return }
                if overwrite {
                    try fm.removeItem(at: new)
                } else {
                    throw WorkspaceFileOperations.Failure.alreadyExists(new.lastPathComponent)
                }
            }
            try fm.createDirectory(at: new.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.moveItem(at: old, to: new)

        case .delete(let url, let recursive, let ignoreIfNotExists):
            guard fm.fileExists(atPath: url.path) else {
                if ignoreIfNotExists { return }
                throw WorkspaceFileError.unsupportedItem
            }
            var isDir: ObjCBool = false
            _ = fm.fileExists(atPath: url.path, isDirectory: &isDir)
            if isDir.boolValue && !recursive {
                let contents = (try? fm.contentsOfDirectory(atPath: url.path)) ?? []
                if !contents.isEmpty { throw WorkspaceFileError.unsupportedItem }
            }
            try fm.removeItem(at: url)
        }
    }
}
