import AlloyApp
import ChillItCore
import Foundation

/// Fixed-size content for a scroll view.
final class OPPlanningCanvas: Widget {
    var extent = CGSize.zero
    override init() {
        super.init()
        clipsToBounds = false
    }
    override func sizeThatFits(_ proposed: CGSize) -> CGSize { extent }
}

/// Motion timings for the board, in seconds.
private enum Motion {
    static let lift: Float = 0.14
    static let shift: Float = 0.2
    static let placeholder: Float = 0.12
    static let settle: Float = 0.23
}

// MARK: - Card

/// One task on the board. The card only reports the pointer; the board owns the drag.
final class OPKanbanCard: Widget {
    static let height: CGFloat = 128
    let task: OPTask
    weak var board: OPKanbanBoard?
    var lane = 0
    /// Top edge without the lane's drop slot.
    var homeY: CGFloat = 0
    private let hoverTint = RectangleWidget()

    init(task: OPTask) {
        self.task = task
        super.init()
        cursor = .pointingHand
        accessibilityLabel = "#\(task.id) " + task.subject
        hoverTint.isHitTestVisible = false
        hoverTint.zIndex = 5
        hoverTint.cornerRadius = 8
        hoverTint.color = .zero
        addChild(hoverTint)
    }

    override func layoutSubviews() {
        hoverTint.frame = bounds
        super.layoutSubviews()
    }

    override var wantsHover: Bool { true }
    override func hoverBegan() {
        let c = theme.accent
        hoverTint.color = SIMD4(c.x, c.y, c.z, 0.06)
    }
    override func hoverEnded() { hoverTint.color = .zero }

    /// The board pans when the background is dragged; cards keep their own drags.
    override var preventsScrollSteal: Bool { true }
    private func boardPoint(_ local: CGPoint) -> CGPoint {
        guard let board else { return local }
        let a = absoluteFrame.origin, b = board.absoluteFrame.origin
        return CGPoint(x: local.x + a.x - b.x, y: local.y + a.y - b.y)
    }
    override func pointerDown(_ event: PointerEvent) -> Bool {
        guard event.button == .secondary else {
            board?.clickCount = event.clickCount
            return super.pointerDown(event)
        }
        let origin = absoluteFrame.origin
        board?.onContextMenu(task.id, CGPoint(x: origin.x + event.position.x, y: origin.y + event.position.y))
        return true
    }
    override func touchBegan(at point: CGPoint) -> Bool {
        board?.press(self, at: boardPoint(point))
        return true
    }
    override func touchMoved(at point: CGPoint) -> Bool {
        board?.dragMoved(to: boardPoint(point))
        return true
    }
    override func touchEnded(at point: CGPoint) -> Bool {
        board?.release(at: boardPoint(point))
        return true
    }
    override func touchCancelled() { board?.cancelDrag() }

