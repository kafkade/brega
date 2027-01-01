//! On-disk vault: create / open / lock / status (format v3, ADR-022).
//!
//! ## Layout
//!
//! A vault is a **package directory** (`*.bregavault/`) holding:
//!
//! - `header` — the non-secret [`VaultHeader`] ([`VaultHeader::to_bytes`]),
//!   readable before unlock: ids, versions, and the key slots that wrap the
//!   Vault Key (VK).
//! - `vault.db` — a `SQLCipher` 4 database keyed with
//!   `HKDF(VK, salt = vault_id, "brega/v3/sqlcipher")` (raw key, no PBKDF2).
//!   Every page, including domain tables, is encrypted. Event payloads are
//!   additionally AEAD-encrypted per item for sync.
//!
//! ## Unlocking
//!
//! [`open_with`] accepts any [`Unlock`]: the Vault Key itself (the app reads
//! it from the Keychain), the recovery code, or password + Secret Key (the
//! dormant CLI). A wrong secret, a tampered header slot, or a wrong key for
//! the database all fail as [`Error::InvalidVaultOrCredentials`].
//!
//! Pre-v3 vaults (a single `SQLite` file) are refused with
//! [`Error::VaultNeedsReinit`].

use std::io::Write as _;
use std::path::{Path, PathBuf};

use brega_core::Error as CoreError;
use brega_core::vault::header::{
    Argon2HeaderParams, FORMAT_VERSION, MAGIC, MIN_COMPAT_VERSION, STORAGE_LAYOUT_V1,
};
use brega_core::vault::{KeyHierarchy, RecoveryCode, VaultHeader, VaultKey, generate_vault_key};
use brega_crypto::SecretKey;
use brega_crypto::signature::{SigningKey, VerifyingKey};
use rusqlite::{Connection, OpenFlags, params};
use time::OffsetDateTime;
use time::format_description::well_known::Rfc3339;
use uuid::Uuid;
use zeroize::Zeroizing;

use crate::Error;
use crate::migrations;

/// Header file name inside the vault package.
pub const HEADER_FILE: &str = "header";
/// Database file name inside the vault package.
pub const DATABASE_FILE: &str = "vault.db";

/// A secret that unlocks a vault.
pub enum Unlock<'a> {
    /// The Vault Key itself (e.g. from the Keychain).
    Key(VaultKey),
    /// The recovery code (recovery slot).
    Recovery(&'a RecoveryCode),
    /// Password + account Secret Key (password slot, 2SKD).
    Password {
        /// Account password.
        password: &'a [u8],
        /// Account Secret Key.
        secret_key: &'a SecretKey,
    },
}

impl Unlock<'_> {
    /// Recover VK from `header` with this secret.
    pub(crate) fn vault_key(self, header: &VaultHeader) -> Result<VaultKey, Error> {
        match self {
            Self::Key(vk) => Ok(vk),
            Self::Recovery(code) => code
                .unwrap(header)
                .map_err(|_| Error::InvalidVaultOrCredentials),
            Self::Password {
                password,
                secret_key,
            } => unwrap_with_password(header, password, secret_key),
        }
    }
}

fn unwrap_with_password(
    header: &VaultHeader,
    password: &[u8],
    secret_key: &SecretKey,
) -> Result<VaultKey, Error> {
    if !header.has_password_slot() {
        return Err(Error::InvalidVaultOrCredentials);
    }
    let urk = KeyHierarchy::derive_unlock_root_key(password, secret_key, header)
        .map_err(|_| Error::InvalidVaultOrCredentials)?;
    let mek =
        KeyHierarchy::derive_mek(&urk, header).map_err(|_| Error::InvalidVaultOrCredentials)?;
    KeyHierarchy::unwrap_vk(&mek, header).map_err(|_| Error::InvalidVaultOrCredentials)
}

