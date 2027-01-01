//! The app's sync transport boundary (#242): devices exchanging sealed blobs
//! through a shared, append-only feed (the role `CloudKit` plays in
//! production), via [`brega_storage::sync::transport`].
//!
//! Devices after the first are clones restored from a backup, the app's
//! only way to put a vault on a second device today.

#![allow(
    clippy::expect_used,
    clippy::unwrap_used,
    clippy::panic,
    clippy::missing_const_for_fn
)]

use std::path::Path;

use brega_core::domain::task::{NewTask, TaskPatch};
use brega_core::domain::urgency::UrgencyConfig;
use brega_core::event::{EntityKind, SignedEvent};
use brega_core::vault::VaultKey;
use brega_storage::Error;
use brega_storage::backup;
use brega_storage::library;
use brega_storage::repo::task_repo;
use brega_storage::sync::{self, transport};
use brega_storage::vault::{OpenVault, Unlock};
use kafkade_crypt::DatabaseKey;
use sha2::{Digest as _, Sha256};
use uuid::Uuid;

/// The transport: blobs in first-push order; pushing a known id is a no-op.
/// A cursor is the 8-byte position after the last blob pulled.
#[derive(Default)]
struct Feed {
    blobs: Vec<(String, Vec<u8>)>,
}

impl Feed {
    fn push(&mut self, blob: &transport::OutboundBlob) {
        if !self.blobs.iter().any(|(id, _)| id == &blob.id) {
            self.blobs.push((blob.id.clone(), blob.data.clone()));
        }
    }

    fn pull(&self, cursor: Option<&[u8]>, page: usize) -> (Vec<Vec<u8>>, Vec<u8>, bool) {
        let from = cursor.map_or(0, |c| {
            usize::try_from(u64::from_be_bytes(c.try_into().expect("8 bytes"))).unwrap()
        });
        let to = (from + page).min(self.blobs.len());
        let blobs = self.blobs[from..to]
            .iter()
            .map(|(_, d)| d.clone())
            .collect();
        (
            blobs,
            (to as u64).to_be_bytes().to_vec(),
            to < self.blobs.len(),
        )
    }
}

fn key_of(v: &OpenVault) -> VaultKey {
    VaultKey::from_secret(v.vault_key().as_secret().clone_secret())
}

// Every device is a library (spec 003), as in the app.
fn folder(dir: &Path, name: &str) -> std::path::PathBuf {
    dir.join("libraries").join(name)
}

/// A fixed key per device name, so a test can reopen a device's library.
fn key_for(name: &str) -> DatabaseKey {
    DatabaseKey::from_bytes(&Sha256::digest(name.as_bytes()).into())
}

fn create_device(
    dir: &Path,
    name: &str,
    label: Option<&str>,
) -> Result<(OpenVault, brega_core::vault::RecoveryCode), Error> {
    library::create(&folder(dir, name), &key_for(name), label)
}

fn first_device(dir: &Path) -> OpenVault {
    create_device(dir, "a", Some("a")).expect("create").0
}

/// A second device: `from`'s backup restored as a clone.
fn clone_of(from: &OpenVault, dir: &Path, name: &str) -> OpenVault {
    let bak = dir.join(format!("{name}.bregabak"));
    // As the app does: collect before backing up, so the journal matches.
    sync::collect_local_changes(from).expect("collect");
    backup::create(from, &bak).expect("backup");
    backup::restore_into_library(
        &bak,
        &folder(dir, name),
        &key_for(name),
        Unlock::Key(key_of(from)),
    )
    .expect("restore")
}

fn pull_all(v: &OpenVault, feed: &Feed) -> sync::IngestSummary {
    let mut total = sync::IngestSummary::default();
    loop {
        let cursor = transport::cursor(v).expect("cursor");
        let (blobs, next, more) = feed.pull(cursor.as_deref(), 2);
        let s = transport::apply_pulled(v, &blobs, &next, more).expect("apply");
        total.applied += s.applied;
        total.conflicts += s.conflicts;
        total.retained += s.retained;
        if !more {
            return total;
        }
    }
}

fn push_all(v: &OpenVault, feed: &mut Feed) -> usize {
    let mut pushed = 0;
    let mut collect = true;
    loop {
        let out = transport::outbound(v, collect, 2).expect("outbound");
        collect = false;
        for blob in &out.blobs {
            feed.push(blob);
            transport::mark_pushed(v, blob.mark).expect("mark");
            pushed += 1;
        }
        if !out.more {
            return pushed;
        }
    }
}

