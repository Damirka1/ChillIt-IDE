import AlloyApp
import AlloyUI
@testable import ChillItCore
import Foundation
import Testing
@testable import ChillItIDE

/// A lane holds hundreds of tasks, the board only the cards around the visible part.
@MainActor
@Suite(.serialized)
struct KanbanBoardTests {
    private let size = CGSize(width: 1000, height: 700)

    private func board(_ harness: WindowHarness, tasks count: Int) throws -> OPKanbanBoard {
        let font = try #require(harness.context.textRenderer)
        let board = OPKanbanBoard(font: font, bold: font)
        harness.context.root = board
        board.frame = CGRect(origin: .zero, size: size)
        let tasks = try (1...count).map { n in
            try OPTask(["id": .number(Double(n)), "subject": .string("Task number \(n) with a title for two lines"),
                        "_links": ["project": ["title": "Demo", "href": "/api/v3/projects/1"],
                                   "status": ["title": "New", "href": "/api/v3/statuses/1"]]])
        }
        board.update(lanes: [
            .init(status: OPChoice(1, "New"), tasks: tasks, total: count, loading: false, failed: false),
            .init(status: OPChoice(2, "In progress"), tasks: [], total: 0, loading: false, failed: false)
        ], selected: nil, revision: 1, size: size)
        harness.step()
        return board
    }

    private func ids(_ board: OPKanbanBoard) -> [Int] { board.canvasCards.map(\.task.id).sorted() }

    // The window tests share the main thread, so a limit also counts the wait for the others.
    @Test(.timeLimit(.minutes(5))) func onlyVisibleCardsExist() throws {
        guard let harness = try WindowHarness(size: size) else { return }
        let board = try board(harness, tasks: 400)
        #expect(ids(board).first == 1)
        #expect(ids(board).count < 12)

        board.scrollOffset = CGPoint(x: 0, y: 136 * 200)
        harness.step()
        let middle = ids(board)
        #expect(middle.count < 12)
        // Task 201 tops the view; everything down to its bottom edge is there.
        #expect(Set(201...205).isSubset(of: Set(middle)))

        board.scrollOffset = CGPoint(x: 0, y: 136 * 400)
        harness.step()
        #expect(ids(board).last == 400)
        board.scrollOffset = .zero
        harness.step()
        #expect(ids(board).first == 1)
    }

    @Test(.timeLimit(.minutes(5))) func draggedCardSurvivesScrollingAway() throws {
        guard let harness = try WindowHarness(size: size) else { return }
        let board = try board(harness, tasks: 400)
        var moved: [Int] = []
        board.onMove = { task, status in moved = [task, status] }
        func steps(_ n: Int) { for _ in 0..<n { harness.step() } }

        let card = try #require(board.canvasCards.first { $0.task.id == 2 })
        let lane = board.lanePitch
        board.press(card, at: CGPoint(x: 60, y: 44 + 8 + 136 + 20))
        board.dragMoved(to: CGPoint(x: 120, y: 300))
        steps(2)
        board.scrollOffset = CGPoint(x: 0, y: 136 * 100)
        steps(2)
        #expect(ids(board).contains(2))
        #expect(ids(board).contains(101))

        // Dropped into the other lane, then the move is cancelled: the card goes home.
        board.dragMoved(to: CGPoint(x: lane + 60, y: 300))
        steps(20)
        board.release(at: CGPoint(x: lane + 60, y: 300))
        steps(40)
        #expect(moved == [2, 2])
        let waiting = board.pending?.task
        #expect(waiting == 2)
        board.revertPending()
        steps(40)
        let busy = board.isInteracting
        #expect(!busy)
        #expect(!ids(board).contains(2))   // its place is far above the view
        board.scrollOffset = .zero
        steps(2)
        let opacity = board.canvasCards.first { $0.task.id == 2 }?.opacity
        #expect(opacity == 1)
    }

    @Test(.timeLimit(.minutes(5))) func clickSelectsAndDoubleClickOpens() throws {
        guard let harness = try WindowHarness(size: size) else { return }
        let board = try board(harness, tasks: 5)
        var selected: [Int] = [], opened: [Int] = []
        board.onSelect = { selected.append($0) }
        board.onOpen = { opened.append($0) }
        let input = harness.context.inputHandler
        let card = try #require(board.canvasCards.first { $0.task.id == 2 })
        let point = CGPoint(x: card.absoluteFrame.midX, y: card.absoluteFrame.midY)
        func click(_ count: Int) {
            input.handlePointerDown(PointerEvent(position: point, clickCount: count), viewportSize: size)
            input.handlePointerUp(PointerEvent(position: point, clickCount: count))
            harness.step()
        }
        click(1)
        #expect(selected == [2])
        #expect(opened.isEmpty)
        click(2)
        #expect(opened == [2])
    }

    @Test func iconsAreFoundWithoutAManifest() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ChillItAssets-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let icons = folder.appendingPathComponent("Icons/png")
        try FileManager.default.createDirectory(at: icons, withIntermediateDirectories: true)
        #expect(!ChillIcons.isAssetsRoot(folder))
        try Data().write(to: icons.appendingPathComponent("tool-logcat.png"))
        #expect(ChillIcons.isAssetsRoot(folder))
    }
}
