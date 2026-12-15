import AlloyApp
import ChillItCore
import Foundation

enum OPWorkspaceView: String, CaseIterable {
    case table = "Table", kanban = "Kanban", gantt = "Gantt"
}

// MARK: - Calendar days

/// Days since 1970-01-01 in the proleptic Gregorian calendar. OpenProject dates are
/// plain `yyyy-MM-dd` without a time zone, so plain arithmetic is exact and fast.
enum OPDay {
    static func from(year: Int, month: Int, day: Int) -> Int {
        let y = month <= 2 ? year - 1 : year
        let era = (y >= 0 ? y : y - 399) / 400
        let yoe = y - era * 400
        let doy = (153 * (month + (month > 2 ? -3 : 9)) + 2) / 5 + day - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        return era * 146097 + doe - 719468
    }

    static func civil(_ day: Int) -> (year: Int, month: Int, day: Int) {
        let z = day + 719468
        let era = (z >= 0 ? z : z - 146096) / 146097
        let doe = z - era * 146097
        let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365
        let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
        let mp = (5 * doy + 2) / 153
        let d = doy - (153 * mp + 2) / 5 + 1
        let m = mp < 10 ? mp + 3 : mp - 9
        return (yoe + era * 400 + (m <= 2 ? 1 : 0), m, d)
    }

    static func parse(_ iso: String) -> Int? {
        let parts = iso.prefix(10).split(separator: "-")
        guard parts.count == 3, let y = Int(parts[0]), let m = Int(parts[1]), let d = Int(parts[2]),
              (1...12).contains(m), (1...31).contains(d) else { return nil }
        return from(year: y, month: m, day: d)
    }

    static func iso(_ day: Int) -> String {
        let c = civil(day)
        return String(format: "%04d-%02d-%02d", c.year, c.month, c.day)
    }

    /// The format the IDE shows everywhere: yyyy.MM.dd.
    static func display(_ day: Int) -> String {
        let c = civil(day)
        return String(format: "%04d.%02d.%02d", c.year, c.month, c.day)
    }

    /// 0 = Monday … 6 = Sunday.
    static func weekday(_ day: Int) -> Int { ((day + 3) % 7 + 7) % 7 }
    static func isWeekend(_ day: Int) -> Bool { weekday(day) >= 5 }

    static var today: Int {
        let c = Calendar.current.dateComponents([.year, .month, .day], from: Date())
        return from(year: c.year ?? 1970, month: c.month ?? 1, day: c.day ?? 1)
    }

    static func monthStart(_ day: Int) -> Int {
        let c = civil(day)
        return from(year: c.year, month: c.month, day: 1)
    }

    static func addMonths(_ day: Int, _ months: Int) -> Int {
        let c = civil(day)
        let total = c.year * 12 + (c.month - 1) + months
        return from(year: Int(floor(Double(total) / 12)), month: ((total % 12) + 12) % 12 + 1, day: 1)
    }

    /// ISO 8601 week number.
    static func isoWeek(_ day: Int) -> Int {
        let thursday = day - weekday(day) + 3
        let year = civil(thursday).year
        return (thursday - from(year: year, month: 1, day: 1)) / 7 + 1
    }

    static let monthNames = ["January", "February", "March", "April", "May", "June", "July",
                             "August", "September", "October", "November", "December"]
    static let weekdayNames = ["Mo", "Tu", "We", "Th", "Fr", "Sa", "Su"]
}

/// Start and due day of a task, as the timeline draws it.
struct OPSchedule: Equatable {
    var start: Int?
    var due: Int?
    init(start: Int?, due: Int?) {
        self.start = start
        self.due = due
    }
    init(_ task: OPTask) {
        start = OPDay.parse(task.scheduledStart)
        due = OPDay.parse(task.scheduledDue)
    }
    var range: ClosedRange<Int>? {
        guard let a = start ?? due, let b = due ?? start else { return nil }
        return min(a, b)...max(a, b)
    }
}

// MARK: - Loading

