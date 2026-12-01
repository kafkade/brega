//! Repository functions for focus sessions.

use brega_core::domain::focus::{
    self, FocusCommand, FocusConfig, FocusError, FocusOutcome, FocusSession, FocusState,
    NewFocusSession,
};
use brega_core::domain::sid::SidKind;
use brega_core::domain::time_block::{BlockSource, NewTimeBlock};
use rusqlite::{Connection, Row, params};
use time::{OffsetDateTime, UtcOffset};
use uuid::Uuid;

use super::{
    format_timestamp, parse_optional_timestamp, parse_optional_uuid_blob, parse_timestamp,
    parse_u32, parse_uuid_blob, uuid_to_blob,
};
use crate::Error;
use crate::repo::sid_repo;

const SELECT_FOCUS_SESSION_SQL: &str = "SELECT id, sid, started_at, ended_at, task_id, project_id, planned_cycles, completed_cycles, state, config_snapshot, created_at, modified_at, phase_started_at, phase_elapsed_ms, paused_phase, clock_at FROM focus_sessions";

/// Insert a new focus session and return it.
///
/// # Errors
/// Returns [`crate::Error::InvalidState`] when the session configuration is invalid,
/// [`crate::Error::Sqlite`] on write failures, and [`crate::Error::Core`] when stored
/// timestamps or UUIDs cannot be decoded.
pub fn insert(conn: &Connection, new: &NewFocusSession) -> Result<FocusSession, Error> {
    insert_at(conn, new, OffsetDateTime::now_utc())
}

fn insert_at(
    conn: &Connection,
    new: &NewFocusSession,
    started_at: OffsetDateTime,
) -> Result<FocusSession, Error> {
    validate_new_session(new)?;

    let id = Uuid::now_v7();
    let sid = sid_repo::next_sid(conn, SidKind::Focus)?;
    let started_at_text = format_timestamp(started_at)?;
    let config_snapshot =
        serde_json::to_string(&new.config).map_err(|_| super::invalid_encoding())?;

    conn.execute(
        "INSERT INTO focus_sessions (
             id, sid, started_at, ended_at, task_id, project_id, planned_cycles,
             completed_cycles, state, config_snapshot, created_at, modified_at,
             phase_started_at, phase_elapsed_ms, paused_phase, clock_at
         )
         VALUES (?1, ?2, ?3, NULL, ?4, ?5, ?6, 0, ?7, ?8, ?9, ?10, ?3, 0, NULL, ?10)",
        params![
            uuid_to_blob(id),
            i64::from(sid),
            started_at_text,
            new.task_id.map(uuid_to_blob),
            new.project_id.map(uuid_to_blob),
            i64::from(new.planned_cycles),
            FocusState::Working.as_str(),
            config_snapshot,
            format_timestamp(started_at)?,
            format_timestamp(started_at)?,
        ],
    )?;

    get_by_sid(conn, sid)?.ok_or(Error::NotFound)
}

/// Fetch the most recently started non-terminal focus session, if any.
///
/// # Errors
/// Returns [`crate::Error::Sqlite`] on query failures and [`crate::Error::Core`]
/// if stored UUID or timestamp data is invalid.
pub fn get_active(conn: &Connection) -> Result<Option<FocusSession>, Error> {
    let sql = format!(
        "{SELECT_FOCUS_SESSION_SQL} WHERE state NOT IN ('aborted', 'completed') ORDER BY started_at DESC LIMIT 1"
    );
    let mut stmt = conn.prepare(&sql)?;
    let mut rows = stmt.query(params![])?;
    if let Some(row) = rows.next()? {
        return Ok(Some(read_focus_session_row(row)?));
    }
    Ok(None)
}

