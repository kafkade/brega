//! Encrypted vault backup & restore (ADR-018).
//!
//! ## Why an outer envelope
//!
//! The vault database is `SQLCipher`-encrypted (format v3, ADR-022), and the
//! `VACUUM INTO` snapshot stays encrypted under the same key. The outer
//! **AES-256-GCM envelope** under a domain-separated backup key adds an
//! **authenticated manifest** (bound as the AEAD AAD) that detects
//! truncation and rollback, and carries the header needed to unlock the
//! snapshot without a surviving vault.
//!
//! ## Key derivation
//!
//! ```text
//! salt   ← 32 random bytes (fresh per backup)
//! BK     ← HKDF-SHA256(ikm = VK, salt = salt, info = "brega/v1/backup")
//! nonce  ← 12 random bytes (fresh per backup)
//! body   ← AES-256-GCM(key = BK, nonce = nonce, aad = manifest, plaintext = snapshot)
//! ```
//!
//! The per-backup `salt` makes `BK` unique to each backup even for the
//! same VK, and `"brega/v1/backup"` domain-separates it from every other
//! derivation. Restore needs **only** one unlock secret (recovery code,
//! password + Secret Key, or the Vault Key): the manifest embeds the
//! non-secret vault header with its key slots, so VK can be recovered
//! without a surviving vault.
//!
//! ## On-disk layout (self-describing)
//!
//! ```text
//! [ MAGIC 8 ][ format_version u16 LE ]
//! [ manifest_len u32 LE ][ manifest bytes (JSON) ]
//! [ AES-256-GCM ciphertext + tag  (to EOF) ]
//! ```
//!
//! The manifest bytes read from the file are used **verbatim** as the AEAD
//! AAD, so any edit to the manifest (or the framed magic/version that the
//! manifest mirrors) invalidates the tag. The `event_high_water_mark` +
//! `snapshot_hash`, authenticated as a unit, defeat truncation and
//! rollback — attacks that per-item event AEAD alone cannot detect.

use std::collections::BTreeMap;
use std::path::{Path, PathBuf};

use brega_core::vault::VaultKey;
use brega_core::vault::header::VaultHeader;
use brega_crypto::SecretKey;
use brega_crypto::aead::{self, Key as AeadKey, Nonce as AeadNonce};
use brega_crypto::kdf::hkdf_sha256_32;
use rusqlite::{Connection, OpenFlags, OptionalExtension, params};
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use time::OffsetDateTime;
use time::format_description::well_known::Rfc3339;
use uuid::Uuid;

use crate::Error;
use crate::vault::{self, DATABASE_FILE, OpenVault, Unlock};

/// Eight-byte magic identifying a brega backup archive.
const MAGIC: [u8; 8] = *b"BREGABKP";

/// On-disk backup envelope format version.
const BACKUP_FORMAT_VERSION: u16 = 1;

/// Manifest `format_tag`; mirrored into the header framing.
const FORMAT_TAG: &str = "brega-backup";

/// HKDF `info` label domain-separating the backup key from every other
/// derivation (sync snapshot, item keys, local-device key, …).
const BK_INFO: &[u8] = b"brega/v1/backup";

/// Which restore semantics to apply (ADR-018 §3). The mode is an
/// **explicit** caller choice — never inferred.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum RestoreMode {
    /// The original device is gone: restore in place and keep its
    /// `device_id`, signing key, Lamport clock, sync cursor, and server
    /// binding (they all ride along inside the snapshot). Resume sync as
    /// the same single writer for that identity.
    DisasterRecovery,
    /// The original device may still exist: mint a fresh `device_id` +
    /// signing key, reset the sync cursor, and clear the server binding so
    /// the clone re-registers as a new device and reconciles from an empty
    /// cursor before pushing.
    Clone,
}

/// Per-device highest lamport plus the global event count, at snapshot
/// time. Authenticated in the manifest to defeat truncation/rollback.
#[derive(Clone, Debug, Default, Serialize, Deserialize, PartialEq, Eq)]
struct HighWater {
    /// Total number of rows in the event log.
    event_count: u64,
    /// `(device_id[16], max_lamport)` pairs, sorted by device id.
    per_device: Vec<(Vec<u8>, u64)>,
}

impl HighWater {
    /// Read the current high-water mark from an event log connection.
    fn read(conn: &Connection) -> Result<Self, Error> {
        let event_count: u64 = conn
            .query_row("SELECT COUNT(*) FROM events", [], |r| r.get::<_, i64>(0))
            .optional()?
            .unwrap_or(0)
            .max(0)
            .unsigned_abs();
        let mut stmt =
            conn.prepare("SELECT device_id, MAX(lamport) FROM events GROUP BY device_id")?;
        let mut per_device: Vec<(Vec<u8>, u64)> = stmt
            .query_map([], |r| {
                let dev: Vec<u8> = r.get(0)?;
                let max: i64 = r.get(1)?;
                Ok((dev, max.max(0).unsigned_abs()))
            })?
            .collect::<Result<_, _>>()?;
        per_device.sort_by(|a, b| a.0.cmp(&b.0));
        Ok(Self {
            event_count,
            per_device,
        })
    }

    /// Whether restoring a backup at `self` over a target currently at
    /// `target` would drop committed history — i.e. the target is strictly
    /// ahead (more total events, or a higher lamport for some device).
    fn is_behind(&self, target: &Self) -> bool {
        if target.event_count > self.event_count {
            return true;
        }
        let mine: BTreeMap<&Vec<u8>, u64> = self.per_device.iter().map(|(d, l)| (d, *l)).collect();
        target
            .per_device
            .iter()
            .any(|(dev, tl)| *tl > mine.get(dev).copied().unwrap_or(0))
    }
}

