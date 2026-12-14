---

description: "Tasks for spec 001: iCloud sync and recovery between iPhone and Mac"
---

# Tasks: iCloud sync and recovery between iPhone and Mac

**Input**: Design documents from `specs/001-icloud-sync/`

**Prerequisites**: [plan.md](plan.md) (accepted 2026-12-14), [spec.md](spec.md),
[research.md](research.md), [data-model.md](data-model.md),
[contracts/](contracts/), [quickstart.md](quickstart.md),
[ADR-024](../../docs/adr/ADR-024-icloud-sync-records.md)

**Tests**: Included. The plan's Verification table names each check, and
AGENTS.md puts cross-device sync behavior in `crates/brega-storage/tests/sync_substrate.rs`.

**Organization**: Tasks are grouped by user story. Phases 1–2 and US1–US4 match
plan delivery slices 1–3; tasks marked **(signed)** are slice 4 and stay
blocked until #249 (Apple Developer Program, iCloud container) lands.

## Format: `[ID] [P?] [Story] Description`

- **[P]**: Can run in parallel (different files, no dependencies)
- **[Story]**: Which user story this task belongs to (US1–US4 from spec.md)

## Path Conventions

Paths follow the plan's Project Structure: Rust in `crates/`, Swift wrappers in
`bindings/swift/Sources/BregaSwift/`, the app in `apps/brega/Sources/Brega/`,
app tests in `apps/brega/Tests/BregaTests/`.

---

## Phase 1: Setup (Shared Infrastructure)

**Purpose**: Make iCloud an opt-in build capability without changing unsigned builds (research R7).

Phase 2 doesn't depend on this phase. It ships in plan slice 3 with the app flows; listing it first only marks it as shared setup.

