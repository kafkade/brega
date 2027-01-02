//! This device's library in kafkade-core's shared store (spec 003): create,
//! open, every refusal leaving the files as they were, and the interim vault
//! key and header.

#![allow(
    clippy::expect_used,
    clippy::unwrap_used,
    clippy::panic,
    clippy::format_collect
)]

use std::collections::BTreeMap;
use std::path::{Path, PathBuf};

use brega_core::domain::task::NewTask;
use brega_core::domain::urgency::UrgencyConfig;
use brega_storage::Error;
use brega_storage::library::{self, Refusal, Status};
use brega_storage::repo::task_repo;
use brega_storage::vault::OpenVault;
use kafkade_crypt::DatabaseKey;
use sha2::{Digest, Sha256};

fn folder() -> (tempfile::TempDir, PathBuf) {
    let dir = tempfile::tempdir().expect("tmp");
    let folder = dir
        .path()
        .join("libraries")
        .join("0123456789abcdef0123456789abcdef");
    (dir, folder)
}

fn key() -> DatabaseKey {
    library::new_key().expect("key")
}

fn add_task(v: &OpenVault, title: &str) -> uuid::Uuid {
    task_repo::insert(
        v.connection(),
        &NewTask {
            title: title.to_owned(),
            ..NewTask::default()
        },
        &UrgencyConfig::default(),
    )
    .expect("insert")
    .id
}

fn titles(v: &OpenVault) -> Vec<String> {
    let mut stmt = v
        .connection()
        .prepare("SELECT title FROM tasks ORDER BY title")
        .expect("prepare");
    stmt.query_map([], |r| r.get(0))
        .expect("query")
        .collect::<Result<_, _>>()
        .expect("rows")
}

/// Every file in `folder` by name, with a hash of its bytes.
fn snapshot(folder: &Path) -> BTreeMap<String, [u8; 32]> {
    std::fs::read_dir(folder)
        .expect("read dir")
        .map(|e| {
            let e = e.expect("entry");
            let bytes = std::fs::read(e.path()).expect("read");
            (
                e.file_name().to_string_lossy().into_owned(),
                Sha256::digest(&bytes).into(),
            )
        })
        .collect()
}

fn refusal(result: Result<OpenVault, Error>) -> Refusal {
    match result {
        Err(Error::Refused(reason)) => reason,
        Err(e) => panic!("expected a refusal, got {e}"),
        Ok(_) => panic!("expected a refusal, but it opened"),
    }
}

fn created(folder: &Path, key: &DatabaseKey) {
    let (v, _code) = library::create(folder, key, Some("phone")).expect("create");
    add_task(&v, "water the plants");
    v.lock();
}

#[test]
fn a_library_round_trips_with_its_key_and_keeps_the_vault_key_inside() {
    let (_dir, folder) = folder();
    let key = key();
    let (v, code) = library::create(&folder, &key, Some("phone")).expect("create");
    assert!(v.is_library());
    add_task(&v, "water the plants");
    let vk = *v.vault_key().as_secret().expose_secret();
    let vault_id = v.header().vault_id;
    assert!(
        code.unwrap(v.header()).is_ok(),
        "the code unwraps the header's slot"
    );
    let temp_store: i64 = v
        .connection()
        .query_row("PRAGMA temp_store", [], |r| r.get(0))
        .expect("temp_store");
    assert_eq!(temp_store, 2, "temporary storage stays in memory (FR-009)");
    v.lock();

    let names: Vec<_> = snapshot(&folder).into_keys().collect();
    assert!(names.contains(&"library.db".to_owned()));
    assert!(
        names.contains(&"library.db.kchk".to_owned()),
        "key check (FR-006)"
    );
    assert!(
        !names.iter().any(|n| n == "header"),
        "no header file beside it"
    );

    let v = library::open(&folder, &key).expect("open");
    assert_eq!(titles(&v), ["water the plants"]);
    assert_eq!(*v.vault_key().as_secret().expose_secret(), vk);
    assert_eq!(v.header().vault_id, vault_id);
    assert_eq!(
        library::status(&folder, None).expect("status"),
        Status::Present
    );
}

#[test]
fn a_new_recovery_code_is_kept_inside_the_library() {
    let (_dir, folder) = folder();
    let key = key();
    let (mut v, old) = library::create(&folder, &key, None).expect("create");
    let new = v.set_recovery_code().expect("reset");
    v.lock();
    assert!(!folder.join("header").exists());

    let v = library::open(&folder, &key).expect("open");
    assert!(
        new.unwrap(v.header()).is_ok(),
        "the new code opens the slot"
    );
    assert!(
        old.unwrap(v.header()).is_err(),
        "the old code no longer does"
    );
}

