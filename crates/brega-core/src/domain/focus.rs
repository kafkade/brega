//! Focus (Pomodoro) session domain model per architecture §2.4, with the
//! phase clock and transitions (R-03, R-05).
//!
//! Pure, no I/O: every transition takes `now` from the caller.
//!
//! **Phase clock.** A session is in a phase (work interval, short or long
//! break) or paused within one. The clock stores when the current running
//! stretch of the phase began and how much of the phase elapsed before it
//! (earlier stretches, split by pauses). From that, the countdown is derived
//! at any instant, so it survives the app being suspended or killed.
//!
//! **Reconciliation.** Before any command, and whenever the app comes back,
//! [`reconcile`] applies what happened meanwhile: a work interval whose
//! deadline passed completes *at its deadline* and its break starts then.
//! Breaks never end on their own; when one runs out the session waits for
//! the next interval to be started.
//!
//! **Credit.** Only running work time is focus time. Each stretch of it
//! (work start or resume, to pause, completion, or stop) is returned as a
//! [`WorkStretch`] to log as a time block, so the logged time equals the
//! actual focus time. Stretch ids are derived from the session and the
//! stretch's position in it, so two devices reconciling the same synced
//! session log the same block.
//!
//! Wall-clock time is used throughout: changing the device clock during a
//! session shifts the credited time by the same amount.

use serde::{Deserialize, Serialize};
use time::{Duration, OffsetDateTime};
use uuid::Uuid;

/// Focus session state.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum FocusState {
    /// The session is in a work interval.
    Working,
    /// The session is in a short break interval.
    ShortBreak,
    /// The session is in a long break interval.
    LongBreak,
    /// The session is paused.
    Paused,
    /// The session ended early.
    Aborted,
    /// The session completed all planned cycles.
    Completed,
}

impl FocusState {
    /// Canonical storage representation.
    #[must_use]
    pub const fn as_str(&self) -> &'static str {
        match self {
            Self::Working => "working",
            Self::ShortBreak => "short_break",
            Self::LongBreak => "long_break",
            Self::Paused => "paused",
            Self::Aborted => "aborted",
            Self::Completed => "completed",
        }
    }

    /// Parse from the canonical storage representation.
    #[must_use]
    pub fn from_str_opt(s: &str) -> Option<Self> {
        Some(match s {
            "working" => Self::Working,
            "short_break" => Self::ShortBreak,
            "long_break" => Self::LongBreak,
            "paused" => Self::Paused,
            "aborted" => Self::Aborted,
            "completed" => Self::Completed,
            _ => return None,
        })
    }

    /// Whether this state is terminal.
    #[must_use]
    pub const fn is_terminal(&self) -> bool {
        matches!(self, Self::Aborted | Self::Completed)
    }
}

/// Focus session configuration snapshot.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct FocusConfig {
    /// Length of each work interval in minutes.
    pub work_minutes: u32,
    /// Length of each short break in minutes.
    pub short_break_minutes: u32,
    /// Length of each long break in minutes.
    pub long_break_minutes: u32,
    /// Number of completed work cycles before a long break.
    pub cycles_before_long_break: u32,
}

impl Default for FocusConfig {
    fn default() -> Self {
        Self {
            work_minutes: 25,
            short_break_minutes: 5,
            long_break_minutes: 15,
            cycles_before_long_break: 4,
        }
    }
}

/// A focus (Pomodoro) session.
#[derive(Clone, Debug)]
pub struct FocusSession {
    /// Globally unique identifier (`UUIDv7`).
    pub id: Uuid,
    /// Short workspace-local identifier for CLI ergonomics.
    pub sid: u32,
    /// When the session started.
    pub started_at: OffsetDateTime,
    /// When the session ended, if terminal.
    pub ended_at: Option<OffsetDateTime>,
    /// Linked task identifier, if any.
    pub task_id: Option<Uuid>,
    /// Linked project identifier, if any.
    pub project_id: Option<Uuid>,
    /// Total number of planned work cycles.
    pub planned_cycles: u32,
    /// Number of completed work cycles.
    pub completed_cycles: u32,
    /// Current lifecycle state.
    pub state: FocusState,
    /// Configuration snapshot captured at session start.
    pub config: FocusConfig,
    /// When the session row was created.
    pub created_at: OffsetDateTime,
    /// When the session row was last modified.
    pub modified_at: OffsetDateTime,
    /// Phase clock: start of the current running stretch of the phase;
    /// `None` while paused or finished.
    pub phase_started_at: Option<OffsetDateTime>,
    /// Phase clock: milliseconds of the phase that elapsed before the
    /// current stretch.
    pub phase_elapsed_ms: u64,
    /// The phase a paused session returns to.
    pub paused_phase: Option<FocusState>,
    /// The `modified_at` the phase clock was written with. Any change by a
    /// build that doesn't know the clock (e.g. an older device pausing)
    /// moves `modified_at` past it, and the clock is then ignored as stale.
    pub clock_at: Option<OffsetDateTime>,
}