/// Authenticated, cleartext manifest bound into the AEAD as AAD. All
/// byte fields are length-checked on parse.
#[derive(Clone, Debug, Serialize, Deserialize)]
struct BackupManifest {
    /// Archive family tag (`"brega-backup"`).
    format_tag: String,
    /// Manifest/envelope format version.
    format_version: u16,
    /// Client-minted crypto account id **A** (16 bytes).
    account_id: Vec<u8>,
    /// Vault id **V** (16 bytes).
    vault_id: Vec<u8>,
    /// Two-secret KDF generation recorded at snapshot time.
    kdf_version: u16,
    /// Portable, MEK-wrapped vault header (`VaultHeader::to_bytes`), used
    /// to unwrap VK at restore from password + Secret Key alone.
    vault_header: Vec<u8>,
    /// Event high-water mark for truncation/rollback detection.
    high_water: HighWater,
    /// SHA-256 of the plaintext snapshot (32 bytes).
    snapshot_hash: Vec<u8>,
    /// BK salt (32 bytes).
    salt: Vec<u8>,
    /// Body AEAD nonce (12 bytes).
    nonce: Vec<u8>,
    /// When the backup was created (RFC 3339).
    created_at: String,
}

/// Provenance summary returned by [`create`].
#[derive(Clone, Debug)]
pub struct BackupInfo {
    /// Vault id the backup was taken from.
    pub vault_id: Uuid,
    /// Number of events captured.
    pub event_count: u64,
    /// Size of the written archive, in bytes.
    pub archive_bytes: u64,
}

/// Outcome of a [`restore`].
#[derive(Clone, Debug)]
pub struct RestoreOutcome {
    /// Mode the restore ran in.
    pub mode: RestoreMode,
    /// Vault id that was restored.
    pub vault_id: Uuid,
    /// Fresh `device_id` minted for a clone restore (`None` for disaster
    /// recovery, which keeps the original identity).
    pub new_device_id: Option<[u8; 16]>,
}

// ── Create ───────────────────────────────────────────────────────────

/// Write an outer-encrypted full-snapshot backup of `vault` to `out_path`.
///
/// Produces a transactionally-consistent `SQLite` snapshot with
/// `VACUUM INTO`, hashes it, seals it with AES-256-GCM under
/// `BK = HKDF(VK, salt, "brega/v1/backup")`, and binds an authenticated
/// manifest as the AEAD AAD. The plaintext snapshot is written to a
/// temporary file and removed promptly.
///
/// # Errors
/// - [`Error::Io`] on filesystem failures or if `out_path` cannot be written.
/// - [`Error::Sqlite`] if the snapshot cannot be produced.
/// - [`Error::Crypto`] on RNG / AEAD failure.
pub fn create(vault: &OpenVault, out_path: &Path) -> Result<BackupInfo, Error> {
    let _span = tracing::info_span!("backup::create", out = %out_path.display()).entered();

    // 1. Consistent snapshot via VACUUM INTO (removed on drop). A library's
    // is exported under the v3 database key instead, so the archive is the
    // same as a v3 vault's and today's restore reads it (spec 003, R10).
    let snap = TempFile::adjacent_to(out_path, "snapshot");
    if vault.is_library() {
        export_v3_keyed(vault, &snap.path)?;
    } else {
        vacuum_into(vault.connection(), &snap.path)?;
    }
    let snapshot = std::fs::read(&snap.path)?;

    // 2. Integrity hash + 3. high-water mark.
    let snapshot_hash = sha256(&snapshot);
    let high_water = HighWater::read(vault.connection())?;
    let event_count = high_water.event_count;

    // 4. Fresh salt + nonce.
    let mut salt = [0_u8; 32];
    let mut nonce_bytes = [0_u8; 12];
    brega_crypto::random::fill_random(&mut salt)?;
    brega_crypto::random::fill_random(&mut nonce_bytes)?;

    // 5. Derive BK from VK.
    let bk = derive_backup_key(vault.vault_key().as_secret().expose_secret(), &salt)?;
    let nonce = AeadNonce::from_bytes(nonce_bytes);

    // 6. Manifest.
    let header = vault.header();
    let manifest = BackupManifest {
        format_tag: FORMAT_TAG.to_string(),
        format_version: BACKUP_FORMAT_VERSION,
        account_id: header.account_id.as_bytes().to_vec(),
        vault_id: header.vault_id.as_bytes().to_vec(),
        kdf_version: header.kdf_version,
        vault_header: header.to_bytes(),
        high_water,
        snapshot_hash: snapshot_hash.to_vec(),
        salt: salt.to_vec(),
        nonce: nonce_bytes.to_vec(),
        created_at: OffsetDateTime::now_utc()
            .format(&Rfc3339)
            .unwrap_or_default(),
    };
    let manifest_bytes = serde_json::to_vec(&manifest).map_err(map_serde_err)?;

    // 7. Seal the snapshot with the manifest as AAD.
    let body = aead::seal(&bk, &nonce, &manifest_bytes, &snapshot)?;

    // 8. Frame + atomic write.
    let framed = frame(&manifest_bytes, &body);
    vault::atomic_write(out_path, &framed)?;

    tracing::info!(
        vault_id = %header.vault_id,
        events = event_count,
        bytes = framed.len(),
        "backup archive written"
    );
    Ok(BackupInfo {
        vault_id: header.vault_id,
        event_count,
        archive_bytes: framed.len() as u64,
    })
}

// ── Inspect ──────────────────────────────────────────────────────────

/// What a backup says about itself, read without unlocking it.
///
/// **Unauthenticated**: use it to choose which key to try or to show the
/// user what they picked; [`restore_with`] authenticates everything.
#[derive(Clone, Debug)]
pub struct BackupSummary {
    /// Vault the backup claims to be of.
    pub vault_id: Uuid,
    /// When it claims to have been made (RFC 3339).
    pub created_at: String,
    /// Number of events it claims to hold.
    pub event_count: u64,
}

