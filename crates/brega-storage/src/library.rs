//! This device's library: brega's data in kafkade-core's shared store
//! (ADR-025, spec 003).
//!
//! A library is a folder holding `library.db`, a `SQLCipher` 4 database
//! keyed with a random 32-byte key made on this device, and the shared
//! store's key check and lease beside it. The key is never derived from
//! anything and never written here: the app keeps it in this device's
//! Keychain and passes it in.
//!
//! [`create`] makes a library only when none of its files are there;
//! [`open`] never creates, resets or replaces one, and every [`Refusal`]
//! leaves the files as they were. Both hold the library's lease
//! exclusively, and an open library keeps holding it, so one process at a
//! time has it (kafkade-core#25, items 3 and 4).
//!
//! Until backups and sync move to the shared formats, the vault key and the
//! v3 header live inside the library ([`interim`]), so an open library is an
//! [`OpenVault`] and everything built on one works unchanged.
//!
//! Nothing here deletes anything but [`erase`] and [`erase_earlier_build`],
//! which the app calls only after the owner confirms (FR-007).

pub(crate) mod interim;
pub mod migrations;

use std::fmt;
use std::path::{Path, PathBuf};
use std::time::Duration;

use brega_core::vault::{RecoveryCode, VaultHeader, VaultKey, generate_vault_key};
use brega_crypto::signature::SigningKey;
use kafkade_crypt::{AppId, DatabaseKey, LibraryId};
use kafkade_store::{
    CreateError, ErrorCategory, FolderChoice, KeyCheckState, Lease, LeaseError, OpenError,
    Provider, RemoveError, Repair, SqliteFailure, Standing, StoreError,
};
use rusqlite::Connection;
use uuid::Uuid;

use crate::Error;
use crate::vault::{self, LocalDevice, OpenVault};

/// The database's file name inside a library's folder.
pub const DATABASE_FILE: &str = "library.db";

/// How long taking the lease waits for another holder. Always a wait, never
/// a single try (kafkade-core#25, item 4).
pub const LEASE_WAIT: Duration = Duration::from_secs(5);

/// How long a statement waits for another connection's lock.
const BUSY_TIMEOUT: Duration = Duration::from_secs(5);

/// The app id the shared store binds the key check to.
const APP_ID: &str = "brega";

/// Why a library wasn't opened or created. None of these changed a file or a
/// key, and none carries a key, a code or content.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum Refusal {
    /// The key doesn't open the library, and the key check says it's another key.
    WrongKey,
    /// The library doesn't open, though the key check matches; or it isn't brega's.
    Damaged,
    /// The library doesn't open, and the key check can't say why.
    WrongKeyOrDamaged,
    /// The files aren't an encrypted library.
    NotEncrypted,
    /// A newer version of brega made or migrated the library.
    NewerVersion,
    /// A vault package from an earlier build is at the old location.
    EarlierBuild,
    /// Another process holds the library.
    Busy,
    /// The library's folder can't be written.
    CantWrite,
}

impl fmt::Display for Refusal {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(match self {
            Self::WrongKey => "the key doesn't open it",
            Self::Damaged => "it is damaged",
            Self::WrongKeyOrDamaged => "the key doesn't fit, or it is damaged",
            Self::NotEncrypted => "it isn't an encrypted library",
            Self::NewerVersion => "a newer version of brega made it",
            Self::EarlierBuild => "an earlier build made it",
            Self::Busy => "it is in use",
            Self::CantWrite => "its folder can't be written",
        })
    }
}

/// What is in a library's folder, read without a key.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum Status {
    /// None of a library's files or leftovers.
    None,
    /// At least one of the library's files.
    Present,
    /// Only what an interrupted creation left, which the next one removes.
    LeftoversOnly,
    /// A vault package from an earlier build is at the old location.
    EarlierBuild,
}

/// A library folder under a libraries root, by its id.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Listed {
    /// The library id, as the folder's 32 hex characters.
    pub id: String,
    /// What the folder holds.
    pub status: Status,
}