/// Input for creating a new focus session.
#[derive(Clone, Debug)]
pub struct NewFocusSession {
    /// Linked task identifier, if any.
    pub task_id: Option<Uuid>,
    /// Linked project identifier, if any.
    pub project_id: Option<Uuid>,
    /// Total number of planned work cycles.
    pub planned_cycles: u32,
    /// Configuration snapshot captured at session start.
    pub config: FocusConfig,
}

/// A user action on a focus session.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum FocusCommand {
    /// Finish the current work interval now, before its deadline.
    CompleteCycle,
    /// Start the next work interval from a break (skipping what is left).
    StartWork,
    /// Pause the current phase.
    Pause,
    /// Resume the paused phase.
    Resume,
    /// End the session early (aborted).
    Stop,
    /// End the session and mark it completed.
    Finish,
}

/// Why a command was rejected.
#[derive(Clone, Copy, Debug, PartialEq, Eq, thiserror::Error)]
pub enum FocusError {
    /// The session is not in a work interval.
    #[error("focus session is not in a work interval")]
    NotWorking,
    /// The session is not on a break.
    #[error("focus session is not on a break")]
    NotOnBreak,
    /// The session cannot be paused (already paused or finished).
    #[error("focus session cannot be paused")]
    CannotPause,
    /// The session is not paused.
    #[error("focus session is not paused")]
    NotPaused,
    /// The session already finished.
    #[error("focus session already finished")]
    Finished,
}

/// One stretch of running work time, to log as a time block.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct WorkStretch {
    /// Deterministic id for the logged block.
    pub id: Uuid,
    /// Stretch start.
    pub start: OffsetDateTime,
    /// Stretch end (after `start`).
    pub end: OffsetDateTime,
}

impl WorkStretch {
    /// Length of the stretch.
    #[must_use]
    pub fn duration(&self) -> Duration {
        self.end - self.start
    }
}

/// Result of a transition: the new session and the work time to credit.
#[derive(Clone, Debug)]
pub struct FocusOutcome {
    /// The session after the transition (`modified_at` is the transition's
    /// `now` when it changed anything).
    pub session: FocusSession,
    /// Work stretches that ended, oldest first.
    pub credited: Vec<WorkStretch>,
}

/// The phase clock, normalized (stale or legacy clocks resolved).
#[derive(Clone, Copy, Debug)]
struct Clock {
    started: Option<OffsetDateTime>,
    elapsed: Duration,
    paused_phase: Option<FocusState>,
}

impl FocusSession {
    fn clock(&self) -> Clock {
        if self.clock_at == Some(self.modified_at) {
            return Clock {
                started: self.phase_started_at,
                elapsed: Duration::milliseconds(
                    i64::try_from(self.phase_elapsed_ms).unwrap_or(i64::MAX),
                ),
                paused_phase: self.paused_phase,
            };
        }
        // Written by a build without the phase clock: assume the phase began
        // at the last change; a paused one resumes into a work interval.
        let running = matches!(
            self.state,
            FocusState::Working | FocusState::ShortBreak | FocusState::LongBreak
        );
        Clock {
            started: running.then_some(self.modified_at),
            elapsed: Duration::ZERO,
            paused_phase: None,
        }
    }

    /// The phase the session is in, or returns to when paused.
    #[must_use]
    pub fn phase(&self) -> Option<FocusState> {
        match self.state {
            FocusState::Paused => Some(self.clock().paused_phase.unwrap_or(FocusState::Working)),
            FocusState::Aborted | FocusState::Completed => None,
            s => Some(s),
        }
    }

