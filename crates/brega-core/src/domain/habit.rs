//! Habit domain model per architecture §2.2.

use time::{Date, OffsetDateTime};
use uuid::Uuid;

/// Direction of the habit.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum HabitDirection {
    /// Building a new positive habit.
    Build,
    /// Breaking a negative habit.
    Break,
}

impl HabitDirection {
    /// Canonical storage representation.
    #[must_use]
    pub const fn as_str(&self) -> &'static str {
        match self {
            Self::Build => "build",
            Self::Break => "break",
        }
    }

    /// Parse from the canonical storage representation.
    #[must_use]
    pub fn from_str_opt(s: &str) -> Option<Self> {
        match s {
            "build" => Some(Self::Build),
            "break" => Some(Self::Break),
            _ => None,
        }
    }
}

/// Cadence — how often the habit should be performed.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Cadence {
    /// Due every day.
    Daily,
    /// Due a target number of times per calendar week.
    WeeklyTarget {
        /// Number of successful periods required each week.
        times_per_week: u8,
    },
    /// Due on specific named weekdays.
    SpecificDays {
        /// Weekday names, stored as strings for a simple CLI-first path.
        days: Vec<String>,
    },
    /// Due every `n` calendar days.
    EveryNDays {
        /// Days between successive due dates.
        n: u8,
    },
}

/// Minimum threshold — the "start small" amount.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Minimum {
    /// Count-based minimum, such as pages or reps.
    Count(u32),
    /// Duration-based minimum in minutes.
    DurationMinutes(u32),
    /// Boolean completion with no numeric quantity.
    Boolean,
}

/// A habit.
#[derive(Clone, Debug)]
pub struct Habit {
    /// Globally unique identifier (`UUIDv7`).
    pub id: Uuid,
    /// Short workspace-local identifier for CLI ergonomics.
    pub sid: u32,
    /// Habit title.
    pub title: String,
    /// Optional identity statement, such as "I am someone who exercises daily".
    pub identity: Option<String>,
    /// Cue or implementation intention.
    pub cue: Option<String>,
    /// Craving or motivation framing.
    pub craving: Option<String>,
    /// Response or action definition.
    pub response: Option<String>,
    /// Reward after completion.
    pub reward: Option<String>,
    /// Whether the habit is a build or break habit.
    pub direction: HabitDirection,
    /// JSON-serialized cadence payload.
    pub cadence: String,
    /// JSON-serialized minimum payload.
    pub minimum: String,
    /// Parent habit for habit stacking, when present.
    pub stack_after: Option<Uuid>,
    /// Delay in seconds after the parent habit completes.
    pub stack_delay_s: u32,
    /// Related area, if any.
    pub area_id: Option<Uuid>,
    /// Related project, if any.
    pub project_id: Option<Uuid>,
    /// Current progression level.
    pub level: u32,
    /// Total accumulated XP.
    pub xp: u32,
    /// Current streak in cadence periods.
    pub streak_current: u32,
    /// Best streak recorded so far.
    pub streak_best: u32,
    /// When the habit was created.
    pub created_at: OffsetDateTime,
    /// When the habit was last modified.
    pub modified_at: OffsetDateTime,
    /// When the habit was archived, if archived.
    pub archived_at: Option<OffsetDateTime>,
    /// Whether focus time counts toward this habit (R-05).
    pub focus_credit: bool,
}

impl Habit {
    /// Whether focus time logs this habit: opted in, active, and a habit to
    /// build (focusing can't count toward breaking one).
    #[must_use]
    pub const fn earns_focus_credit(&self) -> bool {
        self.focus_credit && self.archived_at.is_none() && !self.is_break()
    }