/// One app sync round: pull everything, then push.
fn sync_round(v: &OpenVault, feed: &mut Feed) {
    pull_all(v, feed);
    push_all(v, feed);
}

/// Sync every device until a full pass moves nothing.
fn settle(devices: &[&OpenVault], feed: &mut Feed) {
    for _ in 0..4 {
        let before = feed.blobs.len();
        for v in devices {
            sync_round(v, feed);
        }
        if feed.blobs.len() == before {
            return;
        }
    }
    panic!("sync did not settle");
}

fn add_task(v: &OpenVault, title: &str) -> Uuid {
    task_repo::insert(
        v.connection(),
        &NewTask {
            title: title.into(),
            ..NewTask::default()
        },
        &UrgencyConfig::default(),
    )
    .expect("insert")
    .id
}

fn edit(v: &OpenVault, id: Uuid, patch: &TaskPatch) {
    let sid = task_repo::get_by_id(v.connection(), id)
        .expect("get")
        .expect("present")
        .sid;
    task_repo::update(v.connection(), sid, patch, &UrgencyConfig::default()).expect("update");
    // Distinct edit times, so the later edit is well defined.
    std::thread::sleep(std::time::Duration::from_millis(5));
}

fn retitle(v: &OpenVault, id: Uuid, title: &str) {
    edit(
        v,
        id,
        &TaskPatch {
            title: Some(title.into()),
            ..Default::default()
        },
    );
}

fn renote(v: &OpenVault, id: Uuid, notes: &str) {
    edit(
        v,
        id,
        &TaskPatch {
            notes: Some(Some(notes.into())),
            ..Default::default()
        },
    );
}

fn task(v: &OpenVault, id: Uuid) -> Option<brega_core::domain::task::Task> {
    task_repo::get_by_id(v.connection(), id).expect("get")
}

fn titles(v: &OpenVault) -> Vec<String> {
    let mut t: Vec<String> = task_repo::list(v.connection(), false)
        .expect("list")
        .into_iter()
        .map(|t| t.title)
        .collect();
    t.sort();
    t
}

fn lost_titles(v: &OpenVault, id: Uuid) -> Vec<String> {
    sync::field_history(v.connection(), EntityKind::Task, id)
        .expect("history")
        .into_iter()
        .filter(|h| h.field == "title")
        .map(|h| match h.value {
            rusqlite::types::Value::Text(t) => t,
            other => panic!("unexpected {other:?}"),
        })
        .collect()
}

/// Events inside the feed's blobs, in feed order (test-only: opens blobs
/// with the vault key).
fn feed_events(v: &OpenVault, feed: &Feed) -> Vec<SignedEvent> {
    feed.blobs
        .iter()
        .flat_map(|(_, data)| {
            let batch =
                brega_sync::wire::open_batch(v.vault_key(), &v.header().vault_id, &data[1..])
                    .expect("open");
            brega_sync::wire::decode_authenticated_batch(&batch).expect("decode")
        })
        .collect()
}

/// A sealed blob as the app would push it.
fn seal(v: &OpenVault, batch: &[u8]) -> Vec<u8> {
    let mut blob = vec![1_u8];
    blob.extend(
        brega_sync::wire::seal_batch(v.vault_key(), &v.header().vault_id, batch).expect("seal"),
    );
    blob
}

#[test]
fn two_devices_converge_through_the_feed() {
    let dir = tempfile::tempdir().expect("tmp");
    let a = first_device(dir.path());
    let b = clone_of(&a, dir.path(), "b");
    let mut feed = Feed::default();

    let from_a = add_task(&a, "from a");
    let from_b = add_task(&b, "from b");
    settle(&[&a, &b], &mut feed);

    for v in [&a, &b] {
        assert_eq!(titles(v), vec!["from a", "from b"]);
    }
    renote(&b, from_a, "b's notes");
    retitle(&a, from_b, "from b, renamed on a");
    settle(&[&a, &b], &mut feed);
    for v in [&a, &b] {
        assert_eq!(task(v, from_a).unwrap().notes.as_deref(), Some("b's notes"));
        assert_eq!(task(v, from_b).unwrap().title, "from b, renamed on a");
    }
}

