//! App vault lifecycle (vault format v3, ADR-022): create a vault, open it
//! with the Vault Key from the Keychain, recover it with the recovery code.
//!
//! A new device joins a vault from iCloud (spec 001, ADR-024) with the
//! vault's sealed header and either the synced key or the recovery code.
//!
//! The Vault Key crosses the FFI boundary only to be stored in (or read
//! from) the Keychain by the app. It is never logged.

use std::path::PathBuf;
use std::sync::Arc;

use brega_core::vault::{self as core_vault, RecoveryCode, VaultKey};
use brega_crypto::SecretBytes;
use brega_storage::library;
use brega_storage::vault::{self, Unlock};
use kafkade_crypt::DatabaseKey;
use zeroize::Zeroizing;

use crate::BregaError;
use crate::workspace::Workspace;

/// A newly created vault. Its recovery code isn't a field here: take it once
/// with [`Workspace::take_new_recovery_code`] (spec 002).
#[derive(uniffi::Record)]
pub struct BregaVaultCreated {
    /// Open workspace.
    pub workspace: Arc<Workspace>,
    /// The 32-byte Vault Key, to store in the Keychain.
    pub vault_key: Vec<u8>,
}

/// A vault opened with its recovery code on a new device.
#[derive(uniffi::Record)]
pub struct BregaVaultRecovered {
    /// Open workspace.
    pub workspace: Arc<Workspace>,
    /// The 32-byte Vault Key, to store in this device's Keychain.
    pub vault_key: Vec<u8>,
}

/// The vault header sealed for iCloud, both ways (ADR-024).
#[derive(uniffi::Record)]
pub struct BregaSealedHeaders {
    /// `header-r`: sealed under the recovery code.
    pub recovery: Vec<u8>,
    /// `header-k`: sealed under the Vault Key.
    pub key: Vec<u8>,
}

