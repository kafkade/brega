//! Vault format v3 (#233, ADR-022): package layout, `SQLCipher` at rest,
//! key slots, and refusal of older vaults.

#![allow(clippy::expect_used, clippy::unwrap_used)]

use std::path::Path;

use brega_core::domain::task::NewTask;
use brega_core::domain::urgency::UrgencyConfig;
use brega_core::vault::{RecoveryCode, VaultKey};
use brega_storage::Error;
use brega_storage::backup::{self, RestoreMode};
use brega_storage::repo::task_repo;
use brega_storage::vault::{self, OpenVault, Unlock};

const MARKER: &str = "PLAINTEXT-CANARY-7d1e";

const fn key_of(v: &OpenVault) -> VaultKey {
    VaultKey::from_secret(v.vault_key().as_secret().clone_secret())
}

fn add_marked_task(v: &OpenVault) -> uuid::Uuid {
    task_repo::insert(
        v.connection(),
        &NewTask {
            title: format!("{MARKER} title"),
            notes: Some(format!("{MARKER} notes")),
            ..NewTask::default()
        },
        &UrgencyConfig::default(),
    )
    .expect("insert")
    .id
}

fn files_in(dir: &Path) -> Vec<Vec<u8>> {
    std::fs::read_dir(dir)
        .expect("read dir")
        .map(|e| std::fs::read(e.expect("entry").path()).expect("read"))
        .collect()
}

fn contains(hay: &[u8], needle: &[u8]) -> bool {
    hay.windows(needle.len()).any(|w| w == needle)
}

#[test]
fn no_domain_plaintext_or_key_material_on_disk() {
    let dir = tempfile::tempdir().expect("tmp");
    let path = dir.path().join("v.bregavault");
    let (v, _code) = vault::create(&path, Some("phone")).expect("create");
    add_marked_task(&v);
    let vk = *v.vault_key().as_secret().expose_secret();
    v.lock();

    let files = files_in(&path);
    assert!(files.len() >= 2, "header and database");
    for raw in &files {
        assert!(
            !contains(raw, MARKER.as_bytes()),
            "domain plaintext on disk"
        );
        assert!(!contains(raw, &vk), "raw vault key on disk");
        assert!(!raw.starts_with(b"SQLite format 3"), "unencrypted database");
    }
}

#[test]
fn reopens_with_the_vault_key_and_with_the_recovery_code() {
    let dir = tempfile::tempdir().expect("tmp");
    let path = dir.path().join("v.bregavault");
    let (v, code) = vault::create(&path, None).expect("create");
    let id = add_marked_task(&v);
    let vk = key_of(&v);
    v.lock();

    let by_key = vault::open_with(&path, Unlock::Key(vk)).expect("open with key");
    assert!(
        task_repo::get_by_id(by_key.connection(), id)
            .unwrap()
            .is_some()
    );
    by_key.lock();

    let typed = RecoveryCode::parse(&code.to_display().to_lowercase()).expect("parse");
    let by_code = vault::open_with(&path, Unlock::Recovery(&typed)).expect("open with code");
    assert!(
        task_repo::get_by_id(by_code.connection(), id)
            .unwrap()
            .is_some()
    );

    let status = vault::status(&path).expect("status");
    assert_eq!(status.format_version, 3);
    assert!(status.has_recovery_slot && !status.has_password_slot);
}

#[test]
fn wrong_secrets_and_missing_slots_fail_identically() {
    let dir = tempfile::tempdir().expect("tmp");
    let path = dir.path().join("v.bregavault");
    let (v, _code) = vault::create(&path, None).expect("create");
    v.lock();

    let wrong_key = brega_core::vault::generate_vault_key().unwrap();
    let wrong_code = RecoveryCode::generate().unwrap();
    let sk = brega_crypto::SecretKey::generate().unwrap();
    for unlock in [
        Unlock::Key(wrong_key),
        Unlock::Recovery(&wrong_code),
        Unlock::Password {
            password: b"pw",
            secret_key: &sk,
        },
    ] {
        assert!(matches!(
            vault::open_with(&path, unlock),
            Err(Error::InvalidVaultOrCredentials)
        ));
    }
}

#[test]
fn rotating_the_recovery_code_retires_the_old_one() {
    let dir = tempfile::tempdir().expect("tmp");
    let path = dir.path().join("v.bregavault");
    let (mut v, old) = vault::create(&path, None).expect("create");
    let new = v.set_recovery_code().expect("rotate");
    v.lock();
    assert!(vault::open_with(&path, Unlock::Recovery(&old)).is_err());
    assert!(vault::open_with(&path, Unlock::Recovery(&new)).is_ok());
}

