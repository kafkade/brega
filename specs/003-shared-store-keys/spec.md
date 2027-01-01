# Feature Specification: Adopt kafkade-core's shared store and keys (Phase 1)

**Feature Branch**: `003-shared-store-keys`

**Created**: 2026-12-31

**Status**: Accepted 2026-12-31 (D1: A, D2: A)

**Input**: User description: "/speckit-specify #308": after the Phase 1 pilots
and kafkade-core's stop and check, brega adopts the shared safe opening and
the shared database key and key check from a kafkade-core release, as ADR-025
decided. The library is always encrypted, with no plaintext fallback; the
database key becomes random and device-only, no longer derived from a vault
key. Backups (Phase 2) and sync (Phase 3) move later, under their own issues.

## User Scenarios & Testing *(mandatory)*

The owner's tasks, habits, focus sessions and time live in one encrypted
library on each device. This feature changes how that library is stored and
opened, so that brega follows the same rules as every kafkade app: it is
always encrypted, its key never leaves the device, and a library that can't be
opened is never replaced by an empty one.

### User Story 1 - My library is created, opened and used as before (Priority: P1)

On first launch the owner creates a library. brega makes a new key for it on
this device, keeps the key only in this device's Keychain, and opens the
library with it. On every later launch, Face ID or Touch ID (or the device
passcode) unlocks it, and everything works as it does today: tasks, habits,
focus, time, the Weekly Review, sync between the owner's devices, and backups.

**Why this priority**: This is the whole app. If creating or opening the
library fails, nothing else matters.

**Independent Test**: On a fresh iPhone and a fresh Mac, create a library,
add a task, quit, relaunch, unlock, and find the task; then run the existing
app, UI and sync tests.

**Acceptance Scenarios**:

1. **Given** a device with no brega library, **When** the owner creates one,
   **Then** a new key is made on this device, saved only in this device's
   Keychain, and the library opens.
2. **Given** a library and its key on this device, **When** the owner
   relaunches brega and passes Face ID, Touch ID or the device passcode,
   **Then** the library opens with everything in it.
3. **Given** the owner cancels or fails Face ID, **When** the lock screen
   shows, **Then** the library stays closed and nothing changes.
4. **Given** an open library, **When** the owner uses tasks, habits, focus,
   time, the Weekly Review, sync and backups, **Then** each works as it did
   before this change.

---

### User Story 2 - A library that can't be opened is explained and kept (Priority: P1)

Sometimes the library can't be opened: this device's key is missing (for
example, after the device was restored from a backup that couldn't carry
it), the key doesn't match, the files are damaged, or they come from a newer
version of brega. brega says which, in plain words, and changes nothing: it
never creates a new library over the old one, never resets it, and never
deletes a key. The owner can try again, or deliberately erase this device's
library and start over, after confirming.

**Why this priority**: Silently replacing an unopenable library with an
empty one is the worst thing a privacy app can do with someone's data. The
shared rules forbid it, and brega must show it doesn't happen.

**Independent Test**: For each case (missing key, wrong key, damaged files,
newer version, unencrypted files, an interrupted first creation), set up
the device, launch brega, and check that the message names the case and that
no file or key changed until the owner confirms an erase.

**Acceptance Scenarios**:

1. **Given** a library whose key is missing from this device, **When** brega
   launches, **Then** it says it's waiting for this device's key, offers to
   try again and to erase and start over, and changes nothing.
2. **Given** a library whose key doesn't match, is damaged, is unencrypted,
   or comes from a newer brega, **When** brega launches, **Then** it says
   the library can't be opened and why, and changes nothing.
3. **Given** any of those cases, **When** the owner chooses to erase and
   confirms, **Then** this device's library and this device's keys for it
   are removed, nothing in iCloud or on other devices is touched, and brega
   shows the welcome screen.
4. **Given** the first creation was interrupted (the app was killed), **When**
   brega launches again, **Then** no half-made library appears, and creating
   again works without losing anything.

---

### User Story 3 - A vault from an earlier build is set aside, not carried over (Priority: P2)

