import Foundation

/// Days since 1970-01-01 in the proleptic Gregorian calendar. OpenProject dates are
/// plain `yyyy-MM-dd` without a time zone, so plain arithmetic is exact and fast.
public enum OPDay {
    public static func from(year: Int, month: Int, day: Int) -> Int {
        let y = month <= 2 ? year - 1 : year
        let era = (y >= 0 ? y : y - 399) / 400
        let yoe = y - era * 400
        let doy = (153 * (month + (month > 2 ? -3 : 9)) + 2) / 5 + day - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        return era * 146097 + doe - 719468
    }

    public static func civil(_ day: Int) -> (year: Int, month: Int, day: Int) {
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

    public static func parse(_ iso: String) -> Int? {
        let parts = iso.prefix(10).split(separator: "-")
        guard parts.count == 3, let y = Int(parts[0]), let m = Int(parts[1]), let d = Int(parts[2]),
              (1...12).contains(m), (1...31).contains(d) else { return nil }
        return from(year: y, month: m, day: d)
    }

    public static func iso(_ day: Int) -> String {
        let c = civil(day)
        return String(format: "%04d-%02d-%02d", c.year, c.month, c.day)
    }

    /// The format the IDE shows everywhere: yyyy.MM.dd.
    public static func display(_ day: Int) -> String {
        let c = civil(day)
        return String(format: "%04d.%02d.%02d", c.year, c.month, c.day)
    }

    /// 0 = Monday … 6 = Sunday.
    public static func weekday(_ day: Int) -> Int { ((day + 3) % 7 + 7) % 7 }
    public static func isWeekend(_ day: Int) -> Bool { weekday(day) >= 5 }

    public static var today: Int {
        let c = Calendar.current.dateComponents([.year, .month, .day], from: Date())
        return from(year: c.year ?? 1970, month: c.month ?? 1, day: c.day ?? 1)
    }

    public static func monthStart(_ day: Int) -> Int {
        let c = civil(day)
        return from(year: c.year, month: c.month, day: 1)
    }

    public static func addMonths(_ day: Int, _ months: Int) -> Int {
        let c = civil(day)
        let total = c.year * 12 + (c.month - 1) + months
        return from(year: Int(floor(Double(total) / 12)), month: ((total % 12) + 12) % 12 + 1, day: 1)
    }

    /// ISO 8601 week number.
    public static func isoWeek(_ day: Int) -> Int {
        let thursday = day - weekday(day) + 3
        let year = civil(thursday).year
        return (thursday - from(year: year, month: 1, day: 1)) / 7 + 1
    }

    public static let monthNames = ["January", "February", "March", "April", "May", "June", "July",
                             "August", "September", "October", "November", "December"]
    public static let weekdayNames = ["Mo", "Tu", "We", "Th", "Fr", "Sa", "Su"]
}

/// Which days the server plans work on: its working weekdays without holidays.
public struct OPWorkCalendar: Sendable, Equatable {
    /// 0 = Monday … 6 = Sunday.
    public var weekdays: Set<Int>
    public var holidays: Set<Int>

    public init(weekdays: Set<Int> = [0, 1, 2, 3, 4], holidays: Set<Int> = []) {
        self.weekdays = weekdays.isEmpty ? Set(0...6) : weekdays
        self.holidays = holidays
    }

    /// Every day counts, for tasks that ignore non-working days.
    public static let everyDay = OPWorkCalendar(weekdays: Set(0...6))

    public func isWorking(_ day: Int) -> Bool { weekdays.contains(OPDay.weekday(day)) && !holidays.contains(day) }

    /// `day` itself, or the first working day after it.
    public func next(from day: Int) -> Int {
        (day..<day + 400).first(where: isWorking) ?? day
    }

    /// The last of `count` working days that begin on `start`.
    public func finish(from start: Int, count: Int) -> Int {
        var day = next(from: start)
        for _ in 1..<max(1, count) { day = next(from: day + 1) }
        return day
    }

    public func count(_ range: ClosedRange<Int>) -> Int { range.reduce(0) { $0 + (isWorking($1) ? 1 : 0) } }
}

extension OpenProjectClient {
    /// The server's working days; Monday to Friday when it does not tell.
    public func workCalendar(around today: Int) async -> OPWorkCalendar {
        async let week = try? api("days/week")
        let filters: JSONValue = [["date": ["operator": "<>d", "values": [.string(OPDay.iso(today - 60)), .string(OPDay.iso(today + 400))]]]]
        async let free = try? api("days/non_working", query: ["filters": String(decoding: filters.encoded(), as: UTF8.self), "pageSize": "500"])
        let days = (await week)?["_embedded"]?["elements"]?.arrayValue ?? []
        let working = Set(days.filter { $0["working"]?.boolValue == true }.compactMap { $0["day"]?.intValue.map { $0 - 1 } })
        let holidays = ((await free)?["_embedded"]?["elements"]?.arrayValue ?? []).compactMap { $0["date"]?.stringValue.flatMap(OPDay.parse) }
        return days.isEmpty ? OPWorkCalendar(holidays: Set(holidays)) : OPWorkCalendar(weekdays: working, holidays: Set(holidays))
    }
}