/// Read a backup's summary without unlocking it (see [`BackupSummary`]).
///
/// # Errors
/// [`Error::Io`] if the file can't be read and
/// [`Error::InvalidVaultOrCredentials`] if it isn't a brega backup.
pub fn inspect(backup_path: &Path) -> Result<BackupSummary, Error> {
    let raw = std::fs::read(backup_path)?;
    let (manifest_bytes, _) = unframe(&raw)?;
    let manifest: BackupManifest =
        serde_json::from_slice(manifest_bytes).map_err(|_| Error::InvalidVaultOrCredentials)?;
    if manifest.format_tag != FORMAT_TAG || manifest.format_version != BACKUP_FORMAT_VERSION {
        return Err(Error::InvalidVaultOrCredentials);
    }
    Ok(BackupSummary {
        vault_id: Uuid::from_bytes(as_array::<16>(&manifest.vault_id)?),
        created_at: manifest.created_at,
        event_count: manifest.high_water.event_count,
    })
}

// ── Restore ──────────────────────────────────────────────────────────

/// Restore a backup archive to `target_path` with password + Secret Key.
///
/// `expected_account_id` is the account id embedded in the caller's Secret
/// Key; a mismatch with the archive's account id is a cross-account
/// restore and is refused. Otherwise as [`restore_with`].
///
/// # Errors
/// As [`restore_with`].
pub fn restore(
    backup_path: &Path,
    target_path: &Path,
    password: &[u8],
    secret_key: &SecretKey,
    expected_account_id: [u8; 16],
    mode: RestoreMode,
    force: bool,
) -> Result<RestoreOutcome, Error> {
    restore_inner(
        backup_path,
        target_path,
        Unlock::Password {
            password,
            secret_key,
        },
        Some(expected_account_id),
        mode,
        force,
    )
}

/// Restore a backup archive to the vault package `target_path` with any
/// [`Unlock`] secret (e.g. the recovery code on a new device).
///
/// Recovers VK from the manifest-embedded header, re-derives BK,
/// authenticates the manifest (AAD) and body, verifies the snapshot hash,
/// and swaps the database in place. Then applies the `mode`-specific
/// identity/cursor handling (ADR-018 §3). When `target_path` already
/// exists it is checked for a cross-vault (`vault_id`) or cross-account
/// (`account_id`) mismatch and for a high-water **rollback** (refused
/// unless `force`), and its header (with any newer key slots) is kept.
///
/// # Errors
/// - [`Error::InvalidVaultOrCredentials`] for a bad magic/version, a wrong
///   password/Secret Key, a cross-account/cross-vault archive, a failed
///   manifest/body authentication, a snapshot-hash mismatch, or a
///   (non-forced) rollback.
/// - [`Error::Io`] / [`Error::Sqlite`] on filesystem/schema failures.
pub fn restore_with(
    backup_path: &Path,
    target_path: &Path,
    unlock: Unlock<'_>,
    mode: RestoreMode,
    force: bool,
) -> Result<RestoreOutcome, Error> {
    restore_inner(backup_path, target_path, unlock, None, mode, force)
}

/// An authenticated archive: its manifest, the vault header and key it
/// unlocked, and the snapshot it holds.
struct Archive {
    manifest: BackupManifest,
    header: VaultHeader,
    vk: VaultKey,
    snapshot: zeroize::Zeroizing<Vec<u8>>,
}

fn restore_inner(
    backup_path: &Path,
    target_path: &Path,
    unlock: Unlock<'_>,
    expected_account_id: Option<[u8; 16]>,
    mode: RestoreMode,
    force: bool,
) -> Result<RestoreOutcome, Error> {
    let _span = tracing::info_span!("backup::restore", src = %backup_path.display()).entered();
    let Archive {
        manifest,
        header,
        vk,
        snapshot,
    } = open_archive(backup_path, unlock, expected_account_id)?;
    let manifest_account = as_array::<16>(&manifest.account_id)?;
    let manifest_vault = as_array::<16>(&manifest.vault_id)?;

    // Guard an in-place restore over an existing vault.
    let existing = read_target_identity(target_path, &vk)?;
    if let Some(existing) = &existing {
        if *existing.vault_id.as_bytes() != manifest_vault
            || *existing.account_id.as_bytes() != manifest_account
        {
            // Cross-vault or cross-account misdirected restore.
            return Err(Error::InvalidVaultOrCredentials);
        }
        if !force && manifest.high_water.is_behind(&existing.high_water) {
            return Err(Error::InvalidState(
                "backup is older than the current vault (rollback); pass --force to override",
            ));
        }
    }

    // Write the package: keep an existing header (it may hold newer key
    // slots for the same vault), else adopt the archived one. Stage the new
    // database fully on disk, then swap it in (atomic rename) while the
    // target's exclusive lock is held. Journals of the old database were
    // rolled back when it was opened for the check, so none are left over.
    if existing.is_none() {
        std::fs::create_dir_all(target_path)?;
        vault::write_header(target_path, &header)?;
        vault::sync_parent(target_path)?;
    }
    let db = target_path.join(DATABASE_FILE);
    let mut staged = TempFile::adjacent_to(&db, "restore");
    {
        let mut f = std::fs::File::create(&staged.path)?;
        std::io::Write::write_all(&mut f, &snapshot)?;
        f.sync_all()?;
    }
    // Windows can't replace a file that is still open; release the lock
    // just before the swap there.
    #[cfg(windows)]
    let existing = existing.map(|mut e| {
        drop(e.lock.take());
        e
    });
    std::fs::rename(&staged.path, &db)?;
    staged.keep = true;
    vault::sync_parent(&db)?;
    drop(existing);

    let vault_id = Uuid::from_bytes(manifest_vault);
    let reopen = || vault::open_with(target_path, Unlock::Key(clone_key(&vk)));
    match mode {
        RestoreMode::DisasterRecovery => {
            // Identity, clock, cursor, and binding all ride along in the
            // snapshot. Open once to confirm it decrypts, then done.
            let v = reopen()?;
            v.lock();
            tracing::info!(%vault_id, "disaster-recovery restore complete");
            Ok(RestoreOutcome {
                mode,
                vault_id,
                new_device_id: None,
            })
        }
        RestoreMode::Clone => {
            let mut v = reopen()?;
            let new_device_id = v.remint_identity()?;
            crate::sync::set_pull_cursor(&v, 0)?;
            crate::sync::clear_binding(&v)?;
            // Enforce reconcile-before-push (ADR-018 §3B step 3): the next
            // sync MUST pull + ingest remote history before pushing any local
            // diffs synthesized from the restored snapshot. The transport
            // relays every inherited event (ADR-023 §5).
            crate::sync::transport::feed_reset(&v)?;
            v.lock();
            tracing::info!(%vault_id, "clone restore complete (fresh identity, local-only)");
            Ok(RestoreOutcome {
                mode,
                vault_id,
                new_device_id: Some(new_device_id),
            })
        }
    }
}

