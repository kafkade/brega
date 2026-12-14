//! End-to-end tests for the sync-time state-diff substrate.
//!
//! These exercise [`brega_storage::sync`] across two vaults that share a
//! Vault Key and vault id (the onboarding outcome), passing the signed
//! event frames between them by value (the role the network transport
//! plays in production). They assert clean one-way propagation, a clean
//! offline merge of disjoint edits, and that the wire frames carry no
//! plaintext.

#![allow(clippy::expect_used, clippy::unwrap_used, clippy::panic)]

use std::path::Path;

use brega_core::domain::area::{AreaPatch, NewArea};
use brega_core::domain::task::{NewTask, Priority, TaskPatch};
use brega_core::domain::urgency::UrgencyConfig;
use brega_core::event::EventOp;
use brega_core::vault::VaultKey;
use brega_storage::repo::{area_repo, task_repo, task_reschedule_repo};
use brega_storage::sync;
use brega_storage::vault::{self, OpenVault};

/// Clone a vault key by value (test-only; production transfers the key
/// over the encrypted onboarding channel).
#[allow(clippy::missing_const_for_fn)]
fn clone_vault_key(v: &OpenVault) -> VaultKey {
    VaultKey::from_secret(v.vault_key().as_secret().clone_secret())
}

/// Create device A (fresh vault) and device B (same VK + vault id).
fn two_devices(dir: &Path) -> (OpenVault, OpenVault) {
    let path_a = dir.join("a.bregavault");
    let (a, secret_key) = vault::init(&path_a, b"password-a").expect("init a");
    let vk_b = clone_vault_key(&a);
    let vault_id = a.header().vault_id;
    let account_id = a.header().account_id;
    let path_b = dir.join("b.bregavault");
    let b = vault::init_with_key(
        &path_b,
        b"password-b",
        &secret_key,
        account_id,
        vault_id,
        vk_b,
        Some("device-b"),
    )
    .expect("init b");
    (a, b)
}

/// Ship every event `from` produced into `to` by value.
fn ship(from: &OpenVault, to: &OpenVault) -> usize {
    let events = sync::collect_local_changes(from).expect("collect");
    sync::ingest_events(to, &events).expect("ingest");
    events.len()
}

/// A realistic bidirectional sync round: each device first captures its
/// own local edits as events (the push phase), then ingests the other's
/// (the pull phase). Capturing before ingesting is what lets disjoint
/// concurrent edits field-merge instead of clobbering each other.
fn sync_round(a: &OpenVault, b: &OpenVault) {
    let ea = sync::collect_local_changes(a).expect("collect a");
    let eb = sync::collect_local_changes(b).expect("collect b");
    sync::ingest_events(b, &ea).expect("ingest into b");
    sync::ingest_events(a, &eb).expect("ingest into a");
}

#[test]
fn clean_one_way_propagation() {
    let dir = tempfile::tempdir().expect("tmp");
    let (a, b) = two_devices(dir.path());

    let task = task_repo::insert(
        a.connection(),
        &NewTask {
            title: "buy milk".into(),
            ..NewTask::default()
        },
        &UrgencyConfig::default(),
    )
    .expect("insert");

    let shipped = ship(&a, &b);
    assert!(shipped >= 2, "expected device + task events, got {shipped}");

    let on_b = task_repo::get_by_id(b.connection(), task.id)
        .expect("get")
        .expect("task present on b");
    assert_eq!(on_b.title, "buy milk");
}

#[test]
fn clean_offline_merge_disjoint_fields() {
    let dir = tempfile::tempdir().expect("tmp");
    let (a, b) = two_devices(dir.path());

    let task = task_repo::insert(
        a.connection(),
        &NewTask {
            title: "draft report".into(),
            ..NewTask::default()
        },
        &UrgencyConfig::default(),
    )
    .expect("insert");
    ship(&a, &b);
    ship(&b, &a);

    let sid_a = task_repo::get_by_id(a.connection(), task.id)
        .expect("get")
        .expect("present")
        .sid;
    let sid_b = task_repo::get_by_id(b.connection(), task.id)
        .expect("get")
        .expect("present")
        .sid;

    // Disjoint edits while "offline": A edits notes, B edits priority.
    task_repo::update(
        a.connection(),
        sid_a,
        &TaskPatch {
            notes: Some(Some("first pass".into())),
            ..Default::default()
        },
        &UrgencyConfig::default(),
    )
    .expect("update a");
    task_repo::update(
        b.connection(),
        sid_b,
        &TaskPatch {
            priority: Some(Some(Priority::High)),
            ..Default::default()
        },
        &UrgencyConfig::default(),
    )
    .expect("update b");

    sync_round(&a, &b);

    let final_a = task_repo::get_by_id(a.connection(), task.id)
        .expect("get")
        .expect("present");
    assert_eq!(final_a.notes.as_deref(), Some("first pass"));
    assert_eq!(final_a.priority, Some(Priority::High));
}

#[test]
fn wire_frames_are_ciphertext_only() {
    let dir = tempfile::tempdir().expect("tmp");
    let (a, _b) = two_devices(dir.path());

    task_repo::insert(
        a.connection(),
        &NewTask {
            title: "SECRETTITLE".into(),
            ..NewTask::default()
        },
        &UrgencyConfig::default(),
    )
    .expect("insert");

    let events = sync::collect_local_changes(&a).expect("collect");
    let frame = brega_sync::wire::encode_batch(&events).expect("encode");
    let needle = b"SECRETTITLE";
    assert!(
        !frame.windows(needle.len()).any(|w| w == needle),
        "plaintext title must not appear in the wire frame"
    );
}