/// Fetch a focus session by SID.
///
/// # Errors
/// Returns [`crate::Error::Sqlite`] on query failures and [`crate::Error::Core`]
/// if stored UUID or timestamp data is invalid.
pub fn get_by_sid(conn: &Connection, sid: u32) -> Result<Option<FocusSession>, Error> {
    let sql = format!("{SELECT_FOCUS_SESSION_SQL} WHERE sid = ?1");
    let mut stmt = conn.prepare(&sql)?;
    let mut rows = stmt.query(params![i64::from(sid)])?;
    if let Some(row) = rows.next()? {
        return Ok(Some(read_focus_session_row(row)?));
    }
    Ok(None)
}

/// Start a focus session at `now`, stopping (and crediting) any running
/// timer and any other active focus session first, so one thing is tracked
/// at a time.
///
/// # Errors
/// Returns [`crate::Error::InvalidState`] when the configuration is invalid,
/// [`crate::Error::Sqlite`] on write failures, and [`crate::Error::Core`] when
/// stored data cannot be decoded.
pub fn start(
    conn: &Connection,
    new: &NewFocusSession,
    now: OffsetDateTime,
    offset: UtcOffset,
) -> Result<FocusSession, Error> {
    validate_new_session(new)?;
    super::in_savepoint(conn, || {
        super::time_block_repo::stop_all_running(conn, now)?;
        stop_active(conn, None, now, offset)?;
        insert_at(conn, new, now)
    })
}

/// Bring every active session up to `now` (see [`focus::reconcile`]),
/// crediting finished work, and return the most recent active one.
///
/// # Errors
/// Returns [`crate::Error::Sqlite`] on query or write failures and
/// [`crate::Error::Core`] if stored data is invalid.
pub fn reconcile_active(
    conn: &Connection,
    now: OffsetDateTime,
    offset: UtcOffset,
) -> Result<Option<FocusSession>, Error> {
    for sid in list_active(conn)?.into_iter().map(|s| s.sid) {
        super::in_savepoint(conn, || {
            let Some(session) = get_by_sid(conn, sid)? else {
                return Ok(());
            };
            commit(conn, focus::reconcile(&session, now), &session, now, offset).map(drop)
        })?;
    }
    get_active(conn)
}

/// Apply a command to session `sid` at `now`, crediting work time as time
/// blocks linked to its task and logging opted-in habits.
///
/// What happened before `now` (a work interval that ran out) is committed
/// first, even if the command then no longer fits, e.g. completing a cycle
/// that already completed on its own.
///
/// # Errors
/// Returns [`crate::Error::NotFound`] when the session does not exist,
/// [`crate::Error::InvalidState`] when the command doesn't fit the session,
/// and [`crate::Error::Core`] when stored data cannot be decoded.
pub fn apply(
    conn: &Connection,
    sid: u32,
    command: FocusCommand,
    now: OffsetDateTime,
    offset: UtcOffset,
) -> Result<FocusSession, Error> {
    // Two steps, each reading and writing in one savepoint: the
    // reconciliation stays even if the command then doesn't fit, and a change
    // committed by another connection in between is read, not overwritten.
    super::in_savepoint(conn, || {
        let existing = get_by_sid(conn, sid)?.ok_or(Error::NotFound)?;
        commit(
            conn,
            focus::reconcile(&existing, now),
            &existing,
            now,
            offset,
        )
    })?;
    super::in_savepoint(conn, || {
        let current = get_by_sid(conn, sid)?.ok_or(Error::NotFound)?;
        let outcome = focus::apply(&current, command, now).map_err(invalid)?;
        commit(conn, outcome, &current, now, offset)
    })
}

/// Stop every active session (only those on `task_id` when given) at `now`,
/// crediting work so far. Returns the stopped sessions.
///
/// # Errors
/// Returns [`crate::Error::Sqlite`] on write failures and
/// [`crate::Error::Core`] if stored data is invalid.
pub fn stop_active(
    conn: &Connection,
    task_id: Option<Uuid>,
    now: OffsetDateTime,
    offset: UtcOffset,
) -> Result<Vec<FocusSession>, Error> {
    super::in_savepoint(conn, || {
        let mut stopped = Vec::new();
        for session in list_active(conn)?
            .into_iter()
            .filter(|s| task_id.is_none_or(|t| s.task_id == Some(t)))
        {
            let reconciled = commit(conn, focus::reconcile(&session, now), &session, now, offset)?;
            if reconciled.state.is_terminal() {
                continue;
            }
            let outcome = focus::apply(&reconciled, FocusCommand::Stop, now).map_err(invalid)?;
            stopped.push(commit(conn, outcome, &reconciled, now, offset)?);
        }
        Ok(stopped)
    })
}

