# Implementation Plan: Adopt kafkade-core's shared store and keys (Phase 1)

**Branch**: `003-shared-store-keys` | **Date**: 2026-12-31 | **Spec**: [spec.md](spec.md)

**Input**: Feature specification from `specs/003-shared-store-keys/spec.md`
(accepted 2026-12-31, D1: A, D2: A)

## Summary

brega's library moves from its own v3 vault package, keyed from the vault
key, to kafkade-core's shared store, keyed by a random key made on this device
and kept only in its Keychain behind Face ID. A new `library` module in
`brega-storage` wraps the shared store's inspect, create and open, with its
lease and key check, and maps its refusals to one message each. Until backups
and sync move in Phases 2 and 3, today's vault key and header live inside the
encrypted library (two `vault_meta` rows), so sync, joining, backups and the
recovery code keep working unchanged in format. Joining or restoring makes a
new library with a new key; the code no longer opens this device's library
directly. The app gains a library key store on `KafkadeKeychain`, file
protection and backup exclusion through `KafkadeProtection`, and waiting,
refusal and erase screens. kafkade-core's shared checks run in CI. Three pull
requests ([research.md](research.md) R13), and a fourth for the erase once
kafkade-core ships its shared folder removal (Revision 2).

This plan is written against kafkade-core `v0.4.0`. Before implementing, it is
rechecked against the release that follows kafkade-core's stop and check (#25);
any change goes in Revisions.

## Technical Context

**Language/Version**: Rust 1.95.0 (pinned); Swift 5 mode, Xcode 26

**Primary Dependencies**: kafkade-core `v0.4.0`: `kafkade-crypt`,
`kafkade-store` (`sqlcipher`), `kafkade-testkit` (tests); `KafkadeKit`
0.4.0: `KafkadeKeychain`, `KafkadeProtection`, `KafkadeTestSupport` (tests);
rusqlite 0.44 with `bundled-sqlcipher`, default features off; UniFFI 0.33

**Storage**: SQLCipher 4 through the shared store; one library per device
under `Application Support/brega/libraries/<id>/` ([data-model.md](data-model.md))

**Testing**: `cargo test` (unit tests, `brega-storage` integration tests
including the shared checks and `sync_substrate`); `swift test` in
`bindings/swift`; XCTest and XCUITest in `apps/brega`

**Target Platform**: iOS 26 and macOS 26 (`apps/brega`); the Rust crates on
Linux for CI (OpenSSL provider)

**Project Type**: Rust core with a UniFFI facade and a SwiftUI app

**Performance Goals**: N-07: lists and actions under 100 ms on 5,000 tasks
and 50,000 events

**Constraints**: No plaintext fallback; opening never creates, resets or
replaces; the library key never leaves the device; no new saved formats and
no additions to those ADR-025 replaces; dormant crates keep compiling;
running outside tests needs a signing team (R7)

**Scale/Scope**: About 15 Rust functions in `brega-storage` and
`brega-uniffi`, a new library module, a Swift key store, 3 app screens, about
20 new tests, 3 docs

## Constitution Check

*GATE: Must pass before Phase 0 research. Re-check after Phase 1 design.*

