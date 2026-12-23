@testable import ChillItCore
import Foundation
import Testing

struct TabTitlesTests {
    @Test
    func tabsOfFilesWithOneNameShowTheFolder() {
        let root = URL(fileURLWithPath: "/work/app")
        func titles(_ paths: String...) -> [String] { TabTitles.titles(for: paths.map { URL(fileURLWithPath: $0) }, in: root) }
        #expect(titles("/work/app/appsettings.json", "/work/app/Api/appsettings.json", "/work/app/a.txt")
            == ["appsettings.json  ./", "appsettings.json  Api/", "a.txt"])
        #expect(titles("/work/app/a/src/x.ts", "/work/app/b/src/x.ts", "/work/app/b/y/x.ts")
            == ["x.ts  a/src/", "x.ts  b/src/", "x.ts  …/y/"])
        #expect(titles("/work/app/src/x.ts", "/work/app/src/y.ts") == ["x.ts", "y.ts"])
    }
}