    /// Draws the card face into `host`; also used for the lifted copy.
    static func populate(_ host: Widget, task: OPTask, width: CGFloat, selected: Bool, pending: Bool,
                         theme: WidgetTheme, font: TextRenderer, bold: TextRenderer) {
        let p = ChillPalette.of(theme)
        func box(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ color: SIMD4<Float>, _ r: Float = 0) {
            let view = RectangleWidget()
            view.isHitTestVisible = false
            view.frame = CGRect(x: x, y: y, width: w, height: h)
            view.color = color
            view.cornerRadius = r
            host.addChild(view)
        }
        func text(_ value: String, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ color: SIMD4<Float>, _ size: Float = 11,
                  strong: Bool = false, right: Bool = false, lines: Int = 1) {
            let label = TextWidget(textRenderer: strong ? bold : font)
            label.isHitTestVisible = false
            label.fontSize = size
            label.color = color
            label.clipsToBounds = true
            if lines > 1 {
                label.wrapsContent = true
                let limit = CGSize(width: max(1, w), height: .greatestFiniteMagnitude)
                let maxH = CGFloat(lines) * (CGFloat(size) + 6)
                label.string = value
                if label.layoutSize(limit).height > maxH {
                    var lo = 0, hi = value.count
                    while lo < hi {
                        let mid = (lo + hi + 1) / 2
                        label.string = String(value.prefix(mid)) + "…"
                        if label.layoutSize(limit).height <= maxH { lo = mid } else { hi = mid - 1 }
                    }
                    label.string = String(value.prefix(lo)).trimmingCharacters(in: .whitespaces) + "…"
                }
                label.frame = CGRect(x: x, y: y, width: max(1, w), height: maxH)
            } else {
                label.setString(value, truncatingTo: max(1, w))
                let drawn = min(w, ceil(label.width(of: label.string)) + 1)
                label.frame = CGRect(x: right ? x + w - drawn : x, y: y, width: drawn, height: CGFloat(size) + 8)
            }
            host.addChild(label)
        }
        let h = height
        let style = OPVisualStyle.statusBadge(for: task.links["status"]?.name ?? "", theme: theme)
        box(0, 0, width, h, selected ? p.accent : p.border, 8)
        box(1, 1, width - 2, h - 2, p.island, 7)
        box(1, 10, 3, 20, style.dot, 1.5)
        let type = task.links["type"]?.name ?? L("Task")
        var head = type.uppercased()
        if let points = task.storyPoints { head += "  ·  \(points) SP" }
        text(head, 12, 9, width - 86, OPVisualStyle.typeDotColor(for: type, theme: theme), 10, strong: true)
        text("#\(task.id)", width - 72, 8, 60, p.textSecondary, 11, right: true)
        text(task.subject, 12, 27, width - 24, p.text, 13, strong: true, lines: 2)
        let schedule = OPSchedule(task)
        let overdue = task.isOverdue() && !opIsClosed(task)
        text(task.project.name, 12, 67, width - 120, p.textSecondary)
        if let due = schedule.due {
            text(OPDay.display(due), width - 104, 67, 92, overdue ? p.danger : p.textSecondary, 11, strong: overdue, right: true)
        }
        box(12, 91, width - 24, 3, p.border, 1.5)
        if let percent = task.percentageDone, percent > 0 {
            box(12, 91, (width - 24) * CGFloat(min(100, percent)) / 100, 3, style.dot, 1.5)
        }
        let person = task.links["assignee"]?.name
        box(12, 100, 20, 20, person.map(opAvatarColor(for:)) ?? p.textMuted, 10)
        text(person.map(opInitials(for:)) ?? "–", 12, 101, 20, p.onAccent, 8, strong: true)
        if let label = host.children.last { label.frame.origin.x = 12 + ((20 - label.frame.width) / 2).rounded() }
        text(person ?? L("Unassigned"), 38, 101, width - 130, p.textSecondary)
        let priority = task.links["priority"]?.name ?? ""
        if pending {
            text(L("Saving…"), width - 152, 101, 140, p.accent, 11, strong: true, right: true)
        } else if !priority.isEmpty {
            text(priority, width - 96, 101, 84, OPVisualStyle.priorityColor(for: priority, theme: theme), 11, strong: true, right: true)
        }
    }
}

func opIsClosed(_ task: OPTask) -> Bool {
    let s = (task.links["status"]?.name ?? "").lowercased()
    return ["closed", "done", "resolved", "rejected", "закрыт", "выполн", "готов", "решен", "отклон"].contains { s.contains($0) }
}

// MARK: - Board

/// Status lanes with animated drag and drop. Dragging lifts a copy of the card
/// (scale 1.02 and a shadow) that follows the pointer; the card's own slot stays
/// as a faded placeholder. The lane under the pointer opens a dashed slot at its
/// top and pushes its cards down. Dropping saves the move at once: the card waits
/// in the slot as "Saving…" until the server accepts it, and slides back on an error.
/// A click selects a card, a double click opens it.
final class OPKanbanBoard: Widget {
    struct LaneData {
        let status: OPChoice
        let tasks: [OPTask]
        let total: Int
        let loading: Bool
        let failed: Bool
    }

    var onOpen: (Int) -> Void = { _ in }
    var onSelect: (Int) -> Void = { _ in }
    /// Clicks in a row at the last press; the second one opens the card.
    var clickCount = 1
    /// Right click on a card (window coordinates).
    var onContextMenu: (_ task: Int, CGPoint) -> Void = { _, _ in }
    var onMove: (_ task: Int, _ status: Int) -> Void = { _, _ in }
    var onDragStart: (Int) -> Void = { _ in }
    var onLoadMore: (Int) -> Void = { _ in }
    var onRetry: (Int) -> Void = { _ in }