/// A new random library id.
///
/// # Errors
/// [`Error::InvalidState`] if the system's random source fails.
pub fn new_library_id() -> Result<LibraryId, Error> {
    LibraryId::generate().map_err(|_| Error::InvalidState("the random source failed"))
}

/// A new random database key. The caller saves it before [`create`].
///
/// # Errors
/// [`Error::InvalidState`] if the system's random source fails.
pub fn new_key() -> Result<DatabaseKey, Error> {
    DatabaseKey::generate().map_err(|_| Error::InvalidState("the random source failed"))
}

/// A library id as its folder name: 32 lowercase hex characters.
#[must_use]
pub fn folder_name(id: &LibraryId) -> String {
    use std::fmt::Write as _;
    id.as_bytes()
        .iter()
        .fold(String::with_capacity(32), |mut s, b| {
            let _ = write!(s, "{b:02x}");
            s
        })
}

/// The library id a folder name names, if it is 32 hex characters.
#[must_use]
pub fn parse_folder_name(name: &str) -> Option<LibraryId> {
    if name.len() != 32 || !name.bytes().all(|b| b.is_ascii_hexdigit()) {
        return None;
    }
    let mut bytes = [0_u8; 16];
    for (i, byte) in bytes.iter_mut().enumerate() {
        *byte = u8::from_str_radix(name.get(i * 2..i * 2 + 2)?, 16).ok()?;
    }
    Some(LibraryId::from_bytes(bytes))
}

/// The database's path in a library's folder.
#[must_use]
pub fn database_path(folder: &Path) -> PathBuf {
    folder.join(DATABASE_FILE)
}

/// What `folder` holds, without a key and without opening or changing any
/// file. A vault package at `old_package` from an earlier build comes first
/// (spec 003, D1).
///
/// # Errors
/// [`Error::Refused`] with [`Refusal::CantWrite`] if the folder can't be read.
pub fn status(folder: &Path, old_package: Option<&Path>) -> Result<Status, Error> {
    if let Some(old) = old_package
        && exists(old)?
    {
        return Ok(Status::EarlierBuild);
    }
    let present = kafkade_store::present(&database_path(folder)).map_err(refusal_of_open)?;
    Ok(if present.any_library_file() {
        Status::Present
    } else if present.any_leftover() {
        Status::LeftoversOnly
    } else {
        Status::None
    })
}

/// Every library folder under `root` (folders named by a library id), with
/// what each holds. A missing `root` has none. Reads names only.
///
/// # Errors
/// [`Error::Io`] if `root` can't be listed.
pub fn list(root: &Path) -> Result<Vec<Listed>, Error> {
    let entries = match std::fs::read_dir(root) {
        Ok(entries) => entries,
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => return Ok(Vec::new()),
        Err(e) => return Err(e.into()),
    };
    let mut listed = Vec::new();
    for entry in entries {
        let entry = entry?;
        let Some(name) = entry.file_name().to_str().map(str::to_owned) else {
            continue;
        };
        if parse_folder_name(&name).is_none() || !entry.file_type()?.is_dir() {
            continue;
        }
        let status = status(&entry.path(), None)?;
        listed.push(Listed {
            id: name.to_ascii_lowercase(),
            status,
        });
    }
    listed.sort_by(|a, b| a.id.cmp(&b.id));
    Ok(listed)
}

/// Create a library in `folder` with `key`, which the caller has already saved.
///
/// It gets a new vault key, header and recovery code for today's sync and
/// backups. Returns the open library and the recovery code, shown once.
///
/// # Errors
/// - [`Error::Refused`] with [`Refusal::CantWrite`] if any of a library's
///   files is already there (nothing changes), or the folder can't be
///   written; [`Refusal::Busy`] if another process holds the lease.
/// - [`Error::Crypto`] / [`Error::Core`] on a random-source failure.
pub fn create(
    folder: &Path,
    key: &DatabaseKey,
    label: Option<&str>,
) -> Result<(OpenVault, RecoveryCode), Error> {
    create_at_step(folder, key, migrations::SET.last_step(), label)
}