/// Read, authenticate and decrypt the archive at `backup_path` with
/// `unlock`, refusing a cross-account archive when `expected_account_id`
/// is given.
fn open_archive(
    backup_path: &Path,
    unlock: Unlock<'_>,
    expected_account_id: Option<[u8; 16]>,
) -> Result<Archive, Error> {
    let raw = std::fs::read(backup_path)?;
    let (manifest_bytes, body) = unframe(&raw)?;
    let manifest: BackupManifest =
        serde_json::from_slice(manifest_bytes).map_err(|_| Error::InvalidVaultOrCredentials)?;

    // Structural checks on the (still-unauthenticated) manifest.
    if manifest.format_tag != FORMAT_TAG || manifest.format_version != BACKUP_FORMAT_VERSION {
        return Err(Error::InvalidVaultOrCredentials);
    }
    let manifest_account = as_array::<16>(&manifest.account_id)?;
    let manifest_vault = as_array::<16>(&manifest.vault_id)?;
    let salt = as_array::<32>(&manifest.salt)?;
    let nonce = AeadNonce::from_bytes(as_array::<12>(&manifest.nonce)?);
    let claimed_hash = as_array::<32>(&manifest.snapshot_hash)?;

    // Cross-account: the Secret Key's account must match the archive's.
    if expected_account_id.is_some_and(|a| a != manifest_account) {
        return Err(Error::InvalidVaultOrCredentials);
    }

    // Recover VK from the embedded header. A wrong secret fails here,
    // identically for every kind.
    let header = VaultHeader::from_bytes(&manifest.vault_header)
        .map_err(|_| Error::InvalidVaultOrCredentials)?;
    // Defense-in-depth: the embedded header must agree with the manifest's
    // top-level authenticated A/V (which remain the authoritative binding the
    // cross-vault/cross-account guards read).
    if *header.account_id.as_bytes() != manifest_account
        || *header.vault_id.as_bytes() != manifest_vault
    {
        return Err(Error::InvalidVaultOrCredentials);
    }
    let vk = unlock.vault_key(&header)?;

    // Re-derive BK and open the body (manifest is the AAD → any tamper or
    // truncation fails here).
    let bk = derive_backup_key(vk.as_secret().expose_secret(), &salt)?;
    let snapshot = aead::open(&bk, &nonce, manifest_bytes, body)
        .map_err(|_| Error::InvalidVaultOrCredentials)?;

    // Integrity: the plaintext must hash to the authenticated value.
    if sha256(&snapshot) != claimed_hash {
        return Err(Error::EventLogIntegrity);
    }
    Ok(Archive {
        manifest,
        header,
        vk,
        snapshot,
    })
}

/// Restore the backup at `backup_path` into a new library in `folder` with
/// `key`, which the caller has already saved (spec 003, research R10).
///
/// The archive is read and authenticated as [`restore_with`] does. Its
/// snapshot is migrated, then copied into a new library holding the backup's
/// vault key and header, in one transaction. The restore is a clone
/// (ADR-018 §3B): the library gets a fresh device identity and reconciles
/// with the feed before it pushes. Nothing is created unless the archive
/// opens; `folder` must hold none of a library's files.
///
/// # Errors
/// - As [`restore_with`] for the archive and the secret.
/// - [`Error::Refused`] if a library is already in `folder`, or the backup
///   comes from a newer brega.
pub fn restore_into_library(
    backup_path: &Path,
    folder: &Path,
    key: &kafkade_crypt::DatabaseKey,
    unlock: Unlock<'_>,
) -> Result<OpenVault, Error> {
    let _span = tracing::info_span!("backup::restore_into_library").entered();
    let Archive {
        header,
        vk,
        snapshot,
        ..
    } = open_archive(backup_path, unlock, None)?;

    if let Some(parent) = folder.parent() {
        std::fs::create_dir_all(parent)?;
    }
    let staged = TempFile::adjacent_to(folder, "restore");
    {
        let mut f = std::fs::File::create(&staged.path)?;
        std::io::Write::write_all(&mut f, &snapshot)?;
        f.sync_all()?;
    }
    drop(snapshot);
    prepare_snapshot(&staged.path, &vk, &header.vault_id)?;

    let v = crate::library::create_for_restore(folder, key, &header, clone_key(&vk))?;
    copy_snapshot(v.connection(), &staged.path, &vk, &header)?;
    drop(v);
    drop(staged);

    let mut v = crate::library::open(folder, key)?;
    v.remint_identity()?;
    crate::sync::set_pull_cursor(&v, 0)?;
    crate::sync::clear_binding(&v)?;
    crate::sync::transport::feed_reset(&v)?;
    tracing::info!(vault_id = %header.vault_id, "backup restored into a new library");
    Ok(v)
}

/// Open a staged v3 snapshot with the vault's database key and migrate it,
/// refusing one from a newer brega.
fn prepare_snapshot(path: &Path, vk: &VaultKey, vault_id: &Uuid) -> Result<(), Error> {
    let mut conn = Connection::open_with_flags(path, OpenFlags::SQLITE_OPEN_READ_WRITE)?;
    conn.execute_batch("PRAGMA temp_store = MEMORY;")?;
    vault::key_connection(&conn, vk, vault_id)?;
    let version: u32 = conn.query_row("PRAGMA user_version", [], |r| r.get(0))?;
    let known = crate::migrations::ALL.last().map_or(0, |m| m.version);
    if version > known {
        return Err(Error::Refused(crate::library::Refusal::NewerVersion));
    }
    crate::migrations::migrate(&mut conn)?;
    Ok(())
}