    /// Full length of the current phase.
    #[must_use]
    pub fn phase_length(&self) -> Option<Duration> {
        let minutes = match self.phase()? {
            FocusState::Working => self.config.work_minutes,
            FocusState::ShortBreak => self.config.short_break_minutes,
            FocusState::LongBreak => self.config.long_break_minutes,
            _ => return None,
        };
        Some(Duration::minutes(i64::from(minutes)))
    }

    /// Whether the phase clock is running (not paused or finished).
    #[must_use]
    pub fn is_running(&self) -> bool {
        self.clock().started.is_some() && !self.state.is_terminal()
    }

    /// Time spent in the current phase as of `now`.
    #[must_use]
    pub fn phase_elapsed_at(&self, now: OffsetDateTime) -> Duration {
        let clock = self.clock();
        let running = clock
            .started
            .map_or(Duration::ZERO, |s| (now - s).max(Duration::ZERO));
        clock.elapsed + running
    }

    /// When the running phase reaches its full length.
    #[must_use]
    pub fn phase_ends_at(&self) -> Option<OffsetDateTime> {
        let clock = self.clock();
        let started = clock.started?;
        let left = (self.phase_length()? - clock.elapsed).max(Duration::ZERO);
        Some(started + left)
    }

    /// Time left in the current phase as of `now`, never negative.
    #[must_use]
    pub fn remaining_at(&self, now: OffsetDateTime) -> Option<Duration> {
        Some((self.phase_length()? - self.phase_elapsed_at(now)).max(Duration::ZERO))
    }

    fn set_clock(
        &mut self,
        started: Option<OffsetDateTime>,
        elapsed: Duration,
        paused: Option<FocusState>,
    ) {
        self.phase_started_at = started;
        self.phase_elapsed_ms = u64::try_from(elapsed.whole_milliseconds()).unwrap_or(0);
        self.paused_phase = paused;
    }

    /// Record that the session changed at `now`, with a current clock.
    const fn stamp(&mut self, now: OffsetDateTime) {
        self.modified_at = now;
        self.clock_at = Some(now);
    }

    fn finish_at(&mut self, state: FocusState, at: OffsetDateTime) {
        self.state = state;
        self.ended_at = Some(at);
        self.set_clock(None, Duration::ZERO, None);
    }

    /// End the running work stretch at `end`, if the session is working.
    fn end_work_stretch(&self, end: OffsetDateTime) -> Option<WorkStretch> {
        if self.state != FocusState::Working {
            return None;
        }
        let clock = self.clock();
        let start = clock.started?.min(end);
        (end > start).then(|| WorkStretch {
            id: stretch_id(self.id, self.completed_cycles, clock.elapsed),
            start,
            end,
        })
    }

    /// Count a finished work interval and move to the next phase at `at`.
    fn complete_interval(&mut self, at: OffsetDateTime) {
        self.completed_cycles = self.completed_cycles.saturating_add(1);
        if self.completed_cycles >= self.planned_cycles {
            self.finish_at(FocusState::Completed, at);
        } else {
            self.state = if self
                .completed_cycles
                .is_multiple_of(self.config.cycles_before_long_break.max(1))
            {
                FocusState::LongBreak
            } else {
                FocusState::ShortBreak
            };
            self.set_clock(Some(at), Duration::ZERO, None);
        }
    }
}

/// Block id for the work stretch that began after `elapsed` of interval
/// `completed_cycles + 1` of session `session`.
fn stretch_id(session: Uuid, completed_cycles: u32, elapsed: Duration) -> Uuid {
    let mut name = Vec::with_capacity(28);
    name.extend_from_slice(session.as_bytes());
    name.extend_from_slice(&completed_cycles.to_be_bytes());
    name.extend_from_slice(&elapsed.whole_milliseconds().to_be_bytes()[8..]);
    Uuid::new_v5(&FOCUS_NAMESPACE, &name)
}

/// Namespace for ids derived from focus sessions.
pub const FOCUS_NAMESPACE: Uuid = Uuid::from_u128(0x6d1f_3b52_8c0e_4f7a_9a41_b0c2_5e8d_7f13);