/// Status of a vault on disk, readable without unwrapping VK.
#[derive(Clone, Debug)]
pub struct VaultStatus {
    /// Vault identifier (`UUIDv7`).
    pub vault_id: Uuid,
    /// Vault format version.
    pub format_version: u16,
    /// Lowest brega version that can open this vault.
    pub min_compatible_version: u16,
    /// Storage layout identifier (see `brega_core::vault::header::STORAGE_LAYOUT_V1`).
    pub storage_layout: String,
    /// When the vault was created.
    pub created_at: OffsetDateTime,
    /// Whether the password + Secret Key slot is present.
    pub has_password_slot: bool,
    /// Whether the recovery slot is present.
    pub has_recovery_slot: bool,
}

/// Per-device local key material kept inside the vault.
///
/// Ed25519 signing key bytes are encrypted with a small key derived
/// from VK before being stored, so opening the vault requires VK to
/// recover them.
pub struct LocalDevice {
    /// 16-byte device identifier.
    pub device_id: [u8; 16],
    /// Ed25519 signing key for events produced on this device.
    pub signing_key: SigningKey,
}

impl core::fmt::Debug for LocalDevice {
    fn fmt(&self, f: &mut core::fmt::Formatter<'_>) -> core::fmt::Result {
        f.debug_struct("LocalDevice")
            .field("device_id", &hex_short(&self.device_id))
            .field("signing_key", &"<REDACTED>")
            .finish()
    }
}

fn hex_short(b: &[u8]) -> String {
    use std::fmt::Write as _;
    let mut s = String::with_capacity(b.len() * 2);
    for c in b.iter().take(8) {
        let _ = write!(&mut s, "{c:02x}");
    }
    if b.len() > 8 {
        s.push('…');
    }
    s
}

/// Argon2 parameters used when initializing fresh vaults in this build.
///
/// Matches `Argon2Params::BREGA_V1` (architecture §5.2):
/// `t = 3, m = 64 MiB, p = 1`.
pub(crate) const VAULT_INIT_ARGON2: Argon2HeaderParams = Argon2HeaderParams {
    t: 3,
    m_kib: 65_536,
    p: 1,
};

/// Two-secret KDF version stamped into freshly initialized vaults.
const VAULT_INIT_KDF_VERSION: u16 = 1;

/// An unlocked vault — holds an open `SQLite` connection and the
/// decrypted Vault Key in memory.
///
/// `OpenVault` is `Send + !Sync`: only one writer at a time.
pub struct OpenVault {
    // Dropped first, so the connection closes before the lease is released.
    conn: Connection,
    vk: VaultKey,
    header: VaultHeader,
    device: LocalDevice,
    path: PathBuf,
    home: HeaderHome,
    _lease: Option<kafkade_store::Lease>,
}

/// Where an open vault's header lives.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum HeaderHome {
    /// The `header` file of a v3 package (the dormant crates).
    Package,
    /// The interim row inside a library (spec 003, research R3).
    Library,
}

// rusqlite::Connection is Send+!Sync; VaultKey is Send+Sync; this
// composes to Send+!Sync, which is what we want.
const _: fn() = || {
    const fn assert_send<T: Send>() {}
    assert_send::<OpenVault>();
};

impl core::fmt::Debug for OpenVault {
    fn fmt(&self, f: &mut core::fmt::Formatter<'_>) -> core::fmt::Result {
        f.debug_struct("OpenVault")
            .field("path", &self.path)
            .field("vault_id", &self.header.vault_id)
            .field("vk", &"<REDACTED>")
            .field("device", &self.device)
            .finish_non_exhaustive()
    }
}

impl OpenVault {
    /// An open library as a vault: its connection, the vault key and header
    /// from its interim rows, this device, its folder, and the lease it holds
    /// while open.
    pub(crate) const fn from_library(
        conn: Connection,
        vk: VaultKey,
        header: VaultHeader,
        device: LocalDevice,
        folder: PathBuf,
        lease: kafkade_store::Lease,
    ) -> Self {
        Self {
            conn,
            vk,
            header,
            device,
            path: folder,
            home: HeaderHome::Library,
            _lease: Some(lease),
        }
    }