private enum OPPlanningEvent: Sendable {
    case lane(generation: Int, status: Int, page: Int, OPPage)
    case laneFailed(generation: Int, status: Int)
    case range(generation: Int, covered: ClosedRange<Int>, tasks: [OPTask], truncated: Bool)
    case unscheduled(generation: Int, OPPage)
    case dependencies(generation: Int, ids: Set<Int>, [OPDependency])
    case timelineFailed(generation: Int, String)
}

private final class OPPlanningInbox: @unchecked Sendable {
    private let lock = NSLock()
    private var events: [OPPlanningEvent] = []
    func put(_ event: OPPlanningEvent) { lock.withLock { events.append(event) } }
    func take() -> [OPPlanningEvent] { lock.withLock { defer { events.removeAll() }; return events } }
}

/// Loads what the board and the timeline show, separately from the table page:
/// the board pages each status lane, the timeline loads the visible date range
/// plus a margin. Results are cached per filter set; changing the filters cancels
/// requests still in flight and ignores their late answers.
final class OPPlanningStore {
    typealias Fetch = @Sendable (OPTaskQuery) async throws -> OPPage
    typealias Relations = @Sendable ([Int]) async throws -> [OPDependency]
    static let lanePageSize = 20
    static let rangePageSize = 200
    static let rangePageLimit = 5

    var fetch: Fetch?
    var relations: Relations?
    var wake: @Sendable () -> Void = {}
    private let inbox = OPPlanningInbox()

    struct Lane {
        var tasks: [OPTask] = []
        var total = 0
        var pages = 0
        var loading = false
        var failed = false
        var hasMore: Bool { tasks.count < total }
    }

    private(set) var lanes: [Int: Lane] = [:]
    private(set) var boardRevision = 0
    private var boardKey: OPTaskQuery?
    private var boardGeneration = 0
    private var boardJobs: [Task<Void, Never>] = []

    private(set) var timeline: [Int: OPTask] = [:]
    private(set) var unscheduled: [OPTask] = []
    private(set) var unscheduledTotal = 0
    private(set) var dependencies: [OPDependency] = []
    private(set) var covered: ClosedRange<Int>?
    private(set) var timelineLoading = false
    private(set) var truncated = false
    private(set) var timelineError: String?
    private(set) var timelineRevision = 0
    private var timelineKey: OPTaskQuery?
    private var timelineGeneration = 0
    private var timelineJobs: [Task<Void, Never>] = []
    private var pendingVisible: ClosedRange<Int>?
    private var relationIDs = Set<Int>()

    var isLoading: Bool { timelineLoading || lanes.values.contains { $0.loading } }

    /// Forget everything, e.g. after a save: the next show reloads.
    func invalidate() {
        cancelBoard()
        cancelTimeline()
        boardKey = nil
        timelineKey = nil
        lanes = [:]
        timeline = [:]
        unscheduled = []
        dependencies = []
        relationIDs = []
        covered = nil
        boardRevision += 1
        timelineRevision += 1
    }

    // MARK: Board

    func showBoard(_ query: OPTaskQuery, statuses: [OPChoice]) {
        let key = query.filterKey
        let wanted = query.statusID.map { [$0] } ?? statuses.map(\.id)
        if key == boardKey, wanted.allSatisfy({ lanes[$0] != nil }) { return }
        if key != boardKey {
            cancelBoard()
            lanes = [:]
            boardKey = key
            boardRevision += 1
        }
        let missing = wanted.filter { lanes[$0] == nil }
        for id in missing { lanes[id] = Lane(loading: true) }
        load(lanes: missing, page: 1)
    }

    func loadMore(status: Int) {
        guard let lane = lanes[status], lane.hasMore, !lane.loading, !lane.failed || lane.pages > 0 else { return }
        lanes[status]?.loading = true
        boardRevision += 1
        load(lanes: [status], page: lane.pages + 1)
    }

    func retryLane(_ status: Int) {
        guard lanes[status]?.failed == true else { return }
        lanes[status]?.failed = false
        lanes[status]?.loading = true
        boardRevision += 1
        load(lanes: [status], page: (lanes[status]?.pages ?? 0) + 1)
    }

