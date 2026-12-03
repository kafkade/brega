import Foundation
import BregaSwift

// Converts the UniFFI-generated `Brega*` records/enums (from `BregaSwift`) into
// the app's UI-facing `Models` types, and app inputs back into `BregaNew*`
// records. Centralising the bridging keeps `BregaCoreClient` small and makes
// the date/enum handling testable in one place.

// MARK: - Date bridging

enum BregaDate {

    /// RFC 3339 parser tolerant of fractional seconds (the core emits both
    /// `...Z` and `...­.SSSZ`).
    private static let withFraction: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    private static let plain: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    /// Parse an RFC 3339 timestamp emitted by the core.
    ///
    /// The core's form (`YYYY-MM-DDTHH:MM:SS[.fraction](Z|±HH:MM)`) is read
    /// directly: `ISO8601DateFormatter` costs ~45 µs a call, too slow for
    /// lists of thousands of tasks (N-07). Anything else falls back to it.
    static func parse(_ string: String) -> Date? {
        fastParse(string) ?? withFraction.date(from: string) ?? plain.date(from: string)
    }

    /// RFC 3339 by hand; `nil` when `string` isn't in the expected form.
    static func fastParse(_ string: String) -> Date? {
        var string = string
        return string.withUTF8 { parse(bytes: $0) }
    }

    private static func parse(bytes: UnsafeBufferPointer<UInt8>) -> Date? {
        let n = bytes.count
        func digits(_ at: Int, _ count: Int) -> Int? {
            guard at + count <= n else { return nil }
            var value = 0
            for i in at..<(at + count) {
                let b = bytes[i]
                guard b >= 48, b <= 57 else { return nil }
                value = value * 10 + Int(b - 48)
            }
            return value
        }
        func byte(_ at: Int, _ expected: UInt8) -> Bool { at < n && bytes[at] == expected }
        let dash: UInt8 = 45, colon: UInt8 = 58, dot: UInt8 = 46, plus: UInt8 = 43
        guard let year = digits(0, 4), byte(4, dash), let month = digits(5, 2), byte(7, dash),
              let day = digits(8, 2), byte(10, 84) || byte(10, 116),
              let hour = digits(11, 2), byte(13, colon), let minute = digits(14, 2), byte(16, colon),
              let second = digits(17, 2),
              Day.isValid(year: year, month: month, day: day),
              hour < 24, minute < 60, second < 61
        else { return nil }
        var i = 19
        var fraction = 0.0
        if byte(i, dot) {
            i += 1
            var scale = 0.1
            let start = i
            while i < n, bytes[i] >= 48, bytes[i] <= 57 {
                fraction += Double(bytes[i] - 48) * scale
                scale /= 10
                i += 1
            }
            guard i > start else { return nil }
        }
        var offset = 0
        if byte(i, 90) || byte(i, 122) {
            i += 1
        } else if byte(i, plus) || byte(i, dash) {
            guard let oh = digits(i + 1, 2), byte(i + 3, colon), let om = digits(i + 4, 2),
                  oh < 24, om < 60
            else { return nil }
            offset = (oh * 3600 + om * 60) * (byte(i, dash) ? -1 : 1)
            i += 6
        } else {
            return nil
        }
        guard i == n else { return nil }
        let days = Day.daysFromEpoch(year: year, month: month, day: day)
        let seconds = days * 86_400 + hour * 3600 + minute * 60 + min(second, 59) - offset
        return Date(timeIntervalSince1970: Double(seconds) + fraction)
    }

    /// Parse an optional timestamp.
    static func parse(_ string: String?) -> Date? {
        guard let string else { return nil }
        return parse(string)
    }

    /// Format a `Date` as an RFC 3339 timestamp for the core.
    static func format(_ date: Date) -> String {
        plain.string(from: date)
    }

    /// Format an optional date.
    static func format(_ date: Date?) -> String? {
        guard let date else { return nil }
        return format(date)
    }
}

// MARK: - Enum bridging

extension BregaTaskStatus {
    var asModel: TaskStatus {
        switch self {
        case .inbox: return .inbox
        case .pending: return .pending
        case .started: return .started
        case .done: return .done
        case .cancelled: return .cancelled
        case .someday: return .someday
        }
    }
}