/// Complete the current work cycle now (see [`apply`]), in UTC.
///
/// # Errors
/// As [`apply`].
pub fn complete_cycle(conn: &Connection, sid: u32) -> Result<FocusSession, Error> {
    apply_now(conn, sid, FocusCommand::CompleteCycle)
}

/// Start the next work interval from a break (see [`apply`]), in UTC.
///
/// # Errors
/// As [`apply`].
pub fn start_work(conn: &Connection, sid: u32) -> Result<FocusSession, Error> {
    apply_now(conn, sid, FocusCommand::StartWork)
}

/// Pause the current phase (see [`apply`]), in UTC.
///
/// # Errors
/// As [`apply`].
pub fn pause(conn: &Connection, sid: u32) -> Result<FocusSession, Error> {
    apply_now(conn, sid, FocusCommand::Pause)
}

/// Resume the paused phase (see [`apply`]), in UTC.
///
/// # Errors
/// As [`apply`].
pub fn resume(conn: &Connection, sid: u32) -> Result<FocusSession, Error> {
    apply_now(conn, sid, FocusCommand::Resume)
}

/// End the session early (see [`apply`]), in UTC.
///
/// # Errors
/// As [`apply`].
pub fn abort(conn: &Connection, sid: u32) -> Result<FocusSession, Error> {
    apply_now(conn, sid, FocusCommand::Stop)
}

/// End the session as completed (see [`apply`]), in UTC.
///
/// # Errors
/// As [`apply`].
pub fn finish(conn: &Connection, sid: u32) -> Result<FocusSession, Error> {
    apply_now(conn, sid, FocusCommand::Finish)
}

fn apply_now(conn: &Connection, sid: u32, command: FocusCommand) -> Result<FocusSession, Error> {
    apply(
        conn,
        sid,
        command,
        OffsetDateTime::now_utc(),
        UtcOffset::UTC,
    )
}

const fn invalid(e: FocusError) -> Error {
    Error::InvalidState(match e {
        FocusError::NotWorking => "focus session is not currently working",
        FocusError::NotOnBreak => "focus session is not on a break",
        FocusError::CannotPause => "focus session cannot be paused",
        FocusError::NotPaused => "focus session is not paused",
        FocusError::Finished => "focus session is already finished",
    })
}

/// Persist a transition and its credit. A session the transition left
/// unchanged (nothing to reconcile) is not rewritten, so its `modified_at`
/// (the start of a legacy clock) stays put.
fn commit(
    conn: &Connection,
    outcome: FocusOutcome,
    before: &FocusSession,
    now: OffsetDateTime,
    offset: UtcOffset,
) -> Result<FocusSession, Error> {
    let FocusOutcome { session, credited } = outcome;
    let key = |s: &FocusSession| {
        (
            s.state,
            s.completed_cycles,
            s.ended_at,
            s.phase_started_at,
            s.phase_elapsed_ms,
            s.paused_phase,
            s.clock_at,
            s.modified_at,
        )
    };
    if credited.is_empty() && key(&session) == key(before) {
        return Ok(session);
    }
    persist(conn, &session)?;
    if !credited.is_empty() {
        let title = block_title(conn, &session)?;
        let block = NewTimeBlock {
            title,
            task_id: session.task_id,
            project_id: session.project_id,
            notes: None,
            source: BlockSource::Pomodoro,
        };
        for stretch in &credited {
            super::time_block_repo::insert_credited(
                conn,
                stretch.id,
                &block,
                stretch.start,
                stretch.end,
            )?;
        }
        let last = credited.iter().map(|c| c.end).max().unwrap_or(now);
        super::habit_repo::credit_focus(conn, last, offset)?;
    }
    get_by_sid(conn, session.sid)?.ok_or(Error::NotFound)
}