    private func load(lanes ids: [Int], page: Int) {
        guard let fetch, let key = boardKey, !ids.isEmpty else { return }
        let generation = boardGeneration, inbox = inbox, wake = wake
        // At most four lane requests at a time, so a board with many statuses
        // does not flood the server.
        boardJobs.append(Task.detached {
            await withTaskGroup(of: Void.self) { group in
                var queue = ids[...]
                func next() {
                    guard let status = queue.popFirst() else { return }
                    group.addTask {
                        var query = key
                        query.statusID = status
                        query.page = page
                        query.pageSize = OPPlanningStore.lanePageSize
                        do {
                            let result = try await fetch(query)
                            guard !Task.isCancelled else { return }
                            inbox.put(.lane(generation: generation, status: status, page: page, result))
                        } catch {
                            guard !Task.isCancelled else { return }
                            inbox.put(.laneFailed(generation: generation, status: status))
                        }
                        wake()
                    }
                }
                for _ in 0..<4 { next() }
                while await group.next() != nil { next() }
            }
        })
    }

    private func cancelBoard() {
        boardJobs.forEach { $0.cancel() }
        boardJobs = []
        boardGeneration += 1
    }

    /// Moves a task between lanes locally after the server accepted the change.
    func replace(_ task: OPTask) {
        for (id, lane) in lanes {
            if let index = lane.tasks.firstIndex(where: { $0.id == task.id }) {
                lanes[id]?.tasks.remove(at: index)
                lanes[id]?.total = max(0, lane.total - 1)
            }
        }
        if let status = task.links["status"]?.id, lanes[status] != nil {
            lanes[status]?.tasks.insert(task, at: 0)
            lanes[status]?.total += 1
        }
        if timeline[task.id] != nil { timeline[task.id] = task }
        boardRevision += 1
        timelineRevision += 1
    }

    // MARK: Timeline

    /// Makes sure the tasks for `visible` days are loaded or loading.
    func showTimeline(_ query: OPTaskQuery, visible: ClosedRange<Int>) {
        let key = query.filterKey
        if key != timelineKey {
            cancelTimeline()
            timelineKey = key
            timeline = [:]
            unscheduled = []
            unscheduledTotal = 0
            dependencies = []
            relationIDs = []
            covered = nil
            truncated = false
            timelineError = nil
            timelineRevision += 1
            loadUnscheduled()
        }
        if let covered, covered.contains(visible.lowerBound), covered.contains(visible.upperBound) { return }
        guard !timelineLoading else { pendingVisible = visible; return }
        let margin = max(30, (visible.upperBound - visible.lowerBound) / 2)
        var from = visible.lowerBound - margin, to = visible.upperBound + margin
        // Fetch only the side(s) not loaded yet.
        var parts: [ClosedRange<Int>] = [from...to]
        if let covered, covered.overlaps(from...to) || covered.upperBound + 1 == from || to + 1 == covered.lowerBound {
            from = min(from, covered.lowerBound)
            to = max(to, covered.upperBound)
            parts = []
            if from < covered.lowerBound { parts.append(from...(covered.lowerBound - 1)) }
            if to > covered.upperBound { parts.append((covered.upperBound + 1)...to) }
        }
        guard let fetch, !parts.isEmpty else { return }
        timelineLoading = true
        timelineError = nil
        let generation = timelineGeneration, inbox = inbox, wake = wake
        let union = from...to
        timelineJobs.append(Task.detached {
            var found: [OPTask] = []
            var cut = false
            do {
                for part in parts {
                    var query = key
                    query.datesFrom = OPDay.iso(part.lowerBound)
                    query.datesTo = OPDay.iso(part.upperBound)
                    query.pageSize = OPPlanningStore.rangePageSize
                    query.sort = "id"
                    for page in 1...OPPlanningStore.rangePageLimit {
                        query.page = page
                        let result = try await fetch(query)
                        try Task.checkCancellation()
                        found += result.items
                        if found.count >= result.total || result.items.isEmpty { break }
                        if page == OPPlanningStore.rangePageLimit { cut = true }
                    }
                }
                inbox.put(.range(generation: generation, covered: union, tasks: found, truncated: cut))
            } catch is CancellationError {
                return
            } catch {
                inbox.put(.timelineFailed(generation: generation, (error as? OPError ?? .network).rawValue))
            }
            wake()
        })
    }