/// Replace every table of the library on `conn` with the staged snapshot's
/// rows, and write the backup's vault key and header as its interim rows,
/// in one transaction.
fn copy_snapshot(
    conn: &Connection,
    path: &Path,
    vk: &VaultKey,
    header: &VaultHeader,
) -> Result<(), Error> {
    attach_v3_keyed(conn, path, vk, &header.vault_id)?;
    // Tables go in name order, not reference order, and a parent is deleted
    // and put back: foreign keys are off during the copy (the pragma can't
    // change inside a transaction) and the finished copy is checked before
    // it commits.
    conn.execute_batch("PRAGMA foreign_keys = OFF;")?;
    let result = (|| {
        let tables: Vec<String> = conn
            .prepare(
                "SELECT name FROM snapshot.sqlite_master
                 WHERE type = 'table' AND name NOT LIKE 'sqlite_%' ORDER BY name",
            )?
            .query_map([], |r| r.get(0))?
            .collect::<Result<_, _>>()?;
        let tx = conn.unchecked_transaction()?;
        for table in &tables {
            if table.contains('"') {
                return Err(Error::InvalidVaultOrCredentials);
            }
            tx.execute(&format!("DELETE FROM main.\"{table}\""), [])?;
            tx.execute(
                &format!("INSERT INTO main.\"{table}\" SELECT * FROM snapshot.\"{table}\""),
                [],
            )?;
        }
        crate::library::interim::write(&tx, vk, header)?;
        let dangling: i64 =
            tx.query_row("SELECT count(*) FROM pragma_foreign_key_check", [], |r| {
                r.get(0)
            })?;
        if dangling > 0 {
            return Err(Error::EventLogIntegrity);
        }
        tx.commit()?;
        Ok(())
    })();
    conn.execute_batch("PRAGMA foreign_keys = ON;")?;
    conn.execute("DETACH DATABASE snapshot", [])?;
    result
}

/// Attach the file at `path` as `snapshot`, keyed as a v3 vault's database
/// (`HKDF(VK, vault_id, "brega/v3/sqlcipher")`).
fn attach_v3_keyed(
    conn: &Connection,
    path: &Path,
    vk: &VaultKey,
    vault_id: &Uuid,
) -> Result<(), Error> {
    use std::fmt::Write as _;
    let key = brega_core::vault::KeyHierarchy::derive_database_key(vk, vault_id)
        .map_err(vault::map_core_err)?;
    // Sized up front: a reallocation would free a copy of the key unzeroed.
    let mut literal = zeroize::Zeroizing::new(String::with_capacity(72));
    literal.push_str("x'");
    for b in key.expose_secret() {
        let _ = write!(literal, "{b:02x}");
    }
    literal.push('\'');
    let path = path
        .to_str()
        .ok_or_else(|| Error::Io(std::io::Error::other("snapshot path is not valid UTF-8")))?;
    conn.execute(
        "ATTACH DATABASE ?1 AS snapshot KEY ?2",
        params![path, literal.as_str()],
    )?;
    Ok(())
}

/// Export a library's database to `dest` (which must not exist) keyed as a
/// v3 vault's, with its schema version, so the archive matches a v3
/// vault's byte format and today's restore opens it.
fn export_v3_keyed(vault: &OpenVault, dest: &Path) -> Result<(), Error> {
    let conn = vault.connection();
    // A library's connection can't create files, so ATTACH needs one there.
    std::fs::File::create_new(dest)?;
    attach_v3_keyed(conn, dest, vault.vault_key(), &vault.header().vault_id)?;
    let result = (|| {
        conn.query_row("SELECT sqlcipher_export('snapshot')", [], |_| Ok(()))?;
        let version: u32 = conn.query_row("PRAGMA main.user_version", [], |r| r.get(0))?;
        conn.execute_batch(&format!("PRAGMA snapshot.user_version = {version};"))?;
        Ok(())
    })();
    conn.execute("DETACH DATABASE snapshot", [])?;
    result
}

// ── Framing ──────────────────────────────────────────────────────────

fn frame(manifest_bytes: &[u8], body: &[u8]) -> Vec<u8> {
    let manifest_len = u32::try_from(manifest_bytes.len()).unwrap_or(u32::MAX);
    let mut out = Vec::with_capacity(8 + 2 + 4 + manifest_bytes.len() + body.len());
    out.extend_from_slice(&MAGIC);
    out.extend_from_slice(&BACKUP_FORMAT_VERSION.to_le_bytes());
    out.extend_from_slice(&manifest_len.to_le_bytes());
    out.extend_from_slice(manifest_bytes);
    out.extend_from_slice(body);
    out
}

/// Split a framed archive into `(manifest_bytes, body)`, validating the
/// magic, format version, and length prefix.
fn unframe(raw: &[u8]) -> Result<(&[u8], &[u8]), Error> {
    let mut pos = 0_usize;
    let take = |pos: &mut usize, n: usize| -> Result<&[u8], Error> {
        let end = pos.checked_add(n).ok_or(Error::InvalidVaultOrCredentials)?;
        let slice = raw.get(*pos..end).ok_or(Error::InvalidVaultOrCredentials)?;
        *pos = end;
        Ok(slice)
    };
    if take(&mut pos, 8)? != MAGIC {
        return Err(Error::InvalidVaultOrCredentials);
    }
    let version = u16::from_le_bytes(
        take(&mut pos, 2)?
            .try_into()
            .map_err(|_| Error::InvalidVaultOrCredentials)?,
    );
    if version != BACKUP_FORMAT_VERSION {
        return Err(Error::InvalidVaultOrCredentials);
    }
    let manifest_len = u32::from_le_bytes(
        take(&mut pos, 4)?
            .try_into()
            .map_err(|_| Error::InvalidVaultOrCredentials)?,
    ) as usize;
    let manifest = take(&mut pos, manifest_len)?;
    let body = raw.get(pos..).ok_or(Error::InvalidVaultOrCredentials)?;
    Ok((manifest, body))
}

