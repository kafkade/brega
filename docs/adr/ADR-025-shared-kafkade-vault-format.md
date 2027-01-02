# ADR-025: Adopt the shared kafkade vault format

**Status:** Accepted
**Date:** 2026-12-26

> Approved by the maintainer on 2026-12-26, closing
> [kafkade-core](https://github.com/kafkade/kafkade-core)'s Phase 0 for brega.
> Partly supersedes [ADR-018](ADR-018-backup-restore-format-and-modes.md)
> (backup format and restore modes),
> [ADR-022](ADR-022-vault-format-v3.md) (database key, key slots, recovery
> code, iCloud Keychain key model) and
> [ADR-024](ADR-024-icloud-sync-records.md) (iCloud record layout). Amends
> [ADR-021](ADR-021-iphone-mac-first-product-direction.md) D-07 and D-14,
> [ADR-023](ADR-023-app-sync-transport-boundary.md) §1, and, for the app,
> [ADR-002](ADR-002-end-to-end-encryption.md)'s key hierarchy. The format lives
> in kafkade-core; this ADR links to it and doesn't copy it.
>
> **2027-01-01, Phase 1 done for the app**
> ([spec 003](../../specs/003-shared-store-keys/spec.md), kafkade-core
> `v0.4.1`): storage and keys are the shared store's, with the Standard key
> policy. Until Phases 2 and 3, the vault key and the v3 header stay as two
> rows inside the encrypted library (the interim adapter), so today's backups,
> sync and iCloud joining keep working; they go with the formats they serve.
> Erasing this device's library, after the owner confirms, uses kafkade-core
> `v0.4.1`'s shared removal of a library.

## Context

The kafkade apps are moving to one vault format, shared Rust crates and shared
Swift modules, kept in kafkade-core. Its
[design](https://github.com/kafkade/kafkade-core/blob/main/docs/design.md) and
[vault format](https://github.com/kafkade/kafkade-core/blob/main/docs/vault-format.md)
were approved on 2026-12-25, at version 0. brega uses the
[Standard key policy](https://github.com/kafkade/kafkade-core/blob/main/docs/design.md#two-key-policies).

kafkade-core's Phase 0 ends when each app approves the accepted decisions the
shared design reopens. For brega these are
([roadmap](https://github.com/kafkade/kafkade-core/blob/main/docs/roadmap.md#accepted-decisions-this-reopens)):

- ADR-018: the backup format (`BREGABKP`, a key derived from the vault key).
- ADR-022: a database key derived from the vault key, the vault key in a
  synced iCloud Keychain item, and brega's own 26-character recovery code.
- ADR-024: the `brega-vault` zone, its sequenced feed and its sealed headers.
- Like every Standard app that syncs, how a second device joins: today a
  usable key reaches it through iCloud Keychain.

brega's current code implements ADR-018, ADR-022 and slices 1 to 3 of
[spec 001](../../specs/001-icloud-sync/spec.md). This ADR doesn't change that
code; it records what replaces it. No brega vault, backup or iCloud zone holds
real data.

Of the shared code, only `kafkade-store`'s migration runner is built (v0.1.0).
Everything below is a decision, not shipped behaviour.

## Decision

brega adopts the shared vault format with the Standard key policy. brega's
data, merge rules, screens and wording stay its own. D1 to D11 below are the
vault format's
[decisions](https://github.com/kafkade/kafkade-core/blob/main/docs/vault-format.md#decisions),
not spec 001's.

| ID | Decision |
| --- | --- |
| D-01 | **Encryption at rest is always on.** The database is SQLCipher 4 with a random 32-byte key kept on this device only, never derived from another key ([keys](https://github.com/kafkade/kafkade-core/blob/main/docs/vault-format.md#keys), [local library](https://github.com/kafkade/kafkade-core/blob/main/docs/vault-format.md#local-library)). There is no setting to turn it off and no fallback to an unencrypted library. brega opens it by the shared [safe opening](https://github.com/kafkade/kafkade-core/blob/main/docs/design.md#safe-opening) rules, which refuse unless SQLCipher is active and keyed. The key check beside the database is a hint: a missing key or a failed check never creates, resets or replaces a library. Replaces ADR-022 §1's key derivation and ADR-021 D-14's "keyed by the vault key". |
| D-02 | **No vault key.** A Standard library has none. The root key for sync is 32 random bytes, made when sync is turned on. The `header` file's key slots and the synced Keychain copy of the vault key (ADR-022 §2 and §4) go with it. Replaces ADR-021 D-07's key model. |
| D-03 | **One recovery code**: the shared [30-character code with a typo check](https://github.com/kafkade/kafkade-core/blob/main/docs/vault-format.md#the-code) (D2), made when sync is turned on and typed back by the person. It replaces brega's 26-character code (ADR-022 §3). A code alone restores nothing without the copy in iCloud; without sync, a backup and its passphrase are the way back ([recovery](https://github.com/kafkade/kafkade-core/blob/main/docs/design.md#recovery-three-separate-problems)). |
| D-04 | **The sync key stays out of iCloud Keychain by default** (D9). A second device scans or types the recovery code, or scans a [device QR code](https://github.com/kafkade/kafkade-core/blob/main/docs/vault-format.md#device-qr-code) from a device already set up (D10). Keeping the key in iCloud Keychain is part of the shared standard: brega offers it as a choice the person turns on, after the format's warning ([the key item](https://github.com/kafkade/kafkade-core/blob/main/docs/vault-format.md#standard-the-key-item)), and adds no option of its own. A missing key means "waiting for the key", never "new vault". Replaces ADR-022 §4's synchronizable item and spec 001 User Story 1's join without a code. |
| D-05 | **iCloud holds shared [sealed records](https://github.com/kafkade/kafkade-core/blob/main/docs/vault-format.md#sealed-record)** (XChaCha20-Poly1305, HKDF-SHA256), in one zone per library with the `p` pointer in an `index` zone ([where a library lives](https://github.com/kafkade/kafkade-core/blob/main/docs/vault-format.md#where-a-library-lives)). Replaces ADR-024's `brega-vault` zone, `head`, `b-`/`i-` records, sealed headers and vault tag, and ADR-023 §1's blob envelope and blob id. |
| D-06 | **A normal backup is always encrypted**: the shared [backup file](https://github.com/kafkade/kafkade-core/blob/main/docs/vault-format.md#backup-file), an age file with a passphrase (scrypt, 256 MiB) around a restricted tar archive (D4, D6). It never holds keys, recovery codes or sync progress. It replaces ADR-018 §1, §2 and §4 and the `BREGABKP` format. Restoring follows the shared [restoring](https://github.com/kafkade/kafkade-core/blob/main/docs/vault-format.md#restoring) rules: a new library beside the current one, checked, then switched in one step, with new keys and no link to sync. That replaces ADR-018 §3's two restore modes. The dormant CLI's `brega backup` follows the same format if it is revived. |
| D-07 | **An unencrypted copy is a separate choice** ([encryption is always on](https://github.com/kafkade/kafkade-core/blob/main/docs/design.md#encryption-is-always-on)): never automatic, scheduled or the default, never holding keys or codes, and only after the app says plainly that anyone with the file can read it. ADR-018 §5 (backup is not export) stands under this rule. v1 offers no such copy. |
| D-08 | **One set of primitives.** Where brega documents its own choice for something the shared format covers, the format's wins: SHA-256, HKDF-SHA256 and XChaCha20-Poly1305. AES-256-GCM and the `brega/v3/*` and `brega/v1/icloud-*` labels leave with the formats they belong to. |
| D-09 | **Nothing extra inside a sealed batch.** brega's events carried their own per-event AEAD under keys derived from the vault key (ADR-002) and an Ed25519 device signature. Both go. The shared sealed record already ties each batch to the app, library, name, kind, key version and generation, and its old-key rules and key changes keep a removed device out. kafkade-core allows public keys only where a secret key can't do the job, and never elliptic curves alone ([quantum computers and AI](https://github.com/kafkade/kafkade-core/blob/main/docs/vault-format.md#rules)). Decided by the maintainer on 2026-12-26: keep the signatures only if absolutely needed, and they aren't. |
| D-10 | **No carry-over.** v3 vaults, `BREGABKP` backups, the 26-character code and the `brega-vault` zone are replaced, not migrated or imported. No real data exists. |
| D-11 | **Order of adoption**: storage and keys in kafkade-core's [Phase 1](https://github.com/kafkade/kafkade-core/blob/main/docs/roadmap.md#phase-1-storage-and-keys), after the pilots kora, rook and ldgr; backups in [Phase 2](https://github.com/kafkade/kafkade-core/blob/main/docs/roadmap.md#phase-2-backups-and-deletion); sync in [Phase 3](https://github.com/kafkade/kafkade-core/blob/main/docs/roadmap.md#phase-3-sync), after fond. Until each lands, brega's current code for that part stays as it is. Nothing waits for kafkade-core's [Phase 4](https://github.com/kafkade/kafkade-core/blob/main/docs/roadmap.md#phase-4-fix-the-format-then-real-data); until then, use only data you can afford to lose. Each step that changes a saved format gets its own spec. |

### Kept

- SQLCipher, with CommonCrypto on Apple targets (ADR-022 §8).
- Face ID / Touch ID for daily unlock, and iOS file protection
  `CompleteUntilFirstUserAuthentication` (ADR-022 §5). Both stay brega's choice.
- iCloud holds only ciphertext (N-01). Sync uses the owner's CloudKit private
  database (ADR-021 D-05).
- Rust decides, Swift carries: Swift holds Keychain and CloudKit code
  (ADR-021 D-03, ADR-023's boundary).
- brega's merge rules: field-level last edit wins with history, a delete
  beats a concurrent edit, and mixed-version safety (ADR-003 amendment,
  R-13).
- Spec 001 D2, D3 and D4. D4's "back up first, then replace" uses the shared
  backup file.

## Consequences

**Positive:**

- brega gets storage, keys, recovery, backups and sync once, shared with six
  other apps and reviewed together, instead of keeping its own.
- By default, someone who takes over the Apple account and its iCloud Keychain
  still needs the recovery code or a device to read synced data. ADR-021's
  accepted trust in the Apple ID applies only if the owner turns on iCloud
  Keychain.
- A backup opens with ordinary `age` and `tar` tools.

**Negative:**

- A second device needs the recovery code or a device already set up, unless
  iCloud Keychain is on.
- Every normal backup needs a passphrase. A forgotten passphrase loses that
  backup.
- R-07 to R-09, N-02 and N-03 in [release-v1.md](../release-v1.md), and so the
  v1 release gate, now wait for kafkade-core's Phases 1 to 3.
- Work built under ADR-018, ADR-022 and spec 001 is replaced, not migrated.

**Neutral:**

- The dormant CLI, server and their password + Secret Key slot (ADR-011)
  keep their code. They aren't the plan for the app's storage, backups or
  keys.
- The shared format stays at version 0 until kafkade-core's Phase 4. Its
  outside review is in that phase, not a brega-only review.
- Relicensing brega to AGPL-3.0-only, which kafkade-core requires before an
  app ships a shared package, was a separate change, done on 2026-12-30
  ([ADR-006](ADR-006-licensing-dual-license.md) amendment).
- A change to any of this is a change to the shared format, made in
  kafkade-core with the maintainer's approval.

## Approval

| Date | Decision |
| --- | --- |
| 2026-12-26 | Approved by the maintainer: "I approve the decisions the shared design overturns for brega, ldgr and rook" |

## References

- kafkade-core: [design](https://github.com/kafkade/kafkade-core/blob/main/docs/design.md),
  [vault format](https://github.com/kafkade/kafkade-core/blob/main/docs/vault-format.md),
  [what changes in each app](https://github.com/kafkade/kafkade-core/blob/main/docs/vault-format.md#what-changes-in-each-app),
  [roadmap](https://github.com/kafkade/kafkade-core/blob/main/docs/roadmap.md)
- ADR-002, ADR-018, ADR-021, ADR-022, ADR-023, ADR-024
- [Spec 001](../../specs/001-icloud-sync/spec.md),
  [release-v1.md](../release-v1.md)
