import ChillItCore
import Foundation
import Testing

struct WorkspaceFilesTests {
    @Test
    func routesBinaryPDFWithoutTextDecoding() throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("binary.PDF")
        let bytes = Data([0x25, 0x50, 0x44, 0x46, 0xff, 0x00])
        try FileIOGate.write(bytes, to: file)
        guard case .pdf(let opened) = try WorkspaceFiles.open(file) else {
            Issue.record("PDF must use the viewer branch")
            return
        }
        #expect(opened.lastPathComponent == file.lastPathComponent)
        #expect(try FileIOGate.read(file) == bytes)
    }

    @Test
    func savesUTF8WithBOMAndCRLF() throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("пример.swift")
        let bom: [UInt8] = [0xEF, 0xBB, 0xBF]
        try FileIOGate.write(Data(bom + Array("let word = \"привет\"\r\n".utf8)), to: file)

        let document = try readDocument(file)
        #expect(document.text == "let word = \"привет\"\n")
        let updated = try document.save("let word = \"мир\"\n")
        #expect(try FileIOGate.read(file) == Data(bom + Array("let word = \"мир\"\r\n".utf8)))
        _ = try updated.save("let word = \"ещё\"\n")
    }

    @Test
    func detectsExternalChangesBeforeSaving() throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("main.swift")
        try FileIOGate.write(Data("original".utf8), to: file)
        let document = try readDocument(file)
        try FileIOGate.write(Data("external".utf8), to: file, options: .atomic)

        #expect(throws: WorkspaceFileError.changedOnDisk) {
            _ = try document.save("local")
        }
        #expect(try String(contentsOf: file, encoding: .utf8) == "external")
    }

    @Test
    func reportsDiskChanges() throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("main.swift")
        try FileIOGate.write(Data("original\n".utf8), to: file)
        let document = try readDocument(file)
        guard case .unchanged = document.diskChange() else { Issue.record("expected unchanged"); return }

        try FileIOGate.write(Data("external\r\n".utf8), to: file, options: .atomic)
        guard case .modified(let updated) = document.diskChange() else { Issue.record("expected modified"); return }
        #expect(updated.text == "external\n")
        #expect(updated.lineEndingName == "CRLF")

        try FileIOGate.write(Data([0, 1]), to: file)
        guard case .unreadable = document.diskChange() else { Issue.record("expected unreadable"); return }

        try FileManager.default.removeItem(at: file)
        guard case .deleted = document.diskChange() else { Issue.record("expected deleted"); return }
    }

    @Test
    func rejectsBinaryAndMixedLineEndings() throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let binary = folder.appendingPathComponent("binary")
        try FileIOGate.write(Data([0, 1, 2]), to: binary)
        let mixed = folder.appendingPathComponent("mixed.txt")
        try FileIOGate.write(Data("first\nsecond\r\n".utf8), to: mixed)

        #expect(throws: WorkspaceFileError.unsupportedText) { _ = try WorkspaceFiles.open(binary) }
        #expect(throws: WorkspaceFileError.unsupportedLineEndings) { _ = try WorkspaceFiles.open(mixed) }
    }

    @Test
    func listsDirectoriesBeforeFiles() throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(
            at: folder.appendingPathComponent("Sources"), withIntermediateDirectories: false
        )
        try FileIOGate.write(Data(), to: folder.appendingPathComponent("README.md"))

        guard case .directory(_, let entries) = try WorkspaceFiles.open(folder) else {
            Issue.record("Expected a directory")
            return
        }
        #expect(entries.map { $0.url.lastPathComponent } == ["Sources", "README.md"])
        #expect(entries.map(\.isDirectory) == [true, false])
    }

    private func makeFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        return folder
    }

    private func readDocument(_ url: URL) throws -> WorkspaceDocument {
        guard case .document(let document) = try WorkspaceFiles.open(url) else {
            throw WorkspaceFileError.unsupportedItem
        }
        return document
    }
}

struct LineEndingScanTests {
    private func ending(_ text: String) -> String? {
        WorkspaceDocument.lineEnding(of: Data(text.utf8)[...])
    }

    @Test func detectsTheSameEndingsAsCharacterNewlines() {
        #expect(ending("") == "\n")
        #expect(ending("no newline") == "\n")
        #expect(ending("a\nb\n") == "\n")
        #expect(ending("a\r\nb\r\n") == "\r\n")
        #expect(ending("привет\r\nмир") == "\r\n")
        #expect(ending("a\nb\r\n") == nil)
        #expect(ending("a\rb") == nil)
        #expect(ending("a\r") == nil)
        #expect(ending("a\u{0B}b") == nil)
        #expect(ending("a\u{0C}b") == nil)
        #expect(ending("a\u{85}b") == nil)
        #expect(ending("a\u{2028}b") == nil)
        #expect(ending("a\u{2029}b") == nil)
        // Other characters sharing those continuation bytes are not newlines.
        #expect(ending("…™ ¨ \u{20A8}") == "\n")
    }
}