// ── Helpers ──────────────────────────────────────────────────────────

fn derive_backup_key(vk_bytes: &[u8], salt: &[u8; 32]) -> Result<AeadKey, Error> {
    let bk = hkdf_sha256_32(vk_bytes, salt, BK_INFO)?;
    Ok(AeadKey::from_secret(bk))
}

fn sha256(bytes: &[u8]) -> [u8; 32] {
    let mut hasher = Sha256::new();
    hasher.update(bytes);
    hasher.finalize().into()
}

fn as_array<const N: usize>(bytes: &[u8]) -> Result<[u8; N], Error> {
    <[u8; N]>::try_from(bytes).map_err(|_| Error::InvalidVaultOrCredentials)
}

/// Run `VACUUM INTO` to produce a consistent snapshot at `dest` (which
/// must not exist).
fn vacuum_into(conn: &Connection, dest: &Path) -> Result<(), Error> {
    let dest_str = dest
        .to_str()
        .ok_or_else(|| Error::Io(std::io::Error::other("snapshot path is not valid UTF-8")))?;
    conn.execute("VACUUM INTO ?1", params![dest_str])?;
    Ok(())
}

/// Identity + high-water read from an existing target vault, if present.
struct TargetIdentity {
    vault_id: Uuid,
    account_id: Uuid,
    high_water: HighWater,
    /// Holds an exclusive lock on the target database from the rollback
    /// check until the replacement is in place.
    #[cfg_attr(not(windows), allow(dead_code))] // held for its lock
    lock: Option<Connection>,
}

/// Report a busy or locked target database as "in use".
fn in_use(e: Error) -> Error {
    match e {
        Error::Sqlite(rusqlite::Error::SqliteFailure(f, _))
            if matches!(
                f.code,
                rusqlite::ErrorCode::DatabaseBusy | rusqlite::ErrorCode::DatabaseLocked
            ) =>
        {
            Error::InvalidState("the vault is in use; close it before restoring")
        }
        other => other,
    }
}

fn read_target_identity(path: &Path, vk: &VaultKey) -> Result<Option<TargetIdentity>, Error> {
    if !path.exists() {
        return Ok(None);
    }
    let header = vault::read_header(path)?;
    let db = path.join(DATABASE_FILE);
    let (high_water, lock) = if db.is_file() {
        let conn = Connection::open_with_flags(&db, OpenFlags::SQLITE_OPEN_READ_WRITE)?;
        // Refuse to overwrite a database the archive's key can't read: it
        // belongs to another vault, or the target is damaged. Replacing it
        // could leave a header whose slots don't match the restored data.
        // Reading with a writable connection also lets SQLite roll back any
        // hot journal left by a crash.
        vault::key_connection(&conn, vk, &header.vault_id).map_err(in_use)?;
        // Hold off other writers until the swap, so no commit is lost.
        conn.execute_batch("BEGIN EXCLUSIVE")
            .map_err(|e| in_use(e.into()))?;
        (HighWater::read(&conn)?, Some(conn))
    } else {
        (HighWater::default(), None)
    };
    Ok(Some(TargetIdentity {
        vault_id: header.vault_id,
        account_id: header.account_id,
        high_water,
        lock,
    }))
}

const fn clone_key(vk: &VaultKey) -> VaultKey {
    VaultKey::from_secret(vk.as_secret().clone_secret())
}

/// A temporary file adjacent to a destination, removed on drop unless
/// explicitly kept.
struct TempFile {
    path: PathBuf,
    keep: bool,
}

impl TempFile {
    /// Pick a fresh, non-existent temp path in the same directory as
    /// `neighbor` (same filesystem → rename stays atomic).
    fn adjacent_to(neighbor: &Path, tag: &str) -> Self {
        let dir = neighbor.parent().filter(|p| !p.as_os_str().is_empty());
        let name = format!(".brega-backup-{tag}-{}.tmp", Uuid::now_v7().as_simple());
        let path = dir.map_or_else(|| PathBuf::from(&name), |d| d.join(&name));
        Self { path, keep: false }
    }
}

impl Drop for TempFile {
    fn drop(&mut self) {
        if !self.keep {
            let _ = std::fs::remove_file(&self.path);
        }
    }
}

fn map_serde_err(_e: serde_json::Error) -> Error {
    Error::Io(std::io::Error::other("failed to serialize backup manifest"))
}

#[cfg(test)]
#[allow(
    clippy::expect_used,
    clippy::unwrap_used,
    clippy::panic,
    clippy::missing_const_for_fn
)]
mod tests {
    use super::*;
    use brega_core::domain::task::NewTask;
    use brega_core::domain::urgency::UrgencyConfig;
    use brega_core::event::{DeviceId, EntityKind, EventOp, VectorClock};
    use brega_crypto::SecretKey;
    use tempfile::tempdir;

    /// Init a vault and give it one task + one raw event, returning
    /// `(path, secret_key, account_id, task title)`.
    fn seed_vault(path: &Path) -> (SecretKey, [u8; 16]) {
        let (v, sk) = vault::init(path, b"pw").expect("init");
        let account_id = *v.header().account_id.as_bytes();
        // A domain-table row (plaintext at rest) + an event-log row.
        let new_task = NewTask {
            title: "secret backup title".to_string(),
            notes: Some("private notes".to_string()),
            ..NewTask::default()
        };
        crate::repo::task_repo::insert(v.connection(), &new_task, &UrgencyConfig::default())
            .expect("create task");
        let device_id = v.local_device().device_id;
        crate::EventLog::new(&v)
            .append(
                EntityKind::Task,
                Uuid::now_v7(),
                EventOp::Create,
                b"event-payload",
                VectorClock::singleton(DeviceId::from_bytes(device_id), 1),
                None,
            )
            .expect("append event");
        v.lock();
        (sk, account_id)
    }

    fn task_titles(path: &Path, sk: &SecretKey) -> Vec<String> {
        let v = vault::open(path, b"pw", sk).expect("open");
        let tasks = crate::repo::task_repo::list(v.connection(), false).expect("list");
        let titles = tasks.into_iter().map(|t| t.title).collect();
        v.lock();
        titles
    }

