import AlloyApp
import ChillItCore
import Foundation

/// Timeline of tasks with a frozen task column, a two-level date header, zoom
/// presets, Ctrl+wheel zoom around the pointer, dependency arrows, a collapsible
/// hierarchy and bar dragging (move, or change the start / due date by the edges).
///
/// Everything is drawn from pooled widgets in `refresh()`, which only computes
/// what is visible: scrolling and zooming move existing widgets, and nothing
/// ticks once the motion settles.
final class OPGanttChart: Widget {
    enum Zoom: String, CaseIterable {
        case day = "Day", week = "Week", month = "Month", quarter = "Quarter"
        var pxPerDay: CGFloat {
            switch self {
            case .day: return 56
            case .week: return 22
            case .month: return 6
            case .quarter: return 2.2
            }
        }
    }

    struct Row {
        let task: OPTask
        let schedule: OPSchedule
        let depth: Int
        let hasChildren: Bool
    }

    /// A double click on a task's row or bar; a single one selects the task.
    var onOpen: (Int) -> Void = { _ in }
    var onSelect: (Int) -> Void = { _ in }
    private var clickCount = 1
    var onReschedule: (_ task: Int, _ start: Int?, _ due: Int?) -> Void = { _, _, _ in }
    var onVisibleRange: (ClosedRange<Int>) -> Void = { _ in }
    /// Right click on a task's row or bar (window coordinates).
    var onContextMenu: (_ task: Int, CGPoint) -> Void = { _, _ in }
    var calendar = OPWorkCalendar()

    private let font: TextRenderer
    private let bold: TextRenderer
    static let minPx: CGFloat = 0.6, maxPx: CGFloat = 120
    private let toolbarH: CGFloat = 42
    private let headerH: CGFloat = 54
    private let rowH: CGFloat = 34
    private let barH: CGFloat = 20
    private var leftW: CGFloat

    // View state.
    private var px: TimedAnimation<CGFloat>
    private var origin = TimedAnimation<CGFloat>(0)
    private var anchor: (day: CGFloat, x: CGFloat)?
    private var scrollY: CGFloat = 0
    private var zoomMode: Zoom?
    private var positioned = false
    private var rowsPositioned = false

    // Data.
    private var rows: [Row] = []
    private var rowOf: [Int: Int] = [:]
    private var dependencies: [OPDependency] = []
    private var collapsed = Set<Int>()
    private var allTasks: [OPTask] = []
    private var dataRevision = -1
    private var selected: Int?
    private var statusText = ""
    private var today = OPDay.today

    // Regions and pools.
    private let toolbar = Widget()
    private let corner = ClipContainer()
    private let timeHeader = ClipContainer()
    private let leftBody = ClipContainer()
    private let timeBody = ClipContainer()
    private let tip = Widget()
    private let headerRects = OPRectPool()
    private let headerLabels: OPLabelPool
    private let gridRects = OPRectPool()
    private let rowRects = OPRectPool()
    private let arrowRects = OPRectPool()
    private let barRects = OPRectPool()
    private let barLabels: OPLabelPool
    private let leftRects = OPRectPool()
    /// Its own layer: the regions stretch their direct children over themselves.
    private let disclosureLayer = Widget()
    private var disclosures: [AssetIcon] = []
    private var usedDisclosures = 0
    private let leftLabels: OPLabelPool
    private let cornerRects = OPRectPool()
    private let cornerLabels: OPLabelPool
    private let tipRects = OPRectPool()
    private let tipLabels: OPLabelPool
    private let splitter = RectangleWidget()
    private var toolbarKey = ""
    private var statusLabel: TextWidget?
    private var dirty = true
    private var lastRange: ClosedRange<Int>?

    // Interaction.
    private enum EditKind { case move, start, end }
    private struct Edit {
        let task: Int
        let kind: EditKind
        let original: OPSchedule
        var current: OPSchedule
        let pressDay: CGFloat
    }
    private enum Gesture { case none, bar(Edit), pan(origin: CGFloat, scroll: CGFloat), splitter(CGFloat), row(Int, chevron: Bool) }
    private var tracker = DragGestureTracker(threshold: 4)
    private var gesture = Gesture.none
    private var pressPoint = CGPoint.zero
    /// Bars drawn somewhere other than their stored dates: during a drag, while
    /// waiting for confirmation, or sliding back. Values are fractional days.
    private var overrides: [Int: (start: TimedAnimation<CGFloat>, end: TimedAnimation<CGFloat>)] = [:]
    private(set) var pending: (task: Int, schedule: OPSchedule)?
    /// What the drag in progress, or the one waiting for confirmation, does to other tasks.
    private(set) var shifts: [Int: OPShift] = [:]
    private var hoverPoint: CGPoint?
    private var hoverRow: Int?
    private var hoverOnBar = false

    var isInteracting: Bool {
        if case .bar = gesture, tracker.isDragging { return true }
        return false
    }

    init(font: TextRenderer, bold: TextRenderer) {
        self.font = font
        self.bold = bold
        headerLabels = OPLabelPool(font: font, bold: bold)
        barLabels = OPLabelPool(font: font, bold: bold)
        leftLabels = OPLabelPool(font: font, bold: bold)
        cornerLabels = OPLabelPool(font: font, bold: bold)
        tipLabels = OPLabelPool(font: font, bold: bold)
        let defaults = UserDefaults.standard
        let savedLeft = defaults.double(forKey: "op.gantt.left")
        leftW = savedLeft >= 180 ? CGFloat(savedLeft) : 380
        let savedZoom = defaults.string(forKey: "op.gantt.zoom").flatMap(Zoom.init(rawValue:))
        let savedPx = defaults.double(forKey: "op.gantt.px")
        zoomMode = savedPx > 0 && savedZoom == nil ? nil : (savedZoom ?? .week)
        px = TimedAnimation(savedPx > 0 ? min(Self.maxPx, max(Self.minPx, CGFloat(savedPx))) : (savedZoom ?? .week).pxPerDay)
        super.init()
        for region in [corner, timeHeader, leftBody, timeBody] {
            region.isHitTestVisible = false
            addChild(region)
        }
        corner.addChild(cornerRects.layer)
        corner.addChild(cornerLabels.layer)
        timeHeader.addChild(headerRects.layer)
        timeHeader.addChild(headerLabels.layer)
        timeBody.addChild(gridRects.layer)
        timeBody.addChild(rowRects.layer)
        timeBody.addChild(arrowRects.layer)
        timeBody.addChild(barRects.layer)
        timeBody.addChild(barLabels.layer)
        leftBody.addChild(leftRects.layer)
        leftBody.addChild(leftLabels.layer)
        leftBody.addChild(disclosureLayer)
        splitter.isHitTestVisible = false
        addChild(splitter)
        tip.isHitTestVisible = false
        tip.clipsToBounds = false
        tip.zIndex = 30
        tip.addChild(tipRects.layer)
        tip.addChild(tipLabels.layer)
        addChild(tip)
        addChild(toolbar)
    }

    // MARK: Geometry

    private var timelineX: CGFloat { leftW + 1 }
    private var timelineW: CGFloat { max(1, bounds.width - timelineX) }
    private var bodyTop: CGFloat { toolbarH + headerH }
    private var bodyH: CGFloat { max(0, bounds.height - bodyTop) }
    private var maxScrollY: CGFloat { max(0, CGFloat(rows.count) * rowH + 24 - bodyH) }

    /// Timeline-local x of the start of `day` (fractional days allowed).
    private func x(_ day: CGFloat) -> CGFloat { (day - origin.value) * px.value }
    private func day(atX x: CGFloat) -> CGFloat { origin.value + x / px.value }

    var pixelsPerDay: CGFloat { px.value }