/// A task known to both devices; returns its id and its sid on each.
fn shared_task(a: &OpenVault, b: &OpenVault) -> (uuid::Uuid, u32, u32) {
    let task = task_repo::insert(
        a.connection(),
        &NewTask {
            title: "plan trip".into(),
            ..NewTask::default()
        },
        &UrgencyConfig::default(),
    )
    .expect("insert");
    ship(a, b);
    ship(b, a);
    let sid = |v: &OpenVault| {
        task_repo::get_by_id(v.connection(), task.id)
            .expect("get")
            .expect("present")
            .sid
    };
    (task.id, sid(a), sid(b))
}

fn retitle(v: &OpenVault, sid: u32, title: &str) {
    task_repo::update(
        v.connection(),
        sid,
        &TaskPatch {
            title: Some(title.into()),
            ..Default::default()
        },
        &UrgencyConfig::default(),
    )
    .expect("update");
    // Distinct edit times.
    std::thread::sleep(std::time::Duration::from_millis(5));
}

fn title_on(v: &OpenVault, id: uuid::Uuid) -> Option<String> {
    task_repo::get_by_id(v.connection(), id)
        .expect("get")
        .map(|t| t.title)
}

fn lost_titles(v: &OpenVault, id: uuid::Uuid) -> Vec<String> {
    sync::field_history(v.connection(), brega_core::event::EntityKind::Task, id)
        .expect("history")
        .into_iter()
        .filter(|h| h.field == "title")
        .map(|h| match h.value {
            rusqlite::types::Value::Text(t) => t,
            other => panic!("unexpected {other:?}"),
        })
        .collect()
}

#[test]
fn concurrent_same_field_edits_converge_to_the_latest_and_keep_the_other() {
    // Either device may make the later edit; the result is the same.
    for later_on_b in [true, false] {
        let dir = tempfile::tempdir().expect("tmp");
        let (a, b) = two_devices(dir.path());
        let (id, sid_a, sid_b) = shared_task(&a, &b);

        if later_on_b {
            retitle(&a, sid_a, "plan trip to Lisbon");
            retitle(&b, sid_b, "plan trip to Tokyo");
        } else {
            retitle(&b, sid_b, "plan trip to Tokyo");
            retitle(&a, sid_a, "plan trip to Lisbon");
        }
        let (latest, other) = if later_on_b {
            ("plan trip to Tokyo", "plan trip to Lisbon")
        } else {
            ("plan trip to Lisbon", "plan trip to Tokyo")
        };

        sync_round(&a, &b);

        for v in [&a, &b] {
            assert_eq!(
                title_on(v, id).as_deref(),
                Some(latest),
                "same value on both"
            );
            assert_eq!(lost_titles(v, id), vec![other.to_owned()], "loser kept");
            assert!(
                sync::list_conflicts(v.connection())
                    .expect("list")
                    .is_empty(),
                "nothing left for review"
            );
        }
        // Settled: another round sends nothing and changes nothing.
        assert!(sync::collect_local_changes(&a).expect("collect").is_empty());
        assert!(sync::collect_local_changes(&b).expect("collect").is_empty());
    }
}

#[test]
fn concurrent_edits_converge_whatever_order_they_arrive_in() {
    let dir = tempfile::tempdir().expect("tmp");
    let (a, b) = two_devices(dir.path());
    let (id, sid_a, sid_b) = shared_task(&a, &b);
    retitle(&a, sid_a, "first");
    retitle(&b, sid_b, "second");
    // B pushes and A pulls before A has pushed anything.
    let eb = sync::collect_local_changes(&b).expect("collect b");
    let ea = sync::collect_local_changes(&a).expect("collect a");
    sync::ingest_events(&a, &eb).expect("a ingests");
    sync::ingest_events(&b, &ea).expect("b ingests");
    assert_eq!(title_on(&a, id), title_on(&b, id));
    assert_eq!(title_on(&a, id).as_deref(), Some("second"));
}

#[test]
fn a_delete_beats_a_concurrent_edit_on_both_devices() {
    use brega_core::domain::time_block::{BlockSource, NewTimeBlock, TimeBlockPatch};
    use brega_storage::repo::time_block_repo;

    let dir = tempfile::tempdir().expect("tmp");
    let (a, b) = two_devices(dir.path());
    let start = time::OffsetDateTime::from_unix_timestamp(1_780_000_000).unwrap();
    let block = time_block_repo::insert_completed(
        a.connection(),
        &NewTimeBlock {
            title: "writing".into(),
            task_id: None,
            project_id: None,
            notes: None,
            source: BlockSource::Timer,
        },
        start,
        start + time::Duration::hours(1),
    )
    .expect("block");
    ship(&a, &b);
    let sid_b = time_block_repo::list(b.connection(), true).expect("list")[0].sid;

    // Offline: A deletes the block; B renames it.
    time_block_repo::delete(a.connection(), block.sid).expect("delete on a");
    time_block_repo::update(
        b.connection(),
        sid_b,
        &TimeBlockPatch {
            title: Some("deep writing".into()),
            ..TimeBlockPatch::default()
        },
    )
    .expect("rename on b");
    sync_round(&a, &b);
    sync_round(&a, &b);

    for v in [&a, &b] {
        assert!(
            time_block_repo::list(v.connection(), true)
                .expect("list")
                .is_empty(),
            "deleted on both"
        );
        let kept: Vec<_> = sync::field_history(
            v.connection(),
            brega_core::event::EntityKind::TimeBlock,
            block.id,
        )
        .expect("history")
        .into_iter()
        .filter(|h| h.field == "title")
        .map(|h| h.value)
        .collect();
        assert_eq!(
            kept,
            vec![rusqlite::types::Value::Text("deep writing".into())],
            "the edit is kept"
        );
    }
}

