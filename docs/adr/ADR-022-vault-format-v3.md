# ADR-022: Vault format v3 — SQLCipher package, key slots, iCloud Keychain key model

**Status:** Accepted; partly superseded by ADR-025
**Date:** 2026-11-28

> **Partly superseded (2026-12-26) by
> [ADR-025](ADR-025-shared-kafkade-vault-format.md)**, approved by the
> maintainer. For the app, the shared kafkade
> [vault format](https://github.com/kafkade/kafkade-core/blob/main/docs/vault-format.md)
> (Standard policy) replaces:
>
> - §1's key derivation: the database key is 32 random bytes kept on this
>   device only, and the library opens by kafkade-core's safe-opening rules;
> - §2's key slots and §4's synced Keychain item: there is no vault key, and
>   the sync key stays out of iCloud Keychain unless the owner turns that on;
>   a second device uses the recovery code or a device QR code;
> - §3's code: the shared 30-character recovery code with a typo check;
> - §6's labels for the replaced formats.
>
> §5 (file protection), §8 (build) and Face ID / Touch ID unlock stay. v3
> vaults aren't carried over. Storage and keys move in kafkade-core's Phase 1;
> until then the code described below stays as it is.
>
> **2027-01-01, Phase 1 landed for the app**
> ([spec 003](../../specs/003-shared-store-keys/spec.md)): the app's data is a
> library in kafkade-core's shared store, keyed by a random key made on the
> device and kept only in its Keychain. §1's package and §2's database key no
> longer apply to the app; the dormant crates still use them. Until backups
> and sync move (Phases 2 and 3), the vault key and the v3 header live inside
> the encrypted library, and §2's recovery slot and §4's synced Keychain item
> serve joining and backups only.
>
> Implements [ADR-021](ADR-021-iphone-mac-first-product-direction.md) D-01
> (brega labels) and D-14 (SQLCipher), and requirements N-02 and N-03 in
> [release-v1.md](../release-v1.md). Amends
> [ADR-013](ADR-013-vault-format-versioning-policy.md) (no v2 → v3 migration).
> Issue #233.

## Context

Format v2 kept the whole vault in one plain SQLite file. Only event payloads
and device signing keys were AEAD-encrypted; the domain tables were plaintext
on disk (see ADR-014's correction). The header, including the password-wrapped
Vault Key (VK), lived in a `vault_meta` table inside that file. Key labels
(HKDF `info`, AAD tags, magics) still said `tock`.

The v1 app (ADR-021) uses "Model A": VK lives in the iCloud Keychain and a
recovery kit can recover it on a new device. It has no password. The dormant
CLI still unlocks with password + Secret Key (ADR-011) and must keep working.

Encrypting the whole database with SQLCipher means the file can't be read
before unlock, so the header (needed to recover VK) must move out of it.

## Decision

### 1. Package layout

A vault is a directory `*.bregavault/` holding:

- `header` — the non-secret `VaultHeader` (`VaultHeader::to_bytes`), written
  atomically (temp file, fsync, rename).
- `vault.db` — a SQLCipher 4 database. The key is raw (no SQLCipher PBKDF2):
  `HKDF-SHA256(VK, salt = vault_id, info = "brega/v3/sqlcipher")`.

The package is one unit to copy, back up, or sync. Event payloads keep their
per-item AEAD for sync (ADR-002); SQLCipher adds encryption of every page,
including domain tables, the undo log, and journals.

### 2. Header and key slots

Magic `BRGA`, `format_version = 3`, `min_compatible_version = 3`,
`storage_layout = "package-sqlcipher4-v1"`. VK is wrapped in up to two slots:

| Slot | Wrapping key | AAD | Used by |
| --- | --- | --- | --- |
| Recovery | `HKDF(code, salt = random 32 B, "brega/v3/recovery-wrap")` | identity fields + salt | App vaults |
| Password | MEK from password + Secret Key (2SKD, ADR-011) | identity + KDF fields | Dormant CLI vaults |

The identity AAD binds magic, versions, vault and account ids, storage layout,
and creation time, so rotating the password slot leaves the recovery slot
valid. An absent password slot is an empty `vk_wrap_ct`. Everyday app unlock
uses VK directly and needs no slot; a wrong key fails when SQLCipher can't read
the database. Every failure (wrong secret, missing slot, tampered slot) is the
same `InvalidVaultOrCredentials`.

### 3. Recovery code

128 bits from the CSPRNG, shown once as 26 Crockford Base32 characters in five
groups (`XXXXX-XXXXX-XXXXX-XXXXX-XXXXXX`). Parsing accepts any case, optional
separators, and `O→0`, `I/L→1`, and rejects non-zero padding bits. 128 bits
keeps offline guessing against a stolen header infeasible while halving the
characters a user types compared with the previous 256-bit design. Resetting the
code replaces the slot; the old code stops working.

**In memory** (added 2026-12-31,
[spec 002](../../specs/002-recovery-code-zeroize/spec.md)). brega shows the code
once and never stores it. The Rust core wipes every copy it holds: a typed code
is wrapped in a zeroizing owner as soon as it arrives, the parser, decoder and
display form are pre-sized so they never reallocate, the encoder's bit buffer is
wiped, and a new code leaves Rust only as a direct return, moved rather than
copied (on create, through a one-time `take_new_recovery_code`). Some copies
can't be wiped:

- the buffer UniFFI hands to Swift, which it frees without wiping;
- Swift's own strings: the bytes Swift copies into an argument, the app's
  state, `Text` and text fields, and the accessibility value; Swift can't wipe
  a `String` reliably, so the app holds the code only while it's shown and
  releases it on confirmation or lock;
- register and stack copies the compiler makes;
- anything the owner copies, screenshots or writes down.

The app never writes the code to files, preferences or logs. ADR-025 replaces
this code with the shared 30-character one; the same rules apply to it (spec
002, D1).

### 4. iCloud Keychain key model (app, Model A)

The app stores VK twice:

- a **synchronizable** generic-password item (`kSecAttrSynchronizable`,
  `kSecAttrAccessibleAfterFirstUnlock`) that bootstraps the second device;
- a **device-only** item protected by `SecAccessControl` with
  `.biometryCurrentSet` (`…ThisDeviceOnly`), read for everyday unlock.

Synced items can't carry a biometric access control, so this split keeps Face
ID / Touch ID enforced by the Secure Enclave rather than by app code. The
Keychain code is Swift (#235); Rust receives VK through
`open_vault_with_key`.

Details settled in #235:

- On a device without a biometric sensor (e.g. a Mac without Touch ID) the
  device-only item uses `.userPresence`, so the device password unlocks it.
- The app reads the synced item only after a user-presence check
  (`LAContext`, `.deviceOwnerAuthentication`), then writes a new device-only
  copy.
- The recovery code must be confirmed by typing its last group before the
  vault opens. If the app quits before that, the next unlock issues a new code
  (the unconfirmed one is retired) and asks again. "Pending" is tracked per
  vault id on the device that issued the code, so other devices never rotate
  a code saved elsewhere.
- Keychain items are named by vault id (`device:<id>`, `synced:<id>`), read
  from the header before unlocking. Keys are replaced only after a key opens
  the vault, and never deleted because an open failed.
- Rotating the recovery code replaces the only recovery slot, so the app
  rotates it only when this device stores the key; without one (e.g. an
  unsigned build), the code is never reset. A two-slot rotation that keeps
  the old code valid until the new one is confirmed would remove this
  restriction.

### 5. File protection

On iOS the package uses `NSFileProtectionCompleteUntilFirstUserAuthentication`.
`Complete` would make the database unreadable whenever the phone is locked, so a
focus session ending in the background couldn't record its time. SQLCipher still
protects the data at rest. macOS has no per-file protection classes.

### 6. Labels

Every HKDF `info`, AAD tag, signature domain, and magic moves from `tock` to
`brega` (event signatures, item keys, event-log AAD, local device key, backup
`BREGABKP`, sync batch `brega-sync-1`, pairing, 2SKD, SRP). Two `tock` strings
stay while their code is dormant: the `TOCK1:` Setup Code prefix and the
server's `tock-server.db` filenames (#226).

### 7. Older vaults

No migration. A v3 build refuses v2 (and v1) vaults with `VaultNeedsReinit`,
including a single-file vault found at the package path. The upgrade path is
export with the old build, re-initialize, import. This amends ADR-013 §2's
promise of automatic migration: that promise was made for a 1.0 CLI release that
never shipped (ADR-021), and the only v2 vaults are dogfood CLI vaults.

### 8. Build

`rusqlite` uses `bundled-sqlcipher`. On Apple targets SQLCipher uses
CommonCrypto (no OpenSSL; `OPENSSL_DIR` must stay unset). Other targets enable
vendored OpenSSL. `.cargo/config.toml` sets `IPHONEOS_DEPLOYMENT_TARGET = 26.0`
so C and Rust code agree on the iOS target.

## Consequences

**Positive:**

- No domain plaintext or key material in the vault, its journals, or backups
  (tested by scanning every file).
- One format for the app and the dormant CLI; the password slot stays
  available for non-Apple clients later.
- Schema additions keep applying on open with no user action (N-03).
- The recovery slot survives password rotation and travels inside backups, so
  a backup restores on a new device with the recovery code alone.

**Negative:**

- Existing v2 vaults must be exported and re-imported.
- Vendored OpenSSL lengthens Linux and Windows builds.
- Apple ID security is in the trust chain for the synced Keychain item
  (accepted in ADR-021).
- A wrong Vault Key is detected only when SQLCipher fails to read, not by a
  header check.
- Restore holds an exclusive SQLite lock on the target from its rollback check
  through the swap and refuses while another connection is writing. A
  connection that was open but idle keeps reading the old database until it
  reopens, so callers must close the vault before restoring.
- The database key is passed as `PRAGMA key` (the workspace forbids `unsafe`,
  ruling out `sqlite3_key`), so SQLite briefly holds the hex key in statement
  memory it frees without zeroing. The key is live in SQLCipher's memory while
  the vault is open anyway; brega's own buffer is zeroized.

**Neutral:**

- `kdf_version` re-wraps (ADR-013) still apply to the password slot.
- Server-side code still validates uploaded headers with
  `VaultHeader::from_bytes`; v2 headers are now rejected there too.