    #[test]
    fn roundtrip_disaster_recovery_restores_identical_data() {
        let dir = tempdir().expect("dir");
        let vault_path = dir.path().join("v.bregavault");
        let (sk, account_id) = seed_vault(&vault_path);
        let before = task_titles(&vault_path, &sk);

        let backup_path = dir.path().join("out.bregabak");
        {
            let v = vault::open(&vault_path, b"pw", &sk).expect("open");
            create(&v, &backup_path).expect("create");
            v.lock();
        }

        // Simulate disaster: the vault file is gone.
        std::fs::remove_dir_all(&vault_path).expect("rm");
        assert!(!vault_path.exists());

        let outcome = restore(
            &backup_path,
            &vault_path,
            b"pw",
            &sk,
            account_id,
            RestoreMode::DisasterRecovery,
            false,
        )
        .expect("restore");
        assert_eq!(outcome.mode, RestoreMode::DisasterRecovery);
        assert!(outcome.new_device_id.is_none());

        let after = task_titles(&vault_path, &sk);
        assert_eq!(before, after);
        assert_eq!(after, vec!["secret backup title".to_string()]);

        // Disaster recovery keeps the original identity and does NOT arm the
        // clone-only reconcile-before-push flag.
        let v = vault::open(&vault_path, b"pw", &sk).expect("reopen");
        assert!(
            !crate::sync::pending_reconcile(&v).expect("pending_reconcile"),
            "disaster recovery must not arm reconcile-before-push"
        );
        v.lock();
    }

    #[test]
    fn restore_needs_only_password_and_secret_key_no_prior_vault() {
        let dir = tempdir().expect("dir");
        let vault_path = dir.path().join("v.bregavault");
        let (sk, account_id) = seed_vault(&vault_path);

        let backup_path = dir.path().join("out.bregabak");
        {
            let v = vault::open(&vault_path, b"pw", &sk).expect("open");
            create(&v, &backup_path).expect("create");
            v.lock();
        }
        std::fs::remove_dir_all(&vault_path).expect("rm");

        // Wrong password → rejected.
        let bad_pw = restore(
            &backup_path,
            &vault_path,
            b"WRONG",
            &sk,
            account_id,
            RestoreMode::DisasterRecovery,
            false,
        );
        assert!(matches!(bad_pw, Err(Error::InvalidVaultOrCredentials)));
        assert!(!vault_path.exists(), "failed restore must not write target");

        // Wrong Secret Key (same claimed account, wrong key material) →
        // VK unwrap fails.
        let other_sk = SecretKey::from_bytes([9; 16]);
        let bad_sk = restore(
            &backup_path,
            &vault_path,
            b"pw",
            &other_sk,
            account_id,
            RestoreMode::DisasterRecovery,
            false,
        );
        assert!(matches!(bad_sk, Err(Error::InvalidVaultOrCredentials)));

        // Correct secrets → succeeds.
        restore(
            &backup_path,
            &vault_path,
            b"pw",
            &sk,
            account_id,
            RestoreMode::DisasterRecovery,
            false,
        )
        .expect("restore");
        assert_eq!(task_titles(&vault_path, &sk).len(), 1);
    }

    #[test]
    fn tampered_manifest_byte_is_rejected() {
        let dir = tempdir().expect("dir");
        let vault_path = dir.path().join("v.bregavault");
        let (sk, account_id) = seed_vault(&vault_path);
        let backup_path = dir.path().join("out.bregabak");
        {
            let v = vault::open(&vault_path, b"pw", &sk).expect("open");
            create(&v, &backup_path).expect("create");
            v.lock();
        }

        let mut raw = std::fs::read(&backup_path).expect("read");
        // Flip a byte inside the manifest region (after the 14-byte frame
        // header) — invalidates the AEAD AAD.
        raw[20] ^= 0x01;
        let tampered = dir.path().join("tampered.bregabak");
        std::fs::write(&tampered, &raw).expect("write");

        std::fs::remove_dir_all(&vault_path).expect("rm");
        let res = restore(
            &tampered,
            &vault_path,
            b"pw",
            &sk,
            account_id,
            RestoreMode::DisasterRecovery,
            false,
        );
        assert!(res.is_err());
        assert!(!vault_path.exists());
    }

    #[test]
    fn truncated_body_is_rejected() {
        let dir = tempdir().expect("dir");
        let vault_path = dir.path().join("v.bregavault");
        let (sk, account_id) = seed_vault(&vault_path);
        let backup_path = dir.path().join("out.bregabak");
        {
            let v = vault::open(&vault_path, b"pw", &sk).expect("open");
            create(&v, &backup_path).expect("create");
            v.lock();
        }

        let mut raw = std::fs::read(&backup_path).expect("read");
        raw.truncate(raw.len() - 64); // drop the tail of the ciphertext
        let truncated = dir.path().join("trunc.bregabak");
        std::fs::write(&truncated, &raw).expect("write");

        std::fs::remove_dir_all(&vault_path).expect("rm");
        let res = restore(
            &truncated,
            &vault_path,
            b"pw",
            &sk,
            account_id,
            RestoreMode::DisasterRecovery,
            false,
        );
        assert!(res.is_err());
    }

    #[test]
    fn bad_magic_and_version_are_rejected() {
        let dir = tempdir().expect("dir");
        let good = dir.path().join("good.bregabak");
        // Bad magic.
        std::fs::write(&good, b"NOTABREGAxxxxxxxxxx").expect("write");
        assert!(unframe(&std::fs::read(&good).unwrap()).is_err());
        // Good magic, wrong version.
        let mut raw = MAGIC.to_vec();
        raw.extend_from_slice(&99_u16.to_le_bytes());
        raw.extend_from_slice(&0_u32.to_le_bytes());
        assert!(unframe(&raw).is_err());
    }