extension TaskStatus {
    var asBrega: BregaTaskStatus {
        switch self {
        case .inbox: return .inbox
        case .pending: return .pending
        case .started: return .started
        case .done: return .done
        case .cancelled: return .cancelled
        case .someday: return .someday
        }
    }
}

extension BregaPriority {
    var asModel: Priority {
        switch self {
        case .low: return .low
        case .medium: return .medium
        case .high: return .high
        }
    }
}

extension Priority {
    var asBrega: BregaPriority {
        switch self {
        case .low: return .low
        case .medium: return .medium
        case .high: return .high
        }
    }
}

extension BregaFocusState {
    var asModel: FocusState {
        switch self {
        case .working: return .working
        case .shortBreak: return .shortBreak
        case .longBreak: return .longBreak
        case .paused: return .paused
        case .aborted: return .aborted
        case .completed: return .completed
        }
    }
}

extension BregaHabitDirection {
    var asModel: HabitDirection {
        self == .build ? .build : .breakHabit
    }
}

// MARK: - Record bridging

extension BregaTask {
    var asModel: TaskItem {
        TaskItem(
            id: id,
            sid: sid,
            title: title,
            notes: notes,
            status: status.asModel,
            areaId: areaId,
            plannedDay: Day(stored: scheduledFor),
            deadline: Day(stored: deadline),
            estimateMinutes: estimateMinutes,
            priority: priority?.asModel,
            createdAt: BregaDate.parse(createdAt) ?? Date(),
            modifiedAt: BregaDate.parse(modifiedAt) ?? Date(),
            doneAt: BregaDate.parse(doneAt)
        )
    }
}

extension BregaArea {
    var asModel: AreaItem {
        AreaItem(
            id: id,
            name: name,
            color: color,
            weeklyBudgetMinutes: weeklyBudgetMinutes,
            createdAt: BregaDate.parse(createdAt) ?? Date(),
            isArchived: archivedAt != nil
        )
    }
}

extension BregaTimeBlock {
    var asModel: TimeBlockItem {
        TimeBlockItem(
            id: id,
            sid: sid,
            title: title,
            startedAt: BregaDate.parse(startTs) ?? Date(),
            endedAt: BregaDate.parse(endTs),
            taskId: taskId,
            notes: notes,
            billable: billable
        )
    }
}

extension BregaTimeTotals {
    var asModel: TimeTotals {
        TimeTotals(
            total: TimeInterval(totalSeconds),
            tasks: tasks.map {
                TimeTotals.TaskTime(taskId: $0.taskId, title: $0.title, areaId: $0.areaId, seconds: TimeInterval($0.seconds))
            },
            areas: areas.map {
                TimeTotals.AreaTime(areaId: $0.areaId, name: $0.name, seconds: TimeInterval($0.seconds))
            }
        )
    }
}

extension BregaWeeklyReview {
    var asModel: WeeklyReview {
        WeeklyReview(
            monday: Day(stored: monday) ?? .today(),
            rows: areas.map {
                WeeklyReview.Row(
                    areaId: $0.areaId,
                    name: $0.name,
                    isArchived: $0.archived,
                    budgetMinutes: $0.budgetMinutes,
                    tracked: TimeInterval($0.trackedSeconds),
                    plannedMinutes: $0.plannedMinutes,
                    plannedTasks: $0.plannedTasks,
                    unestimated: $0.unestimated,
                    overdue: $0.overdue,
                    slipped: $0.slipped,
                    nothingPlanned: $0.zeroPlanned,
                    highPriorityUnplanned: $0.highPriorityUnplanned
                )
            }
        )
    }
}

extension BregaFocusSession {
    var asModel: FocusSessionItem {
        FocusSessionItem(
            id: id,
            sid: sid,
            startedAt: BregaDate.parse(startedAt) ?? Date(),
            endedAt: BregaDate.parse(endedAt),
            taskId: taskId,
            plannedCycles: plannedCycles,
            completedCycles: completedCycles,
            state: state.asModel,
            workMinutes: config.workMinutes,
            shortBreakMinutes: config.shortBreakMinutes,
            longBreakMinutes: config.longBreakMinutes,
            cyclesBeforeLongBreak: config.cyclesBeforeLongBreak,
            phaseEndsAt: BregaDate.parse(phaseEndsAt),
            remainingWhenRead: TimeInterval(phaseRemainingMs) / 1000,
            phaseLength: TimeInterval(phaseLengthMs) / 1000,
            pausedPhase: pausedPhase?.asModel
        )
    }
}

