/// Lays out a topologically ordered Git history, newest commits first.
public struct GitHistoryGraph: Sendable {
    public struct Lane: Sendable, Equatable {
        public let column: Int
        public let color: Int
    }

    public struct ParentEdge: Sendable, Equatable {
        public let lane: Lane
        /// False when the parent is outside the visible history, such as a search result gap.
        public let continues: Bool
    }

    public struct Row: Sendable, Equatable {
        public let node: Lane
        public let hasIncoming: Bool
        public let passing: [Lane]
        public let parents: [ParentEdge]
    }

    public let rows: [Row]
    public let columnCount: Int

    private struct Pending {
        let hash: String
        let color: Int
    }

    public init(commits: [GitCommit], continuesPastPage: Bool) {
        let visible = Set(commits.map(\.hash))
        var pending: [Pending?] = []
        var nextColor = 0
        var widestRow = 0

        func reserve(_ entry: Pending, preferred: Int? = nil) -> Int {
            if let column = preferred ?? pending.firstIndex(where: { $0 == nil }) {
                pending[column] = entry
                return column
            }
            pending.append(entry)
            return pending.count - 1
        }

        func newLane(for hash: String) -> Pending {
            defer { nextColor += 1 }
            return Pending(hash: hash, color: nextColor)
        }

        rows = commits.map { commit in
            let incoming = pending.firstIndex { $0?.hash == commit.hash }
            let laneColor = incoming.flatMap { pending[$0]?.color } ?? newLane(for: commit.hash).color
            let column = incoming ?? reserve(Pending(hash: commit.hash, color: laneColor))
            let node = Lane(column: column, color: laneColor)
            pending[column] = nil
            let passing = pending.enumerated().compactMap { index, entry in
                entry.map { Lane(column: index, color: $0.color) }
            }

            var edges: [ParentEdge] = []
            var omitted: [Int] = []
            for (index, hash) in commit.parents.enumerated() {
                if let existing = pending.firstIndex(where: { $0?.hash == hash }), let entry = pending[existing] {
                    edges.append(ParentEdge(lane: Lane(column: existing, color: entry.color), continues: true))
                    continue
                }
                let entry = index == 0 ? Pending(hash: hash, color: laneColor) : newLane(for: hash)
                let target = reserve(entry, preferred: index == 0 ? column : nil)
                let continues = continuesPastPage || visible.contains(hash)
                edges.append(ParentEdge(lane: Lane(column: target, color: entry.color), continues: continues))
                if !continues { omitted.append(target) }
            }
            widestRow = max(widestRow, pending.count)
            for target in omitted { pending[target] = nil }
            while let last = pending.last, last == nil { pending.removeLast() }
            return Row(node: node, hasIncoming: incoming != nil, passing: passing, parents: edges)
        }
        columnCount = widestRow
    }
}