    /// Centre of a task's bar in chart coordinates, if it is on screen.
    func barCenter(_ task: Int) -> CGPoint? {
        guard let r = rowOf[task] else { return nil }
        let top = CGFloat(r) * rowH - scrollY
        guard top >= 0, top + rowH <= bodyH else { return nil }
        let g = geometry(rows[r], top: top)
        guard g.kind != .none else { return nil }
        let v: (x: CGFloat, w: CGFloat) = g.kind == .range ? visual(g) : ((g.x0 + g.x1) / 2 - 7, 14)
        return CGPoint(x: timelineX + v.x + v.w / 2, y: bodyTop + g.y + barH / 2)
    }

    var visibleDays: ClosedRange<Int> {
        let first = Int(floor(origin.value))
        return first...max(first, Int(ceil(origin.value + timelineW / px.value)))
    }

    // MARK: Data

    func update(tasks: [OPTask], dependencies deps: [OPDependency], revision: Int, selected sel: Int?, status: String) {
        let selectionChanged = sel != selected
        selected = sel
        if status != statusText {
            statusText = status
            statusLabel?.string = status
        }
        if revision != dataRevision {
            dataRevision = revision
            allTasks = tasks
            dependencies = deps.filter(\.isScheduling)
            relatedAll = deps
            rebuildRows()
            if let task = settling {
                settling = nil
                if let row = rowOf[task] { restore(task, to: rows[row].schedule) } else { overrides[task] = nil }
            }
        }
        _ = selectionChanged
        markDirty()
    }

    private var relatedAll: [OPDependency] = []

    private func rebuildRows() {
        let ids = Set(allTasks.map(\.id))
        var children: [Int: [OPTask]] = [:]
        var roots: [OPTask] = []
        for task in allTasks {
            if let parent = task.parentID, ids.contains(parent), parent != task.id {
                children[parent, default: []].append(task)
            } else {
                roots.append(task)
            }
        }
        func order(_ list: [OPTask]) -> [OPTask] {
            list.sorted { a, b in
                let sa = OPSchedule(a).range?.lowerBound ?? Int.max, sb = OPSchedule(b).range?.lowerBound ?? Int.max
                return sa != sb ? sa < sb : a.id < b.id
            }
        }
        var result: [Row] = []
        var visited = Set<Int>()
        func walk(_ task: OPTask, _ depth: Int) {
            guard visited.insert(task.id).inserted else { return }
            let kids = children[task.id] ?? []
            result.append(Row(task: task, schedule: OPSchedule(task), depth: depth, hasChildren: !kids.isEmpty))
            if !collapsed.contains(task.id) { order(kids).forEach { walk($0, depth + 1) } }
        }
        order(roots).forEach { walk($0, 0) }
        rows = result
        rowOf = Dictionary(uniqueKeysWithValues: rows.enumerated().map { ($1.task.id, $0) })
        scrollY = min(scrollY, maxScrollY)
        if !rowsPositioned, !rows.isEmpty, bounds.height > 0 {
            rowsPositioned = true
            // Open on current work: the first task running today (or next to start).
            let target = rows.firstIndex { $0.schedule.range?.contains(today) == true }
                ?? rows.firstIndex { ($0.schedule.range?.lowerBound ?? .min) >= today }
            if let target, CGFloat(target) * rowH > bodyH - rowH * 2 {
                scrollY = min(maxScrollY, CGFloat(target) * rowH - rowH)
            }
        }
    }

    // MARK: View controls

    private func clampPx(_ value: CGFloat) -> CGFloat { min(Self.maxPx, max(Self.minPx, value)) }

    /// Zooms keeping the date under `anchorX` (timeline-local) in place.
    func zoom(to value: CGFloat, anchorX: CGFloat? = nil, duration: Float = 0.18, mode: Zoom? = nil) {
        let target = clampPx(value)
        let ax = anchorX ?? timelineW / 2
        anchor = (day(atX: ax), ax)
        origin.set(origin.value)
        px.animate(to: target, duration: duration, easing: .easeOut)
        zoomMode = mode
        persistZoom(target)
        toolbarKey = ""
        markDirty()
    }

    private func persistZoom(_ value: CGFloat) {
        Preferences.set(zoomMode?.rawValue ?? L("custom"), forKey: "op.gantt.zoom")
        Preferences.set(Double(value), forKey: "op.gantt.px")
    }

    func scrollToToday() {
        anchor = nil
        origin.animate(to: CGFloat(today) + 0.5 - timelineW / 2 / px.target, duration: 0.28, easing: .easeInOut)
        markDirty()
    }

    func page(_ direction: CGFloat) {
        anchor = nil
        origin.animate(to: origin.target + direction * timelineW / px.target * 0.6, duration: 0.26, easing: .easeInOut)
        markDirty()
    }

    func fit() {
        let ranges = rows.compactMap { $0.schedule.range }
        let lo = ranges.map(\.lowerBound).min() ?? today - 14
        let hi = (ranges.map(\.upperBound).max() ?? today + 14) + 1
        let target = clampPx((timelineW - 48) / CGFloat(max(1, hi - lo)))
        anchor = nil
        px.animate(to: target, duration: 0.26, easing: .easeInOut)
        origin.animate(to: CGFloat(lo) - 24 / target, duration: 0.26, easing: .easeInOut)
        zoomMode = nil
        persistZoom(target)
        toolbarKey = ""
        markDirty()
    }

    /// Escape: a bar drag snaps back; returns whether something was cancelled.
    @discardableResult
    func cancelInteraction() -> Bool {
        guard case .bar(let edit) = gesture, tracker.isDragging else { return false }
        tracker.cancel()
        gesture = .none
        restore(edit.task, to: edit.original)
        return true
    }

    private func updateShifts(_ edit: Edit) {
        let list = edit.current == edit.original ? [] : OPScheduleShift.effects(
            of: edit.task, start: edit.current.start, due: edit.current.due,
            tasks: allTasks, dependencies: dependencies, calendar: calendar)
        shifts = Dictionary(uniqueKeysWithValues: list.map { ($0.task, $0) })
    }

    private func restore(_ task: Int, to schedule: OPSchedule) {
        shifts = [:]
        guard let range = schedule.range, var o = overrides[task] else { overrides[task] = nil; markDirty(); return }
        o.start.animate(to: CGFloat(range.lowerBound), duration: 0.22, easing: .easeOut)
        o.end.animate(to: CGFloat(range.upperBound + 1), duration: 0.22, easing: .easeOut)
        overrides[task] = o
        markDirty()
    }

    /// Saving failed, or the editor that asked for more was closed.
    func revertPending() {
        guard let waiting = pending else { return }
        pending = nil
        shifts = [:]
        if let row = rowOf[waiting.task] { restore(waiting.task, to: rows[row].schedule) } else { overrides[waiting.task] = nil }
    }

    /// The server accepted the dates. It may have moved them (to a working day, say), so the bar
    /// glides to what the next `update` brings.
    func acceptPending() {
        guard let waiting = pending else { return }
        pending = nil
        shifts = [:]
        settling = waiting.task
    }
    private var settling: Int?

    private func markDirty() {
        dirty = true
        setNeedsLayout()
    }

    // MARK: Layout

    override func layoutSubviews() {
        let w = bounds.width, h = bounds.height
        leftW = min(max(180, leftW), max(180, w * 0.6))
        toolbar.frame = CGRect(x: 0, y: 0, width: w, height: toolbarH)
        corner.frame = CGRect(x: 0, y: toolbarH, width: leftW, height: headerH)
        timeHeader.frame = CGRect(x: timelineX, y: toolbarH, width: timelineW, height: headerH)
        leftBody.frame = CGRect(x: 0, y: bodyTop, width: leftW, height: bodyH)
        timeBody.frame = CGRect(x: timelineX, y: bodyTop, width: timelineW, height: bodyH)
        for region in [corner, timeHeader, leftBody, timeBody] {
            for layer in region.children { layer.frame = region.bounds }
        }
        tip.frame = bounds
        for layer in tip.children { layer.frame = tip.bounds }
        if !positioned, w > 0 {
            positioned = true
            origin.set(CGFloat(today) - (timelineW * 0.25) / px.value)
        }
        buildToolbar()
        refresh()
        super.layoutSubviews()
    }