    private let font: TextRenderer
    private let bold: TextRenderer
    private let headerScroll = ScrollViewWidget()
    private let scroll = ScrollViewWidget()
    private let strip = OPPlanningCanvas()
    private let canvas = OPPlanningCanvas()
    /// Clipped to the board: a card flying home never crosses the panels around it.
    private let dragLayer = ClipContainer()
    private let headerH: CGFloat = 44
    private let gap: CGFloat = 8
    private var cardStep: CGFloat { OPKanbanCard.height + gap }

    private var lanes: [LaneData] = []
    private var pitch: CGFloat = 260
    private var laneW: CGFloat { pitch - 10 }
    private var cardW: CGFloat { laneW - 12 }
    private var buildKey = ""
    private var selected: Int?
    /// Cards on screen and a little around it; `showVisibleCards` makes and drops them while scrolling.
    private var cards: [Int: OPKanbanCard] = [:]
    /// What follows the last card of a lane: "Load more", "Retry" or a note.
    private var laneFoot: [(widget: Widget, y: CGFloat)?] = []
    private var viewport = CGSize.zero
    private var laneShift: [TimedAnimation<CGFloat>] = []
    private var laneFill: [RectangleWidget] = []
    private var laneTint: [TimedAnimation<SIMD4<Float>>] = []
    private var laneBase = SIMD4<Float>(repeating: 0)
    private let placeholder = DropPlaceholderWidget()
    private var placeholderAlpha = TimedAnimation<Float>(0)
    private let blockedNote = Widget()
    private var deferredUpdate: (() -> Void)?

    private struct Drag {
        let card: OPKanbanCard
        let lane: Int
        var grab: CGPoint
        var target: Int?
    }
    private var tracker = DragGestureTracker(threshold: 5)
    private var drag: Drag?
    private var lift: DragLiftContainer?
    private var liftMotion = TimedAnimation<CGPoint>(.zero)
    private var liftDone: (() -> Void)?
    private var pointer = CGPoint.zero
    private var allowed: [Int: Set<Int>] = [:]
    private(set) var pending: (task: Int, lane: Int, card: Widget)?

    var isInteracting: Bool { drag != nil || lift != nil }
    var canvasCards: [OPKanbanCard] { canvas.children.compactMap { $0 as? OPKanbanCard } }
    var lanePitch: CGFloat { pitch }

    init(font: TextRenderer, bold: TextRenderer) {
        self.font = font
        self.bold = bold
        super.init()
        headerScroll.axes = .horizontal
        headerScroll.showsHorizontalIndicator = false
        headerScroll.isHitTestVisible = false
        headerScroll.setContent(strip)
        scroll.axes = .both
        scroll.setContent(canvas)
        scroll.onContentOffsetChange = { [weak self] offset in
            self?.headerScroll.contentOffset = CGPoint(x: offset.x, y: 0)
            self?.headerScroll.setNeedsLayout()
            self?.showVisibleCards()
        }
        dragLayer.isHitTestVisible = false
        dragLayer.zIndex = 20
        // Cards come and go below these.
        placeholder.zIndex = 5
        blockedNote.isHitTestVisible = false
        blockedNote.zIndex = 10
        addChild(headerScroll)
        addChild(scroll)
        addChild(dragLayer)
    }

    override func layoutSubviews() {
        headerScroll.frame = CGRect(x: 0, y: 0, width: bounds.width, height: headerH)
        scroll.frame = CGRect(x: 0, y: headerH, width: bounds.width, height: max(0, bounds.height - headerH))
        dragLayer.frame = bounds
        if viewport != scroll.frame.size, !lanes.isEmpty {
            viewport = scroll.frame.size
            showVisibleCards()
        }
        super.layoutSubviews()
    }

    var scrollOffset: CGPoint {
        get { scroll.contentOffset }
        set {
            scroll.contentOffset = newValue
            scroll.setNeedsLayout()
        }
    }

