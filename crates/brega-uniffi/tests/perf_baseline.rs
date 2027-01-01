//! Performance baseline (N-07, issue #244): every core call the app makes
//! for a screen or an action, timed against a vault with 5,000 tasks and
//! 50,000 sync events.
//!
//! Ignored by default (building the fixture takes a while). Run in release:
//!
//! ```sh
//! cargo test --release -p brega-uniffi --test perf_baseline -- --ignored --nocapture
//! ```
//!
//! It prints a table and fails if any median exceeds the core's budget.

#![allow(
    clippy::unwrap_used,
    clippy::expect_used,
    clippy::cast_possible_truncation,
    clippy::too_many_lines
)]

use std::sync::Arc;
use std::time::{Duration, Instant};

use brega_storage::library;
use brega_storage::repo::habit_repo;
use brega_uniffi::{
    BregaHabitDirection, BregaNewArea, BregaNewHabit, BregaNewTask, BregaNewTimeBlock,
    BregaPriority, BregaReviewWeek, BregaTaskPatch, BregaTimeWindow, Workspace, create_library,
    new_library_key, open_library,
};
use time::format_description::well_known::Rfc3339;
use time::{Date, Duration as TimeDuration, OffsetDateTime, Time};

const TASKS: usize = 5_000;
const EVENTS: usize = 50_000;
const AREAS: usize = 20;
const HABITS: usize = 10;
const HABIT_DAYS: i64 = 200;
const TIMERS: usize = 2_000;
/// A list or action must complete within 100 ms (N-07), Swift included;
/// the core gets half.
const CORE_BUDGET: Duration = Duration::from_millis(50);

fn task(i: usize, today: Date, area_ids: &[String]) -> BregaNewTask {
    // Spread over 4 months around today; some unplanned, some due.
    let offset = i64::try_from(i % 120).unwrap() - 60;
    BregaNewTask {
        title: format!("Fixture task {i}"),
        notes: (i.is_multiple_of(5)).then(|| "Some notes about this task.".into()),
        status: None,
        project_id: None,
        area_id: (!i.is_multiple_of(4) && !area_ids.is_empty())
            .then(|| area_ids[i % area_ids.len()].clone()),
        heading_id: None,
        start_date: None,
        deadline: (i.is_multiple_of(7))
            .then(|| (today + TimeDuration::days(offset + 3)).to_string()),
        scheduled_for: (!i.is_multiple_of(3))
            .then(|| (today + TimeDuration::days(offset)).to_string()),
        recurrence: None,
        priority: match i % 4 {
            0 => Some(BregaPriority::High),
            1 => Some(BregaPriority::Medium),
            _ => None,
        },
        evening: false,
        udas: "{}".into(),
        tags: vec![],
        estimate_minutes: (i.is_multiple_of(2)).then_some(30 + (i % 8) as u32 * 15),
    }
}

fn retitle(title: String) -> BregaTaskPatch {
    BregaTaskPatch {
        title: Some(title),
        notes: None,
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
        priority: None,
        clear_priority: false,
        evening: None,
        set_udas: "{}".into(),
        remove_uda_keys: vec![],
        add_tags: vec![],
        remove_tags: vec![],
        add_deps: vec![],
        remove_deps: vec![],
        estimate_minutes: None,
        clear_estimate: false,
    }
}