#[test]
fn offline_edits_on_both_and_same_field_edits_converge() {
    for later_on_b in [true, false] {
        let dir = tempfile::tempdir().expect("tmp");
        let a = first_device(dir.path());
        let b = clone_of(&a, dir.path(), "b");
        let mut feed = Feed::default();
        let id = add_task(&a, "plan trip");
        settle(&[&a, &b], &mut feed);

        // Offline on both: different fields, the same field, and new tasks.
        renote(&a, id, "book flights");
        add_task(&a, "only on a");
        add_task(&b, "only on b");
        let (first, second) = if later_on_b { (&a, &b) } else { (&b, &a) };
        retitle(first, id, "earlier title");
        retitle(second, id, "later title");
        settle(&[&a, &b], &mut feed);

        for v in [&a, &b] {
            let t = task(v, id).unwrap();
            assert_eq!(t.title, "later title", "the later edit wins on both");
            assert_eq!(
                t.notes.as_deref(),
                Some("book flights"),
                "disjoint edit kept"
            );
            assert_eq!(lost_titles(v, id), vec!["earlier title"], "loser kept");
            assert_eq!(
                titles(v),
                vec!["later title", "only on a", "only on b"],
                "offline additions on both"
            );
        }
    }
}

#[test]
fn a_failed_push_is_offered_again() {
    let dir = tempfile::tempdir().expect("tmp");
    let a = first_device(dir.path());
    add_task(&a, "queued");

    let first = transport::outbound(&a, true, 8).expect("outbound");
    assert!(!first.blobs.is_empty());
    // The push failed: nothing marked. The same events come back, same ids.
    let again = transport::outbound(&a, true, 8).expect("outbound");
    let ids = |o: &transport::Outbound| o.blobs.iter().map(|b| b.id.clone()).collect::<Vec<_>>();
    assert_eq!(ids(&first), ids(&again));

    for blob in &again.blobs {
        transport::mark_pushed(&a, blob.mark).expect("mark");
    }
    assert!(transport::outbound(&a, true, 8).unwrap().blobs.is_empty());
    assert!(matches!(
        transport::mark_pushed(
            &a,
            transport::PushMark {
                relay_rowid: 0,
                lamport: 1_000_000
            }
        ),
        Err(Error::InvalidState(_))
    ));
}

#[test]
fn a_local_edit_not_yet_collected_survives_a_pull() {
    let dir = tempfile::tempdir().expect("tmp");
    let a = first_device(dir.path());
    let b = clone_of(&a, dir.path(), "b");
    let mut feed = Feed::default();
    let id = add_task(&a, "draft");
    settle(&[&a, &b], &mut feed);

    // B edits the title; A then edits the same title and pushes first.
    retitle(&b, id, "b's title (later)");
    std::thread::sleep(std::time::Duration::from_millis(5));
    renote(&a, id, "a's notes");
    push_all(&a, &mut feed);

    // B pulls before it collected its edit: the edit is kept, not overwritten.
    pull_all(&b, &feed);
    let on_b = task(&b, id).unwrap();
    assert_eq!(on_b.title, "b's title (later)");
    assert_eq!(on_b.notes.as_deref(), Some("a's notes"));
    settle(&[&a, &b], &mut feed);
    assert_eq!(task(&a, id).unwrap().title, "b's title (later)");
}

#[test]
fn blobs_carry_no_plaintext_or_metadata() {
    let dir = tempfile::tempdir().expect("tmp");
    let a = first_device(dir.path());
    let marker = "PLAINTEXT-MARKER-242";
    add_task(&a, marker);
    let out = transport::outbound(&a, true, 8).expect("outbound");
    assert!(!out.blobs.is_empty());

    let device = a.local_device().device_id;
    let vault_id = *a.header().vault_id.as_bytes();
    let mut kind = 4_u32.to_le_bytes().to_vec();
    kind.extend_from_slice(b"task");
    let needles: [&[u8]; 5] = [
        marker.as_bytes(),
        &device,
        &vault_id,
        &kind,
        brega_sync::wire::BATCH_MAGIC,
    ];
    for blob in &out.blobs {
        for needle in needles {
            for haystack in [blob.data.as_slice(), blob.id.as_bytes()] {
                assert!(
                    !haystack.windows(needle.len()).any(|w| w == needle),
                    "a blob or its id reveals {needle:?}"
                );
            }
        }
    }
}