A device that ran an earlier development build of brega has a vault in the
old format. The new code doesn't open, import or convert it, as ADR-025
decided (no real data exists). brega handles it as
[D1](#d1-what-brega-does-with-a-vault-from-an-earlier-build) decides, and the
owner can bring their data back through iCloud or a backup made by the
earlier build, which today's code still reads.

**Why this priority**: Only the maintainer's test devices have such vaults,
but brega must not crash, silently ignore them, or half-open them.

**Independent Test**: Put a vault from the current build at the library's
location, install the new build, launch, and check the behavior D1 chooses.

**Acceptance Scenarios**:

1. **Given** a vault from an earlier build on the device, **When** the new
   brega launches, **Then** it doesn't open, import or change it, and shows
   what D1 decides.
2. **Given** the owner then starts over, **When** they open their library
   from iCloud or restore a backup, **Then** the data comes back into a new
   library with a new key on this device.

---

### User Story 4 - Sync, backups and recovery keep working until they move (Priority: P2)

Backups move to the shared format in kafkade-core's Phase 2, and sync and the
recovery code in Phase 3. Until then, brega's current sync, backup and
recovery code keeps working with the new library (ADR-025 D-11). A second
device still joins through iCloud with the recovery code or the key in iCloud
Keychain, and a backup still restores with the recovery code. Joining or
restoring makes a new library with its own new key on that device. The one
change the owner can notice: the recovery code no longer opens this
device's library by itself, because the library's key isn't derived from
anything the code unlocks. It opens the iCloud copy or a backup instead.

**Why this priority**: v1's sync and recovery must keep working while the
shared code arrives in phases, but nothing here adds to the formats that are
being replaced.

**Independent Test**: The existing sync, join and backup tests pass, with
their expectations updated only where a joined or restored device now gets
a new library with a new key.

**Acceptance Scenarios**:

1. **Given** two devices, **When** one joins the other's library through
   iCloud, **Then** it gets its own new library and key, and edits sync both
   ways as today.
2. **Given** a backup and its recovery code, **When** the owner restores it on
   a device with no library, **Then** a new library with a new key holds the
   backup's data.
3. **Given** this device's key is missing, **When** the owner types the
   recovery code, **Then** brega explains that the code opens the iCloud copy
   or a backup, and doesn't open or change this device's library.

---

### User Story 5 - The shared checks prove it (Priority: P3)

The maintainer runs kafkade-core's shared checks against brega in CI: nothing
the owner wrote is readable at rest, no key or code shows up in files, logs
or captured output, and interrupting creation, opening, migration or saving
leaves nothing readable and nothing lost.

**Why this priority**: Phase 1 ends only when every app passes the shared
checks; it is the evidence the other stories rely on.

**Independent Test**: The shared checks run in brega's CI on made-up data
and pass; the passing run is linked from #308.

**Acceptance Scenarios**:

1. **Given** a library with made-up tasks, **When** the shared checks scan
   its files, **Then** none of the made-up text is readable.
2. **Given** the shared checks' secret scan, **When** it reads the files,
   logs and captured output of a run, **Then** it finds no key or code.

### Edge Cases

- **Two copies of brega start at once** (for example, the app and a widget
  later, or a fast relaunch): only one may create, open for change, or erase
  at a time; the other waits or reports that the library is busy.
- **The device is locked when brega launches in the background**: the key
  isn't readable yet; brega waits instead of treating the key as missing.
- **The owner changes their Face ID or passcode**: the key stays readable
  as today; if the system removes it, the library is "waiting for the key".
- **Storage is full during creation**: creation fails cleanly and leaves no
  half library; trying again later works.
- **The library's files are deleted outside brega, but the key remains**:
  brega treats the device as having no library only after checking that none
  of its files are there; the unused key is removed only when the owner
  creates, joins or restores again.
- **Restoring the device onto a new phone** carries the library's files only
  as D2 decides, and never the key.

## Requirements *(mandatory)*

### Functional Requirements

- **FR-001**: The library MUST always be encrypted. brega MUST offer no
  setting, fallback or error path that stores or opens it unencrypted.
- **FR-002**: The library's key MUST be made at random on this device when
  the library is created, MUST NOT be derived from the vault key, the
  recovery code or any other key, and MUST be kept only in this device's
  Keychain: never synced, never in iCloud Keychain, never in a file or a
  backup.
- **FR-003**: Opening the library MUST need Face ID, Touch ID or the device
  passcode, as today (R-01).
- **FR-004**: brega MUST create a library only when it has checked that none
  of the library's files exist. An interrupted creation MUST leave no library
  that looks complete, and creating again MUST work.
- **FR-005**: Opening MUST never create, reset or replace a library or delete
  a key. A missing key MUST show as "waiting for this device's key"; a key
  that doesn't match, damaged or unencrypted files, and a library from a newer
  brega MUST each be refused with a plain explanation, leaving every file and
  key as it was.
- **FR-006**: brega MUST record, when it creates a library, a check of which
  key belongs to it, and compare it when opening. The check MUST only help
  explain a refusal; a mismatch or a missing check MUST never lead to
  creating, resetting or replacing anything.
- **FR-007**: Erasing this device's library MUST happen only after the owner
  confirms it. It MUST remove this device's library and its keys on this
  device, and MUST NOT touch iCloud data or other devices.
- **FR-008**: brega MUST NOT open, import or convert a vault from an earlier
  build; it MUST handle one as D1 decides.
- **FR-009**: The library's files MUST be protected by the system while the
  device hasn't been unlocked since starting up (iPhone), and the
  database's temporary storage MUST stay in memory, never in temporary files.
- **FR-010**: The library's files MUST be in or out of device backups (iCloud
  device backup, Time Machine) as D2 decides.
