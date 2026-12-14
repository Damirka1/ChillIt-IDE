import ChillItCore
import Testing

@Suite("IndentGuidesTests")
struct IndentGuidesTests {
    @Test func placesGuidesStrictlyBeforeTextAndNeverOnZeroIndent() {
        let lines = [
            "class Foo {",
            "    public void Bar() {",
            "        int x = 1;",
            "    }",
            "}"
        ]
        #expect(IndentGuides.columns(forLineAt: 0, in: lines, step: 4) == [])
        #expect(IndentGuides.columns(forLineAt: 1, in: lines, step: 4) == [0])
        #expect(IndentGuides.columns(forLineAt: 2, in: lines, step: 4) == [0, 4])
        #expect(IndentGuides.columns(forLineAt: 3, in: lines, step: 4) == [0])
        #expect(IndentGuides.columns(forLineAt: 4, in: lines, step: 4) == [])
    }

    @Test func keepsGuidesContinuousAcrossBlankLinesInsideBlockButNotBetweenTopLevelBlocks() {
        let lines = [
            "class A {",
            "    void f() {",
            "        int a = 1;",
            "",
            "        int b = 2;",
            "    }",
            "}",
            "",
            "class B {}"
        ]
        // Blank line inside f() keeps both level-0 and level-4 guides unbroken.
        #expect(IndentGuides.columns(forLineAt: 3, in: lines, step: 4) == [0, 4])
        // Blank line between top-level classes has no guides.
        #expect(IndentGuides.columns(forLineAt: 7, in: lines, step: 4) == [])
    }

    @Test func handlesTabsAndNonMultipleIndents() {
        let lines = [
            "\tfunc a() {",
            "\t\tlet x = 1",
            "      let aligned = 2"
        ]
        #expect(IndentGuides.columns(forLineAt: 0, in: lines, step: 4) == [0])
        #expect(IndentGuides.columns(forLineAt: 1, in: lines, step: 4) == [0, 4])
        // 6 spaces with step 4 -> columns 0 and 4 (both strictly < 6).
        #expect(IndentGuides.columns(forLineAt: 2, in: lines, step: 4) == [0, 4])
    }

    @Test func highlightsEnclosingActiveIndentBlock() {
        let lines = [
            "class A {",
            "    func f() {",
            "        let a = 1",
            "",
            "        let b = 2",
            "    }",
            "}"
        ]
        let inner = IndentGuides.activeBlock(cursorLine: 2, in: lines, step: 4)
        #expect(inner == IndentGuides.ActiveBlock(column: 4, lines: 2..<5))

        // Caret on opening header `func f() {` highlights its body's guide at column 4.
        let onHeader = IndentGuides.activeBlock(cursorLine: 1, in: lines, step: 4)
        #expect(onHeader == IndentGuides.ActiveBlock(column: 4, lines: 2..<5))
    }
}