fn block_title(conn: &Connection, session: &FocusSession) -> Result<String, Error> {
    if let Some(task_id) = session.task_id
        && let Some(task) = super::task_repo::get_by_id(conn, task_id)?
    {
        return Ok(task.title);
    }
    Ok(String::from("Focus"))
}

fn persist(conn: &Connection, s: &FocusSession) -> Result<(), Error> {
    conn.execute(
        "UPDATE focus_sessions
         SET completed_cycles = ?1,
             state = ?2,
             ended_at = ?3,
             modified_at = ?4,
             phase_started_at = ?5,
             phase_elapsed_ms = ?6,
             paused_phase = ?7,
             clock_at = ?8
         WHERE sid = ?9",
        params![
            i64::from(s.completed_cycles),
            s.state.as_str(),
            s.ended_at.map(format_timestamp).transpose()?,
            format_timestamp(s.modified_at)?,
            s.phase_started_at.map(format_timestamp).transpose()?,
            i64::try_from(s.phase_elapsed_ms).unwrap_or(i64::MAX),
            s.paused_phase.map(|p| p.as_str()),
            s.clock_at.map(format_timestamp).transpose()?,
            i64::from(s.sid),
        ],
    )?;
    Ok(())
}

fn list_active(conn: &Connection) -> Result<Vec<FocusSession>, Error> {
    let sql = format!(
        "{SELECT_FOCUS_SESSION_SQL} WHERE state NOT IN ('aborted', 'completed') ORDER BY started_at"
    );
    let mut stmt = conn.prepare(&sql)?;
    let mut rows = stmt.query(params![])?;
    let mut out = Vec::new();
    while let Some(row) = rows.next()? {
        out.push(read_focus_session_row(row)?);
    }
    Ok(out)
}

/// List focus sessions whose `started_at` falls within `[from, to)`.
///
/// # Errors
/// Returns [`crate::Error::Sqlite`] on query failures and [`crate::Error::Core`]
/// if stored UUID or timestamp data is invalid.
pub fn list_range(conn: &Connection, from: &str, to: &str) -> Result<Vec<FocusSession>, Error> {
    let sql = format!(
        "{SELECT_FOCUS_SESSION_SQL} WHERE started_at >= ?1 AND started_at < ?2 ORDER BY started_at DESC"
    );
    let mut stmt = conn.prepare(&sql)?;
    let mut rows = stmt.query(params![from, to])?;
    let mut sessions = Vec::new();
    while let Some(row) = rows.next()? {
        sessions.push(read_focus_session_row(row)?);
    }
    Ok(sessions)
}

/// List focus sessions linked to a specific task, ordered by start
/// descending.
///
/// # Errors
/// Returns [`crate::Error::Sqlite`] on query failures.
pub fn list_for_task(conn: &Connection, task_id: Uuid) -> Result<Vec<FocusSession>, Error> {
    let sql = format!("{SELECT_FOCUS_SESSION_SQL} WHERE task_id = ?1 ORDER BY started_at DESC");
    let mut stmt = conn.prepare(&sql)?;
    let mut rows = stmt.query(params![uuid_to_blob(task_id)])?;
    let mut sessions = Vec::new();
    while let Some(row) = rows.next()? {
        sessions.push(read_focus_session_row(row)?);
    }
    Ok(sessions)
}

const fn validate_new_session(new: &NewFocusSession) -> Result<(), Error> {
    if new.planned_cycles == 0 {
        return Err(Error::InvalidState("focus planned cycles must be positive"));
    }
    if new.config.work_minutes == 0 {
        return Err(Error::InvalidState("focus work minutes must be positive"));
    }
    if new.config.cycles_before_long_break == 0 {
        return Err(Error::InvalidState(
            "focus cycles before long break must be positive",
        ));
    }
    Ok(())
}

