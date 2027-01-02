---

description: "Tasks for spec 003: adopt kafkade-core's shared store and keys (Phase 1)"
---

# Tasks: Adopt kafkade-core's shared store and keys (Phase 1)

**Input**: Design documents from `specs/003-shared-store-keys/`

**Prerequisites**: [plan.md](plan.md) (approved 2027-01-01), [spec.md](spec.md) (accepted 2026-12-31, D1: A, D2: A), [research.md](research.md), [data-model.md](data-model.md), [contracts/ffi-library.md](contracts/ffi-library.md), [quickstart.md](quickstart.md)

**Tests**: Included. The plan's Verification table names a test for each requirement.

**Gate**: Don't start T002 until T001 passes. The maintainer's stop and check on kafkade/kafkade-core#25 (2027-01-01) cleared `v0.4.0`, on condition that brega doesn't remove a library folder itself before the shared removal (#25 item 1) ships; that work is Phase 10 (plan Revision 2).

**Organization**: Grouped by user story. Pull requests (research R13): **PR 1** (Rust) is T001, T002, T004, Phase 2, and every task marked `[PR1]`; **PR 2** (Swift and the app) is every task marked `[PR2]`, including T003; **PR 3** is Phase 8's evidence and docs; **PR 4** is Phase 10, the erase and folder removal, on the release that adds #25 item 1. PR 1 keeps the app's current API, so `main` stays green until PR 2 switches the app.

## Format: `[ID] [P?] [Story] Description`

- **[P]**: Can run in parallel (different files, no dependencies)
- **[Story]**: Which user story this task belongs to (US1–US5)

## Phase 1: Setup

- [X] T001 Reread kafkade/kafkade-core#25 and find kafkade-core's latest release. If a comment after the 2027-01-01 stop and check withdraws `v0.4.0`, stop. If a release newer than `v0.4.0` exists, read its changelog, add a Revision to `specs/003-shared-store-keys/plan.md` with what changes for this plan (and whether it adds the shared folder removal, which brings Phase 10 forward), and use that release in T002 and T003 (verified 2027-01-01: the last comment on kafkade/kafkade-core#25 is the stop and check clearing `v0.4.0`; `v0.4.0` is still the latest release)
- [X] T002 [PR1] In `Cargo.toml` `[workspace.dependencies]`, add `kafkade-crypt` and `kafkade-store` (feature `sqlcipher`) from `https://github.com/kafkade/kafkade-core` at the T001 tag, and set `rusqlite` to `default-features = false` keeping `bundled-sqlcipher`, `blob`, `uuid`, `time` (research R1); in `crates/brega-storage/Cargo.toml` depend on both, and add `kafkade-testkit` and `kafkade-store` (`test-support`) as dev-dependencies; run `cargo build --all-features`, `cargo clippy --workspace --all-targets --all-features -- -D warnings` and `cargo deny --all-features check` (verified: `cargo build`, `cargo clippy --all-targets --all-features -- -D warnings`; workspace clippy and `cargo deny` in T042)
- [X] T003 [P] [PR2] In `apps/brega/project.yml`, add the `KafkadeKit` package (`exact` T001's version) with `KafkadeKeychain` and `KafkadeProtection` for the `Brega` target and `KafkadeTestSupport` for `BregaTests`; add the Info.plist key `BregaKeychainAccessGroup` = `$(AppIdentifierPrefix)com.kafkade.brega` and, when `BREGA_DEVELOPMENT_TEAM` is set, the `keychain-access-groups` entitlement with the same value (research R7). The generated project isn't committed, so the exact version in `project.yml` is the record (FR-015); note that in the plan's Revisions (verified: `xcodegen generate` and `xcodebuild build`; KafkadeKit `exactVersion: 0.4.0`, `KafkadeTestSupport` in `BregaTests`, `BregaKeychainAccessGroup` in `Brega-Info.plist` and `Brega-iCloud-Info.plist`. No `keychain-access-groups` entitlement: a signed app's own application identifier is already one of its groups (plan Revision 4))
- [X] T004 Record the baseline on this line: `cargo test --all-features` count, `(cd bindings/swift && swift test)` count, macOS app test count (verified: baseline before any change: `cargo test --all-features` 488 passed, 0 failed, 1 ignored; Swift and app counts recorded with PR 2)

---

## Phase 2: Foundational (Rust library module)

**Purpose**: The library module every story uses. **Blocks all stories.**