    /// Rebuilds the lanes only when what they show changed. Mid-drag updates wait for the drop.
    func update(lanes data: [LaneData], selected: Int?, revision: Int, size: CGSize) {
        let key = "\(revision)|\(selected ?? 0)|\(Int(size.width))|\(Int(size.height))|\(OPVisualStyle.isDark(theme))"
        guard key != buildKey else { return }
        if isInteracting {
            deferredUpdate = { [weak self] in self?.update(lanes: data, selected: selected, revision: revision, size: size) }
            return
        }
        buildKey = key
        self.selected = selected
        lanes = data
        build(width: size.width, height: size.height)
    }

    private func build(width: CGFloat, height: CGFloat) {
        let p = ChillPalette.of(theme)
        strip.removeAllChildren()
        canvas.removeAllChildren()
        cards = [:]
        laneFoot = []
        laneShift = []
        laneFill = []
        laneTint = []
        laneBase = p.islandAlt
        viewport = CGSize(width: width, height: max(0, height - headerH))
        pitch = min(320, max(240, floor((width + 10) / CGFloat(max(1, lanes.count)))))
        let tallest = lanes.map { CGFloat($0.tasks.count) * (OPKanbanCard.height + gap) + 64 }.max() ?? 0
        let contentH = max(height - headerH - 4, tallest + OPKanbanCard.height + gap)
        strip.extent = CGSize(width: pitch * CGFloat(lanes.count) - 10, height: headerH)
        canvas.extent = CGSize(width: strip.extent.width, height: contentH)
        func rect(_ host: Widget, _ frame: CGRect, _ color: SIMD4<Float>, _ r: Float = 0) -> RectangleWidget {
            let view = RectangleWidget()
            view.isHitTestVisible = false
            view.frame = frame
            view.color = color
            view.cornerRadius = r
            host.addChild(view)
            return view
        }
        func label(_ host: Widget, _ text: String, _ frame: CGRect, _ color: SIMD4<Float>, _ size: Float = 12,
                   strong: Bool = false, center: Bool = false) -> TextWidget {
            let view = TextWidget(textRenderer: strong ? bold : font)
            view.isHitTestVisible = false
            view.fontSize = size
            view.color = color
            view.setString(text, truncatingTo: frame.width)
            var f = frame
            if center {
                let w = ceil(view.width(of: view.string))
                f.origin.x += ((frame.width - w) / 2).rounded()
                f.size.width = w + 1
                view.verticalAlign = .inkBounds
            }
            view.frame = f
            host.addChild(view)
            return view
        }
        for (i, lane) in lanes.enumerated() {
            let x = CGFloat(i) * pitch
            let style = OPVisualStyle.statusBadge(for: lane.status.name, theme: theme)
            _ = rect(strip, CGRect(x: x, y: 0, width: laneW, height: 38), p.islandAlt, 7)
            _ = rect(strip, CGRect(x: x + 12, y: 15, width: 8, height: 8), style.dot, 4)
            _ = label(strip, lane.status.name, CGRect(x: x + 28, y: 9, width: laneW - 100, height: 20), p.text, 13, strong: true)
            let count = lane.loading && lane.tasks.isEmpty ? "…" : lane.tasks.count < lane.total ? "\(lane.tasks.count)/\(lane.total)" : "\(lane.total)"
            let countW: CGFloat = count.count > 3 ? 56 : 30
            _ = rect(strip, CGRect(x: x + laneW - countW - 9, y: 8, width: countW, height: 22), style.fill, 8)
            _ = label(strip, count, CGRect(x: x + laneW - countW - 9, y: 9, width: countW, height: 20), style.text, 12, strong: true, center: true)

            laneFill.append(rect(canvas, CGRect(x: x, y: 0, width: laneW, height: contentH), p.islandAlt, 8))
            laneTint.append(TimedAnimation(p.islandAlt))
            laneShift.append(TimedAnimation(0))
            var foot: (Widget, CGFloat)?
            let footY = 8 + CGFloat(lane.tasks.count) * (OPKanbanCard.height + gap)
            if lane.failed {
                let retry = PrimaryButton(font, title: L("Retry"), style: .secondary) { [weak self] in self?.onRetry(lane.status.id) }
                retry.frame = CGRect(x: x + 6, y: footY, width: cardW, height: 30)
                canvas.addChild(retry)
                foot = (retry, footY)
            } else if lane.loading {
                foot = (label(canvas, L("Loading…"), CGRect(x: x + 14, y: footY + 4, width: cardW - 16, height: 20), p.textMuted), footY + 4)
            } else if lane.tasks.count < lane.total {
                let more = PrimaryButton(font, title: L("Load \(min(OPPlanningStore.lanePageSize, lane.total - lane.tasks.count)) more"),
                                         style: .secondary) { [weak self] in self?.onLoadMore(lane.status.id) }
                more.frame = CGRect(x: x + 6, y: footY, width: cardW, height: 30)
                canvas.addChild(more)
                foot = (more, footY)
            } else if lane.tasks.isEmpty {
                foot = (label(canvas, L("No tasks"), CGRect(x: x + 14, y: footY + 4, width: cardW - 16, height: 20), p.textMuted), footY + 4)
            }
            laneFoot.append(foot)
        }
        placeholder.frame = .zero
        placeholderAlpha.set(0)
        placeholder.opacity = 0
        placeholder.cornerRadius = 8
        canvas.addChild(placeholder)
        blockedNote.removeAllChildren()
        blockedNote.frame = .zero
        canvas.addChild(blockedNote)
        showVisibleCards()
        layout()
    }

