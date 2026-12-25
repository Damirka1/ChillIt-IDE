import Foundation

/// The task the agent gets for a failed test, in the language of the interface: the agent answers in it.
public enum TestInvestigation {
    /// The end of a test's output says what was wrong; the agent reads the rest itself.
    static let outputChars = 1_500

    public static func prompt(for test: TestCaseResult, in target: TestTarget) -> String {
        // pytest's id of the test starts it under the debugger as it is.
        let name = test.selector ?? [test.suite, test.name].filter { !$0.isEmpty }.joined(separator: ".")
        let task = DebugPreparation.supports(target)
            ? L("The test \(name) fails. Find the cause with the debugger: look at the real values, follow them back to the place where they go wrong, explain what happens there, fix the code and run the test again.")
            : L("The test \(name) fails. Find the cause, explain it, fix the code and run the test again.")
        let output = test.output.trimmingCharacters(in: .whitespacesAndNewlines)
        return output.isEmpty ? task : task + "\n\n```\n" + output.suffix(outputChars) + "\n```"
    }
}