#[test]
fn creating_refuses_when_any_library_file_is_there_and_changes_nothing() {
    let (_dir, folder) = folder();
    let key = key();
    created(&folder, &key);
    let before = snapshot(&folder);
    match library::create(&folder, &self::key(), None) {
        Err(Error::Refused(Refusal::CantWrite)) => {}
        other => panic!("expected CantWrite, got {:?}", other.map(|_| ())),
    }
    assert_eq!(snapshot(&folder), before);
    assert_eq!(
        titles(&library::open(&folder, &key).expect("open")),
        ["water the plants"]
    );
}

#[test]
fn another_key_is_refused_and_nothing_changes() {
    let (_dir, folder) = folder();
    created(&folder, &key());
    let before = snapshot(&folder);
    assert_eq!(refusal(library::open(&folder, &key())), Refusal::WrongKey);
    assert_eq!(snapshot(&folder), before);
}

#[test]
fn a_damaged_library_is_refused_and_nothing_changes() {
    let (_dir, folder) = folder();
    let key = key();
    created(&folder, &key);
    let db = folder.join("library.db");
    let mut bytes = std::fs::read(&db).expect("read");
    for b in &mut bytes[100..600] {
        *b ^= 0xff;
    }
    std::fs::write(&db, &bytes).expect("damage");
    let before = snapshot(&folder);
    assert_eq!(refusal(library::open(&folder, &key)), Refusal::Damaged);
    assert_eq!(snapshot(&folder), before);
}

#[test]
fn unencrypted_files_are_refused_and_nothing_changes() {
    let (_dir, folder) = folder();
    let key = key();
    created(&folder, &key);
    let db = folder.join("library.db");
    std::fs::remove_file(&db).expect("remove");
    let plain = rusqlite::Connection::open(&db).expect("plain");
    plain
        .execute_batch("CREATE TABLE t (x); INSERT INTO t VALUES (1);")
        .expect("write");
    drop(plain);
    let before = snapshot(&folder);
    assert_eq!(refusal(library::open(&folder, &key)), Refusal::NotEncrypted);
    assert_eq!(snapshot(&folder), before);
}

#[test]
fn a_library_from_a_newer_brega_is_refused_and_nothing_changes() {
    let (_dir, folder) = folder();
    let key = key();
    created(&folder, &key);
    {
        let conn = rusqlite::Connection::open(folder.join("library.db")).expect("conn");
        let hex: String = key.expose().iter().map(|b| format!("{b:02x}")).collect();
        conn.execute_batch(&format!(
            "PRAGMA key = \"x'{hex}'\"; PRAGMA temp_store = MEMORY; PRAGMA user_version = 99;"
        ))
        .expect("step ahead");
    }
    let before = snapshot(&folder);
    assert_eq!(refusal(library::open(&folder, &key)), Refusal::NewerVersion);
    assert_eq!(snapshot(&folder), before);
}

#[test]
fn an_open_library_holds_its_lease_so_a_second_open_is_busy() {
    let (_dir, folder) = folder();
    let key = key();
    created(&folder, &key);
    let held = library::open(&folder, &key).expect("open");
    let before = snapshot(&folder);
    assert_eq!(refusal(library::open(&folder, &key)), Refusal::Busy);
    assert_eq!(snapshot(&folder), before);
    drop(held);
    assert!(
        library::open(&folder, &key).is_ok(),
        "free again once closed"
    );
}

#[test]
fn an_interrupted_creation_leaves_only_leftovers_and_creating_again_works() {
    let (_dir, folder) = folder();
    std::fs::create_dir_all(&folder).expect("folder");
    std::fs::write(
        folder.join("library.db.creating-0123456789abcdef"),
        b"partial",
    )
    .expect("leftover");
    assert_eq!(
        library::status(&folder, None).expect("status"),
        Status::LeftoversOnly
    );
    let key = key();
    created(&folder, &key);
    assert!(!folder.join("library.db.creating-0123456789abcdef").exists());
    assert_eq!(
        titles(&library::open(&folder, &key).expect("open")),
        ["water the plants"]
    );
}

#[test]
fn deleted_files_read_as_no_library_not_a_refusal() {
    let (_dir, folder) = folder();
    let key = key();
    created(&folder, &key);
    for name in ["library.db", "library.db.kchk"] {
        std::fs::remove_file(folder.join(name)).expect("remove");
    }
    assert_eq!(
        library::status(&folder, None).expect("status"),
        Status::None
    );
    assert!(matches!(library::open(&folder, &key), Err(Error::NotFound)));
}