    /// Where a card of `lane` belongs on the canvas, without the lane's drop slot.
    private func cardOrigin(lane: Int, index: Int) -> CGPoint {
        CGPoint(x: CGFloat(lane) * pitch + 6, y: 8 + CGFloat(index) * cardStep)
    }

    /// Makes the cards that scrolled into view and drops the ones that left it, so a lane of
    /// hundreds of tasks costs as much as the screenful it shows.
    private func showVisibleCards() {
        guard laneShift.count == lanes.count else { return }   // the lanes are being rebuilt
        // Two cards of slack: fast scrolling and an opening drop slot never show a hole.
        let top = scroll.contentOffset.y - 2 * cardStep, bottom = scroll.contentOffset.y + viewport.height + 2 * cardStep
        let left = scroll.contentOffset.x - pitch, right = scroll.contentOffset.x + viewport.width
        var visible = Set<Int>()
        for (i, lane) in lanes.enumerated() {
            let x = CGFloat(i) * pitch
            guard x >= left, x <= right, !lane.tasks.isEmpty else { continue }
            let first = max(0, Int(floor((top - 8) / cardStep)))
            let last = min(lane.tasks.count - 1, Int(floor((bottom - 8) / cardStep)))
            guard first <= last else { continue }
            for n in first...last {
                let task = lane.tasks[n]
                visible.insert(task.id)
                guard cards[task.id] == nil else { continue }
                let card = OPKanbanCard(task: task)
                card.board = self
                let origin = cardOrigin(lane: i, index: n)
                card.homeY = origin.y
                card.lane = i
                card.frame = CGRect(x: origin.x, y: (origin.y + laneShift[i].value).rounded(), width: cardW, height: OPKanbanCard.height)
                OPKanbanCard.populate(card, task: task, width: cardW, selected: task.id == selected, pending: false,
                                      theme: theme, font: font, bold: bold)
                canvas.addChild(card)
                cards[task.id] = card
            }
        }
        // A pressed or faded card belongs to a drag in progress: it stays until the drag is over.
        for (id, card) in cards where !visible.contains(id) && card.opacity == 1 && card !== drag?.card {
            card.removeFromParent()
            cards[id] = nil
        }
    }

    // MARK: Allowed transitions

    /// Statuses the server's workflow allows for `task` (from its edit form).
    func setAllowed(_ statuses: Set<Int>, for task: Int) {
        allowed[task] = statuses
        if let drag { retarget(drag.target, force: true) }
    }

    private func isAllowed(_ lane: Int) -> Bool? {
        guard let drag, lanes.indices.contains(lane) else { return nil }
        guard let set = allowed[drag.card.task.id] else { return nil }
        return set.contains(lanes[lane].status.id)
    }

    // MARK: Drag