#[test]
fn undoing_a_habit_day_on_both_devices_converges() {
    use brega_core::domain::habit::{HabitDirection, NewHabit};
    use brega_storage::repo::habit_repo;

    let dir = tempfile::tempdir().expect("tmp");
    let (a, b) = two_devices(dir.path());
    let habit = habit_repo::insert(
        a.connection(),
        &NewHabit {
            title: "read".into(),
            identity: None,
            cue: None,
            craving: None,
            response: None,
            reward: None,
            direction: HabitDirection::Build,
            cadence: "\"daily\"".into(),
            minimum: "\"boolean\"".into(),
            stack_after: None,
            stack_delay_s: 0,
            area_id: None,
            project_id: None,
        },
    )
    .expect("habit");
    let now = time::OffsetDateTime::now_utc();
    let day = now.date();
    habit_repo::log_day(a.connection(), habit.sid, day, now).expect("log");
    ship(&a, &b);
    let sid_b = habit_repo::list(b.connection(), false).expect("list")[0].sid;

    // Offline: A undoes the day; B undoes it and checks it again.
    habit_repo::undo_day(a.connection(), habit.sid, day, now).expect("undo a");
    habit_repo::undo_day(b.connection(), sid_b, day, now).expect("undo b");
    habit_repo::log_day(b.connection(), sid_b, day, now + time::Duration::seconds(1))
        .expect("log b");
    sync_round(&a, &b);
    sync_round(&a, &b);

    let done = |v: &OpenVault, sid| {
        habit_repo::status(v.connection(), sid, day)
            .expect("status")
            .done_today
    };
    assert_eq!(done(&a, habit.sid), done(&b, sid_b), "both devices agree");
    assert_eq!(
        habit_repo::get_entries(a.connection(), habit.sid)
            .expect("a")
            .len(),
        habit_repo::get_entries(b.connection(), sid_b)
            .expect("b")
            .len()
    );
}

// ── Mixed-version sync safety (R-13) ─────────────────────────────────
//
// A "newer build" is simulated by adding a nullable column to device A's
// table, as an additive migration would.

fn task_ids_on(v: &OpenVault) -> Vec<uuid::Uuid> {
    task_repo::list(v.connection(), false)
        .expect("list")
        .into_iter()
        .map(|t| t.id)
        .collect()
}

#[test]
fn older_device_applies_known_columns_of_newer_events() {
    let dir = tempfile::tempdir().expect("tmp");
    let (a, b) = two_devices(dir.path());
    let task = task_repo::insert(
        a.connection(),
        &NewTask {
            title: "old title".into(),
            ..NewTask::default()
        },
        &UrgencyConfig::default(),
    )
    .expect("insert");
    ship(&a, &b);
    ship(&b, &a);

    a.connection()
        .execute_batch("ALTER TABLE tasks ADD COLUMN future_points INTEGER")
        .expect("migrate a");
    a.connection()
        .execute(
            "UPDATE tasks SET title = 'new title', future_points = 90 WHERE id = ?1",
            [task.id.as_bytes().to_vec()],
        )
        .expect("edit a");
    let created = task_repo::insert(
        a.connection(),
        &NewTask {
            title: "created on newer build".into(),
            ..NewTask::default()
        },
        &UrgencyConfig::default(),
    )
    .expect("insert newer");

    ship(&a, &b);

    let on_b = task_repo::get_by_id(b.connection(), task.id)
        .expect("get")
        .expect("present");
    assert_eq!(on_b.title, "new title");
    assert!(
        task_repo::get_by_id(b.connection(), created.id)
            .expect("get")
            .is_some(),
        "a create carrying an unknown column must still materialize"
    );
    assert!(
        sync::list_conflicts(b.connection())
            .expect("list")
            .is_empty(),
        "unknown columns must not surface as conflicts"
    );
    assert!(
        sync::collect_local_changes(&b)
            .expect("collect b")
            .is_empty(),
        "ingesting newer events must not make the older device re-emit them"
    );
    assert_eq!(task_ids_on(&b).len(), 2);
}