#[test]
fn opening_applies_new_migrations_to_an_encrypted_vault() {
    let dir = tempfile::tempdir().expect("tmp");
    let path = dir.path().join("v.bregavault");
    let (v, _code) = vault::create(&path, None).expect("create");
    let vk = key_of(&v);
    // Roll the schema back to what an older build left behind.
    v.connection()
        .execute_batch(
            "DROP TABLE task_reschedules;
             DROP TABLE sync_retained_events;
             DROP TABLE sync_field_versions;
             DROP TABLE sync_field_history;
             ALTER TABLE focus_sessions DROP COLUMN phase_started_at;
             ALTER TABLE focus_sessions DROP COLUMN phase_elapsed_ms;
             ALTER TABLE focus_sessions DROP COLUMN paused_phase;
             ALTER TABLE focus_sessions DROP COLUMN clock_at;
             ALTER TABLE habits DROP COLUMN focus_credit;
             ALTER TABLE habit_entries DROP COLUMN local_date;
             DELETE FROM schema_migrations WHERE version >= 18;
             PRAGMA user_version = 17;",
        )
        .expect("downgrade");
    v.lock();

    let v = vault::open_with(&path, Unlock::Key(vk)).expect("open upgrades");
    let version: u32 = v
        .connection()
        .query_row("PRAGMA user_version", [], |r| r.get(0))
        .unwrap();
    assert_eq!(version, 22);
    v.connection()
        .execute_batch("SELECT count(*) FROM task_reschedules")
        .expect("migrated table exists");
}

#[test]
fn single_file_vaults_from_older_builds_are_refused() {
    let dir = tempfile::tempdir().expect("tmp");
    let path = dir.path().join("old.bregavault");
    std::fs::write(&path, b"SQLite format 3\0").expect("write");
    assert!(matches!(vault::status(&path), Err(Error::VaultNeedsReinit)));
    let sk = brega_crypto::SecretKey::generate().unwrap();
    assert!(matches!(
        vault::open(&path, b"pw", &sk),
        Err(Error::VaultNeedsReinit)
    ));
}

#[test]
fn backup_restores_on_a_new_device_with_the_recovery_code() {
    let dir = tempfile::tempdir().expect("tmp");
    let path = dir.path().join("v.bregavault");
    let backup_path = dir.path().join("v.bregabak");
    let (v, code) = vault::create(&path, None).expect("create");
    let id = add_marked_task(&v);
    backup::create(&v, &backup_path).expect("backup");
    v.lock();
    assert!(!contains(
        &std::fs::read(&backup_path).unwrap(),
        MARKER.as_bytes()
    ));

    let fresh = dir.path().join("new-device.bregavault");
    backup::restore_with(
        &backup_path,
        &fresh,
        Unlock::Recovery(&code),
        RestoreMode::Clone,
        false,
    )
    .expect("restore");
    let restored = vault::open_with(&fresh, Unlock::Recovery(&code)).expect("open");
    assert!(
        task_repo::get_by_id(restored.connection(), id)
            .unwrap()
            .is_some()
    );
}

#[test]
fn restore_refuses_a_target_database_the_archive_key_cannot_read() {
    let dir = tempfile::tempdir().expect("tmp");
    let path = dir.path().join("a.bregavault");
    let backup_path = dir.path().join("a.bregabak");
    let (a, code) = vault::create(&path, None).expect("create a");
    backup::create(&a, &backup_path).expect("backup");
    a.lock();
    let (other, _) = vault::create(&dir.path().join("b.bregavault"), None).expect("create b");
    other.lock();

    // Same header, but the database now belongs to another vault.
    let foreign =
        std::fs::read(dir.path().join("b.bregavault").join(vault::DATABASE_FILE)).expect("read b");
    std::fs::write(path.join(vault::DATABASE_FILE), &foreign).expect("swap db");

    for mode in [RestoreMode::DisasterRecovery, RestoreMode::Clone] {
        assert!(matches!(
            backup::restore_with(&backup_path, &path, Unlock::Recovery(&code), mode, true),
            Err(Error::InvalidVaultOrCredentials)
        ));
    }
    let after = std::fs::read(path.join(vault::DATABASE_FILE)).expect("read");
    assert_eq!(after, foreign, "the target was left untouched");
}

#[test]
fn restore_refuses_while_the_vault_is_being_written_and_leaves_no_journal() {
    let dir = tempfile::tempdir().expect("tmp");
    let path = dir.path().join("v.bregavault");
    let backup_path = dir.path().join("v.bregabak");
    let (v, code) = vault::create(&path, None).expect("create");
    let id = add_marked_task(&v);
    backup::create(&v, &backup_path).expect("backup");

    v.connection()
        .execute_batch("BEGIN IMMEDIATE")
        .expect("writer");
    assert!(matches!(
        backup::restore_with(
            &backup_path,
            &path,
            Unlock::Recovery(&code),
            RestoreMode::DisasterRecovery,
            true
        ),
        Err(Error::InvalidState(_))
    ));
    v.connection()
        .execute_batch("ROLLBACK")
        .expect("end writer");
    v.lock();

    backup::restore_with(
        &backup_path,
        &path,
        Unlock::Recovery(&code),
        RestoreMode::DisasterRecovery,
        true,
    )
    .expect("restore");
    let names: Vec<String> = std::fs::read_dir(&path)
        .unwrap()
        .map(|e| e.unwrap().file_name().to_string_lossy().into_owned())
        .collect();
    assert!(
        names
            .iter()
            .all(|n| !n.contains("-journal") && !n.contains(".tmp")),
        "{names:?}"
    );
    let restored = vault::open_with(&path, Unlock::Recovery(&code)).expect("open");
    assert!(
        task_repo::get_by_id(restored.connection(), id)
            .unwrap()
            .is_some()
    );
}