| Principle | Status | Notes |
| --- | --- | --- |
| I. AGENTS.md governs | Pass | Followed throughout |
| II. Product truth and scope | Pass | R-01, N-02, N-03 met; R-07, R-08 kept on current code (ADR-025 D-11) |
| III. Approval gates | Pass | Spec accepted 2026-12-31. This plan waits for approval; implementation for separate authorization and for kafkade-core#25 (cleared for `v0.4.0` on 2027-01-01, Revision 2) |
| IV. Evidence over claims | Pass | Every FR and SC has a check below; device checks marked for the maintainer |
| V. Git and tracker boundaries | Pass | Nothing committed; issues untouched |
| VI. Specs are not releases | Pass | Changelog entries only |
| Invariant 1: zero I/O in brega-core | Pass | The library module is in `brega-storage` |
| Invariant 2: client-side encryption; never write keys to disk or logs | Pass | The aim; keys only in the Keychain and inside the encrypted library |
| Invariant 2: don't extend formats ADR-025 replaces; no carry-over paths | Pass | Backups keep `BREGABKP` byte for byte (R10); the interim rows reuse `vault_meta`; v3 vaults are refused, not read (D1) |
| Invariant 3: additive numbered migrations | Pass | Same files, one step each, through the shared runner (R5) |
| Invariant 4: sync is a state diff; mixed versions | Pass | Sync code and formats unchanged; VK and `vault_id` read from `vault_meta` |
| Invariant 5: timestamps | Pass | Untouched |
| Invariant 6: field merge | Pass | Untouched |
| Conventions: UniFFI | Justified | `create_vault`, `open_vault_with_key` and `recover_vault` leave the app surface (kept for the dormant CLI); see Complexity Tracking |
| Conventions: errors and secrets | Pass | Refusals carry no key, code or content; spec 002's rules for keys leaving Rust |

Re-check after Phase 1: no change.

## Project Structure

### Documentation (this feature)

```text
specs/003-shared-store-keys/
├── spec.md
├── plan.md                       # this file
├── research.md                   # R1–R13
├── data-model.md                 # files, keys, interim rows, app states
├── quickstart.md
├── contracts/
│   └── ffi-library.md            # UniFFI API, refusals, app surface
├── checklists/
│   └── requirements.md
└── tasks.md                      # /speckit-tasks, not yet
```

### Source Code (repository root)

```text
Cargo.toml                                   # kafkade-* pins, rusqlite default features off (R1)
crates/brega-storage/
├── src/library.rs                           # new: shared store wrapper, lease, refusals (R4)
├── src/library/interim.rs                   # new: VK and header in vault_meta (R3)
├── src/library/migrations.rs                # new: brega's MigrationSet (R5)
├── src/backup.rs                            # re-keyed snapshot; restore into a new library (R10)
├── src/vault.rs                             # unchanged, for the dormant crates (R12)
└── tests/library.rs, tests/shared_checks.rs # new (R4, R11)
crates/brega-uniffi/src/lifecycle.rs, backup.rs, workspace.rs, sync_transport.rs
bindings/swift/Sources/BregaSwift/BregaWorkspace.swift
apps/brega/
├── project.yml                              # KafkadeKit, Info.plist key, entitlement (R7)
├── Sources/Brega/Core/LibraryKeyStore.swift # new (R7)
├── Sources/Brega/Core/LibraryLocation.swift # replaces VaultLocation (R2)
├── Sources/Brega/Core/AppState.swift        # phases, erase (R9)
├── Sources/Brega/Navigation/VaultSetupView.swift, LibraryRefusalView.swift (new)
└── Tests/BregaTests, Tests/BregaUITests
docs/adr/ADR-022-vault-format-v3.md, ADR-025-shared-kafkade-vault-format.md, docs/release-v1.md
```

**Structure Decision**: New code beside the old: `library` in `brega-storage`
for the app, `vault` kept for the dormant crates.

## Complexity Tracking

| Violation | Why Needed | Simpler Alternative Rejected Because |
| --- | --- | --- |
| UniFFI functions removed from the app surface (`create_vault`, `open_vault_with_key`, `recover_vault`), not just added | The library is opened differently (a device key, a library folder), and the code no longer opens it | Keeping them would leave a second, unsafe way to open or create a library; the dormant CLI keeps the Rust functions it uses |
| An interim adapter (VK and header in `vault_meta`) that Phases 2 and 3 remove | ADR-025 D-11 keeps today's sync and backups until their phases | Dropping sync and backups meanwhile breaks R-07 and R-08; a header file and a second Keychain item would keep more of the old format alive |