- **FR-011**: Until their phases land, the current sync, iCloud join, backup
  and recovery code MUST keep working with the new library. Joining from
  iCloud or restoring a backup MUST make a new library with a new key on that
  device. The recovery code MUST NOT open this device's library directly.
- **FR-012**: brega MUST let only one process at a time create, open for
  change, migrate or erase the library; another MUST wait or say the library
  is busy.
- **FR-013**: Errors, logs and debug output MUST never include a key, the
  recovery code, or the owner's content.
- **FR-014**: brega MUST run kafkade-core's shared checks (readable content at
  rest, secrets in files and logs, interruption, nothing readable after an
  interruption) in its CI on made-up data, and #308 MUST link a passing run.
- **FR-015**: brega MUST take the shared code from one kafkade-core release,
  the same version for its Rust and Swift parts, with the exact versions
  recorded.
- **FR-016**: Anything brega would need as a special case in the shared code
  MUST be reported to kafkade-core, not worked around in brega (the stop and
  check rule).
- **FR-017**: brega's own code for deriving the library's key and opening the
  library MUST no longer be used by the app. The dormant crates MUST keep
  compiling.
- **FR-018**: Every journey that works today MUST keep working, and lists and
  actions MUST stay under 100 ms on the fixture vault (N-07).

### Key Entities

- **Library**: this device's encrypted store of the owner's tasks, habits,
  focus sessions, time and their sync history. One per device.
- **Library key**: 32 random bytes made on this device for one library, kept
  only in this device's Keychain behind Face ID, Touch ID or the passcode.
- **Key check**: a small record beside the library that says which key it
  expects; it helps explain a refusal and authorizes nothing.
- **Vault key and recovery code (until Phases 2 and 3)**: today's keys for
  sync, iCloud join and backups. They stay for those uses and no longer open
  the library.
- **Earlier-build vault**: a vault package in the old format, left on a test
  device by an earlier build.

## Success Criteria *(mandatory)*

### Measurable Outcomes

- **SC-001**: On a fresh iPhone and a fresh Mac, creating a library, adding a
  task, relaunching and unlocking works on the first try, and the task is
  there.
- **SC-002**: In each refusal case (missing key, wrong key, damaged files,
  unencrypted files, newer version, earlier-build vault, interrupted
  creation), 0 files change and 0 keys are removed until the owner confirms
  an erase.
- **SC-003**: The shared checks pass in brega's CI, and none of the made-up
  text or keys is found at rest or in logs.
- **SC-004**: Every existing app, UI, sync and backup test passes, changed
  only where a joined or restored device now gets a new library and key.
