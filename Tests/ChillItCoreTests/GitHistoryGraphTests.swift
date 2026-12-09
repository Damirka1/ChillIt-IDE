@testable import ChillItCore
import Foundation
import Testing

struct GitHistoryGraphTests {
    @Test
    func separatesMergeParentsAndRejoinsAtSharedAncestor() {
        let commits = [commit("merge", parents: ["main", "feature"]), commit("feature", parents: ["root"]),
                       commit("main", parents: ["root"]), commit("root")]
        let graph = GitHistoryGraph(commits: commits, continuesPastPage: false)
        let merge = graph.rows[0]
        let feature = graph.rows[1]
        let main = graph.rows[2]
        let root = graph.rows[3]

        #expect(graph.columnCount == 2)
        #expect(merge.parents.map(\.lane) == [main.node, feature.node])
        #expect(merge.node == main.node)
        #expect(main.node.color != feature.node.color)
        #expect(!merge.hasIncoming)
        #expect(feature.hasIncoming && main.hasIncoming && root.hasIncoming)
        #expect(feature.passing == [main.node])
        #expect(main.parents.first?.lane == root.node)
        #expect(feature.parents.first?.lane == root.node)
        #expect(root.parents.isEmpty)
    }

    @Test
    func connectsAcrossPagesAndStopsAtParentsOmittedBySearch() {
        let tip = commit("tip", parents: ["middle"])
        let middle = commit("middle", parents: ["root"])
        let root = commit("root")

        let firstPage = GitHistoryGraph(commits: [tip], continuesPastPage: true)
        let bothPages = GitHistoryGraph(commits: [tip, middle, root], continuesPastPage: false)
        #expect(firstPage.rows[0] == bothPages.rows[0])
        #expect(firstPage.rows[0].parents.first?.lane == bothPages.rows[1].node)

        let search = GitHistoryGraph(commits: [tip, root], continuesPastPage: false)
        #expect(search.rows[0].parents.first?.continues == false)
        #expect(!search.rows[1].hasIncoming)
        #expect(search.rows[1].passing.isEmpty)
        #expect(search.columnCount == 1)
    }

    private func commit(_ hash: String, parents: [String] = []) -> GitCommit {
        GitCommit(hash: hash, parents: parents, author: "Tests", date: Date(timeIntervalSince1970: 0),
                  refs: [], subject: hash, message: hash)
    }
}