fn read_focus_session_row(row: &Row<'_>) -> Result<FocusSession, Error> {
    let id_bytes: Vec<u8> = row.get("id")?;
    let sid_value: i64 = row.get("sid")?;
    let planned_cycles_raw: i64 = row.get("planned_cycles")?;
    let completed_cycles_raw: i64 = row.get("completed_cycles")?;
    let state_raw: String = row.get("state")?;
    let config_snapshot: String = row.get("config_snapshot")?;

    Ok(FocusSession {
        id: parse_uuid_blob(&id_bytes)?,
        sid: parse_u32(sid_value)?,
        started_at: parse_timestamp(&row.get::<_, String>("started_at")?)?,
        ended_at: parse_optional_timestamp(row.get::<_, Option<String>>("ended_at")?.as_deref())?,
        task_id: parse_optional_uuid_blob(row.get::<_, Option<Vec<u8>>>("task_id")?.as_deref())?,
        project_id: parse_optional_uuid_blob(
            row.get::<_, Option<Vec<u8>>>("project_id")?.as_deref(),
        )?,
        planned_cycles: parse_u32(planned_cycles_raw)?,
        completed_cycles: parse_u32(completed_cycles_raw)?,
        state: parse_focus_state(&state_raw)?,
        config: parse_focus_config(&config_snapshot)?,
        created_at: parse_timestamp(&row.get::<_, String>("created_at")?)?,
        modified_at: parse_timestamp(&row.get::<_, String>("modified_at")?)?,
        phase_started_at: parse_optional_timestamp(
            row.get::<_, Option<String>>("phase_started_at")?.as_deref(),
        )?,
        phase_elapsed_ms: u64::try_from(
            row.get::<_, Option<i64>>("phase_elapsed_ms")?.unwrap_or(0),
        )
        .map_err(|_| super::invalid_encoding())?,
        // Unknown values (a newer build's) read as no clock, i.e. stale.
        paused_phase: row
            .get::<_, Option<String>>("paused_phase")?
            .as_deref()
            .and_then(FocusState::from_str_opt),
        clock_at: parse_optional_timestamp(row.get::<_, Option<String>>("clock_at")?.as_deref())?,
    })
}

fn parse_focus_state(raw: &str) -> Result<FocusState, Error> {
    FocusState::from_str_opt(raw).ok_or_else(super::invalid_encoding)
}

fn parse_focus_config(raw: &str) -> Result<FocusConfig, Error> {
    serde_json::from_str(raw).map_err(|_| super::invalid_encoding())
}

#[cfg(test)]
mod tests {
    #![allow(clippy::expect_used, clippy::unwrap_used)]

    use brega_core::domain::focus::{FocusConfig, FocusState, NewFocusSession};
    use rusqlite::Connection;

    use crate::Error;

    use super::{
        abort, apply, complete_cycle, get_active, get_by_sid, insert, list_range, pause,
        reconcile_active, resume, start, start_work,
    };
    use crate::migrations;
    use crate::repo::{habit_repo, task_repo, time_block_repo};
    use brega_core::domain::focus::FocusCommand;
    use brega_core::domain::habit::{HabitDirection, NewHabit};
    use brega_core::domain::task::NewTask;
    use brega_core::domain::time_block::{BlockSource, NewTimeBlock, TimeBlock};
    use brega_core::domain::urgency::UrgencyConfig;
    use time::{Duration, OffsetDateTime, UtcOffset};
    use uuid::Uuid;

    const UTC: UtcOffset = UtcOffset::UTC;

    fn t0() -> OffsetDateTime {
        // Whole milliseconds, like stored timestamps after a round trip.
        OffsetDateTime::from_unix_timestamp(1_780_000_000).unwrap()
    }

    fn mins(m: i64) -> Duration {
        Duration::minutes(m)
    }

    fn add_task(conn: &Connection, title: &str) -> (u32, Uuid) {
        let task = task_repo::insert(
            conn,
            &NewTask {
                title: title.into(),
                ..NewTask::default()
            },
            &UrgencyConfig::default(),
        )
        .unwrap();
        (task.sid, task.id)
    }

