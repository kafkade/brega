//! Encrypted backups for the app (R-09, issue #243): back up to a file the
//! user keeps (e.g. in Files), and restore one on any device (R-08).
//!
//! A backup is the whole vault, encrypted under a key derived from the
//! Vault Key (ADR-018). Restoring needs the recovery code that was current
//! when the backup was made, or the Vault Key (e.g. from iCloud Keychain).
//! Restores make a new library with this device's new key, and are clones:
//! it gets a fresh device identity, so it can never collide with a device
//! that still exists.

use std::path::PathBuf;

use brega_storage::backup;
use brega_storage::vault::Unlock;

use crate::BregaError;
use std::sync::Arc;

use crate::lifecycle::{self, BregaVaultRecovered};
use crate::workspace::Workspace;

/// A backup that was written.
#[derive(Clone, Debug, uniffi::Record)]
pub struct BregaBackupWritten {
    /// Vault UUID.
    pub vault_id: String,
    /// Events captured.
    pub event_count: u64,
    /// Size of the file, bytes.
    pub archive_bytes: u64,
}

/// What a backup file says about itself, read without unlocking it.
/// Unauthenticated: only for choosing a key and showing the user.
#[derive(Clone, Debug, uniffi::Record)]
pub struct BregaBackupSummary {
    /// Vault UUID.
    pub vault_id: String,
    /// When it was made (RFC 3339).
    pub created_at: String,
    /// Events it holds.
    pub event_count: u64,
}

fn map_restore_err(e: brega_storage::Error) -> BregaError {
    match e {
        brega_storage::Error::InvalidVaultOrCredentials => BregaError::InvalidCredentials,
        brega_storage::Error::EventLogIntegrity => BregaError::InvalidState {
            message: "the backup is damaged".into(),
        },
        other => other.into(),
    }
}

/// Read a backup's vault id, date, and size without unlocking it.
///
/// # Errors
/// [`BregaError::InvalidCredentials`] if the file isn't a brega backup,
/// [`BregaError::StorageError`] if it can't be read.
#[allow(clippy::needless_pass_by_value)]
#[uniffi::export]
pub fn backup_summary(backup_path: String) -> Result<BregaBackupSummary, BregaError> {
    let s = backup::inspect(&PathBuf::from(backup_path)).map_err(map_restore_err)?;
    Ok(BregaBackupSummary {
        vault_id: s.vault_id.to_string(),
        created_at: s.created_at,
        event_count: s.event_count,
    })
}

/// Restore the backup at `backup_path` into a new library in `folder`.
///
/// `key` is this device's new library key, already in the Keychain, and
/// `recovery_code` the code that was current when the backup was made. The
/// library gets a fresh device identity. Returns it with the Vault Key for the
/// synced Keychain item.
///
/// # Errors
/// [`BregaError::InvalidInput`] for a malformed code or key,
/// [`BregaError::InvalidCredentials`] for a wrong code or a file that isn't
/// a backup, [`BregaError::InvalidState`] for a damaged backup,
/// [`BregaError::Refused`] if a library is already in `folder`.
#[allow(clippy::needless_pass_by_value)]
#[uniffi::export]
pub fn restore_library_backup(
    backup_path: String,
    folder: String,
    key: Vec<u8>,
    recovery_code: String,
) -> Result<BregaVaultRecovered, BregaError> {
    let key = lifecycle::parse_library_key(key)?;
    let code = lifecycle::parse_code(recovery_code)?;
    let v = backup::restore_into_library(
        &PathBuf::from(backup_path),
        &PathBuf::from(&folder),
        &key,
        Unlock::Recovery(&code),
    )
    .map_err(map_restore_err)?;
    Ok(BregaVaultRecovered {
        vault_key: v.vault_key().as_secret().expose_secret().to_vec(),
        workspace: lifecycle::workspace(v, folder),
    })
}

/// Restore a backup into a new library with the Vault Key (e.g. from iCloud
/// Keychain); as [`restore_library_backup`].
///
/// # Errors
/// As [`restore_library_backup`]; [`BregaError::InvalidInput`] for a Vault
/// Key that isn't 32 bytes.
#[allow(clippy::needless_pass_by_value)]
#[uniffi::export]
pub fn restore_library_backup_with_key(
    backup_path: String,
    folder: String,
    key: Vec<u8>,
    vault_key: Vec<u8>,
) -> Result<Arc<Workspace>, BregaError> {
    let key = lifecycle::parse_library_key(key)?;
    let vk = lifecycle::parse_key(vault_key)?;
    let v = backup::restore_into_library(
        &PathBuf::from(backup_path),
        &PathBuf::from(&folder),
        &key,
        Unlock::Key(vk),
    )
    .map_err(map_restore_err)?;
    Ok(lifecycle::workspace(v, folder))
}

#[uniffi::export]
impl Workspace {
    /// Write an encrypted backup of the whole vault to `backup_path`
    /// (replaced atomically if it exists).
    ///
    /// # Errors
    /// [`BregaError::Locked`] if locked, [`BregaError::StorageError`] if the
    /// file can't be written.
    // The vault is used until the backup is written.
    #[allow(clippy::needless_pass_by_value, clippy::significant_drop_tightening)]
    pub fn create_backup(&self, backup_path: String) -> Result<BregaBackupWritten, BregaError> {
        let guard = self.lock_vault()?;
        let vault = guard.as_ref().ok_or(BregaError::Locked)?;
        // Capture uncollected edits as sync events first (they join the
        // outbox), so the snapshot's journal matches its rows: a copy
        // restored from it sends only later edits, which merge field by field
        // with this device's (ADR-023).
        brega_storage::sync::collect_local_changes(vault)?;
        let info = backup::create(vault, &PathBuf::from(backup_path))?;
        Ok(BregaBackupWritten {
            vault_id: info.vault_id.to_string(),
            event_count: info.event_count,
            archive_bytes: info.archive_bytes,
        })
    }
}