pub fn workspace(v: brega_storage::OpenVault, path: String) -> Arc<Workspace> {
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

/// Map a sealing or opening failure without revealing its cause.
fn map_sealed_err(e: brega_core::Error) -> BregaError {
    match e {
        brega_core::Error::UnsupportedVaultVersion { .. } => BregaError::StorageError {
            message: "vault requires a newer version of brega".into(),
        },
        brega_core::Error::InvalidVaultOrCredentials => BregaError::InvalidCredentials,
        other => BregaError::InternalError {
            message: other.to_string(),
        },
    }
}

pub fn parse_key(vault_key: Vec<u8>) -> Result<VaultKey, BregaError> {
    let vault_key = Zeroizing::new(vault_key);
    let bytes: [u8; 32] =
        vault_key
            .as_slice()
            .try_into()
            .map_err(|_| BregaError::InvalidInput {
                message: "vault key must be 32 bytes".into(),
            })?;
    Ok(VaultKey::from_secret(SecretBytes::new(bytes)))
}

/// Move a new recovery code out of its erasing owner for a direct return to
/// Swift, without a copy. `UniFFI` lowers a returned `String` by moving its
/// allocation into the buffer Swift reads; a clone, or a field in a record
/// (which `UniFFI` copies, then drops unwiped), would leave a copy nothing
/// wipes (spec 002, research R1, R4).
pub fn hand_over(shown: &mut Zeroizing<String>) -> String {
    std::mem::take(&mut **shown)
}

pub fn parse_code(recovery_code: String) -> Result<RecoveryCode, BregaError> {
    let recovery_code = Zeroizing::new(recovery_code);
    RecoveryCode::parse(&recovery_code).map_err(|_| BregaError::InvalidInput {
        message: "recovery code must be 26 characters (letters and digits)".into(),
    })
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
/// recovery code. Fails if `path` exists. The new workspace holds the code
/// until [`Workspace::take_new_recovery_code`] takes it.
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
    let vault_key = key_bytes(&v);
    let workspace = workspace(v, path);
    workspace.hold_new_recovery_code(code.to_display());
    Ok(BregaVaultCreated {
        workspace,
        vault_key,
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
    let vk = parse_key(vault_key)?;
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
    let code = parse_code(recovery_code)?;
    let v =
        vault::open_with(&PathBuf::from(&path), Unlock::Recovery(&code)).map_err(map_open_err)?;
    Ok(BregaVaultRecovered {
        vault_key: key_bytes(&v),
        workspace: workspace(v, path),
    })
}

/// The id of the vault whose sealed `header-k` this key opens (to check a
/// synced key belongs to the vault in iCloud before joining).
///
/// # Errors
/// [`BregaError::InvalidCredentials`] if the key doesn't open it (or it is
/// damaged), [`BregaError::InvalidInput`] for a key that isn't 32 bytes.
#[allow(clippy::needless_pass_by_value)]
#[uniffi::export]
pub fn sealed_header_vault_id(
    sealed_header_k: Vec<u8>,
    vault_key: Vec<u8>,
) -> Result<String, BregaError> {
    let vk = parse_key(vault_key)?;
    let header = core_vault::open_header_with_key(&sealed_header_k, &vk).map_err(map_sealed_err)?;
    Ok(header.vault_id.to_string())
}

/// Join the vault in iCloud as a new device at `path` (which must not
/// exist), with the synced Vault Key. The vault starts empty and pushes
/// nothing until it has pulled the whole feed.
///
/// # Errors
/// [`BregaError::InvalidCredentials`] if the key doesn't open the sealed
/// header, [`BregaError::InvalidInput`] for a malformed key,
/// [`BregaError::StorageError`] if `path` exists or can't be written.
#[allow(clippy::needless_pass_by_value)]
#[uniffi::export]
pub fn join_vault_with_key(
    path: String,
    sealed_header_k: Vec<u8>,
    vault_key: Vec<u8>,
    device_label: Option<String>,
) -> Result<Arc<Workspace>, BregaError> {
    let vk = parse_key(vault_key)?;
    let header = core_vault::open_header_with_key(&sealed_header_k, &vk).map_err(map_sealed_err)?;
    let v = vault::join(&PathBuf::from(&path), &header, vk, device_label.as_deref())?;
    Ok(workspace(v, path))
}

/// Join the vault in iCloud as a new device at `path` with its recovery
/// code (no synced key), returning the Vault Key for this device's Keychain.
///
/// # Errors
/// [`BregaError::InvalidCredentials`] for a wrong code or a damaged header,
/// [`BregaError::InvalidInput`] for a malformed code, otherwise as
/// [`join_vault_with_key`].
#[allow(clippy::needless_pass_by_value)]
#[uniffi::export]
pub fn join_vault_with_code(
    path: String,
    sealed_header_r: Vec<u8>,
    recovery_code: String,
    device_label: Option<String>,
) -> Result<BregaVaultRecovered, BregaError> {
    let code = parse_code(recovery_code)?;
    let header =
        core_vault::open_header_with_code(&sealed_header_r, &code).map_err(map_sealed_err)?;
    let vk = code.unwrap(&header).map_err(map_sealed_err)?;
    let v = vault::join(&PathBuf::from(&path), &header, vk, device_label.as_deref())?;
    Ok(BregaVaultRecovered {
        vault_key: key_bytes(&v),
        workspace: workspace(v, path),
    })
}

// ── This device's library (spec 003, contracts/ffi-library.md) ──────────

/// A newly created library. Take its recovery code once with
/// [`Workspace::take_new_recovery_code`] (spec 002).
#[derive(uniffi::Record)]
pub struct BregaLibraryCreated {
    /// Open workspace.
    pub workspace: Arc<Workspace>,
    /// The 32-byte Vault Key, for the synced iCloud Keychain item that lets
    /// another device join (until Phase 3). Never this device's library key.
    pub vault_key: Vec<u8>,
}

/// What a library's folder holds, read without a key.
#[derive(Clone, Copy, Debug, PartialEq, Eq, uniffi::Enum)]
pub enum BregaLibraryStatus {
    /// None of a library's files or leftovers.
    Absent,
    /// At least one of the library's files.
    Present,
    /// Only what an interrupted creation left.
    LeftoversOnly,
    /// An earlier test build's vault is at the old location.
    EarlierBuild,
}

fn map_library_err(e: brega_storage::Error) -> BregaError {
    match e {
        brega_storage::Error::NotFound => BregaError::VaultNotFound,
        other => other.into(),
    }
}

/// A library key from Swift, wrapped at once; the bytes are wiped.
pub fn parse_library_key(key: Vec<u8>) -> Result<DatabaseKey, BregaError> {
    let key = Zeroizing::new(key);
    let bytes: &[u8; 32] = key
        .as_slice()
        .try_into()
        .map_err(|_| BregaError::InvalidInput {
            message: "library key must be 32 bytes".into(),
        })?;
    Ok(DatabaseKey::from_bytes(bytes))
}

/// A new random 16-byte library id.
///
/// # Errors
/// [`BregaError::InvalidState`] if the random source fails.
#[uniffi::export]
pub fn new_library_id() -> Result<Vec<u8>, BregaError> {
    Ok(library::new_library_id()?.as_bytes().to_vec())
}

/// A new random 32-byte library key, returned directly for the Keychain and
/// never kept by Rust (spec 002's rule for secrets leaving Rust).
///
/// # Errors
/// [`BregaError::InvalidState`] if the random source fails.
#[uniffi::export]
pub fn new_library_key() -> Result<Vec<u8>, BregaError> {
    Ok(library::new_key()?.expose().to_vec())
}

/// What `folder` holds, without a key; an earlier build's vault at
/// `old_package` comes first.
///
/// # Errors
/// [`BregaError::Refused`] if the folder can't be read.
#[allow(clippy::needless_pass_by_value)]
#[uniffi::export]
pub fn library_status(
    folder: String,
    old_package: Option<String>,
) -> Result<BregaLibraryStatus, BregaError> {
    let old = old_package.map(PathBuf::from);
    Ok(
        match library::status(&PathBuf::from(folder), old.as_deref())? {
            library::Status::None => BregaLibraryStatus::Absent,
            library::Status::Present => BregaLibraryStatus::Present,
            library::Status::LeftoversOnly => BregaLibraryStatus::LeftoversOnly,
            library::Status::EarlierBuild => BregaLibraryStatus::EarlierBuild,
        },
    )
}

/// Create a library in `folder` with `key`, which the app has already saved
/// in the Keychain. The workspace holds the new recovery code until
/// [`Workspace::take_new_recovery_code`] takes it.
///
/// # Errors
/// [`BregaError::Refused`] if a library is already there, the folder can't
/// be written, or it is busy; [`BregaError::InvalidInput`] for a key that
/// isn't 32 bytes.
#[allow(clippy::needless_pass_by_value)]
#[uniffi::export]
pub fn create_library(
    folder: String,
    key: Vec<u8>,
    device_label: Option<String>,
) -> Result<BregaLibraryCreated, BregaError> {
    let key = parse_library_key(key)?;
    let (v, code) = library::create(&PathBuf::from(&folder), &key, device_label.as_deref())?;
    let vault_key = key_bytes(&v);
    let workspace = workspace(v, folder);
    workspace.hold_new_recovery_code(code.to_display());
    Ok(BregaLibraryCreated {
        workspace,
        vault_key,
    })
}

/// Open the library in `folder` with this device's key. Never creates,
/// resets or replaces anything.
///
/// # Errors
/// [`BregaError::VaultNotFound`] if no library is there,
/// [`BregaError::Refused`] with the reason it can't be opened,
/// [`BregaError::InvalidInput`] for a key that isn't 32 bytes.
#[allow(clippy::needless_pass_by_value)]
#[uniffi::export]
pub fn open_library(folder: String, key: Vec<u8>) -> Result<Arc<Workspace>, BregaError> {
    let key = parse_library_key(key)?;
    let v = library::open(&PathBuf::from(&folder), &key).map_err(map_library_err)?;
    Ok(workspace(v, folder))
}

/// Join the vault in iCloud as a new library in `folder`, with the synced
/// Vault Key and this device's new library `key`.
///
/// # Errors
/// [`BregaError::InvalidCredentials`] if the Vault Key doesn't open the
/// sealed header, [`BregaError::InvalidInput`] for a malformed key,
/// [`BregaError::Refused`] if a library is already there.
#[allow(clippy::needless_pass_by_value)]
#[uniffi::export]
pub fn join_library_with_key(
    folder: String,
    key: Vec<u8>,
    sealed_header_k: Vec<u8>,
    vault_key: Vec<u8>,
    device_label: Option<String>,
) -> Result<Arc<Workspace>, BregaError> {
    let key = parse_library_key(key)?;
    let vk = parse_key(vault_key)?;
    let header = core_vault::open_header_with_key(&sealed_header_k, &vk).map_err(map_sealed_err)?;
    let v = library::join(
        &PathBuf::from(&folder),
        &key,
        &header,
        vk,
        device_label.as_deref(),
    )?;
    Ok(workspace(v, folder))
}

/// Join the vault in iCloud as a new library in `folder` with the recovery
/// code, returning the Vault Key for the synced Keychain item.
///
/// # Errors
/// [`BregaError::InvalidCredentials`] for a wrong code or a damaged header,
/// otherwise as [`join_library_with_key`].
#[allow(clippy::needless_pass_by_value)]
#[uniffi::export]
pub fn join_library_with_code(
    folder: String,
    key: Vec<u8>,
    sealed_header_r: Vec<u8>,
    recovery_code: String,
    device_label: Option<String>,
) -> Result<BregaVaultRecovered, BregaError> {
    let key = parse_library_key(key)?;
    let code = parse_code(recovery_code)?;
    let header =
        core_vault::open_header_with_code(&sealed_header_r, &code).map_err(map_sealed_err)?;
    let vk = code.unwrap(&header).map_err(map_sealed_err)?;
    let v = library::join(
        &PathBuf::from(&folder),
        &key,
        &header,
        vk,
        device_label.as_deref(),
    )?;
    Ok(BregaVaultRecovered {
        vault_key: key_bytes(&v),
        workspace: workspace(v, folder),
    })
}

#[allow(clippy::needless_pass_by_value)]
#[uniffi::export]
impl Workspace {
    /// Seal this vault's header for iCloud with `recovery_code`, which must
    /// open the header's recovery slot, and with the Vault Key.
    ///
    /// # Errors
    /// [`BregaError::InvalidCredentials`] if the code isn't this vault's,
    /// [`BregaError::InvalidInput`] if it is malformed,
    /// [`BregaError::Locked`] if locked.
    pub fn seal_icloud_headers(
        &self,
        recovery_code: String,
    ) -> Result<BregaSealedHeaders, BregaError> {
        let code = parse_code(recovery_code)?;
        self.with_open_vault(|v| {
            code.unwrap(v.header()).map_err(map_sealed_err)?;
            Ok(BregaSealedHeaders {
                recovery: core_vault::seal_header_with_code(v.header(), &code)
                    .map_err(map_sealed_err)?,
                key: core_vault::seal_header_with_key(v.header(), v.vault_key())
                    .map_err(map_sealed_err)?,
            })
        })
    }

    /// This vault's header sealed under the Vault Key only (`header-k`).
    ///
    /// # Errors
    /// [`BregaError::Locked`] if locked.
    pub fn seal_icloud_header_key(&self) -> Result<Vec<u8>, BregaError> {
        self.with_open_vault(|v| {
            core_vault::seal_header_with_key(v.header(), v.vault_key()).map_err(map_sealed_err)
        })
    }

    /// Adopt the recovery slot from another device's sealed `header-k`
    /// (after it reset the code). Returns whether this vault's slot changed.
    ///
    /// # Errors
    /// [`BregaError::InvalidCredentials`] if it doesn't open with this
    /// vault's key or belongs to another vault; [`BregaError::Locked`] if
    /// locked.
    pub fn adopt_header(&self, sealed_header_k: Vec<u8>) -> Result<bool, BregaError> {
        let changed = self
            .lock_vault()?
            .as_mut()
            .ok_or(BregaError::Locked)
            .and_then(|v| {
                let header = core_vault::open_header_with_key(&sealed_header_k, v.vault_key())
                    .map_err(map_sealed_err)?;
                Ok(v.adopt_recovery_slot(&header)?)
            })?;
        Ok(changed)
    }

    /// An opaque 16-byte tag for this vault, to tell whether iCloud holds it.
    ///
    /// # Errors
    /// [`BregaError::Locked`] if locked.
    pub fn vault_tag(&self) -> Result<Vec<u8>, BregaError> {
        self.with_open_vault(|v| Ok(core_vault::vault_tag(v.header().vault_id).to_vec()))
    }

    /// The recovery code of a vault this workspace just created, once; `None`
    /// afterwards and for any other workspace. Returned directly, not in a
    /// record, so it isn't copied on the way out (spec 002). Only
    /// `BregaSwift`'s `createVault` calls it.
    pub fn take_new_recovery_code(&self) -> Option<String> {
        // A poisoned lock fails closed: the wrapper then reports the error.
        let mut held = self.new_recovery_code.lock().ok()?.take()?;
        Some(hand_over(&mut held))
    }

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
        Ok(hand_over(&mut code.to_display()))
    }
}