/// Build the fixture; returns the open workspace and the sid of an open
/// task.
/// The workspace, a task sid to open, and the vault key.
fn fixture(path: &str) -> (Arc<Workspace>, u32, Vec<u8>) {
    let library_key = new_library_key().expect("key");
    let created =
        create_library(path.into(), library_key.clone(), Some("fixture".into())).expect("create");
    let key = created.vault_key.clone();
    let ws = created.workspace;
    let today = OffsetDateTime::now_utc().date();
    let area_ids: Vec<String> = (0..AREAS)
        .map(|i| {
            ws.add_area(BregaNewArea {
                name: format!("Area {i}"),
                color: None,
                weekly_budget_minutes: Some(600),
            })
            .expect("area")
            .id
        })
        .collect();
    let sids: Vec<u32> = (0..TASKS)
        .map(|i| ws.add_task(task(i, today, &area_ids)).expect("task").sid)
        .collect();
    // 40% done, for the Logbook.
    for sid in sids.iter().step_by(5).chain(sids.iter().skip(1).step_by(5)) {
        ws.complete_task(*sid).expect("complete");
    }
    for i in 0..TIMERS {
        ws.start_timer(BregaNewTimeBlock {
            title: format!("Work {i}"),
            task_sid: Some(sids[i * 2 % TASKS]),
            project_id: None,
            notes: None,
        })
        .expect("timer");
    }
    if let Some(t) = ws.current_timer().expect("current") {
        ws.stop_timer(t.sid).expect("stop");
    }
    for h in 0..HABITS {
        ws.add_habit(BregaNewHabit {
            title: format!("Habit {h}"),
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
    }

    // Past habit days can't be logged through the app; backfill directly.
    ws.lock().expect("lock");
    {
        let bytes: [u8; 32] = library_key.as_slice().try_into().unwrap();
        let v = library::open(
            std::path::Path::new(path),
            &kafkade_crypt::DatabaseKey::from_bytes(&bytes),
        )
        .expect("open");
        let conn = v.connection();
        for habit in habit_repo::list(conn, false).unwrap() {
            for d in 1..=HABIT_DAYS {
                let day = (today - TimeDuration::days(d)).to_string();
                habit_repo::log_backfill(conn, habit.sid, &day, "true", None).unwrap();
            }
        }
    }
    let ws = open_library(path.into(), library_key).expect("reopen");

    // Sync events: everything created so far, then rounds of edits.
    let mut events = ws.sync_collect_local_changes().expect("collect").len();
    let mut round = 0;
    while events < EVENTS {
        round += 1;
        for sid in &sids {
            ws.modify_task(*sid, retitle(format!("Fixture task {sid} r{round}")))
                .expect("modify");
        }
        events += ws.sync_collect_local_changes().expect("collect").len();
    }
    eprintln!(
        "fixture: {TASKS} tasks, {AREAS} areas, {TIMERS} timers, \
         {HABITS} habits x {HABIT_DAYS} days, {events} events"
    );
    (ws, sids[2], key)
}

fn rfc(t: OffsetDateTime) -> String {
    t.format(&Rfc3339).unwrap()
}

/// Median and max of `runs` timings of `f`, after one warm-up call.
fn time(runs: usize, mut f: impl FnMut()) -> (Duration, Duration) {
    f();
    let mut samples: Vec<Duration> = (0..runs)
        .map(|_| {
            let start = Instant::now();
            f();
            start.elapsed()
        })
        .collect();
    samples.sort();
    (samples[runs / 2], samples[runs - 1])
}

fn ms(d: Duration) -> f64 {
    d.as_secs_f64() * 1000.0
}

#[test]
#[ignore = "builds a 5,000-task / 50,000-event vault; run in release with --ignored"]
fn core_calls_fit_the_responsiveness_budget() {
    let dir = tempfile::tempdir().unwrap();
    let path = dir
        .path()
        .join("perf-library")
        .to_string_lossy()
        .to_string();
    let built = Instant::now();
    let (ws, open_sid, key) = fixture(&path);
    eprintln!("fixture built in {:.1?}", built.elapsed());

    let now = OffsetDateTime::now_utc();
    let today = now.date();
    let monday = today - TimeDuration::days(i64::from(today.weekday().number_days_from_monday()));
    let week_start = monday.with_time(Time::MIDNIGHT).assume_utc();
    let day_start = today.with_time(Time::MIDNIGHT).assume_utc();
    let window = |start: OffsetDateTime, end: OffsetDateTime| BregaTimeWindow {
        start: rfc(start),
        end: rfc(end),
        now: rfc(now),
    };
    let day = window(day_start, day_start + TimeDuration::days(1));
    let week = window(week_start, week_start + TimeDuration::weeks(1));
    let review = BregaReviewWeek {
        monday: monday.to_string(),
        start: rfc(week_start),
        end: rfc(week_start + TimeDuration::weeks(1)),
        today: today.to_string(),
        now: rfc(now),
    };
    let today_s = today.to_string();
    let habit_sid = ws.list_habits().unwrap()[0].sid;
    let mut n = TASKS;

    let runs = 21;
    let rows: Vec<(&str, (Duration, Duration))> = vec![
        (
            "task list (list_tasks + list_areas)",
            time(runs, || {
                assert!(ws.list_tasks().unwrap().len() >= TASKS);
                ws.list_areas().unwrap();
            }),
        ),
        (
            "task details (get + tracked + timer)",
            time(runs, || {
                ws.get_task(open_sid).unwrap();
                ws.task_tracked_seconds(open_sid, rfc(now)).unwrap();
                ws.current_timer().unwrap();
            }),
        ),
        (
            "timer screen (today + blocks + focus)",
            time(runs, || {
                ws.time_totals(day.clone()).unwrap();
                ws.list_time_blocks().unwrap();
                ws.focus_status().unwrap();
            }),
        ),
        (
            "timer totals this week",
            time(runs, || {
                ws.time_totals(week.clone()).unwrap();
            }),
        ),
        (
            "weekly review",
            time(runs, || {
                ws.weekly_review(review.clone()).unwrap();
            }),
        ),
        (
            "habits overview",
            time(runs, || {
                ws.habit_overview(today_s.clone()).unwrap();
            }),
        ),
        (
            "add task",
            time(runs, || {
                n += 1;
                ws.add_task(task(n, today, &[])).unwrap();
            }),
        ),
        (
            "edit task",
            time(runs, || {
                n += 1;
                ws.modify_task(open_sid, retitle(format!("Edited {n}")))
                    .unwrap();
            }),
        ),
        (
            "start + stop timer",
            time(runs, || {
                let t = ws
                    .start_timer(BregaNewTimeBlock {
                        title: "Bench".into(),
                        task_sid: Some(open_sid),
                        project_id: None,
                        notes: None,
                    })
                    .unwrap();
                ws.stop_timer(t.sid).unwrap();
            }),
        ),
        (
            "check off + undo habit",
            time(runs, || {
                ws.log_habit_day(habit_sid, today_s.clone()).unwrap();
                ws.undo_habit_day(habit_sid, today_s.clone()).unwrap();
            }),
        ),
    ];

    eprintln!("\n{:<42} {:>9} {:>9}", "core call", "median", "max");
    for (name, (median, max)) in &rows {
        eprintln!("{name:<42} {:>7.1}ms {:>7.1}ms", ms(*median), ms(*max));
    }
    let over: Vec<_> = rows.iter().filter(|(_, (m, _))| *m > CORE_BUDGET).collect();
    assert!(
        over.is_empty(),
        "over the {CORE_BUDGET:?} core budget: {over:?}"
    );

    sync_calls_fit_the_budget(&ws, open_sid, &key, dir.path());
}

/// Sync (#242) runs in the background but holds the vault, so an action can
/// wait for the sync call in progress: each call must fit the whole 100 ms
/// action budget.
fn sync_calls_fit_the_budget(ws: &Arc<Workspace>, sid: u32, key: &[u8], dir: &std::path::Path) {
    const SYNC_BUDGET: Duration = Duration::from_millis(100);
    const BLOBS_PER_CALL: u32 = 8;
    /// Push the whole outbox; the slowest call.
    fn drain(ws: &Workspace) -> (usize, Duration) {
        let (mut blobs, mut slowest, mut collect) = (0, Duration::ZERO, true);
        loop {
            let start = Instant::now();
            let out = ws.sync_outbound(collect, BLOBS_PER_CALL).unwrap();
            slowest = slowest.max(start.elapsed());
            collect = false;
            for b in &out.blobs {
                ws.sync_mark_pushed(b.mark).unwrap();
            }
            blobs += out.blobs.len();
            if !out.more {
                return (blobs, slowest);
            }
        }
    }

    // The fixture wrote rows directly since its last collect; reported, not
    // budgeted (a one-off catch-up, as after an upgrade).
    let start = Instant::now();
    let collected = ws.sync_collect_local_changes().unwrap().len();
    eprintln!(
        "\ncatch-up collect: {collected} events in {:.1?}",
        start.elapsed()
    );
    let (blobs, first_drain) = drain(ws);
    eprintln!("initial outbox: {blobs} blobs, slowest call {first_drain:.1?}");

    // A second device (a restored copy) that has caught up.
    let bak = dir.join("perf.bregabak").to_string_lossy().to_string();
    ws.create_backup(bak.clone()).unwrap();
    let other = dir.join("other-library").to_string_lossy().to_string();
    let b = brega_uniffi::restore_library_backup_with_key(
        bak,
        other,
        new_library_key().unwrap(),
        key.to_vec(),
    )
    .unwrap();
    b.sync_apply_pulled(Vec::new(), b"0".to_vec(), false)
        .unwrap();
    let (_, relay) = drain(&b);
    let b_sid = b.list_tasks().unwrap()[0].sid;

    let runs = 21;
    let mut n = 0;
    let outbound = time(runs, || {
        n += 1;
        ws.modify_task(sid, retitle(format!("Synced {n}"))).unwrap();
        let out = ws.sync_outbound(true, BLOBS_PER_CALL).unwrap();
        ws.sync_mark_pushed(out.blobs.last().unwrap().mark).unwrap();
    });
    let mut apply = Vec::new();
    for i in 0..runs {
        b.modify_task(b_sid, retitle(format!("Remote {i}")))
            .unwrap();
        let out = b.sync_outbound(true, BLOBS_PER_CALL).unwrap();
        b.sync_mark_pushed(out.blobs.last().unwrap().mark).unwrap();
        let blobs: Vec<Vec<u8>> = out.blobs.into_iter().map(|b| b.data).collect();
        let start = Instant::now();
        ws.sync_apply_pulled(blobs, i.to_be_bytes().to_vec(), false)
            .unwrap();
        apply.push(start.elapsed());
    }
    apply.sort();
    let rows = [
        ("outbox drain, slowest call", (first_drain, first_drain)),
        ("restored copy relay, slowest call", (relay, relay)),
        ("outbound after an edit (collect)", outbound),
        ("apply a pulled change", (apply[runs / 2], apply[runs - 1])),
    ];
    eprintln!("\n{:<42} {:>9} {:>9}", "sync call", "median", "max");
    for (name, (median, max)) in &rows {
        eprintln!("{name:<42} {:>7.1}ms {:>7.1}ms", ms(*median), ms(*max));
    }
    let over: Vec<_> = rows.iter().filter(|(_, (m, _))| *m > SYNC_BUDGET).collect();
    assert!(over.is_empty(), "over the {SYNC_BUDGET:?} budget: {over:?}");
}