    /// Whether this vault is a library (spec 003) rather than a v3 package.
    #[must_use]
    pub fn is_library(&self) -> bool {
        self.home == HeaderHome::Library
    }

    /// Store `header` where this vault keeps it.
    fn store_header(&self, header: &VaultHeader) -> Result<(), Error> {
        match self.home {
            HeaderHome::Package => write_header(&self.path, header),
            HeaderHome::Library => crate::library::interim::write_header(&self.conn, header),
        }
    }

    /// Borrow the open `SQLite` connection.
    #[must_use]
    pub const fn connection(&self) -> &Connection {
        &self.conn
    }

    /// Mutable borrow of the connection — needed for transactions.
    pub const fn connection_mut(&mut self) -> &mut Connection {
        &mut self.conn
    }

    /// Borrow the unlocked Vault Key.
    #[must_use]
    pub const fn vault_key(&self) -> &VaultKey {
        &self.vk
    }

    /// Borrow the vault header.
    #[must_use]
    pub const fn header(&self) -> &VaultHeader {
        &self.header
    }

    /// Borrow the local device's signing key + id.
    #[must_use]
    pub const fn local_device(&self) -> &LocalDevice {
        &self.device
    }

    /// Path the vault was opened from.
    #[must_use]
    pub fn path(&self) -> &Path {
        &self.path
    }

    /// Drop the in-memory Vault Key and close the connection.
    pub fn lock(self) {
        drop(self);
    }

    /// Generate a new recovery code and store its wrap of VK in the header,
    /// replacing any previous recovery slot (the old code stops working).
    ///
    /// # Errors
    /// [`Error::Crypto`] on RNG/AEAD failure, [`Error::Io`] if the header
    /// cannot be written.
    pub fn set_recovery_code(&mut self) -> Result<RecoveryCode, Error> {
        let code = RecoveryCode::generate().map_err(map_core_err)?;
        let mut header = self.header.clone();
        header.recovery = Some(code.wrap(&self.vk, &header).map_err(map_core_err)?);
        self.store_header(&header)?;
        self.header = header;
        Ok(code)
    }

    /// Replace this vault's recovery slot with `header`'s, after another
    /// device reset the recovery code (ADR-024; `header` comes from the
    /// sealed `header-k`, so it was written by a holder of the Vault Key).
    /// Returns whether the slot changed.
    ///
    /// # Errors
    /// - [`Error::InvalidVaultOrCredentials`] if `header` belongs to a
    ///   different vault (its identity fields differ).
    /// - [`Error::Io`] if the header cannot be written.
    pub fn adopt_recovery_slot(&mut self, header: &VaultHeader) -> Result<bool, Error> {
        if header.identity_aad() != self.header.identity_aad() {
            return Err(Error::InvalidVaultOrCredentials);
        }
        if header.recovery.is_none() || header.recovery == self.header.recovery {
            return Ok(false);
        }
        let mut next = self.header.clone();
        next.recovery.clone_from(&header.recovery);
        self.store_header(&next)?;
        self.header = next;
        Ok(true)
    }

    /// Mint a brand-new local device identity on this already-open vault:
    /// a fresh random `device_id` and Ed25519 signing key, persisted and
    /// registered in the device table, replacing the in-memory device.
    ///
    /// This is the clone / second-device restore primitive (ADR-018 §3B):
    /// after restoring a snapshot that carries the *original* device's
    /// identity and Lamport clock, the clone must adopt a **new** identity
    /// so it does not become a second writer under the original id. The new
    /// `device_id` has no rows in the event log, so it starts a fresh
    /// Lamport sequence (`next_local_lamport` → 1) and cannot corrupt the
    /// original device's ordering.
    ///
    /// Returns the new 16-byte `device_id`.
    ///
    /// # Errors
    /// - [`Error::Crypto`] on RNG failure.
    /// - [`Error::Sqlite`] on persistence failure.
    pub fn remint_identity(&mut self) -> Result<[u8; 16], Error> {
        let mut device_id = [0_u8; 16];
        brega_crypto::random::fill_random(&mut device_id)?;
        let signing_key = SigningKey::try_generate().map_err(map_crypto_err)?;
        let verifying = signing_key.verifying_key();
        save_local_device(&self.conn, &self.vk, &device_id, &signing_key)?;
        register_device(&self.conn, &device_id, &verifying, Some("restored-clone"))?;
        self.device = LocalDevice {
            device_id,
            signing_key,
        };
        tracing::info!(
            vault_id = %self.header.vault_id,
            "minted fresh device identity for clone restore"
        );
        Ok(device_id)
    }
}

