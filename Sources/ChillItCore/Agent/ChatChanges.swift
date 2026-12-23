import Foundation

/// What a chat did to one file, in however many steps: from the first version to the last one.
public struct ChatFileChange: Sendable, Equatable {
    public enum Kind: Sendable, Equatable { case added, edited, deleted, moved }

    /// Project-relative path now, or the last one of a deleted file.
    public var path: String
    public var movedFrom: String?
    public var kind: Kind
    /// Unified diff between the first and the last version.
    public var diff: String
    public var added: Int
    public var removed: Int
    /// The agent's changes behind it, in order.
    public var ids: [String]

    /// The files these changes touched, in the order they were first touched. A file that is as it was before is left
    /// out. `known` results are taken over while nothing happened to their file.
    public static func files(_ changes: [AgentFileChange], known: [ChatFileChange] = []) -> [ChatFileChange] {
        var chains: [[AgentFileChange]] = []
        var places: [String: Int] = [:]
        for change in changes {
            let place = change.movedFrom.flatMap { places.removeValue(forKey: $0) } ?? places[change.path]
            if let place { chains[place].append(change) } else { chains.append([change]) }
            places[change.path] = place ?? chains.count - 1
        }
        let ready = Dictionary(known.map { ($0.ids, $0) }) { first, _ in first }
        return chains.compactMap { chain in
            let ids = chain.map(\.id)
            return ready[ids] ?? make(chain, ids)
        }
    }

    private static func make(_ chain: [AgentFileChange], _ ids: [String]) -> ChatFileChange? {
        guard let first = chain.first, let last = chain.last else { return nil }
        let origin = first.movedFrom ?? first.path
        let moved = first.before != nil && last.after != nil && origin != last.path
        if !moved, first.before == last.after { return nil }
        let kind: Kind = first.before == nil ? .added : last.after == nil ? .deleted : moved ? .moved : .edited
        var diff = last.diff
        if chain.count > 1 {
            let old = first.before.map(text), new = last.after.map(text)
            let labels = (first.before == nil ? "/dev/null" : "a/" + origin, last.after == nil ? "/dev/null" : "b/" + last.path)
            if old == .some(nil) || new == .some(nil) {
                diff = "--- \(labels.0)\n+++ \(labels.1)\nBinary files differ\n"
            } else {
                diff = ParsedDiff.generateUnified(old: (old ?? "") ?? "", new: (new ?? "") ?? "", oldLabel: labels.0, newLabel: labels.1)
            }
        }
        let parsed = ParsedDiff.parse(diff)
        return ChatFileChange(path: last.path, movedFrom: moved ? origin : nil, kind: kind, diff: diff,
                              added: parsed.addedCount, removed: parsed.removedCount, ids: ids)
    }

    private static func text(_ data: Data) -> String? {
        guard !data.contains(0) else { return nil }
        return String(data: data, encoding: .utf8)
    }
}
