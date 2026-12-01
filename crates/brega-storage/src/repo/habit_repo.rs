//! Repository functions for habits.

use std::collections::HashSet;

use brega_core::domain::cadence::ParsedCadence;
use brega_core::domain::habit::{
    Habit, HabitDirection, HabitEntry, HabitPatch, HabitSkip, HabitStatus, NewHabit, entry_day,
    habit_status,
};
use brega_core::domain::sid::SidKind;
use rusqlite::{Connection, Row, params};
use time::macros::format_description;
use time::{OffsetDateTime, PrimitiveDateTime, Time};
use uuid::Uuid;

use super::{
    bool_to_int, format_timestamp, parse_bool, parse_optional_timestamp, parse_optional_uuid_blob,
    parse_timestamp, parse_u32, parse_uuid_blob, uuid_to_blob,
};
use crate::Error;
use crate::repo::sid_repo;

const SELECT_HABIT_SQL: &str = "SELECT id, sid, title, identity, cue, craving, response, reward, direction, cadence, minimum, stack_after, stack_delay_s, area_id, project_id, level, xp, streak_current, streak_best, created_at, modified_at, archived_at, focus_credit FROM habits";
const SELECT_HABIT_ENTRY_SQL: &str = "SELECT id, habit_id, occurred_at, amount, notes, slip, source, created_at, local_date FROM habit_entries";
const SELECT_HABIT_SKIP_SQL: &str =
    "SELECT id, habit_id, date, kind, reason, created_at FROM habit_skips";
const XP_PER_SUCCESS: u32 = 1;

/// Insert a new habit row and return it.
///
/// Resolves any stacking parent SID to a habit UUID before insertion.
///
/// # Errors
/// Returns [`crate::Error::Sqlite`] on database failures, [`crate::Error::NotFound`]
/// when a referenced stacking parent does not exist, and [`crate::Error::Core`] if
/// stored UUID or timestamp data is invalid.
pub fn insert(conn: &Connection, new: &NewHabit) -> Result<Habit, Error> {
    let id = Uuid::now_v7();
    let sid = sid_repo::next_sid(conn, SidKind::Habit)?;
    let created_at = OffsetDateTime::now_utc();
    let created_at_text = format_timestamp(created_at)?;
    let stack_after = resolve_stack_after_sid(conn, sid, new.stack_after)?;

    conn.execute(
        "INSERT INTO habits (
             id, sid, title, identity, cue, craving, response, reward, direction,
             cadence, minimum, stack_after, stack_delay_s, area_id, project_id,
             level, xp, streak_current, streak_best, reminders, accountability,
             source_task_id, created_at, modified_at, archived_at
         )
         VALUES (
             ?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9,
             ?10, ?11, ?12, ?13, ?14, ?15,
             1, 0, 0, 0, '[]', NULL,
             NULL, ?16, ?17, NULL
         )",
        params![
            uuid_to_blob(id),
            i64::from(sid),
            new.title,
            new.identity,
            new.cue,
            new.craving,
            new.response,
            new.reward,
            new.direction.as_str(),
            new.cadence,
            new.minimum,
            stack_after.map(uuid_to_blob),
            i64::from(new.stack_delay_s),
            new.area_id.map(uuid_to_blob),
            new.project_id.map(uuid_to_blob),
            created_at_text,
            created_at_text,
        ],
    )?;

    get_by_sid(conn, sid)?.ok_or(Error::NotFound)
}

/// Fetch a habit by SID.
///
/// # Errors
/// Returns [`crate::Error::Sqlite`] on query failures and [`crate::Error::Core`]
/// if stored UUID or timestamp data is invalid.
pub fn get_by_sid(conn: &Connection, sid: u32) -> Result<Option<Habit>, Error> {
    fetch_habit(conn, "sid = ?1", params![i64::from(sid)])
}

/// List habits ordered by SID ascending.
///
/// Archived habits are excluded unless `include_archived` is `true`.
///
/// # Errors
/// Returns [`crate::Error::Sqlite`] on query failures and [`crate::Error::Core`]
/// if stored UUID or timestamp data is invalid.
pub fn list(conn: &Connection, include_archived: bool) -> Result<Vec<Habit>, Error> {
    let sql = if include_archived {
        format!("{SELECT_HABIT_SQL} ORDER BY sid ASC")
    } else {
        format!("{SELECT_HABIT_SQL} WHERE archived_at IS NULL ORDER BY sid ASC")
    };

    let mut stmt = conn.prepare(&sql)?;
    let mut rows = stmt.query(params![])?;
    let mut habits = Vec::new();
    while let Some(row) = rows.next()? {
        habits.push(read_habit_row(row)?);
    }
    Ok(habits)
}