- **SC-005**: Lists and actions stay under 100 ms with 5,000 tasks and
  50,000 events on the Mac, as measured today.

## Assumptions

- kafkade-core's Phase 1 stop and check (kafkade/kafkade-core#25) passes
  before this is planned in detail; the plan uses the release that follows it
  (`v0.4.0` or later).
- The Standard key policy applies: no password or passphrase for the library
  key. The shared 30-character recovery code comes with sync, in Phase 3.
  Until then, brega keeps showing today's code when a library is created,
  because today's iCloud join and backups need it (ADR-025 D-11). How the code
  is held in memory meets spec 002.
- Face ID, Touch ID and the passcode for daily unlock stay, as R-01 asks and
  ADR-025 keeps; the shared Keychain module supports them.
- brega's numbered schema migrations keep running, now through the shared
  store's migration steps; their content doesn't change.
- No real data exists (ADR-025 D-10), so nothing is migrated from v3 vaults.
- The plan decides the library's file name and location, and how today's
  vault key is kept for sync and backups until Phases 2 and 3, without adding
  to formats ADR-025 replaces.

## Traceability *(mandatory)*

- **Release requirements**: R-01 (creation and unlock: always encrypted,
  random device-only key, shared safe opening, never create or reset on a
  missing key), N-02 (encryption at rest with a random device-only key and
  file protection), N-03 (shared format). R-07 and R-08 keep their current
  implementation until Phases 3 and 2 (ADR-025 D-11). N-07 must hold.