#[test]
fn a_blob_that_does_not_verify_stops_the_page() {
    let dir = tempfile::tempdir().expect("tmp");
    let a = first_device(dir.path());
    let b = clone_of(&a, dir.path(), "b");
    let other = create_device(dir.path(), "other", None).expect("other").0;
    add_task(&a, "real");
    let good = transport::outbound(&a, true, 8).unwrap().blobs[0]
        .data
        .clone();
    add_task(&other, "foreign");
    let foreign = transport::outbound(&other, true, 8).unwrap().blobs[0]
        .data
        .clone();
    let mut tampered = good.clone();
    *tampered.last_mut().unwrap() ^= 1;
    let mut newer = good.clone();
    newer[0] = 2;

    for (bad, expected) in [
        (tampered, "invalid"),
        (foreign, "invalid"),
        (Vec::new(), "invalid"),
        (newer, "newer"),
    ] {
        let err = transport::apply_pulled(&b, &[good.clone(), bad], b"\0\0\0\0\0\0\0\x02", false)
            .expect_err("rejected");
        match expected {
            "newer" => assert!(matches!(err, Error::SyncFormatTooNew), "{err:?}"),
            _ => assert!(matches!(err, Error::SyncDataInvalid), "{err:?}"),
        }
        assert_eq!(transport::cursor(&b).unwrap(), None, "cursor unchanged");
        assert_eq!(titles(&b), Vec::<String>::new(), "nothing applied");
    }
}

#[test]
fn a_page_that_fails_mid_ingest_leaves_nothing_behind() {
    let dir = tempfile::tempdir().expect("tmp");
    let a = first_device(dir.path());
    let b = clone_of(&a, dir.path(), "b");
    add_task(&a, "first");
    let good = transport::outbound(&a, true, 8).unwrap().blobs[0]
        .data
        .clone();
    add_task(&a, "second");
    let mut events = sync::collect_local_changes(&a).expect("collect");
    assert!(!events.is_empty());
    // Authentic blob, but an event inside it has a broken signature.
    events[0].signature = brega_crypto::signature::Signature::from_bytes(&[0; 64]);
    let broken = seal(&a, &brega_sync::wire::encode_batch(&events).unwrap());

    assert!(transport::apply_pulled(&b, &[good.clone(), broken], b"cursor-2", false).is_err());
    assert_eq!(
        titles(&b),
        Vec::<String>::new(),
        "the good blob was rolled back"
    );
    assert_eq!(transport::cursor(&b).unwrap(), None);

    transport::apply_pulled(&b, &[good], b"cursor-1", false).expect("retry");
    assert_eq!(titles(&b), vec!["first"]);
    assert_eq!(
        transport::cursor(&b).unwrap().as_deref(),
        Some(&b"cursor-1"[..])
    );
}

#[test]
fn a_clone_pushes_nothing_until_it_has_pulled_the_whole_feed() {
    let dir = tempfile::tempdir().expect("tmp");
    let a = first_device(dir.path());
    let b = clone_of(&a, dir.path(), "b");
    let mut feed = Feed::default();
    for i in 0..5 {
        add_task(&a, &format!("a{i}"));
    }
    // Small blobs so the feed has several pages.
    while push_all(&a, &mut feed) > 0 {}

    add_task(&b, "on b");
    assert!(transport::outbound(&b, true, 8).unwrap().blobs.is_empty());
    let (blobs, next, more) = feed.pull(None, 1);
    if more {
        transport::apply_pulled(&b, &blobs, &next, true).expect("first page");
        assert!(
            transport::outbound(&b, true, 8).unwrap().blobs.is_empty(),
            "still reconciling"
        );
    }
    pull_all(&b, &feed);
    assert!(!transport::outbound(&b, true, 8).unwrap().blobs.is_empty());
}