/// Apply a patch to an existing habit and return the updated row.
///
/// # Errors
/// Returns [`crate::Error::Sqlite`] on write failures, [`crate::Error::NotFound`]
/// if the habit or requested parent habit does not exist, and [`crate::Error::Core`]
/// if stored UUID or timestamp data is invalid.
pub fn update(conn: &Connection, sid: u32, patch: &HabitPatch) -> Result<Habit, Error> {
    let existing = get_by_sid(conn, sid)?.ok_or(Error::NotFound)?;
    let modified_at_text = format_timestamp(OffsetDateTime::now_utc())?;
    let stack_after = match patch.stack_after {
        Some(parent_sid) => resolve_stack_after_sid(conn, sid, parent_sid)?,
        None => existing.stack_after,
    };

    conn.execute(
        "UPDATE habits
         SET title = ?1,
             identity = ?2,
             cue = ?3,
             craving = ?4,
             response = ?5,
             reward = ?6,
             stack_after = ?7,
             stack_delay_s = ?8,
             modified_at = ?9
         WHERE sid = ?10",
        params![
            patch
                .title
                .clone()
                .unwrap_or_else(|| existing.title.clone()),
            patch
                .identity
                .clone()
                .unwrap_or_else(|| existing.identity.clone()),
            patch.cue.clone().unwrap_or_else(|| existing.cue.clone()),
            patch
                .craving
                .clone()
                .unwrap_or_else(|| existing.craving.clone()),
            patch
                .response
                .clone()
                .unwrap_or_else(|| existing.response.clone()),
            patch
                .reward
                .clone()
                .unwrap_or_else(|| existing.reward.clone()),
            stack_after.map(uuid_to_blob),
            i64::from(patch.stack_delay_s.unwrap_or(existing.stack_delay_s)),
            modified_at_text,
            i64::from(sid),
        ],
    )?;

    get_by_sid(conn, sid)?.ok_or(Error::NotFound)
}

/// Archive a habit by setting `archived_at`.
///
/// # Errors
/// Returns [`crate::Error::Sqlite`] on write failures, [`crate::Error::NotFound`]
/// if the habit does not exist, and [`crate::Error::Core`] if timestamps cannot be
/// formatted.
pub fn archive(conn: &Connection, sid: u32) -> Result<(), Error> {
    let now_text = format_timestamp(OffsetDateTime::now_utc())?;
    let rows_affected = conn.execute(
        "UPDATE habits SET archived_at = ?1, modified_at = ?2 WHERE sid = ?3",
        params![now_text, now_text, i64::from(sid)],
    )?;

    if rows_affected == 0 {
        return Err(Error::NotFound);
    }

    Ok(())
}

/// Hard-delete a habit row.
///
/// # Errors
/// Returns [`crate::Error::Sqlite`] on write failures and [`crate::Error::NotFound`]
/// if the habit does not exist.
pub fn delete(conn: &Connection, sid: u32) -> Result<(), Error> {
    let rows_affected =
        conn.execute("DELETE FROM habits WHERE sid = ?1", params![i64::from(sid)])?;
    if rows_affected == 0 {
        return Err(Error::NotFound);
    }
    Ok(())
}

/// Log a habit completion or slip and return the stored entry.
///
/// Successful entries increment XP. A slip on a break habit preserves XP.
/// Streaks are recalculated from the full entry and skip history after insert.
///
/// # Errors
/// Returns [`crate::Error::Sqlite`] on write failures, [`crate::Error::NotFound`]
/// if the habit does not exist, [`crate::Error::InvalidState`] on XP overflow,
/// and [`crate::Error::Core`] if stored UUID or timestamp data is invalid.
pub fn log_entry(
    conn: &Connection,
    habit_sid: u32,
    amount: &str,
    notes: Option<&str>,
    slip: bool,
) -> Result<HabitEntry, Error> {
    let habit = get_by_sid(conn, habit_sid)?.ok_or(Error::NotFound)?;
    let id = Uuid::now_v7();
    let occurred_at = OffsetDateTime::now_utc();
    let occurred_at_text = format_timestamp(occurred_at)?;

    conn.execute(
        "INSERT INTO habit_entries (id, habit_id, occurred_at, amount, notes, slip, source, created_at)
         VALUES (?1, ?2, ?3, ?4, ?5, ?6, 'cli', ?7)",
        params![
            uuid_to_blob(id),
            uuid_to_blob(habit.id),
            occurred_at_text,
            amount,
            notes,
            bool_to_int(slip),
            occurred_at_text,
        ],
    )?;

    let earns_xp = !(slip && habit.direction == HabitDirection::Break);
    record_progress(conn, &habit, earns_xp, occurred_at)?;
    get_entry_by_id(conn, id)?.ok_or(Error::NotFound)
}

/// Add XP for a success (when `earns_xp`) and recalculate the streak.
fn record_progress(
    conn: &Connection,
    habit: &Habit,
    earns_xp: bool,
    at: OffsetDateTime,
) -> Result<(), Error> {
    let xp = if earns_xp {
        habit
            .xp
            .checked_add(XP_PER_SUCCESS)
            .ok_or(Error::InvalidState("habit xp overflow"))?
    } else {
        habit.xp
    };
    conn.execute(
        "UPDATE habits
         SET xp = ?1,
             level = ?2,
             modified_at = ?3
         WHERE sid = ?4",
        params![
            i64::from(xp),
            i64::from(level_for_xp(xp)),
            format_timestamp(at)?,
            i64::from(habit.sid),
        ],
    )?;
    recalculate_streak(conn, habit.sid)?;
    Ok(())
}

/// Opt a habit in or out of focus credit (R-05).
///
/// # Errors
/// [`crate::Error::NotFound`] if the habit doesn't exist and
/// [`crate::Error::InvalidState`] when opting in a habit to break.
pub fn set_focus_credit(conn: &Connection, sid: u32, enabled: bool) -> Result<Habit, Error> {
    let habit = get_by_sid(conn, sid)?.ok_or(Error::NotFound)?;
    if enabled && habit.is_break() {
        return Err(Error::InvalidState(
            "focus time can only count toward a habit to build",
        ));
    }
    conn.execute(
        "UPDATE habits SET focus_credit = ?1, modified_at = ?2 WHERE sid = ?3",
        params![
            bool_to_int(enabled),
            format_timestamp(OffsetDateTime::now_utc())?,
            i64::from(sid),
        ],
    )?;
    get_by_sid(conn, sid)?.ok_or(Error::NotFound)
}