## Architecture decisions

- None new. The choices are ADR-025's (D-01, D-10, D-11) and this feature's
  D1 and D2; local trade-offs are in [research.md](research.md). ADR-022 and
  ADR-025 get notes when this lands (task).

## Data, security, and recovery design *(mandatory)*

- **Migrations and compatibility**: A new library format (the shared store's,
  version 0 until kafkade-core's Phase 4). v3 vaults aren't read, converted or
  imported; an old package is refused and erased only when the owner confirms
  (D1). `BREGABKP` backups, the sync feed and sealed iCloud headers keep their
  formats byte for byte. brega's migrations are the same SQL, one step each.
  Mixed versions: a device on an older build and one on this build still sync,
  since the feed's format and keys are unchanged.
- **Failure and interruption handling**: Create runs under an exclusive lease,
  builds under a temporary name and publishes in one step; the pointer is
  written only after. On launch, a saved key without a pointer is reused only
  if an inspection finds none of the library's files. Open holds a shared
  lease and never creates; every refusal leaves files, keys and the pointer as
  they were. Erase takes the exclusive lease and removes the library before the
  pointer and the Keychain item, so an interrupted erase leaves at worst a
  pointer to a missing library, which shows as no library after inspection.
  The pointer sits outside the library folder, so device backups keep it; a
  pointer whose folder inspects as empty is removed on launch, so a device
  restored from a backup starts at welcome (D2). With no pointer, a saved key
  whose folder holds a complete library gets its pointer written.
  Restore and join build a new library the same way and switch the pointer
  last.
- **Security boundaries**: The library key is generated in Rust, returned
  directly, stored by Swift in a device-only Keychain item behind Face ID, and
  sent back to Rust, which wraps it on arrival. VK and the header are readable
  only inside the open library. The iCloud Keychain copy of VK stays for
  joining (Phase 3's current code). Errors carry no key, code or content.
- **Unchanged guarantees**: Domain data and schema; sync merge rules; the
  sync feed and iCloud records; the backup format; how the recovery code is
  made, shown and confirmed; N-07.

## Verification *(mandatory)*

| Criterion | Command or procedure | Result | Evidence |
| --- | --- | --- | --- |
| FR-001 | Shared checks C1 (`cargo test -p brega-storage --test shared_checks`); a library test that opening refuses an unencrypted file (`NotEncrypted`) | Passed | `cargo test -p brega-storage --test shared_checks` (C1) and `--test library` (`unencrypted_files_are_refused_and_nothing_changes`); CI Test on #324 and #325 |
| FR-002 | Library tests: key generated in Rust, never written to any file (C2 scan); Swift test: the item is device-only, not synchronizable | Passed | `library::new_key` in Rust, saved by `LibraryKeyStore` (`testTheLibraryKeyIsThisDeviceOnlyAndNeedsUserPresence`); C2 finds no key in any file or log |
| FR-003 | App test: unlock reads the key with user presence; UI test and device check: Face ID | Partly passed | App tests read the key with user presence (`.userPresence` item); Face ID on hardware is T049 (blocked: needs the maintainer's devices) |
| FR-004 | Library tests: create refuses when any library file exists; interrupted create (C3) leaves only leftovers and creating again works | Passed | `creating_refuses_when_any_library_file_is_there_and_changes_nothing`, `an_interrupted_creation_leaves_only_leftovers_and_creating_again_works`, C3 `c3_c4_an_interrupted_create`; the gap inside `create` is kafkade/kafkade-core#71 |
| FR-005 | Library tests, one per refusal; app tests: waiting for the key and each refusal leave files, keys and pointer unchanged | Passed | One Rust test per refusal and `UnlockFlowTests` (missing key, another key, damage, busy), each hashing every file before and after |
| FR-006 | Library tests: key check written on create; a mismatch opens or refuses per the table, never creates | Passed | `a_library_round_trips_with_its_key_and_keeps_the_vault_key_inside` (key check written); `another_key_is_refused_and_nothing_changes` |
| FR-007 | Phase 10 (Revision 2). App test: erase needs confirmation, removes library, pointer and `database.*` items, leaves the synced VK item; UI test for the confirmation | Passed | `erasing_removes_the_library_and_its_folder_and_creating_again_works`, `an_open_library_is_busy_and_not_erased`; app `testErasingALibraryWaitingForItsKeyStartsOverAndKeepsTheSyncedKey`, `testErasingARefusedLibraryRemovesItAndItsKey`, `testABusyLibraryOffersNoErase`; UI `testErasingNeedsConfirmationThenStartsOver` (Revision 5) |
| FR-008 | App test: an old package shows `earlierBuild`, is untouched, and is removed only by a confirmed erase | Passed | Refused and left alone (`testAnEarlierBuildsVaultIsRefusedAndLeftAlone`), erased only when confirmed (`testErasingAnEarlierBuildsVaultRemovesOnlyItAndItsDeviceCopies`, `erasing_an_earlier_builds_vault_removes_only_it`) |
| FR-009 | Library test: `temp_store` is memory; app test with `FileProtector.inspect` on the iOS simulator; device check of the class | Partly passed | `temp_store` is 2; the class is applied by `LibraryLocation.protect`, but the Simulator reads classes back as nil, so the class check is T049 |
| FR-010 | App test: the folder is excluded from backups; device check after restoring the iPhone | Passed | `testTheLibraryFolderIsLeftOutOfDeviceBackups` (macOS and iOS 26.5); restoring an iPhone from its backup is T049 |
| FR-011 | `sync_substrate`, `sync_transport` and UniFFI join and backup tests on the new library; app `JoinTests`, `BackupTests` | Passed | `sync_transport` (20) on libraries, UniFFI join and restore tests, app `JoinTests` and `BackupTests`; restoring a backup with linked rows fixed in PR 3 (`a_backup_with_related_rows_restores_into_a_library`) |
| FR-012 | Library test: a second process opening the same library gets `Busy` after the lease's wait; app test shows the busy message | Passed | `an_open_library_holds_its_lease_so_a_second_open_is_busy`; app `testALibraryInUseIsBusy` |
| FR-013 | Shared checks C2 over captured errors and logs | Passed | C2 (`c1_c2_nothing_readable_and_no_secret_at_rest_or_in_text`) over errors, debug output and a TRACE log |
| FR-014 | CI run of `shared_checks` linked from #308 | Passed | CI Test (ubuntu-latest) on #324 (run 53196896689) and #325 (run 53218664531), linked from #308 |
| FR-015 | `Cargo.toml`'s tag and `project.yml`'s `exact:` name the same release; `Cargo.lock` committed (the generated Xcode project and its `Package.resolved` aren't); `cargo deny check sources` | Passed | `Cargo.toml` tag `v0.4.0` and `project.yml` `exactVersion: 0.4.0`; `Cargo.lock` committed; `cargo deny check` sources ok |
| FR-016 | Findings list in the PR and, if any, issues in kafkade-core | Passed | kafkade/kafkade-core#71 and kafkade/kafkade-core#72 |
| FR-017 | The app calls no `vault::` function (search); `cargo clippy --workspace` builds the dormant crates | Passed | The UniFFI exports list no v3 lifecycle function, and the app calls none (T043); workspace clippy builds the dormant crates |
| FR-018 | All test suites; `perf_baseline` and Mac `DeviceTimingTests` | Passed | All suites (T042, T044); `perf_baseline` and Mac `DeviceTimingTests` under 100 ms (T045) |
| SC-001 | Quickstart §4.1 on iPhone; the same on a Mac | Blocked | Quickstart §4.1 on a signed build: needs the maintainer's iPhone and Mac (T049) |
| SC-002 | FR-005, FR-007 and FR-008's tests | Passed | Every refusal changes no file or key (FR-005, FR-008) until the confirmed erase (FR-007) |
| SC-003 | FR-014 | Passed | FR-014 |
| SC-004 | All test suites, with changes only for new-library joins and restores | Passed | Every suite passes, changed only for libraries (#324, #325) |
| SC-005 | Quickstart §5 | Passed | Quickstart §5: `perf_baseline` and Mac `DeviceTimingTests`, 2027-01-01 (`docs/perf-a11y-baseline.md`) |

## Revisions

- 2027-01-01, Revision 1, from `/speckit-analyze` (accepted by the maintainer 2027-01-01): the
  launch decision checks `library_status` before trusting the pointer. The
  pointer lives outside the library folder and stays in device backups, so
  without this a restored iPhone would show "waiting for this device's key"
  instead of the welcome screen D2: A promises; the same check covers files
  deleted outside brega and the shared store's `NotFound`. With no pointer, a
  listed key whose folder inspects as `Present` gets its pointer written
  (creation finished before the app was killed). Erasing an earlier build
  removes this device's `device:*` vault key items by listing them, without
  reading the old header. `AlreadyExists` maps to `CantWrite`; `Busy` offers
  only Try Again. Updated: research.md R6 and R9, data-model.md, the contract,
  and tasks T007, T012, T015, T017, T019, T020, T023, T024, T026, T027, T028,
  T031, T037. FR-015's check no longer expects a committed `Package.resolved`.

- 2027-01-01, Revision 2 (decided by the maintainer): brega adopts `v0.4.0`
  on the maintainer's stop and check on kafkade/kafkade-core#25 (2027-01-01),
  which clears the gate for the remaining apps as long as none removes a
  library folder itself before the shared removal (item 1) ships. So:
  - The gate (T001) is that comment and `v0.4.0` still being the latest
    release, not the issue closing.
  - Erasing this device's library, erasing an earlier build's vault, and
    removing abandoned folders wait for the release with item 1 (tasks
    Phase 10, PR 4). Until then the waiting and refusal screens offer only
    Try Again; FR-007 and the erase halves of FR-008 and SC-002 are verified
    in Phase 10. On a test device, an earlier build's vault is removed by
    hand (quickstart §4).
  - The library holds an exclusive lease while open, not a shared one
    (#25 item 3), and every lease is taken with a 5-second wait (#25 item 4).
    Updated: research.md R4 and R9, the contract, data-model.md, quickstart.md,
    and tasks T001, T006, T011, T013, T024–T031, plus Phase 10 (T050–T057).
- 2027-01-01, Revision 3, from implementing PR 1 (accepted by the
  maintainer 2027-01-01):
  - **Backup copy (R10, T035).** A library's backup snapshot is written with
    `ATTACH … KEY` under `HKDF(VK, vault_id, "brega/v3/sqlcipher")` and
    `sqlcipher_export`, with `user_version` copied, so the `BREGABKP` archive
    is unchanged and today's v3 restore reads it. The shared store opens its
    connection without `SQLITE_OPEN_CREATE`, so the destination file is
    created first. Restoring into a library stages the snapshot, migrates it
    with the v3 runner, creates a new library holding the backup's vault key
    and header, copies every table in one transaction (`DELETE`, then
    `INSERT … SELECT *`, the schemas being the same migrations), rewrites the
    interim rows, reopens, and gives the clone its own identity.
  - **A stop inside create.** The shared store publishes the library before
    brega writes its interim rows and device in one transaction right after.
    A crash between the two leaves a library that opens as `Damaged`; the
    erase that clears it is Phase 10. No test point reaches inside the call.
  - **FFI names.** A missing library surfaces as `BregaError::VaultNotFound`;
    the status with nothing there is `BregaLibraryStatus::Absent` (Swift's
    `.none` would clash with `Optional`); the restores are
    `restore_library_backup` and `restore_library_backup_with_key`; joins
    take `folder, key, sealed header, secret, label`. `create_library`
    returns the vault key for the synced iCloud Keychain item only.
  - **Tests.** The transport scenarios in `sync_transport.rs` now run on
    libraries; `sync_substrate.rs` stays on v3 for the dormant CLI. A hidden
    `library::create_at_step` lets the shared checks open, and so migrate, a
    library an earlier build made.
- 2027-01-01, Revision 4, from implementing PR 2 (accepted by the
  maintainer 2027-01-01):
  - **No adopting a key without a pointer.** A join stopped after its library
    was made but before the pointer moved looks the same as a create stopped
    there: a key with a complete library and no pointer. Adopting it could make
    a half-joined library this device's, so launch never does: no pointer means
    welcome, and such folders wait for Phase 10's clean-up (T055). A pointer
    to a folder with only leftovers is treated like one with nothing (both
    have no database).
  - **Keychain access group.** No `keychain-access-groups` entitlement: a
    signed app's application identifier, `$(AppIdentifierPrefix)com.kafkade.brega`,
    is already one of its access groups. An unsigned build has no prefix, so
    the app shows that it can't keep the key (research R7).
  - **FFI surface.** Besides `create_vault`, `open_vault_with_key` and
    `recover_vault`, the v3 `join_vault_with_key`/`_with_code`,
    `restore_backup`/`_with_key` and `vault_info` left the Swift-facing API,
    replaced by their library forms, so the app has no way to make a v3
    vault. The `brega-storage` functions stay for the dormant crates.
  - **Replacing the vault from iCloud (D4)** joins a new library and moves the
    pointer once it has pulled everything; the library it replaces stays on
    disk, with its key, until the erase (Phase 10).
  - **Screens.** Until Phase 10 the refusal and waiting screens offer Try
    Again only; closing an unconfirmed new library's workspace on lock lets
    go of its lease.
- 2027-01-01, Revision 5, from kafkade-core `v0.4.1` (the maintainer asked to
  adopt it in PR 3): `v0.4.1` adds `kafkade_store::remove` (kafkade-core spec
  013), which removes a library under its lease, the database first and the
  lease's file last, then the folder if empty; a stop part way leaves nothing
  that opens, and removing again finishes. It breaks nothing, so brega pins
  `v0.4.1` (Rust and KafkadeKit) and tasks Phase 10 (T050–T057) lands in
  PR 3: `library::erase` over `remove`, `library::erase_earlier_build` (the
  old package folder, never through a link), the FFI and Swift wrappers, the
  confirmed erase on the waiting and refusal screens (not `Busy`), and the
  clean-up of folders an interrupted creation left. Erasing removes the
  library, then the pointer, then this device's `database.*` items; never
  the synced vault key. An earlier build's erase also deletes its `device:*`
  vault-key items, found by listing them.

## Approval

| Date | Gate | Decision |
| --- | --- | --- |
| 2027-01-01 | Plan | Approved by the maintainer, including the signing-team requirement (R7), the UniFFI functions removed from the app surface, and the interim adapter (Complexity Tracking). Implementation not yet authorized; it also waits for kafkade-core#25 (still open on 2027-01-01; `v0.4.0` is still the latest release) |
| 2027-01-01 | Plan Revision 2 | The maintainer chose to start on `v0.4.0` with the erase and folder removal deferred until kafkade-core#25 item 1 ships, and to hold an exclusive lease while open with a wait on every lease. Implementation not yet authorized |
| 2027-01-01 | Plan Revisions 1 and 3 | Accepted by the maintainer. PR 1 merged as #324; PR 2 starts |
| 2027-01-01 | Plan Revision 4 | Accepted by the maintainer |
| 2027-01-01 | Plan Revision 5 | The maintainer asked to adopt kafkade-core `v0.4.1` and land the erase in PR 3 |