#[test]
fn a_clone_edit_made_before_its_first_pull_is_kept() {
    let dir = tempfile::tempdir().expect("tmp");
    let a = first_device(dir.path());
    let id = add_task(&a, "shared");
    let b = clone_of(&a, dir.path(), "b");
    let mut feed = Feed::default();

    // A edits the title first, B (offline, never synced) later.
    retitle(&a, id, "a's title");
    renote(&a, id, "a's notes");
    retitle(&b, id, "b's title");
    sync_round(&a, &mut feed);
    sync_round(&b, &mut feed);
    settle(&[&a, &b], &mut feed);

    for v in [&a, &b] {
        let t = task(v, id).unwrap();
        assert_eq!(t.title, "b's title", "the later edit wins");
        assert_eq!(t.notes.as_deref(), Some("a's notes"));
    }
}

#[test]
fn a_clone_relays_events_its_source_never_pushed() {
    let dir = tempfile::tempdir().expect("tmp");
    let a = first_device(dir.path());
    // C will be a third device that has none of the history.
    let c = clone_of(&a, dir.path(), "c");
    let id = add_task(&a, "made on a");
    // A collects the Create (it's in A's log) but never pushes it.
    let unpushed = transport::outbound(&a, true, 8).expect("outbound");
    assert!(!unpushed.blobs.is_empty());
    let b = clone_of(&a, dir.path(), "b");
    let mut feed = Feed::default();

    pull_all(&b, &feed); // an empty feed: reconcile done
    retitle(&b, id, "edited on b");
    sync_round(&b, &mut feed);

    let events = feed_events(&b, &feed);
    let created_at = events
        .iter()
        .position(|e| {
            e.event.entity_id == id && e.event.device_id.as_bytes() == &a.local_device().device_id
        })
        .expect("a's create relayed by b");
    let updated_at = events
        .iter()
        .position(|e| {
            e.event.entity_id == id && e.event.device_id.as_bytes() == &b.local_device().device_id
        })
        .expect("b's update");
    assert!(created_at < updated_at, "the create precedes the update");

    sync_round(&c, &mut feed);
    assert_eq!(task(&c, id).unwrap().title, "edited on b");

    // A pushes its own copy later: nothing changes, and all converge.
    settle(&[&a, &b, &c], &mut feed);
    for v in [&a, &b, &c] {
        assert_eq!(task(v, id).unwrap().title, "edited on b");
        assert_eq!(lost_titles(v, id), Vec::<String>::new());
    }
}

#[test]
fn large_events_sync_and_replay() {
    let dir = tempfile::tempdir().expect("tmp");
    let a = first_device(dir.path());
    let b = clone_of(&a, dir.path(), "b");
    let mut feed = Feed::default();
    let id = add_task(&a, "long notes");
    let notes = "x".repeat(300 * 1024);
    renote(&a, id, &notes);
    settle(&[&a, &b], &mut feed);
    assert_eq!(task(&b, id).unwrap().notes.as_deref(), Some(notes.as_str()));

    // Retained by an older build, replayed once this build reads it.
    let big = add_task(&a, "retained");
    renote(&a, big, &notes);
    let events: Vec<SignedEvent> = sync::collect_local_changes(&a)
        .unwrap()
        .into_iter()
        .filter(|e| e.event.entity_id == big)
        .collect();
    let retained = brega_sync::wire::DecodedBatch {
        events: Vec::new(),
        retained: events
            .iter()
            .map(|e| brega_sync::wire::RetainedEvent {
                event_id: e.event.id,
                entity_kind: "task".into(),
                frame: brega_sync::wire::encode_batch(std::slice::from_ref(e)).unwrap(),
            })
            .collect(),
    };
    sync::ingest_batch(&b, &retained).expect("retain and replay");
    assert_eq!(
        task(&b, big).unwrap().notes.as_deref(),
        Some(notes.as_str())
    );
}