/// Log focus time at `at` toward the habits that earn focus credit.
///
/// Only habits with no success yet on that local day count (`offset` is the
/// device's UTC offset). At most one credit per habit per day, with the same entry id
/// on every device. Returns the entries added.
///
/// # Errors
/// Returns [`crate::Error::Sqlite`] on write failures and
/// [`crate::Error::Core`] if stored data is invalid.
pub fn credit_focus(
    conn: &Connection,
    at: OffsetDateTime,
    offset: time::UtcOffset,
) -> Result<Vec<HabitEntry>, Error> {
    let day = at.to_offset(offset).date();
    let mut added = Vec::new();
    for habit in list(conn, false)?
        .into_iter()
        .filter(Habit::earns_focus_credit)
    {
        added.extend(mark_day(conn, &habit, day, at, "timer")?);
    }
    Ok(added)
}

/// Mark `habit` done on `day` unless it already is (by hand, by focus, or
/// on another device: the entry id is the habit's id for that day). Returns
/// the entry added.
fn mark_day(
    conn: &Connection,
    habit: &Habit,
    day: time::Date,
    at: OffsetDateTime,
    source: &str,
) -> Result<Option<HabitEntry>, Error> {
    let done = get_entries(conn, habit.sid)?
        .iter()
        .any(|e| !e.slip && entry_day(habit, e) == day);
    if done {
        return Ok(None);
    }
    let id = habit.day_entry_id(day);
    let at_text = format_timestamp(at)?;
    let inserted = conn.execute(
        "INSERT INTO habit_entries (id, habit_id, occurred_at, amount, notes, slip, source, created_at, local_date)
         VALUES (?1, ?2, ?3, 'true', NULL, 0, ?4, ?3, ?5)
         ON CONFLICT(id) DO NOTHING",
        params![
            uuid_to_blob(id),
            uuid_to_blob(habit.id),
            at_text,
            source,
            date_to_iso_string(day),
        ],
    )?;
    if inserted == 0 {
        return Ok(None);
    }
    record_progress(conn, habit, true, at)?;
    get_entry_by_id(conn, id)
}

/// The habit `sid` as of the local day `today` (see
/// [`brega_core::domain::habit::habit_status`]).
///
/// # Errors
/// [`crate::Error::NotFound`] if the habit doesn't exist, or read failures.
pub fn status(conn: &Connection, sid: u32, today: time::Date) -> Result<HabitStatus, Error> {
    let habit = get_by_sid(conn, sid)?.ok_or(Error::NotFound)?;
    let entries = get_entries(conn, sid)?;
    let skips = get_skips(conn, habit.id)?;
    Ok(habit_status(habit, &entries, &skips, today))
}

/// Every active habit as of the local day `today`, in creation order.
///
/// # Errors
/// Read failures.
pub fn status_all(conn: &Connection, today: time::Date) -> Result<Vec<HabitStatus>, Error> {
    list(conn, false)?
        .into_iter()
        .map(|h| status(conn, h.sid, today))
        .collect()
}

/// Mark an active daily habit to build done on `day`, the device's local
/// day, once: logging a day already done changes nothing (R-06).
///
/// # Errors
/// [`crate::Error::NotFound`] if the habit doesn't exist and
/// [`crate::Error::InvalidState`] for other habits or a `day` that isn't
/// today anywhere at `now`.
pub fn log_day(
    conn: &Connection,
    sid: u32,
    day: time::Date,
    now: OffsetDateTime,
) -> Result<HabitStatus, Error> {
    super::in_savepoint(conn, || {
        let current = status(conn, sid, day)?;
        if !current.trackable {
            return Err(Error::InvalidState(
                "only active daily habits to build are logged by day",
            ));
        }
        check_today(day, now)?;
        mark_day(conn, &current.habit, day, now, "apple")?;
        status(conn, sid, day)
    })
}

/// Undo `day` for a habit: remove every success logged for that day (by
/// hand or by focus), so the day is no longer done.
///
/// # Errors
/// As [`log_day`].
pub fn undo_day(
    conn: &Connection,
    sid: u32,
    day: time::Date,
    now: OffsetDateTime,
) -> Result<HabitStatus, Error> {
    super::in_savepoint(conn, || {
        let current = status(conn, sid, day)?;
        if !current.trackable {
            return Err(Error::InvalidState(
                "only active daily habits to build are logged by day",
            ));
        }
        check_today(day, now)?;
        let habit = current.habit;
        let mut removed = 0_u32;
        for entry in get_entries(conn, sid)?
            .iter()
            .filter(|e| !e.slip && entry_day(&habit, e) == day)
        {
            removed += u32::try_from(conn.execute(
                "DELETE FROM habit_entries WHERE id = ?1",
                params![uuid_to_blob(entry.id)],
            )?)
            .unwrap_or(0);
        }
        if removed > 0 {
            let xp = habit.xp.saturating_sub(removed * XP_PER_SUCCESS);
            conn.execute(
                "UPDATE habits SET xp = ?1, level = ?2, modified_at = ?3 WHERE sid = ?4",
                params![
                    i64::from(xp),
                    i64::from(level_for_xp(xp)),
                    format_timestamp(now)?,
                    i64::from(sid),
                ],
            )?;
            recalculate_streak(conn, sid)?;
        }
        status(conn, sid, day)
    })
}