    private func buildToolbar() {
        let key = "\(Int(bounds.width))|\(zoomMode?.rawValue ?? "custom")|\(OPVisualStyle.isDark(theme))"
        guard key != toolbarKey else { return }
        toolbarKey = key
        toolbar.removeAllChildren()
        let p = ChillPalette.of(theme)
        var x: CGFloat = 0
        func button(_ title: String, _ width: CGFloat, _ label: String, _ action: @escaping (OPGanttChart) -> Void) {
            let control = PrimaryButton(font, title: title, style: .secondary) { [weak self] in if let self { action(self) } }
            control.accessibilityLabel = label
            control.frame = CGRect(x: x, y: 6, width: width, height: 28)
            toolbar.addChild(control)
            x += width + 4
        }
        func chip(_ title: String, _ width: CGFloat, active: Bool, _ action: @escaping (OPGanttChart) -> Void) {
            let control = OPChip(font, title: title, active: active) { [weak self] in if let self { action(self) } }
            control.frame = CGRect(x: x, y: 7, width: width, height: 26)
            toolbar.addChild(control)
            x += width + 4
        }
        button("←", 32, L("Earlier")) { $0.page(-1) }
        button(L("Today"), 72, L("Today")) { $0.scrollToToday() }
        button("→", 32, L("Later")) { $0.page(1) }
        x += 10
        button("−", 32, L("Zoom out")) { $0.zoom(to: $0.px.target / 1.4) }
        button("+", 32, L("Zoom in")) { $0.zoom(to: $0.px.target * 1.4) }
        x += 10
        for mode in Zoom.allCases {
            chip(Localization.text(mode.rawValue), mode == .quarter ? 70 : 56, active: zoomMode == mode) { $0.zoom(to: mode.pxPerDay, duration: 0.24, mode: mode) }
        }
        x += 6
        chip(L("Fit"), 44, active: false) { $0.fit() }
        let label = TextWidget(textRenderer: font)
        label.isHitTestVisible = false
        label.fontSize = 12
        label.color = p.textSecondary
        label.clipsToBounds = true
        label.string = statusText
        label.frame = CGRect(x: x + 12, y: 11, width: max(0, bounds.width - x - 12), height: 20)
        toolbar.addChild(label)
        statusLabel = label
        toolbar.layout()
    }

    // MARK: Drawing

    private struct BarGeometry {
        var x0: CGFloat
        var x1: CGFloat
        var y: CGFloat
        var kind: Kind
        enum Kind { case range, milestone, startOnly, dueOnly, none }
    }

    /// Where a row's bar is drawn (timeline-local), honouring drags and overrides.
    private func geometry(_ row: Row, top: CGFloat) -> BarGeometry {
        let y = top + (rowH - barH) / 2
        let s = row.schedule
        if let o = overrides[row.task.id] {
            return BarGeometry(x0: x(o.start.value), x1: x(o.end.value), y: y,
                               kind: row.task.isMilestone ? .milestone : .range)
        }
        switch (s.start, s.due) {
        case let (a?, b?):
            if row.task.isMilestone { return BarGeometry(x0: x(CGFloat(b)), x1: x(CGFloat(b + 1)), y: y, kind: .milestone) }
            return BarGeometry(x0: x(CGFloat(min(a, b))), x1: x(CGFloat(max(a, b) + 1)), y: y, kind: .range)
        case let (a?, nil):
            return BarGeometry(x0: x(CGFloat(a)), x1: x(CGFloat(a + 1)), y: y, kind: row.task.isMilestone ? .milestone : .startOnly)
        case let (nil, b?):
            return BarGeometry(x0: x(CGFloat(b)), x1: x(CGFloat(b + 1)), y: y, kind: row.task.isMilestone ? .milestone : .dueOnly)
        default:
            return BarGeometry(x0: 0, x1: 0, y: y, kind: .none)
        }
    }

    /// Short tasks stay visible: at least 20 px, centred on their real dates.
    private func visual(_ g: BarGeometry) -> (x: CGFloat, w: CGFloat) {
        let w = g.x1 - g.x0
        if w >= 20 { return (g.x0, w) }
        return (((g.x0 + g.x1) / 2 - 10), 20)
    }

