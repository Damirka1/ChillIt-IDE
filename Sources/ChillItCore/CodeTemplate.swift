import Foundation

/// Text with places to fill in, as language servers and VS Code write it: `for ${1:item} in $2 {$0}`.
public struct CodeSnippet: Sendable, Equatable {
    public let text: String
    /// Where the caret goes, one after the other. The ranges of one stop get the same text; the first one is typed in.
    /// The last stop is where typing goes on.
    public let stops: [[Range<Int>]]

    public init(_ source: String) {
        var parser = Parser(Array(source))
        parser.read(until: nil)
        text = String(parser.output)
        let numbers = parser.stops.keys.filter { $0 != 0 }.sorted()
        stops = numbers.map { parser.stops[$0]! } + [parser.stops[0].map { [$0[0]] } ?? [parser.output.count..<parser.output.count]]
    }

    /// The lines after the first one start where the first one does; tabs become this indentation.
    public static func indented(_ source: String, by leading: String, unit: String) -> CodeSnippet {
        CodeSnippet(source.replacingOccurrences(of: "\t", with: unit).replacingOccurrences(of: "\n", with: "\n" + leading))
    }

    private struct Parser {
        let source: [Character]
        var i = 0
        var output: [Character] = []
        var stops: [Int: [Range<Int>]] = [:]
        var texts: [Int: [Character]] = [:]

        init(_ source: [Character]) { self.source = source }

        mutating func read(until end: Character?) {
            while i < source.count {
                let c = source[i]
                if c == end { return }
                if c == "\\", i + 1 < source.count, "$}\\".contains(source[i + 1]) {
                    output.append(source[i + 1])
                    i += 2
                } else if c == "$", i + 1 < source.count, readStop() {
                    continue
                } else {
                    output.append(c)
                    i += 1
                }
            }
        }

        private mutating func name() -> String {
            var name = ""
            while i < source.count, source[i].isASCII, source[i].isLetter || source[i].isNumber || source[i] == "_" {
                name.append(source[i])
                i += 1
            }
            return name
        }

        /// After "$". False when it is only a dollar sign.
        private mutating func readStop() -> Bool {
            let start = i
            i += 1
            let isBraced = source[i] == "{"
            if isBraced { i += 1 }
            let digits = source[i...].prefix { $0.isASCII && $0.isNumber }
            let name: String
            if !isBraced, !digits.isEmpty {
                // `$1st` is the first stop and "st".
                name = String(digits)
                i += digits.count
            } else {
                name = self.name()
            }
            guard !name.isEmpty else { i = start; return false }
            let from = output.count
            if isBraced {
                guard i < source.count else { i = start; return false }
                switch source[i] {
                case ":":
                    i += 1
                    read(until: "}")
                case "|":
                    // A list of choices: the first one stands for it.
                    let rest = source[(i + 1)...]
                    output += rest.prefix { $0 != "," && $0 != "|" }
                    i = rest.firstIndex(of: "}") ?? source.count
                default:
                    i = source[i...].firstIndex(of: "}") ?? source.count
                }
                i = min(source.count, i + 1)
            }
            guard let number = Int(name) else { return true }
            if output.count > from { if texts[number] == nil { texts[number] = Array(output[from...]) } }
            else if let text = texts[number] { output += text }
            stops[number, default: []].append(from..<output.count)
            return true
        }
    }
}

/// An abbreviation that Tab turns into code.
public struct CodeTemplate: Sendable, Equatable, Codable {
    public let abbreviation: String
    public let title: String
    /// `SourceLanguage` names; empty for every language.
    public let languages: [String]
    public let body: String

    public init(_ abbreviation: String, _ title: String, _ languages: [SourceLanguage], _ body: String) {
        self.abbreviation = abbreviation
        self.title = title
        self.languages = languages.map { "\($0)" }
        self.body = body
    }

    /// How it looks among the completions of a language server.
    public var completionItem: LSPCompletionItem? {
        .parse(["label": .string(abbreviation), "detail": .string(title), "kind": 15, "insertText": .string(body), "insertTextFormat": 2])
    }

    public func applies(to language: SourceLanguage) -> Bool { languages.isEmpty || languages.contains("\(language)") }

    /// The user's templates before the built-in ones: the same abbreviation replaces one of those.
    public static func all(for language: SourceLanguage, user: [CodeTemplate]) -> [CodeTemplate] {
        var seen: Set<String> = []
        return (user + builtIn).filter { $0.applies(to: language) && seen.insert($0.abbreviation).inserted }
    }

    public static let file = "templates.json"
    /// What a new file of the user's templates starts with.
    public static let example = """
    [
      {
        "abbreviation": "hello",
        "title": "An example: type hello and press Tab",
        "languages": ["swift", "python"],
        "body": "print(\\"Hello, ${1:name}\\")\\n$0"
      }
    ]

    """

    private static let c: [SourceLanguage] = [.java, .csharp, .cpp, .javascript, .typescript]
    private static let web: [SourceLanguage] = [.javascript, .typescript]