/// `day` must be the local date somewhere on Earth at `now` (UTC offsets
/// span −12h to +14h), so a stale screen can't log an arbitrary day.
fn check_today(day: time::Date, now: OffsetDateTime) -> Result<(), Error> {
    let utc = now.to_offset(time::UtcOffset::UTC).date();
    let ok = utc.previous_day() == Some(day) || utc == day || utc.next_day() == Some(day);
    if ok {
        Ok(())
    } else {
        Err(Error::InvalidState("habits can only be logged for today"))
    }
}

/// Log an entry for a past date.
///
/// This is useful for catching up on missed logs without affecting the entry amount
/// or notes schema.
///
/// # Errors
/// Returns [`crate::Error::Sqlite`] on write failures, [`crate::Error::NotFound`]
/// if the habit does not exist, [`crate::Error::InvalidState`] when the supplied date
/// is invalid or XP overflows, and [`crate::Error::Core`] if stored UUID or timestamp
/// data is invalid.
pub fn log_backfill(
    conn: &Connection,
    habit_sid: u32,
    date: &str,
    amount: &str,
    notes: Option<&str>,
) -> Result<HabitEntry, Error> {
    let habit = get_by_sid(conn, habit_sid)?.ok_or(Error::NotFound)?;
    let occurred_date = parse_iso_date(date)?;
    let id = Uuid::now_v7();
    let occurred_at = PrimitiveDateTime::new(occurred_date, Time::MIDNIGHT).assume_utc();
    let occurred_at_text = format_timestamp(occurred_at)?;
    let created_at_text = format_timestamp(OffsetDateTime::now_utc())?;

    conn.execute(
        "INSERT INTO habit_entries (id, habit_id, occurred_at, amount, notes, slip, source, created_at, local_date)
         VALUES (?1, ?2, ?3, ?4, ?5, 0, 'cli', ?6, ?7)",
        params![
            uuid_to_blob(id),
            uuid_to_blob(habit.id),
            occurred_at_text,
            amount,
            notes,
            created_at_text,
            date_to_iso_string(occurred_date),
        ],
    )?;

    let xp = habit
        .xp
        .checked_add(XP_PER_SUCCESS)
        .ok_or(Error::InvalidState("habit xp overflow"))?;
    let level = level_for_xp(xp);
    let modified_at_text = format_timestamp(OffsetDateTime::now_utc())?;

    conn.execute(
        "UPDATE habits
         SET xp = ?1,
             level = ?2,
             modified_at = ?3
         WHERE sid = ?4",
        params![
            i64::from(xp),
            i64::from(level),
            modified_at_text,
            i64::from(habit_sid),
        ],
    )?;

    recalculate_streak(conn, habit_sid)?;
    get_entry_by_id(conn, id)?.ok_or(Error::NotFound)
}

/// Recalculate the streak for a habit based on its entries and cadence.
///
/// Grace days recorded in `habit_skips` count as completed days for streak purposes.
///
/// # Errors
/// Returns [`crate::Error::Sqlite`] on query or write failures, [`crate::Error::NotFound`]
/// if the habit does not exist, and [`crate::Error::Core`] if stored UUID or timestamp
/// data is invalid.
pub fn recalculate_streak(conn: &Connection, habit_sid: u32) -> Result<Habit, Error> {
    let habit = get_by_sid(conn, habit_sid)?.ok_or(Error::NotFound)?;
    let entries = get_entries(conn, habit_sid)?;
    let skips = get_skips(conn, habit.id)?;
    let today = OffsetDateTime::now_utc().date();
    let derived = habit_status(habit.clone(), &entries, &skips, today);
    if derived.derived {
        // Daily habits to build: the app's rule (local days), stored for
        // readers of these columns (the CLI).
        let best = derived.best_streak.max(habit.streak_best);
        conn.execute(
            "UPDATE habits SET streak_current = ?1, streak_best = ?2, modified_at = ?3 WHERE sid = ?4",
            params![
                i64::from(derived.current_streak),
                i64::from(best),
                format_timestamp(OffsetDateTime::now_utc())?,
                i64::from(habit_sid),
            ],
        )?;
        return get_by_sid(conn, habit_sid)?.ok_or(Error::NotFound);
    }
    let cadence = ParsedCadence::from_json(&habit.cadence);
    let entry_dates: HashSet<_> = entries
        .iter()
        .filter(|entry| !entry.slip)
        .map(|entry| date_to_iso_string(entry.occurred_at.date()))
        .collect();
    let slip_dates: HashSet<_> = entries
        .iter()
        .filter(|entry| entry.slip)
        .map(|entry| date_to_iso_string(entry.occurred_at.date()))
        .collect();
    let grace_dates: HashSet<_> = skips.into_iter().map(|skip| skip.date).collect();
    let today = OffsetDateTime::now_utc().date();
    let mut streak = 0_u32;
    let mut date = today;

    for _ in 0..365_u16 {
        let date_str = date_to_iso_string(date);
        let was_due = cadence.as_ref().is_none_or(|parsed| parsed.is_due_on(date));
        if !was_due {
            date -= time::Duration::days(1);
            continue;
        }
        if habit.direction == HabitDirection::Break && slip_dates.contains(&date_str) {
            break;
        }
        if entry_dates.contains(&date_str) || grace_dates.contains(&date_str) {
            streak += 1;
            date -= time::Duration::days(1);
            continue;
        }
        break;
    }

    let best = streak.max(habit.streak_best);
    let now_str = format_timestamp(OffsetDateTime::now_utc())?;
    conn.execute(
        "UPDATE habits SET streak_current = ?1, streak_best = ?2, modified_at = ?3 WHERE sid = ?4",
        params![
            i64::from(streak),
            i64::from(best),
            now_str,
            i64::from(habit_sid),
        ],
    )?;
    get_by_sid(conn, habit_sid)?.ok_or(Error::NotFound)
}