    /// Id of the entry that marks the habit done on `day` (a local calendar
    /// day). Logging by hand and focus credit share it, so a day is logged at
    /// most once, with the same id on every device (sync keeps one row).
    #[must_use]
    pub fn day_entry_id(&self, day: time::Date) -> Uuid {
        let mut name = Vec::with_capacity(26);
        name.extend_from_slice(self.id.as_bytes());
        name.extend_from_slice(b"focus");
        name.extend_from_slice(&day.to_julian_day().to_be_bytes());
        Uuid::new_v5(&crate::domain::focus::FOCUS_NAMESPACE, &name)
    }

    /// Return the display name of the habit's current level.
    #[must_use]
    pub const fn level_name(&self) -> &'static str {
        level_title(self.level)
    }

    /// Whether this is a break-bad-habit.
    #[must_use]
    pub const fn is_break(&self) -> bool {
        matches!(self.direction, HabitDirection::Break)
    }

    /// Streak label: "days clean" for break habits, "streak" for build.
    #[must_use]
    pub const fn streak_label(&self) -> &'static str {
        if self.is_break() { "clean" } else { "streak" }
    }

    /// Emoji prefix for display.
    #[must_use]
    pub const fn direction_emoji(&self) -> &'static str {
        if self.is_break() { "🚫" } else { "✅" }
    }
}

/// A reminder configuration for a habit.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Reminder {
    /// Time of day (HH:MM format).
    pub time: String,
    /// Days this reminder applies to (empty = every day).
    pub days: Vec<String>,
}

impl Reminder {
    /// Parse a JSON array of reminders.
    #[must_use]
    pub fn from_json_array(s: &str) -> Vec<Self> {
        // Expected format: [{"time":"07:00","days":["monday","wednesday"]}]
        let Ok(arr) = serde_json::from_str::<Vec<serde_json::Value>>(s) else {
            return Vec::new();
        };
        arr.iter()
            .filter_map(|v| {
                let time = v.get("time")?.as_str()?.to_string();
                let days = v
                    .get("days")
                    .and_then(|d| d.as_array())
                    .map(|a| {
                        a.iter()
                            .filter_map(|d| d.as_str().map(String::from))
                            .collect()
                    })
                    .unwrap_or_default();
                Some(Self { time, days })
            })
            .collect()
    }

    /// Serialize a list of reminders to JSON.
    #[must_use]
    pub fn to_json_array(reminders: &[Self]) -> String {
        let arr: Vec<serde_json::Value> = reminders
            .iter()
            .map(|r| {
                serde_json::json!({
                    "time": r.time,
                    "days": r.days,
                })
            })
            .collect();
        serde_json::to_string(&arr).unwrap_or_else(|_| "[]".to_string())
    }

    /// Human-readable display.
    #[must_use]
    pub fn display(&self) -> String {
        if self.days.is_empty() {
            format!("daily at {}", self.time)
        } else {
            format!("{} at {}", self.days.join("/"), self.time)
        }
    }
}

/// Input for creating a new habit.
#[derive(Clone, Debug)]
pub struct NewHabit {
    /// Habit title.
    pub title: String,
    /// Optional identity statement.
    pub identity: Option<String>,
    /// Cue or implementation intention.
    pub cue: Option<String>,
    /// Craving or motivation framing.
    pub craving: Option<String>,
    /// Response or action definition.
    pub response: Option<String>,
    /// Reward after completion.
    pub reward: Option<String>,
    /// Whether the habit is a build or break habit.
    pub direction: HabitDirection,
    /// JSON-serialized cadence payload.
    pub cadence: String,
    /// JSON-serialized minimum payload.
    pub minimum: String,
    /// Parent habit SID for habit stacking.
    pub stack_after: Option<u32>,
    /// Delay in seconds after the parent habit completes.
    pub stack_delay_s: u32,
    /// Related area, if any.
    pub area_id: Option<Uuid>,
    /// Related project, if any.
    pub project_id: Option<Uuid>,
}