/// [`create`] at an earlier migration step, for tests of opening (and so
/// migrating) a library an earlier build made.
///
/// # Errors
/// As [`create`].
#[doc(hidden)]
pub fn create_at_step(
    folder: &Path,
    key: &DatabaseKey,
    step: u32,
    label: Option<&str>,
) -> Result<(OpenVault, RecoveryCode), Error> {
    let vk = generate_vault_key().map_err(vault::map_core_err)?;
    let code = RecoveryCode::generate().map_err(vault::map_core_err)?;
    let mut header = vault::new_header(Uuid::now_v7(), Uuid::now_v7())?;
    header.recovery = Some(code.wrap(&vk, &header).map_err(vault::map_core_err)?);
    let vault = create_with(folder, key, header, vk, label, step, false)?;
    tracing::info!("library created");
    Ok((vault, code))
}

/// Join an existing vault as a new library in `folder` (ADR-024).
///
/// The `header` and vault key come from iCloud, already authenticated by the
/// caller. The library starts empty with a new device identity and pushes
/// nothing until it has pulled the whole feed once.
///
/// # Errors
/// As [`create`].
pub fn join(
    folder: &Path,
    key: &DatabaseKey,
    header: &VaultHeader,
    vk: VaultKey,
    label: Option<&str>,
) -> Result<OpenVault, Error> {
    let vault = create_with(folder, key, header.clone(), vk, label, last_step(), true)?;
    tracing::info!("library joined");
    Ok(vault)
}

/// A new library in `folder` holding an existing vault's key and header,
/// for a backup to be copied into.
pub(crate) fn create_for_restore(
    folder: &Path,
    key: &DatabaseKey,
    header: &VaultHeader,
    vk: VaultKey,
) -> Result<OpenVault, Error> {
    create_with(
        folder,
        key,
        header.clone(),
        vk,
        Some("restored"),
        last_step(),
        false,
    )
}

/// Open the library in `folder` with `key`. Never creates, resets or
/// replaces anything: every refusal leaves the files as they were, apart
/// from a rollback journal the key check allows rolling back.
///
/// # Errors
/// - [`Error::NotFound`] if none of the library's database is there.
/// - [`Error::Refused`] with the reason it can't be opened.
/// - [`Error::Sqlite`] / [`Error::Store`] on a failed migration.
pub fn open(folder: &Path, key: &DatabaseKey) -> Result<OpenVault, Error> {
    let app = app_id()?;
    let db = database_path(folder);
    let lease = take_lease(&db)?;
    let opened = kafkade_store::open(&db, key, &app, provider(), Repair::AllowIfKeyCheckMatches)
        .map_err(refusal_of_open)?;
    let standing = opened.header.standing(&migrations::SET)?;
    match standing {
        Standing::PartWay { .. } | Standing::Complete { .. } => {}
        Standing::Newer { .. } => return Err(Error::Refused(Refusal::NewerVersion)),
        _ => return Err(Error::Refused(Refusal::Damaged)),
    }
    if opened.key_check == KeyCheckState::NeedsRepair {
        match opened.library.repair_key_check(key, &app) {
            Ok(()) | Err(OpenError::KeyCheckFine) => {}
            Err(e) => return Err(refusal_of_open(e)),
        }
    }
    let mut conn = opened.library.into_connection();
    conn.busy_timeout(BUSY_TIMEOUT)?;
    migrations::migrate(&mut conn, standing)?;
    let Some((vk, header)) = interim::read(&conn)? else {
        return Err(Error::Refused(Refusal::Damaged));
    };
    let device = vault::load_local_device(&conn, &vk)?;
    let vault = OpenVault::from_library(conn, vk, header, device, folder.to_path_buf(), lease);
    tracing::info!("library opened");
    // Apply events an older build set aside, now that this build may know
    // their kind (#251). Never blocks unlocking.
    if let Err(e) = crate::sync::replay_retained(&vault) {
        tracing::warn!(error = %e, "replaying retained events failed");
    }
    Ok(vault)
}

