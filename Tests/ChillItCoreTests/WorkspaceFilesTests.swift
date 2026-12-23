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
    func rejectsBinaries() throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let binary = folder.appendingPathComponent("binary")
        try FileIOGate.write(Data([0, 1, 2]), to: binary)

        #expect(throws: WorkspaceFileError.unsupportedText) { _ = try WorkspaceFiles.open(binary) }
        // UTF-8 with a broken byte stays closed: any other encoding would garble all of it.
        try FileIOGate.write(Data("привет, мир".utf8) + Data([0xFF, 0x0A]), to: binary)
        #expect(throws: WorkspaceFileError.unsupportedText) { _ = try WorkspaceFiles.open(binary) }
    }

    @Test
    func keepsMixedLineEndingsOfUntouchedLines() throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("mixed.c")
        func edited(_ original: String, _ text: String) throws -> String {
            try FileIOGate.write(Data(original.utf8), to: file)
            _ = try readDocument(file).save(text)
            return String(decoding: try FileIOGate.read(file), as: UTF8.self)
        }
        let original = "one\r\ntwo\nthree\r\n\u{0C}\nfour\rfive\r\nsix"
        try FileIOGate.write(Data(original.utf8), to: file)
        let document = try readDocument(file)
        #expect(document.text == "one\ntwo\nthree\n\n\nfour\nfive\nsix")
        #expect(document.lineEndingName == "Mixed")
        #expect(try edited(original, document.text) == original)
        // Two edits far apart: the lines between them keep their endings, new ones get the usual one.
        #expect(try edited(original, "ONE\ntwo\nthree\n\n\nfour\nnew\nfive\nsix\n")
            == "ONE\r\ntwo\nthree\r\n\u{0C}\nfour\rnew\r\nfive\r\nsix\r\n")
        #expect(try edited(original, "two\n") == "two\n")
        #expect(try edited(original, "") == "")
    }

    @Test
    func keepsLegacyEncodings() throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("старый.txt")
        let samples: [(name: String, bytes: [UInt8], text: String)] = [
            ("windows-1251", [0xCF, 0xF0, 0xE8, 0xE2, 0xE5, 0xF2, 0x2C, 0x20, 0xEC, 0xE8, 0xF0, 0x0D, 0x0A], "Привет, мир\n"),
            ("CP866", [0x8F, 0xE0, 0xA8, 0xA2, 0xA5, 0xE2, 0x2C, 0x20, 0xAC, 0xA8, 0xE0, 0x0A], "Привет, мир\n"),
            ("windows-1252", [0x63, 0x61, 0x66, 0xE9, 0x20, 0x80, 0x35], "café €5"),
            ("UTF-16 LE", [0xFF, 0xFE, 0x1F, 0x04, 0x3D, 0xD8, 0x00, 0xDE], "П😀"),
            ("UTF-16 BE", [0xFE, 0xFF, 0x04, 0x1F, 0x00, 0x0A], "П\n")
        ]
        for sample in samples {
            try FileIOGate.write(Data(sample.bytes), to: file)
            let document = try readDocument(file)
            #expect(document.encodingName == sample.name)
            #expect(document.text == sample.text)
            // A longer text comes back byte for byte once the addition is taken out again.
            let longer = try document.save(sample.text + "ok")
            #expect(longer.text == sample.text + "ok" && longer.encodingName == sample.name)
            _ = try longer.save(sample.text)
            #expect(try FileIOGate.read(file) == Data(sample.bytes))
        }
        try FileIOGate.write(Data(samples[0].bytes), to: file)
        #expect(throws: WorkspaceFileError.unencodable("😀", encoding: "windows-1251")) { _ = try readDocument(file).save("мир 😀") }
        #expect(try FileIOGate.read(file) == Data(samples[0].bytes))
    }

    @Test
    func bringsADeletedFileBackOnlyWhenAsked() throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("sub/a.txt")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileIOGate.write(Data("one\r\n".utf8), to: file)
        let document = try readDocument(file)
        try FileManager.default.removeItem(at: file.deletingLastPathComponent())
        #expect(throws: WorkspaceFileError.deletedOnDisk) { _ = try document.save("two\n") }
        _ = try document.save("two\n", recreating: true)
        #expect(try FileIOGate.read(file) == Data("two\r\n".utf8))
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