    func press(_ card: OPKanbanCard, at point: CGPoint) {
        guard lift == nil, pending == nil else { return }
        tracker.begin(at: point)
        pointer = point
        let origin = boardFrame(of: card).origin
        guard let lane = lanes.firstIndex(where: { $0.tasks.contains { $0.id == card.task.id } }) else { return }
        drag = Drag(card: card, lane: lane, grab: CGPoint(x: point.x - origin.x, y: point.y - origin.y), target: nil)
    }

    func dragMoved(to point: CGPoint) {
        guard let current = drag else { return }
        pointer = point
        if tracker.move(to: point) { startLift(current) }
        guard tracker.isDragging else { return }
        positionLift()
        _ = current
        retarget(laneIndex(at: point), force: false)
    }

    func release(at point: CGPoint) {
        guard let current = drag else { return }
        pointer = point
        switch tracker.end() {
        case .pressed:
            drag = nil
            showVisibleCards()
            if clickCount == 2 { onOpen(current.card.task.id) } else if clickCount == 1 { onSelect(current.card.task.id) }
        case .dragging:
            if let target = current.target, target != current.lane, isAllowed(target) != false {
                dropIntoSlot(current, lane: target)
            } else {
                returnHome(current)
            }
        default:
            drag = nil
        }
    }

    /// Escape or a lost pointer: the card slides back.
    @discardableResult
    func cancelDrag() -> Bool {
        guard let current = drag else { return false }
        let wasDragging = tracker.isDragging
        tracker.cancel()
        if wasDragging { returnHome(current) } else { drag = nil }
        return wasDragging
    }

    private func boardFrame(of widget: Widget) -> CGRect {
        let a = widget.absoluteFrame, b = absoluteFrame
        return CGRect(x: a.minX - b.minX, y: a.minY - b.minY, width: a.width, height: a.height)
    }

    private func canvasToBoard(_ p: CGPoint) -> CGPoint {
        CGPoint(x: p.x - scroll.contentOffset.x + scroll.frame.minX, y: p.y - scroll.contentOffset.y + scroll.frame.minY)
    }

    private func laneIndex(at point: CGPoint) -> Int? {
        guard point.x >= 0, point.x <= bounds.width, point.y >= 0, point.y <= bounds.height + 40 else { return nil }
        let x = point.x + scroll.contentOffset.x
        let index = Int(floor(x / pitch))
        guard lanes.indices.contains(index), x - CGFloat(index) * pitch <= laneW + 5 else { return nil }
        return index
    }

    private func startLift(_ current: Drag) {
        let holder = DragLiftContainer()
        holder.cornerRadius = 8
        holder.shadowColor = OPVisualStyle.isDark(theme) ? SIMD4(0, 0, 0, 0.55) : SIMD4(0.05, 0.1, 0.2, 0.22)
        let face = Widget()
        face.isHitTestVisible = false
        face.frame = CGRect(x: 0, y: 0, width: cardW, height: OPKanbanCard.height)
        OPKanbanCard.populate(face, task: current.card.task, width: cardW, selected: false, pending: false,
                              theme: theme, font: font, bold: bold)
        holder.addChild(face)
        holder.frame = boardFrame(of: current.card)
        dragLayer.addChild(holder)
        holder.setLifted(true, duration: Motion.lift)
        holder.layout()
        lift = holder
        liftMotion.set(holder.frame.origin)
        current.card.opacity = 0.35
        onDragStart(current.card.task.id)
    }

    private func positionLift() {
        guard let lift, let drag else { return }
        let origin = CGPoint(x: (pointer.x - drag.grab.x).rounded(), y: (pointer.y - drag.grab.y).rounded())
        liftMotion.set(origin)
        if lift.frame.origin != origin {
            lift.frame.origin = origin
            lift.setNeedsLayout()
        }
    }