- [x] T001 Add `BREGA_ICLOUD` opt-in to `apps/brega/project.yml`: when `BREGA_ICLOUD=1` (with `BREGA_DEVELOPMENT_TEAM`), set `CODE_SIGN_ENTITLEMENTS`, the `BREGA_ICLOUD` Swift active compilation condition, and the iOS `remote-notification` background mode; otherwise generate exactly today's project (verified: icloud.yml included only when BREGA_ICLOUD=YES (XcodeGen include enable); default dump has no entitlements; BREGA_ICLOUD=YES iOS simulator build succeeded)
- [x] T002 [P] Create `apps/brega/Brega-iCloud.entitlements` with CloudKit service, the iCloud container placeholder `iCloud.com.kafkade.brega` (confirmed by #249), and `aps-environment` development (verified: Brega-iCloud.entitlements and Brega-iCloud-macOS.entitlements (the macOS push key differs), plutil -lint OK)
- [x] T003 [P] Document the opt-in in `apps/brega/README.md` (how to generate a signed iCloud build; unsigned builds have no sync) (verified: apps/brega/README.md iCloud sync section)

---

## Phase 2: Foundational (Blocking Prerequisites)

**Purpose**: Core sealing, join, feed reset, and the CloudKit transport over a fake database. Every story depends on these.

**⚠️ CRITICAL**: No user story work can begin until this phase is complete

### Core (Rust)

- [x] T004 [P] Write failing tests for sealed headers in `crates/brega-core/src/vault/sealed_header.rs` (`#[cfg(test)]`): round trip with code and with VK, wrong code, wrong key, tampered byte, swapped slot (`header-r` opened as `header-k`), version byte `0x02` reports too-new, fresh salt and nonce per seal, `vault_tag` is stable and 16 bytes (verified: 5 tests in vault::sealed_header::tests; cargo test -p brega-core sealed_header passed)
- [x] T005 Implement `seal_header_with_code`, `open_header_with_code`, `seal_header_with_key`, `open_header_with_key`, and `vault_tag` in `crates/brega-core/src/vault/sealed_header.rs` per `contracts/icloud-records.md` (Sealed header bytes, Vault tag) and `data-model.md` `HeaderR.sealed`, `HeaderK.sealed`, `Head.vaultTag`; export from `crates/brega-core/src/vault/mod.rs`; zeroize derived keys; identical error for wrong code/key/tamper (verified: cargo test -p brega-core sealed_header passed; clippy -D warnings clean)
- [x] T006 [P] Write failing scenarios in `crates/brega-storage/tests/sync_substrate.rs`: `join_` (a joined vault pushes nothing until it pulls the whole feed, then converges), `feed_reset_` (two devices reset to an empty feed, re-upload, and converge with no lost events), `adopt_recovery_slot_` (identity mismatch rejected; matching header replaces the slot; old code then fails) (verified: placed in crates/brega-storage/tests/sync_transport.rs, which holds the transport feed harness: a_joined_device_pushes_nothing_until_it_has_pulled_then_converges, a_join_onto_an_existing_path_is_refused, after_the_feed_is_lost_every_device_reuploads_and_they_converge, a_reset_offers_each_event_once (fails if the pushed-mark move is removed), a_reset_recovery_code_is_adopted_by_the_other_device, a_header_from_another_vault_is_not_adopted; cargo test -p brega-storage --test sync_transport 20 passed)
- [x] T007 Implement `vault::join(path, header, vk, label)` in `crates/brega-storage/src/vault.rs` using `create_package`: verify VK opens the header's database identity, mint a fresh device, and call `sync::set_pending_reconcile` (research R9) (verified: join tests above passed)
- [x] T008 Implement `sync::transport::feed_reset` in `crates/brega-storage/src/sync/transport.rs` reusing `reset_for_clone` plus `set_pending_reconcile` (research R2); make the existing clone path share it (verified: feed_reset tests passed; backup clone restore now calls feed_reset; cargo test -p brega-storage --test sync_transport passed)
- [x] T009 Implement `OpenVault::adopt_recovery_slot` in `crates/brega-storage/src/vault.rs`: compare identity fields, write the new recovery slot via `write_header`, return whether it changed (research R10) (verified: adopt tests passed)
- [x] T010 Add UniFFI exports in `crates/brega-uniffi/src/lifecycle.rs` (`join_vault_with_key`, `join_vault_with_code`, `sealed_header_vault_id`, `Workspace.seal_icloud_headers`, `Workspace.seal_icloud_header_key`, `Workspace.adopt_header`, `Workspace.vault_tag`) and `Workspace.sync_feed_reset` in `crates/brega-uniffi/src/sync_transport.rs`, with records in `crates/brega-uniffi/src/types.rs` per `contracts/core-and-swift.md`; new record fields use `#[uniffi(default = …)]` (verified: cargo build -p brega-uniffi; join_vault_with_code returns the existing BregaVaultRecovered record instead of a new BregaJoined (same fields))
- [x] T011 Add FFI tests in `crates/brega-uniffi/src/lib.rs` (`#[cfg(test)]`): `join_with_key`, `join_with_code` (returns VK; wrong code fails), `seal_icloud_headers` rejects a code that doesn't match the slot (verified: join_with_key_or_code_from_sealed_headers, a_reset_code_reaches_the_other_device_through_header_k; cargo test -p brega-uniffi --lib passed)
- [x] T012 Add async wrappers for every new export in `bindings/swift/Sources/BregaSwift/BregaWorkspace.swift` and a BregaSwift test in `bindings/swift/Tests/` for join-with-key; regenerate with `cargo xtask xcframework` (verified: cargo xtask xcframework ok; (cd bindings/swift && swift test) 16 tests, 0 failures)

### Transport (Swift, over a fake database)

- [x] T013 Add `feedReset` (default `false`) to `SyncPage` in `apps/brega/Sources/Brega/Core/Sync/SyncTransport.swift`, and update the contract comment (verified: SyncPage.feedReset; CloudKitTransportTests)
- [x] T014 [P] Create `apps/brega/Sources/Brega/Core/Sync/SyncDatabase.swift`: the `SyncDatabase` protocol, `SyncRecord`, `SyncSavePolicy`, and typed errors (conflict, alreadyExists, zoneMissing, notSignedIn, quotaExceeded, network, other) per `contracts/core-and-swift.md` (verified: SyncDatabase.swift (adds accountID(), plan Revision 2))
- [x] T015 [P] Create `apps/brega/Tests/BregaTests/FakeSyncDatabase.swift`: in-memory zone with change tags, atomic saves honoring policies, and injectable failures (conflict, zone deleted, quota, network, missing record) (verified: InMemorySyncDatabase (app, DEBUG only, so UI tests can use it) with FakeSyncDatabase typealias in tests)
- [x] T016 Write failing `apps/brega/Tests/BregaTests/CloudKitTransportTests.swift`: first-push order across two writers, re-push of the same id is a no-op, conflict retry, missing `b-<n>` fails with the cursor unchanged, zone deleted and epoch change return `feedReset`, blobs over 700 KB use the asset field, `Head.format = 2` reports too-new, quota-exceeded and network failures leave pushes queued and then send them in order once the fake recovers (SC-006), and a plaintext-marker scan of every fake record (verified: 12 CloudKitTransportTests incl. quota/network outage queue (SC-006) and plaintext scan; xcodebuild test -scheme Brega, macOS and iOS 26.5 simulator: 85 tests, 0 failures)
- [x] T017 Implement `apps/brega/Sources/Brega/Core/Sync/CloudKitSyncTransport.swift` (push, pull, cursor encode/decode) per `contracts/icloud-records.md` (Operations, Cursor bytes) and `data-model.md` `Head.seq`, `Head.epoch`, `Head.format`, `Blob.data`, `Blob.asset` (page size 50; bounded retry with backoff) (verified: CloudKitTransportTests passed)
- [x] T018 Implement `apps/brega/Sources/Brega/Core/Sync/VaultDirectory.swift`: `remoteVault()`, `claim(tag:headerR:headerK:)`, `resealHeaders`, over `SyncDatabase`, per `contracts/icloud-records.md` Claim and `data-model.md` `Head.vaultTag`, `HeaderR.sealed`, `HeaderK.sealed` (verified: VaultDirectory.swift; claim repairs missing headers; JoinTests passed)
- [x] T019 Handle `feedReset` in `apps/brega/Sources/Brega/Core/Sync/SyncCoordinator.swift`: call `syncFeedReset()` then pull from the start before pushing; add a `SyncTests` case in `apps/brega/Tests/BregaTests/SyncTests.swift` (verified: feedReset and feedMissing handled via onFeedMissing; testADeletedZoneIsClaimedAgainAndEveryDeviceReuploads passed)

**Checkpoint**: `cargo test --all-features` and the `CloudKitTransportTests` pass; the app still builds and runs without iCloud.

---

## Phase 3: User Story 1 - Set up the second device from iCloud (Priority: P1) 🎯 MVP

**Goal**: A second device on the same Apple ID opens the existing vault with the synced key, after user presence, and receives all of it.

**Independent Test**: `JoinTests` with two `AppState`s sharing a `FakeSyncDatabase` and an in-memory key store holding the synced key: B offers the iCloud vault, joins, and shows A's data. Manual: quickstart scenario 1 (signed).

- [x] T020 [P] [US1] Write failing `apps/brega/Tests/BregaTests/JoinTests.swift`: B with a zone `head` offers to open, never creates; cancelling presence stores nothing; join shows every item from A; a quit mid-join leaves no vault at the real path and the staging directory is removed on next launch; offline first launch doesn't create without confirmation (verified: 10 JoinTests passed)
- [x] T021 [US1] Add `.joinOffer` and `.cannotCheckICloud` phases and `joinWithSyncedKey()` to `apps/brega/Sources/Brega/Core/AppState.swift`: presence check, open `HeaderK` (`sealedHeaderVaultId`), `joinVaultWithKey` into `<vault>.joining`, pull every page, rename into place, store the device copy; delete a leftover staging directory on launch (research R9, data-model.md vault lifecycle) (verified: joinICloudVault + finishJoin (staging, full pull, rename); iCloudCheck state on .welcome instead of new phases (Revision 2); JoinTests passed)
- [x] T022 [US1] Make vault creation claim the zone in `apps/brega/Sources/Brega/Core/AppState.swift`: after `createVault`, seal both headers with the shown code (`sealIcloudHeaders`), keep them in `UserDefaults` until `claim` succeeds, then `syncFeedReset()` (research R13) (verified: createVault seals headers; first round claims; testNothingStoredInTheZoneRevealsPlaintext checks header-r uploaded)
- [x] T040 [US1] Claim the zone from an existing vault that has never synced (empty zone): upload `HeaderK`, mark iCloud recovery as not set up, then `syncFeedReset()`, in `apps/brega/Sources/Brega/Core/AppState.swift` (research R13) Runs here, in the MVP, so an existing dogfood vault can sync; its ID is kept from the first draft. (verified: claim from a pre-iCloud vault; testAVaultFromBeforeICloudClaimsTheZoneAndSetsUpRecoveryWithItsCode passed)
- [x] T023 [US1] Add the join offer, "Couldn't check iCloud" with Retry, and confirmed "Create a new vault" to `apps/brega/Sources/Brega/Navigation/VaultSetupView.swift` with VoiceOver labels (N-08) (verified: WelcomeActions iCloud offer, Couldn't check iCloud + Try Again, confirmed create; iOS UI accessibility audits passed)
- [x] T024 [US1] Record the iCloud account hash per vault (`data-model.md` device state `icloudAccount:<vault>`) on claim and join, and pause sync on mismatch, in `apps/brega/Sources/Brega/Core/AppState.swift` (research R11) (verified: account hash via SyncDatabase.accountID in beforeRound/claim/join; testAnotherICloudAccountPausesSync passed)
- [ ] T025 [US1] **(signed)** Implement `apps/brega/Sources/Brega/Core/Sync/CloudKitDatabase.swift` under `#if BREGA_ICLOUD`: `CKDatabase` private database adapter for `SyncDatabase` (atomic zone saves, `ifServerRecordUnchanged`, assets from temporary files), and wire it into `AppState.forLaunch` in `apps/brega/Sources/Brega/Core/AppState.swift`

**Checkpoint**: `JoinTests` pass; with #249, quickstart scenario 1 works.

---

## Phase 4: User Story 2 - Edits flow both ways, including offline edits (Priority: P1)

**Goal**: Joined devices exchange edits, including offline and same-field edits, with notifications starting a round while unlocked (D2).

**Independent Test**: `SyncTests` through `CloudKitSyncTransport` over one `FakeSyncDatabase`; `sync_substrate` focus scenario. Manual: quickstart scenarios 2, 3, 7 (signed).

- [x] T026 [P] [US2] Write `focus_two_devices_offline` in `crates/brega-storage/tests/sync_substrate.rs`: pause/resume/stop the same session on two devices offline in different orders; both converge, credited blocks appear once, total credit ≤ wall-clock span (D3, research R12). If it fails, stop and propose a plan revision before changing `crates/brega-core/src/domain/focus.rs` (verified: cargo test -p brega-storage --test sync_substrate focus_two_devices_offline passed with no focus code change)
- [x] T027 [P] [US2] Write `offline_edits_100_each` in `crates/brega-storage/tests/sync_substrate.rs`: 100 edits per device with 10 same-field conflicts converge, with all 10 losing values in `sync_field_history` (SC-002) (verified: cargo test -p brega-storage --test sync_substrate offline_edits_100_each passed)
- [x] T028 [US2] Switch `apps/brega/Tests/BregaTests/SyncTests.swift` two-device cases to run through `CloudKitSyncTransport` over a shared `FakeSyncDatabase` in addition to `InMemorySyncTransport` (verified: testOfflineAndSameFieldEditsConvergeThroughTheICloudFeed (new case, not a parameterized SyncTests; Revision 2))
- [x] T029 [US2] Add a remote-notification handler in `apps/brega/Sources/Brega/App/BregaApp.swift` (`UIApplicationDelegateAdaptor` on iOS, `NSApplicationDelegateAdaptor` on macOS) that calls `SyncCoordinator.syncSoon()` only when unlocked, and a `SyncTests` case that a notification while locked does nothing (FR-006, FR-016) (verified: BregaAppDelegate posts bregaICloudChanged; AppState.iCloudDidChange; testAnICloudNotificationSyncsOnlyWhileUnlocked passed; registration left to T030)
- [ ] T030 [US2] **(signed)** Under `#if BREGA_ICLOUD`, save the `CKRecordZoneSubscription` (content-available, no alert) once per vault (`data-model.md` device state `icloudSubscription:<vault>`) and register for remote notifications, in `apps/brega/Sources/Brega/Core/Sync/CloudKitDatabase.swift` and `apps/brega/Sources/Brega/App/BregaApp.swift`

**Checkpoint**: US1 + US2 give working two-device sync (with #249).

---

## Phase 5: User Story 3 - Recover on a fresh device with the recovery code (Priority: P2)

**Goal**: A fresh device without the synced key recovers from iCloud with the recovery code; resets keep one code for the vault.

**Independent Test**: `JoinTests` recovery cases over the fake: correct code restores, wrong code restores nothing, a reset on A makes the old code fail on a new device and makes A's other device adopt the new slot. Manual: quickstart scenario 4 (signed).

- [x] T031 [P] [US3] Add recovery cases to `apps/brega/Tests/BregaTests/JoinTests.swift`: recover with the correct code, wrong code gives the standard message, reset reseals both headers, old code fails, B adopts the new slot (verified: JoinTests recovery cases passed)
- [x] T032 [US3] Add `recoverFromICloud(code:)` to `apps/brega/Sources/Brega/Core/AppState.swift`: open `HeaderR` via `joinVaultWithCode` into staging, full pull, rename, store both key copies (verified: recoverFromICloud(code:); testAFreshDeviceRecoversWithTheCode passed)
- [x] T033 [US3] Reseal and upload both headers after a confirmed recovery-code reset (`resealHeaders`), and adopt a changed `HeaderK` on sync (`adoptHeader`), in `apps/brega/Sources/Brega/Core/AppState.swift` and `apps/brega/Sources/Brega/Core/Sync/SyncCoordinator.swift` (FR-012, research R10) (verified: sealForICloud on reset and rotation; maintainICloudHeaders adopts header-k; testAResetCodeRetiresTheOldOneEverywhere passed)
- [x] T034 [US3] Add "Recover with your code" to the iCloud path in `apps/brega/Sources/Brega/Navigation/VaultSetupView.swift`, and "iCloud recovery isn't set up" with "Enter recovery code" and "Reset recovery code" to `apps/brega/Sources/Brega/Features/Settings/SettingsView.swift` (research R13) (verified: ICloudRecoverForm; Settings 'iCloud recovery isn't set up' with Enter Recovery Code)

**Checkpoint**: iCloud recovery works on the fake; release gate 3 can be run once #249 lands.

---

## Phase 6: User Story 4 - See whether sync is working (Priority: P3)

**Goal**: Settings shows the last sync time or why sync is paused; local use never blocks.

**Independent Test**: `SyncTests` status mapping for each fake failure, and a UI test that Settings shows the reason. Manual: quickstart scenario 6 (signed).

- [x] T035 [P] [US4] Add `SyncStatus` (`data-model.md` Sync status: `idle`, `syncing`, `paused(reason)`) to `apps/brega/Sources/Brega/Core/Sync/SyncCoordinator.swift`, mapping `SyncDatabase` errors and core too-new / too-large errors to reasons (verified: SyncStatus/SyncPauseReason in SyncCoordinator)
- [x] T036 [US4] Show the status line in `apps/brega/Sources/Brega/Features/Settings/SettingsView.swift` with VoiceOver text and no color-only meaning (N-08) (verified: SyncSettingsSection with combined VoiceOver label and icon plus text)
- [x] T037 [US4] Add status-mapping cases to `apps/brega/Tests/BregaTests/SyncTests.swift` and a Settings UI test in `apps/brega/Tests/BregaUITests/` (verified: testEachFailureShowsItsReasonAndSuccessClearsIt; SyncSettingsUITests passed on iOS 26.5 iPhone 17 Pro Max)

---

## Phase 7: Vault conflict (D4, FR-013)

**Purpose**: Cross-story handling for a device whose own vault differs from iCloud's. Depends on US1 (join) and the existing backup flow (#272).

- [x] T038 [US1] Add `.vaultConflict` with `useICloudVault()` (write an encrypted backup to Files and confirm it was saved, then replace via `joinWithSyncedKey()` when this device has the iCloud vault's synced key, otherwise via `recoverFromICloud(code:)` after asking for its recovery code) and `keepLocalVault()` (`data-model.md` device state `icloudLocalOnly:<vault>`) to `apps/brega/Sources/Brega/Core/AppState.swift`, detected by comparing `Workspace.vaultTag` with `data-model.md` `Head.vaultTag` (verified: useICloudVault/keepLocalVault; JoinTests D4 cases passed)
- [x] T039 [US1] Add the conflict choice to `apps/brega/Sources/Brega/Navigation/VaultSetupView.swift`, and `JoinTests` cases: replace only after the backup is saved; "Keep" disables sync and shows the `localOnly` status (verified: VaultConflictView sheet; testADifferentVaultInICloudIsNeverMergedOrReplacedSilently, testKeepingTheLocalVaultStopsSync passed)

---

## Phase 8: Polish & Cross-Cutting Concerns

- [x] T041 [P] Update `docs/adr/ADR-023-app-sync-transport-boundary.md` §6 ("Production has no transport until #274") to point at ADR-024, and `apps/brega/README.md` for sync behavior (verified: ADR-023 §6 and apps/brega/README.md updated)
- [ ] T042 (N-07 part verified 2026-12-14: perf_baseline passed, slowest median 38.7 ms; SC-003 join timing Blocked: #249) Check N-07 with sync running (`crates/brega-uniffi/tests/perf_baseline.rs`): `cargo test --release -p brega-uniffi --test perf_baseline -- --ignored --nocapture`, and confirm join timing for SC-003 on the fixture vault
- [x] T043 Run `cargo fmt --check`, `cargo clippy --all-targets --all-features -- -D warnings`, `cargo test --all-features`, `cargo +1.95 check --all-features`, `npx markdownlint-cli2 "**/*.md"`, and the unsigned app test command from AGENTS.md (verified: cargo fmt --check ok; cargo clippy --all-targets --all-features -D warnings ok; cargo test --all-features all ok; cargo +1.95 check --all-features ok; wasm core build ok; npx markdownlint-cli2 0 issues; xcodebuild test -scheme Brega, macOS and iOS 26.5 simulator: 85 tests, 0 failures; BregaUITests 6 of 7 passed on iPhone 17 Pro Max, TasksUITests fails there on the Estimate field's keyboard focus (the task editor is untouched) and passes on iPhone 17 Pro iOS 26.5)
- [ ] T044 **(signed)** Write `apps/brega/Tests/BregaTests/ICloudLiveTests.swift`, skipped unless `BREGA_ICLOUD_TESTS=1`: push, pull, and claim against the development container, plus a plaintext-marker scan of every stored record (SC-004)
- [ ] T045 **(signed)** Run the manual scenarios 1–7 in `specs/001-icloud-sync/quickstart.md` on the owner's iPhone and Mac and a clean device; record results in `specs/001-icloud-sync/plan.md` (Verification) and in #274 / #245

---

## Dependencies & Execution Order

### Phase Dependencies

- **Setup (Phase 1)**: none.
- **Foundational (Phase 2)**: independent of Setup; blocks every story. Inside it: T004 → T005; T006 → T007, T008, T009; T005, T007–T009 → T010 → T011, T012; T013–T015 → T016 → T017 → T018 → T019.
- **US1 (Phase 3)** and **US2 (Phase 4)**: after Foundational. US2 needs two joined devices to be meaningful manually, but its tests use the fake and don't depend on US1.
- **US3 (Phase 5)**: after Foundational; T033 touches the same files as US1 tasks, so do it after T021–T022.
- **US4 (Phase 6)**: after T019.
- **Vault conflict (Phase 7)**: after T021 and T022. T040 moved to Phase 3 (after T022).
- **Polish (Phase 8)**: after the stories in scope.
- **(signed)** tasks T025, T030, T044, T045: blocked on #249.

### Parallel Opportunities

- T002 and T003 with T001.
- T004 and T006 (Rust tests) with T014 and T015 (Swift scaffolding).
- T020, T026, T027, and T031 (test-writing tasks in different files) once Foundational is done.
- T035 alongside US3 work (different files).

---

## Parallel Example: Foundational

```bash
Task: "Write failing tests for sealed headers in crates/brega-core/src/vault/sealed_header.rs"
Task: "Write failing join/feed_reset/adopt scenarios in crates/brega-storage/tests/sync_substrate.rs"
Task: "Create SyncDatabase protocol in apps/brega/Sources/Brega/Core/Sync/SyncDatabase.swift"
Task: "Create FakeSyncDatabase in apps/brega/Tests/BregaTests/FakeSyncDatabase.swift"
```

## Parallel Example: User Story 2

```bash
Task: "focus_two_devices_offline in crates/brega-storage/tests/sync_substrate.rs"
Task: "offline_edits_100_each in crates/brega-storage/tests/sync_substrate.rs"   # same file: run after the one above
Task: "Remote-notification handler in apps/brega/Sources/Brega/App/BregaApp.swift"
```

---

## Implementation Strategy

### MVP (CI-verifiable without #249)

1. Phases 1–2 (plan slices 1–2).
2. Phase 3 without T025, including T040: a new or existing vault claims the zone, and a second device joins over the fake database.
3. **Stop and validate**: `JoinTests`, `CloudKitTransportTests`, and `sync_substrate` pass.

### Incremental delivery (one PR per plan slice)

1. Slice 1 (core): T004–T012, T026, T027.
2. Slice 2 (transport): T013–T019, T035.
3. Slice 3 (app flows): T001–T003, T020–T024, T028, T029, T031–T034, T036–T040, T041.
4. Slice 4 (signed, after #249): T025, T030, T042 (SC-003 timing), T044, T045.

---

## Notes

- [P] tasks = different files, no dependencies on incomplete tasks.
- Leave every change uncommitted; the maintainer commits (AGENTS.md Git policy). This replaces the template's "commit after each task".
- Each slice adds user-facing `Unreleased` entries in `CHANGELOG.md` when it ships behavior (slices 3 and 4).

## Completion rules

- Tick a task only after its check passes, and note the evidence on the task
  line, for example `- [x] T012 … (verified: cargo test -p core passed)`.
- If the implementation contradicts the plan, stop and propose a revision for
  the plan's "Revisions" section instead of changing the design silently.
- Follow the repository's Git policy; don't commit unless `AGENTS.md` allows
  it.

## Phase N+1: Verification and documentation

- [x] TV01 Fill the plan's Verification table with each command, result, and evidence (verified: plan.md Verification table filled 2026-12-14; hardware rows Blocked: #249)
- [x] TV02 Update directly related documentation and the changelog's Unreleased section (verified: ADR-023 §6, apps/brega/README.md, contracts/core-and-swift.md updated; no CHANGELOG entry yet because nothing is visible in a release build until the CloudKit adapter (slice 4))
- [x] TV03 Update the release contract or issue checklists only as far as the evidence supports (verified: no release-contract change warranted; issue checklists not edited (Git and tracker policy); #274 items still need #249)
