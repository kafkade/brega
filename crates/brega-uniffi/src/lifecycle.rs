//! App vault lifecycle (vault format v3, ADR-022): create a vault, open it
//! with the Vault Key from the Keychain, recover it with the recovery code.
//!
//! The Vault Key crosses the FFI boundary only to be stored in (or read
//! from) the Keychain by the app. It is never logged.

use std::path::PathBuf;
use std::sync::Arc;

use brega_core::vault::{RecoveryCode, VaultKey};
use brega_crypto::SecretBytes;
use brega_storage::vault::{self, Unlock};
use zeroize::Zeroizing;

use crate::BregaError;
use crate::workspace::Workspace;

/// A newly created vault.
#[derive(uniffi::Record)]
pub struct BregaVaultCreated {
    /// Open workspace.
    pub workspace: Arc<Workspace>,
    /// The 32-byte Vault Key, to store in the Keychain.
    pub vault_key: Vec<u8>,
    /// Recovery code to show the user once (`XXXXX-XXXXX-XXXXX-XXXXX-XXXXXX`).
    pub recovery_code: String,
}

/// A vault opened with its recovery code on a new device.
#[derive(uniffi::Record)]
pub struct BregaVaultRecovered {
    /// Open workspace.
    pub workspace: Arc<Workspace>,
    /// The 32-byte Vault Key, to store in this device's Keychain.
    pub vault_key: Vec<u8>,
}

fn workspace(v: brega_storage::OpenVault, path: String) -> Arc<Workspace> {
    Workspace::from_vault(v, path)
}

fn key_bytes(v: &brega_storage::OpenVault) -> Vec<u8> {
    v.vault_key().as_secret().expose_secret().to_vec()
}

fn map_open_err(e: brega_storage::Error) -> BregaError {
    match e {
        brega_storage::Error::NotFound => BregaError::VaultNotFound,
        brega_storage::Error::VaultNeedsReinit => BregaError::InvalidState {
            message: e.to_string(),
        },
        other => other.into(),
    }
}

/// Non-secret facts about a vault, read from its header without unlocking.
#[derive(uniffi::Record)]
pub struct BregaVaultInfo {
    /// Vault UUID.
    pub vault_id: String,
    /// Vault format version.
    pub format_version: u16,
    /// Whether the header has a recovery-code slot.
    pub has_recovery_slot: bool,
}

/// Read a vault's header without unlocking it (e.g. to find which Keychain
/// item holds its key).
///
/// # Errors
/// [`BregaError::VaultNotFound`] if absent, [`BregaError::InvalidState`] for
/// an older vault format, [`BregaError::InvalidCredentials`] if malformed.
#[uniffi::export]
#[allow(clippy::needless_pass_by_value)]
pub fn vault_info(path: String) -> Result<BregaVaultInfo, BregaError> {
    let status = vault::status(&PathBuf::from(&path)).map_err(map_open_err)?;
    Ok(BregaVaultInfo {
        vault_id: status.vault_id.to_string(),
        format_version: status.format_version,
        has_recovery_slot: status.has_recovery_slot,
    })
}

/// Create a new vault package at `path` with a fresh Vault Key and
/// recovery code. Fails if `path` exists.
///
/// # Errors
/// [`BregaError::StorageError`] on I/O or database failures.
#[allow(clippy::needless_pass_by_value)]
#[uniffi::export]
pub fn create_vault(
    path: String,
    device_label: Option<String>,
) -> Result<BregaVaultCreated, BregaError> {
    let (v, code) = vault::create(&PathBuf::from(&path), device_label.as_deref())?;
    Ok(BregaVaultCreated {
        vault_key: key_bytes(&v),
        recovery_code: code.to_display().to_string(),
        workspace: workspace(v, path),
    })
}

/// Open the vault at `path` with its Vault Key (from the Keychain).
///
/// # Errors
/// [`BregaError::VaultNotFound`] if absent, [`BregaError::InvalidInput`]
/// if the key isn't 32 bytes, [`BregaError::InvalidCredentials`] for a
/// wrong key, [`BregaError::InvalidState`] for an older vault format.
#[allow(clippy::needless_pass_by_value)]
#[uniffi::export]
pub fn open_vault_with_key(path: String, vault_key: Vec<u8>) -> Result<Arc<Workspace>, BregaError> {
    let vault_key = Zeroizing::new(vault_key);
    let bytes: [u8; 32] =
        vault_key
            .as_slice()
            .try_into()
            .map_err(|_| BregaError::InvalidInput {
                message: "vault key must be 32 bytes".into(),
            })?;
    let vk = VaultKey::from_secret(SecretBytes::new(bytes));
    let v = vault::open_with(&PathBuf::from(&path), Unlock::Key(vk)).map_err(map_open_err)?;
    Ok(workspace(v, path))
}

/// Open the vault at `path` with its recovery code, returning the Vault Key
/// for this device's Keychain.
///
/// # Errors
/// [`BregaError::InvalidInput`] for a malformed code,
/// [`BregaError::InvalidCredentials`] for a wrong one, otherwise as
/// [`open_vault_with_key`].
#[allow(clippy::needless_pass_by_value)]
#[uniffi::export]
pub fn recover_vault(
    path: String,
    recovery_code: String,
) -> Result<BregaVaultRecovered, BregaError> {
    let recovery_code = Zeroizing::new(recovery_code);
    let code = RecoveryCode::parse(&recovery_code).map_err(|_| BregaError::InvalidInput {
        message: "recovery code must be 26 characters (letters and digits)".into(),
    })?;
    let v =
        vault::open_with(&PathBuf::from(&path), Unlock::Recovery(&code)).map_err(map_open_err)?;
    Ok(BregaVaultRecovered {
        vault_key: key_bytes(&v),
        workspace: workspace(v, path),
    })
}

#[uniffi::export]
impl Workspace {
    /// Replace the recovery code. The old code stops working; show the new
    /// one to the user once.
    ///
    /// # Errors
    /// [`BregaError::Locked`] if locked, [`BregaError::StorageError`] if the
    /// header cannot be written.
    pub fn reset_recovery_code(&self) -> Result<String, BregaError> {
        let code = self
            .lock_vault()?
            .as_mut()
            .ok_or(BregaError::Locked)?
            .set_recovery_code()?;
        Ok(code.to_display().to_string())
    }
}