    fn focus_on(task: Option<Uuid>) -> NewFocusSession {
        NewFocusSession {
            task_id: task,
            ..new_session(1, 4)
        }
    }

    fn pomodoro_blocks(conn: &Connection) -> Vec<TimeBlock> {
        time_block_repo::list(conn, true)
            .unwrap()
            .into_iter()
            .filter(|b| b.source == BlockSource::Pomodoro)
            .collect()
    }

    fn credited(conn: &Connection) -> Duration {
        pomodoro_blocks(conn)
            .iter()
            .filter_map(TimeBlock::duration)
            .sum()
    }

    fn add_habit(conn: &Connection, direction: HabitDirection) -> u32 {
        habit_repo::insert(
            conn,
            &NewHabit {
                title: "deep work".into(),
                identity: None,
                cue: None,
                craving: None,
                response: None,
                reward: None,
                direction,
                cadence: "\"daily\"".into(),
                minimum: "\"boolean\"".into(),
                stack_after: None,
                stack_delay_s: 0,
                area_id: None,
                project_id: None,
            },
        )
        .unwrap()
        .sid
    }

    #[test]
    fn work_that_ran_out_is_credited_once_at_its_deadline() {
        let conn = test_conn();
        let (_, task) = add_task(&conn, "write");
        let s = start(&conn, &focus_on(Some(task)), t0(), UTC).unwrap();
        assert_eq!(s.phase_ends_at(), Some(t0() + mins(25)));

        // The app comes back hours later, twice.
        let done = reconcile_active(&conn, t0() + Duration::hours(3), UTC).unwrap();
        assert!(done.is_none(), "the only interval completed the session");
        reconcile_active(&conn, t0() + Duration::hours(4), UTC).unwrap();

        let blocks = pomodoro_blocks(&conn);
        assert_eq!(blocks.len(), 1);
        assert_eq!(blocks[0].start_ts, t0());
        assert_eq!(blocks[0].end_ts, Some(t0() + mins(25)));
        assert_eq!(blocks[0].task_id, Some(task));
        assert_eq!(blocks[0].title, "write");
        let s = get_by_sid(&conn, s.sid).unwrap().unwrap();
        assert_eq!(s.state, FocusState::Completed);
        assert_eq!(s.ended_at, Some(t0() + mins(25)));
    }

    #[test]
    fn pause_resume_and_stop_credit_actual_focus_time() {
        let conn = test_conn();
        let s = start(&conn, &focus_on(None), t0(), UTC).unwrap();
        apply(&conn, s.sid, FocusCommand::Pause, t0() + mins(7), UTC).unwrap();
        apply(&conn, s.sid, FocusCommand::Resume, t0() + mins(50), UTC).unwrap();
        let s = apply(&conn, s.sid, FocusCommand::Stop, t0() + mins(53), UTC).unwrap();
        assert_eq!(s.state, FocusState::Aborted);
        assert_eq!(credited(&conn), mins(10));
        assert_eq!(pomodoro_blocks(&conn).len(), 2);
    }

    #[test]
    fn a_stale_command_still_commits_what_happened_before_it() {
        let conn = test_conn();
        let s = start(&conn, &focus_on(None), t0(), UTC).unwrap();
        let late = apply(
            &conn,
            s.sid,
            FocusCommand::CompleteCycle,
            t0() + mins(30),
            UTC,
        );
        assert!(matches!(late, Err(Error::InvalidState(_))));
        assert_eq!(credited(&conn), mins(25));
        assert!(get_active(&conn).unwrap().is_none());
    }