    private func refresh() {
        guard dirty, bounds.width > 0, bounds.height > 0 else { return }
        dirty = false
        let p = ChillPalette.of(theme)
        let dark = OPVisualStyle.isDark(theme)
        let tw = timelineW
        let range = visibleDays
        let pxv = px.value
        for pool in [headerRects, gridRects, rowRects, arrowRects, barRects, leftRects, cornerRects] { pool.begin() }
        usedDisclosures = 0
        for pool in [headerLabels, barLabels, leftLabels, cornerLabels] { pool.begin() }

        splitter.frame = CGRect(x: leftW, y: toolbarH, width: 1, height: bounds.height - toolbarH)
        splitter.color = p.border

        // Corner: column titles of the frozen task list.
        cornerRects.add(CGRect(x: 0, y: 0, width: leftW, height: headerH), p.islandAlt)
        cornerRects.add(CGRect(x: 0, y: headerH - 1, width: leftW, height: 1), p.border)
        let cols = columns()
        cornerLabels.add("ID", x: 12, y: headerH - 26, width: 40, color: p.textSecondary, size: 11, strong: true)
        cornerLabels.add(L("TASK"), x: cols.title, y: headerH - 26, width: cols.titleW, color: p.textSecondary, size: 11, strong: true)
        if cols.dates {
            cornerLabels.add(L("START"), x: cols.start, y: headerH - 26, width: 76, color: p.textSecondary, size: 11, strong: true)
            cornerLabels.add(L("DUE"), x: cols.due, y: headerH - 26, width: 76, color: p.textSecondary, size: 11, strong: true)
        }

        // Header background and units.
        headerRects.add(CGRect(x: 0, y: 0, width: tw, height: headerH), p.islandAlt)
        headerRects.add(CGRect(x: 0, y: 22, width: tw, height: 1), SIMD4(p.border.x, p.border.y, p.border.z, 0.7))
        headerRects.add(CGRect(x: 0, y: headerH - 1, width: tw, height: 1), p.border)
        let weekend = dark ? SIMD4<Float>(0.95, 0.35, 0.4, 0.07) : SIMD4<Float>(0.86, 0.15, 0.2, 0.045)
        let gridLine = SIMD4<Float>(p.border.x, p.border.y, p.border.z, dark ? 0.55 : 0.75)
        let monthLine = dark ? SIMD4<Float>(1, 1, 1, 0.16) : SIMD4<Float>(0, 0, 0, 0.16)

        // Weekends (only once days are wide enough to tell apart).
        if pxv >= 3.5 {
            var d = range.lowerBound - OPDay.weekday(range.lowerBound) + 5
            while d <= range.upperBound {
                let sx = x(CGFloat(d))
                gridRects.add(CGRect(x: sx, y: 0, width: 2 * pxv, height: bodyH), weekend)
                if pxv >= 14 { headerRects.add(CGRect(x: sx, y: 23, width: 2 * pxv, height: headerH - 24), weekend) }
                d += 7
            }
        }

        // Lower unit ticks and labels.
        let lower: Calendar.Component = pxv >= 14 ? .day : pxv >= 3.2 ? .weekOfYear : pxv >= 0.9 ? .month : .quarter
        var tick = firstTick(lower, from: range.lowerBound)
        while tick <= range.upperBound {
            let next = nextTick(lower, tick)
            let sx = x(CGFloat(tick)), ex = x(CGFloat(next)), uw = ex - sx
            if uw >= 6 { gridRects.add(CGRect(x: sx, y: 0, width: 1, height: bodyH), gridLine) }
            headerRects.add(CGRect(x: sx, y: 23, width: 1, height: headerH - 24), gridLine)
            let c = OPDay.civil(tick)
            switch lower {
            case .day:
                let isToday = tick == today
                let weekendDay = OPDay.isWeekend(tick)
                if isToday { headerRects.add(CGRect(x: sx + 2, y: 25, width: uw - 3, height: headerH - 28), p.accent, radius: 5) }
                let ink = isToday ? p.onAccent : weekendDay ? p.danger : p.text
                if pxv >= 30 {
                    headerLabels.add(String(c.day), x: sx, y: 25, width: uw, color: ink, size: 12, strong: true, align: .center)
                    headerLabels.add(Localization.text(OPDay.weekdayNames[OPDay.weekday(tick)]), x: sx, y: 38, width: uw,
                                     color: isToday ? p.onAccent : weekendDay ? p.danger : p.textSecondary, size: 10, align: .center)
                } else {
                    headerLabels.add(String(c.day), x: sx, y: 31, width: uw, color: ink, size: 11, strong: isToday, align: .center)
                }
            case .weekOfYear:
                let text = uw >= 64 ? L("W\(OPDay.isoWeek(tick)) · \(c.day)") : String(c.day)
                headerLabels.add(text, x: sx + 4, y: 31, width: uw - 6, color: p.textSecondary, size: 11)
            case .month:
                let name = Localization.text(OPDay.monthNames[c.month - 1])
                headerLabels.add(uw >= 80 ? name : String(name.prefix(3)), x: sx + 4, y: 31, width: uw - 6, color: p.textSecondary, size: 11)
            default:
                headerLabels.add(L("Q\((c.month - 1) / 3 + 1)"), x: sx + 4, y: 31, width: uw - 6, color: p.textSecondary, size: 11)
            }
            tick = next
        }

        // Upper unit: sticky labels.
        let upper: Calendar.Component = lower == .day ? (pxv >= 30 ? .month : .weekOfYear)
            : lower == .weekOfYear ? .month : lower == .month ? .quarter : .year
        tick = firstTick(upper, from: range.lowerBound)
        while tick <= range.upperBound {
            let next = nextTick(upper, tick)
            let sx = x(CGFloat(tick)), ex = x(CGFloat(next))
            let c = OPDay.civil(tick)
            let text: String
            switch upper {
            case .month: text = "\(Localization.text(OPDay.monthNames[c.month - 1])) \(c.year)"
            case .weekOfYear: text = L("W\(OPDay.isoWeek(tick)) · \(OPDay.display(tick))")
            case .quarter: text = L("Q\((c.month - 1) / 3 + 1) \(c.year)")
            default: text = String(c.year)
            }
            headerRects.add(CGRect(x: sx, y: 0, width: 1, height: 23), gridLine)
            let lx = max(sx, 0) + 8
            headerLabels.add(text, x: lx, y: 3, width: ex - lx - 6, color: p.text, size: 12, strong: true)
            tick = next
        }

        // Month boundaries: stronger lines through header and body.
        var month = OPDay.monthStart(range.lowerBound)
        while month <= range.upperBound {
            if month >= range.lowerBound {
                let sx = x(CGFloat(month))
                gridRects.add(CGRect(x: sx, y: 0, width: 1, height: bodyH), monthLine)
                headerRects.add(CGRect(x: sx, y: 0, width: 1, height: headerH), monthLine)
            }
            month = OPDay.addMonths(month, 1)
        }

        // Rows.
        let first = max(0, Int(floor(scrollY / rowH)))
        let last = min(rows.count - 1, Int(ceil((scrollY + bodyH) / rowH)))
        let related = relatedIDs()
        let hoverTask = hoverRow.flatMap { rows.indices.contains($0) ? rows[$0].task.id : nil }
        leftRects.add(CGRect(x: 0, y: 0, width: leftW, height: bodyH), p.island)
        if first <= last {
            for r in first...last {
                let row = rows[r]
                let top = CGFloat(r) * rowH - scrollY
                let isSelected = row.task.id == selected
                let isHover = r == hoverRow
                if isSelected || isHover || related.contains(row.task.id) {
                    let tint = isSelected ? p.selectionInactive
                        : isHover ? p.hover : SIMD4(p.accent.x, p.accent.y, p.accent.z, 0.06)
                    rowRects.add(CGRect(x: 0, y: top, width: tw, height: rowH), tint)
                    leftRects.add(CGRect(x: 0, y: top, width: leftW, height: rowH), tint)
                }
                rowRects.add(CGRect(x: 0, y: top + rowH - 1, width: tw, height: 1), SIMD4(p.border.x, p.border.y, p.border.z, 0.45))
                leftRects.add(CGRect(x: 0, y: top + rowH - 1, width: leftW, height: 1), SIMD4(p.border.x, p.border.y, p.border.z, 0.6))
                drawLeft(row, top: top, cols: cols, palette: p)
                drawBar(row, top: top, palette: p, hovered: isHover && hoverOnBar, related: related.contains(row.task.id) || row.task.id == hoverTask)
            }
        }
        if rows.isEmpty {
            barLabels.add(statusText.isEmpty ? L("No tasks in this range.") : statusText, x: 16, y: 16, width: tw - 32,
                          color: p.textMuted, size: 13)
        }
        drawArrows(first: first, last: last, palette: p, hoverTask: hoverTask)

        // Today line over the bars.
        let todayX = x(CGFloat(today) + 0.5)
        if todayX >= -2 && todayX <= tw + 2 {
            barRects.add(CGRect(x: todayX - 1, y: 0, width: 2, height: bodyH), SIMD4(p.accent.x, p.accent.y, p.accent.z, 0.85))
            if lower != .day {
                // Day columns highlight today's cell; coarser scales get a label instead.
                headerRects.add(CGRect(x: todayX - 1, y: headerH - 8, width: 2, height: 8), p.accent)
                headerRects.add(CGRect(x: todayX - 24, y: 26, width: 48, height: 18), p.accent, radius: 9)
                headerLabels.add(L("Today"), x: todayX - 24, y: 26, width: 48, color: p.onAccent, size: 10, strong: true, align: .center)
            }
        }

        for pool in [headerRects, gridRects, rowRects, arrowRects, barRects, leftRects, cornerRects] { pool.end() }
        for pool in [headerLabels, barLabels, leftLabels, cornerLabels] { pool.end() }
        while disclosures.count > usedDisclosures { disclosures.removeLast().removeFromParent() }
        drawTooltip(palette: p)

        if range != lastRange {
            lastRange = range
            onVisibleRange(range)
        }
    }

    private func columns() -> (title: CGFloat, titleW: CGFloat, start: CGFloat, due: CGFloat, dates: Bool) {
        let dates = leftW >= 330
        let dateW: CGFloat = dates ? 172 : 0
        let title: CGFloat = 70
        return (title, max(40, leftW - title - dateW - 12), leftW - dateW - 4, leftW - 90, dates)
    }