- **Issue**: #308 (sub-issue of kafkade/kafkade-core#26)
- **Related ADRs**:
  [ADR-025](../../docs/adr/ADR-025-shared-kafkade-vault-format.md) (D-01,
  D-10, D-11, "Kept"),
  [ADR-022](../../docs/adr/ADR-022-vault-format-v3.md) (§1 and §2, replaced
  here; §5 and §8 kept),
  [ADR-021](../../docs/adr/ADR-021-iphone-mac-first-product-direction.md).
  kafkade-core's
  [design](https://github.com/kafkade/kafkade-core/blob/main/docs/design.md),
  [vault format](https://github.com/kafkade/kafkade-core/blob/main/docs/vault-format.md)
  and [conventions](https://github.com/kafkade/kafkade-core/blob/main/docs/conventions.md).
  [Spec 002](../002-recovery-code-zeroize/spec.md) for the recovery code in
  memory.

## Current behavior and evidence *(mandatory)*

| Surface | Current behavior | Source |
| --- | --- | --- |
| Vault package | A `.bregavault` folder with a readable `header` (identity, versions, wrapped key slots) and an encrypted `vault.db`; format v3 | `crates/brega-storage/src/vault.rs`; `crates/brega-core/src/vault/header.rs` (`FORMAT_VERSION = 3`) |
| Database key | Derived from the vault key with HKDF and the vault id (`brega/v3/sqlcipher`) | `crates/brega-storage/src/vault.rs` |
| Unlock | By the vault key (Keychain), the recovery code (recovery slot), or a password slot (dormant CLI) | `crates/brega-storage/src/vault.rs` (`Unlock`) |
| App lifecycle API | `create_vault`, `open_vault_with_key`, `recover_vault`, `vault_info` (storage and keys); `join_vault_with_*`, `seal_icloud_*`, `adopt_header`, `vault_tag` (sync); `restore_backup*`, `create_backup` (backups) | `crates/brega-uniffi/src/lifecycle.rs`, `backup.rs` |
| Key storage | Two copies of the vault key: device-only with Face ID / user presence, and a synchronizable iCloud Keychain item | `apps/brega/Sources/Brega/Core/VaultKeyStore.swift` |
| App phases | Welcome, locked, recover (by code), unlocked; iCloud is checked on welcome | `apps/brega/Sources/Brega/Core/AppState.swift` |
| Location | `Application Support/brega/brega.bregavault` | `apps/brega/Sources/Brega/Core/VaultLocation.swift` |
| File protection | ADR-025 keeps `CompleteUntilFirstUserAuthentication`, but no code in the app sets it (unverified at run time) | `docs/adr/ADR-025-shared-kafkade-vault-format.md` ("Kept"); search of `apps/brega/Sources` |
| Shared code | Not used yet; `deny.toml` already allows the kafkade-core Git source by tag | `Cargo.toml`, `deny.toml`, `bindings/swift/Package.swift` |
| Tests | Rust `vault_v3.rs` and `brega-uniffi` lifecycle tests; Swift `UnlockFlowTests`, `JoinTests`, `BackupTests`, `KeychainVaultKeyStoreTests` | `crates/brega-storage/tests/vault_v3.rs`, `crates/brega-uniffi/src/lib.rs`, `apps/brega/Tests/BregaTests/` |

## Data, security, and recovery *(mandatory)*

- **Persisted data and migrations**: The library moves to kafkade-core's
  shared store, with a random device-only key and a key check beside it.
  Format version 0 until kafkade-core's Phase 4. v3 vaults aren't migrated or
  imported (ADR-025 D-10; D1 here). brega's schema migrations keep running
  inside the new library.
- **Encryption, keys, and secrets**: Always encrypted; the library key is
  random, made and kept only on this device, behind Face ID, Touch ID or the
  passcode. No plaintext fallback. Until Phases 2 and 3, today's vault key and
  recovery code remain for sync, iCloud join and backups, and no longer open
  the library. Errors and logs carry no key, code or content.
- **Interruption and recovery**: Creation is safe to interrupt and repeat.
  Opening never creates, resets or replaces. A missing key waits; other
  failures are refused and explained. The owner recovers by erasing this
  device's library after confirming, then joining from iCloud or restoring
  a backup, which makes a new library with a new key.
- **Privacy**: The shared checks scan files, logs and captured output for
  content and secrets. Library files are protected by the system and kept in
  or out of device backups as D2 decides.

## Out of scope

- The shared backup file and restoring beside the current library
  (kafkade-core Phase 2; ADR-025 D-06).
- The shared sealed iCloud records, the shared 30-character recovery code,
  the sync key and joining by QR code (kafkade-core Phase 3; ADR-025 D-02 to
  D-05, D-09).
- The Protected key policy and any password for the library.
- Changing the dormant CLI, server or apps, beyond keeping them compiling.
- Any new feature for the owner beyond the messages and the erase described
  here.

## Decisions

### D1: What brega does with a vault from an earlier build

A test device may hold a v3 vault package at the old location. ADR-025 D-10
says it isn't migrated or imported.

- **Options**:
  - A: Refuse it, untouched, and say so: "This vault was made by an earlier
    test build and can't be opened. Erase it to start over; you can bring
    your data back from iCloud or a backup." Erasing needs confirmation and
    removes the old package and its keys on this device. The same screen and
    erase as User Story 2.
  - B: Ignore it: leave the old package where it is and create the new
    library beside it, as if the device were new. Nothing to confirm, but the
    old encrypted files and keys stay on the device indefinitely.
- **Recommendation**: A. It never leaves unexplained data behind, and it
  reuses the refusal and erase that User Story 2 needs anyway.
- **Status**: Decided 2026-12-31: A (maintainer)

### D2: Whether the library is left out of device backups

The library key never leaves this device. An iCloud device backup or Time
Machine copy of the library can't be opened on a restored or new device
without it.

- **Options**:
  - A: Leave the library's files out of device backups. A device restored
    from a backup starts at the welcome screen and brings the data back from
    iCloud or a brega backup.
  - B: Keep them in device backups. A restored device finds the library but
    not its key, shows "waiting for this device's key", and the owner erases
    and starts over; the files take space in the backup and help nobody.
- **Recommendation**: A. The files are useless without the key, and leaving
  them out avoids sending every restored device through a refusal and an
  erase.
- **Status**: Decided 2026-12-31: A (maintainer)

## Approval

| Date | Gate | Decision |
| --- | --- | --- |
| 2026-12-31 | Spec | Accepted by the maintainer, with D1: A and D2: A. Planning starts now against kafkade-core `v0.4.0`, to be rechecked against the release that follows kafkade-core's stop and check (#25) |