#[test]
fn an_unknown_entity_kind_is_retained_and_the_cursor_moves_on() {
    let dir = tempfile::tempdir().expect("tmp");
    let a = first_device(dir.path());
    let b = clone_of(&a, dir.path(), "b");
    add_task(&a, "from the future");
    let events: Vec<SignedEvent> = sync::collect_local_changes(&a)
        .unwrap()
        .into_iter()
        .filter(|e| e.event.entity_kind == EntityKind::Task)
        .collect();
    let mut batch = brega_sync::wire::encode_batch(&events).unwrap();
    let mut needle = 4_u32.to_le_bytes().to_vec();
    needle.extend_from_slice(b"task");
    let at = batch
        .windows(needle.len())
        .position(|w| w == needle.as_slice())
        .expect("kind");
    batch[at + 4..at + 8].copy_from_slice(b"tasq");

    let s = transport::apply_pulled(&b, &[seal(&a, &batch)], b"next", false).expect("apply");
    assert_eq!(s.retained, 1);
    assert_eq!(
        transport::cursor(&b).unwrap().as_deref(),
        Some(&b"next"[..])
    );

    // An inner wire version from a newer build stops the page instead.
    let mut newer = brega_sync::wire::encode_batch(&events).unwrap();
    newer[brega_sync::wire::BATCH_MAGIC.len()] = brega_sync::wire::WIRE_VERSION + 1;
    let err = transport::apply_pulled(&b, &[seal(&a, &newer)], b"later", false).unwrap_err();
    assert!(matches!(err, Error::SyncFormatTooNew));
    assert_eq!(
        transport::cursor(&b).unwrap().as_deref(),
        Some(&b"next"[..])
    );
}

#[test]
fn a_change_too_large_to_sync_is_refused() {
    let dir = tempfile::tempdir().expect("tmp");
    let a = first_device(dir.path());
    let id = add_task(&a, "huge");
    renote(&a, id, &"x".repeat(brega_sync::wire::MAX_BATCH_BYTES));
    let err = transport::outbound(&a, true, 8).unwrap_err();
    assert!(matches!(err, Error::SyncChangeTooLarge), "{err:?}");
}

#[test]
fn a_backlog_of_large_events_goes_out_a_few_blobs_at_a_time() {
    let dir = tempfile::tempdir().expect("tmp");
    let a = first_device(dir.path());
    let b = clone_of(&a, dir.path(), "b");
    let notes = "y".repeat(300 * 1024);
    for i in 0..6 {
        let id = add_task(&a, &format!("big {i}"));
        renote(&a, id, &notes);
    }
    let out = transport::outbound(&a, true, 2).expect("outbound");
    assert_eq!(out.blobs.len(), 2, "capped by blobs, not by events read");
    assert!(out.more);
    assert!(
        out.blobs.iter().all(|b| b.data.len() < 2 * 1024 * 1024),
        "each blob stays near the soft size"
    );

    let mut feed = Feed::default();
    settle(&[&a, &b], &mut feed);
    assert_eq!(titles(&b).len(), 6);
}

/// A new device joining from iCloud (spec 001, ADR-024): `from`'s header
/// round-tripped through its sealed `header-k`, opened with the synced key.
fn joined_from(from: &OpenVault, dir: &Path, name: &str) -> OpenVault {
    let sealed =
        brega_core::vault::seal_header_with_key(from.header(), from.vault_key()).expect("seal");
    let header = brega_core::vault::open_header_with_key(&sealed, &key_of(from)).expect("open");
    library::join(
        &folder(dir, name),
        &key_for(name),
        &header,
        key_of(from),
        Some(name),
    )
    .expect("join")
}

#[test]
fn a_joined_device_pushes_nothing_until_it_has_pulled_then_converges() {
    let dir = tempfile::tempdir().expect("tmp");
    let a = first_device(dir.path());
    let mut feed = Feed::default();
    let from_a = add_task(&a, "from a");
    push_all(&a, &mut feed);

    let b = joined_from(&a, dir.path(), "b");
    assert_ne!(
        b.local_device().device_id,
        a.local_device().device_id,
        "a joined device has its own identity"
    );
    let early = add_task(&b, "made on b before its first pull");
    assert!(
        transport::outbound(&b, true, 8)
            .expect("outbound")
            .blobs
            .is_empty(),
        "nothing goes out before the whole feed is pulled"
    );

    settle(&[&a, &b], &mut feed);
    for v in [&a, &b] {
        assert_eq!(titles(v), vec!["from a", "made on b before its first pull"]);
    }
    retitle(&b, from_a, "renamed on b");
    settle(&[&a, &b], &mut feed);
    assert_eq!(task(&a, from_a).unwrap().title, "renamed on b");
    assert!(task(&a, early).is_some());
    // Reopening the joined vault with the same key works.
    drop(b);
    library::open(&folder(dir.path(), "b"), &key_for("b")).expect("reopen");
}