#[test]
fn unknown_columns_round_trip_through_an_older_device() {
    let dir = tempfile::tempdir().expect("tmp");
    let (a, b) = two_devices(dir.path());
    let area = area_repo::insert(
        a.connection(),
        &NewArea {
            name: "home".into(),
            color: None,
            weekly_budget_minutes: None,
        },
    )
    .expect("insert area");
    ship(&a, &b);
    ship(&b, &a);

    a.connection()
        .execute_batch("ALTER TABLE areas ADD COLUMN future_quota INTEGER")
        .expect("migrate a");
    a.connection()
        .execute(
            "UPDATE areas SET future_quota = 180 WHERE id = ?1",
            [area.id.as_bytes().to_vec()],
        )
        .expect("set quota");
    ship(&a, &b);

    // The older device edits the row; `areas` materializes with INSERT OR
    // REPLACE, so the budget survives only if B's event carries it.
    area_repo::archive(b.connection(), area.id).expect("archive on b");
    ship(&b, &a);

    let (quota, archived): (Option<i64>, Option<String>) = a
        .connection()
        .query_row(
            "SELECT future_quota, archived_at FROM areas WHERE id = ?1",
            [area.id.as_bytes().to_vec()],
            |r| Ok((r.get(0)?, r.get(1)?)),
        )
        .expect("read area");
    assert_eq!(quota, Some(180), "newer column must round-trip");
    assert!(archived.is_some(), "older device's edit must apply");
    assert!(
        sync::list_conflicts(a.connection())
            .expect("list")
            .is_empty()
    );
}

#[test]
fn adding_a_nullable_column_emits_no_update_storm() {
    let dir = tempfile::tempdir().expect("tmp");
    let (a, b) = two_devices(dir.path());
    for title in ["one", "two", "three"] {
        task_repo::insert(
            a.connection(),
            &NewTask {
                title: title.into(),
                ..NewTask::default()
            },
            &UrgencyConfig::default(),
        )
        .expect("insert");
    }
    ship(&a, &b);
    ship(&b, &a);
    assert!(sync::collect_local_changes(&a).expect("settled").is_empty());

    a.connection()
        .execute_batch("ALTER TABLE tasks ADD COLUMN future_points INTEGER")
        .expect("migrate a");
    assert!(
        sync::collect_local_changes(&a).expect("collect").is_empty(),
        "upgrading must not emit an Update for every unchanged row"
    );

    let id = task_ids_on(&a)[0];
    a.connection()
        .execute(
            "UPDATE tasks SET future_points = 45 WHERE id = ?1",
            [id.as_bytes().to_vec()],
        )
        .expect("set estimate");
    let events = sync::collect_local_changes(&a).expect("collect");
    assert_eq!(events.len(), 1);
    match &events[0].event.op {
        EventOp::Update { fields } => assert_eq!(fields, &vec!["future_points".to_string()]),
        other => panic!("expected an update, got {other:?}"),
    }
}

#[test]
fn upgrading_an_older_device_keeps_values_it_carried() {
    let dir = tempfile::tempdir().expect("tmp");
    let (a, b) = two_devices(dir.path());
    let task = task_repo::insert(
        a.connection(),
        &NewTask {
            title: "carry me".into(),
            ..NewTask::default()
        },
        &UrgencyConfig::default(),
    )
    .expect("insert");
    ship(&a, &b);
    ship(&b, &a);

    // A is on a newer build and sets a column B doesn't have yet.
    a.connection()
        .execute_batch("ALTER TABLE tasks ADD COLUMN future_points INTEGER")
        .expect("migrate a");
    a.connection()
        .execute(
            "UPDATE tasks SET future_points = 8 WHERE id = ?1",
            [task.id.as_bytes().to_vec()],
        )
        .expect("set on a");
    ship(&a, &b);

    // B last synced on a build that recorded no column baseline. Its
    // upgrade records one (as `migrations::migrate` does) and then adds the
    // column, which starts NULL while B's journal holds 8.
    b.connection()
        .execute_batch("DELETE FROM sync_state WHERE key LIKE 'known_columns:%'")
        .expect("old build");
    sync::record_column_baseline(b.connection()).expect("baseline");
    b.connection()
        .execute_batch("ALTER TABLE tasks ADD COLUMN future_points INTEGER")
        .expect("migrate b");
    assert!(
        sync::collect_local_changes(&b)
            .expect("collect b")
            .is_empty(),
        "upgrading must not emit an update that clears the carried value"
    );
    let on_b: Option<i64> = b
        .connection()
        .query_row(
            "SELECT future_points FROM tasks WHERE id = ?1",
            [task.id.as_bytes().to_vec()],
            |r| r.get(0),
        )
        .expect("read b");
    assert_eq!(on_b, Some(8), "the carried value fills the new column");
}

#[test]
fn syncing_an_area_edit_keeps_its_tasks_assigned() {
    let dir = tempfile::tempdir().expect("tmp");
    let (a, b) = two_devices(dir.path());
    for v in [&a, &b] {
        v.connection()
            .execute_batch("PRAGMA foreign_keys = ON;")
            .expect("fk on");
    }
    let area = area_repo::insert(
        a.connection(),
        &NewArea {
            name: "home".into(),
            color: None,
            weekly_budget_minutes: None,
        },
    )
    .expect("area");
    let task = task_repo::insert(
        a.connection(),
        &NewTask {
            title: "fix sink".into(),
            area_id: Some(area.id),
            ..NewTask::default()
        },
        &UrgencyConfig::default(),
    )
    .expect("task");
    ship(&a, &b);
    ship(&b, &a);

    area_repo::update(
        b.connection(),
        area.id,
        &AreaPatch {
            weekly_budget_minutes: Some(Some(180)),
            ..AreaPatch::default()
        },
    )
    .expect("budget on b");
    ship(&b, &a);

    let on_a = task_repo::get_by_id(a.connection(), task.id)
        .expect("get")
        .expect("present");
    assert_eq!(on_a.area_id, Some(area.id), "task must stay in its area");
    let area_a = area_repo::get_by_id(a.connection(), area.id)
        .expect("get area")
        .expect("present");
    assert_eq!(area_a.weekly_budget_minutes, Some(180));
    assert!(
        sync::collect_local_changes(&a)
            .expect("collect a")
            .is_empty(),
        "applying the remote edit must not produce local changes"
    );
}