extension BregaHabit {
    var asModel: HabitItem {
        HabitItem(
            id: id,
            sid: sid,
            title: title,
            identity: identity,
            direction: direction.asModel,
            level: level,
            xp: xp,
            streakCurrent: streakCurrent,
            streakBest: streakBest,
            levelName: levelName,
            areaId: areaId,
            createdAt: BregaDate.parse(createdAt) ?? Date(),
            archivedAt: BregaDate.parse(archivedAt),
            focusCredit: focusCredit
        )
    }
}

extension BregaHabitStatus {
    /// The habit as of `day`: streaks, XP, and level derived by the core.
    func asModel(day: Day) -> HabitItem {
        var item = habit.asModel
        item.trackable = trackable
        item.doneToday = doneToday
        item.streakCurrent = currentStreak
        item.streakBest = bestStreak
        item.xp = daysDone
        item.level = level
        item.levelName = levelName
        item.day = day
        return item
    }
}

extension BregaHabitEntry {
    var asModel: HabitEntryItem {
        HabitEntryItem(
            id: id,
            habitId: habitId,
            occurredAt: BregaDate.parse(occurredAt) ?? Date(),
            notes: notes,
            slip: slip
        )
    }
}

// MARK: - Default payloads

enum BregaDefaults {
    /// JSON payload for a daily habit cadence (matches the CLI default).
    static let dailyCadence = "\"daily\""
    /// JSON payload for a boolean habit minimum (matches the CLI default).
    static let booleanMinimum = "\"boolean\""
    /// Default amount for a habit log entry (matches the CLI default).
    static let booleanAmount = "true"

    /// Standard 25/5/15 Pomodoro configuration.
    static var focusConfig: BregaFocusConfig {
        BregaFocusConfig(
            workMinutes: 25,
            shortBreakMinutes: 5,
            longBreakMinutes: 15,
            cyclesBeforeLongBreak: 4
        )
    }
}

// MARK: - Patches

extension BregaTaskPatch {
    /// A patch that changes nothing; set the fields to change.
    static var empty: BregaTaskPatch {
        BregaTaskPatch(
            title: nil, notes: nil, clearNotes: false, status: nil,
            projectId: nil, clearProject: false, areaId: nil, clearArea: false,
            headingId: nil, clearHeading: false, startDate: nil, clearStartDate: false,
            deadline: nil, clearDeadline: false, scheduledFor: nil, clearScheduled: false,
            priority: nil, clearPriority: false, evening: nil, setUdas: "{}",
            removeUdaKeys: [], addTags: [], removeTags: [], addDeps: [], removeDeps: [],
            estimateMinutes: nil, clearEstimate: false
        )
    }
}

// MARK: - Durations

/// Durations typed by the user (`90m`, `2h`, `1h30m`), parsed by the core.
enum DurationText {
    /// Whole minutes, or the reason the text isn't a duration.
    static func parse(_ text: String) -> Result<UInt32, DurationError> {
        do {
            return .success(try parseDurationMinutes(text: text))
        } catch BregaError.InvalidInput(let message) {
            return .failure(DurationError(message: message))
        } catch {
            return .failure(DurationError(message: "Enter a duration like 90m, 2h, or 1h30m."))
        }
    }

    static func format(_ minutes: UInt32) -> String {
        formatDurationMinutes(minutes: minutes)
    }

    struct DurationError: Error, Equatable {
        let message: String
    }
}

/// Tracked time for display, in the same `1h30m` style as estimates.
enum TimeText {
    /// Whole minutes, rounded down (`0m` under a minute).
    static func total(_ seconds: TimeInterval) -> String {
        DurationText.format(UInt32(clamping: Int(max(seconds, 0) / 60)))
    }
}