    private func drawLeft(_ row: Row, top: CGFloat, cols: (title: CGFloat, titleW: CGFloat, start: CGFloat, due: CGFloat, dates: Bool),
                          palette p: ChillPalette) {
        let y = top + (rowH - 20) / 2 + 1
        let style = OPVisualStyle.statusBadge(for: row.task.links["status"]?.name ?? "", theme: theme)
        leftRects.add(CGRect(x: 6, y: top + 9, width: 3, height: rowH - 18), style.dot, radius: 1.5)
        leftLabels.add("#\(row.task.id)", x: 14, y: y, width: 54, color: p.textSecondary, size: 11)
        let indent = CGFloat(row.depth) * 14
        var tx = cols.title + indent
        if row.hasChildren {
            if usedDisclosures == disclosures.count {
                let icon = AssetIcon(.chevronRight, size: 14)
                disclosureLayer.addChild(icon)
                disclosures.append(icon)
            }
            let icon = disclosures[usedDisclosures]
            usedDisclosures += 1
            icon.setSymbol(collapsed.contains(row.task.id) ? .chevronRight : .chevronDown)
            icon.color = p.textSecondary
            icon.frame = CGRect(x: tx, y: (top + (rowH - 14) / 2).rounded(), width: 14, height: 14)
            icon.layout()
        }
        tx += row.hasChildren || row.depth > 0 ? 14 : 0
        leftLabels.add(row.task.subject, x: tx, y: y, width: cols.titleW - (tx - cols.title), color: p.text, size: 12,
                       strong: row.hasChildren)
        guard cols.dates else { return }
        let overdue = row.task.isOverdue() && !opIsClosed(row.task)
        leftLabels.add(row.schedule.start.map(OPDay.display) ?? "—", x: cols.start, y: y, width: 80,
                       color: row.schedule.start == nil ? p.textMuted : p.textSecondary, size: 11)
        leftLabels.add(row.schedule.due.map(OPDay.display) ?? "—", x: cols.due, y: y, width: 80,
                       color: overdue ? p.danger : row.schedule.due == nil ? p.textMuted : p.textSecondary, size: 11, strong: overdue)
    }

    private func drawBar(_ row: Row, top: CGFloat, palette p: ChillPalette, hovered: Bool, related: Bool) {
        let g = geometry(row, top: top)
        let tw = timelineW
        let style = OPVisualStyle.statusBadge(for: row.task.links["status"]?.name ?? "", theme: theme)
        let overdue = row.task.isOverdue() && !opIsClosed(row.task)
        let edge = overdue ? p.danger : hovered || related ? p.accent : SIMD4(style.dot.x, style.dot.y, style.dot.z, 0.6)
        let isPending = pending?.task == row.task.id
        let dragging: Bool = {
            if case .bar(let e) = gesture, e.task == row.task.id, tracker.isDragging { return true }
            return false
        }()

        // Where the bar was before a drag: a faint outline.
        if dragging || isPending, let range = row.schedule.range {
            let gx = x(CGFloat(range.lowerBound)), gw = max(20, x(CGFloat(range.upperBound + 1)) - gx)
            barRects.add(CGRect(x: gx, y: g.y, width: gw, height: barH), SIMD4(style.dot.x, style.dot.y, style.dot.z, 0.18), radius: 6)
        }

        defer { if let shift = shifts[row.task.id] { drawShift(shift, y: g.y, isParent: row.hasChildren, palette: p) } }

        switch g.kind {
        case .none:
            barLabels.add(L("Unscheduled"), x: max(8, 8), y: top + (rowH - 20) / 2 + 1, width: 120, color: p.textMuted, size: 11)
            return
        case .milestone:
            let cx = (g.x0 + g.x1) / 2, cy = top + rowH / 2
            guard cx > -20, cx < tw + 20 else { return }
            if hovered || related { barRects.add(CGRect(x: cx - 9, y: cy - 9, width: 18, height: 18), p.accent, radius: 2, rotation: .pi / 4) }
            barRects.add(CGRect(x: cx - 7, y: cy - 7, width: 14, height: 14), overdue ? p.danger : style.dot, radius: 2, rotation: .pi / 4)
            let date = row.schedule.due ?? row.schedule.start
            barLabels.add(row.task.subject + (date.map { "  ·  " + OPDay.display($0) } ?? ""), x: cx + 14, y: top + (rowH - 20) / 2 + 1,
                          width: 320, color: p.text, size: 11)
        case .startOnly, .dueOnly:
            let startOnly = g.kind == .startOnly
            let ax = startOnly ? g.x0 : g.x1
            guard ax > -200, ax < tw + 200 else { return }
            // A flag at the known date, fading toward the unknown side.
            barRects.add(CGRect(x: ax - (startOnly ? 0 : 4), y: g.y, width: 4, height: barH), overdue ? p.danger : style.dot, radius: 2)
            for i in 0..<4 {
                let w: CGFloat = 10
                let off = CGFloat(i) * (w + 3) + 6
                let sx = startOnly ? ax + off : ax - off - w
                barRects.add(CGRect(x: sx, y: g.y + barH / 2 - 1.5, width: w, height: 3),
                             SIMD4(style.dot.x, style.dot.y, style.dot.z, 0.55 - Float(i) * 0.12), radius: 1.5)
            }
            let date = OPDay.display(startOnly ? (row.schedule.start ?? 0) : (row.schedule.due ?? 0))
            let note = startOnly ? L("Starts \(date) · no due date") : L("Due \(date) · no start date")
            let lx = startOnly ? ax + 64 : ax + 8
            barLabels.add(row.task.subject + "  ·  " + note, x: lx, y: top + (rowH - 20) / 2 + 1, width: 360,
                          color: overdue ? p.danger : p.textSecondary, size: 11)
        case .range:
            let v = visual(g)
            guard v.x + v.w > -400, v.x < tw + 20 else { return }
            let progress = CGFloat(max(0, min(100, row.task.percentageDone ?? 0))) / 100
            if row.hasChildren {
                // Summary bar for a parent: slimmer, with end caps.
                let y = g.y + 5
                barRects.add(CGRect(x: v.x, y: y, width: v.w, height: 8), SIMD4(style.dot.x, style.dot.y, style.dot.z, 0.35), radius: 2)
                if progress > 0 { barRects.add(CGRect(x: v.x, y: y, width: v.w * progress, height: 8), style.dot, radius: 2) }
                barRects.add(CGRect(x: v.x, y: y, width: 3, height: 14), style.dot, radius: 1)
                barRects.add(CGRect(x: v.x + v.w - 3, y: y, width: 3, height: 14), style.dot, radius: 1)
            } else {
                barRects.add(CGRect(x: v.x - 1, y: g.y - 1, width: v.w + 2, height: barH + 2), edge, radius: 6)
                // Opaque base first so grid lines do not show through translucent dark fills.
                barRects.add(CGRect(x: v.x, y: g.y, width: v.w, height: barH), p.island, radius: 5)
                barRects.add(CGRect(x: v.x, y: g.y, width: v.w, height: barH), style.fill, radius: 5)
                if progress > 0 {
                    barRects.add(CGRect(x: v.x, y: g.y, width: max(4, v.w * progress), height: barH),
                                 SIMD4(style.dot.x, style.dot.y, style.dot.z, 0.32), radius: 5)
                }
                if isPending {
                    barRects.add(CGRect(x: v.x, y: g.y + barH - 3, width: v.w, height: 3), p.accent, radius: 1.5)
                }
            }
            let title = row.task.subject + (isPending ? "  ·  " + L("Saving…") : "")
            let needed = barLabels.measure(title, size: 11, strong: true)
            // A bar that starts left of the view keeps its title readable at the view's edge.
            let inner = max(v.x, 0)
            let room = v.x + v.w - inner
            if !row.hasChildren && needed <= room - 14 {
                barLabels.add(title, x: inner + 7, y: g.y + 1, width: room - 12, color: style.text, size: 11, strong: true)
            } else {
                // Past the place the bar moves to during a drag, which has its own text.
                let shifted = row.hasChildren ? nil : shifts[row.task.id].map { x(CGFloat($0.due + 1)) }
                barLabels.add(title, x: max(v.x + v.w, shifted ?? 0) + 8, y: g.y + 1, width: 360, color: isPending ? p.accent : p.text, size: 11)
            }
            if overdue && !row.hasChildren {
                barRects.add(CGRect(x: v.x + v.w - 7, y: g.y + 3, width: 5, height: 5), p.danger, radius: 2.5)
            }
        }
    }