#[test]
fn estimate_and_area_assignment_sync_between_devices() {
    let dir = tempfile::tempdir().expect("tmp");
    let (a, b) = two_devices(dir.path());
    let area = area_repo::insert(
        a.connection(),
        &NewArea {
            name: "work".into(),
            color: None,
            weekly_budget_minutes: Some(600),
        },
    )
    .expect("area");
    let task = task_repo::insert(
        a.connection(),
        &NewTask {
            title: "write spec".into(),
            estimate_minutes: Some(90),
            ..NewTask::default()
        },
        &UrgencyConfig::default(),
    )
    .expect("task");
    ship(&a, &b);

    let sid_b = task_repo::get_by_id(b.connection(), task.id)
        .expect("get")
        .expect("present")
        .sid;
    task_repo::update(
        b.connection(),
        sid_b,
        &TaskPatch {
            area_id: Some(Some(area.id)),
            estimate_minutes: Some(Some(120)),
            ..TaskPatch::default()
        },
        &UrgencyConfig::default(),
    )
    .expect("edit on b");
    ship(&b, &a);

    let on_a = task_repo::get_by_id(a.connection(), task.id)
        .expect("get")
        .expect("present");
    assert_eq!(on_a.estimate_minutes, Some(120));
    assert_eq!(on_a.area_id, Some(area.id));
    let area_b = area_repo::get_by_id(b.connection(), area.id)
        .expect("get")
        .expect("present");
    assert_eq!(area_b.weekly_budget_minutes, Some(600));
}

#[test]
fn estimate_budget_and_assignment_survive_reopening_the_vault() {
    let dir = tempfile::tempdir().expect("tmp");
    let path = dir.path().join("v.bregavault");
    let (v, secret_key) = vault::init(&path, b"password").expect("init");
    let area = area_repo::insert(
        v.connection(),
        &NewArea {
            name: "home".into(),
            color: None,
            weekly_budget_minutes: Some(180),
        },
    )
    .expect("area");
    let task = task_repo::insert(
        v.connection(),
        &NewTask {
            title: "fix sink".into(),
            area_id: Some(area.id),
            estimate_minutes: Some(45),
            ..NewTask::default()
        },
        &UrgencyConfig::default(),
    )
    .expect("task");
    drop(v);

    let v = vault::open(&path, b"password", &secret_key).expect("reopen");
    let t = task_repo::get_by_id(v.connection(), task.id)
        .expect("get")
        .expect("present");
    assert_eq!((t.estimate_minutes, t.area_id), (Some(45), Some(area.id)));
    let a = area_repo::get_by_id(v.connection(), area.id)
        .expect("get")
        .expect("present");
    assert_eq!(a.weekly_budget_minutes, Some(180));
}

#[test]
fn concurrent_reschedules_on_two_devices_are_both_kept() {
    let dir = tempfile::tempdir().expect("tmp");
    let (a, b) = two_devices(dir.path());
    let task = task_repo::insert(
        a.connection(),
        &NewTask {
            title: "file taxes".into(),
            scheduled_for: Some("2026-06-01".into()),
            ..NewTask::default()
        },
        &UrgencyConfig::default(),
    )
    .expect("insert");
    ship(&a, &b);
    ship(&b, &a);

    let move_to = |v: &OpenVault, day: &str| {
        let sid = task_repo::get_by_id(v.connection(), task.id)
            .expect("get")
            .expect("present")
            .sid;
        task_repo::update(
            v.connection(),
            sid,
            &TaskPatch {
                scheduled_for: Some(Some(day.into())),
                ..TaskPatch::default()
            },
            &UrgencyConfig::default(),
        )
        .expect("move");
    };
    move_to(&a, "2026-06-03");
    move_to(&b, "2026-06-05");
    sync_round(&a, &b);

    for v in [&a, &b] {
        let rows = task_reschedule_repo::list_for_task(v.connection(), task.id).expect("log");
        assert_eq!(rows.len(), 2, "both devices' moves are kept");
    }
}

// ── Unknown entity kinds (#251, N-03) ────────────────────────────────

/// Rename the entity kind inside a one-event wire batch (same length), as a
/// kind added by a newer build would look to this one.
fn with_kind(mut batch: Vec<u8>, from: &str, to: &str) -> Vec<u8> {
    assert_eq!(from.len(), to.len());
    let mut needle = u32::try_from(from.len()).unwrap().to_le_bytes().to_vec();
    needle.extend_from_slice(from.as_bytes());
    let at = batch
        .windows(needle.len())
        .position(|w| w == needle.as_slice())
        .expect("kind in frame");
    batch[at + 4..at + 4 + to.len()].copy_from_slice(to.as_bytes());
    batch
}

