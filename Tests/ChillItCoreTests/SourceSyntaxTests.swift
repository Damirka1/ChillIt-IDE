import ChillItCore
import Testing

struct SourceSyntaxTests {
    @Test
    func webTokens() {
        let html = SyntaxTokenizer.tokenize("<main class='title'>", language: .html)
        #expect(html.contains(SyntaxToken("class", .property)))
        for language in [SourceLanguage.scss, .css] {
            let css = SyntaxTokenizer.tokenize(".title { color: red; }", language: language)
            #expect(css.contains(SyntaxToken("color", .property)))
        }
        for language in [SourceLanguage.javascript, .typescript] {
            #expect(SyntaxTokenizer.tokenize("const x = 1", language: language).contains(SyntaxToken("const", .keyword)))
        }
    }

    @Test
    func detectsLanguagesByExtension() {
        #expect(SourceLanguage(fileName: "main.swift") == .swift)
        #expect(SourceLanguage(fileName: "Build.gradle.kts") == .kotlin)
        #expect(SourceLanguage(fileName: "Program.CS") == .csharp)
        #expect(SourceLanguage(fileName: "vector.hpp") == .cpp)
        #expect(SourceLanguage(fileName: "README.md") == .markdown)
        #expect(SourceLanguage(fileName: "Makefile") == .plainText)
        #expect(SourceLanguage(fileName: "Program.cs").displayName == "C#")
    }

    @Test
    func tokenizesSwiftRoles() {
        let tokens = SyntaxTokenizer.tokenize("@MainActor let view = Widget(size: 42) // note", language: .swift)
        #expect(tokens == [
            SyntaxToken("@MainActor", .attribute),
            SyntaxToken(" ", .plain),
            SyntaxToken("let", .keyword),
            SyntaxToken(" view = ", .plain),
            SyntaxToken("Widget", .type),
            SyntaxToken("(size: ", .plain),
            SyntaxToken("42", .number),
            SyntaxToken(") ", .plain),
            SyntaxToken("// note", .comment)
        ])
    }

    @Test
    func tokenizesFunctionCallsAndStrings() {
        let tokens = SyntaxTokenizer.tokenize(#"print("a \"b\" c")"#, language: .swift)
        #expect(tokens == [
            SyntaxToken("print", .function),
            SyntaxToken("(", .plain),
            SyntaxToken(#""a \"b\" c""#, .string),
            SyntaxToken(")", .plain)
        ])
    }

    @Test
    func pythonUsesHashComments() {
        let tokens = SyntaxTokenizer.tokenize("def run(): # go", language: .python)
        #expect(tokens.first == SyntaxToken("def", .keyword))
        #expect(tokens.last == SyntaxToken("# go", .comment))
    }

    @Test
    func jsonKeysDifferFromValues() {
        let tokens = SyntaxTokenizer.tokenize(#""name": "chill", "on": true"#, language: .json)
        #expect(tokens.contains(SyntaxToken(#""name""#, .property)))
        #expect(tokens.contains(SyntaxToken(#""chill""#, .string)))
        #expect(tokens.contains(SyntaxToken("true", .keyword)))
    }

    @Test
    func underlinesURLsInsideStrings() {
        let tokens = SyntaxTokenizer.tokenize(#""Authority": "https://example.com/auth/realms/app""#, language: .json)
        #expect(tokens.contains(SyntaxToken(#""Authority""#, .property)))
        #expect(tokens.contains(SyntaxToken("https://example.com/auth/realms/app", .string, underline: true)))
        #expect(tokens.contains(SyntaxToken(#"""#, .string, underline: false)))
    }

    @Test
    func blockCommentWithinLine() {
        let tokens = SyntaxTokenizer.tokenize("int /* size */ n;", language: .cpp)
        #expect(tokens.contains(SyntaxToken("/* size */", .comment)))
    }
}