    /// Where another task ends up after the drag: solid when it moves by itself, an outline
    /// in the warning colour when it stays and gets overlapped.
    private func drawShift(_ shift: OPShift, y: CGFloat, isParent: Bool, palette p: ChillPalette) {
        let x0 = x(CGFloat(shift.start)), width = max(20, x(CGFloat(shift.due + 1)) - x0)
        let moves = shift.effect == .moves
        let ink = moves ? p.accent : p.warning
        if isParent {
            // Under the summary bar, which keeps showing the stored dates.
            barRects.add(CGRect(x: x0, y: y + barH - 4, width: width, height: 3), ink, radius: 1.5)
            return
        }
        let frame = CGRect(x: x0, y: y, width: width, height: barH)
        barRects.add(frame.insetBy(dx: -1, dy: -1), ink, radius: 6)
        barRects.add(frame.insetBy(dx: 0.5, dy: 0.5), p.island, radius: 5)
        barRects.add(frame.insetBy(dx: 0.5, dy: 0.5), SIMD4(ink.x, ink.y, ink.z, 0.28), radius: 5)
        let text = moves ? Self.days(shift.days) : "overlaps"
        if barLabels.measure(text, size: 11, strong: true) <= width - 8 {
            barLabels.add(text, x: x0, y: y + 1, width: width, color: p.text, size: 11, strong: true, align: .center)
        }
    }

    /// `+3 days`
    static func days(_ count: Int) -> String {
        L("\(count > 0 ? "+" : "−")\(abs(count)) day\(abs(count) == 1 ? "" : "s")")
    }

    private func relatedIDs() -> Set<Int> {
        guard let r = hoverRow, rows.indices.contains(r) else { return [] }
        let id = rows[r].task.id
        var set = Set<Int>()
        for d in relatedAll where d.from == id || d.to == id { set.insert(d.from == id ? d.to : d.from) }
        if let parent = rows[r].task.parentID { set.insert(parent) }
        for row in rows where row.task.parentID == id { set.insert(row.task.id) }
        return set
    }

    private func drawArrows(first: Int, last: Int, palette p: ChillPalette, hoverTask: Int?) {
        guard !dependencies.isEmpty else { return }
        let base = SIMD4<Float>(p.textSecondary.x, p.textSecondary.y, p.textSecondary.z, 0.55)
        for dep in dependencies {
            guard let rp = rowOf[dep.predecessor], let rs = rowOf[dep.successor] else { continue }
            if max(rp, rs) < first - 1 || min(rp, rs) > last + 1 { continue }
            let gp = geometry(rows[rp], top: CGFloat(rp) * rowH - scrollY)
            let gs = geometry(rows[rs], top: CGFloat(rs) * rowH - scrollY)
            guard gp.kind != .none, gs.kind != .none else { continue }
            let vp: (x: CGFloat, w: CGFloat) = gp.kind == .range ? visual(gp) : ((gp.x0 + gp.x1) / 2 - 7, 14)
            let vs: (x: CGFloat, w: CGFloat) = gs.kind == .range ? visual(gs) : ((gs.x0 + gs.x1) / 2 - 7, 14)
            let x1 = vp.x + vp.w, x2 = vs.x
            let y1 = CGFloat(rp) * rowH - scrollY + rowH / 2, y2 = CGFloat(rs) * rowH - scrollY + rowH / 2
            let hot = hoverTask == dep.from || hoverTask == dep.to
            let color = hot ? p.accent : base
            let t: CGFloat = hot ? 2 : 1.5
            func h(_ a: CGFloat, _ b: CGFloat, _ y: CGFloat) {
                arrowRects.add(CGRect(x: min(a, b), y: y - t / 2, width: abs(b - a) + t / 2, height: t), color)
            }
            func v(_ x: CGFloat, _ a: CGFloat, _ b: CGFloat) {
                arrowRects.add(CGRect(x: x - t / 2, y: min(a, b), width: t, height: abs(b - a)), color)
            }
            if x2 - x1 >= 16 {
                let xm = x1 + 8
                h(x1, xm, y1); v(xm, y1, y2); h(xm, x2, y2)
            } else {
                let ya = y2 + (rs > rp ? -rowH / 2 : rowH / 2)
                h(x1, x1 + 8, y1); v(x1 + 8, y1, ya); h(x1 + 8, x2 - 10, ya); v(x2 - 10, ya, y2); h(x2 - 10, x2, y2)
            }
            arrowRects.add(CGRect(x: x2 - 6, y: y2 - 2.5 - t / 2, width: 7, height: t), color, rotation: .pi / 4)
            arrowRects.add(CGRect(x: x2 - 6, y: y2 + 2.5 - t / 2, width: 7, height: t), color, rotation: -.pi / 4)
        }
    }