fn task_events(v: &OpenVault, titles: &[&str]) -> Vec<brega_core::event::SignedEvent> {
    for t in titles {
        task_repo::insert(
            v.connection(),
            &NewTask {
                title: (*t).into(),
                ..NewTask::default()
            },
            &UrgencyConfig::default(),
        )
        .expect("insert");
    }
    sync::collect_local_changes(v)
        .expect("collect")
        .into_iter()
        .filter(|e| e.event.entity_kind == brega_core::event::EntityKind::Task)
        .collect()
}

#[test]
fn older_build_keeps_syncing_past_an_unknown_entity_kind() {
    let dir = tempfile::tempdir().expect("tmp");
    let (a, b) = two_devices(dir.path());
    ship(&a, &b); // device rows
    let events = task_events(&a, &["first", "from the future", "third"]);
    assert_eq!(events.len(), 3);

    // The middle event's kind is unknown to B.
    let frames: Vec<Vec<u8>> = events
        .iter()
        .enumerate()
        .map(|(i, e)| {
            let batch = brega_sync::wire::encode_batch(std::slice::from_ref(e)).unwrap();
            if i == 1 {
                with_kind(batch, "task", "tasq")
            } else {
                batch
            }
        })
        .collect();
    let mut decoded = brega_sync::wire::DecodedBatch::default();
    for f in &frames {
        let d = brega_sync::wire::decode_batch_tolerant(f).expect("tolerant decode");
        decoded.events.extend(d.events);
        decoded.retained.extend(d.retained);
    }
    let summary = sync::ingest_batch(&b, &decoded).expect("ingest");
    assert_eq!(summary.applied, 2);
    assert_eq!(summary.retained, 1);

    let titles: Vec<String> = task_repo::list(b.connection(), false)
        .unwrap()
        .into_iter()
        .map(|t| t.title)
        .collect();
    assert!(titles.contains(&"first".to_string()) && titles.contains(&"third".to_string()));
    assert!(!titles.contains(&"from the future".to_string()));

    // Seeing the same batch again retains nothing new.
    let again = sync::ingest_batch(&b, &decoded).expect("re-ingest");
    assert_eq!((again.applied, again.retained), (0, 0));
}

#[test]
fn retained_events_apply_after_upgrade_without_user_action() {
    let dir = tempfile::tempdir().expect("tmp");
    let (a, b) = two_devices(dir.path());
    ship(&a, &b);
    let events = task_events(&a, &["kept for later"]);
    let frame = brega_sync::wire::encode_batch(&events).unwrap();

    // An older build retained this event; this build knows its kind.
    let retained = brega_sync::wire::DecodedBatch {
        events: Vec::new(),
        retained: vec![brega_sync::wire::RetainedEvent {
            event_id: events[0].event.id,
            entity_kind: "task".into(),
            frame,
        }],
    };
    assert_eq!(sync::ingest_batch(&b, &retained).unwrap().retained, 1);
    assert!(
        task_repo::list(b.connection(), false)
            .unwrap()
            .iter()
            .any(|t| t.title == "kept for later"),
        "the next ingest replays it"
    );
    let count: i64 = b
        .connection()
        .query_row("SELECT count(*) FROM sync_retained_events", [], |r| {
            r.get(0)
        })
        .unwrap();
    assert_eq!(count, 0, "replayed events leave the retained set");

    // Later syncs don't apply it twice.
    sync::ingest_events(&b, &events).unwrap();
    assert_eq!(task_repo::list(b.connection(), false).unwrap().len(), 1);
}

#[test]
fn retained_events_apply_when_the_upgraded_vault_opens() {
    let dir = tempfile::tempdir().expect("tmp");
    let path_a = dir.path().join("a.bregavault");
    let path_b = dir.path().join("b.bregavault");
    let (a, sk) = vault::init(&path_a, b"password-a").expect("init a");
    let b = vault::init_with_key(
        &path_b,
        b"password-b",
        &sk,
        a.header().account_id,
        a.header().vault_id,
        clone_vault_key(&a),
        Some("device-b"),
    )
    .expect("init b");
    ship(&a, &b);
    let events = task_events(&a, &["waiting for upgrade"]);

    // An older build of B stored the event aside; nothing new arrives later.
    b.connection()
        .execute(
            "INSERT INTO sync_retained_events (event_id, entity_kind, frame, received_at)
             VALUES (?1, 'task', ?2, '2026-01-01T00:00:00.000000000Z')",
            rusqlite::params![
                events[0].event.id.as_bytes().to_vec(),
                brega_sync::wire::encode_batch(&events).unwrap()
            ],
        )
        .expect("retain");
    b.lock();

    let b = vault::open(&path_b, b"password-b", &sk).expect("reopen b");
    assert!(
        task_repo::list(b.connection(), false)
            .unwrap()
            .iter()
            .any(|t| t.title == "waiting for upgrade"),
        "opening the upgraded vault applies retained events"
    );
}