    #[test]
    fn rollback_over_newer_vault_is_rejected_unless_forced() {
        let dir = tempdir().expect("dir");
        let vault_path = dir.path().join("v.bregavault");
        let (sk, account_id) = seed_vault(&vault_path);

        // Backup A (early state).
        let backup_a = dir.path().join("a.bregabak");
        {
            let v = vault::open(&vault_path, b"pw", &sk).expect("open");
            create(&v, &backup_a).expect("create A");
            v.lock();
        }

        // Advance the live vault: more events → higher high-water.
        {
            let v = vault::open(&vault_path, b"pw", &sk).expect("open");
            let device_id = v.local_device().device_id;
            for i in 0..3 {
                crate::EventLog::new(&v)
                    .append(
                        EntityKind::Task,
                        Uuid::now_v7(),
                        EventOp::Create,
                        b"more",
                        VectorClock::singleton(DeviceId::from_bytes(device_id), 2 + i),
                        None,
                    )
                    .expect("append");
            }
            v.lock();
        }

        // Restoring the older backup A in place is a rollback → rejected.
        let res = restore(
            &backup_a,
            &vault_path,
            b"pw",
            &sk,
            account_id,
            RestoreMode::DisasterRecovery,
            false,
        );
        assert!(matches!(res, Err(Error::InvalidState(_))));

        // With --force it is allowed.
        restore(
            &backup_a,
            &vault_path,
            b"pw",
            &sk,
            account_id,
            RestoreMode::DisasterRecovery,
            true,
        )
        .expect("forced rollback");
    }

    #[test]
    fn cross_vault_restore_is_rejected() {
        let dir = tempdir().expect("dir");
        let path_a = dir.path().join("a.bregavault");
        let (sk_a, acct_a) = seed_vault(&path_a);
        let backup_a = dir.path().join("a.bregabak");
        {
            let v = vault::open(&path_a, b"pw", &sk_a).expect("open");
            create(&v, &backup_a).expect("create");
            v.lock();
        }

        // A different vault B (different V, different account/secret key).
        let path_b = dir.path().join("b.bregavault");
        let (_sk_b, _acct_b) = seed_vault(&path_b);

        // Restoring A's backup over B is a misdirected (cross-vault +
        // cross-account) restore → rejected, B untouched.
        let res = restore(
            &backup_a,
            &path_b,
            b"pw",
            &sk_a,
            acct_a,
            RestoreMode::DisasterRecovery,
            false,
        );
        assert!(matches!(res, Err(Error::InvalidVaultOrCredentials)));
    }

    #[test]
    fn clone_restore_mints_fresh_identity_and_resets_sync() {
        let dir = tempdir().expect("dir");
        let vault_path = dir.path().join("v.bregavault");
        let (sk, account_id) = seed_vault(&vault_path);

        // Bind the vault to a server so we can prove clone clears it.
        let original_device_id = {
            let v = vault::open(&vault_path, b"pw", &sk).expect("open");
            crate::sync::set_server_url(&v, "https://example.test").expect("url");
            crate::sync::set_binding_state(&v, crate::sync::BINDING_SERVER_BACKED).expect("bind");
            crate::sync::set_pull_cursor(&v, 42).expect("cursor");
            let id = v.local_device().device_id;
            v.lock();
            id
        };

        let backup_path = dir.path().join("out.bregabak");
        {
            let v = vault::open(&vault_path, b"pw", &sk).expect("open");
            create(&v, &backup_path).expect("create");
            v.lock();
        }

        // Restore as a clone to a *fresh* path (second device).
        let clone_path = dir.path().join("clone.bregavault");
        let outcome = restore(
            &backup_path,
            &clone_path,
            b"pw",
            &sk,
            account_id,
            RestoreMode::Clone,
            false,
        )
        .expect("clone restore");

        let new_id = outcome.new_device_id.expect("clone mints an id");
        assert_ne!(
            new_id, original_device_id,
            "clone must not reuse the original device id"
        );

        let v = vault::open(&clone_path, b"pw", &sk).expect("open clone");
        assert_eq!(v.local_device().device_id, new_id);
        // Sync state reset to local-only.
        assert_eq!(crate::sync::pull_cursor(&v).expect("cursor"), 0);
        assert_eq!(
            crate::sync::binding_state(&v).expect("binding"),
            crate::sync::BINDING_LOCAL_ONLY
        );
        assert!(crate::sync::server_url(&v).expect("url").is_none());
        // (ADR-018 §3B step 3) The one-shot reconcile-before-push flag is set
        // so the clone pulls remote history before its first push.
        assert!(
            crate::sync::pending_reconcile(&v).expect("pending_reconcile"),
            "clone restore must arm reconcile-before-push"
        );
        // The original device's events keep their lamports (no corruption):
        // the new device starts a fresh sequence.
        let hw = HighWater::read(v.connection()).expect("hw");
        assert!(hw.event_count >= 1);
        v.lock();
    }

    /// The one-shot reconcile flag is orthogonal to the binding: clearing the
    /// server binding (as a clone restore does, before it arms the flag) must
    /// NOT clobber `pending_reconcile`. This guards the ADR-018 §3B invariant
    /// independently of the set-after-clear ordering in the restore path.
    #[test]
    fn clear_binding_preserves_pending_reconcile() {
        let dir = tempdir().expect("dir");
        let vault_path = dir.path().join("v.bregavault");
        let (sk, _account_id) = seed_vault(&vault_path);

        let v = vault::open(&vault_path, b"pw", &sk).expect("open");
        crate::sync::set_pending_reconcile(&v).expect("arm reconcile");
        crate::sync::clear_binding(&v).expect("clear binding");
        assert!(
            crate::sync::pending_reconcile(&v).expect("pending_reconcile"),
            "clear_binding must not clear the one-shot reconcile flag"
        );
        // And the dedicated clear does turn it off.
        crate::sync::clear_pending_reconcile(&v).expect("clear reconcile");
        assert!(
            !crate::sync::pending_reconcile(&v).expect("pending_reconcile"),
            "clear_pending_reconcile must disarm the flag"
        );
        v.lock();
    }
}