/// List log entries for a habit ordered by `occurred_at` descending.
///
/// # Errors
/// Returns [`crate::Error::Sqlite`] on query failures, [`crate::Error::NotFound`]
/// if the habit does not exist, and [`crate::Error::Core`] if stored UUID or timestamp
/// data is invalid.
pub fn get_entries(conn: &Connection, habit_sid: u32) -> Result<Vec<HabitEntry>, Error> {
    let habit = get_by_sid(conn, habit_sid)?.ok_or(Error::NotFound)?;
    let sql = format!("{SELECT_HABIT_ENTRY_SQL} WHERE habit_id = ?1 ORDER BY occurred_at DESC");
    let mut stmt = conn.prepare(&sql)?;
    let mut rows = stmt.query(params![uuid_to_blob(habit.id)])?;
    let mut entries = Vec::new();
    while let Some(row) = rows.next()? {
        entries.push(read_habit_entry_row(row)?);
    }
    Ok(entries)
}

/// Get recorded skip or freeze days for a habit.
///
/// # Errors
/// Returns [`crate::Error::Sqlite`] on query failures and [`crate::Error::Core`]
/// if stored UUID or timestamp data is invalid.
pub fn get_skips(conn: &Connection, habit_id: Uuid) -> Result<Vec<HabitSkip>, Error> {
    let sql = format!("{SELECT_HABIT_SKIP_SQL} WHERE habit_id = ?1 ORDER BY date DESC");
    let mut stmt = conn.prepare(&sql)?;
    let mut rows = stmt.query(params![uuid_to_blob(habit_id)])?;
    let mut skips = Vec::new();
    while let Some(row) = rows.next()? {
        skips.push(read_habit_skip_row(row)?);
    }
    Ok(skips)
}

/// Add a skip or freeze day for a habit.
///
/// # Errors
/// Returns [`crate::Error::Sqlite`] on write failures, [`crate::Error::NotFound`]
/// if the habit does not exist, [`crate::Error::InvalidState`] when the date or kind
/// is invalid, and [`crate::Error::Core`] if stored UUID or timestamp data is invalid.
pub fn add_skip(
    conn: &Connection,
    habit_sid: u32,
    date: &str,
    kind: &str,
    reason: Option<&str>,
) -> Result<(), Error> {
    let habit = get_by_sid(conn, habit_sid)?.ok_or(Error::NotFound)?;
    if !matches!(kind, "skip" | "freeze") {
        return Err(Error::InvalidState(
            "habit skip kind must be skip or freeze",
        ));
    }
    let skip_date = parse_iso_date(date)?;
    let created_at_text = format_timestamp(OffsetDateTime::now_utc())?;

    conn.execute(
        "INSERT INTO habit_skips (id, habit_id, date, kind, reason, created_at)
         VALUES (?1, ?2, ?3, ?4, ?5, ?6)",
        params![
            uuid_to_blob(Uuid::now_v7()),
            uuid_to_blob(habit.id),
            date_to_iso_string(skip_date),
            kind,
            reason,
            created_at_text,
        ],
    )?;

    let _ = recalculate_streak(conn, habit_sid)?;
    Ok(())
}

/// List habits stacked after the given parent habit UUID.
///
/// # Errors
/// Returns [`crate::Error::Sqlite`] on query failures and [`crate::Error::Core`]
/// if stored UUID or timestamp data is invalid.
pub fn get_stacked_habits(conn: &Connection, parent_id: Uuid) -> Result<Vec<Habit>, Error> {
    let sql = format!("{SELECT_HABIT_SQL} WHERE stack_after = ?1 ORDER BY sid ASC");
    let mut stmt = conn.prepare(&sql)?;
    let mut rows = stmt.query(params![uuid_to_blob(parent_id)])?;
    let mut habits = Vec::new();
    while let Some(row) = rows.next()? {
        habits.push(read_habit_row(row)?);
    }
    Ok(habits)
}

fn fetch_habit<P>(conn: &Connection, filter: &str, params: P) -> Result<Option<Habit>, Error>
where
    P: rusqlite::Params,
{
    let sql = format!("{SELECT_HABIT_SQL} WHERE {filter}");
    let mut stmt = conn.prepare(&sql)?;
    let mut rows = stmt.query(params)?;
    if let Some(row) = rows.next()? {
        return Ok(Some(read_habit_row(row)?));
    }
    Ok(None)
}

fn get_entry_by_id(conn: &Connection, id: Uuid) -> Result<Option<HabitEntry>, Error> {
    let sql = format!("{SELECT_HABIT_ENTRY_SQL} WHERE id = ?1");
    let mut stmt = conn.prepare(&sql)?;
    let mut rows = stmt.query(params![uuid_to_blob(id)])?;
    if let Some(row) = rows.next()? {
        return Ok(Some(read_habit_entry_row(row)?));
    }
    Ok(None)
}