#[test]
fn a_retained_event_that_cannot_apply_is_dropped_without_blocking_sync() {
    let dir = tempfile::tempdir().expect("tmp");
    let (a, b) = two_devices(dir.path());
    ship(&a, &b);
    let bad = task_events(&a, &["forged"]);
    let mut frame = brega_sync::wire::encode_batch(&bad).unwrap();
    let sig_byte = frame.len() - 32 - 10; // inside the signature
    frame[sig_byte] ^= 0xFF;
    b.connection()
        .execute(
            "INSERT INTO sync_retained_events (event_id, entity_kind, frame, received_at)
             VALUES (?1, 'task', ?2, '2026-01-01T00:00:00.000000000Z')",
            rusqlite::params![bad[0].event.id.as_bytes().to_vec(), frame],
        )
        .expect("retain");

    let fresh = task_events(&a, &["fresh"]);
    let summary = sync::ingest_events(&b, &fresh).expect("ingest is not blocked");
    assert_eq!(summary.applied, 1);
    let titles: Vec<String> = task_repo::list(b.connection(), false)
        .unwrap()
        .into_iter()
        .map(|t| t.title)
        .collect();
    assert_eq!(titles, vec!["fresh".to_string()]);
    let left: i64 = b
        .connection()
        .query_row("SELECT count(*) FROM sync_retained_events", [], |r| {
            r.get(0)
        })
        .unwrap();
    assert_eq!(left, 0, "the unusable event is dropped");
}

#[test]
fn two_devices_reconciling_one_focus_session_log_its_time_once() {
    use brega_core::domain::focus::{FocusConfig, FocusState, NewFocusSession};
    use brega_core::domain::time_block::BlockSource;
    use brega_storage::repo::{focus_repo, time_block_repo};
    use time::{Duration, OffsetDateTime, UtcOffset};

    let dir = tempfile::tempdir().expect("tmp");
    let (a, b) = two_devices(dir.path());
    let start = OffsetDateTime::from_unix_timestamp(1_780_000_000).unwrap();
    let new = NewFocusSession {
        task_id: None,
        project_id: None,
        planned_cycles: 1,
        config: FocusConfig::default(),
    };
    focus_repo::start(a.connection(), &new, start, UtcOffset::UTC).expect("start");
    ship(&a, &b);

    // Both devices come back after the interval ran out, before syncing.
    let later = start + Duration::hours(2);
    for v in [&a, &b] {
        assert!(
            focus_repo::reconcile_active(v.connection(), later, UtcOffset::UTC)
                .expect("reconcile")
                .is_none()
        );
    }
    sync_round(&a, &b);
    sync_round(&a, &b);

    for v in [&a, &b] {
        let focus: Vec<_> = time_block_repo::list(v.connection(), true)
            .unwrap()
            .into_iter()
            .filter(|t| t.source == BlockSource::Pomodoro)
            .collect();
        assert_eq!(focus.len(), 1, "one block on each device");
        assert_eq!(focus[0].duration(), Some(Duration::minutes(25)));
        let session = focus_repo::list_range(
            v.connection(),
            "2000-01-01T00:00:00Z",
            "2100-01-01T00:00:00Z",
        )
        .unwrap();
        assert_eq!(session[0].state, FocusState::Completed);
    }
}

#[test]
fn habit_days_logged_on_two_devices_merge_into_one_streak() {
    use brega_core::domain::habit::{HabitDirection, NewHabit};
    use brega_storage::repo::habit_repo;
    use time::macros::{date, datetime};

    let dir = tempfile::tempdir().expect("tmp");
    let (a, b) = two_devices(dir.path());
    let habit = habit_repo::insert(
        a.connection(),
        &NewHabit {
            title: "read".into(),
            identity: None,
            cue: None,
            craving: None,
            response: None,
            reward: None,
            direction: HabitDirection::Build,
            cadence: "\"daily\"".into(),
            minimum: "\"boolean\"".into(),
            stack_after: None,
            stack_delay_s: 0,
            area_id: None,
            project_id: None,
        },
    )
    .expect("habit");
    ship(&a, &b);
    let sid_b = habit_repo::list(b.connection(), false).unwrap()[0].sid;

    // Offline: A (New York) logs 1 and 2 March; B (Tokyo) also logs 2 March
    // and then 3 March, which in Tokyo starts while New York is on the 2nd.
    let ny = datetime!(2026-03-02 12:00 UTC);
    habit_repo::log_day(
        a.connection(),
        habit.sid,
        date!(2026 - 03 - 01),
        ny - time::Duration::days(1),
    )
    .unwrap();
    habit_repo::log_day(a.connection(), habit.sid, date!(2026 - 03 - 02), ny).unwrap();
    habit_repo::log_day(
        b.connection(),
        sid_b,
        date!(2026 - 03 - 02),
        datetime!(2026-03-02 01:00 UTC),
    )
    .unwrap();
    habit_repo::log_day(
        b.connection(),
        sid_b,
        date!(2026 - 03 - 03),
        datetime!(2026-03-02 16:00 UTC),
    )
    .unwrap();
    sync_round(&a, &b);
    sync_round(&a, &b);

    for (v, sid) in [(&a, habit.sid), (&b, sid_b)] {
        let entries = habit_repo::get_entries(v.connection(), sid).unwrap();
        assert_eq!(
            entries.len(),
            3,
            "2 March logged on both devices is one entry"
        );
        // New York is still on 2 March: Tokyo's 3rd counts toward the best
        // streak but not yet the current one.
        let ny_view = habit_repo::status(v.connection(), sid, date!(2026 - 03 - 02)).unwrap();
        assert_eq!((ny_view.current_streak, ny_view.best_streak), (2, 3));
        let tokyo_view = habit_repo::status(v.connection(), sid, date!(2026 - 03 - 03)).unwrap();
        assert_eq!((tokyo_view.current_streak, tokyo_view.days_done), (3, 3));
    }
}

