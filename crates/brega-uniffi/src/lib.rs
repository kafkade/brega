//! # brega-uniffi
//!
//! `UniFFI` scaffolding crate exposing the brega core API to Swift for
//! iOS, iPadOS, macOS, and watchOS apps.
//!
//! Per ADR-005, this crate owns the `unsafe` boundary for the workspace:
//! `UniFFI`-generated code uses `#[no_mangle] pub extern "C"` and
//! `unsafe` blocks. All other crates `forbid` `unsafe_code`.
//!
//! ## Architecture
//!
//! The entry point is [`Workspace`], an opaque object wrapping an
//! unlocked vault. All domain operations — task CRUD, time tracking,
//! focus sessions, habit logging — are methods on `Workspace`.
//!
//! Types are mirrored as UniFFI-compatible records (string UUIDs, RFC
//! 3339 timestamps, JSON blobs for UDAs/cadences). The conversion layer
//! in [`convert`] translates between these and the core domain types.
//!
//! ## Async (future)
//!
//! The current API is synchronous. ADR-005 §4.3.1 calls for `UniFFI`
//! async support backed by a `tokio` current-thread runtime owned by
//! this shim. That will land as a follow-up when the Swift app needs
//! non-blocking vault operations.

mod account;
mod backup;
mod convert;
mod error;
mod lifecycle;
mod planning;
mod sync_transport;
mod tracking;
mod types;
mod workspace;

pub use account::{
    AccountLogin, BregaSessionMaterial, BregaSetupCode, BregaSignupBundle, account_login_start,
    account_signup_bundle, emergency_kit_text, parse_setup_code,
};
pub use backup::{
    BregaBackupSummary, BregaBackupWritten, backup_summary, restore_backup,
    restore_backup_with_key, restore_library_backup, restore_library_backup_with_key,
};
pub use error::{BregaError, BregaRefusal};
pub use lifecycle::{
    BregaLibraryCreated, BregaLibraryStatus, BregaSealedHeaders, BregaVaultCreated, BregaVaultInfo,
    BregaVaultRecovered, create_library, create_vault, join_library_with_code,
    join_library_with_key, join_vault_with_code, join_vault_with_key, library_status,
    new_library_id, new_library_key, open_library, open_vault_with_key, recover_vault,
    sealed_header_vault_id, vault_info,
};
pub use planning::{
    BregaAreaReview, BregaReviewWeek, BregaWeeklyReview, format_duration_minutes,
    parse_duration_minutes,
};
pub use sync_transport::{BregaSyncBlob, BregaSyncOutbound, BregaSyncPushMark};
pub use tracking::{BregaAreaTime, BregaTaskTime, BregaTimeTotals, BregaTimeWindow};
pub use types::*;
pub use workspace::{
    PairingAcceptSession, PairingInviteSession, Workspace, begin_pairing_accept, init_workspace,
    open_workspace,
};

uniffi::setup_scaffolding!();