/// Open an existing vault with password + account [`SecretKey`] (the
/// password slot). See [`open_with`].
///
/// # Errors
/// As [`open_with`].
pub fn open(path: &Path, password: &[u8], secret_key: &SecretKey) -> Result<OpenVault, Error> {
    open_with(
        path,
        Unlock::Password {
            password,
            secret_key,
        },
    )
}

/// Open an existing vault package with any [`Unlock`] secret. Applies
/// pending schema migrations.
///
/// # Errors
/// - [`Error::NotFound`] if the package does not exist.
/// - [`Error::VaultNeedsReinit`] for a pre-v3 vault.
/// - [`Error::InvalidVaultOrCredentials`] for a wrong secret, a missing
///   slot, or a tampered header.
/// - [`Error::Sqlite`] / [`Error::MigrationChecksumMismatch`] on
///   schema-runtime failures.
pub fn open_with(path: &Path, unlock: Unlock<'_>) -> Result<OpenVault, Error> {
    let _span = tracing::info_span!("vault::open", path = %path.display()).entered();
    let header = read_header(path)?;
    let vk = unlock.vault_key(&header)?;
    let conn = open_database(path, &vk, &header.vault_id, false)?;
    let device = load_local_device(&conn, &vk)?;
    tracing::info!(vault_id = %header.vault_id, "vault opened");
    let vault = OpenVault {
        conn,
        vk,
        header,
        device,
        path: path.to_path_buf(),
        home: HeaderHome::Package,
        _lease: None,
    };
    // Apply events an older build set aside, now that this build may know
    // their kind (#251). Never blocks unlocking.
    if let Err(e) = crate::sync::replay_retained(&vault) {
        tracing::warn!(error = %e, "replaying retained events failed");
    }
    Ok(vault)
}

/// Create a new vault the app way (ADR-022): a fresh random Vault Key, a
/// recovery slot, and no password slot.
///
/// Returns the open vault and the recovery code, which is shown to the user
/// once and never stored. The caller stores [`OpenVault::vault_key`] (e.g.
/// in the Keychain) for everyday unlock.
///
/// # Errors
/// - [`Error::Io`] if `path` already exists.
/// - [`Error::Sqlite`] / [`Error::Crypto`] on the usual failure modes.
pub fn create(path: &Path, label: Option<&str>) -> Result<(OpenVault, RecoveryCode), Error> {
    let vk = generate_vault_key().map_err(map_core_err)?;
    let code = RecoveryCode::generate().map_err(map_core_err)?;
    let mut header = new_header(Uuid::now_v7(), Uuid::now_v7())?;
    header.recovery = Some(code.wrap(&vk, &header).map_err(map_core_err)?);
    let vault = create_package(path, header, vk, label)?;
    Ok((vault, code))
}

/// Join an existing vault as a new device (ADR-024): materialize a local
/// package at `path` (must not exist) from the vault's `header`, fetched
/// sealed from iCloud, and its Vault Key.
///
/// The caller must have authenticated both: `header` opened from a sealed
/// record (with the Vault Key or the recovery code) and `vk` from the
/// synced Keychain copy or the header's recovery slot. The database starts
/// empty with a fresh device identity, and pushes nothing until it has
/// pulled the whole feed once.
///
/// # Errors
/// - [`Error::Io`] if `path` already exists.
/// - [`Error::Sqlite`] / [`Error::Crypto`] on the usual failure modes.
pub fn join(
    path: &Path,
    header: &VaultHeader,
    vk: VaultKey,
    label: Option<&str>,
) -> Result<OpenVault, Error> {
    let vault = create_package(path, header.clone(), vk, label)?;
    if let Err(e) = crate::sync::set_pending_reconcile(&vault) {
        drop(vault);
        let _ = std::fs::remove_dir_all(path);
        return Err(e);
    }
    Ok(vault)
}