/// Fields that can be patched on a habit.
#[derive(Clone, Debug, Default)]
pub struct HabitPatch {
    /// New title.
    pub title: Option<String>,
    /// New identity statement.
    pub identity: Option<Option<String>>,
    /// New cue.
    pub cue: Option<Option<String>>,
    /// New craving.
    pub craving: Option<Option<String>>,
    /// New response.
    pub response: Option<Option<String>>,
    /// New reward.
    pub reward: Option<Option<String>>,
    /// New parent habit SID for stacking.
    pub stack_after: Option<Option<u32>>,
    /// New stack delay in seconds.
    pub stack_delay_s: Option<u32>,
}

/// A habit log entry.
#[derive(Clone, Debug)]
pub struct HabitEntry {
    /// Globally unique identifier (`UUIDv7`).
    pub id: Uuid,
    /// Linked habit identifier.
    pub habit_id: Uuid,
    /// When the entry occurred.
    pub occurred_at: OffsetDateTime,
    /// JSON-serialized entry amount payload.
    pub amount: String,
    /// Optional freeform notes.
    pub notes: Option<String>,
    /// Whether this entry records a slip for a break habit.
    pub slip: bool,
    /// Source of the log entry, such as `cli` or `timer`.
    pub source: String,
    /// When the log row was created.
    pub created_at: OffsetDateTime,
    /// The local calendar day the entry counts for, fixed when it was
    /// logged; `None` for entries written before days were recorded.
    pub local_date: Option<Date>,
}

/// The local calendar day `entry` counts for.
///
/// Entries without a recorded day count for their UTC date, except focus
/// credit written before days were recorded, whose id still encodes the
/// local day it was logged for.
#[must_use]
pub fn entry_day(habit: &Habit, entry: &HabitEntry) -> Date {
    if let Some(day) = entry.local_date {
        return day;
    }
    let utc = entry.occurred_at.to_offset(time::UtcOffset::UTC).date();
    [utc.previous_day(), Some(utc), utc.next_day()]
        .into_iter()
        .flatten()
        .find(|d| habit.day_entry_id(*d) == entry.id)
        .unwrap_or(utc)
}

/// Display name of a level.
#[must_use]
pub const fn level_title(level: u32) -> &'static str {
    match level {
        1 => "Spark",
        2 => "Starter",
        3 => "Established",
        4 => "Steady",
        5 => "Anchored",
        6 => "Identity",
        7.. => "Embodied",
        _ => "Unknown",
    }
}

/// XP needed for each level, starting at level 1.
pub const LEVEL_THRESHOLDS: [u32; 7] = [0, 5, 13, 34, 89, 233, 610];

/// The level reached with `xp`.
#[must_use]
pub fn level_for_xp(xp: u32) -> u32 {
    let reached = LEVEL_THRESHOLDS.iter().filter(|t| xp >= **t).count();
    u32::try_from(reached).unwrap_or(7).max(1)
}

/// A habit as of one local day, for display (R-06).
#[derive(Clone, Debug)]
pub struct HabitStatus {
    /// The habit.
    pub habit: Habit,
    /// A daily habit to build: its figures are derived from its entries.
    /// Other habits (break or non-daily) show their stored figures.
    pub derived: bool,
    /// Derived and active: it can be logged by day.
    pub trackable: bool,
    /// Logged on `today`.
    pub done_today: bool,
    /// Current streak in days.
    pub current_streak: u32,
    /// Best streak in days.
    pub best_streak: u32,
    /// Distinct days logged (the habit's XP).
    pub days_done: u32,
    /// Level from `days_done`.
    pub level: u32,
}

