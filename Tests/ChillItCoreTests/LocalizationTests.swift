import Foundation
import Testing
@testable import ChillItCore

@Suite struct LocalizationTests {
    let russian = Localization.parse(russianInterface)

    @Test func choosesTheLanguageOfTheComputer() {
        #expect(InterfaceLanguage.resolved(.system, preferred: ["ru-RU", "en-US"]) == .russian)
        #expect(InterfaceLanguage.resolved(.system, preferred: ["de-DE", "en-GB", "ru"]) == .english)
        #expect(InterfaceLanguage.resolved(.system, preferred: ["ja"]) == .english)
        #expect(InterfaceLanguage.resolved(.english, preferred: ["ru"]) == .english)
    }

    @Test func putsValuesAndPluralFormsIntoATranslation() {
        let files = "Закоммичено: {1} {1|файл|файла|файлов}"
        let forms = ["1", "2", "5", "11", "21", "112", "0"].map { Localization.fill(files, [$0, "s"]) }
        #expect(forms.map { $0.split(separator: " ").last! } == ["файл", "файла", "файлов", "файлов", "файл", "файлов", "файлов"])
        #expect(Localization.fill("{} → {}", ["a{}", "b"]) == "a{} → b")
        #expect(Localization.fill("{2}: {1}", ["a", "b"]) == "b: a")
        #expect(Localization.fill("func {name}", ["a"]) == "func {name}")
    }

    @Test func readsEscapesInTheTable() {
        #expect(Localization.parse(#"a\=b \"c\"=x\ny = \u{41}!"#) == ["a=b \"c\"": "x\ny = A!"])
    }

    @Test func textWithoutATranslationStaysEnglish() {
        #expect(L("Nobody translates \(3) this") == "Nobody translates 3 this")
        #expect(L("Open", context: "filter") == "Open")
    }

    @Test func translationsUseOnlyValuesTheyGet() {
        #expect(russian.count > 1500)
        for (key, value) in russian {
            let count = key.components(separatedBy: "{}").count - 1
            let filled = Localization.fill(value, (0..<count).map { _ in "7" })
            #expect(!filled.contains("{}") && filled.firstMatch(of: /\{\d/) == nil, "\(key) = \(value)")
            #expect(value.components(separatedBy: "{}").count - 1 <= count, "\(key) = \(value)")
            #expect(!value.isEmpty)
        }
    }

    /// Every plain `L("…")` of the sources has a Russian text, so a new button cannot stay English unnoticed.
    @Test func everyPlainTextOfTheInterfaceIsTranslated() throws {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources")
        let files = try #require(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
        var missing: Set<String> = []
        for case let file as URL in files where file.pathExtension == "swift" && file.lastPathComponent != "Localization.swift" {
            let code = try String(contentsOf: file, encoding: .utf8)
            for match in code.matches(of: /\bL\("((?:[^"\\\n]|\\[n"t])*)"\)/) {
                let key = String(match.1).replacingOccurrences(of: "\\n", with: "\n")
                    .replacingOccurrences(of: "\\t", with: "\t").replacingOccurrences(of: "\\\"", with: "\"")
                if russian[key] == nil { missing.insert(key) }
            }
        }
        #expect(missing.isEmpty)
    }
}