/// Initialize a fresh vault at `path` (must not exist) with `password`
/// (the dormant CLI's password slot; no recovery slot).
///
/// Generates a fresh account [`SecretKey`] and `account_id`, the vault id,
/// KDF salts, and Vault Key. The Secret Key is **returned to the caller**
/// (to surface in the Emergency Kit) and is **never persisted**.
///
/// # Errors
/// - [`Error::Io`] if `path` already exists.
/// - [`Error::Sqlite`] / [`Error::Crypto`] on the usual failure modes.
pub fn init(path: &Path, password: &[u8]) -> Result<(OpenVault, SecretKey), Error> {
    let secret_key = SecretKey::generate().map_err(map_crypto_err)?;
    let vk = generate_vault_key().map_err(map_core_err)?;
    let vault = init_with_key(
        path,
        password,
        &secret_key,
        Uuid::now_v7(),
        Uuid::now_v7(),
        vk,
        Some("local"),
    )?;
    Ok((vault, secret_key))
}

/// Initialize a fresh vault at `path` (must not exist) that adopts an
/// **existing** vault id and Vault Key, wrapped in a password slot.
///
/// This is the storage primitive behind device onboarding: a new device
/// recovers the Vault Key over the pairing channel, then materializes a
/// local vault that decrypts the same event payloads and syncs against the
/// same server bucket (keyed by `vault_id`). The new device gets its own
/// `device_id` and signing key. The Secret Key is **never persisted**.
///
/// # Errors
/// - [`Error::Io`] if `path` already exists.
/// - [`Error::Sqlite`] / [`Error::Crypto`] on the usual failure modes.
pub fn init_with_key(
    path: &Path,
    password: &[u8],
    secret_key: &SecretKey,
    account_id: Uuid,
    vault_id: Uuid,
    vk: VaultKey,
    label: Option<&str>,
) -> Result<OpenVault, Error> {
    let skel = new_header(vault_id, account_id)?;
    let urk =
        KeyHierarchy::derive_unlock_root_key(password, secret_key, &skel).map_err(map_core_err)?;
    let mek = KeyHierarchy::derive_mek(&urk, &skel).map_err(map_core_err)?;
    let (nonce, ct) = KeyHierarchy::wrap_vk(&mek, &vk, &skel).map_err(map_core_err)?;
    let header = VaultHeader {
        vk_wrap_nonce: *nonce.as_bytes(),
        vk_wrap_ct: ct,
        ..skel
    };
    create_package(path, header, vk, label)
}

/// Materialize a local vault at `path` (must not exist) from a **remote vault
/// header** plus the account `password` + `secret_key`.
///
/// This is the storage primitive behind new-device login (issue #129): the
/// device fetches the non-secret header from the sync server after SRP
/// authentication. The header is adopted verbatim, so the user's two secrets
/// unwrap the *same* Vault Key the account was created with.
///
/// # Errors
/// - [`Error::Io`] if `path` already exists.
/// - [`Error::InvalidVaultOrCredentials`] for a wrong password, wrong Secret
///   Key, or a header that does not match the two secrets.
/// - [`Error::Sqlite`] / [`Error::Crypto`] on the usual failure modes.
pub fn init_from_header(
    path: &Path,
    password: &[u8],
    secret_key: &SecretKey,
    header: &VaultHeader,
    label: Option<&str>,
) -> Result<OpenVault, Error> {
    let vk = unwrap_with_password(header, password, secret_key)?;
    create_package(path, header.clone(), vk, label)
}