/// Pomodoro blocks on `v`, by id, with their durations.
fn focus_blocks(v: &OpenVault) -> Vec<(uuid::Uuid, Option<time::Duration>)> {
    use brega_core::domain::time_block::BlockSource;
    let mut blocks: Vec<_> = brega_storage::repo::time_block_repo::list(v.connection(), true)
        .unwrap()
        .into_iter()
        .filter(|t| t.source == BlockSource::Pomodoro)
        .map(|t| (t.id, t.duration()))
        .collect();
    blocks.sort_by_key(|b| b.0);
    blocks
}

#[test]
fn focus_two_devices_offline() {
    use brega_core::domain::focus::{FocusCommand, FocusConfig, NewFocusSession};
    use brega_storage::repo::focus_repo;
    use time::{Duration, OffsetDateTime, UtcOffset};

    // Spec 001 D3: one session paused on one device and stopped on the other
    // while both are offline, in either real-time order.
    for pause_first in [true, false] {
        let dir = tempfile::tempdir().expect("tmp");
        let (a, b) = two_devices(dir.path());
        let start = OffsetDateTime::from_unix_timestamp(1_780_000_000).unwrap();
        let new = NewFocusSession {
            task_id: None,
            project_id: None,
            planned_cycles: 1,
            config: FocusConfig::default(),
        };
        let session =
            focus_repo::start(a.connection(), &new, start, UtcOffset::UTC).expect("start");
        ship(&a, &b);
        let sid_b = focus_repo::get_active(b.connection()).unwrap().unwrap().sid;

        let pause = || {
            focus_repo::apply(
                a.connection(),
                session.sid,
                FocusCommand::Pause,
                start + Duration::minutes(10),
                UtcOffset::UTC,
            )
            .expect("pause on a");
        };
        let stop = || {
            focus_repo::apply(
                b.connection(),
                sid_b,
                FocusCommand::Stop,
                start + Duration::minutes(15),
                UtcOffset::UTC,
            )
            .expect("stop on b");
        };
        if pause_first {
            pause();
            std::thread::sleep(std::time::Duration::from_millis(5));
            stop();
        } else {
            stop();
            std::thread::sleep(std::time::Duration::from_millis(5));
            pause();
        }
        sync_round(&a, &b);
        sync_round(&a, &b);

        let on = |v: &OpenVault| {
            let s = focus_repo::list_range(
                v.connection(),
                "2000-01-01T00:00:00Z",
                "2100-01-01T00:00:00Z",
            )
            .unwrap();
            assert_eq!(s.len(), 1, "one session");
            (s[0].id, s[0].state, s[0].ended_at)
        };
        assert_eq!(
            on(&a),
            on(&b),
            "pause_first={pause_first}: one state on both"
        );
        let blocks = focus_blocks(&a);
        assert_eq!(blocks, focus_blocks(&b), "pause_first={pause_first}");
        assert_eq!(blocks.len(), 1, "pause_first={pause_first}: credited once");
        let credited: Duration = blocks.iter().filter_map(|b| b.1).sum();
        assert!(
            credited <= Duration::minutes(15),
            "pause_first={pause_first}: credited {credited} exceeds the 15 min span"
        );
    }
}

#[test]
fn offline_edits_100_each() {
    // SC-002: 100 offline edits per device, 10 of them to the same fields.
    let dir = tempfile::tempdir().expect("tmp");
    let (a, b) = two_devices(dir.path());
    let shared: Vec<uuid::Uuid> = (0..10)
        .map(|i| {
            task_repo::insert(
                a.connection(),
                &NewTask {
                    title: format!("shared {i}"),
                    ..NewTask::default()
                },
                &UrgencyConfig::default(),
            )
            .expect("insert")
            .id
        })
        .collect();
    ship(&a, &b);
    let sid = |v: &OpenVault, id| {
        task_repo::get_by_id(v.connection(), id)
            .unwrap()
            .unwrap()
            .sid
    };
    for (device, name) in [(&a, "a"), (&b, "b")] {
        for (i, id) in shared.iter().enumerate() {
            task_repo::update(
                device.connection(),
                sid(device, *id),
                &TaskPatch {
                    title: Some(format!("{name} {i}")),
                    ..Default::default()
                },
                &UrgencyConfig::default(),
            )
            .expect("update");
        }
        for i in 0..90 {
            task_repo::insert(
                device.connection(),
                &NewTask {
                    title: format!("{name} new {i}"),
                    ..NewTask::default()
                },
                &UrgencyConfig::default(),
            )
            .expect("insert");
        }
        std::thread::sleep(std::time::Duration::from_millis(5));
    }
    sync_round(&a, &b);
    sync_round(&a, &b);

    let mut ids_a = task_ids_on(&a);
    let mut ids_b = task_ids_on(&b);
    ids_a.sort();
    ids_b.sort();
    assert_eq!(ids_a.len(), 190);
    assert_eq!(ids_a, ids_b, "no lost tasks");
    for (i, id) in shared.iter().enumerate() {
        let expected = format!("b {i}");
        assert_eq!(title_on(&a, *id).as_deref(), Some(expected.as_str()));
        assert_eq!(title_on(&b, *id).as_deref(), Some(expected.as_str()));
        for v in [&a, &b] {
            assert!(
                lost_titles(v, *id).contains(&format!("a {i}")),
                "the losing edit is kept in history"
            );
        }
    }
}
