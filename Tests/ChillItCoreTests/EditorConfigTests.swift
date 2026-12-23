@testable import ChillItCore
import Foundation
import Testing

struct EditorConfigTests {
    private func matches(_ glob: String, _ path: String) -> Bool {
        EditorConfig.Section(glob: EditorConfig.regex(glob)).matches(path)
    }

    @Test func patterns() {
        #expect(matches("*", "a/b.swift") && matches("*.swift", "a/b.swift") && !matches("*.swift", "b.swiftx"))
        #expect(matches("*.{js,ts}", "x.ts") && !matches("*.{js,ts}", "x.tsx") && matches("{package,bower}.json", "a/package.json"))
        #expect(matches("lib/**.js", "lib/a/b.js") && !matches("lib/*.js", "lib/a/b.js") && !matches("lib/*.js", "x/lib/a.js"))
        #expect(matches("a/**/b.c", "a/b.c") && matches("a/**/b.c", "a/x/y/b.c") && matches("/Makefile", "Makefile") && !matches("/Makefile", "a/Makefile"))
        #expect(matches("file{1..3}", "file2") && !matches("file{1..3}", "file4") && matches("[!a]b", "cb") && !matches("[!a]b", "ab"))
        #expect(matches("{single}.x", "{single}.x") && matches("a?.c", "ab.c") && !matches("a?.c", "a.c"))
    }

    @Test func theNearestFileWinsUpToTheRoot() {
        let files = [
            "/p/.editorconfig": "root = true\n[*]\nindent_style = space\nindent_size = 2 # two\nend_of_line = crlf\nmax_line_length = 100\n[*.go]\nindent_style=tab\n",
            "/p/sub/.editorconfig": "[*]\nindent_size = 8\ntrim_trailing_whitespace = TRUE\nmax_line_length = off\nend_of_line = unset\n",
            "/.editorconfig": "[*]\ninsert_final_newline = true\n",
        ]
        let read: (URL) -> String? = { files[$0.path] }
        let top = EditorConfig.of(URL(fileURLWithPath: "/p/a.swift"), read: read)
        #expect(top.usesTabs == false && top.indentWidth == 2 && top.lineEnding == "\r\n" && top.maxLineLength == 100 && top.insertsFinalNewline == nil)
        let sub = EditorConfig.of(URL(fileURLWithPath: "/p/sub/x/a.go"), read: read)
        #expect(sub.usesTabs == true && sub.indentWidth == 8 && sub.trimsTrailingWhitespace == true && sub.maxLineLength == 0 && sub.lineEnding == nil)
        #expect(EditorConfig.of(URL(fileURLWithPath: "/q/a.go"), read: read).insertsFinalNewline == true)
        let settings = EditorSettings().following(sub)
        #expect(settings.tabWidth == 8 && settings.rightMargin == nil && settings.trimTrailingWhitespace)
        #expect(EditorConfig.isIndentedWithTabs(["a", "\tb", "\t\tc", "  d"]) && !EditorConfig.isIndentedWithTabs(["a", "  b"]))
    }
}

struct RenamedFilesTests {
    @Test func editsFollowAMovedFolder() {
        let edit = LSPWorkspaceEdit(changes: [URL(fileURLWithPath: "/p/a/x.ts"): [], URL(fileURLWithPath: "/p/ab/y.ts"): []])
        let moved = edit.moved(URL(fileURLWithPath: "/p/a"), to: URL(fileURLWithPath: "/p/c"))
        #expect(Set(moved.changes.keys.map(\.path)) == ["/p/c/x.ts", "/p/ab/y.ts"])
    }
}
