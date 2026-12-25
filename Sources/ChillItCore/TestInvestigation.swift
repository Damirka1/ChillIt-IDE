import Foundation

/// The task the agent gets for a failed test, in the language of the interface: the agent answers in it.
public enum TestInvestigation {
    /// The end of a test's output says what was wrong; the agent reads the rest itself.
    static let outputChars = 1_500

    static let diffChars = 6_000

    /// `change`: what changed since the test last passed, when that is known.
    public static func prompt(for test: TestCaseResult, in target: TestTarget, change: TestHistory.Change? = nil) -> String {
        // pytest's id of the test starts it under the debugger as it is.
        let name = test.selector ?? [test.suite, test.name].filter { !$0.isEmpty }.joined(separator: ".")
        let task = DebugPreparation.supports(target)
            ? L("The test \(name) fails. Find the cause with the debugger: look at the real values, follow them back to the place where they go wrong, explain what happens there, fix the code and run the test again.")
            : L("The test \(name) fails. Find the cause, explain it, fix the code and run the test again.")
        let output = test.output.trimmingCharacters(in: .whitespacesAndNewlines)
        var parts = [task]
        if !output.isEmpty { parts.append("```\n" + output.suffix(outputChars) + "\n```") }
        if let change {
            let when = Localization.moment(change.passed)
            parts.append(change.files.isEmpty
                ? L("The test passed \(when) with the same code. Look for what else it depends on: time, order, random values, files or the network.")
                : L("The test passed \(when). This changed between that run and its first failure:"))
            if !change.files.isEmpty { parts.append("```diff\n" + change.text(limit: diffChars).trimmingCharacters(in: .newlines) + "\n```") }
        }
        return parts.joined(separator: "\n\n")
    }
}