/// Erase the library in `folder`, after the owner confirmed (FR-007).
///
/// Its files go under its lease through kafkade-core's shared removal, the
/// database first and the lease's file last, then the folder if nothing
/// else is in it. A stop part way leaves nothing that opens, and erasing
/// again finishes. The library must be closed. Returns whether a library
/// was there.
///
/// # Errors
/// [`Error::Refused`] with [`Refusal::Busy`] if another process holds the
/// library, or [`Refusal::CantWrite`] if a file can't be removed.
pub fn erase(folder: &Path) -> Result<bool, Error> {
    let lease = match take_lease(&database_path(folder)) {
        Ok(lease) => lease,
        Err(Error::NotFound) => return Ok(false),
        Err(e) => return Err(e),
    };
    let removed =
        kafkade_store::remove(lease, FolderChoice::RemoveIfEmpty).map_err(|e| match e {
            RemoveError::Stopped {
                cause: std::io::ErrorKind::ResourceBusy,
                ..
            } => Error::Refused(Refusal::Busy),
            _ => Error::Refused(Refusal::CantWrite),
        })?;
    tracing::info!("library erased");
    Ok(removed.library)
}

/// Erase a vault package an earlier build left at `package` (D1), after the
/// owner confirmed. Only a folder is removed, never through a link. Returns
/// whether one was there.
///
/// # Errors
/// [`Error::Refused`] with [`Refusal::CantWrite`] if it can't be removed.
pub fn erase_earlier_build(package: &Path) -> Result<bool, Error> {
    match std::fs::symlink_metadata(package) {
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => Ok(false),
        Ok(found) if found.is_dir() => {
            std::fs::remove_dir_all(package).map_err(|_| Error::Refused(Refusal::CantWrite))?;
            tracing::info!("earlier build's vault erased");
            Ok(true)
        }
        _ => Err(Error::Refused(Refusal::CantWrite)),
    }
}

fn create_with(
    folder: &Path,
    key: &DatabaseKey,
    header: VaultHeader,
    vk: VaultKey,
    label: Option<&str>,
    step: u32,
    pending_reconcile: bool,
) -> Result<OpenVault, Error> {
    let app = app_id()?;
    std::fs::create_dir_all(folder).map_err(|_| Error::Refused(Refusal::CantWrite))?;
    let db = database_path(folder);
    let lease = take_lease(&db)?;
    if kafkade_store::present(&db)
        .map_err(refusal_of_open)?
        .any_library_file()
    {
        return Err(Error::Refused(Refusal::CantWrite));
    }
    let library = kafkade_store::create(&db, key, &app, provider(), &migrations::SET, step)
        .map_err(|e| refusal_of_create(&e))?;
    let mut conn = library.into_connection();
    conn.busy_timeout(BUSY_TIMEOUT)?;
    let device = new_device(&mut conn, &vk, &header, label, pending_reconcile)?;
    Ok(OpenVault::from_library(
        conn,
        vk,
        header,
        device,
        folder.to_path_buf(),
        lease,
    ))
}

/// Mint this device's identity and store it with the interim rows, in one
/// transaction, so a library never holds only some of them.
fn new_device(
    conn: &mut Connection,
    vk: &VaultKey,
    header: &VaultHeader,
    label: Option<&str>,
    pending_reconcile: bool,
) -> Result<LocalDevice, Error> {
    let mut device_id = [0_u8; 16];
    brega_crypto::random::fill_random(&mut device_id)?;
    let signing_key = SigningKey::try_generate().map_err(vault::map_crypto_err)?;
    let verifying = signing_key.verifying_key();
    let tx = conn.transaction()?;
    interim::write(&tx, vk, header)?;
    vault::save_local_device(&tx, vk, &device_id, &signing_key)?;
    vault::register_device(&tx, &device_id, &verifying, label)?;
    if pending_reconcile {
        crate::sync::mark_pending_reconcile(&tx)?;
    }
    tx.commit()?;
    Ok(LocalDevice {
        device_id,
        signing_key,
    })
}

fn last_step() -> u32 {
    migrations::SET.last_step()
}

fn app_id() -> Result<AppId, Error> {
    AppId::new(APP_ID).map_err(|_| Error::InvalidState("brega's app id is invalid"))
}

