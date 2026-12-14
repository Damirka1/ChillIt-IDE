import Foundation
import Testing
@testable import ChillItCore

@Suite("RefactoringPreviewTests")
struct RefactoringPreviewTests {
    @Test func parsesResourceOperationsFromDocumentChanges() {
        let dir = FileManager.default.temporaryDirectory
        let aURI = LSPText.uri(for: dir.appendingPathComponent("a.swift"))
        let bURI = LSPText.uri(for: dir.appendingPathComponent("b.swift"))
        let cURI = LSPText.uri(for: dir.appendingPathComponent("c.swift"))

        let json: JSONValue = [
            "documentChanges": [
                ["kind": "create", "uri": .string(aURI), "options": ["overwrite": true]],
                ["kind": "rename", "oldUri": .string(aURI), "newUri": .string(bURI)],
                ["kind": "delete", "uri": .string(cURI), "options": ["ignoreIfNotExists": true]]
            ]
        ]
        let edit = LSPWorkspaceEdit.parse(json)
        #expect(edit != nil)
        #expect(edit?.resourceOperations.count == 3)
        #expect(edit?.unsupportedOperations == 0)
        #expect(edit?.editCount == 3)
    }

    @Test func buildsPreviewPlanAndFiltersCheckedChanges() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("chillit-refactor-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileA = dir.appendingPathComponent("A.swift")
        let fileB = dir.appendingPathComponent("B.swift")
        let edit = LSPWorkspaceEdit(changes: [
            fileA: [LSPTextEdit(range: LSPRange(startLine: 0, startCharacter: 4, endLine: 0, endCharacter: 7), newText: "bar")],
            fileB: [LSPTextEdit(range: LSPRange(startLine: 0, startCharacter: 6, endLine: 0, endCharacter: 9), newText: "bar")]
        ])

        let openTexts = [
            WorkspacePaths.display(fileA).lowercased(): "let foo = 1\n",
            WorkspacePaths.display(fileB).lowercased(): "print(foo)\n"
        ]
        var plan = RefactoringPlan.build(edit: edit, openTexts: openTexts)
        #expect(plan.count == 2)
        #expect(plan[0].newText == "let bar = 1\n")
        #expect(plan[0].unifiedDiff.contains("-let foo = 1"))
        #expect(plan[0].unifiedDiff.contains("+let bar = 1"))

        plan[1].isIncluded = false
        let filtered = RefactoringPlan.filteredEdit(from: plan)
        #expect(filtered.changes.count == 1)
        #expect(filtered.changes[fileA]?.count == 1)
    }

    @Test func executesCreateRenameDeleteOperationsOnDisk() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("chillit-resops-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let a = dir.appendingPathComponent("one.txt")
        let b = dir.appendingPathComponent("two.txt")

        try RefactoringPlan.executeResourceOperation(.create(a, overwrite: false, ignoreIfExists: false))
        #expect(FileManager.default.fileExists(atPath: a.path))

        try RefactoringPlan.executeResourceOperation(.rename(old: a, new: b, overwrite: false, ignoreIfExists: false))
        #expect(!FileManager.default.fileExists(atPath: a.path))
        #expect(FileManager.default.fileExists(atPath: b.path))

        try RefactoringPlan.executeResourceOperation(.delete(b, recursive: false, ignoreIfNotExists: false))
        #expect(!FileManager.default.fileExists(atPath: b.path))
    }

    @Test func skipsPreviewOnlyForSingleCurrentFileWhenConfigured() {
        let fileA = URL(fileURLWithPath: "/tmp/A.swift")
        let fileB = URL(fileURLWithPath: "/tmp/B.swift")
        let single = LSPWorkspaceEdit(changes: [fileA: [LSPTextEdit(range: LSPRange(startLine: 0, startCharacter: 0, endLine: 0, endCharacter: 1), newText: "x")]])
        let multi = LSPWorkspaceEdit(changes: [fileA: [], fileB: []])

        #expect(RefactoringPlan.shouldSkipPreview(edit: single, currentFileURL: fileA, previewEnabled: true, skipSingleFile: true) == true)
        #expect(RefactoringPlan.shouldSkipPreview(edit: single, currentFileURL: fileA, previewEnabled: true, skipSingleFile: false) == false)
        #expect(RefactoringPlan.shouldSkipPreview(edit: multi, currentFileURL: fileA, previewEnabled: true, skipSingleFile: true) == false)
    }

    @Test func refactoringSettingsRoundTrip() throws {
        var settings = EditorSettings()
        #expect(settings.previewRefactorings == true)
        #expect(settings.skipPreviewForSingleFileRefactoring == true)
        settings.previewRefactorings = false
        let data = try JSONEncoder().encode(settings)
        let decoded = try JSONDecoder().decode(EditorSettings.self, from: data)
        #expect(decoded.previewRefactorings == false)
    }
}