/// Compute a habit's status on `today` from its entries and grace days.
///
/// For daily habits to build, everything is derived from the entries, so it
/// is right after sync merges entries from several devices: each distinct
/// day logged is one XP, grace days keep a streak going without counting as
/// done, and slips don't count.
#[must_use]
pub fn habit_status(
    habit: Habit,
    entries: &[HabitEntry],
    skips: &[HabitSkip],
    today: Date,
) -> HabitStatus {
    let daily = matches!(
        crate::domain::cadence::ParsedCadence::from_json(&habit.cadence),
        Some(crate::domain::cadence::ParsedCadence::Daily)
    );
    let derived = daily && !habit.is_break();
    let trackable = derived && habit.archived_at.is_none();
    if !derived {
        return HabitStatus {
            derived,
            trackable,
            done_today: false,
            current_streak: habit.streak_current,
            best_streak: habit.streak_best,
            days_done: habit.xp,
            level: habit.level,
            habit,
        };
    }
    let done: std::collections::BTreeSet<Date> = entries
        .iter()
        .filter(|e| !e.slip)
        .map(|e| entry_day(&habit, e))
        .collect();
    let mut kept = done.clone();
    kept.extend(
        skips
            .iter()
            .filter_map(|s| crate::domain::reschedule::slot_date(&s.date)),
    );
    let streak = crate::domain::streak::daily_streak(&kept, today);
    let days_done = u32::try_from(done.len()).unwrap_or(u32::MAX);
    HabitStatus {
        derived,
        trackable,
        done_today: done.contains(&today),
        current_streak: streak.current,
        best_streak: streak.best,
        days_done,
        level: level_for_xp(days_done),
        habit,
    }
}

/// A skip or freeze day recorded for a habit.
#[derive(Clone, Debug)]
pub struct HabitSkip {
    /// Globally unique identifier (`UUIDv7`).
    pub id: Uuid,
    /// Linked habit identifier.
    pub habit_id: Uuid,
    /// ISO date string for the skipped day.
    pub date: String,
    /// Skip type, such as `skip` or `freeze`.
    pub kind: String,
    /// Optional explanation for the skip.
    pub reason: Option<String>,
    /// When the skip row was created.
    pub created_at: OffsetDateTime,
}

#[cfg(test)]
mod tests {
    use super::{
        Habit, HabitDirection, HabitEntry, HabitSkip, entry_day, habit_status, level_for_xp,
    };
    use time::macros::{date, datetime};
    use time::{Date, OffsetDateTime};
    use uuid::Uuid;

    fn daily(direction: HabitDirection) -> Habit {
        Habit {
            id: Uuid::now_v7(),
            sid: 1,
            title: String::from("Read"),
            identity: None,
            cue: None,
            craving: None,
            response: None,
            reward: None,
            direction,
            cadence: String::from("\"daily\""),
            minimum: String::from("\"boolean\""),
            stack_after: None,
            stack_delay_s: 0,
            area_id: None,
            project_id: None,
            level: 1,
            xp: 0,
            streak_current: 9,
            streak_best: 9,
            created_at: OffsetDateTime::UNIX_EPOCH,
            modified_at: OffsetDateTime::UNIX_EPOCH,
            archived_at: None,
            focus_credit: false,
        }
    }

    fn entry(habit: &Habit, at: OffsetDateTime, local_date: Option<Date>) -> HabitEntry {
        HabitEntry {
            id: Uuid::now_v7(),
            habit_id: habit.id,
            occurred_at: at,
            amount: "true".into(),
            notes: None,
            slip: false,
            source: "apple".into(),
            created_at: at,
            local_date,
        }
    }

    #[test]
    fn an_entry_counts_for_the_day_it_was_logged_in_any_later_zone() {
        let h = daily(HabitDirection::Build);
        // 23:30 in New York on 1 March is 04:30 UTC on 2 March.
        let late = entry(
            &h,
            datetime!(2026-03-02 4:30 UTC),
            Some(date!(2026 - 03 - 01)),
        );
        assert_eq!(entry_day(&h, &late), date!(2026 - 03 - 01));
        // Before days were recorded: the UTC date, stable on every device.
        let legacy = entry(&h, datetime!(2026-03-02 4:30 UTC), None);
        assert_eq!(entry_day(&h, &legacy), date!(2026 - 03 - 02));
        // Legacy focus credit keeps the local day its id was made for.
        let mut focus = legacy;
        focus.id = h.day_entry_id(date!(2026 - 03 - 01));
        assert_eq!(entry_day(&h, &focus), date!(2026 - 03 - 01));
    }