#[cfg(test)]
mod tests {
    #![allow(
        clippy::expect_used,
        clippy::unwrap_used,
        clippy::missing_const_for_fn,
        clippy::panic
    )]

    use std::sync::Arc;

    use super::*;
    use tempfile::tempdir;

    fn temp_workspace() -> (tempfile::TempDir, Arc<Workspace>) {
        let dir = tempdir().expect("tempdir");
        let path = dir
            .path()
            .join("test.bregavault")
            .to_string_lossy()
            .to_string();
        let init = init_workspace(path, b"test-pw".to_vec()).expect("init workspace");
        (dir, init.workspace)
    }

    #[test]
    fn version_matches_crate() {
        assert_eq!(brega_core::VERSION, env!("CARGO_PKG_VERSION"));
    }

    #[test]
    fn init_and_open_roundtrip() {
        let dir = tempdir().expect("tempdir");
        let path = dir
            .path()
            .join("rt.bregavault")
            .to_string_lossy()
            .to_string();

        let init = init_workspace(path.clone(), b"pw123".to_vec()).expect("init");
        assert_eq!(init.workspace.vault_path(), path);
        init.workspace.lock().expect("lock");

        let ws2 = open_workspace(path.clone(), b"pw123".to_vec(), init.secret_key).expect("open");
        assert_eq!(ws2.vault_path(), path);
    }

    #[test]
    fn open_nonexistent_returns_vault_not_found() {
        let dir = tempdir().expect("tempdir");
        let path = dir
            .path()
            .join("nope.bregavault")
            .to_string_lossy()
            .to_string();
        let secret_key = brega_crypto::SecretKey::generate()
            .expect("generate")
            .to_emergency_kit(&[0_u8; 16]);
        match open_workspace(path, b"pw".to_vec(), secret_key) {
            Err(BregaError::VaultNotFound) => {}
            other => panic!("expected VaultNotFound, got {other:?}"),
        }
    }

    #[test]
    fn wrong_password_returns_invalid_credentials() {
        let dir = tempdir().expect("tempdir");
        let path = dir
            .path()
            .join("wp.bregavault")
            .to_string_lossy()
            .to_string();
        let init = init_workspace(path.clone(), b"correct".to_vec()).expect("init");
        init.workspace.lock().expect("lock");
        match open_workspace(path, b"wrong".to_vec(), init.secret_key) {
            Err(BregaError::InvalidCredentials) => {}
            other => panic!("expected InvalidCredentials, got {other:?}"),
        }
    }

    #[test]
    fn locked_workspace_returns_locked() {
        let (_dir, ws) = temp_workspace();
        ws.lock().expect("lock");
        match ws.list_tasks() {
            Err(BregaError::Locked) => {}
            other => panic!("expected Locked, got {other:?}"),
        }
    }

    #[test]
    fn task_crud() {
        let (_dir, ws) = temp_workspace();

        let input = BregaNewTask {
            title: "Buy groceries".into(),
            notes: Some("Milk, eggs, bread".into()),
            status: None,
            project_id: None,
            area_id: None,
            heading_id: None,
            start_date: None,
            deadline: None,
            scheduled_for: None,
            recurrence: None,
            priority: Some(BregaPriority::High),
            evening: false,
            udas: "{}".into(),
            tags: vec!["errands".into()],
            estimate_minutes: None,
        };
        let task = ws.add_task(input).expect("add task");
        assert_eq!(task.title, "Buy groceries");
        assert_eq!(task.status, BregaTaskStatus::Inbox);
        assert_eq!(task.priority, Some(BregaPriority::High));
        assert_eq!(task.tags, vec!["errands"]);

        let fetched = ws.get_task(task.sid).expect("get task");
        assert!(fetched.is_some());

        let tasks = ws.list_tasks().expect("list tasks");
        assert_eq!(tasks.len(), 1);

        let done = ws.complete_task(task.sid).expect("complete task");
        assert_eq!(done.status, BregaTaskStatus::Done);
        assert!(done.done_at.is_some());
    }

    #[test]
    fn deleted_task_is_not_returned() {
        let (_dir, ws) = temp_workspace();
        let input = BregaNewTask {
            title: "Old".into(),
            notes: None,
            status: None,
            project_id: None,
            area_id: None,
            heading_id: None,
            start_date: None,
            deadline: None,
            scheduled_for: None,
            recurrence: None,
            priority: None,
            evening: false,
            udas: "{}".into(),
            tags: vec![],
            estimate_minutes: None,
        };
        let task = ws.add_task(input).expect("add task");
        ws.delete_task(task.sid).expect("delete task");
        assert!(ws.get_task(task.sid).expect("get task").is_none());
        assert!(ws.list_tasks().expect("list tasks").is_empty());
    }

    #[test]
    fn task_modify_patch() {
        let (_dir, ws) = temp_workspace();

        let input = BregaNewTask {
            title: "Original".into(),
            notes: None,
            status: None,
            project_id: None,
            area_id: None,
            heading_id: None,
            start_date: None,
            deadline: None,
            scheduled_for: None,
            recurrence: None,
            priority: None,
            evening: false,
            udas: "{}".into(),
            tags: vec![],
            estimate_minutes: None,
        };
        let task = ws.add_task(input).expect("add task");

        let patch = BregaTaskPatch {
            title: Some("Updated".into()),
            notes: Some("New notes".into()),
            clear_notes: false,
            status: None,
            project_id: None,
            clear_project: false,
            area_id: None,
            clear_area: false,
            heading_id: None,
            clear_heading: false,
            start_date: None,
            clear_start_date: false,
            deadline: None,
            clear_deadline: false,
            scheduled_for: None,
            clear_scheduled: false,
            priority: Some(BregaPriority::Low),
            clear_priority: false,
            evening: None,
            set_udas: "{}".into(),
            remove_uda_keys: vec![],
            add_tags: vec!["new-tag".into()],
            remove_tags: vec![],
            add_deps: vec![],
            remove_deps: vec![],
            estimate_minutes: None,
            clear_estimate: false,
        };
        let updated = ws.modify_task(task.sid, patch).expect("modify task");
        assert_eq!(updated.title, "Updated");
        assert_eq!(updated.notes.as_deref(), Some("New notes"));
        assert_eq!(updated.priority, Some(BregaPriority::Low));
        assert!(updated.tags.contains(&"new-tag".to_string()));
    }

    #[test]
    fn project_crud() {
        let (_dir, ws) = temp_workspace();

        let input = BregaNewProject {
            name: "Website redesign".into(),
            notes: None,
            area_id: None,
            deadline: None,
        };
        let project = ws.add_project(input).expect("add project");
        assert_eq!(project.name, "Website redesign");

        let projects = ws.list_projects().expect("list projects");
        assert_eq!(projects.len(), 1);
    }

    #[test]
    fn area_crud() {
        let (_dir, ws) = temp_workspace();

        let input = BregaNewArea {
            name: "Health".into(),
            color: Some("#00FF00".into()),
            weekly_budget_minutes: None,
        };
        let area = ws.add_area(input).expect("add area");
        assert_eq!(area.name, "Health");
        assert_eq!(area.color, Some("#00FF00".into()));

        let areas = ws.list_areas().expect("list areas");
        assert_eq!(areas.len(), 1);
    }

    #[test]
    fn time_tracking() {
        let (_dir, ws) = temp_workspace();

        let input = BregaNewTimeBlock {
            title: "Coding".into(),
            task_sid: None,
            project_id: None,
            notes: None,
        };
        let block = ws.start_timer(input).expect("start timer");
        assert!(block.end_ts.is_none());

        let current = ws.current_timer().expect("current timer");
        assert!(current.is_some());

        let stopped = ws.stop_timer(block.sid).expect("stop timer");
        assert!(stopped.end_ts.is_some());

        let resumed = ws.resume_timer().expect("resume timer");
        assert!(resumed.end_ts.is_none());
    }

    #[test]
    fn focus_session_lifecycle() {
        let (_dir, ws) = temp_workspace();

        let input = BregaNewFocusSession {
            task_sid: None,
            project_id: None,
            planned_cycles: 2,
            config: BregaFocusConfig {
                work_minutes: 25,
                short_break_minutes: 5,
                long_break_minutes: 15,
                cycles_before_long_break: 4,
            },
        };
        let session = ws.start_focus(input).expect("start focus");
        assert_eq!(session.state, BregaFocusState::Working);

        let status = ws.focus_status().expect("focus status");
        assert!(status.is_some());

        let paused = ws.pause_focus(session.sid).expect("pause");
        assert_eq!(paused.state, BregaFocusState::Paused);

        let resumed = ws.resume_focus(session.sid).expect("resume");
        assert_eq!(resumed.state, BregaFocusState::Working);

        let cycle1 = ws.complete_focus_cycle(session.sid).expect("cycle 1");
        assert_eq!(cycle1.completed_cycles, 1);
        assert_eq!(cycle1.state, BregaFocusState::ShortBreak);

        let skipped = ws.skip_focus_break(session.sid).expect("skip break");
        assert_eq!(skipped.state, BregaFocusState::Working);

        let cycle2 = ws.complete_focus_cycle(session.sid).expect("cycle 2");
        assert_eq!(cycle2.completed_cycles, 2);
        assert_eq!(cycle2.state, BregaFocusState::Completed);
    }

    #[test]
    fn habit_lifecycle() {
        let (_dir, ws) = temp_workspace();

        let input = BregaNewHabit {
            title: "Read 10 pages".into(),
            identity: Some("I am a reader".into()),
            cue: None,
            craving: None,
            response: None,
            reward: None,
            direction: BregaHabitDirection::Build,
            cadence: r#""daily""#.into(),
            minimum: r#""boolean""#.into(),
            stack_after: None,
            stack_delay_s: 0,
            area_id: None,
            project_id: None,
        };
        let habit = ws.add_habit(input).expect("add habit");
        assert_eq!(habit.title, "Read 10 pages");
        assert_eq!(habit.level_name, "Spark");

        let habits = ws.list_habits().expect("list habits");
        assert_eq!(habits.len(), 1);

        let entry = ws
            .log_habit(habit.sid, "1".into(), Some("Great session".into()), false)
            .expect("log habit");
        assert!(!entry.slip);
        assert_eq!(entry.notes.as_deref(), Some("Great session"));

        ws.archive_habit(habit.sid).expect("archive habit");
        let habits = ws.list_habits().expect("list habits after archive");
        assert!(habits.is_empty());
    }

    #[test]
    fn tags_list() {
        let (_dir, ws) = temp_workspace();

        let input = BregaNewTask {
            title: "Tagged task".into(),
            notes: None,
            status: None,
            project_id: None,
            area_id: None,
            heading_id: None,
            start_date: None,
            deadline: None,
            scheduled_for: None,
            recurrence: None,
            priority: None,
            evening: false,
            udas: "{}".into(),
            tags: vec!["alpha".into(), "beta".into()],
            estimate_minutes: None,
        };
        ws.add_task(input).expect("add task");

        let tags = ws.list_tags().expect("list tags");
        assert_eq!(tags.len(), 2);
        let names: Vec<&str> = tags.iter().map(|t| t.name.as_str()).collect();
        assert!(names.contains(&"alpha"));
        assert!(names.contains(&"beta"));
    }

    #[test]
    fn duration_helpers_parse_and_format() {
        assert_eq!(parse_duration_minutes("1h30m").expect("parse"), 90);
        assert!(matches!(
            parse_duration_minutes("0m"),
            Err(BregaError::InvalidInput { .. })
        ));
        assert_eq!(format_duration_minutes(90), "1h30m");
    }

    #[test]
    fn weekly_review_reflects_estimates_budgets_and_timers() {
        use time::format_description::well_known::Rfc3339;
        use time::{Duration, OffsetDateTime, Time};

        let (_dir, ws) = temp_workspace();
        let area = ws
            .add_area(BregaNewArea {
                name: "work".into(),
                color: None,
                weekly_budget_minutes: None,
            })
            .expect("area");
        let area = ws
            .update_area(
                area.id,
                BregaAreaPatch {
                    name: None,
                    color: None,
                    clear_color: false,
                    weekly_budget_minutes: Some(parse_duration_minutes("10h").expect("10h")),
                    clear_budget: false,
                },
            )
            .expect("budget");
        assert_eq!(area.weekly_budget_minutes, Some(600));

        let now = OffsetDateTime::now_utc();
        let today = now.date();
        let monday = today - Duration::days(i64::from(today.weekday().number_days_from_monday()));
        let start = monday.with_time(Time::MIDNIGHT).assume_utc();
        let task = ws
            .add_task(BregaNewTask {
                title: "write spec".into(),
                notes: None,
                status: None,
                project_id: None,
                area_id: Some(area.id.clone()),
                heading_id: None,
                start_date: None,
                deadline: None,
                scheduled_for: Some(today.to_string()),
                recurrence: None,
                priority: None,
                evening: false,
                udas: "{}".into(),
                tags: vec![],
                estimate_minutes: Some(90),
            })
            .expect("task");
        assert_eq!(task.estimate_minutes, Some(90));
        ws.start_timer(BregaNewTimeBlock {
            title: "spec".into(),
            task_sid: Some(task.sid),
            project_id: None,
            notes: None,
        })
        .expect("timer");

        let fmt = |t: OffsetDateTime| t.format(&Rfc3339).expect("fmt");
        let review = ws
            .weekly_review(BregaReviewWeek {
                monday: monday.to_string(),
                start: fmt(start),
                end: fmt(start + Duration::weeks(1)),
                today: today.to_string(),
                now: fmt(now + Duration::minutes(5)),
            })
            .expect("review");
        assert_eq!(review.monday, monday.to_string());
        let row = &review.areas[0];
        assert_eq!(row.area_id.as_deref(), Some(area.id.as_str()));
        assert_eq!(row.budget_minutes, Some(600));
        assert_eq!(row.planned_minutes, 90);
        assert!(!row.zero_planned);
        assert!(row.tracked_seconds >= 299, "running timer counts up to now");

        assert!(matches!(
            ws.weekly_review(BregaReviewWeek {
                monday: today.next_day().map(|d| d.to_string()).unwrap_or_default(),
                start: fmt(start),
                end: fmt(start),
                today: today.to_string(),
                now: fmt(now),
            }),
            Err(BregaError::InvalidInput { .. })
        ));
    }

    fn task_input(title: &str) -> BregaNewTask {
        BregaNewTask {
            title: title.into(),
            notes: None,
            status: None,
            project_id: None,
            area_id: None,
            heading_id: None,
            start_date: None,
            deadline: None,
            scheduled_for: None,
            recurrence: None,
            priority: None,
            evening: false,
            udas: "{}".into(),
            tags: vec![],
            estimate_minutes: None,
        }
    }

    #[test]
    fn habits_log_once_a_day_and_undo() {
        let (_dir, ws) = temp_workspace();
        let habit = ws
            .add_habit(BregaNewHabit {
                title: "read".into(),
                identity: None,
                cue: None,
                craving: None,
                response: None,
                reward: None,
                direction: BregaHabitDirection::Build,
                cadence: r#""daily""#.into(),
                minimum: r#""boolean""#.into(),
                stack_after: None,
                stack_delay_s: 0,
                area_id: None,
                project_id: None,
            })
            .expect("habit");
        let today = time::OffsetDateTime::now_utc().date().to_string();
        let first = ws.log_habit_day(habit.sid, today.clone()).expect("log");
        let again = ws
            .log_habit_day(habit.sid, today.clone())
            .expect("log again");
        assert!(first.trackable && again.done_today);
        assert_eq!((again.current_streak, again.days_done), (1, 1));
        let overview = ws.habit_overview(today.clone()).expect("overview");
        assert_eq!(overview.len(), 1);
        assert!(overview[0].done_today);

        let undone = ws.undo_habit_day(habit.sid, today).expect("undo");
        assert!(!undone.done_today);
        assert_eq!(undone.current_streak, 0);
        assert!(matches!(
            ws.log_habit_day(habit.sid, "2020-01-01".into()),
            Err(BregaError::InvalidState { .. } | BregaError::InvalidInput { .. })
        ));
        assert!(matches!(
            ws.habit_overview("today".into()),
            Err(BregaError::InvalidInput { .. })
        ));
    }

    #[test]
    fn focus_credits_time_logs_habits_and_stops_with_its_task() {
        let (_dir, ws) = temp_workspace();
        ws.set_utc_offset(9 * 3600).expect("offset");
        assert!(matches!(
            ws.set_utc_offset(30 * 3600),
            Err(BregaError::InvalidInput { .. })
        ));
        let habit = ws
            .add_habit(BregaNewHabit {
                title: "deep work".into(),
                identity: None,
                cue: None,
                craving: None,
                response: None,
                reward: None,
                direction: BregaHabitDirection::Build,
                cadence: r#""daily""#.into(),
                minimum: r#""boolean""#.into(),
                stack_after: None,
                stack_delay_s: 0,
                area_id: None,
                project_id: None,
            })
            .expect("habit");
        assert!(!habit.focus_credit);
        assert!(
            ws.set_habit_focus_credit(habit.sid, true)
                .expect("opt in")
                .focus_credit
        );

        let task = ws.add_task(task_input("write")).expect("task");
        ws.start_timer(BregaNewTimeBlock {
            title: "email".into(),
            task_sid: None,
            project_id: None,
            notes: None,
        })
        .expect("timer");
        let config = BregaFocusConfig {
            work_minutes: 25,
            short_break_minutes: 5,
            long_break_minutes: 15,
            cycles_before_long_break: 4,
        };
        let focus = ws
            .start_focus(BregaNewFocusSession {
                task_sid: Some(task.sid),
                project_id: None,
                planned_cycles: 1,
                config,
            })
            .expect("focus");
        assert!(
            ws.current_timer().expect("current").is_none(),
            "focus stopped the timer"
        );
        assert!(focus.phase_ends_at.is_some());
        assert_eq!(focus.phase_length_ms, 25 * 60_000);
        assert!(focus.phase_remaining_ms <= 25 * 60_000);

        std::thread::sleep(std::time::Duration::from_millis(20));
        let paused = ws.pause_focus(focus.sid).expect("pause");
        assert_eq!(paused.state, BregaFocusState::Paused);
        assert_eq!(paused.paused_phase, Some(BregaFocusState::Working));
        assert!(paused.phase_ends_at.is_none());
        ws.resume_focus(focus.sid).expect("resume");
        assert!(ws.focus_status().expect("status").is_some());

        ws.complete_task(task.sid).expect("complete");
        assert!(
            ws.focus_status().expect("status").is_none(),
            "completing the task stopped focus"
        );
        let focus_blocks: Vec<_> = ws
            .list_time_blocks()
            .expect("blocks")
            .into_iter()
            .filter(|b| b.source == BregaBlockSource::Pomodoro)
            .collect();
        assert!(!focus_blocks.is_empty());
        assert!(
            focus_blocks
                .iter()
                .all(|b| b.task_id.as_deref() == Some(task.id.as_str()))
        );
        let entries = ws.list_habits().expect("habits");
        assert_eq!(entries[0].xp, 1, "the opted-in habit was logged");
    }

    #[test]
    fn starting_a_timer_stops_the_running_one_and_totals_follow() {
        use time::format_description::well_known::Rfc3339;
        use time::{Duration, OffsetDateTime};

        let (_dir, ws) = temp_workspace();
        let area = ws
            .add_area(BregaNewArea {
                name: "work".into(),
                color: None,
                weekly_budget_minutes: None,
            })
            .expect("area");
        let new_task = |title: &str, area_id: Option<String>| BregaNewTask {
            title: title.into(),
            notes: None,
            status: None,
            project_id: None,
            area_id,
            heading_id: None,
            start_date: None,
            deadline: None,
            scheduled_for: None,
            recurrence: None,
            priority: None,
            evening: false,
            udas: "{}".into(),
            tags: vec![],
            estimate_minutes: None,
        };
        let a = ws.add_task(new_task("a", Some(area.id))).expect("a");
        let b = ws.add_task(new_task("b", None)).expect("b");
        let timer = |sid| BregaNewTimeBlock {
            title: "t".into(),
            task_sid: Some(sid),
            project_id: None,
            notes: None,
        };

        let first = ws.start_timer(timer(a.sid)).expect("start a");
        let second = ws.start_timer(timer(b.sid)).expect("start b");
        let blocks = ws.list_time_blocks().expect("blocks");
        let running: Vec<_> = blocks.iter().filter(|x| x.end_ts.is_none()).collect();
        assert_eq!(running.len(), 1);
        assert_eq!(running[0].sid, second.sid);
        let stopped = blocks.iter().find(|x| x.sid == first.sid).expect("first");
        assert_eq!(stopped.end_ts.as_deref(), Some(second.start_ts.as_str()));

        let fmt = |t: OffsetDateTime| t.format(&Rfc3339).expect("fmt");
        let now = OffsetDateTime::now_utc() + Duration::minutes(10);
        let totals = ws
            .time_totals(BregaTimeWindow {
                start: fmt(now - Duration::days(1)),
                end: fmt(now + Duration::days(1)),
                now: fmt(now),
            })
            .expect("totals");
        assert!(
            totals.total_seconds >= 599,
            "running timer counts up to now"
        );
        assert_eq!(totals.tasks[0].task_id.as_deref(), Some(b.id.as_str()));
        assert_eq!(totals.tasks[0].title.as_deref(), Some("b"));
        assert_eq!(totals.areas[0].area_id, None, "b has no area");
        assert_eq!(totals.areas[0].name, None);

        assert!(ws.task_tracked_seconds(b.sid, fmt(now)).expect("b total") >= 599);
        assert!(matches!(
            ws.time_totals(BregaTimeWindow {
                start: fmt(now),
                end: fmt(now),
                now: fmt(now),
            }),
            Err(BregaError::InvalidInput { .. })
        ));
    }

    #[test]
    fn backups_restore_on_a_new_device_with_the_code_or_the_key() {
        let dir = tempdir().expect("tempdir");
        let path = |name: &str| dir.path().join(name).to_string_lossy().to_string();
        let created = create_vault(path("a.bregavault"), Some("iPhone".into())).expect("create");
        let created_code = created
            .workspace
            .take_new_recovery_code()
            .expect("the new code");
        let ws = &created.workspace;
        ws.add_task(task_input("kept")).expect("task");
        let written = ws.create_backup(path("b.bregabak")).expect("backup");
        assert_eq!(
            written.vault_id,
            vault_info(path("a.bregavault")).expect("info").vault_id
        );
        ws.add_task(task_input("after the backup")).expect("task");

        let summary = backup_summary(path("b.bregabak")).expect("summary");
        assert_eq!(summary.vault_id, written.vault_id);

        // A new device: restore with the recovery code.
        let restored = restore_backup(
            path("b.bregabak"),
            path("new.bregavault"),
            created_code.clone(),
        )
        .expect("restore");
        let titles: Vec<String> = restored
            .workspace
            .list_tasks()
            .expect("tasks")
            .into_iter()
            .map(|t| t.title)
            .collect();
        assert_eq!(titles, vec!["kept".to_owned()]);
        assert_eq!(restored.vault_key, created.vault_key);
        assert_ne!(
            restored
                .workspace
                .sync_device_info()
                .expect("device")
                .device_id,
            ws.sync_device_info().expect("device").device_id,
            "a fresh device identity"
        );
        restored.workspace.lock().expect("lock");

        // Or with the key from iCloud Keychain.
        let by_key = restore_backup_with_key(
            path("b.bregabak"),
            path("other.bregavault"),
            created.vault_key.clone(),
        )
        .expect("restore with key");
        assert_eq!(by_key.workspace.list_tasks().expect("tasks").len(), 1);
        by_key.workspace.lock().expect("lock");

        // A wrong code, a damaged file, or another vault's backup: refused.
        let other = create_vault(path("x.bregavault"), None).expect("other");
        let other_code = other
            .workspace
            .take_new_recovery_code()
            .expect("the new code");
        assert!(matches!(
            restore_backup(path("b.bregabak"), path("w.bregavault"), other_code),
            Err(BregaError::InvalidCredentials)
        ));
        let mut bytes = std::fs::read(path("b.bregabak")).expect("read");
        let last = bytes.len() - 1;
        bytes[last] ^= 1;
        std::fs::write(path("t.bregabak"), &bytes).expect("write");
        assert!(
            restore_backup(
                path("t.bregabak"),
                path("t.bregavault"),
                created_code.clone()
            )
            .is_err()
        );
        assert!(matches!(
            backup_summary(path("x.bregavault")),
            Err(BregaError::InvalidCredentials | BregaError::StorageError { .. })
        ));
        // Never over an existing vault: it could hold newer data.
        ws.lock().expect("lock");
        assert!(matches!(
            restore_backup(path("b.bregabak"), path("a.bregavault"), created_code),
            Err(BregaError::InvalidState { .. })
        ));
        let kept =
            open_vault_with_key(path("a.bregavault"), created.vault_key.clone()).expect("open");
        assert_eq!(kept.list_tasks().expect("tasks").len(), 2, "untouched");
    }

    #[test]
    fn a_new_code_is_handed_over_without_a_copy() {
        let code = brega_core::vault::RecoveryCode::generate().expect("code");
        let mut shown = code.to_display();
        let at = shown.as_ptr();
        let handed = lifecycle::hand_over(&mut shown);
        assert_eq!(handed.as_ptr(), at, "moved, not cloned");
        assert_eq!(handed.len(), 30);
        assert!(shown.is_empty(), "nothing left behind to wipe");
    }

    #[test]
    fn a_created_vault_gives_its_code_once() {
        let dir = tempdir().expect("tempdir");
        let path = dir
            .path()
            .join("once.bregavault")
            .to_string_lossy()
            .to_string();
        let created = create_vault(path.clone(), None).expect("create");
        let code = created
            .workspace
            .take_new_recovery_code()
            .expect("the new code");
        assert_eq!(code.len(), 30);
        assert!(
            created.workspace.take_new_recovery_code().is_none(),
            "only once"
        );
        created.workspace.lock().expect("lock");

        let opened = open_vault_with_key(path.clone(), created.vault_key.clone()).expect("open");
        assert!(
            opened.take_new_recovery_code().is_none(),
            "an opened vault has none"
        );
        opened.lock().expect("lock");
        let recovered = recover_vault(path, code).expect("the code opens the vault");
        assert_eq!(recovered.vault_key, created.vault_key);
    }

    #[test]
    fn app_vault_lifecycle_key_recovery_and_reset() {
        let dir = tempdir().expect("tempdir");
        let path = dir
            .path()
            .join("app.bregavault")
            .to_string_lossy()
            .to_string();
        let created = create_vault(path.clone(), Some("iPhone".into())).expect("create");
        let created_code = created
            .workspace
            .take_new_recovery_code()
            .expect("the new code");
        assert_eq!(created.vault_key.len(), 32);
        assert_eq!(created_code.len(), 30);
        created.workspace.lock().expect("lock");

        let info = vault_info(path.clone()).expect("info");
        assert_eq!(info.format_version, 3);
        assert!(info.has_recovery_slot);
        assert!(matches!(
            vault_info("/nonexistent/x.bregavault".into()),
            Err(BregaError::VaultNotFound)
        ));
        let ws = open_vault_with_key(path.clone(), created.vault_key.clone()).expect("open");
        assert!(ws.list_tasks().expect("list").is_empty());
        let new_code = ws.reset_recovery_code().expect("reset");
        ws.lock().expect("lock");

        assert!(matches!(
            recover_vault(path.clone(), created_code),
            Err(BregaError::InvalidCredentials)
        ));
        let recovered = recover_vault(path.clone(), new_code.to_lowercase()).expect("recover");
        assert_eq!(recovered.vault_key, created.vault_key);

        assert!(matches!(
            open_vault_with_key(path.clone(), vec![0; 31]),
            Err(BregaError::InvalidInput { .. })
        ));
        assert!(matches!(
            open_vault_with_key(path, vec![7; 32]),
            Err(BregaError::InvalidCredentials)
        ));
        assert!(matches!(
            recover_vault("/nonexistent/x.bregavault".into(), new_code),
            Err(BregaError::VaultNotFound)
        ));
    }

    fn titled(title: &str) -> BregaNewTask {
        BregaNewTask {
            title: title.into(),
            notes: None,
            status: None,
            project_id: None,
            area_id: None,
            heading_id: None,
            start_date: None,
            deadline: None,
            scheduled_for: None,
            recurrence: None,
            priority: None,
            evening: false,
            udas: "{}".into(),
            tags: vec![],
            estimate_minutes: None,
        }
    }

    /// Push everything `from` has into `feed`, then pull it all into `to`.
    fn relay(from: &Workspace, to: &Workspace, feed: &mut Vec<Vec<u8>>) {
        loop {
            let out = from.sync_outbound(true, 8).expect("outbound");
            for b in out.blobs {
                feed.push(b.data);
                from.sync_mark_pushed(b.mark).expect("mark");
            }
            if !out.more {
                break;
            }
        }
        let cursor = u64::try_from(feed.len()).unwrap().to_be_bytes().to_vec();
        to.sync_apply_pulled(feed.clone(), cursor, false)
            .expect("apply");
    }

    #[test]
    fn join_with_key_or_code_from_sealed_headers() {
        let dir = tempdir().expect("tempdir");
        let path = |n: &str| dir.path().join(n).to_string_lossy().to_string();
        let a = create_vault(path("a.bregavault"), Some("iPhone".into())).expect("create");
        let a_code = a.workspace.take_new_recovery_code().expect("the new code");
        a.workspace.add_task(titled("from a")).expect("task");
        let sealed = a
            .workspace
            .seal_icloud_headers(a_code.clone())
            .expect("seal");
        let header_k = a.workspace.seal_icloud_header_key().expect("seal k");
        assert_ne!(header_k, sealed.key, "fresh salt per seal");

        // The synced key identifies and joins the vault.
        assert_eq!(
            sealed_header_vault_id(sealed.key.clone(), a.vault_key.clone()).expect("id"),
            vault_info(path("a.bregavault")).expect("info").vault_id
        );
        let b = join_vault_with_key(
            path("b.bregavault"),
            sealed.key.clone(),
            a.vault_key.clone(),
            Some("Mac".into()),
        )
        .expect("join with key");
        assert_eq!(b.vault_tag().unwrap(), a.workspace.vault_tag().unwrap());
        let mut feed = Vec::new();
        relay(&a.workspace, &b, &mut feed);
        assert_eq!(b.list_tasks().expect("list")[0].title, "from a");

        // The recovery code joins without the key and returns it.
        let c = join_vault_with_code(
            path("c.bregavault"),
            sealed.recovery.clone(),
            a_code.to_lowercase(),
            None,
        )
        .expect("join with code");
        assert_eq!(c.vault_key, a.vault_key);

        let wrong_code = create_vault(path("x.bregavault"), None).expect("other");
        let wrong = wrong_code
            .workspace
            .take_new_recovery_code()
            .expect("the new code");
        for result in [
            join_vault_with_code(
                path("d.bregavault"),
                sealed.recovery.clone(),
                wrong.clone(),
                None,
            )
            .map(|_| ()),
            join_vault_with_key(
                path("d.bregavault"),
                sealed.key.clone(),
                wrong_code.vault_key,
                None,
            )
            .map(|_| ()),
            a.workspace.seal_icloud_headers(wrong).map(|_| ()),
            sealed_header_vault_id(sealed.recovery.clone(), a.vault_key.clone()).map(|_| ()),
        ] {
            assert!(
                matches!(result, Err(BregaError::InvalidCredentials)),
                "{result:?}"
            );
        }
        assert!(
            !dir.path().join("d.bregavault").exists(),
            "a failed join leaves nothing behind"
        );
        assert!(matches!(
            join_vault_with_key(path("b.bregavault"), sealed.key, a.vault_key.clone(), None),
            Err(BregaError::StorageError { .. })
        ));
    }

    #[test]
    fn a_reset_code_reaches_the_other_device_through_header_k() {
        let dir = tempdir().expect("tempdir");
        let path = |n: &str| dir.path().join(n).to_string_lossy().to_string();
        let a = create_vault(path("a.bregavault"), None).expect("create");
        let a_code = a.workspace.take_new_recovery_code().expect("the new code");
        let first = a
            .workspace
            .seal_icloud_headers(a_code.clone())
            .expect("seal");
        let b = join_vault_with_key(path("b.bregavault"), first.key, a.vault_key.clone(), None)
            .expect("join");

        let new_code = a.workspace.reset_recovery_code().expect("reset");
        let resealed = a
            .workspace
            .seal_icloud_headers(new_code.clone())
            .expect("reseal");
        assert!(b.adopt_header(resealed.key.clone()).expect("adopt"));
        assert!(!b.adopt_header(resealed.key).expect("again"));
        b.lock().expect("lock");
        assert!(matches!(
            recover_vault(path("b.bregavault"), a_code),
            Err(BregaError::InvalidCredentials)
        ));
        recover_vault(path("b.bregavault"), new_code).expect("the new code opens b");
    }

    fn library_folder(dir: &tempfile::TempDir, id: &str) -> String {
        dir.path()
            .join("libraries")
            .join(id.repeat(32))
            .to_string_lossy()
            .to_string()
    }

    #[test]
    fn a_library_gives_its_code_once_and_opens_only_with_its_key() {
        let dir = tempdir().expect("tempdir");
        let folder = library_folder(&dir, "a");
        assert_eq!(new_library_id().expect("id").len(), 16);
        let key = new_library_key().expect("key");
        assert_eq!(key.len(), 32);
        assert_ne!(key, new_library_key().expect("another"), "random");
        assert_eq!(
            library_status(folder.clone(), None).expect("status"),
            BregaLibraryStatus::Absent
        );

        let created =
            create_library(folder.clone(), key.clone(), Some("iPhone".into())).expect("create");
        let code = created
            .workspace
            .take_new_recovery_code()
            .expect("the new code");
        assert_eq!(code.len(), 30);
        assert!(created.workspace.take_new_recovery_code().is_none(), "once");
        assert_eq!(created.vault_key.len(), 32);
        assert_ne!(
            created.vault_key, key,
            "the library key isn't the vault key"
        );
        created.workspace.add_task(titled("kept")).expect("task");
        assert!(matches!(
            open_library(folder.clone(), key.clone()),
            Err(BregaError::Refused {
                reason: BregaRefusal::Busy
            })
        ));
        created.workspace.lock().expect("lock");

        assert_eq!(
            library_status(folder.clone(), None).expect("status"),
            BregaLibraryStatus::Present
        );
        let opened = open_library(folder.clone(), key.clone()).expect("open");
        assert_eq!(opened.list_tasks().expect("tasks")[0].title, "kept");
        assert!(opened.take_new_recovery_code().is_none());
        opened.lock().expect("lock");

        assert!(matches!(
            open_library(folder.clone(), new_library_key().expect("other")),
            Err(BregaError::Refused {
                reason: BregaRefusal::WrongKey
            })
        ));
        assert!(matches!(
            open_library(folder.clone(), vec![0; 31]),
            Err(BregaError::InvalidInput { .. })
        ));
        assert!(matches!(
            open_library(library_folder(&dir, "b"), key.clone()),
            Err(BregaError::VaultNotFound)
        ));
        assert!(matches!(
            create_library(folder, key, None),
            Err(BregaError::Refused {
                reason: BregaRefusal::CantWrite
            })
        ));
    }

    #[test]
    fn an_earlier_builds_vault_is_reported_and_left_alone() {
        let dir = tempdir().expect("tempdir");
        let old = dir
            .path()
            .join("brega.bregavault")
            .to_string_lossy()
            .to_string();
        let created = create_vault(old.clone(), None).expect("v3");
        created.workspace.lock().expect("lock");
        let before =
            std::fs::read(dir.path().join("brega.bregavault").join("header")).expect("header");
        assert_eq!(
            library_status(library_folder(&dir, "a"), Some(old)).expect("status"),
            BregaLibraryStatus::EarlierBuild
        );
        assert_eq!(
            std::fs::read(dir.path().join("brega.bregavault").join("header")).expect("header"),
            before
        );
    }

    #[test]
    fn a_library_seals_its_header_resets_its_code_and_restores_its_backups() {
        let dir = tempdir().expect("tempdir");
        let folder = library_folder(&dir, "a");
        let key = new_library_key().expect("key");
        let created = create_library(folder, key, None).expect("create");
        let ws = &created.workspace;
        let code = ws.take_new_recovery_code().expect("code");
        ws.add_task(titled("kept")).expect("task");
        let sealed = ws.seal_icloud_headers(code.clone()).expect("seal");
        assert_eq!(
            sealed_header_vault_id(
                ws.seal_icloud_header_key().expect("seal k"),
                created.vault_key.clone()
            )
            .expect("id"),
            sealed_header_vault_id(sealed.key, created.vault_key.clone()).expect("id")
        );
        assert_eq!(ws.vault_tag().expect("tag").len(), 16);

        let new_code = ws.reset_recovery_code().expect("reset");
        let backup = dir.path().join("b.bregabak").to_string_lossy().to_string();
        ws.create_backup(backup.clone()).expect("backup");

        let restored = restore_library_backup(
            backup.clone(),
            library_folder(&dir, "b"),
            new_library_key().expect("key"),
            new_code,
        )
        .expect("restore with the current code");
        assert_eq!(restored.vault_key, created.vault_key);
        assert_eq!(restored.workspace.list_tasks().expect("tasks").len(), 1);
        assert_ne!(
            restored
                .workspace
                .sync_device_info()
                .expect("device")
                .device_id,
            ws.sync_device_info().expect("device").device_id,
            "a fresh device identity"
        );
        assert!(matches!(
            restore_library_backup(
                backup.clone(),
                library_folder(&dir, "c"),
                new_library_key().expect("key"),
                code,
            ),
            Err(BregaError::InvalidCredentials)
        ));
        let by_key = restore_library_backup_with_key(
            backup,
            library_folder(&dir, "d"),
            new_library_key().expect("key"),
            created.vault_key.clone(),
        )
        .expect("restore with the key");
        assert_eq!(by_key.list_tasks().expect("tasks").len(), 1);
    }

    #[test]
    fn libraries_join_from_sealed_headers_and_sync_both_ways() {
        let dir = tempdir().expect("tempdir");
        let a = create_library(
            library_folder(&dir, "a"),
            new_library_key().expect("key"),
            Some("iPhone".into()),
        )
        .expect("create");
        let a_code = a.workspace.take_new_recovery_code().expect("code");
        a.workspace.add_task(titled("from a")).expect("task");
        let sealed = a
            .workspace
            .seal_icloud_headers(a_code.clone())
            .expect("seal");

        let b = join_library_with_key(
            library_folder(&dir, "b"),
            new_library_key().expect("key"),
            sealed.key.clone(),
            a.vault_key.clone(),
            Some("Mac".into()),
        )
        .expect("join with key");
        assert_eq!(b.vault_tag().unwrap(), a.workspace.vault_tag().unwrap());
        let mut feed = Vec::new();
        relay(&a.workspace, &b, &mut feed);
        assert_eq!(b.list_tasks().expect("list")[0].title, "from a");
        b.add_task(titled("from b")).expect("task");
        let mut back = Vec::new();
        relay(&b, &a.workspace, &mut back);
        assert_eq!(a.workspace.list_tasks().expect("list").len(), 2);

        let c = join_library_with_code(
            library_folder(&dir, "c"),
            new_library_key().expect("key"),
            sealed.recovery,
            a_code.to_lowercase(),
            None,
        )
        .expect("join with code");
        assert_eq!(c.vault_key, a.vault_key);

        // A reset code reaches b through header-k, and the new code joins.
        let new_code = a.workspace.reset_recovery_code().expect("reset");
        let resealed = a
            .workspace
            .seal_icloud_headers(new_code.clone())
            .expect("reseal");
        assert!(b.adopt_header(resealed.key).expect("adopt"));
        assert!(matches!(
            join_library_with_code(
                library_folder(&dir, "d"),
                new_library_key().expect("key"),
                resealed.recovery.clone(),
                a_code,
                None,
            ),
            Err(BregaError::InvalidCredentials)
        ));
        assert!(
            !dir.path().join("libraries").join("d".repeat(32)).exists(),
            "a failed join makes nothing"
        );
        join_library_with_code(
            library_folder(&dir, "e"),
            new_library_key().expect("key"),
            resealed.recovery,
            new_code,
            None,
        )
        .expect("the new code joins");
    }
}
