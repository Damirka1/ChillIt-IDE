import Foundation

/// What moving one task does to the tasks that wait for it.
public struct OPShift: Sendable, Equatable {
    public enum Effect: Sendable, Equatable {
        /// OpenProject moves the task by itself.
        case moves
        /// The task is scheduled by hand: it stays, and then begins before its predecessor ends.
        case overlaps
    }
    public let task: Int
    /// Dates after the move; for an overlap, the earliest dates that would respect the order.
    public let start: Int
    public let due: Int
    /// Calendar days the task moves by (negative: earlier), or would have to.
    public let days: Int
    public let effect: Effect
}

public enum OPScheduleShift {
    private struct Span: Equatable { var start: Int; var due: Int }

    /// Follows the relations from a moved task through its successors and the parents around them,
    /// the way OpenProject reschedules: automatic tasks begin right after their last predecessor
    /// and keep their duration in working days, manual ones stay where they are.
    /// Only the given tasks take part, so a successor that is not loaded is not seen.
    public static func effects(of id: Int, start: Int?, due: Int?, tasks: [OPTask], dependencies: [OPDependency],
                               calendar: OPWorkCalendar) -> [OPShift] {
        guard let newStart = start ?? due, let newDue = due ?? start else { return [] }
        let byID = Dictionary(tasks.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var old: [Int: Span] = [:]
        for task in tasks {
            let a = OPDay.parse(task.scheduledStart), b = OPDay.parse(task.scheduledDue)
            if let s = a ?? b, let d = b ?? a { old[task.id] = Span(start: min(s, d), due: max(s, d)) }
        }
        var children: [Int: [Int]] = [:]
        for task in tasks { if let parent = task.parentID, byID[parent] != nil { children[parent, default: []].append(task.id) } }
        // Only these two kinds move tasks; "blocks" does not.
        var predecessors: [Int: [OPDependency]] = [:], successors: [Int: [Int]] = [:]
        for link in dependencies where ["follows", "precedes"].contains(link.kind) {
            guard byID[link.predecessor] != nil, byID[link.successor] != nil else { continue }
            predecessors[link.successor, default: []].append(link)
            successors[link.predecessor, default: []].append(link.successor)
        }
        // A parent's predecessors hold back its children too.
        func waits(_ id: Int) -> [OPDependency] {
            var result: [OPDependency] = [], at: Int? = id, seen = Set<Int>()
            while let current = at, seen.insert(current).inserted {
                result += predecessors[current] ?? []
                at = byID[current]?.parentID
            }
            return result
        }

        var reached: [Int] = [], known: Set = [id], queue = [id]
        while !queue.isEmpty {
            let current = queue.removeFirst()
            let next = (successors[current] ?? []) + (current == id ? [] : children[current] ?? [])
                + [byID[current]?.parentID].compactMap { $0 }.filter { byID[$0]?.schedulesManually == false }
            for other in next where known.insert(other).inserted {
                reached.append(other)
                queue.append(other)
            }
        }

        var now = old
        now[id] = Span(start: newStart, due: newDue)
        func calendarOf(_ task: OPTask) -> OPWorkCalendar {
            task.properties["ignoreNonWorkingDays"]?.boolValue == true ? .everyDay : calendar
        }
        func earliest(_ id: Int, _ spans: [Int: Span], _ days: OPWorkCalendar) -> Int? {
            waits(id).compactMap { link in
                spans[link.predecessor].map { before in
                    link.lag > 0 ? days.next(from: days.finish(from: before.due + 1, count: link.lag) + 1) : days.next(from: before.due + 1)
                }
            }.max()
        }
        // Each pass settles at least one more link of the chain.
        for _ in 0...reached.count {
            var settled = true
            for other in reached {
                guard let task = byID[other], !task.schedulesManually else { continue }
                var span = old[other]
                let family = (children[other] ?? []).compactMap { now[$0] }
                if let first = family.map(\.start).min(), let last = family.map(\.due).max() {
                    span = Span(start: first, due: last)
                } else if let before = old[other], let floor = earliest(other, now, calendarOf(task)) {
                    let days = calendarOf(task)
                    // A task that left a gap after its predecessor keeps its dates while they still fit.
                    let tight = earliest(other, old, days).map { before.start <= $0 } ?? false
                    let begin = tight ? floor : max(before.start, floor)
                    if begin != before.start {
                        span = Span(start: begin, due: task.isMilestone ? begin
                            : days.finish(from: begin, count: days.count(before.start...before.due)))
                    }
                }
                if let span, now[other] != span { now[other] = span; settled = false }
            }
            if settled { break }
        }

        return reached.compactMap { other -> OPShift? in
            guard let task = byID[other], let before = old[other], let after = now[other] else { return nil }
            if task.schedulesManually {
                let days = calendarOf(task)
                guard let floor = earliest(other, now, days), floor > before.start,
                      earliest(other, old, days).map({ $0 <= before.start }) ?? true else { return nil }
                return OPShift(task: other, start: floor, due: days.finish(from: floor, count: days.count(before.start...before.due)),
                               days: floor - before.start, effect: .overlaps)
            }
            guard before != after else { return nil }
            let moved = after.start != before.start ? after.start - before.start : after.due - before.due
            return OPShift(task: other, start: after.start, due: after.due, days: moved, effect: .moves)
        }
        .sorted { ($0.start, $0.task) < ($1.start, $1.task) }
    }
}
