# Research: Adopt kafkade-core's shared store and keys (Phase 1)

**Spec**: [spec.md](spec.md) | **Plan**: [plan.md](plan.md) | **Date**: 2026-12-31

Facts cite kafkade-core `v0.4.0` (`crates/kafkade-store`, `crates/kafkade-crypt`,
`crates/kafkade-testkit`, `swift/Sources`, `docs/`), the pilots rook (spec 008,
Standard policy) and kora (spec 006, iPhone + Mac over UniFFI), and brega's own
code. Each item: decision, rationale, alternatives.

## R1: Pin and dependencies

- **Facts**: kafkade-core publishes `kafkade-crypt`, `kafkade-store` and
  `kafkade-testkit` (test only) by Git tag, and the Swift package `KafkadeKit`
  with `KafkadeKeychain`, `KafkadeProtection` and `KafkadeTestSupport` (test
  only). The conventions require all `kafkade-*` crates from one tag,
  `Cargo.lock` and `Package.resolved` committed, and `required-git-spec =
  "tag"`; brega's `deny.toml` already allows the source. `v0.4.0` dropped
  rusqlite's default features from `kafkade-store`; brega's workspace
  `rusqlite` keeps them (`Cargo.toml`: `features = ["bundled-sqlcipher",
  "blob", "uuid", "time"]`).
