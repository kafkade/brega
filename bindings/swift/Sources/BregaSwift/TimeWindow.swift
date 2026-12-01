import BregaFFI
import Foundation

extension BregaTimeWindow {
    /// The local day containing `date`, in `calendar`'s time zone.
    ///
    /// Bounds are the first instants of this day and the next (from
    /// Foundation's time-zone database, not a literal 00:00), so DST days
    /// are 23 or 25 hours long and consecutive days abut. `now` is `date`.
    public static func day(containing date: Date = Date(), calendar: Calendar = .current) -> BregaTimeWindow? {
        guard let interval = calendar.dateInterval(of: .day, for: date) else { return nil }
        return make(interval, now: date)
    }

    /// The ISO week (Monday to Monday) containing `date`, in `calendar`'s
    /// time zone; same rules as ``day(containing:calendar:)``.
    public static func week(containing date: Date = Date(), calendar: Calendar = .current) -> BregaTimeWindow? {
        var iso = Calendar(identifier: .iso8601)
        iso.timeZone = calendar.timeZone
        guard let interval = iso.dateInterval(of: .weekOfYear, for: date) else { return nil }
        return make(interval, now: date)
    }

    private static func make(_ interval: DateInterval, now: Date) -> BregaTimeWindow {
        let instant = ISO8601DateFormatter()
        instant.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return BregaTimeWindow(
            start: instant.string(from: interval.start),
            end: instant.string(from: interval.end),
            now: instant.string(from: now)
        )
    }
}