/// Read the vault status from its header, without unlocking.
///
/// # Errors
/// - [`Error::NotFound`] if the package does not exist.
/// - [`Error::VaultNeedsReinit`] for a pre-v3 vault.
/// - [`Error::InvalidVaultOrCredentials`] if the header is malformed.
pub fn status(path: &Path) -> Result<VaultStatus, Error> {
    let header = read_header(path)?;
    Ok(VaultStatus {
        vault_id: header.vault_id,
        format_version: header.format_version,
        min_compatible_version: header.min_compatible_version,
        has_password_slot: header.has_password_slot(),
        has_recovery_slot: header.recovery.is_some(),
        storage_layout: header.storage_layout,
        created_at: header.created_at,
    })
}

/// Read and parse a vault package's header.
///
/// # Errors
/// [`Error::NotFound`] if absent, [`Error::VaultNeedsReinit`] for a pre-v3
/// single-file vault, [`Error::InvalidVaultOrCredentials`] if malformed.
pub fn read_header(path: &Path) -> Result<VaultHeader, Error> {
    if path.is_file() {
        return Err(Error::VaultNeedsReinit);
    }
    let bytes = match std::fs::read(path.join(HEADER_FILE)) {
        Ok(b) => b,
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => return Err(Error::NotFound),
        Err(e) => return Err(Error::Io(e)),
    };
    VaultHeader::from_bytes(&bytes).map_err(|e| match map_core_err(e) {
        Error::Core(_) => Error::InvalidVaultOrCredentials,
        other => other,
    })
}

/// Atomically replace a vault package's header.
pub(crate) fn write_header(path: &Path, header: &VaultHeader) -> Result<(), Error> {
    atomic_write(&path.join(HEADER_FILE), &header.to_bytes())
}

/// Write `bytes` to `path` atomically: a sibling temp file, fsync, rename.
pub(crate) fn atomic_write(path: &Path, bytes: &[u8]) -> Result<(), Error> {
    let name = format!(
        ".{}.{}.tmp",
        path.file_name().and_then(|n| n.to_str()).unwrap_or("brega"),
        Uuid::now_v7().as_simple()
    );
    let tmp = path.with_file_name(name);
    let result = (|| {
        let mut f = std::fs::File::create(&tmp)?;
        f.write_all(bytes)?;
        f.sync_all()?;
        std::fs::rename(&tmp, path)
    })();
    if result.is_err() {
        let _ = std::fs::remove_file(&tmp);
    }
    result?;
    sync_parent(path)
}

/// Flush the directory entry of `path` so a rename or create survives a
/// crash. Not supported on Windows, where it is skipped.
pub(crate) fn sync_parent(path: &Path) -> Result<(), Error> {
    #[cfg(unix)]
    if let Some(dir) = path.parent() {
        let dir = if dir.as_os_str().is_empty() {
            Path::new(".")
        } else {
            dir
        };
        std::fs::File::open(dir)?.sync_all()?;
    }
    #[cfg(not(unix))]
    let _ = path;
    Ok(())
}

/// Open the package's `SQLCipher` database keyed from `vk`, verify the key,
/// and apply pending migrations.
pub(crate) fn open_database(
    path: &Path,
    vk: &VaultKey,
    vault_id: &Uuid,
    create: bool,
) -> Result<Connection, Error> {
    let db = path.join(DATABASE_FILE);
    let mut conn = if create {
        Connection::open(&db)?
    } else {
        if !db.is_file() {
            return Err(Error::NotFound);
        }
        Connection::open_with_flags(&db, OpenFlags::SQLITE_OPEN_READ_WRITE)?
    };
    key_connection(&conn, vk, vault_id)?;
    migrations::migrate(&mut conn)?;
    Ok(conn)
}