    /// Opens a slot in `lane` (or none), closing the previous one.
    private func retarget(_ lane: Int?, force: Bool) {
        guard var current = drag else { return }
        let old = current.target
        guard force || lane != old else { return }
        current.target = lane
        drag = current
        let p = ChillPalette.of(theme)
        for i in laneShift.indices {
            let isTarget = i == lane && i != current.lane
            let ok = isTarget ? isAllowed(i) != false : false
            laneShift[i].animate(to: isTarget && ok ? OPKanbanCard.height + gap : 0, duration: Motion.shift, easing: .easeInOut)
            let tint: SIMD4<Float>
            if isTarget && !ok {
                tint = SIMD4<Float>.blend(laneBase, SIMD4(p.danger.x, p.danger.y, p.danger.z, 1), 0.1)
            } else if isTarget {
                tint = SIMD4<Float>.blend(laneBase, SIMD4(p.accent.x, p.accent.y, p.accent.z, 1), 0.1)
            } else {
                tint = laneBase
            }
            laneTint[i].animate(to: tint, duration: Motion.placeholder)
        }
        blockedNote.removeAllChildren()
        blockedNote.frame = .zero
        if let lane, lane != current.lane, isAllowed(lane) != false {
            let x = CGFloat(lane) * pitch + 6
            placeholder.strokeColor = SIMD4(p.accent.x, p.accent.y, p.accent.z, 0.75)
            placeholder.fillColor = SIMD4(p.accent.x, p.accent.y, p.accent.z, 0.07)
            if old != lane { placeholderAlpha.set(0) }
            placeholder.frame = CGRect(x: x, y: 8, width: cardW, height: OPKanbanCard.height)
            placeholderAlpha.animate(to: 1, duration: Motion.placeholder)
        } else {
            placeholderAlpha.animate(to: 0, duration: Motion.placeholder)
            if let lane, lane != current.lane {
                let x = CGFloat(lane) * pitch + 6
                // An opaque banner over the lane top: this status is off limits for the card.
                blockedNote.frame = CGRect(x: x, y: 8, width: cardW, height: 44)
                let edge = RectangleWidget()
                edge.frame = blockedNote.bounds
                edge.color = SIMD4(p.danger.x, p.danger.y, p.danger.z, 0.55)
                edge.cornerRadius = 8
                blockedNote.addChild(edge)
                let bg = RectangleWidget()
                bg.frame = blockedNote.bounds.insetBy(dx: 1, dy: 1)
                bg.color = SIMD4<Float>.blend(p.island, SIMD4(p.danger.x, p.danger.y, p.danger.z, 1), 0.1)
                bg.cornerRadius = 7
                blockedNote.addChild(bg)
                let text = TextWidget(textRenderer: bold)
                text.fontSize = 12
                text.color = p.danger
                text.setString(L("Not allowed by the workflow"), truncatingTo: cardW - 24)
                let tw = ceil(text.width(of: text.string))
                text.frame = CGRect(x: ((cardW - tw) / 2).rounded(), y: 12, width: tw + 1, height: 20)
                blockedNote.addChild(text)
            }
        }
        setNeedsLayout()
    }

    private func dropIntoSlot(_ current: Drag, lane: Int) {
        guard let lift else { return }
        let slot = canvasToBoard(CGPoint(x: CGFloat(lane) * pitch + 6, y: 8))
        lift.setLifted(false, duration: Motion.settle)
        liftMotion.animate(to: slot, duration: Motion.settle, easing: .easeOut)
        let task = current.card.task
        let status = lanes[lane].status.id
        liftDone = { [weak self] in
            guard let self else { return }
            // The card waits in the slot, clearly not saved yet.
            let ghost = Widget()
            ghost.isHitTestVisible = false
            ghost.frame = CGRect(x: CGFloat(lane) * self.pitch + 6, y: 8, width: self.cardW, height: OPKanbanCard.height)
            OPKanbanCard.populate(ghost, task: task, width: self.cardW, selected: false, pending: true,
                                  theme: self.theme, font: self.font, bold: self.bold)
            ghost.opacity = 0.92
            self.canvas.addChild(ghost)
            self.pending = (task.id, lane, ghost)
            self.placeholderAlpha.animate(to: 0, duration: Motion.placeholder)
            self.onMove(task.id, status)
        }
        drag = nil
    }

    private func returnHome(_ current: Drag) {
        guard let lift else { drag = nil; return }
        lift.setLifted(false, duration: Motion.settle)
        liftMotion.animate(to: boardFrame(of: current.card).origin, duration: Motion.settle, easing: .easeOut)
        drag = nil
        closeSlots()
        liftDone = { [weak self] in self?.settle(current.card.task.id) }
    }

