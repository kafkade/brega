import Foundation

/// A calendar day with no time or time zone, as the core stores a task's
/// planned day and due date (`YYYY-MM-DD`). Read leniently: a stored value
/// with a time (`YYYY-MM-DDTHH:MM`, or an older RFC 3339 timestamp) keeps
/// only its date part.
struct Day: Hashable, Comparable, Sendable, CustomStringConvertible {
    let year: Int
    let month: Int
    let day: Int

    init?(year: Int, month: Int, day: Int) {
        guard Day.isValid(year: year, month: month, day: day) else { return nil }
        self.year = year; self.month = month; self.day = day
    }

    /// Whether the Gregorian date exists (by arithmetic: lists parse
    /// thousands of days, and a `Calendar` round-trip is slow).
    static func isValid(year: Int, month: Int, day: Int) -> Bool {
        guard (1...9999).contains(year), (1...12).contains(month), day >= 1 else { return false }
        let leap = year % 4 == 0 && (year % 100 != 0 || year % 400 == 0)
        let lengths = [31, leap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]
        return day <= lengths[month - 1]
    }

    /// Days from 1970-01-01 to this Gregorian date (negative before).
    static func daysFromEpoch(year: Int, month: Int, day: Int) -> Int {
        // Howard Hinnant's days_from_civil.
        let y = month <= 2 ? year - 1 : year
        let era = (y >= 0 ? y : y - 399) / 400
        let yoe = y - era * 400
        let mp = (month + 9) % 12
        let doy = (153 * mp + 2) / 5 + day - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        return era * 146_097 + doe - 719_468
    }

    /// The local calendar day of `date`.
    init(_ date: Date, calendar: Calendar = Day.calendar) {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        year = c.year ?? 1970; month = c.month ?? 1; day = c.day ?? 1
    }

    /// Parse a stored slot. `nil` when it doesn't start with a valid date.
    init?(stored: String?) {
        guard var stored else { return nil }
        // Byte by byte: lists parse thousands of these.
        let parsed: (Int, Int, Int)? = stored.withUTF8 { b in
            guard b.count >= 10, b.count == 10 || b[10] == 84, b[4] == 45, b[7] == 45 else { return nil }
            func number(_ from: Int, _ to: Int) -> Int? {
                var v = 0
                for i in from..<to {
                    guard b[i] >= 48, b[i] <= 57 else { return nil }
                    v = v * 10 + Int(b[i] - 48)
                }
                return v
            }
            guard let y = number(0, 4), let m = number(5, 7), let d = number(8, 10) else { return nil }
            return (y, m, d)
        }
        guard let (y, m, d) = parsed else { return nil }
        self.init(year: y, month: m, day: d)
    }

    static func today(calendar: Calendar = Day.calendar) -> Day { Day(Date(), calendar: calendar) }

    /// `YYYY-MM-DD`, the stored form.
    var description: String { String(format: "%04d-%02d-%02d", year, month, day) }

    /// Start of this day in `calendar` (for date pickers).
    func date(calendar: Calendar = Day.calendar) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day)) ?? Date()
    }

    func adding(days: Int, calendar: Calendar = Day.calendar) -> Day {
        Day(calendar.date(byAdding: .day, value: days, to: date(calendar: calendar)) ?? Date(), calendar: calendar)
    }

    static func < (a: Day, b: Day) -> Bool {
        (a.year, a.month, a.day) < (b.year, b.month, b.day)
    }

    /// Stored days are Gregorian whatever the device's calendar, in the
    /// current local time zone (read each time, so zone changes apply).
    static var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = .current
        return c
    }
}
