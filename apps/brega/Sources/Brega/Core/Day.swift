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
        var c = DateComponents()
        c.year = year; c.month = month; c.day = day
        guard Day.gregorian.date(from: c).map({ Day.gregorian.dateComponents([.year, .month, .day], from: $0) })
            .map({ $0.year == year && $0.month == month && $0.day == day }) == true
        else { return nil }
        self.year = year; self.month = month; self.day = day
    }

    /// The local calendar day of `date`.
    init(_ date: Date, calendar: Calendar = Day.calendar) {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        year = c.year ?? 1970; month = c.month ?? 1; day = c.day ?? 1
    }

    /// Parse a stored slot. `nil` when it doesn't start with a valid date.
    init?(stored: String?) {
        guard let stored, stored.count >= 10 else { return nil }
        let head = stored.prefix(10)
        let rest = stored.dropFirst(10)
        guard rest.isEmpty || rest.first == "T" else { return nil }
        let parts = head.split(separator: "-")
        guard parts.count == 3, parts[0].count == 4, parts[1].count == 2, parts[2].count == 2,
              let y = Int(parts[0]), let m = Int(parts[1]), let d = Int(parts[2])
        else { return nil }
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

    private static let gregorian = Calendar(identifier: .gregorian)

    /// Stored days are Gregorian whatever the device's calendar, in the
    /// current local time zone (read each time, so zone changes apply).
    static var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = .current
        return c
    }
}