- [X] T005 [PR1] Create `crates/brega-storage/src/library/migrations.rs`: brega's `MigrationSet` from the same numbered SQL files as `migrations.rs`, one step each, in order, so the step equals brega's last migration number (data-model.md `Library.schema step`), plus the post-migration hook that does the sync bookkeeping `migrations.rs` does before newer migrations (research R5). Keep `migrations.rs` for v3 vaults (verified: `cargo test -p brega-storage --lib library` (the set equals `migrations::ALL`, one step each))
- [X] T006 [PR1] Create `crates/brega-storage/src/library.rs` (module `library`, exported from `lib.rs`): the folder layout and pointer-free paths for one library (data-model.md `Library.path`, `Library.app_id`), `AppId` `brega`, `Provider::CommonCrypto` on Apple and `OpenSsl` elsewhere, exclusive lease around inspect, create, repair and erase, an exclusive lease held with the open library (one process at a time, #25 item 3), every lease taken with a 5-second wait, never without one (#25 item 4), busy timeout after opening, and `Repair::AllowIfKeyCheckMatches` (research R4) (verified: `cargo test -p brega-storage --test library`)
- [X] T007 [PR1] In `crates/brega-storage/src/library.rs`, define `Refusal` (`WrongKey`, `Damaged`, `WrongKeyOrDamaged`, `NotEncrypted`, `NewerVersion`, `EarlierBuild`, `Busy`, `CantWrite`) and map the shared store's `OpenError`, `CreateError`, `LeaseError` and the migration standing to it, per contracts/ffi-library.md's table (`AlreadyExists` → `CantWrite`; `NotFound` stays a distinct non-refusal result the caller treats as no library); no variant carries a key, code or content (verified: `cargo test -p brega-storage --test library` (one test per refusal))
- [X] T008 [PR1] Create `crates/brega-storage/src/library/interim.rs`: write and read the `vault_meta` rows `interim.vault_key` and `interim.header` (data-model.md `Interim vault key and header.interim.vault_key` and `.interim.header`), the key read into a zeroizing owner (research R3) (verified: `cargo test -p brega-storage --test library`)
- [X] T009 [PR1] In `crates/brega-storage/src/vault.rs`, let an `OpenVault` be built from an open library: a crate-visible constructor taking the connection, VK, header, device and folder, and a record of where its header lives (the v3 `header` file, or the interim row), so `set_recovery_code` and `adopt_recovery_slot` write the interim row for a library and the file for a v3 vault. v3 behaviour doesn't change (research R3, R12) (verified: `cargo test -p brega-storage` (v3 tests unchanged and passing))
- [X] T010 [PR1] In `crates/brega-storage/src/library.rs`, `create(folder, library_id, key, label)`: exclusive lease, inspect, refuse if any library file exists, create through the shared store with brega's `MigrationSet`, then make VK, the header and the recovery code as `vault::create` does, write the interim rows, register the device, and return `(OpenVault, RecoveryCode)` (research R6; data-model.md `Library key` (32 bytes) and `Key check`) (verified: `cargo test -p brega-storage --test library`)
- [X] T011 [PR1] In `crates/brega-storage/src/library.rs`, `open(folder, key)`: exclusive lease held until the library closes, open through the shared store (never creates), read the interim rows, load the device, and return an `OpenVault` or a `Refusal` (research R4) (verified: `cargo test -p brega-storage --test library`)
- [X] T012 [PR1] In `crates/brega-storage/src/library.rs`, `status(folder, old_package)` (exported as `library_status(folder, old_package)`): without a key, report `None`, `Present`, `LeftoversOnly` or `EarlierBuild` (an old `.bregavault` package at the given path) from the store's file classification (contracts/ffi-library.md) (verified: `cargo test -p brega-storage --test library`)
- [X] T013 [PR1] In `crates/brega-storage/src/library.rs`, `list_libraries(root)`: the library ids under `libraries/` with each folder's `status`, for the app's launch decision (research R6, R9); it reads names only and removes nothing (removal is Phase 10, T051, plan Revision 2) (verified: `cargo test -p brega-storage --test library` (`library::list`))

**Checkpoint**: `cargo test -p brega-storage` and clippy pass; nothing in the app changes yet.

---

## Phase 3: User Story 1 - My library is created, opened and used as before (Priority: P1) 🎯 MVP

**Goal**: A new library with a device-only key, unlocked with Face ID, and every journey working.

**Independent Test**: Fresh iPhone and Mac: create, add a task, relaunch, unlock, find the task; all existing app, UI and sync tests pass.

### Tests for User Story 1

- [X] T014 [P] [US1] [PR1] Create `crates/brega-storage/tests/library.rs`: create then open round trip with a task; the key check exists after create; `PRAGMA temp_store` reads memory; create refuses when any library file exists; the VK and header read back from the interim rows; `set_recovery_code` on a library writes the interim row and leaves no `header` file (verified: `cargo test -p brega-storage --test library`, 16 passed)

### Implementation for User Story 1

- [X] T015 [US1] [PR1] In `crates/brega-uniffi/src/lifecycle.rs`, add `new_library_id` (data-model.md `Library.library_id`: 16 random bytes), `new_library_key` (data-model.md `Library key`: 32 bytes) (direct returns), `library_status`, `create_library` (the code kept for `take_new_recovery_code`) and `open_library`, with `BregaError::Refused { reason }` and a `BregaRefusal` enum (contracts/ffi-library.md); keys arrive as `Vec<u8>` and are wrapped at once. Keep `create_vault`, `open_vault_with_key` and `recover_vault` for now (verified: `cargo test -p brega-uniffi --lib`; `NotFound` surfaces as `BregaError::VaultNotFound`, and the FFI status is `Absent` (plan Revision 3))
- [X] T016 [US1] [PR1] In `crates/brega-uniffi/src/lib.rs` tests, cover the new functions: create, take the code once, open with the key, refuse with another key; and check `Workspace` methods that read VK or the header (`seal_icloud_headers`, `seal_icloud_header_key`, `vault_tag`, `reset_recovery_code`, sync transport) work on a library-backed workspace (verified: `cargo test -p brega-uniffi --lib`, 32 passed)
- [X] T017 [US1] [PR2] In `bindings/swift/Sources/BregaSwift/BregaWorkspace.swift`, add `newLibraryId`, `newLibraryKey`, `libraryStatus`, `createLibrary` (returning the workspace and the code, taken in the same step) and `openLibrary`; remove `createVault` and the `openVaultWithKey`-based helpers (`recover` goes in T037, with the app's recover path); update `bindings/swift/Tests/BregaSwiftTests/BregaSwiftTests.swift` (verified: `cargo xtask xcframework && (cd bindings/swift && swift test)`, 16 passed)
- [X] T018 [P] [US1] [PR2] Create `apps/brega/Sources/Brega/Core/LibraryKeyStore.swift`: a protocol with `save`, `read`, `exists`, `delete`, `list`, a `KafkadeKeychain` implementation (data-model.md `Library key`: item `database.<Library.library_id>`, service, access group from `BregaKeychainAccessGroup`, availability, Face ID), an in-memory implementation for tests and `-uiTesting`, and a "temporarily unreadable" result distinct from "missing" (verified: `UnlockFlowTests` on macOS and the iOS 26.5 simulator)
- [X] T019 [P] [US1] [PR2] Create `apps/brega/Sources/Brega/Core/LibraryLocation.swift` replacing `VaultLocation.swift`: `Application Support/brega/libraries/<id>/`, the pointer `current-library` (data-model.md `Pointer`: `Library.library_id` as 32 hex characters), the old package path, and the test-host folder (verified: `CoreSmokeTests`, `UnlockFlowTests`)
- [X] T020 [US1] [PR2] In `apps/brega/Sources/Brega/Core/AppState.swift`, create: new id and key from Rust, save the key, `createLibrary`, protect and exclude the folder (T021), write the pointer, then delete any other `database.*` items whose folder inspects as `None` (spec edge case: files deleted outside brega), show the code (spec 002); unlock: pointer → read the key with user presence → `openLibrary`; lock as today. Stop using the device VK item; keep the synced VK item for joining (research R3) (verified: `UnlockFlowTests` (create, relaunch, unlock))
- [X] T021 [US1] [PR2] In `apps/brega/Sources/Brega/Core/LibraryLocation.swift` (or a helper beside it), apply `FileProtector.protect(_:with: .completeUntilFirstUserAuthentication)` on iPhone and `excludeFromBackup` on both platforms to the library folder after create, join and restore (research R8; D2) (verified: `testTheLibraryFolderIsLeftOutOfDeviceBackups`; the Simulator reads every class back as nil, so the class is a device check (T049))
- [X] T022 [US1] [PR2] When the Keychain access group is missing (a build without a team), show a plain screen saying this build can't keep the library's key and needs a signing team, instead of running (research R7); in `apps/brega/Sources/Brega/Navigation/VaultSetupView.swift` (verified: `testAnUnsignedBuildSaysItCantKeepKeys`; the screen is `KeysUnavailableView`)
- [X] T023 [US1] [PR2] Update the app tests to the new API: `UnlockFlowTests.swift`, `CoreSmokeTests.swift`, `FocusTests.swift`, `SyncTests.swift`, `ICloudHarness.swift`, `DeviceTimingTests.swift` in `apps/brega/Tests/BregaTests/`; add a test that the key store item is device-only and needs user presence, and one that the folder is excluded from backups and, on the iOS simulator, has `completeUntilFirstUserAuthentication` (`FileProtector.inspect`) (verified: the macOS suite, 90 tests, 0 failures, 3 skipped; iOS 26.5 simulator, 0 failures)

**Checkpoint**: A new install creates, unlocks and uses a library; existing journeys pass.

---

## Phase 4: User Story 2 - A library that can't be opened is explained and kept (Priority: P1)

**Goal**: Every refusal explained and nothing changed; the confirmed erase follows in Phase 10.

**Independent Test**: For each case, launch and check the message and that no file, key or pointer changed.

### Tests for User Story 2

- [X] T024 [P] [US2] [PR1] In `crates/brega-storage/tests/library.rs`, one test per refusal (wrong key, damaged, unencrypted, newer schema step, a second process opening the same library gets `Busy` after the lease's wait), each hashing every file in the folder before and after to show nothing changed; an interrupted create (kill between the temporary name and publishing) leaves only leftovers, and creating again works; a create killed after publishing leaves `status` = `Present` and opens with its key; a read-only folder gives `CantWrite` and leaves no library; opening a folder whose files were deleted reports `NotFound`, not a refusal (verified: `cargo test -p brega-storage --test library`; the busy case uses a second open in the same process, which the lease treats as another holder)

### Implementation for User Story 2

- [X] T025 [US2] [PR1] In `crates/brega-uniffi/src/lifecycle.rs`, expose `Busy` as `BregaRefusal::Busy` after the lease's wait, and `NotFound` as `BregaError::NotFound`; cover both in `crates/brega-uniffi/src/lib.rs` tests (`erase_library` is T053) (verified: `cargo test -p brega-uniffi --lib` (`Refused { Busy }`, `VaultNotFound`))
- [X] T026 [US2] [PR2] In `apps/brega/Sources/Brega/Core/AppState.swift`, add `waitingForKey` and `refused(reason)` phases and the launch decision from data-model.md's state diagram: no pointer → list `database.*` items: one whose folder `libraryStatus` reports `Present` gets its pointer written, then locked (research R6), otherwise welcome; a pointer whose folder `libraryStatus` reports `None` → remove the stale pointer and decide again (a device restored from a backup starts at welcome, D2; research R9); pointer without key → waitingForKey; Keychain not readable yet → wait and retry; a saved key without a pointer is reused only by the next create for that id when its folder is `None` or `LeftoversOnly`; Try Again reruns the launch decision (erase is T054) (verified: `UnlockFlowTests` (waiting, refusals, stale pointer); a key with a library but no pointer is never adopted (plan Revision 4))
- [X] T027 [US2] [PR2] Create `apps/brega/Sources/Brega/Navigation/LibraryRefusalView.swift`: the message for each reason (contracts/ffi-library.md), and Try Again, closing with "Your library and its key are kept." (the erase button, its confirmation and its sentence come in T054); the waiting screen explains that the recovery code opens the iCloud copy or a backup, not this device's library (spec User Story 4 scenario 3); show it from `VaultSetupView.swift` (verified: `LibraryRefusalUITests`)
- [X] T028 [US2] [PR2] In `apps/brega/Tests/BregaTests/UnlockFlowTests.swift`, tests that waiting for the key and each refusal leave files, key items and the pointer unchanged, and that Try Again after the cause is fixed opens the library; a pointer to a missing folder ends at welcome with the pointer removed and the key untouched; a key with a complete library and no pointer ends at locked (verified: `UnlockFlowTests`, every refusal hashing every file before and after)
- [X] T029 [US2] [PR2] Add a `-uiTestingRefusal <reason>` launch argument (debug builds) that starts on a refusal, a UI test for the refusal screen and Try Again in `apps/brega/Tests/BregaUITests/`, and the refusal and waiting screens to `AccessibilityUITests.swift` (verified: `LibraryRefusalUITests` (2 passed) and both `AccessibilityUITests` audits, which now cover the refusal, earlier-build and waiting screens, on the iOS 26.5 simulator; the refusal headline now stacks its icon above, after the largest-size audit found it clipped)

**Checkpoint**: Refusals are explained and safe; nothing can remove the library yet.

---

## Phase 5: User Story 3 - A vault from an earlier build is set aside (Priority: P2)

**Goal**: An old v3 package is refused untouched (D1: A); the confirmed erase follows in Phase 10.

**Independent Test**: With a v3 package at the old location, launch: refused (earlier build), untouched.

- [X] T030 [US3] [PR1] In `crates/brega-uniffi/src/lib.rs` tests, check that `library_status` reports `EarlierBuild` for a v3 package and that no call reads or changes it (`erase_earlier_build` is T053) (verified: `cargo test -p brega-uniffi --lib` (`an_earlier_builds_vault_is_reported_and_left_alone`))
- [X] T031 [US3] [PR2] In `apps/brega/Sources/Brega/Core/AppState.swift`, map `EarlierBuild` to `refused(earlierBuild)`, with Try Again only; test that the package and the `device:*` and `synced:*` items are unchanged in `apps/brega/Tests/BregaTests/UnlockFlowTests.swift` (verified: `testAnEarlierBuildsVaultIsRefusedAndLeftAlone`)

**Checkpoint**: Test devices with old vaults are refused safely (removed by hand until Phase 10, quickstart §4).

---

## Phase 6: User Story 4 - Sync, backups and recovery keep working until they move (Priority: P2)

**Goal**: Joining and restoring make new libraries; the sync feed and backup formats don't change.

**Independent Test**: Existing sync, join and backup tests pass, changed only where a device now gets a new library and key.

### Tests for User Story 4

- [X] T032 [P] [US4] [PR1] In `crates/brega-storage/tests/sync_substrate.rs` and `sync_transport.rs`, add a helper that builds library-backed vaults and run the two-device scenarios on it; keep the v3 cases for the dormant CLI (verified: `cargo test -p brega-storage --test sync_transport`, 20 passed on libraries; `sync_substrate.rs` keeps the v3 frame API for the dormant CLI)
- [X] T033 [P] [US4] [PR1] In `crates/brega-storage/tests/library.rs`, a backup made from a library restores with today's v3 restore path in a test (the format is unchanged, research R10), and restoring into a new library gives the same tasks (verified: `cargo test -p brega-storage --test library` (both restore paths, and an earlier build's backup))

### Implementation for User Story 4

- [X] T034 [US4] [PR1] In `crates/brega-storage/src/library.rs`, `join(folder, library_id, key, header, vault_key, label)`: create a new library (T010's path without making VK), then write the header and VK from iCloud into the interim rows, as `vault::join` does (research R10) (verified: `cargo test -p brega-storage --test sync_transport` (joined devices))
- [X] T035 [US4] [PR1] In `crates/brega-storage/src/backup.rs`, for a library-backed vault, export the snapshot re-keyed to `HKDF(VK, vault_id, "brega/v3/sqlcipher")` with `sqlcipher_export` before sealing it as today; add `restore_into_library(backup, folder, library_id, key, unlock)`: decrypt, open the snapshot with that key, migrate it, and copy it into a new library created with the new key; find the cleanest copy against the pinned release and record it in the plan's Revisions (research R10) (verified: `cargo test -p brega-storage --test library`; the copy is recorded in plan Revision 3)
- [X] T036 [US4] [PR1] In `crates/brega-uniffi/src/lifecycle.rs` and `backup.rs`, add `join_library_with_key`, `join_library_with_code`, and library forms of `restore_backup` and `restore_backup_with_key` (contracts/ffi-library.md); test in `crates/brega-uniffi/src/lib.rs` (port `join_with_key_or_code_from_sealed_headers`, `a_reset_code_reaches_the_other_device_through_header_k`, `backups_restore_on_a_new_device_with_the_code_or_the_key`) (verified: `cargo test -p brega-uniffi --lib` (joins, a reset code reaching b, restores by code and key))
- [X] T037 [US4] [PR2] In `bindings/swift/Sources/BregaSwift/BregaWorkspace.swift` and `apps/brega/Sources/Brega/Core/AppState.swift`, join and restore into a new library (new id and key, save the key, protect, switch the pointer last); the recovery code is asked for only to join from iCloud or restore a backup; "I have a recovery code" on welcome joins from iCloud; remove the local recover path and `BregaWorkspace.recover` (verified: `JoinTests`, `BackupTests`)
- [X] T038 [US4] [PR2] Update `apps/brega/Tests/BregaTests/JoinTests.swift` and `BackupTests.swift`: each join or restore gives a new library with its own key; sync both ways still works (verified: `JoinTests`, `BackupTests` on macOS and iOS)
- [X] T039 [US4] [PR2] In `crates/brega-uniffi/src/lifecycle.rs`, remove `create_vault`, `open_vault_with_key` and `recover_vault` from the exported API (the `brega-storage` functions stay for the dormant CLI); update `crates/brega-uniffi/src/lib.rs` tests (verified: `cargo test -p brega-uniffi`; also removed the v3 `join_vault_*`, `restore_backup*` and `vault_info` exports (plan Revision 4))

**Checkpoint**: Sync, join and backups work on libraries; the app has no way left to open a v3 vault.

---

## Phase 7: User Story 5 - The shared checks prove it (Priority: P3)

**Goal**: C1–C4 pass in CI.

**Independent Test**: `cargo test -p brega-storage --test shared_checks` passes locally and in CI.

- [X] T040 [US5] [PR1] Create `crates/brega-storage/tests/shared_checks.rs` with `kafkade-testkit`: C1 (made-up task text isn't readable at rest), C2 (no key or code in the library's files or in captured errors, debug output and logs), C3 (interrupting create, open, migrate and save), C4 (nothing readable after an interruption); follow rook's `crates/rook-db/src/shared_checks.rs` and kora's `crates/kora-store/src/tests/shared_checks.rs` (research R11) (verified: `cargo test -p brega-storage --test shared_checks`, 4 passed on macOS; CI runs it on Linux)
- [X] T041 [US5] [PR1] Confirm the CI `Test` job runs `shared_checks` on Linux with the OpenSSL provider; change `.github/workflows/ci.yml` only if it doesn't, and say in the PR that the `CI` job's name and needs are unchanged (verified: the `test` job in `.github/workflows/ci.yml` runs `cargo test --all-features` on ubuntu-latest; no workflow change, so the `CI` job's name and needs are unchanged)

**Checkpoint**: Shared checks green.

---

## Phase 8: Polish, evidence and docs (PR 3)

- [X] T042 Run `cargo fmt --check`, `cargo clippy --all-targets --all-features -- -D warnings`, `cargo test --all-features`, `cargo clippy --workspace --all-targets --all-features -- -D warnings`, the dormant crates' tests, the WASM build, `cargo deny --all-features check`, and `npx markdownlint-cli2 "**/*.md"` (verified 2027-01-01: `cargo fmt --check`; clippy on active crates and `--workspace`, clean; `cargo test --all-features` 511 passed; the dormant crates' tests 262 passed; WASM build; `cargo deny --all-features check` ok; `npx markdownlint-cli2 "**/*.md"` clean)
- [X] T043 Confirm the app target calls no `brega_storage::vault::` function and the UniFFI crate exports no v3 lifecycle function (search), for FR-017 (verified: the exported functions list no v3 lifecycle function, and `apps/brega` and `BregaSwift` call none)
- [X] T044 Run the app tests on macOS and the iOS 26.5 simulator, the UI tests as CI does, and the accessibility audits, on a simulator no other project is using (verified 2027-01-01 on PR 2: macOS unit tests 90 (3 skipped), iOS 26.5 unit tests all passed, `BregaUITests` 7 passed, both accessibility audits passed, on a simulator of my own)
- [X] T045 Rerun `cargo test --release -p brega-uniffi --test perf_baseline -- --ignored --nocapture` and the Mac `DeviceTimingTests` (Release); record both in `docs/perf-a11y-baseline.md` (verified 2027-01-01: `perf_baseline` passed (task list 12.7 ms, sync calls at most 35.0 ms) and Mac `DeviceTimingTests` in Release passed (lists 43.5–45.8 ms); recorded in `docs/perf-a11y-baseline.md`. The first `perf_baseline` run found restoring into a library failing on linked rows; fixed in `backup.rs` (foreign keys off during the copy, checked before commit) with `a_backup_with_related_rows_restores_into_a_library`)
- [X] T046 [P] Add notes: `docs/adr/ADR-022-vault-format-v3.md` (§1 and §2 replaced for the app by the shared store, link spec 003), `docs/adr/ADR-025-shared-kafkade-vault-format.md` (Phase 1 done, the interim rows until Phases 2 and 3), `AGENTS.md` invariant 2 (the app opens its library only through `brega_storage::library`; `vault::open_with`/`create` remain for the dormant crates), and `README.md` or `apps/brega/README.md` (a signing team is needed outside tests) (verified: `npx markdownlint-cli2` on the changed docs)
- [X] T047 [P] Add a `CHANGELOG.md` entry under Changed: the library is stored by kafkade-core's shared code with a key made on this device; a library that can't be opened is explained and kept; the recovery code opens the iCloud copy or a backup; earlier test builds' vaults aren't carried over (verified: `npx markdownlint-cli2 CHANGELOG.md`)
- [X] T048 List anything that needed a special case for kafkade-core (FR-016) in the PR; with the maintainer's go-ahead, open issues in kafkade/kafkade-core for them (verified: kafkade/kafkade-core#71 (an app's first rows land after `create` publishes the library) and kafkade/kafkade-core#72 (`ATTACH` through a library's connection needs the file first), opened with the maintainer's go-ahead)
- [ ] T049 Device checks from quickstart §4 on an iPhone and a Mac, or mark `Blocked: needs the maintainer's devices` (Blocked: needs the maintainer's devices on signed builds; moved to #274, after the Apple Developer Program, #249)

---

## Phase 9: Verification and documentation

- [X] TV01 Fill the plan's Verification table with each command, result, and evidence (verified: the plan's Verification table is filled; FR-003 and FR-009 are partly passed, SC-001 blocked on T049; FR-007, FR-008 and SC-002 passed with Phase 10 (Revision 5))
- [X] TV02 Update directly related documentation and the changelog's Unreleased section (T046, T047) (verified: T046, T047)
- [X] TV03 Update the release contract or issue checklists only as far as the evidence supports (#308; `docs/release-v1.md` R-01, N-02, N-03 evidence; link the shared checks' CI run from #308 with the maintainer's go-ahead) (verified: #308 comment with both CI runs (issuecomment-8295201423); `docs/release-v1.md` dated note on what Phase 1 delivered, no requirement marked passed)

---

## Phase 10: Erase and folder removal (PR 4, after kafkade-core#25 item 1)

**Purpose**: The confirmed erase (FR-007), erasing an earlier build's vault (D1: A), and removing abandoned folders, through kafkade-core's shared removal of a library folder (plan Revision 2). Don't start until a kafkade-core release ships it.

- [X] T050 [PR4] Pin the release with the shared folder removal in `Cargo.toml` and `apps/brega/project.yml` (same version, FR-015); read its changelog and add a Revision to `specs/003-shared-store-keys/plan.md`; run `cargo build --all-features`, `cargo clippy --workspace --all-targets --all-features -- -D warnings` and `cargo deny --all-features check` (verified: `Cargo.toml` and `project.yml` pin kafkade-core `v0.4.1`; `cargo build`, workspace clippy, `cargo deny` ok; plan Revision 5)
- [X] T051 [US2] [PR4] In `crates/brega-storage/src/library.rs`, `erase(folder)` through the shared removal; in `crates/brega-storage/tests/library.rs`, erase removes the library's files, leftovers, app files, the lease's file and the folder, and a second process waiting on the lease gets `Busy` or finds no library, never a second holder (verified: `erasing_removes_the_library_and_its_folder_and_creating_again_works`, `an_open_library_is_busy_and_not_erased` (kafkade_store::remove under the lease))
- [X] T052 [US3] [PR4] In `crates/brega-storage/src/library.rs`, `erase_earlier_build(package)` removes only the old `.bregavault` package; test in `crates/brega-storage/tests/library.rs` (verified: `erasing_an_earlier_builds_vault_removes_only_it` (never through a link))
- [X] T053 [US2] [PR4] In `crates/brega-uniffi/src/lifecycle.rs`, add `erase_library(folder)` and `erase_earlier_build(path)` (contracts/ffi-library.md) with tests in `crates/brega-uniffi/src/lib.rs`; add `eraseLibrary` and `eraseEarlierBuild` to `bindings/swift/Sources/BregaSwift/BregaWorkspace.swift` (verified: `a_closed_library_and_an_earlier_builds_vault_can_be_erased` in `brega-uniffi`; `eraseLibrary` and `eraseEarlierBuild` in `BregaWorkspace.swift`)
- [X] T054 [US2] [PR4] In `apps/brega/Sources/Brega/Core/AppState.swift` and `apps/brega/Sources/Brega/Navigation/LibraryRefusalView.swift`: Erase This Device's Library… on the waiting and refusal screens (not `Busy`), a confirmation naming what's removed and what isn't, then `eraseLibrary`, removing the pointer and this device's `database.*` items (listed), never the synced VK item, then welcome; for `earlierBuild`, `eraseEarlierBuild` and this device's `device:*` VK items, found by listing (the old header is never read), never a `synced:*` item; the shared closing sentence that mentions erasing (research R9) (verified: `UnlockFlowTests` erase cases (22 passed); the erase button and its confirmation in `LibraryRefusalView.swift`)
- [X] T055 [US2] [PR4] In `apps/brega/Sources/Brega/Core/AppState.swift`, after a create, join or restore succeeds, remove folders left by abandoned creates (`LeftoversOnly`) and their `database.*` items through `eraseLibrary` (verified: `testAnAbandonedCreationIsCleanedUpAfterTheNextOne`)
- [X] T056 [US2] [PR4] Tests: in `apps/brega/Tests/BregaTests/UnlockFlowTests.swift`, erase removes the library, the pointer and the `database.*` items but not the synced VK item, and the earlier-build erase removes the package and `device:*` items only; a UI test for the erase confirmation in `apps/brega/Tests/BregaUITests/`; the erase confirmation in `AccessibilityUITests.swift` (verified: `UnlockFlowTests` 22 passed; `LibraryRefusalUITests` 4 passed; the audit covers the erase confirmation)
- [X] T057 [PR4] Fill the plan's Verification rows FR-007, FR-008 and SC-002 for the erase; add the erase to `CHANGELOG.md` under Unreleased; drop the by-hand step from `specs/003-shared-store-keys/quickstart.md` §4 (verified: plan Verification rows FR-007, FR-008, SC-002 passed; the changelog entry mentions the erase; quickstart §4 step 5 uses it)

---

## Dependencies & Execution Order

### Phase Dependencies

- **Setup**: T001 gates everything. T002 before any Rust task; T003 before any app task.
- **Foundational (Phase 2)**: after T002; blocks every story.
- **User stories**: US1 first (the MVP). US2, US3 and US5 need only Phase 2 and can follow in any order. US4 needs US1's create path (T010, T015).
- **PR 1** (Rust) can merge before PR 2: it adds the library API without removing the old one.
- **PR 2** (Swift) needs PR 1, and removes the old API last (T039).
- **Phase 8** after both.
- **Phase 10** (PR 4) waits for the kafkade-core release with the shared folder removal (#25 item 1); it needs PR 2.

### Within stories

- Tests before implementation where marked.
- `lifecycle.rs` tasks in ID order (T015, T025, T036, T039, T053); `AppState.swift` tasks in ID order (T020, T026, T031, T037).

### Parallel Opportunities

- T003 alongside T002.
- T014, T024, T032, T033 (different test files) once Phase 2 is done.
- T018 and T019 (new Swift files).
- T046 and T047.

---

## Parallel Example: User Story 1

```text
Task: "T014 library round-trip tests in crates/brega-storage/tests/library.rs"
Task: "T018 LibraryKeyStore in apps/brega/Sources/Brega/Core/LibraryKeyStore.swift"
Task: "T019 LibraryLocation in apps/brega/Sources/Brega/Core/LibraryLocation.swift"
```

---

## Implementation Strategy

### MVP First (User Story 1)

1. T001 gate, Setup, Phase 2.
2. User Story 1 (Rust, then Swift).
3. Stop and check: a fresh install creates and unlocks a library, and the existing suites pass.

### Incremental Delivery

1. PR 1: Phase 2, then the Rust tasks of US1, US2, US3, US4 and US5 (old API kept).
2. PR 2: the Swift and app tasks, removing the old API last.
3. PR 3: evidence and docs.
4. PR 4: Phase 10, once kafkade-core ships the shared folder removal.

---

## Notes

- No schema change; no format ADR-025 replaces gains anything.
- Never make a real library with real data: kafkade-core's format stays at version 0 until its Phase 4.
- Keys and codes follow spec 002: wrapped on arrival, leave Rust only as direct returns.

## Completion rules

- Tick a task only after its check passes, and note the evidence on the task
  line, for example `- [x] T012 … (verified: cargo test -p core passed)`.
- If the implementation contradicts the plan, stop and propose a revision for
  the plan's "Revisions" section instead of changing the design silently.
- Follow the repository's Git policy. Never commit: when a phase of tasks is
  done, stage it and propose a commit as `/speckit-git-commit` describes.