    private func drawTooltip(palette p: ChillPalette) {
        tipRects.begin()
        tipLabels.begin()
        defer { tipRects.end(); tipLabels.end() }
        var lines: [(String, SIMD4<Float>, Bool)] = []
        var anchorRect = CGRect.zero
        if case .bar(let edit) = gesture, tracker.isDragging, let r = rowOf[edit.task], let range = edit.current.range {
            // Live dates while dragging.
            let g = geometry(rows[r], top: CGFloat(r) * rowH - scrollY)
            anchorRect = CGRect(x: timelineX + visual(g).x, y: bodyTop + g.y, width: visual(g).w, height: barH)
            let days = range.upperBound - range.lowerBound + 1
            let shift = (edit.current.range?.lowerBound ?? 0) - (edit.original.range?.lowerBound ?? 0)
            let endShift = (edit.current.range?.upperBound ?? 0) - (edit.original.range?.upperBound ?? 0)
            let delta = edit.kind == .end ? endShift : shift
            lines.append((rows[r].task.isMilestone ? OPDay.display(range.upperBound)
                          : "\(OPDay.display(range.lowerBound))  →  \(OPDay.display(range.upperBound))", p.text, true))
            var detail = rows[r].task.isMilestone ? L("Milestone") : L("\(days) day\(days == 1 ? "" : "s")")
            if delta != 0 { detail += L("  ·  \(delta > 0 ? "+" : "−")\(abs(delta)) day\(abs(delta) == 1 ? "" : "s")") }
            lines.append((detail, p.textSecondary, false))
            let moved = shifts.values.filter { $0.effect == .moves }.sorted { $0.start < $1.start }
            let blocked = shifts.values.filter { $0.effect == .overlaps }
            if !moved.isEmpty {
                lines.append((L("Also moves \(moved.count) task\(moved.count == 1 ? "" : "s")"), p.accent, true))
                for shift in moved.prefix(4) {
                    let title = rowOf[shift.task].map { rows[$0].task.subject } ?? ""
                    lines.append(("#\(shift.task)  \(Self.days(shift.days))  ·  \(title.prefix(34))", p.text, false))
                }
                if moved.count > 4 { lines.append((L("and \(moved.count - 4) more"), p.textSecondary, false)) }
            }
            if !blocked.isEmpty {
                let ids = blocked.map(\.task).sorted().prefix(4).map { "#\($0)" }.joined(separator: ", ")
                lines.append((L("Overlaps \(ids): scheduled by hand"), p.warning, true))
            }
            lines.append((L("Release to review · Esc to cancel"), p.textMuted, false))
        } else if hoverOnBar, let r = hoverRow, rows.indices.contains(r), case .none = gesture {
            let row = rows[r]
            let g = geometry(row, top: CGFloat(r) * rowH - scrollY)
            let v: (x: CGFloat, w: CGFloat) = g.kind == .range ? visual(g) : ((g.x0 + g.x1) / 2 - 8, 16)
            anchorRect = CGRect(x: timelineX + v.x, y: bodyTop + g.y, width: v.w, height: barH)
            let task = row.task
            lines.append(("#\(task.id)  ·  \(task.links["type"]?.name ?? "Task")  ·  \(task.project.name)", p.textSecondary, false))
            lines.append((task.subject, p.text, true))
            lines.append((task.links["status"]?.name ?? L("No status"), OPVisualStyle.statusBadge(for: task.links["status"]?.name ?? "", theme: theme).text, true))
            let s = row.schedule
            switch (s.start, s.due) {
            case let (a?, b?) where !task.isMilestone:
                let days = abs(b - a) + 1
                lines.append((L("\(OPDay.display(min(a, b)))  →  \(OPDay.display(max(a, b)))  ·  \(days) day\(days == 1 ? "" : "s")"), p.text, false))
            case let (a?, nil):
                lines.append((task.isMilestone ? L("Milestone  ·  \(OPDay.display(a))") : L("Starts \(OPDay.display(a))  ·  no due date"), p.text, false))
            case let (_, b?):
                lines.append((task.isMilestone ? L("Milestone  ·  \(OPDay.display(b))") : L("Due \(OPDay.display(b))  ·  no start date"), p.text, false))
            default: break
            }
            var meta: [String] = []
            if let pct = task.percentageDone { meta.append(L("\(pct)% done")) }
            meta.append(task.links["assignee"]?.name ?? L("Unassigned"))
            if let sp = task.storyPoints { meta.append("\(sp) SP") }
            lines.append((meta.joined(separator: "  ·  "), p.textSecondary, false))
            if task.isOverdue() && !opIsClosed(task), let due = s.due {
                let late = today - due
                lines.append((L("Overdue by \(late) day\(late == 1 ? "" : "s")"), p.danger, true))
            }
            let links = relatedAll.filter { $0.from == task.id || $0.to == task.id }.prefix(3).map { d -> String in
                let other = d.from == task.id ? d.to : d.from
                let verb: String
                switch (d.kind, d.from == task.id) {
                case ("follows", true), ("precedes", false): verb = L("Follows")
                case ("follows", false), ("precedes", true): verb = L("Precedes")
                case ("blocks", true), ("blocked", false): verb = L("Blocks")
                case ("blocks", false), ("blocked", true): verb = L("Blocked by")
                default: verb = L("Related to")
                }
                return "\(verb) #\(other)"
            }
            if !links.isEmpty { lines.append((links.joined(separator: "  ·  "), p.textSecondary, false)) }
        }
        guard !lines.isEmpty else { return }
        let width = min(360, max(200, lines.map { tipLabels.measure($0.0, size: 12, strong: $0.2) }.max() ?? 200) + 26)
        let height = CGFloat(lines.count) * 19 + 16
        var tx = min(max(8, anchorRect.minX), bounds.width - width - 8)
        if anchorRect.minX > bounds.width - 40 { tx = bounds.width - width - 8 }
        var ty = anchorRect.maxY + 8
        // Successors are below: keep them in sight.
        let above = anchorRect.minY - height - 8
        if !shifts.isEmpty, above >= bodyTop { ty = above }
        if ty + height > bounds.height - 6 { ty = anchorRect.minY - height - 8 }
        tx = tx.rounded(); ty = max(bodyTop, ty).rounded()
        let dark = OPVisualStyle.isDark(theme)
        for i in stride(from: 3, through: 1, by: -1) {
            let s = CGFloat(i) * 2
            tipRects.add(CGRect(x: tx - s, y: ty - s + 3, width: width + 2 * s, height: height + 2 * s),
                         SIMD4(0, 0, 0, dark ? 0.12 : 0.05), radius: 8 + Float(s))
        }
        tipRects.add(CGRect(x: tx, y: ty, width: width, height: height), p.border, radius: 8)
        tipRects.add(CGRect(x: tx + 1, y: ty + 1, width: width - 2, height: height - 2), p.overlay, radius: 7)
        for (i, line) in lines.enumerated() {
            tipLabels.add(line.0, x: tx + 13, y: ty + 8 + CGFloat(i) * 19, width: width - 26, color: line.1, size: 12, strong: line.2)
        }
    }

    // MARK: Ticks

    private func firstTick(_ unit: Calendar.Component, from day: Int) -> Int {
        switch unit {
        case .day: return day
        case .weekOfYear: return day - OPDay.weekday(day)
        case .month: return OPDay.monthStart(day)
        case .quarter:
            let c = OPDay.civil(day)
            return OPDay.from(year: c.year, month: (c.month - 1) / 3 * 3 + 1, day: 1)
        default:
            return OPDay.from(year: OPDay.civil(day).year, month: 1, day: 1)
        }
    }

    private func nextTick(_ unit: Calendar.Component, _ day: Int) -> Int {
        switch unit {
        case .day: return day + 1
        case .weekOfYear: return day + 7
        case .month: return OPDay.addMonths(day, 1)
        case .quarter: return OPDay.addMonths(day, 3)
        default: return OPDay.addMonths(day, 12)
        }
    }

    // MARK: Animation

    override func updateAnimation(dt: Float) {
        today = OPDay.today
        var changed = false
        if px.tick(dt: dt) {
            changed = true
            if let anchor { origin.set(anchor.day - anchor.x / px.value) }
        } else if anchor != nil, !px.isAnimating {
            anchor = nil
        }
        if origin.tick(dt: dt) { changed = true }
        for id in Array(overrides.keys) {
            guard var o = overrides[id] else { continue }
            let a = o.start.tick(dt: dt), b = o.end.tick(dt: dt)
            if a || b {
                overrides[id] = o
                changed = true
            } else if pending?.task != id, !isDragging(id), !o.start.isAnimating, !o.end.isAnimating,
                      let row = rowOf[id], let range = rows[row].schedule.range,
                      o.start.value == CGFloat(range.lowerBound), o.end.value == CGFloat(range.upperBound + 1) {
                overrides[id] = nil // back home: drop the override
            }
        }
        if changed { markDirty() }
        super.updateAnimation(dt: dt)
    }

    private func isDragging(_ id: Int) -> Bool {
        if case .bar(let e) = gesture, e.task == id { return true }
        return false
    }

    // MARK: Pointer

    override func cursor(at point: CGPoint) -> UICursor? {
        if point.y >= toolbarH, abs(point.x - leftW) <= 4 { return .resizeHorizontal }
        guard point.y >= bodyTop, point.x > timelineX else { return .arrow }
        if case .bar(let e) = hitBar(at: point) { return e.kind == .move ? .grab : .resizeHorizontal }
        return .arrow
    }

    private enum Hit { case bar(Edit), row(Int), empty }

    private func hitBar(at point: CGPoint) -> Hit {
        let r = Int(floor((point.y - bodyTop + scrollY) / rowH))
        guard rows.indices.contains(r) else { return .empty }
        let row = rows[r]
        let g = geometry(row, top: CGFloat(r) * rowH - scrollY)
        let lx = point.x - timelineX
        guard g.kind != .none, pending == nil else { return .row(r) }
        let span: (x: CGFloat, w: CGFloat) = g.kind == .range ? visual(g)
            : g.kind == .milestone ? ((g.x0 + g.x1) / 2 - 9, 18)
            : g.kind == .startOnly ? (g.x0 - 2, 12) : (g.x1 - 10, 12)
        guard lx >= span.x - 3, lx <= span.x + span.w + 3 else { return .row(r) }
        var kind = EditKind.move
        if g.kind == .range, !row.hasChildren, span.w >= 18 {
            if lx <= span.x + 7 { kind = .start } else if lx >= span.x + span.w - 7 { kind = .end }
        }
        return .bar(Edit(task: row.task.id, kind: kind, original: row.schedule, current: row.schedule, pressDay: day(atX: lx)))
    }