    private func loadUnscheduled() {
        guard let fetch, let key = timelineKey else { return }
        let generation = timelineGeneration, inbox = inbox, wake = wake
        timelineJobs.append(Task.detached {
            var query = key
            query.unscheduled = true
            query.pageSize = 50
            guard let page = try? await fetch(query), !Task.isCancelled else { return }
            inbox.put(.unscheduled(generation: generation, page))
            wake()
        })
    }

    private func loadDependencies(for ids: Set<Int>) {
        guard let relations, !ids.isEmpty else { return }
        relationIDs.formUnion(ids)
        let generation = timelineGeneration, inbox = inbox, wake = wake
        timelineJobs.append(Task.detached {
            guard let list = try? await relations(Array(ids)), !Task.isCancelled else { return }
            inbox.put(.dependencies(generation: generation, ids: ids, list))
            wake()
        })
    }

    private func cancelTimeline() {
        timelineJobs.forEach { $0.cancel() }
        timelineJobs = []
        timelineGeneration += 1
        timelineLoading = false
        pendingVisible = nil
    }

    // MARK: Results

    /// Applies finished requests on the UI thread. Returns which views changed.
    func drain() -> (board: Bool, timeline: Bool) {
        var board = false, timelineChanged = false
        for event in inbox.take() {
            switch event {
            case let .lane(generation, status, page, result):
                guard generation == boardGeneration, var lane = lanes[status] else { continue }
                let known = Set(lane.tasks.map(\.id))
                lane.tasks += result.items.filter { !known.contains($0.id) }
                lane.total = result.total
                lane.pages = page
                lane.loading = false
                lane.failed = false
                lanes[status] = lane
                board = true
            case let .laneFailed(generation, status):
                guard generation == boardGeneration else { continue }
                lanes[status]?.loading = false
                lanes[status]?.failed = true
                board = true
            case let .range(generation, range, tasks, cut):
                guard generation == timelineGeneration else { continue }
                timelineLoading = false
                covered = covered.map { min($0.lowerBound, range.lowerBound)...max($0.upperBound, range.upperBound) } ?? range
                truncated = truncated || cut
                var fresh = Set<Int>()
                for task in tasks {
                    if timeline[task.id] == nil { fresh.insert(task.id) }
                    timeline[task.id] = task
                }
                loadDependencies(for: fresh.subtracting(relationIDs))
                timelineChanged = true
                if let pending = pendingVisible, let key = timelineKey {
                    pendingVisible = nil
                    showTimeline(key, visible: pending)
                }
            case let .unscheduled(generation, page):
                guard generation == timelineGeneration else { continue }
                unscheduled = page.items
                unscheduledTotal = page.total
                timelineChanged = true
            case let .dependencies(generation, _, list):
                guard generation == timelineGeneration else { continue }
                let known = Set(dependencies.map(\.id))
                dependencies += list.filter { !known.contains($0.id) }
                timelineChanged = true
            case let .timelineFailed(generation, message):
                guard generation == timelineGeneration else { continue }
                timelineLoading = false
                timelineError = message
                pendingVisible = nil
                timelineChanged = true
            }
        }
        if board { boardRevision += 1 }
        if timelineChanged { timelineRevision += 1 }
        return (board, timelineChanged)
    }
}