    #[test]
    fn status_derives_streaks_and_xp_from_distinct_days() {
        let h = daily(HabitDirection::Build);
        let at = datetime!(2026-03-01 12:00 UTC);
        let mut slip = entry(&h, at, Some(date!(2026 - 03 - 03)));
        slip.slip = true;
        let entries = [
            entry(&h, at, Some(date!(2026 - 03 - 01))),
            // The same day from a second device: one day, one XP.
            entry(&h, at, Some(date!(2026 - 03 - 01))),
            entry(&h, at, Some(date!(2026 - 03 - 02))),
            slip,
        ];
        let grace = HabitSkip {
            id: Uuid::now_v7(),
            habit_id: h.id,
            date: "2026-03-03".into(),
            kind: "freeze".into(),
            reason: None,
            created_at: at,
        };
        let habit_id = h.id;
        let s = habit_status(
            h,
            &entries,
            std::slice::from_ref(&grace),
            date!(2026 - 03 - 03),
        );
        assert!(s.trackable);
        assert!(!s.done_today, "a grace day keeps the streak but isn't done");
        assert_eq!((s.current_streak, s.best_streak), (3, 3));
        assert_eq!(s.days_done, 2);
        assert_eq!(s.level, 1);

        // Other habits show their stored figures.
        let other = habit_status(
            daily(HabitDirection::Break),
            &entries,
            &[],
            date!(2026 - 03 - 03),
        );
        assert!(!other.derived && !other.trackable);
        assert_eq!(other.current_streak, 9);

        // Archived: no longer logged, but its history counts the same.
        let mut archived = daily(HabitDirection::Build);
        archived.id = habit_id;
        archived.archived_at = Some(at);
        let a = habit_status(archived, &entries, &[], date!(2026 - 03 - 02));
        assert!(a.derived && !a.trackable);
        assert_eq!((a.best_streak, a.days_done), (2, 2));
    }

    #[test]
    fn levels_follow_the_thresholds() {
        assert_eq!(level_for_xp(0), 1);
        assert_eq!(level_for_xp(4), 1);
        assert_eq!(level_for_xp(5), 2);
        assert_eq!(level_for_xp(610), 7);
        assert_eq!(level_for_xp(u32::MAX), 7);
    }

    #[test]
    fn direction_roundtrip() {
        for direction in [HabitDirection::Build, HabitDirection::Break] {
            assert_eq!(
                HabitDirection::from_str_opt(direction.as_str()),
                Some(direction)
            );
        }
    }

    #[test]
    fn level_names_match_thresholds() {
        let mut habit = Habit {
            id: Uuid::nil(),
            sid: 1,
            title: String::from("Read"),
            identity: None,
            cue: None,
            craving: None,
            response: None,
            reward: None,
            direction: HabitDirection::Build,
            cadence: String::from("\"daily\""),
            minimum: String::from("\"boolean\""),
            stack_after: None,
            stack_delay_s: 0,
            area_id: None,
            project_id: None,
            level: 1,
            xp: 0,
            streak_current: 0,
            streak_best: 0,
            created_at: OffsetDateTime::UNIX_EPOCH,
            modified_at: OffsetDateTime::UNIX_EPOCH,
            archived_at: None,
            focus_credit: false,
        };

        let expected = [
            (1, "Spark"),
            (2, "Starter"),
            (3, "Established"),
            (4, "Steady"),
            (5, "Anchored"),
            (6, "Identity"),
            (7, "Embodied"),
            (8, "Embodied"),
        ];

        for (level, name) in expected {
            habit.level = level;
            assert_eq!(habit.level_name(), name);
        }
    }
}