    public static let builtIn: [CodeTemplate] = [
        .init("fori", "Loop with an index", [.java, .csharp, .cpp], "for (int ${1:i} = 0; $1 < ${2:count}; $1++) {\n\t$0\n}"),
        .init("fori", "Loop with an index", web, "for (let ${1:i} = 0; $1 < ${2:items}.length; $1++) {\n\t$0\n}"),
        .init("fori", "Loop with an index", [.swift], "for ${1:i} in 0..<${2:count} {\n\t$0\n}"),
        .init("fori", "Loop with an index", [.kotlin], "for (${1:i} in 0 until ${2:count}) {\n\t$0\n}"),
        .init("fori", "Loop with an index", [.python], "for ${1:i} in range(${2:count}):\n\t$0"),
        .init("iter", "Loop over items", [.swift], "for ${1:item} in ${2:items} {\n\t$0\n}"),
        .init("iter", "Loop over items", [.kotlin], "for (${1:item} in ${2:items}) {\n\t$0\n}"),
        .init("iter", "Loop over items", [.java], "for (var ${1:item} : ${2:items}) {\n\t$0\n}"),
        .init("iter", "Loop over items", [.csharp], "foreach (var ${1:item} in ${2:items})\n{\n\t$0\n}"),
        .init("iter", "Loop over items", [.cpp], "for (auto& ${1:item} : ${2:items}) {\n\t$0\n}"),
        .init("iter", "Loop over items", web, "for (const ${1:item} of ${2:items}) {\n\t$0\n}"),
        .init("iter", "Loop over items", [.python], "for ${1:item} in ${2:items}:\n\t$0"),
        .init("ifn", "If null", [.java, .csharp, .cpp], "if (${1:value} == null) {\n\t$0\n}"),
        .init("ifn", "If null", web, "if (${1:value} == null) {\n\t$0\n}"),
        .init("ifn", "If None", [.python], "if ${1:value} is None:\n\t$0"),
        .init("guard", "Unwrap or leave", [.swift], "guard let ${1:value} else { return$2 }\n$0"),
        .init("iflet", "If it has a value", [.swift], "if let ${1:value} {\n\t$0\n}"),
        .init("trycatch", "Try and catch", [.java], "try {\n\t$0\n} catch (${1:Exception} ${2:e}) {\n\t${3:throw new RuntimeException($2);}\n}"),
        .init("trycatch", "Try and catch", [.csharp], "try\n{\n\t$0\n}\ncatch (${1:Exception} ${2:e})\n{\n\t${3:throw;}\n}"),
        .init("trycatch", "Try and catch", [.kotlin], "try {\n\t$0\n} catch (${1:e}: ${2:Exception}) {\n\t${3:throw $1}\n}"),
        .init("trycatch", "Try and catch", web, "try {\n\t$0\n} catch (${1:error}) {\n\t${2:console.error($1);}\n}"),
        .init("trycatch", "Do and catch", [.swift], "do {\n\t$0\n} catch {\n\t${1:print(error)}\n}"),
        .init("trycatch", "Try and except", [.python], "try:\n\t$0\nexcept ${1:Exception} as ${2:error}:\n\t${3:raise}"),
        .init("main", "Main function", [.java], "public static void main(String[] args) {\n\t$0\n}"),
        .init("main", "Main function", [.kotlin], "fun main() {\n\t$0\n}"),
        .init("main", "Main function", [.csharp], "static void Main(string[] args)\n{\n\t$0\n}"),
        .init("main", "Main function", [.cpp], "int main(int argc, char* argv[]) {\n\t$0\n\treturn 0;\n}"),
        .init("main", "Run as a script", [.python], "if __name__ == \"__main__\":\n\t${0:main()}"),
        .init("sout", "Print a line", [.java], "System.out.println($1);$0"),
        .init("cw", "Print a line", [.csharp], "Console.WriteLine($1);$0"),
        .init("log", "Print to the console", web, "console.log($1);$0"),
        .init("prop", "Property", [.csharp], "public ${1:string} ${2:Name} { get; set; }$0"),
        .init("ctor", "Constructor", [.csharp], "public ${1:ClassName}($2)\n{\n\t$0\n}"),
        .init("func", "Function", [.swift], "func ${1:name}($2)$3 {\n\t$0\n}"),
        .init("fun", "Function", [.kotlin], "fun ${1:name}($2)$3 {\n\t$0\n}"),
        .init("func", "Function", web, "function ${1:name}($2) {\n\t$0\n}"),
        .init("arrow", "Arrow function", web, "const ${1:name} = ($2) => {\n\t$0\n};"),
        .init("def", "Function", [.python], "def ${1:name}($2):\n\t$0"),
        .init("class", "Class", [.python], "class ${1:Name}:\n\tdef __init__(self$2):\n\t\t$0"),
        .init("data", "Data class", [.kotlin], "data class ${1:Name}(val ${2:value}: ${3:String})$0"),
        .init("test", "Test", [.swift], "@Test func ${1:name}() throws {\n\t$0\n}"),
        .init("test", "Test", [.java], "@Test\nvoid ${1:name}() {\n\t$0\n}"),
        .init("test", "Test", [.kotlin], "@Test\nfun ${1:name}() {\n\t$0\n}"),
        .init("test", "Test", [.csharp], "[Fact]\npublic void ${1:Name}()\n{\n\t$0\n}"),
        .init("test", "Test", [.python], "def test_${1:name}():\n\t$0"),
        .init("test", "Test", web, "test('${1:name}', () => {\n\t$0\n});"),
        .init("inc", "Include", [.cpp], "#include <${1:vector}>\n$0"),
        .init("guardh", "Once per file", [.cpp], "#pragma once\n\n$0"),
        .init("html", "Page", [.html], "<!DOCTYPE html>\n<html lang=\"${1:en}\">\n<head>\n\t<meta charset=\"utf-8\">\n\t<title>${2:Title}</title>\n</head>\n<body>\n\t$0\n</body>\n</html>"),
        .init("sel", "Select", [.sql], "SELECT ${2:*} FROM ${1:table} WHERE ${3:1 = 1};$0"),
        .init("ins", "Insert", [.sql], "INSERT INTO ${1:table} (${2:columns}) VALUES (${3:values});$0"),
        .init("todo", "To do", c + [.swift, .kotlin, .scss], "// TODO: $0"),
        .init("todo", "To do", [.python], "# TODO: $0"),
    ]
}