/// Apply the vault's `SQLCipher` key to `conn` and verify it can read.
pub(crate) fn key_connection(
    conn: &Connection,
    vk: &VaultKey,
    vault_id: &Uuid,
) -> Result<(), Error> {
    use std::fmt::Write as _;
    let key = KeyHierarchy::derive_database_key(vk, vault_id).map_err(map_core_err)?;
    // Sized up front: a reallocation would free a copy of the key unzeroed.
    let mut pragma = Zeroizing::new(String::with_capacity(96));
    let capacity = pragma.capacity();
    pragma.push_str("PRAGMA key = \"x'");
    for b in key.expose_secret() {
        let _ = write!(pragma, "{b:02x}");
    }
    pragma.push_str("'\";");
    debug_assert_eq!(pragma.capacity(), capacity);
    conn.execute_batch(&pragma)?;
    match conn.query_row("SELECT count(*) FROM sqlite_master", [], |r| {
        r.get::<_, i64>(0)
    }) {
        Ok(_) => Ok(()),
        Err(rusqlite::Error::SqliteFailure(e, _))
            if e.code == rusqlite::ErrorCode::NotADatabase =>
        {
            Err(Error::InvalidVaultOrCredentials)
        }
        Err(e) => Err(e.into()),
    }
}

pub(crate) fn new_header(vault_id: Uuid, account_id: Uuid) -> Result<VaultHeader, Error> {
    let mut kdf_salt = [0_u8; 16];
    let mut hkdf_salt = [0_u8; 32];
    brega_crypto::random::fill_random(&mut kdf_salt)?;
    brega_crypto::random::fill_random(&mut hkdf_salt)?;
    Ok(VaultHeader {
        magic: MAGIC,
        format_version: FORMAT_VERSION,
        min_compatible_version: MIN_COMPAT_VERSION,
        vault_id,
        account_id,
        kdf_version: VAULT_INIT_KDF_VERSION,
        kdf_salt,
        hkdf_salt,
        argon2: VAULT_INIT_ARGON2,
        vk_wrap_nonce: [0; 12],
        vk_wrap_ct: Vec::new(),
        created_at: OffsetDateTime::now_utc(),
        storage_layout: STORAGE_LAYOUT_V1.to_string(),
        recovery: None,
    })
}

/// Create the package directory, header, and keyed database, then mint
/// this device's identity. Removes the directory if any step fails.
fn create_package(
    path: &Path,
    header: VaultHeader,
    vk: VaultKey,
    label: Option<&str>,
) -> Result<OpenVault, Error> {
    let _span = tracing::info_span!("vault::create", path = %path.display()).entered();
    std::fs::create_dir(path).map_err(|e| {
        if e.kind() == std::io::ErrorKind::AlreadyExists {
            Error::Io(std::io::Error::new(
                std::io::ErrorKind::AlreadyExists,
                "vault already exists",
            ))
        } else {
            Error::Io(e)
        }
    })?;
    let result = (|| {
        write_header(path, &header)?;
        let conn = open_database(path, &vk, &header.vault_id, true)?;
        let mut device_id = [0_u8; 16];
        brega_crypto::random::fill_random(&mut device_id)?;
        let signing_key = SigningKey::try_generate().map_err(map_crypto_err)?;
        let verifying = signing_key.verifying_key();
        save_local_device(&conn, &vk, &device_id, &signing_key)?;
        register_device(&conn, &device_id, &verifying, label)?;
        sync_parent(path)?;
        Ok((conn, device_id, signing_key))
    })();
    match result {
        Ok((conn, device_id, signing_key)) => {
            tracing::info!(vault_id = %header.vault_id, "vault created");
            Ok(OpenVault {
                conn,
                vk,
                header,
                device: LocalDevice {
                    device_id,
                    signing_key,
                },
                path: path.to_path_buf(),
                home: HeaderHome::Package,
                _lease: None,
            })
        }
        Err(e) => {
            let _ = std::fs::remove_dir_all(path);
            Err(e)
        }
    }
}