- **Decision**: Pin `kafkade-crypt` and `kafkade-store` (feature `sqlcipher`)
  to tag `v0.4.0` in `[workspace.dependencies]`, `kafkade-testkit` (and
  `kafkade-store`'s `test-support`) as dev-dependencies of `brega-storage`, and
  `KafkadeKit` `exact: "0.4.0"` in `apps/brega/project.yml`. Set brega's
  `rusqlite` to `default-features = false` and keep only the features it uses.
  Recheck the pin against the release after kafkade-core#25 before
  implementing (spec Approval).
- **Rationale**: The shared conventions, and the pilots' lesson that
  rusqlite's defaults pull in features the shipped build shouldn't carry.
- **Alternatives**: Track a branch (forbidden by the conventions).

## R2: Where the library lives, and its id

- **Facts**: The store's names are the database, `.kchk`, `-journal`, `-wal`,
  `-shm`, the `.creating-*` and `.kchk.tmp-*` leftovers, and `.lease`; every
  other name in the folder is the app's (vault-format, "Local library"). The
  database key's Keychain item is `database.<library_id>` with a 16-byte
  random `library_id` (`LibraryId::generate`). kora keeps one folder per
  library named by its id in hex, and a small pointer to the current one.
  Today brega's vault is `Application Support/brega/brega.bregavault`
  (`VaultLocation.swift`).
- **Decision**: `Application Support/brega/libraries/<library_id hex>/library.db`,
  with a pointer file `Application Support/brega/current-library` holding the
  id in hex. The app reads the pointer to find the library and its Keychain
  item; no pointer means no library on this device. The pointer is written
  only after the key is saved and creation succeeds (R6).
- **Rationale**: One folder per library makes erasing and starting again
  unambiguous and keeps a new library from touching an old one's files; the
  pointer avoids scanning and matches kora.
- **Alternatives**: A fixed `library.db` with the id in `UserDefaults`
  (preferences may be restored without the key and drift from the files).

## R3: The vault key and header until Phases 2 and 3 (the adapter)

- **Facts**: Today the vault key (VK) derives the database key, the
  per-event payload keys (ADR-002), the sync feed's sealing keys
  (`sync/transport.rs`), the backup key (`backup.rs`), the sealed iCloud
  `header-k`, and the key that wraps the device signing key in `vault_meta`;
  the recovery code wraps VK in the header's recovery slot. The header
  (`vault_id`, `account_id`, recovery slot) is a file in the package. Sync
  needs VK and `vault_id`; backups carry the header. `vault_meta` is a
  key-value table (`0001_initial.sql`). ADR-025 D-11: until each phase lands,
  brega's current code for it stays.
- **Decision**: In the new library, the database key is random and
  device-only (FR-002). VK and the serialized header are kept **inside the
  encrypted library**, as two `vault_meta` rows (`interim.vault_key`,
  `interim.header`). Everything that needs VK or the header reads it from
  there once the library is open: sync, event payload keys, backups, sealed
  iCloud headers, the device signing key. The iCloud Keychain copy of VK
  stays for joining (Phase 3's current code); the device-only VK copy goes,
  since the library holds VK.
- **Rationale**: One key, one Face ID prompt, and nothing readable outside the
  library. No schema migration and no new file format: it reuses a
  key-value table the schema already has, and the rows go with Phases 2 and 3.
- **Alternatives**: Keep the `header` file and the device VK item beside the
  library (a second secret outside the library, a second Keychain read, and an
  extra file format kept alive); drop sync and backups until Phases 2 and 3
  (breaks R-07 and R-08, against D-11).

## R4: Opening, creating and refusing with the shared store

- **Facts**: `inspect(path, key, app, provider)`, `create(path, key, app,
  provider, set, step)`, `open(path, key, app, provider, repair)`; `open`
  never creates. `OpenError` has `NotFound`, `NotEncrypted`,
  `ProbablyWrongKey`, `ProbablyDamaged`, `WrongKeyOrDamaged`, `NeedsRepair`,
  `Busy`, `AlreadyExists`, `KeyCheckNewer`, `CantWrite` and engine, I/O and
  SQLite cases; a newer schema shows in the migration standing. `Lease::
  exclusive` and `Lease::shared` serialize launches. The returned connection
  has no busy timeout (rook's report). After a failed create, only a fresh
  inspection may allow reusing the saved key.
- **Decision**: A new `library` module in `brega-storage` wraps the shared
  store for the app: `AppId` `brega`, `Provider::CommonCrypto` on Apple and
  `OpenSsl` elsewhere (tests), `Repair::AllowIfKeyCheckMatches`, an exclusive
  lease for inspect, create, repair and erase, and an exclusive lease held
  while the library is open (one process has a library open at a time,
  kafkade/kafkade-core#25 item 3). Every lease is taken with a wait of 5
  seconds, never without one (#25 item 4). It sets a busy timeout after
  opening. Its refusals map to the
  categories in [contracts/ffi-library.md](contracts/ffi-library.md), one
  message each.
- **Rationale**: The shared rules, with the choices rook made.
- **Alternatives**: `Repair::Refuse` (leaves a library with a stale journal
  unusable, where the key check already proves the key).

## R5: brega's schema migrations

- **Facts**: brega's runner (`migrations.rs`) applies numbered SQL files,
  checks SHA-256 checksums in `schema_migrations`, and sets `user_version`;
  the shared store takes a `MigrationSet` of `Migration { step, name, sql }`
  and runs it on create and open.
- **Decision**: Build brega's `MigrationSet` from the same numbered files, in
  order, so each file is one step. Keep brega's runner for the dormant crates'
  v3 vaults. The shared runner's own bookkeeping replaces `schema_migrations`
  in new libraries. The pre-upgrade sync bookkeeping in `migrate`
  (`migrations.rs:180–184`) moves into a post-migration hook the library module
  calls.
- **Rationale**: Invariant 3 (additive numbered migrations) holds; the SQL
  doesn't change.
- **Alternatives**: Fold all files into one step (ldgr did; loses the
  one-file-per-step history the sync bookkeeping relies on).

## R6: Creating a library, and interruptions

- **Decision**: Generate the library id and database key in Rust
  (`LibraryId::generate`, `DatabaseKey::generate`) and return them to Swift as
  direct returns (spec 002's rule for secrets leaving Rust). Swift saves the
  key in the Keychain, then calls create with it; Rust wraps the bytes in a
  zeroizing owner on arrival. Create makes VK, the header and the recovery
  code as today, stores VK and the header in `vault_meta`, registers the
  device, and keeps the code for `take_new_recovery_code`. Only then does
  Swift write the pointer. On launch with no pointer, brega lists this
  device's `database.*` items. For a listed key whose folder a fresh
  inspection finds `Present`, creation had finished: brega writes the pointer
  and shows the lock screen, and opening then checks the key as usual. For
  one whose folder has only leftovers or nothing, the key is reused only by
  the next create for that id. Nothing is created, reset or deleted on launch.
  Keys left over for a library that no longer exists are deleted only after a
  later create, join or restore succeeds.
- **Rationale**: The store's rule that a key is saved before creating and
  reused only after a fresh inspection; spec 002's rules for keys and codes.
- **Alternatives**: Generate keys in Swift (kafkade-core makes keys in Rust).

## R7: Keychain item, Face ID and access group

- **Facts**: `KeychainItem.databaseKey(library:service:accessGroup:availability:faceID:)`;
  `Availability` is `.whileUnlocked` or `.afterFirstUnlock`; `FaceID` is
  `.notRequired`, `.userPresence` or `.currentBiometry`. Every item names the
  app's access group, read at launch from an Info.plist key filled from the
  same build setting as the entitlement; a missing group refuses to start.
  Today brega's device item is `WhenPasscodeSetThisDeviceOnly` with current
  biometry or user presence, and sets no access group. Without a team, builds
  sign to run locally and the Keychain is unavailable on macOS
  (`project.yml`).
- **Decision**: `database.<library_id>`, service `com.kafkade.brega`,
  `.whileUnlocked`, `.userPresence` (Face ID, Touch ID or the passcode, as
  R-01 asks). Info.plist key `BregaKeychainAccessGroup` =
  `$(AppIdentifierPrefix)com.kafkade.brega`, with the matching
  `keychain-access-groups` entitlement when a team is set. Tests use
  `KafkadeTestSupport`'s Keychain, or brega's in-memory store behind the same
  protocol. A build without a team can't keep the library's key, so it shows
  that plainly instead of running; running the app outside tests needs a
  team (a free Personal Team works).
- **Rationale**: The shared conventions; R-01's biometric unlock.
- **Alternatives**: `.currentBiometry` (re-enrolling Face ID would make the
  key unreadable, sending the owner to erase and start over); `.afterFirstUnlock`
  with no Face ID (kora's choice, against R-01).

## R8: File protection and device backups (D2: A)

- **Facts**: `FileProtector.protect(_:with:)`, `excludeFromBackup(_:)` and
  `inspect(_:)` apply and read back a folder's protection and backup status.
  The simulator can't read back protection classes; macOS has none. ADR-025
  keeps `CompleteUntilFirstUserAuthentication`; no app code sets it today.
- **Decision**: After creating, joining or restoring, protect the library's
  folder with `completeUntilFirstUserAuthentication` (iPhone) and exclude it
  from backups (iPhone and Mac). A test checks both with `inspect` where the
  platform can report them; the class is checked on a device in quickstart.
- **Rationale**: FR-009, FR-010 and D2: A.
- **Alternatives**: `complete` (the library couldn't be read while the phone
  is locked, which background sync needs).

## R9: App states and the erase (D1: A)

- **Decision**: `AppState.Phase` becomes welcome, locked, waitingForKey,
  refused(reason), unlocked. On launch: no pointer and no old package →
  welcome; an old `brega.bregavault` package → refused(earlierBuild); a pointer
  whose folder `library_status` reports `None` (the device was restored from a
  backup without the library, D2, or the files were deleted outside brega) →
  the stale pointer is removed and the launch goes on as if there were none,
  which also covers the shared store's `NotFound`; a pointer
  whose key isn't in the Keychain → waitingForKey; Keychain temporarily
  unreadable (device locked) → wait and retry, never waitingForKey; a key →
  locked, then unlock opens. Refused and waitingForKey offer Try Again and
  Erase This Device's Library; erasing needs a confirmation, takes the
  exclusive lease, removes the library's files, leftovers and app files, then
  the folder, the pointer and this device's `database.*` items (listed with
  `list`), and the old package when that was the reason, with this
  device's `device:*` vault key items (listed the same way, so the old header
  is never read). `Busy` offers only Try Again. It never touches
  iCloud or the synced VK item. Then welcome.
- **Rationale**: Spec User Stories 2 and 3; kafkade-core's rule that a reset
  is person-confirmed and lists and deletes the app's items.
- **Sequencing** (plan Revision 2): erasing removes a library folder, which
  kafkade-core#25 asks apps not to do themselves until the shared removal
  (item 1) ships. Until then the waiting and refusal screens offer only Try
  Again, and the erase (both kinds) lands in tasks Phase 10 on the release
  that adds it.
- **Alternatives**: Erase in Settings only (unreachable when the library
  won't open).

## R10: Recovery, joining and backups until their phases

- **Decision**:
  - `recover_vault` (open this device's vault with the code) leaves the app;
    the code opens the iCloud copy (join) or a backup (restore), both into a
    new library.
  - Join creates a new library (R6), then writes the header and VK from the
    sealed iCloud header into `vault_meta`, as `vault::join` does today.
  - A backup keeps the `BREGABKP` format byte for byte: the snapshot inside
    is re-keyed to today's VK-derived database key
    (`HKDF(VK, vault_id, "brega/v3/sqlcipher")`) with `sqlcipher_export`, then
    sealed as today. Restoring opens the snapshot with that key, migrates it to
    the current step, and copies it into a new library created with a new
    device key.
  - `reset_recovery_code` rewrites the recovery slot in the stored header and
    reseals the iCloud headers, as today.
- **Rationale**: D-11 keeps the current backup and sync formats unchanged;
  re-keying keeps old backups readable and adds nothing to their format.
- **Alternatives**: A backup of the raw library (only this device could open
  it); stopping backups until Phase 2 (breaks R-08).

## R11: The shared checks

- **Facts**: `kafkade-testkit` provides C1 (readable content at rest), C2
  (secrets in files and captured text), C3 (interruption) and C4 (nothing
  readable after interruption) through `Scan`, `secrecy::check` and
  `Interruption`; rook's `rook-db/src/shared_checks.rs` and kora's
  `kora-store/src/tests/shared_checks.rs` are worked examples.
- **Decision**: `crates/brega-storage/tests/shared_checks.rs` runs C1–C4
  against the library module with made-up tasks and a made-up key and code,
  on Linux (OpenSSL provider) in the existing `Test` job. #308 links a
  passing run.
- **Rationale**: FR-014; the pilots' layout.

## R12: What stays for the dormant crates

- **Facts**: The CLI uses `vault::init`, `open`, `init_with_key` and the
  backup API; `brega-account` uses `vault::init`.
- **Decision**: Keep `vault.rs` and the v3 package code for them, unchanged;
  the app stops calling it (FR-017). The new code lives beside it.
- **Rationale**: The dormant crates keep compiling without being extended.

## R13: Slicing

- **Decision**: Three pull requests, like kora (plus a fourth for the erase,
  plan Revision 2): (1) Rust: dependencies, the
  library module, the adapter, migrations, refusals, backups, join, the
  UniFFI API and the shared checks; (2) Swift: `KafkadeKit`, the library key
  store, protection and backup exclusion, the app states, refusal and erase
  screens, and tests; (3) evidence and docs: device checks, the timing
  baseline, ADR-022 and ADR-025 notes, `docs/release-v1.md` evidence.
- **Rationale**: Each is reviewable on its own; PR 1 keeps the old app API
  working so main stays green until PR 2 switches the app.
