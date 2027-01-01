//! kafkade-core's shared checks C1–C4 on brega's library (spec 003, FR-014;
//! kafkade-testkit's README, "Shared checks"). Everything here is made up.
//!
//! - C1: after brega's journeys, no task text is readable in the library's
//!   folder.
//! - C2: no key or recovery code in those files, nor in the errors, debug
//!   output and logs the journeys produce.
//! - C3: interrupting creating, opening (which migrates) and saving leaves a
//!   library that opens, with the state from before or after.
//! - C4: the same runs leave nothing readable.

#![allow(clippy::expect_used, clippy::unwrap_used, clippy::panic)]

use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex};

use brega_core::domain::task::NewTask;
use brega_core::domain::urgency::UrgencyConfig;
use brega_storage::library::{self, Refusal};
use brega_storage::repo::task_repo;
use brega_storage::vault::OpenVault;
use brega_storage::{Error, backup, sync};
use kafkade_crypt::DatabaseKey;
use kafkade_testkit::interrupt::{self, Interruption, Stop};
use kafkade_testkit::scan::Scan;
use kafkade_testkit::{secrecy, this_test};

/// Typed into every piece of content the journeys write.
const MARKER: &str = "BREGASHARED7K4Q";
/// The made-up library key.
const KEY: [u8; 32] = *b"brega shared checks made-up key!";

fn key() -> DatabaseKey {
    DatabaseKey::from_bytes(&KEY)
}

fn folder(dir: &Path) -> PathBuf {
    dir.join("library")
}

fn add_task(v: &OpenVault, n: usize) {
    task_repo::insert(
        v.connection(),
        &NewTask {
            title: format!("{MARKER} errand {n}"),
            notes: Some(format!("made-up notes {MARKER} {n}")),
            ..NewTask::default()
        },
        &UrgencyConfig::default(),
    )
    .expect("insert");
}

fn task_count(v: &OpenVault) -> Result<i64, &'static str> {
    v.connection()
        .query_row("SELECT count(*) FROM tasks", [], |r| r.get(0))
        .map_err(|_| "cant-read")
}

/// Collects every log line the journeys write.
#[derive(Clone, Default)]
struct Logs(Arc<Mutex<Vec<u8>>>);

impl std::io::Write for Logs {
    fn write(&mut self, buf: &[u8]) -> std::io::Result<usize> {
        self.0.lock().expect("logs").extend_from_slice(buf);
        Ok(buf.len())
    }

    fn flush(&mut self) -> std::io::Result<()> {
        Ok(())
    }
}

/// C1 and C2: brega's journeys, then a scan of the library's folder and a
/// check of everything they printed or logged.
#[test]
fn c1_c2_nothing_readable_and_no_secret_at_rest_or_in_text() {
    let dir = tempfile::tempdir().expect("tmp");
    let folder = folder(dir.path());
    let logs = Logs::default();
    let writer = logs.clone();
    let subscriber = tracing_subscriber::fmt()
        .with_max_level(tracing::Level::TRACE)
        .with_ansi(false)
        .with_writer(move || writer.clone())
        .finish();
    let mut texts = Vec::new();
    let (vault_key, code) = tracing::subscriber::with_default(subscriber, || {
        let (mut v, first_code) = library::create(&folder, &key(), Some("phone")).expect("create");
        for n in 0..50 {
            add_task(&v, n);
        }
        sync::collect_local_changes(&v).expect("collect");
        let code = v.set_recovery_code().expect("reset");
        backup::create(&v, &dir.path().join("made-up.bregabak")).expect("backup");
        texts.push(format!("{v:?}"));
        let vault_key = v.vault_key().as_secret().expose_secret().to_vec();
        v.lock();

        let other = DatabaseKey::from_bytes(&[3; 32]);
        for e in [
            library::open(&folder, &other).map(|_| ()).unwrap_err(),
            library::create(&folder, &other, None)
                .map(|_| ())
                .unwrap_err(),
            library::open(&dir.path().join("missing"), &key())
                .map(|_| ())
                .unwrap_err(),
        ] {
            texts.push(format!("{e} {e:?}"));
        }
        let held = library::open(&folder, &key()).expect("open");
        let busy = library::open(&folder, &key()).map(|_| ()).unwrap_err();
        assert!(matches!(busy, Error::Refused(Refusal::Busy)));
        texts.push(format!("{busy} {busy:?} {held:?}"));
        drop(held);
        (vault_key, (first_code, code))
    });

    let (first, current) = code;
    let codes = [first.to_display(), current.to_display()];
    Scan::new()
        .marker(MARKER)
        .secret(&KEY)
        .secret(&vault_key)
        .secret(codes[0].as_bytes())
        .secret(codes[1].as_bytes())
        .root(&folder)
        .root(dir.path())
        .run()
        .expect("scan")
        .assert_passed();

    let logged = String::from_utf8(logs.0.lock().expect("logs").clone()).expect("utf8");
    assert!(!logged.is_empty(), "the journeys logged something to check");
    texts.push(logged);
    let all: Vec<&str> = texts.iter().map(String::as_str).collect();
    assert_eq!(
        secrecy::check(
            &all,
            &[&KEY, &vault_key, codes[0].as_bytes(), codes[1].as_bytes()]
        ),
        Ok(())
    );
    assert!(
        !all.iter().any(|t| t.contains(MARKER)),
        "no content in errors, debug output or logs"
    );
}

