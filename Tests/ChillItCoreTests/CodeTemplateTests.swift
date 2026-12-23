@testable import ChillItCore
import Testing

struct CodeTemplateTests {
    @Test func stopsAndDefaults() {
        let loop = CodeSnippet("for (${1:i} = 0; $1 < ${2:n}; $1++) {$0}")
        #expect(loop.text == "for (i = 0; i < n; i++) {}")
        #expect(loop.stops == [[5..<6, 12..<13, 19..<20], [16..<17], [25..<25]])
        #expect(CodeSnippet("plain").stops == [[5..<5]])
        #expect(CodeSnippet(#"cost \$5 \} $x $ "#).text == "cost $5 }  $ ")
        let nested = CodeSnippet("f(${1:a: ${2:b}})")
        #expect(nested.text == "f(a: b)" && nested.stops == [[2..<6], [5..<6], [7..<7]])
        #expect(CodeSnippet("${1|public,private|} x").text == "public x")
        #expect(CodeSnippet("broken ${1:a").text == "broken a")
        #expect(CodeSnippet("$").text == "$")
        #expect(CodeSnippet("a ${").text == "a ${")
    }

    @Test func linesAreIndented() {
        #expect(CodeSnippet.indented("a {\n\t$0\n}", by: "  ", unit: "    ").text == "a {\n      \n  }")
    }

    @Test func everyTemplateIsWellFormed() {
        for template in CodeTemplate.builtIn {
            #expect(!CodeSnippet(template.body).text.contains("$"), "\(template.abbreviation)")
            #expect(!template.languages.isEmpty)
        }
        let mine = CodeTemplate("fori", "Mine", [.swift], "x")
        #expect(CodeTemplate.all(for: .swift, user: [mine]).filter { $0.abbreviation == "fori" } == [mine])
        #expect(CodeTemplate.all(for: .markdown, user: [mine]).isEmpty)
    }
}