fn resolve_stack_after_sid(
    conn: &Connection,
    current_sid: u32,
    stack_after: Option<u32>,
) -> Result<Option<Uuid>, Error> {
    let Some(parent_sid) = stack_after else {
        return Ok(None);
    };
    if parent_sid == current_sid {
        return Err(Error::InvalidState("habit cannot stack after itself"));
    }
    let parent = get_by_sid(conn, parent_sid)?.ok_or(Error::NotFound)?;
    Ok(Some(parent.id))
}

fn level_for_xp(xp: u32) -> u32 {
    brega_core::domain::habit::level_for_xp(xp)
}

fn parse_habit_direction(raw: &str) -> Result<HabitDirection, Error> {
    HabitDirection::from_str_opt(raw).ok_or_else(super::invalid_encoding)
}

fn parse_iso_date(raw: &str) -> Result<time::Date, Error> {
    time::Date::parse(raw, &format_description!("[year]-[month]-[day]"))
        .map_err(|_| Error::InvalidState("habit date must be YYYY-MM-DD"))
}

fn date_to_iso_string(date: time::Date) -> String {
    format!(
        "{:04}-{:02}-{:02}",
        date.year(),
        u8::from(date.month()),
        date.day()
    )
}

fn read_habit_entry_row(row: &Row<'_>) -> Result<HabitEntry, Error> {
    let id_bytes: Vec<u8> = row.get("id")?;
    let habit_id_bytes: Vec<u8> = row.get("habit_id")?;
    let slip_raw: i64 = row.get("slip")?;

    Ok(HabitEntry {
        id: parse_uuid_blob(&id_bytes)?,
        habit_id: parse_uuid_blob(&habit_id_bytes)?,
        occurred_at: parse_timestamp(&row.get::<_, String>("occurred_at")?)?,
        amount: row.get("amount")?,
        notes: row.get("notes")?,
        slip: parse_bool(slip_raw)?,
        source: row.get("source")?,
        created_at: parse_timestamp(&row.get::<_, String>("created_at")?)?,
        local_date: row
            .get::<_, Option<String>>("local_date")?
            .as_deref()
            .filter(|d| d.len() == 10)
            .and_then(brega_core::domain::reschedule::slot_date),
    })
}

fn read_habit_skip_row(row: &Row<'_>) -> Result<HabitSkip, Error> {
    let id_bytes: Vec<u8> = row.get("id")?;
    let habit_id_bytes: Vec<u8> = row.get("habit_id")?;

    Ok(HabitSkip {
        id: parse_uuid_blob(&id_bytes)?,
        habit_id: parse_uuid_blob(&habit_id_bytes)?,
        date: row.get("date")?,
        kind: row.get("kind")?,
        reason: row.get("reason")?,
        created_at: parse_timestamp(&row.get::<_, String>("created_at")?)?,
    })
}

fn read_habit_row(row: &Row<'_>) -> Result<Habit, Error> {
    let id_bytes: Vec<u8> = row.get("id")?;
    let sid_value: i64 = row.get("sid")?;
    let direction_raw: String = row.get("direction")?;
    let stack_delay_raw: i64 = row.get("stack_delay_s")?;
    let level_raw: i64 = row.get("level")?;
    let xp_raw: i64 = row.get("xp")?;
    let streak_current_raw: i64 = row.get("streak_current")?;
    let streak_best_raw: i64 = row.get("streak_best")?;

    Ok(Habit {
        id: parse_uuid_blob(&id_bytes)?,
        sid: parse_u32(sid_value)?,
        title: row.get("title")?,
        identity: row.get("identity")?,
        cue: row.get("cue")?,
        craving: row.get("craving")?,
        response: row.get("response")?,
        reward: row.get("reward")?,
        direction: parse_habit_direction(&direction_raw)?,
        cadence: row.get("cadence")?,
        minimum: row.get("minimum")?,
        stack_after: parse_optional_uuid_blob(
            row.get::<_, Option<Vec<u8>>>("stack_after")?.as_deref(),
        )?,
        stack_delay_s: parse_u32(stack_delay_raw)?,
        area_id: parse_optional_uuid_blob(row.get::<_, Option<Vec<u8>>>("area_id")?.as_deref())?,
        project_id: parse_optional_uuid_blob(
            row.get::<_, Option<Vec<u8>>>("project_id")?.as_deref(),
        )?,
        level: parse_u32(level_raw)?,
        xp: parse_u32(xp_raw)?,
        streak_current: parse_u32(streak_current_raw)?,
        streak_best: parse_u32(streak_best_raw)?,
        created_at: parse_timestamp(&row.get::<_, String>("created_at")?)?,
        modified_at: parse_timestamp(&row.get::<_, String>("modified_at")?)?,
        archived_at: parse_optional_timestamp(
            row.get::<_, Option<String>>("archived_at")?.as_deref(),
        )?,
        focus_credit: row.get::<_, Option<i64>>("focus_credit")?.unwrap_or(0) != 0,
    })
}

/// Get the reminder configuration for a habit.
///
/// Reads the `reminders` JSON column from the habits table.
///
/// # Errors
/// Returns [`crate::Error::NotFound`] if the habit doesn't exist.
pub fn get_reminders(
    conn: &Connection,
    habit_sid: u32,
) -> Result<Vec<brega_core::domain::habit::Reminder>, Error> {
    let raw: String = conn.query_row(
        "SELECT reminders FROM habits WHERE sid = ?1",
        params![i64::from(habit_sid)],
        |r| r.get(0),
    )?;
    Ok(brega_core::domain::habit::Reminder::from_json_array(&raw))
}