/// C3 and C4: creating a library, interrupted, leaves no library or one that
/// opens, and nothing readable.
#[test]
fn c3_c4_an_interrupted_create() {
    Interruption::new()
        .operation(|dir| {
            interrupt::point("before create");
            let (v, _code) = library::create(&folder(dir), &key(), None).expect("create");
            interrupt::point("created");
            add_task(&v, 0);
            interrupt::point("saved");
        })
        .check(|dir, stop| {
            let before = *stop == Stop::Point("before create#1".to_owned());
            match library::open(&folder(dir), &key()) {
                Err(Error::NotFound) if before => Ok(()),
                Err(_) => Err("no-library-after-create"),
                Ok(_) if before => Err("a-library-before-create"),
                Ok(v) => match task_count(&v)? {
                    0 | 1 => Ok(()),
                    _ => Err("unexpected-tasks"),
                },
            }
        })
        .marker(MARKER)
        .secret(&KEY)
        .may_be_empty()
        .expect_points(&["before create", "created", "saved"])
        .run(&this_test!());
}

/// C3 and C4: opening an older library migrates it; interrupted around the
/// open, it still opens at a whole step.
#[test]
fn c3_c4_an_interrupted_open_and_migration() {
    Interruption::new()
        .setup(|dir| {
            let (v, _code) =
                library::create_at_step(&folder(dir), &key(), 15, None).expect("create at 15");
            // A task as a step-15 build wrote it, before later columns.
            v.connection()
                .execute(
                    "INSERT INTO tasks (id, sid, title, status, udas, urgency_cache,
                                        created_at, modified_at)
                     VALUES (x'02', 1, ?1, 'inbox', '{}', 0,
                             '2026-01-01T00:00:00Z', '2026-01-01T00:00:00Z')",
                    [format!("{MARKER} from an earlier build")],
                )
                .expect("insert");
        })
        .operation(|dir| {
            interrupt::point("before open");
            let v = library::open(&folder(dir), &key()).expect("open");
            interrupt::point("opened");
            drop(v);
        })
        .check(|dir, _| {
            let v = library::open(&folder(dir), &key()).map_err(|_| "didnt-open")?;
            match task_count(&v)? {
                1 => Ok(()),
                _ => Err("tasks-lost"),
            }
        })
        .marker(MARKER)
        .secret(&KEY)
        .witness("library/library.db")
        .expect_points(&["before open", "opened"])
        .run(&this_test!());
}

/// C3 and C4: saving tasks, interrupted anywhere, keeps whole tasks from
/// before or after each save, and nothing readable.
#[test]
fn c3_c4_an_interrupted_save() {
    Interruption::new()
        .setup(|dir| {
            let (v, _code) = library::create(&folder(dir), &key(), None).expect("create");
            for n in 0..20 {
                add_task(&v, n);
            }
        })
        .operation(|dir| {
            let mut v = library::open(&folder(dir), &key()).expect("open");
            v.connection_mut()
                .progress_handler(
                    1,
                    Some(|| {
                        interrupt::tick();
                        false
                    }),
                )
                .expect("handler");
            for n in 20..23 {
                add_task(&v, n);
                interrupt::point("saved");
            }
            sync::collect_local_changes(&v).expect("collect");
            interrupt::point("collected");
        })
        .check(|dir, _| {
            let v = library::open(&folder(dir), &key()).map_err(|_| "didnt-open")?;
            match task_count(&v)? {
                20..=23 => {}
                _ => return Err("part-of-a-save"),
            }
            let ok: String = v
                .connection()
                .query_row("PRAGMA integrity_check", [], |r| r.get(0))
                .map_err(|_| "cant-check")?;
            if ok == "ok" {
                Ok(())
            } else {
                Err("not-intact")
            }
        })
        .marker(MARKER)
        .secret(&KEY)
        .witness("library/library.db")
        .expect_points(&["saved", "collected"])
        .expect_ticks()
        .run(&this_test!());
}