#[test]
fn a_join_onto_an_existing_path_is_refused() {
    let dir = tempfile::tempdir().expect("tmp");
    let a = first_device(dir.path());
    let err = library::join(
        &folder(dir.path(), "a"),
        &key_for("a"),
        a.header(),
        key_of(&a),
        None,
    )
    .unwrap_err();
    assert!(matches!(err, Error::Refused(_)), "{err:?}");
    assert_eq!(
        titles(&a),
        Vec::<String>::new(),
        "the existing vault is untouched"
    );
}

#[test]
fn after_the_feed_is_lost_every_device_reuploads_and_they_converge() {
    let dir = tempfile::tempdir().expect("tmp");
    let a = first_device(dir.path());
    let mut old = Feed::default();
    add_task(&a, "from a");
    push_all(&a, &mut old);
    let b = joined_from(&a, dir.path(), "b");
    add_task(&b, "from b");
    settle(&[&a, &b], &mut old);

    // The zone is deleted. Each device notices, resets, and uses a new feed.
    let mut feed = Feed::default();
    add_task(&a, "a, after the loss");
    for v in [&a, &b] {
        transport::feed_reset(v).expect("reset");
        assert!(transport::cursor(v).expect("cursor").is_none());
    }
    settle(&[&a, &b], &mut feed);

    let expected = vec!["a, after the loss", "from a", "from b"];
    for v in [&a, &b] {
        assert_eq!(titles(v), expected);
    }
    // The new feed alone is enough for a device that never saw the old one.
    let c = joined_from(&a, dir.path(), "c");
    pull_all(&c, &feed);
    assert_eq!(titles(&c), expected);
}

#[test]
fn a_reset_offers_each_event_once() {
    let dir = tempfile::tempdir().expect("tmp");
    let a = first_device(dir.path());
    let mut old = Feed::default();
    add_task(&a, "pushed before the loss");
    push_all(&a, &mut old);
    add_task(&a, "never pushed");
    sync::collect_local_changes(&a).expect("collect");

    transport::feed_reset(&a).expect("reset");
    let mut feed = Feed::default();
    pull_all(&a, &feed);
    add_task(&a, "after the reset");
    push_all(&a, &mut feed);

    let mut ids: Vec<_> = feed_events(&a, &feed)
        .into_iter()
        .map(|e| e.event.id)
        .collect();
    let total = ids.len();
    ids.sort();
    ids.dedup();
    assert_eq!(ids.len(), total, "no event is offered twice");
    let c = joined_from(&a, dir.path(), "c");
    pull_all(&c, &feed);
    assert_eq!(
        titles(&c),
        vec!["after the reset", "never pushed", "pushed before the loss"]
    );
}

#[test]
fn a_reset_recovery_code_is_adopted_by_the_other_device() {
    let dir = tempfile::tempdir().expect("tmp");
    let (mut a, old_code) = create_device(dir.path(), "a", Some("a")).expect("create");
    let mut b = joined_from(&a, dir.path(), "b");

    let new_code = a.set_recovery_code().expect("reset");
    // B receives A's header through header-k and adopts its slot.
    let sealed = brega_core::vault::seal_header_with_key(a.header(), a.vault_key()).unwrap();
    let header = brega_core::vault::open_header_with_key(&sealed, &key_of(&b)).unwrap();
    assert!(b.adopt_recovery_slot(&header).expect("adopt"));
    assert!(
        !b.adopt_recovery_slot(&header).expect("again"),
        "no change twice"
    );

    assert!(
        old_code.unwrap(b.header()).is_err(),
        "the old code is retired"
    );
    assert_eq!(
        new_code.unwrap(b.header()).unwrap().as_secret(),
        a.vault_key().as_secret()
    );
    // It survives reopening.
    drop(b);
    let reopened = library::open(&folder(dir.path(), "b"), &key_for("b")).expect("reopen");
    assert_eq!(reopened.header().vault_id, a.header().vault_id);
    assert!(
        new_code.unwrap(reopened.header()).is_ok(),
        "the adopted slot is kept in the library"
    );
}

#[test]
fn a_header_from_another_vault_is_not_adopted() {
    let dir = tempfile::tempdir().expect("tmp");
    let mut a = first_device(dir.path());
    let (other, _) = create_device(dir.path(), "other", None).expect("create");
    let before = a.header().to_bytes();
    assert!(matches!(
        a.adopt_recovery_slot(other.header()),
        Err(Error::InvalidVaultOrCredentials)
    ));
    assert_eq!(a.header().to_bytes(), before);
}
