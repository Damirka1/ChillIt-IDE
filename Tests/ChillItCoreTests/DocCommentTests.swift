@testable import ChillItCore
import Foundation
import Testing

struct DocCommentTests {
    private func find(_ name: String, _ file: String, _ source: String) -> SymbolDocumentation? {
        DocComment.find(name, in: source.components(separatedBy: "\n"), language: SourceLanguage(fileName: file))
    }

    @Test(arguments: [
        ("a.swift", "/// Adds numbers.\n@discardableResult\npublic func add(_ a: Int) -> Int {", "public func add(_ a: Int) -> Int"),
        ("a.kt", "/**\n * Adds numbers.\n */\n@JvmStatic\nfun String.add(a: Int): Int {", "fun String.add(a: Int): Int"),
        ("A.java", "    /** Adds numbers. */\n    @Override\n    public static int add(int a,\n            int b) {", "public static int add(int a,\n        int b)"),
        ("A.cs", "    /// <summary>\n    /// Adds numbers.\n    /// </summary>\n    [Pure]\n    public int add(int a) => a;", "public int add(int a)"),
        ("a.cpp", "// Adds numbers.\ntemplate <class T>\nT Math::add(T a) {", "T Math::add(T a)"),
        ("a.py", "def add(\n    a: int,\n) -> int:\n    \"\"\"Adds numbers.\"\"\"\n    return a", "def add(\n    a: int,\n) -> int"),
        ("b.py", "# Adds numbers.\n@cache\ndef add(a):\n    return a", "def add(a)"),
        ("a.js", "/** Adds numbers. */\nexport async function add(a) {", "export async function add(a)"),
        ("b.js", "class A {\n  // Adds numbers.\n  add(a) {\n", "add(a)"),
        ("a.ts", "// Adds numbers.\nexport const add = (a: number) => a", "export const add = (a: number) => a"),
        ("a.go", "// Adds numbers.\nfunc (m *Math) add(a int) int {", "func (m *Math) add(a int) int"),
        ("a.rs", "/// Adds numbers.\n#[inline]\npub fn add(a: i32) -> i32 {", "pub fn add(a: i32) -> i32"),
        ("a.rb", "# Adds numbers.\ndef add(a)", "def add(a)"),
        ("a.sh", "# Adds numbers.\nadd() {", "add()"),
        ("a.lua", "-- Adds numbers.\nfunction add(a)", "function add(a)"),
        ("a.sql", "-- Adds numbers.\nCREATE OR REPLACE FUNCTION public.add(a int)", "CREATE OR REPLACE FUNCTION public.add(a int)"),
        ("a.scss", "// Adds numbers.\n@mixin add($a) {", "@mixin add($a)")
    ])
    func commentAboveADeclaration(_ file: String, _ source: String, _ signature: String) throws {
        let found = try #require(find("add", file, source))
        #expect(found.text == "Adds numbers.")
        #expect(found.signature == signature)
    }

    @Test func callsAndBlankLinesAreNotDocumentation() {
        #expect(find("add", "A.java", "// note\nreturn add(1);") == nil)
        #expect(find("add", "a.js", "// note\nadd(1);\nif (add(2)) {") == nil)
        #expect(find("add", "a.cpp", "x = 1;\nint y = add(1);") == nil)
        #expect(find("add", "a.swift", "// License\n\nfunc add() {}")?.text == "")
        #expect(find("add", "a.swift", "let x = 1 /* a */\nfunc add() {}")?.text == "")
    }

    @Test func cssNames() throws {
        let css = "/* Main color. */\n--accent-color: red;\n/* Big button. */\n.btn-big:hover {"
        #expect(find("--accent-color", "a.css", css)?.text == "Main color.")
        #expect(find("btn-big", "a.css", css)?.text == "Big button.")
        #expect(DocComment.symbol(in: "a: var(--accent-color)", at: 10, language: .css)?.name == "--accent-color")
    }

    @Test func documentedOverloadWins() {
        #expect(find("add", "a.swift", "func add() {}\n/// Two.\nfunc add(_ a: Int) {}")?.text == "Two.")
    }

    @Test func tags() {
        #expect(DocComment.clean(["Adds.", "@param {number} a first one", "@param b", "@returns {number} the sum"])
            == "Adds.\n- `a` — first one\n- `b`\n\n\(L("Returns:")) the sum")
        #expect(DocComment.clean(["<summary>", "Uses <see cref=\"T:Foo\"/>.", "</summary>", "<param name=\"x\">An x.</param>", "<returns>A y.</returns>"])
            == "Uses `Foo`.\n- `x` — An x.\n\n\(L("Returns:")) A y.")
    }

    @Test func namesOnly() {
        let line = "let total = add(1) // add"
        #expect(DocComment.isName(in: line, at: 13, language: .swift))
        #expect(!DocComment.isName(in: line, at: 1, language: .swift))
        #expect(!DocComment.isName(in: line, at: 23, language: .swift))
    }

    @Test func sections() {
        let parsed = DocumentationSections("```swift\nfunc a()\n```\n\n---\nFirst line\nwraps **here**.\n\n- one\n- two\n  more")
        #expect(parsed.sections == [.code("func a()", language: "swift"), .text("First line wraps here.\n\n• one\n• two more")])
        #expect(parsed.hasProse)
        #expect(!DocumentationSections("```\nx\n```").hasProse)
    }
}