#if DEBUG
extension OPPlanningStore {
    /// Screenshot mode: answers queries from the demo tasks the way the server would,
    /// with a short delay, so loading and paging run the same code path.
    static func sample(_ tasks: [OPTask], dependencies: [OPDependency]) -> (Fetch, Relations) {
        let fetch: Fetch = { query in
            try await Task.sleep(nanoseconds: 120_000_000)
            let text = query.text.lowercased()
            let rows = tasks.filter { task in
                if !query.projects.isEmpty && !query.projects.contains(task.project.id) { return false }
                if !text.isEmpty && !task.subject.lowercased().contains(text) && "#\(task.id)" != text && "\(task.id)" != text { return false }
                if let id = query.statusID, task.links["status"]?.id != id { return false }
                if let id = query.typeID, task.links["type"]?.id != id { return false }
                if let id = query.priorityID, task.links["priority"]?.id != id { return false }
                let schedule = OPSchedule(task)
                if query.unscheduled { return schedule.range == nil }
                if let from = query.datesFrom.flatMap(OPDay.parse), let to = query.datesTo.flatMap(OPDay.parse) {
                    guard let range = schedule.range, range.overlaps(from...to) else { return false }
                }
                return true
            }
            let start = (query.page - 1) * query.pageSize
            let slice = start < rows.count ? Array(rows[start..<min(rows.count, start + query.pageSize)]) : []
            return OPPage(items: slice, total: rows.count, size: query.pageSize)
        }
        let relations: Relations = { ids in
            let wanted = Set(ids)
            return dependencies.filter { wanted.contains($0.from) || wanted.contains($0.to) }
        }
        return (fetch, relations)
    }
}
#endif

// MARK: - Widget pools

/// Reuses rectangles across refreshes, so a timeline that redraws on every
/// scroll or zoom frame moves existing widgets instead of allocating new ones.
final class OPRectPool {
    let layer = Widget()
    private var items: [RectangleWidget] = []
    private var used = 0

    init() {
        layer.isHitTestVisible = false
        layer.clipsToBounds = false
    }

    func begin() { used = 0 }

    @discardableResult
    func add(_ frame: CGRect, _ color: SIMD4<Float>, radius: Float = 0, rotation: Float = 0) -> RectangleWidget {
        if used == items.count {
            let rect = RectangleWidget()
            rect.isHitTestVisible = false
            items.append(rect)
            layer.addChild(rect)
        }
        let rect = items[used]
        used += 1
        rect.frame = frame
        rect.color = color
        rect.cornerRadius = radius
        rect.rotation = rotation
        return rect
    }

    func end() {
        for i in used..<items.count where items[i].frame != .zero { items[i].frame = .zero }
    }
}

/// Reuses labels and skips re-measuring when the text and width did not change.
final class OPLabelPool {
    enum Align { case left, center, right }
    let layer = Widget()
    private let font: TextRenderer
    private let bold: TextRenderer
    private var items: [(label: TextWidget, key: String, width: CGFloat)] = []
    private var used = 0

    init(font: TextRenderer, bold: TextRenderer) {
        self.font = font
        self.bold = bold
        layer.isHitTestVisible = false
        layer.clipsToBounds = false
    }

    func begin() { used = 0 }

    /// Places `text` in a `width`-wide box at (x, y); returns the drawn width.
    @discardableResult
    func add(_ text: String, x: CGFloat, y: CGFloat, width: CGFloat, color: SIMD4<Float>, size: Float = 12,
             strong: Bool = false, align: Align = .left) -> CGFloat {
        guard width > 4, !text.isEmpty else { return 0 }
        if used == items.count {
            let label = TextWidget(textRenderer: font)
            label.isHitTestVisible = false
            label.clipsToBounds = true
            items.append((label, "", 0))
            layer.addChild(label)
        }
        let label = items[used].label
        let key = "\(strong ? 1 : 0)|\(size)|\(Int(width))|" + text
        if items[used].key != key {
            label.textRenderer = strong ? bold : font
            label.fontSize = size
            label.setString(text, truncatingTo: width)
            items[used].key = key
            items[used].width = min(width, ceil(label.width(of: label.string)))
        }
        let drawn = items[used].width
        used += 1
        label.color = color
        let inset: CGFloat = align == .left ? 0 : align == .center ? ((width - drawn) / 2).rounded() : width - drawn
        label.frame = CGRect(x: (x + inset).rounded(), y: y.rounded(), width: drawn + 2, height: CGFloat(size) + 8)
        return drawn
    }

    func measure(_ text: String, size: Float = 12, strong: Bool = false) -> CGFloat {
        let renderer = strong ? bold : font
        renderer.ensureGlyphs(for: text)
        let base = renderer.pointSize
        return renderer.measure(text).width * (base > 0 ? CGFloat(size) / base : 1)
    }

    func end() {
        for i in used..<items.count where items[i].label.frame != .zero { items[i].label.frame = .zero }
    }
}