/// Apply what happened up to `now`.
///
/// A work interval whose deadline passed completes at that deadline,
/// crediting it, and its break starts then. Idempotent: reconciling twice at the same `now` changes nothing more.
#[must_use]
pub fn reconcile(session: &FocusSession, now: OffsetDateTime) -> FocusOutcome {
    let mut s = session.clone();
    let mut credited = Vec::new();
    if s.state == FocusState::Working
        && let Some(deadline) = s.phase_ends_at()
        && deadline <= now
    {
        credited.extend(s.end_work_stretch(deadline));
        s.complete_interval(deadline);
        s.stamp(now);
    }
    FocusOutcome {
        session: s,
        credited,
    }
}

/// Reconcile at `now`, then apply `command` at `now`.
///
/// # Errors
/// A [`FocusError`] when the command doesn't fit the reconciled state (e.g.
/// completing a cycle that already ended on its own). Callers that must keep
/// the reconciliation should persist [`reconcile`] first.
pub fn apply(
    session: &FocusSession,
    command: FocusCommand,
    now: OffsetDateTime,
) -> Result<FocusOutcome, FocusError> {
    let FocusOutcome {
        session: mut s,
        mut credited,
    } = reconcile(session, now);
    if s.state.is_terminal() {
        return Err(FocusError::Finished);
    }
    match command {
        FocusCommand::CompleteCycle => {
            if s.state != FocusState::Working {
                return Err(FocusError::NotWorking);
            }
            credited.extend(s.end_work_stretch(now));
            s.complete_interval(now);
        }
        FocusCommand::StartWork => {
            let on_break = matches!(s.state, FocusState::ShortBreak | FocusState::LongBreak)
                || (s.state == FocusState::Paused
                    && matches!(
                        s.phase(),
                        Some(FocusState::ShortBreak | FocusState::LongBreak)
                    ));
            if !on_break {
                return Err(FocusError::NotOnBreak);
            }
            s.state = FocusState::Working;
            s.set_clock(Some(now), Duration::ZERO, None);
        }
        FocusCommand::Pause => {
            if s.state == FocusState::Paused {
                return Err(FocusError::CannotPause);
            }
            credited.extend(s.end_work_stretch(now));
            let phase = s.state;
            let elapsed = s.phase_elapsed_at(now);
            s.state = FocusState::Paused;
            s.set_clock(None, elapsed, Some(phase));
        }
        FocusCommand::Resume => {
            if s.state != FocusState::Paused {
                return Err(FocusError::NotPaused);
            }
            let clock = s.clock();
            s.state = clock.paused_phase.unwrap_or(FocusState::Working);
            s.set_clock(Some(now), clock.elapsed, None);
        }
        FocusCommand::Stop | FocusCommand::Finish => {
            credited.extend(s.end_work_stretch(now));
            let state = if command == FocusCommand::Stop {
                FocusState::Aborted
            } else {
                FocusState::Completed
            };
            s.finish_at(state, now);
        }
    }
    s.stamp(now);
    Ok(FocusOutcome {
        session: s,
        credited,
    })
}

#[cfg(test)]
mod tests {
    #![allow(clippy::unwrap_used)]

    use super::*;
    use proptest::prelude::*;
    use time::macros::datetime;

    const T0: OffsetDateTime = datetime!(2026-06-01 9:00 UTC);

    fn mins(m: i64) -> Duration {
        Duration::minutes(m)
    }

    /// A session started at `T0`: 25-minute work, 5/15-minute breaks.
    fn session(planned_cycles: u32) -> FocusSession {
        FocusSession {
            id: Uuid::now_v7(),
            sid: 1,
            started_at: T0,
            ended_at: None,
            task_id: None,
            project_id: None,
            planned_cycles,
            completed_cycles: 0,
            state: FocusState::Working,
            config: FocusConfig::default(),
            created_at: T0,
            modified_at: T0,
            phase_started_at: Some(T0),
            phase_elapsed_ms: 0,
            paused_phase: None,
            clock_at: Some(T0),
        }
    }

    fn total(stretches: &[WorkStretch]) -> Duration {
        stretches.iter().map(WorkStretch::duration).sum()
    }

    /// Apply `command` and return the new session plus what it credited.
    fn step(
        s: &FocusSession,
        command: FocusCommand,
        at: OffsetDateTime,
    ) -> (FocusSession, Vec<WorkStretch>) {
        let out = apply(s, command, at).unwrap();
        (out.session, out.credited)
    }