    #[test]
    fn focus_and_timers_never_run_together() {
        let conn = test_conn();
        let timer = time_block_repo::insert(
            &conn,
            &NewTimeBlock {
                title: "email".into(),
                task_id: None,
                project_id: None,
                notes: None,
                source: BlockSource::Timer,
            },
        )
        .unwrap();
        let first = start(&conn, &focus_on(None), timer.start_ts + mins(1), UTC).unwrap();
        assert!(
            time_block_repo::get_current(&conn).unwrap().is_none(),
            "focus stopped the timer"
        );

        let second = start(&conn, &focus_on(None), timer.start_ts + mins(3), UTC).unwrap();
        let first = get_by_sid(&conn, first.sid).unwrap().unwrap();
        assert_eq!(
            first.state,
            FocusState::Aborted,
            "one focus session at a time"
        );
        assert_eq!(credited(&conn), mins(2));

        time_block_repo::start(
            &conn,
            &NewTimeBlock {
                title: "call".into(),
                task_id: None,
                project_id: None,
                notes: None,
                source: BlockSource::Timer,
            },
            UTC,
        )
        .unwrap();
        let second = get_by_sid(&conn, second.sid).unwrap().unwrap();
        assert_eq!(second.state, FocusState::Aborted, "a timer stopped focus");
    }

    #[test]
    fn completing_a_task_stops_only_its_timer_and_focus() {
        let conn = test_conn();
        let (sid, task) = add_task(&conn, "write");
        let (_, other) = add_task(&conn, "read");
        let session = start(
            &conn,
            &focus_on(Some(task)),
            OffsetDateTime::now_utc() - mins(5),
            UTC,
        )
        .unwrap();
        // A timer on another task, as if synced from another device.
        let other_timer = time_block_repo::insert(
            &conn,
            &NewTimeBlock {
                title: "read".into(),
                task_id: Some(other),
                project_id: None,
                notes: None,
                source: BlockSource::Timer,
            },
        )
        .unwrap();

        task_repo::complete(&conn, sid, &UrgencyConfig::default(), UTC).unwrap();

        let session = get_by_sid(&conn, session.sid).unwrap().unwrap();
        assert_eq!(session.state, FocusState::Aborted);
        assert!(credited(&conn) >= mins(5));
        let other_timer = time_block_repo::get_by_sid(&conn, other_timer.sid)
            .unwrap()
            .unwrap();
        assert!(other_timer.is_running());
    }

    #[test]
    fn focus_logs_opted_in_build_habits_once_a_day() {
        let conn = test_conn();
        let opted = add_habit(&conn, HabitDirection::Build);
        let not_opted = add_habit(&conn, HabitDirection::Build);
        let breaking = add_habit(&conn, HabitDirection::Break);
        habit_repo::set_focus_credit(&conn, opted, true).unwrap();
        assert!(habit_repo::set_focus_credit(&conn, breaking, true).is_err());

        // Two short sessions the same day: one credit.
        for start_at in [t0(), t0() + Duration::hours(1)] {
            let s = start(&conn, &focus_on(None), start_at, UTC).unwrap();
            apply(&conn, s.sid, FocusCommand::Stop, start_at + mins(2), UTC).unwrap();
        }
        let entries = habit_repo::get_entries(&conn, opted).unwrap();
        assert_eq!(entries.len(), 1);
        assert_eq!(entries[0].occurred_at, t0() + mins(2));
        assert_eq!(entries[0].source, "timer");
        assert_eq!(habit_repo::get_by_sid(&conn, opted).unwrap().unwrap().xp, 1);
        assert!(
            habit_repo::get_entries(&conn, not_opted)
                .unwrap()
                .is_empty()
        );
        assert!(habit_repo::get_entries(&conn, breaking).unwrap().is_empty());

        // The next day counts again.
        let next = t0() + Duration::days(1);
        let s = start(&conn, &focus_on(None), next, UTC).unwrap();
        apply(&conn, s.sid, FocusCommand::Stop, next + mins(1), UTC).unwrap();
        assert_eq!(habit_repo::get_entries(&conn, opted).unwrap().len(), 2);
    }