    private func menuTask(at point: CGPoint) -> Int? {
        let r = Int(floor((point.y - bodyTop + scrollY) / rowH))
        return point.y >= bodyTop && rows.indices.contains(r) ? rows[r].task.id : nil
    }

    override func pointerDown(_ event: PointerEvent) -> Bool {
        guard event.button == .secondary else {
            clickCount = event.clickCount
            return super.pointerDown(event)
        }
        if let id = menuTask(at: event.position) {
            let origin = absoluteFrame.origin
            onContextMenu(id, CGPoint(x: origin.x + event.position.x, y: origin.y + event.position.y))
        }
        return true
    }

    override func touchBegan(at point: CGPoint) -> Bool {
        guard point.y >= toolbarH else { return false }
        tracker.begin(at: point)
        pressPoint = point
        hoverOnBar = false
        if abs(point.x - leftW) <= 4 {
            gesture = .splitter(leftW)
        } else if point.y >= bodyTop && point.x < leftW {
            let r = Int(floor((point.y - bodyTop + scrollY) / rowH))
            if rows.indices.contains(r) {
                let indent = 70 + CGFloat(rows[r].depth) * 14
                gesture = .row(r, chevron: rows[r].hasChildren && point.x >= indent - 4 && point.x <= indent + 14)
            } else {
                gesture = .pan(origin: origin.value, scroll: scrollY)
            }
        } else if point.y >= bodyTop, case .bar(let edit) = hitBar(at: point) {
            gesture = .bar(edit)
        } else if point.y >= bodyTop, case .row(let r) = hitBar(at: point) {
            gesture = .row(r, chevron: false)
        } else {
            gesture = .pan(origin: origin.value, scroll: scrollY)
        }
        markDirty()
        return true
    }

    override func touchMoved(at point: CGPoint) -> Bool {
        let started = tracker.move(to: point)
        guard tracker.isDragging else { return true }
        let dx = point.x - pressPoint.x, dy = point.y - pressPoint.y
        switch gesture {
        case .splitter(let start):
            leftW = min(max(180, start + dx), max(180, bounds.width * 0.6))
            toolbarKey = ""
            setNeedsLayout()
            markDirty()
        case .pan(let o, let s):
            anchor = nil
            origin.set(o - dx / px.value)
            scrollY = min(maxScrollY, max(0, s - dy))
            markDirty()
        case .row(let r, _):
            // Dragging the list scrolls it vertically.
            gesture = .pan(origin: origin.value + dx / px.value, scroll: scrollY + dy)
            _ = r
        case .bar(var edit):
            if started {
                hoverOnBar = false
                if overrides[edit.task] == nil, let range = edit.original.range {
                    overrides[edit.task] = (TimedAnimation(CGFloat(range.lowerBound)), TimedAnimation(CGFloat(range.upperBound + 1)))
                }
            }
            guard let range = edit.original.range else { return true }
            let shift = Int((day(atX: point.x - timelineX) - edit.pressDay).rounded())
            var a = range.lowerBound, b = range.upperBound
            switch edit.kind {
            case .move: a += shift; b += shift
            case .start: a = min(b, a + shift)
            case .end: b = max(a, b + shift)
            }
            let isMilestone = rowOf[edit.task].map { rows[$0].task.isMilestone } ?? false
            let s = edit.original, before = edit.current
            if isMilestone || s.start == nil || s.due == nil {
                edit.current = OPSchedule(start: s.start.map { _ in a }, due: s.due.map { _ in b })
            } else {
                edit.current = OPSchedule(start: a, due: b)
            }
            if edit.current != before { updateShifts(edit) }
            gesture = .bar(edit)
            if var o = overrides[edit.task] {
                // Snap to whole days with a short glide.
                o.start.animate(to: CGFloat(a), duration: 0.07)
                o.end.animate(to: CGFloat(b + 1), duration: 0.07)
                overrides[edit.task] = o
            }
            markDirty()
        default: break
        }
        return true
    }

    override func touchEnded(at point: CGPoint) -> Bool {
        let phase = tracker.end()
        defer { markDirty() }
        switch (gesture, phase) {
        case (.splitter, _):
            Preferences.set(Double(leftW), forKey: "op.gantt.left")
        case (.row(let r, let chevron), .pressed):
            guard rows.indices.contains(r) else { break }
            let id = rows[r].task.id
            if chevron {
                if collapsed.contains(id) { collapsed.remove(id) } else { collapsed.insert(id) }
                rebuildRows()
            } else {
                click(id)
            }
        case (.bar(let edit), .pressed):
            click(edit.task)
        case (.bar(let edit), .dragging):
            if edit.current != edit.original, let range = edit.current.range {
                pending = (edit.task, edit.current)
                if var o = overrides[edit.task] {
                    o.start.animate(to: CGFloat(range.lowerBound), duration: 0.1)
                    o.end.animate(to: CGFloat(range.upperBound + 1), duration: 0.1)
                    overrides[edit.task] = o
                }
                gesture = .none
                onReschedule(edit.task, edit.current.start, edit.current.due)
                return true
            }
            restore(edit.task, to: edit.original)
        default: break
        }
        gesture = .none
        return true
    }

    private func click(_ task: Int) {
        selected = task
        if clickCount == 2 { onOpen(task) } else if clickCount == 1 { onSelect(task) }
    }

    override func touchCancelled() {
        if case .bar(let edit) = gesture, tracker.isDragging { restore(edit.task, to: edit.original) }
        tracker.cancel()
        _ = tracker.end()
        gesture = .none
        markDirty()
    }

    override var wantsHover: Bool { true }
    override func hoverMoved(to point: CGPoint) {
        hoverPoint = point
        var row: Int?
        var onBar = false
        if point.y >= bodyTop {
            let r = Int(floor((point.y - bodyTop + scrollY) / rowH))
            if rows.indices.contains(r) {
                row = r
                if point.x > timelineX, case .bar = hitBar(at: point) { onBar = true }
            }
        }
        if row != hoverRow || onBar != hoverOnBar {
            hoverRow = row
            hoverOnBar = onBar
            markDirty()
        }
    }
    override func hoverEnded() {
        hoverPoint = nil
        if hoverRow != nil || hoverOnBar {
            hoverRow = nil
            hoverOnBar = false
            markDirty()
        }
    }

    override func scroll(by delta: CGPoint) -> Bool { scroll(by: delta, modifiers: []) }

    override func scroll(by delta: CGPoint, modifiers: KeyModifiers) -> Bool {
        if modifiers.contains(.primary) || modifiers.contains(.control) {
            let ax = (hoverPoint?.x ?? timelineX + timelineW / 2) - timelineX
            let factor = exp(-delta.y * 0.0035)
            zoom(to: px.target * min(1.6, max(0.6, factor)), anchorX: min(max(0, ax), timelineW), duration: 0.12)
            return true
        }
        anchor = nil
        var dx = delta.x, dy = delta.y
        if modifiers.contains(.shift), dx == 0 { dx = dy; dy = 0 }
        if dx != 0 { origin.set(origin.value + dx / px.value) }
        if dy != 0 { scrollY = min(maxScrollY, max(0, scrollY + dy)) }
        hoverOnBar = false
        markDirty()
        return true
    }
}