/// Set (replace) the reminders for a habit.
///
/// # Errors
/// Returns [`crate::Error::Sqlite`] on write failure.
pub fn set_reminders(
    conn: &Connection,
    habit_sid: u32,
    reminders: &[brega_core::domain::habit::Reminder],
) -> Result<(), Error> {
    let json = brega_core::domain::habit::Reminder::to_json_array(reminders);
    let now = format_timestamp(OffsetDateTime::now_utc())?;
    conn.execute(
        "UPDATE habits SET reminders = ?1, modified_at = ?2 WHERE sid = ?3",
        params![json, now, i64::from(habit_sid)],
    )?;
    Ok(())
}

#[cfg(test)]
mod tests {
    #![allow(clippy::expect_used, clippy::unwrap_used)]

    use brega_core::domain::habit::{HabitDirection, HabitPatch, NewHabit};
    use rusqlite::Connection;
    use time::OffsetDateTime;

    use super::{
        add_skip, archive, credit_focus, date_to_iso_string, delete, get_by_sid, get_entries,
        get_skips, get_stacked_habits, insert, log_backfill, log_day, log_entry, set_focus_credit,
        status, undo_day, update,
    };
    use crate::Error;
    use crate::migrations;
    use time::macros::{date, datetime};

    #[test]
    fn a_day_is_logged_once_and_streaks_follow_local_days() {
        let conn = test_conn();
        let sid = insert(&conn, &new_habit("read")).unwrap().sid;
        // In Tokyo (+9): 23:30 UTC on 1 March is already 2 March.
        let now = datetime!(2026-03-01 23:30 UTC);
        let s = log_day(&conn, sid, date!(2026 - 03 - 02), now).unwrap();
        let again = log_day(&conn, sid, date!(2026 - 03 - 02), now).unwrap();
        assert_eq!(get_entries(&conn, sid).unwrap().len(), 1, "once per day");
        assert!(s.done_today && again.done_today);
        assert_eq!(again.days_done, 1);
        assert_eq!(get_by_sid(&conn, sid).unwrap().unwrap().xp, 1);
        assert_eq!(
            get_entries(&conn, sid).unwrap()[0].local_date,
            Some(date!(2026 - 03 - 02))
        );

        let next = log_day(
            &conn,
            sid,
            date!(2026 - 03 - 03),
            now + time::Duration::days(1),
        )
        .unwrap();
        assert_eq!((next.current_streak, next.best_streak), (2, 2));
        // The next morning, before logging: still alive. A day later: broken.
        assert_eq!(
            status(&conn, sid, date!(2026 - 03 - 04))
                .unwrap()
                .current_streak,
            2
        );
        let broken = status(&conn, sid, date!(2026 - 03 - 05)).unwrap();
        assert_eq!((broken.current_streak, broken.best_streak), (0, 2));
    }

    #[test]
    fn undo_clears_the_day_including_focus_credit() {
        let conn = test_conn();
        let sid = insert(&conn, &new_habit("deep work")).unwrap().sid;
        set_focus_credit(&conn, sid, true).unwrap();
        let now = datetime!(2026-03-02 15:00 UTC);
        credit_focus(&conn, now, time::UtcOffset::UTC).unwrap();
        // Logging by hand the same day adds nothing: one entry per day.
        log_day(&conn, sid, date!(2026 - 03 - 02), now).unwrap();
        assert_eq!(get_entries(&conn, sid).unwrap().len(), 1);

        let s = undo_day(&conn, sid, date!(2026 - 03 - 02), now).unwrap();
        assert!(!s.done_today);
        assert_eq!(s.days_done, 0);
        assert!(get_entries(&conn, sid).unwrap().is_empty());
        assert_eq!(get_by_sid(&conn, sid).unwrap().unwrap().xp, 0);
    }

    #[test]
    fn only_today_of_a_daily_build_habit_can_be_logged() {
        let conn = test_conn();
        let sid = insert(&conn, &new_habit("read")).unwrap().sid;
        let now = datetime!(2026-03-02 12:00 UTC);
        assert!(matches!(
            log_day(&conn, sid, date!(2026 - 02 - 20), now),
            Err(Error::InvalidState(_))
        ));
        let mut breaking = new_habit("snacks");
        breaking.direction = HabitDirection::Break;
        let breaking = insert(&conn, &breaking).unwrap().sid;
        assert!(matches!(
            log_day(&conn, breaking, date!(2026 - 03 - 02), now),
            Err(Error::InvalidState(_))
        ));
        archive(&conn, sid).unwrap();
        assert!(log_day(&conn, sid, date!(2026 - 03 - 02), now).is_err());
    }

    #[test]
    fn entries_without_a_day_count_for_their_utc_date() {
        let conn = test_conn();
        let habit = insert(&conn, &new_habit("read")).unwrap();
        conn.execute(
            "INSERT INTO habit_entries (id, habit_id, occurred_at, amount, slip, source, created_at)
             VALUES (x'0123456789abcdef0123456789abcdef', ?1, '2026-03-02T04:30:00.000000000Z',
                     'true', 0, 'cli', '2026-03-02T04:30:00.000000000Z')",
            [habit.id.as_bytes().to_vec()],
        )
        .unwrap();
        assert!(
            status(&conn, habit.sid, date!(2026 - 03 - 02))
                .unwrap()
                .done_today
        );
    }