/// Local device key encryption: HKDF a small key from VK and AEAD the
/// signing key bytes. Stored in `vault_meta` under reserved keys.
fn local_device_key(vk: &VaultKey) -> Result<brega_crypto::aead::Key, Error> {
    let derived = brega_crypto::kdf::hkdf_sha256_32(
        vk.as_secret().expose_secret(),
        &[],
        b"brega/v1/local-device-key",
    )?;
    Ok(brega_crypto::aead::Key::from_secret(derived))
}

pub(crate) fn save_local_device(
    conn: &Connection,
    vk: &VaultKey,
    device_id: &[u8; 16],
    signing_key: &SigningKey,
) -> Result<(), Error> {
    let seed = signing_key.to_secret_bytes();
    let key = local_device_key(vk)?;
    let nonce = brega_crypto::aead::Nonce::try_random()?;
    let ct =
        brega_crypto::aead::seal(&key, &nonce, b"brega-local-device-v1", seed.expose_secret())?;
    let mut stmt =
        conn.prepare("INSERT OR REPLACE INTO vault_meta (key, value) VALUES (?1, ?2)")?;
    stmt.execute(params!["local_device_id", device_id.to_vec()])?;
    stmt.execute(params!["local_device_nonce", nonce.as_bytes().to_vec()])?;
    stmt.execute(params!["local_device_ct", ct])?;
    Ok(())
}

pub(crate) fn load_local_device(conn: &Connection, vk: &VaultKey) -> Result<LocalDevice, Error> {
    let device_id: Vec<u8> = conn.query_row(
        "SELECT value FROM vault_meta WHERE key = 'local_device_id'",
        [],
        |r| r.get(0),
    )?;
    let nonce_bytes: Vec<u8> = conn.query_row(
        "SELECT value FROM vault_meta WHERE key = 'local_device_nonce'",
        [],
        |r| r.get(0),
    )?;
    let ct: Vec<u8> = conn.query_row(
        "SELECT value FROM vault_meta WHERE key = 'local_device_ct'",
        [],
        |r| r.get(0),
    )?;
    let device_id_arr: [u8; 16] = device_id
        .as_slice()
        .try_into()
        .map_err(|_| Error::InvalidVaultOrCredentials)?;
    let nonce_arr: [u8; 12] = nonce_bytes
        .as_slice()
        .try_into()
        .map_err(|_| Error::InvalidVaultOrCredentials)?;
    let key = local_device_key(vk)?;
    let nonce = brega_crypto::aead::Nonce::from_bytes(nonce_arr);
    let seed: Zeroizing<Vec<u8>> =
        brega_crypto::aead::open(&key, &nonce, b"brega-local-device-v1", &ct)
            .map_err(|_| Error::InvalidVaultOrCredentials)?;
    let seed_arr: [u8; 32] = seed
        .as_slice()
        .try_into()
        .map_err(|_| Error::InvalidVaultOrCredentials)?;
    let signing_key = SigningKey::from_bytes(&seed_arr);
    Ok(LocalDevice {
        device_id: device_id_arr,
        signing_key,
    })
}

pub(crate) fn register_device(
    conn: &Connection,
    device_id: &[u8; 16],
    verifying: &VerifyingKey,
    label: Option<&str>,
) -> Result<(), Error> {
    let ts = OffsetDateTime::now_utc()
        .format(&Rfc3339)
        .unwrap_or_default();
    conn.execute(
        "INSERT OR REPLACE INTO devices (device_id, verifying_key, label, registered_at)
         VALUES (?1, ?2, ?3, ?4)",
        params![device_id.to_vec(), verifying.to_bytes().to_vec(), label, ts],
    )?;
    Ok(())
}

pub(crate) const fn map_core_err(e: CoreError) -> Error {
    match e {
        CoreError::InvalidVaultOrCredentials => Error::InvalidVaultOrCredentials,
        CoreError::UnsupportedVaultVersion { .. } => Error::UnsupportedVaultVersion,
        CoreError::VaultNeedsReinit { .. } => Error::VaultNeedsReinit,
        other => Error::Core(other),
    }
}

pub(crate) const fn map_crypto_err(e: brega_crypto::Error) -> Error {
    Error::Crypto(e)
}