/// The crypto provider brega builds `SQLCipher` with.
const fn provider() -> Provider {
    if cfg!(target_vendor = "apple") {
        Provider::CommonCrypto
    } else {
        Provider::OpenSsl
    }
}

fn take_lease(db: &Path) -> Result<Lease, Error> {
    Lease::exclusive(db, LEASE_WAIT).map_err(|e| match e {
        LeaseError::Busy => Error::Refused(Refusal::Busy),
        LeaseError::File(std::io::ErrorKind::NotFound) => Error::NotFound,
        _ => Error::Refused(Refusal::CantWrite),
    })
}

fn exists(path: &Path) -> Result<bool, Error> {
    match std::fs::symlink_metadata(path) {
        Ok(_) => Ok(true),
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => Ok(false),
        Err(_) => Err(Error::Refused(Refusal::CantWrite)),
    }
}

/// The refusal for a shared-store open or inspect result (contracts/ffi-library.md).
fn refusal_of_open(e: OpenError) -> Error {
    let reason = match e {
        OpenError::NotFound => return Error::NotFound,
        OpenError::UnsafeEngine(_) => {
            return Error::InvalidState("the database code isn't safe to use");
        }
        OpenError::KeyCheckFine => return Error::InvalidState("the key check already matches"),
        OpenError::NotEncrypted => Refusal::NotEncrypted,
        OpenError::ProbablyWrongKey => Refusal::WrongKey,
        OpenError::ProbablyDamaged => Refusal::Damaged,
        OpenError::KeyCheckNewer => Refusal::NewerVersion,
        OpenError::Busy => Refusal::Busy,
        OpenError::AlreadyExists | OpenError::CantWrite | OpenError::File(_) => Refusal::CantWrite,
        OpenError::Database(failure) => refusal_of_sqlite(failure),
        // `NeedsRepair` with no matching key check, and anything newer.
        _ => Refusal::WrongKeyOrDamaged,
    };
    Error::Refused(reason)
}

fn refusal_of_create(e: &CreateError) -> Error {
    match e {
        CreateError::NotCreated(e)
        | CreateError::PublishedWithoutKeyCheck(e)
        | CreateError::Published(e) => refusal_of_open(*e),
        CreateError::Migration(e) => refusal_of_store(*e),
        _ => Error::Refused(Refusal::CantWrite),
    }
}

fn refusal_of_store(e: StoreError) -> Error {
    let reason = match e {
        StoreError::InvalidSet { .. } => return Error::Store(e),
        StoreError::Busy { .. } => Refusal::Busy,
        StoreError::Ahead { .. } => Refusal::NewerVersion,
        StoreError::ReadOnly => Refusal::CantWrite,
        StoreError::StepFailed { cause, .. } | StoreError::Database(cause) => {
            refusal_of_sqlite(cause)
        }
        _ => Refusal::Damaged,
    };
    Error::Refused(reason)
}

fn refusal_of_sqlite(failure: SqliteFailure) -> Refusal {
    match failure.category() {
        ErrorCategory::Damaged => Refusal::Damaged,
        _ => Refusal::CantWrite,
    }
}

#[cfg(test)]
mod tests {
    #![allow(clippy::expect_used)]

    use super::*;

    #[test]
    fn folder_names_round_trip_and_reject_other_names() {
        let id = new_library_id().expect("id");
        let name = folder_name(&id);
        assert_eq!(name.len(), 32);
        assert_eq!(
            parse_folder_name(&name).map(|p| *p.as_bytes()),
            Some(*id.as_bytes())
        );
        for other in ["", "brega.bregavault", &name[..31], &"g".repeat(32)] {
            assert!(parse_folder_name(other).is_none(), "{other}");
        }
    }

    #[test]
    fn an_empty_or_missing_folder_has_no_library() {
        let dir = tempfile::tempdir().expect("dir");
        assert_eq!(
            status(&dir.path().join("none"), None).expect("status"),
            Status::None
        );
        assert_eq!(status(dir.path(), None).expect("status"), Status::None);
        assert!(list(&dir.path().join("none")).expect("list").is_empty());
    }
}