    #[test]
    fn countdown_runs_from_the_phase_clock() {
        let s = session(1);
        assert_eq!(s.phase_ends_at(), Some(T0 + mins(25)));
        assert_eq!(s.remaining_at(T0 + mins(10)), Some(mins(15)));
        assert_eq!(s.remaining_at(T0 + mins(90)), Some(Duration::ZERO));
        assert_eq!(s.remaining_at(T0 - mins(5)), Some(mins(25)), "clock skew");
    }

    #[test]
    fn late_reconcile_credits_exactly_the_interval_and_starts_the_break_at_its_end() {
        let s = session(2);
        // The app comes back three hours later.
        let out = reconcile(&s, T0 + Duration::hours(3));
        assert_eq!(out.credited.len(), 1);
        assert_eq!(out.credited[0].start, T0);
        assert_eq!(out.credited[0].end, T0 + mins(25));
        let s = out.session;
        assert_eq!(s.state, FocusState::ShortBreak);
        assert_eq!(s.completed_cycles, 1);
        assert_eq!(s.phase_ends_at(), Some(T0 + mins(30)));
        // Breaks don't end on their own; a second reconcile changes nothing.
        let again = reconcile(&s, T0 + Duration::hours(4));
        assert!(again.credited.is_empty());
        assert_eq!(again.session.state, FocusState::ShortBreak);
        assert_eq!(
            again.session.remaining_at(T0 + Duration::hours(4)),
            Some(Duration::ZERO)
        );
    }

    #[test]
    fn last_interval_completes_the_session_at_its_deadline() {
        let out = reconcile(&session(1), T0 + Duration::hours(1));
        assert_eq!(out.session.state, FocusState::Completed);
        assert_eq!(out.session.ended_at, Some(T0 + mins(25)));
        assert!(out.session.phase_ends_at().is_none());
        assert_eq!(total(&out.credited), mins(25));
    }

    #[test]
    fn pausing_splits_credit_and_keeps_the_remaining_time() {
        let s = session(1);
        let (s, first) = step(&s, FocusCommand::Pause, T0 + mins(10));
        assert_eq!(total(&first), mins(10));
        assert_eq!(s.state, FocusState::Paused);
        assert_eq!(
            s.remaining_at(T0 + Duration::hours(2)),
            Some(mins(15)),
            "frozen while paused"
        );
        // Pausing far past the old deadline didn't complete anything.
        assert!(reconcile(&s, T0 + Duration::hours(2)).credited.is_empty());

        let resumed_at = T0 + Duration::hours(2);
        let (s, none) = step(&s, FocusCommand::Resume, resumed_at);
        assert!(none.is_empty());
        assert_eq!(s.state, FocusState::Working);
        assert_eq!(s.phase_ends_at(), Some(resumed_at + mins(15)));

        let out = reconcile(&s, resumed_at + Duration::hours(1));
        assert_eq!(out.credited[0].start, resumed_at);
        assert_eq!(total(&first) + total(&out.credited), mins(25));
        assert_ne!(first[0].id, out.credited[0].id);
    }

    #[test]
    fn pausing_a_break_resumes_the_break_without_credit() {
        let s = reconcile(&session(2), T0 + mins(25)).session;
        let (s, credit) = step(&s, FocusCommand::Pause, T0 + mins(27));
        assert!(credit.is_empty());
        assert_eq!(s.phase(), Some(FocusState::ShortBreak));
        let (s, _) = step(&s, FocusCommand::Resume, T0 + mins(40));
        assert_eq!(s.state, FocusState::ShortBreak);
        assert_eq!(s.remaining_at(T0 + mins(40)), Some(mins(3)));
    }

    #[test]
    fn early_completion_and_stop_credit_actual_time() {
        let (s, credit) = step(&session(2), FocusCommand::CompleteCycle, T0 + mins(20));
        assert_eq!(total(&credit), mins(20));
        assert_eq!(s.state, FocusState::ShortBreak);
        let (s, _) = step(&s, FocusCommand::StartWork, T0 + mins(21));
        let (s, credit) = step(&s, FocusCommand::Stop, T0 + mins(28));
        assert_eq!(total(&credit), mins(7));
        assert_eq!(s.state, FocusState::Aborted);
        assert_eq!(s.ended_at, Some(T0 + mins(28)));
        assert_eq!(
            apply(&s, FocusCommand::Resume, T0 + mins(29)).unwrap_err(),
            FocusError::Finished
        );
    }