#[cfg(unix)]
#[test]
fn a_folder_that_cant_be_written_is_refused_and_no_library_is_made() {
    use std::os::unix::fs::PermissionsExt as _;
    let (_dir, folder) = folder();
    std::fs::create_dir_all(&folder).expect("folder");
    std::fs::set_permissions(&folder, std::fs::Permissions::from_mode(0o500)).expect("chmod");
    let result = library::create(&folder, &key(), None);
    std::fs::set_permissions(&folder, std::fs::Permissions::from_mode(0o700)).expect("chmod");
    match result {
        Err(Error::Refused(Refusal::CantWrite)) => {}
        other => panic!("expected CantWrite, got {:?}", other.map(|_| ())),
    }
    assert_eq!(
        library::status(&folder, None).expect("status"),
        Status::None
    );
}

#[test]
fn a_vault_from_an_earlier_build_comes_first_and_is_left_alone() {
    let dir = tempfile::tempdir().expect("tmp");
    let old = dir.path().join("brega.bregavault");
    let (v, _code) = brega_storage::vault::create(&old, None).expect("v3");
    v.lock();
    let before = snapshot(&old);
    let folder = dir
        .path()
        .join("libraries")
        .join("00000000000000000000000000000000");
    assert_eq!(
        library::status(&folder, Some(&old)).expect("status"),
        Status::EarlierBuild
    );
    assert_eq!(snapshot(&old), before);
}

#[test]
fn listing_finds_library_folders_by_id() {
    let dir = tempfile::tempdir().expect("tmp");
    let root = dir.path().join("libraries");
    let id = library::folder_name(&library::new_library_id().expect("id"));
    created(&root.join(&id), &key());
    std::fs::create_dir_all(root.join("not-a-library")).expect("other");
    let listed = library::list(&root).expect("list");
    assert_eq!(
        listed,
        [library::Listed {
            id,
            status: Status::Present
        }]
    );
}

#[test]
fn a_librarys_backup_restores_with_todays_v3_path_and_into_a_new_library() {
    use brega_storage::backup::{self, RestoreMode};
    use brega_storage::vault::{self, Unlock};

    let dir = tempfile::tempdir().expect("tmp");
    let folder = dir
        .path()
        .join("libraries")
        .join("11111111111111111111111111111111");
    let key = key();
    let (v, code) = library::create(&folder, &key, Some("phone")).expect("create");
    add_task(&v, "water the plants");
    add_task(&v, "call the bank");
    let out = dir.path().join("out.bregabak");
    backup::create(&v, &out).expect("backup");
    let (vault_id, device) = (v.header().vault_id, v.local_device().device_id);
    v.lock();

    // The archive is the v3 format: today's restore into a package reads it.
    let package = dir.path().join("restored.bregavault");
    backup::restore_with(
        &out,
        &package,
        Unlock::Recovery(&code),
        RestoreMode::Clone,
        false,
    )
    .expect("v3 restore");
    let restored = vault::open_with(&package, Unlock::Recovery(&code)).expect("open v3");
    assert_eq!(titles(&restored), ["call the bank", "water the plants"]);
    restored.lock();

    // And into a new library with its own key.
    let other = dir
        .path()
        .join("libraries")
        .join("22222222222222222222222222222222");
    let other_key = self::key();
    let restored = backup::restore_into_library(&out, &other, &other_key, Unlock::Recovery(&code))
        .expect("restore into a library");
    assert!(restored.is_library());
    assert_eq!(titles(&restored), ["call the bank", "water the plants"]);
    assert_eq!(restored.header().vault_id, vault_id);
    assert_ne!(
        restored.local_device().device_id,
        device,
        "a clone's own identity"
    );
    restored.lock();
    assert_eq!(
        titles(&library::open(&other, &other_key).expect("reopen")),
        ["call the bank", "water the plants"]
    );
    assert_eq!(
        refusal(library::open(&other, &key)),
        Refusal::WrongKey,
        "the original key doesn't open the restored library"
    );
}

#[test]
fn a_backup_from_an_earlier_build_restores_into_a_library() {
    use brega_storage::backup;
    use brega_storage::vault::{self, Unlock};

    let dir = tempfile::tempdir().expect("tmp");
    let (v, code) = vault::create(&dir.path().join("old.bregavault"), None).expect("v3");
    add_task(&v, "from the earlier build");
    let out = dir.path().join("old.bregabak");
    backup::create(&v, &out).expect("backup");
    v.lock();

    let folder = dir
        .path()
        .join("libraries")
        .join("33333333333333333333333333333333");
    let restored = backup::restore_into_library(&out, &folder, &key(), Unlock::Recovery(&code))
        .expect("restore");
    assert_eq!(titles(&restored), ["from the earlier build"]);
}

