/// One conflict that Git marked in a file: `<<<<<<<`, both versions with `=======` between them, `>>>>>>>`.
public struct ConflictBlock: Sendable, Equatable {
    public enum Choice: Sendable { case ours, theirs, both }

    /// From the opening to the closing marker.
    public let lines: ClosedRange<Int>
    /// Git's names: during a rebase "ours" is the branch the user's commits are moved to.
    public let ours: Range<Int>
    public let theirs: Range<Int>
    public let oursLabel: String
    public let theirsLabel: String

    /// The complete conflicts of a text; markers without their counterparts are plain text.
    public static func find(in lines: [String]) -> [ConflictBlock] {
        var result: [ConflictBlock] = []
        var start: Int?, base: Int?, middle: Int?
        for (index, line) in lines.enumerated() {
            guard let first = line.utf8.first, first == 0x3C || first == 0x3D || first == 0x3E || first == 0x7C else { continue }
            if line.hasPrefix("<<<<<<< ") {
                (start, base, middle) = (index, nil, nil)
            } else if start != nil, middle == nil, base == nil, line.hasPrefix("|||||||") {
                base = index
            } else if start != nil, middle == nil, line == "=======" || line == "=======\r" {
                middle = index
            } else if let opened = start, let separator = middle, line.hasPrefix(">>>>>>> ") {
                result.append(ConflictBlock(lines: opened...index, ours: (opened + 1)..<(base ?? separator),
                                            theirs: (separator + 1)..<index,
                                            oursLabel: label(lines[opened]), theirsLabel: label(line)))
                (start, base, middle) = (nil, nil, nil)
            }
        }
        return result
    }

    private static func label(_ marker: String) -> String {
        String(marker.dropFirst(8)).filter { $0 != "\r" }
    }

    /// The text with this conflict replaced by the chosen version.
    public func resolved(_ choice: Choice, in lines: [String]) -> [String] {
        let kept = switch choice {
        case .ours: Array(lines[ours])
        case .theirs: Array(lines[theirs])
        case .both: Array(lines[ours]) + Array(lines[theirs])
        }
        return Array(lines[..<self.lines.lowerBound]) + kept + Array(lines[(self.lines.upperBound + 1)...])
    }
}