    fn test_conn() -> Connection {
        let mut conn = Connection::open_in_memory().expect("open in-memory db");
        conn.execute_batch("PRAGMA foreign_keys = ON;")
            .expect("enable foreign keys");
        migrations::migrate(&mut conn).expect("migrate");
        conn
    }

    fn new_habit(title: &str) -> NewHabit {
        NewHabit {
            title: title.to_string(),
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
        }
    }

    fn iso_date(offset_days: i64) -> String {
        let date = OffsetDateTime::now_utc().date() + time::Duration::days(offset_days);
        date_to_iso_string(date)
    }

    #[test]
    fn insert_update_and_stack_roundtrip() {
        let conn = test_conn();
        let parent = insert(&conn, &new_habit("Coffee")).expect("insert parent habit");
        let mut child_input = new_habit("Read");
        child_input.identity = Some(String::from("I am a reader"));
        child_input.stack_after = Some(parent.sid);
        child_input.stack_delay_s = 60;
        let child = insert(&conn, &child_input).expect("insert child habit");

        assert_eq!(child.stack_after, Some(parent.id));
        assert_eq!(
            get_stacked_habits(&conn, parent.id)
                .expect("stacked habits")
                .len(),
            1
        );

        let patch = HabitPatch {
            title: Some(String::from("Read 10 pages")),
            identity: Some(None),
            cue: Some(Some(String::from("After coffee"))),
            craving: None,
            response: Some(Some(String::from("Open book"))),
            reward: Some(Some(String::from("Tea"))),
            stack_after: Some(None),
            stack_delay_s: Some(0),
        };
        let updated = update(&conn, child.sid, &patch).expect("update habit");
        assert_eq!(updated.title, "Read 10 pages");
        assert_eq!(updated.identity, None);
        assert_eq!(updated.stack_after, None);
        assert_eq!(updated.cue.as_deref(), Some("After coffee"));
    }

    #[test]
    fn log_entries_update_progress_and_break_slips_reset_streak() {
        let conn = test_conn();
        let habit = insert(&conn, &new_habit("Meditate")).expect("insert habit");

        let first = log_entry(&conn, habit.sid, "true", None, false).expect("log first entry");
        let second =
            log_entry(&conn, habit.sid, "true", Some("nice"), false).expect("log second entry");
        let habit = get_by_sid(&conn, habit.sid)
            .expect("fetch habit")
            .expect("habit exists");
        assert_eq!(habit.xp, 2);
        assert_eq!(habit.level, 1);
        assert_eq!(habit.streak_current, 1);
        assert_eq!(habit.streak_best, 1);

        let entries = get_entries(&conn, habit.sid).expect("get entries");
        assert_eq!(entries.len(), 2);
        assert_eq!(entries[0].id, second.id);
        assert_eq!(entries[1].id, first.id);
        assert_eq!(entries[0].notes.as_deref(), Some("nice"));

        let mut break_habit = new_habit("No doomscrolling");
        break_habit.direction = HabitDirection::Break;
        let break_habit = insert(&conn, &break_habit).expect("insert break habit");
        log_entry(&conn, break_habit.sid, "true", None, false).expect("log avoided slip");
        let break_habit =
            log_entry(&conn, break_habit.sid, "true", Some("slipped"), true).expect("log slip");
        assert!(break_habit.slip);
        let break_state = get_by_sid(&conn, 2)
            .expect("fetch break habit")
            .expect("break habit exists");
        assert_eq!(break_state.xp, 1);
        assert_eq!(break_state.streak_current, 0);
        assert_eq!(break_state.streak_best, 1);
    }

    #[test]
    fn skips_and_backfills_extend_daily_streaks() {
        let conn = test_conn();
        let habit = insert(&conn, &new_habit("Read")).expect("insert habit");
        let two_days_ago = iso_date(-2);
        let yesterday = iso_date(-1);

        let backfill =
            log_backfill(&conn, habit.sid, &two_days_ago, "true", None).expect("backfill entry");
        assert_eq!(
            date_to_iso_string(backfill.occurred_at.date()),
            two_days_ago
        );

        add_skip(&conn, habit.sid, &yesterday, "skip", Some("travel")).expect("add skip day");
        log_entry(&conn, habit.sid, "true", None, false).expect("log today");

        let habit = get_by_sid(&conn, habit.sid)
            .expect("fetch habit")
            .expect("habit exists");
        assert_eq!(habit.streak_current, 3);
        assert_eq!(habit.streak_best, 3);
        assert_eq!(habit.xp, 2);

        let skips = get_skips(&conn, habit.id).expect("get skips");
        assert_eq!(skips.len(), 1);
        assert_eq!(skips[0].kind, "skip");
        assert_eq!(skips[0].date, yesterday);
    }

    #[test]
    fn archive_and_delete_work() {
        let conn = test_conn();
        let habit = insert(&conn, &new_habit("Stretch")).expect("insert habit");
        archive(&conn, habit.sid).expect("archive habit");
        assert!(
            get_by_sid(&conn, habit.sid)
                .expect("fetch archived habit")
                .expect("archived habit exists")
                .archived_at
                .is_some()
        );
        delete(&conn, habit.sid).expect("delete habit");
        assert!(
            get_by_sid(&conn, habit.sid)
                .expect("fetch deleted habit")
                .is_none()
        );
    }
}