    #[test]
    fn habit_credit_uses_the_local_day_and_skips_a_day_already_logged() {
        let conn = test_conn();
        let habit = add_habit(&conn, HabitDirection::Build);
        habit_repo::set_focus_credit(&conn, habit, true).unwrap();
        let tokyo = UtcOffset::from_hms(9, 0, 0).unwrap();
        // 23:00 UTC and 00:00 UTC the next day: two UTC days, one Tokyo day.
        let late = t0().replace_time(time::macros::time!(23:00));
        for at in [late, late + Duration::hours(1)] {
            let s = start(&conn, &focus_on(None), at, tokyo).unwrap();
            apply(&conn, s.sid, FocusCommand::Stop, at + mins(1), tokyo).unwrap();
        }
        assert_eq!(habit_repo::get_entries(&conn, habit).unwrap().len(), 1);

        // Logged by hand today: focus adds nothing.
        let manual = add_habit(&conn, HabitDirection::Build);
        habit_repo::set_focus_credit(&conn, manual, true).unwrap();
        habit_repo::log_entry(&conn, manual, "true", None, false).unwrap();
        let now = OffsetDateTime::now_utc();
        let s = start(&conn, &focus_on(None), now - mins(1), UTC).unwrap();
        apply(&conn, s.sid, FocusCommand::Stop, now, UTC).unwrap();
        assert_eq!(habit_repo::get_entries(&conn, manual).unwrap().len(), 1);
    }

    fn test_conn() -> Connection {
        let mut conn = Connection::open_in_memory().expect("open in-memory db");
        conn.execute_batch("PRAGMA foreign_keys = ON;")
            .expect("enable foreign keys");
        migrations::migrate(&mut conn).expect("migrate");
        conn
    }

    fn new_session(planned_cycles: u32, cycles_before_long_break: u32) -> NewFocusSession {
        NewFocusSession {
            task_id: None,
            project_id: None,
            planned_cycles,
            config: FocusConfig {
                work_minutes: 25,
                short_break_minutes: 5,
                long_break_minutes: 15,
                cycles_before_long_break,
            },
        }
    }

    #[test]
    fn insert_and_get_active_roundtrip() {
        let conn = test_conn();
        let session = insert(&conn, &new_session(2, 2)).expect("insert focus session");

        assert_eq!(session.state, FocusState::Working);
        assert_eq!(session.completed_cycles, 0);
        assert_eq!(
            get_active(&conn).expect("get active").unwrap().sid,
            session.sid
        );
    }

    #[test]
    fn complete_cycle_transitions_breaks_and_completion() {
        let conn = test_conn();
        let session = insert(&conn, &new_session(3, 2)).expect("insert focus session");

        let session = complete_cycle(&conn, session.sid).expect("complete first cycle");
        assert_eq!(session.completed_cycles, 1);
        assert_eq!(session.state, FocusState::ShortBreak);

        let session = start_work(&conn, session.sid).expect("start second cycle");
        assert_eq!(session.state, FocusState::Working);

        let session = complete_cycle(&conn, session.sid).expect("complete second cycle");
        assert_eq!(session.completed_cycles, 2);
        assert_eq!(session.state, FocusState::LongBreak);

        let session = start_work(&conn, session.sid).expect("start third cycle");
        let session = complete_cycle(&conn, session.sid).expect("complete third cycle");
        assert_eq!(session.completed_cycles, 3);
        assert_eq!(session.state, FocusState::Completed);
        assert!(session.ended_at.is_some());
    }

    #[test]
    fn pause_resume_abort_and_list_range_work() {
        let conn = test_conn();
        let session = insert(&conn, &new_session(2, 2)).expect("insert focus session");

        let session = pause(&conn, session.sid).expect("pause");
        assert_eq!(session.state, FocusState::Paused);
        let session = resume(&conn, session.sid).expect("resume");
        assert_eq!(session.state, FocusState::Working);
        let session = abort(&conn, session.sid).expect("abort");
        assert_eq!(session.state, FocusState::Aborted);
        assert!(get_active(&conn).expect("get active").is_none());

        let sessions =
            list_range(&conn, "2000-01-01T00:00:00Z", "2100-01-01T00:00:00Z").expect("list range");
        assert_eq!(sessions.len(), 1);
        assert_eq!(sessions[0].sid, session.sid);
    }
}