    #[test]
    fn a_command_after_the_deadline_applies_to_the_reconciled_state() {
        let s = session(2);
        assert_eq!(
            apply(&s, FocusCommand::CompleteCycle, T0 + mins(26)).unwrap_err(),
            FocusError::NotWorking,
            "the interval already ended on its own"
        );
        let (s, credit) = step(&s, FocusCommand::Stop, T0 + mins(26));
        assert_eq!(total(&credit), mins(25), "never more than the interval");
        assert_eq!(s.state, FocusState::Aborted);
    }

    #[test]
    fn stale_clock_from_an_older_build_is_ignored() {
        // An older build paused and resumed without touching the clock: the
        // state is back to Working, but the clock no longer applies.
        let mut s = session(1);
        s.modified_at = T0 + mins(40);
        assert_eq!(
            s.phase_ends_at(),
            Some(T0 + mins(65)),
            "phase restarts at the last change"
        );
        assert!(
            reconcile(&s, T0 + mins(30)).credited.is_empty(),
            "no credit for the paused gap"
        );

        let mut s = session(1);
        // An older build paused the session without touching the clock.
        s.state = FocusState::Paused;
        s.modified_at = T0 + mins(5);
        assert_eq!(s.phase(), Some(FocusState::Working));
        let (s, credit) = step(&s, FocusCommand::Resume, T0 + mins(30));
        assert!(credit.is_empty());
        assert_eq!(s.phase_ends_at(), Some(T0 + mins(55)));

        // Running legacy row: the phase began at its last change.
        let mut legacy = session(1);
        legacy.clock_at = None;
        legacy.phase_started_at = None;
        legacy.modified_at = T0 + mins(1);
        assert_eq!(legacy.phase_ends_at(), Some(T0 + mins(26)));
    }

    #[test]
    fn stretch_ids_are_deterministic() {
        let s = session(1);
        let a = reconcile(&s, T0 + Duration::hours(1)).credited[0].id;
        let b = reconcile(&s, T0 + Duration::hours(5)).credited[0].id;
        assert_eq!(a, b, "two devices reconciling the same session agree");
    }

    proptest! {
        /// Any command sequence credits non-overlapping stretches, at most
        /// one interval length per completed or current interval, and only
        /// within the session.
        #[test]
        fn credit_never_overlaps_or_exceeds_the_intervals(
            steps in proptest::collection::vec((0u8..6, 0i64..(40 * 60)), 0..30),
        ) {
            let mut s = session(3);
            let mut at = T0;
            let mut credited = Vec::new();
            for (cmd, gap) in steps {
                at += Duration::seconds(gap);
                let command = [
                    FocusCommand::CompleteCycle,
                    FocusCommand::StartWork,
                    FocusCommand::Pause,
                    FocusCommand::Resume,
                    FocusCommand::Stop,
                    FocusCommand::Pause,
                ][usize::from(cmd)];
                let out = reconcile(&s, at);
                credited.extend(out.credited);
                s = out.session;
                if let Ok(out) = apply(&s, command, at) {
                    credited.extend(out.credited);
                    s = out.session;
                }
            }
            credited.extend(reconcile(&s, at + Duration::days(1)).credited);
            for pair in credited.windows(2) {
                prop_assert!(pair[0].end <= pair[1].start);
            }
            for c in &credited {
                prop_assert!(c.start >= T0 && c.end > c.start);
            }
            let intervals = i64::from(s.completed_cycles) + 1;
            prop_assert!(total(&credited) <= mins(25 * intervals));
            let ids: std::collections::HashSet<_> = credited.iter().map(|c| c.id).collect();
            prop_assert_eq!(ids.len(), credited.len());
        }
    }

    #[test]
    fn state_roundtrip() {
        let states = [
            FocusState::Working,
            FocusState::ShortBreak,
            FocusState::LongBreak,
            FocusState::Paused,
            FocusState::Aborted,
            FocusState::Completed,
        ];

        for state in states {
            assert_eq!(FocusState::from_str_opt(state.as_str()), Some(state));
        }
    }

    #[test]
    fn default_config_matches_pomodoro_defaults() {
        assert_eq!(
            FocusConfig::default(),
            FocusConfig {
                work_minutes: 25,
                short_break_minutes: 5,
                long_break_minutes: 15,
                cycles_before_long_break: 4,
            }
        );
    }
}