#[test]
fn restoring_refuses_a_folder_that_already_holds_a_library() {
    use brega_storage::backup;
    use brega_storage::vault::Unlock;

    let (_dir, folder) = folder();
    let key = key();
    let (v, code) = library::create(&folder, &key, None).expect("create");
    let out = folder.parent().expect("parent").join("b.bregabak");
    backup::create(&v, &out).expect("backup");
    v.lock();
    let before = snapshot(&folder);
    match backup::restore_into_library(&out, &folder, &self::key(), Unlock::Recovery(&code)) {
        Err(Error::Refused(Refusal::CantWrite)) => {}
        other => panic!("expected CantWrite, got {:?}", other.map(|_| ())),
    }
    assert_eq!(snapshot(&folder), before);
}

#[test]
fn a_backup_with_related_rows_restores_into_a_library() {
    use brega_storage::backup;
    use brega_storage::vault::Unlock;

    let dir = tempfile::tempdir().expect("tmp");
    let folder = dir
        .path()
        .join("libraries")
        .join("44444444444444444444444444444444");
    let (v, code) = library::create(&folder, &key(), None).expect("create");
    // Rows that reference others: a tagged task (entity_tags sorts before tags and tasks).
    task_repo::insert(
        v.connection(),
        &NewTask {
            title: "tagged".to_owned(),
            tags: vec!["errands".to_owned()],
            ..NewTask::default()
        },
        &UrgencyConfig::default(),
    )
    .expect("insert");
    let out = dir.path().join("related.bregabak");
    backup::create(&v, &out).expect("backup");
    v.lock();

    let other = dir
        .path()
        .join("libraries")
        .join("55555555555555555555555555555555");
    let restored = backup::restore_into_library(&out, &other, &key(), Unlock::Recovery(&code))
        .expect("restore");
    assert_eq!(titles(&restored), ["tagged"]);
    let tags: i64 = restored
        .connection()
        .query_row("SELECT count(*) FROM entity_tags", [], |r| r.get(0))
        .expect("tags");
    assert_eq!(tags, 1);
}

#[test]
fn erasing_removes_the_library_and_its_folder_and_creating_again_works() {
    let (_dir, folder) = folder();
    let key = key();
    created(&folder, &key);
    assert!(
        library::erase(&folder).expect("erase"),
        "a library was there"
    );
    assert!(!folder.exists(), "the folder, lease file included, is gone");
    assert_eq!(
        library::status(&folder, None).expect("status"),
        Status::None
    );
    assert!(
        !library::erase(&folder).expect("again"),
        "nothing left to erase"
    );

    let (v, _code) = library::create(&folder, &self::key(), None).expect("create again");
    assert!(titles(&v).is_empty(), "a new, empty library");
}

#[test]
fn an_open_library_is_busy_and_not_erased() {
    let (_dir, folder) = folder();
    let key = key();
    created(&folder, &key);
    let held = library::open(&folder, &key).expect("open");
    let before = snapshot(&folder);
    assert!(matches!(
        library::erase(&folder),
        Err(Error::Refused(Refusal::Busy))
    ));
    assert_eq!(snapshot(&folder), before);
    drop(held);
    assert!(library::erase(&folder).expect("erase once closed"));
}

#[test]
fn erasing_an_earlier_builds_vault_removes_only_it() {
    let dir = tempfile::tempdir().expect("tmp");
    let old = dir.path().join("brega.bregavault");
    let (v, _code) = brega_storage::vault::create(&old, None).expect("v3");
    v.lock();
    let (_keep, folder) = folder();
    created(&folder, &key());
    let kept = snapshot(&folder);

    assert!(library::erase_earlier_build(&old).expect("erase"));
    assert!(!old.exists());
    assert!(!library::erase_earlier_build(&old).expect("again"));
    assert_eq!(snapshot(&folder), kept, "nothing else touched");

    #[cfg(unix)]
    {
        let target = dir.path().join("elsewhere");
        std::fs::create_dir(&target).expect("dir");
        std::os::unix::fs::symlink(&target, &old).expect("link");
        assert!(
            library::erase_earlier_build(&old).is_err(),
            "never through a link"
        );
        assert!(target.exists());
    }
}