    /// The card is back in its lane: solid again, and gone if the board scrolled away from it.
    private func settle(_ task: Int) {
        cards[task]?.opacity = 1
        showVisibleCards()
    }

    private func closeSlots() {
        for i in laneShift.indices {
            laneShift[i].animate(to: 0, duration: Motion.shift, easing: .easeInOut)
            laneTint[i].animate(to: laneBase, duration: Motion.placeholder)
        }
        placeholderAlpha.animate(to: 0, duration: Motion.placeholder)
        blockedNote.removeAllChildren()
        blockedNote.frame = .zero
    }

    /// The move was cancelled or failed: the waiting card slides back to its lane.
    func revertPending() {
        guard let waiting = pending else { return }
        pending = nil
        let from = boardFrame(of: waiting.card)
        waiting.card.removeFromParent()
        closeSlots()
        guard let lane = lanes.firstIndex(where: { $0.tasks.contains { $0.id == waiting.task } }),
              let index = lanes[lane].tasks.firstIndex(where: { $0.id == waiting.task }) else { return }
        let holder = DragLiftContainer()
        holder.cornerRadius = 8
        let face = Widget()
        face.isHitTestVisible = false
        face.frame = CGRect(x: 0, y: 0, width: cardW, height: OPKanbanCard.height)
        OPKanbanCard.populate(face, task: lanes[lane].tasks[index], width: cardW, selected: false, pending: false,
                              theme: theme, font: font, bold: bold)
        holder.addChild(face)
        holder.frame = from
        dragLayer.addChild(holder)
        lift = holder
        liftMotion.set(from.origin)
        liftMotion.animate(to: canvasToBoard(cardOrigin(lane: lane, index: index)), duration: Motion.settle, easing: .easeOut)
        liftDone = { [weak self] in self?.settle(waiting.task) }
    }

    /// The server accepted the move; fresh data replaces the board.
    func acceptPending() {
        guard let waiting = pending else { return }
        pending = nil
        cards[waiting.task]?.opacity = 1
        closeSlots()
        buildKey = ""
    }

    // MARK: Animation

    override func updateAnimation(dt: Float) {
        var moved = false
        if tracker.isDragging, drag != nil {
            // Edge auto-scroll while the pointer rests near the board's edges.
            let v = EdgeAutoScroll.velocity(for: pointer, in: scroll.frame, margin: 52, maxSpeed: 1100)
            if v != .zero {
                let before = scroll.contentOffset
                scrollOffset = CGPoint(x: before.x + v.x * CGFloat(dt), y: before.y + v.y * CGFloat(dt))
                if scroll.contentOffset != before {
                    retarget(laneIndex(at: pointer), force: false)
                    requestAnimationTick()
                }
            }
        }
        for i in laneShift.indices where laneShift[i].tick(dt: dt) {
            let shift = laneShift[i].value
            func place(_ widget: Widget, _ home: CGFloat) {
                let y = (home + shift).rounded()
                if widget.frame.minY != y { widget.frame.origin.y = y; moved = true }
            }
            for card in cards.values where card.lane == i { place(card, card.homeY) }
            if let foot = laneFoot[i] { place(foot.widget, foot.y) }
        }
        for i in laneTint.indices where laneTint[i].tick(dt: dt) {
            laneFill[i].color = laneTint[i].value
        }
        if placeholderAlpha.tick(dt: dt) {
            placeholder.opacity = placeholderAlpha.value
            if placeholderAlpha.value == 0 && placeholderAlpha.target == 0 { placeholder.frame = .zero }
        }
        if let lift, !tracker.isDragging {
            if liftMotion.tick(dt: dt) {
                lift.frame.origin = CGPoint(x: liftMotion.value.x.rounded(), y: liftMotion.value.y.rounded())
                lift.setNeedsLayout()
            } else if !lift.lift.isAnimating {
                lift.removeFromParent()
                self.lift = nil
                let done = liftDone
                liftDone = nil
                done?()
                if let deferred = deferredUpdate, !isInteracting {
                    deferredUpdate = nil
                    deferred()
                }
            }
            if self.lift != nil { requestAnimationTick() }
        }
        if moved { canvas.setNeedsLayout() }
        super.updateAnimation(dt: dt)
    }
}
