# Implementation Plan: iCloud sync and recovery between iPhone and Mac

**Branch**: Not used (Spec Kit's Git extension is not installed; see `AGENTS.md`) | **Date**: 2026-12-14 | **Spec**: [spec.md](spec.md)

**Input**: Feature specification from `specs/001-icloud-sync/spec.md`
(accepted 2026-12-14 with D1: B, D2: B, D3: A, D4: A, D5: A)

**Status**: Accepted 2026-12-14 with ADR-024. Implementation isn't authorized.

## Summary

Make two devices on the same Apple ID share one vault through the owner's
private iCloud, and let a fresh device recover it with the recovery code.

- **Transport**: a CloudKit implementation of ADR-023's `SyncTransport`. The
  feed is ordered by an explicit sequence that each push advances atomically
  (research R1).
- **Fresh devices**: the vault header is stored twice, sealed under the
  recovery code and under the vault key (D1), so a new device can find the
  vault and join or recover it (R4, R9).
- **New core pieces**: sealed-header functions, `join`, feed reset, and
  recovery-slot adoption. Everything else reuses the existing outbox, cursor,
  clone relay, and field merge.
- **App**: iCloud change notifications start a sync while the app is unlocked
  (D2). Settings shows the sync status. A device holding a different vault is
  asked what to do (D4). Focus sessions get convergence tests (D3).
- **Builds**: everything iCloud-specific is opt-in at project generation, so
  unsigned CI builds keep working (R7).

## Technical Context

**Language/Version**: Rust 1.95.0 (core); Swift 5 mode with strict concurrency, Xcode 26 (app)

**Primary Dependencies**: CloudKit, UserNotifications/remote notifications, Security (Keychain), UniFFI 0.33; existing `brega-crypto` (AES-256-GCM, HKDF-SHA256)

**Storage**: SQLCipher vault package (unchanged format); CloudKit private database zone `brega-vault` (new, [ADR-024](../../docs/adr/ADR-024-icloud-sync-records.md))

**Testing**: `cargo test` (unit and `sync_substrate` scenarios), `swift test` (BregaSwift), XCTest in `apps/brega` with a fake CloudKit database. Opt-in live iCloud tests and manual two-device runs need #249.

**Target Platform**: iOS 26 and macOS 26, one SwiftUI target

**Project Type**: Mobile and desktop app over a shared Rust core (UniFFI)

**Performance Goals**: Edits appear on the other device within 1 minute (SC-001). A join of 5,000 tasks and 50,000 events takes 5 minutes or less (SC-003). List and action latency stays under 100 ms during sync (N-07).

**Constraints**:
- iCloud holds ciphertext only (N-01).
- No sync while locked, and no background sync.
- Unsigned CI builds must build and pass without iCloud.
- CloudKit records hold at most about 1 MB of fields.

**Scale/Scope**: One owner, one Apple ID, two devices, one vault. The feed grows by about one blob per sync round with changes.

## Constitution Check

*GATE: Must pass before Phase 0 research. Re-check after Phase 1 design.*

| Principle (constitution / AGENTS.md section) | Status | Notes |
| --- | --- | --- |
| I. AGENTS.md governs | Pass | Plan follows the Invariants and Conventions below. |
| II. Product truth and scope | Pass | Traces to R-07, R-08, N-01, R-13, J6, J7, and release gate 3. Everything is inside `docs/release-v1.md`; no scope change. |
| III. Approval gates | Pass | Spec accepted 2026-12-14. Plan and ADR-024 accepted 2026-12-14; implementation needs separate authorization. |
| IV. Evidence over claims | Pass | Verification table below. Hardware-dependent rows are marked Blocked on #249. |
| V. Git and tracker boundaries | Pass | No branches, commits, or issue edits; the plan suggests PR slices only. |
| VI. Specs are not releases | Pass | Changelog entries land with each PR under `Unreleased`; no version bump. |
| Invariant 1: core has no I/O | Pass | Sealing and the vault tag are pure functions in `brega-core`. CloudKit and Keychain stay in Swift. |
| Invariant 2: client-side encryption | Pass | Blobs and headers are sealed before leaving the core. No key, code, or plaintext reaches iCloud. |
| Invariant 3: additive migrations | Pass | No schema change; new `sync_state` values only. |
| Invariant 4: sync is a state diff | Pass | Ingest only through `sync_apply_pulled`. A feed reset reuses the clone relay. R-13 is unchanged. |
| Invariant 5: timestamps | Pass | No new timestamp columns. |
| Invariant 6: same-field convergence | Pass | Unchanged merge; D3 adds convergence tests. |
| Invariant 7: methodology-neutral | Pass | Not affected. |
| Conventions: errors and secrets | Pass | New errors carry no key material. Recovery code bytes are zeroized after sealing; [spec 002](../002-recovery-code-zeroize/spec.md) delivered this, and [ADR-022 §3](../../docs/adr/ADR-022-vault-format-v3.md#3-recovery-code) "In memory" lists what can't be wiped. |
| Conventions: UniFFI | Pass | New fields use `#[uniffi(default)]`; every new `Workspace` method gets a `BregaWorkspace` wrapper. |
| Releasing / format versions | Pass | New persisted format with its own versions (ADR-024). `FORMAT_VERSION`, `WIRE_VERSION`, and `ENVELOPE_V1` are unchanged. |
| CI and branch protection | Pass | No job renames. The required `CI` check is unaffected, so github-infra needs no change. |

Re-check after Phase 1: still passes. Design added research R13 (sealing
`header-r` for an existing vault needs the code), which keeps ADR-022's rule
that the code is never stored.

## Project Structure

### Documentation (this feature)

```text
specs/001-icloud-sync/
├── spec.md
├── plan.md                 # this file
├── research.md             # R1–R13
├── data-model.md
├── quickstart.md
├── contracts/
│   ├── icloud-records.md   # CloudKit records, cursor, sealed header bytes
│   └── core-and-swift.md   # Rust, UniFFI, and Swift surfaces
├── checklists/requirements.md
└── tasks.md                # /speckit-tasks (not yet created)
docs/adr/ADR-024-icloud-sync-records.md   # Accepted
```

### Source Code (repository root)

```text
crates/brega-core/src/vault/
├── sealed_header.rs        # new: seal/open header-r and header-k, vault_tag
└── mod.rs                  # export
crates/brega-storage/src/
├── vault.rs                # join(), OpenVault::adopt_recovery_slot()
└── sync/transport.rs       # feed_reset()
crates/brega-storage/tests/sync_substrate.rs   # join, feed reset, D3 focus scenarios
crates/brega-uniffi/src/
├── lifecycle.rs            # join_vault_with_key/_with_code, sealed_header_vault_id, seal_icloud_headers, adopt_header, vault_tag
└── sync_transport.rs       # sync_feed_reset
bindings/swift/Sources/BregaSwift/BregaWorkspace.swift   # async wrappers
apps/brega/
├── project.yml             # BREGA_ICLOUD opt-in: entitlements, BREGA_ICLOUD condition, remote-notification mode
├── Brega-iCloud.entitlements                         # new
└── Sources/Brega/
    ├── App/BregaApp.swift                            # app delegate adaptor, remote notifications
    ├── Core/AppState.swift                           # join/recover/conflict phases, transport wiring
    ├── Core/Sync/SyncTransport.swift                 # SyncPage.feedReset
    ├── Core/Sync/SyncCoordinator.swift               # status, feed reset handling
    ├── Core/Sync/SyncDatabase.swift                  # new: protocol + records
    ├── Core/Sync/CloudKitSyncTransport.swift         # new: R1–R3 logic over SyncDatabase
    ├── Core/Sync/CloudKitDatabase.swift              # new, #if BREGA_ICLOUD: CKDatabase adapter
    ├── Core/Sync/VaultDirectory.swift                # new: claim, discovery, reseal
    ├── Navigation/VaultSetupView.swift               # join offer, recover from iCloud, D4 choice
    └── Features/Settings/SettingsView.swift          # sync status, "iCloud recovery isn't set up"
apps/brega/Tests/BregaTests/
├── FakeSyncDatabase.swift                            # new
├── CloudKitTransportTests.swift                      # new
├── JoinTests.swift                                   # new
└── ICloudLiveTests.swift                             # new, opt-in (TEST_RUNNER_BREGA_ICLOUD_TESTS)
```

**Structure Decision**: Existing layout. Pure crypto goes in `brega-core`,
vault lifecycle and sync state in `brega-storage`, FFI in `brega-uniffi`, and
platform code in `apps/brega/Sources/Brega/Core/Sync`.

### Delivery slices (one PR each, in order)

1. **Core**: sealed headers, vault tag, `join`, `feed_reset`,
   `adopt_recovery_slot`, UniFFI and BregaSwift wrappers, and the D3 focus
   scenarios. CI-verifiable.
2. **Transport**: `SyncDatabase`, `CloudKitSyncTransport`, `VaultDirectory`,
   `FakeSyncDatabase`, and tests; `SyncPage.feedReset`; coordinator status.
   CI-verifiable.
3. **App flows**: join offer, recover from iCloud, D4 choice, Settings status
   and recovery setup, and the opt-in `BREGA_ICLOUD` project config. UI-tested
   with the fake.
4. **Signed wiring** (needs #249): the CKDatabase adapter, entitlements,
   subscriptions and remote notifications, live tests, and the manual
   scenarios in [quickstart.md](quickstart.md).

## Complexity Tracking

No constitution violations.

## Architecture decisions

- [ADR-024](../../docs/adr/ADR-024-icloud-sync-records.md) (Accepted
  2026-12-14): CloudKit layout with an explicitly sequenced feed, the epoch
  cursor, and sealed `header-r`/`header-k` records with a vault tag.

## Data, security, and recovery design *(mandatory)*

- **Migrations and compatibility**: No vault schema or header format change.
  The new iCloud format has its own versions (`head.format = 1`, sealed header
  `0x01`, cursor `0x01`). A newer value pauses sync with "needs a newer version
  of brega" rather than guessing. An old build (before this feature) never
  touches iCloud, so mixed builds can't corrupt the zone. R-13 still applies
  to blob contents.
- **Failure and interruption handling**:
  - **Push**: atomic; a conflict retries, and a lost reply re-pushes, which
    the index record makes a no-op.
  - **Pull**: fails closed on a gap or a bad blob, and the cursor stays put.
  - **Join**: happens in `<vault>.joining` and is renamed into place only
    after the full pull. A leftover staging directory is deleted on launch,
    and the join restarts.
  - **D4 replace**: writes and confirms the backup to Files before deleting
    anything.
  - **Zone deleted**: feed reset.
  - **Lock mid-round**: generation fence, so nothing is applied after lock.
- **Security boundaries**:
  - VK crosses into Rust as today (`open_vault_with_key`). The recovery code
    crosses into Rust only to seal or open, and is zeroized there.
  - Sealed headers and blobs are the only bytes Swift sends to CloudKit.
  - The synced key is read only after user presence (unchanged).
  - Silent notifications carry no content, and are ignored unless unlocked.
  - The vault is never uploaded to a different iCloud account (R11).
- **Unchanged guarantees**:
  - Encryption at rest (N-02).
  - Backup and restore (#272), and the clone semantics of ADR-018.
  - The local unlock flow and recovery-code confirmation (ADR-022 §4).
  - The merge rules (ADR-003 amendment).
  - The 16 MiB single-change limit.
  - The dormant server frame API is not used.

## Verification *(mandatory)*

| Criterion | Command or procedure | Result | Evidence |
| --- | --- | --- | --- |
| FR-001 | Manual: CloudKit Console shows zone `brega-vault` only in the private database (quickstart, signed) | Blocked: #249 | CloudKit adapter (T025) not built |
| FR-002 | `xcodebuild test … -only-testing:BregaTests/JoinTests` (zone has `head` → join offer, never create; offline → no create without confirmation) | Passed (fake zone) | JoinTests testASecondDeviceOffersTheICloudVaultAndJoinsIt, testWhenICloudCantBeCheckedCreatingNeedsConfirmation |
| FR-003 | `JoinTests` (synced-key join requires presence; device copy stored) + quickstart scenario 1 | Passed (fake zone); manual Blocked: #249 | JoinTests testASecondDevice…, testCancellingThePresenceCheckStoresNothing |
| FR-004 | `cargo test -p brega-uniffi join_with_code` + `JoinTests` recovery path + quickstart scenario 4 | Passed (fake zone); manual Blocked: #249 | brega-uniffi join_with_key_or_code_from_sealed_headers; JoinTests testAFreshDeviceRecoversWithTheCode |
| FR-005 | `JoinTests` (interrupted join leaves no vault at the real path; staging cleaned on launch) + `cargo test -p brega-storage --test sync_substrate join_` | Passed | JoinTests testAnInterruptedJoinLeavesNoVaultAndIsCleanedUpOnLaunch; sync_transport a_joined_device_pushes_nothing_until_it_has_pulled_then_converges |
| FR-006 | `xcodebuild test … -only-testing:BregaTests/SyncTests` (notification triggers a round only when unlocked) + quickstart scenario 2 | Passed (notification plumbing); manual Blocked: #249 | SyncTests testAnICloudNotificationSyncsOnlyWhileUnlocked; subscription and registration are T030 |
| FR-007 | `cargo test -p brega-storage --test sync_substrate` (existing convergence) + `SyncTests` through `CloudKitSyncTransport` over the fake | Passed | sync_substrate, sync_transport; CloudKitTransportTests testOfflineAndSameFieldEditsConvergeThroughTheICloudFeed |
| FR-008 | `cargo test -p brega-core vault::sealed_header`; `CloudKitTransportTests` plaintext scan of every fake record; `ICloudLiveTests` scan (SC-004) | Passed (fake zone); live Blocked: #249 | brega-core sealed_header tests; CloudKitTransportTests testNothingStoredInTheZoneRevealsPlaintext |
| FR-009 | `CloudKitTransportTests` (conflict retry, lost reply re-push, missing `b-<n>` fails closed, cursor unchanged) | Passed | CloudKitTransportTests (race retry, idempotent re-push, gap fails closed) |
| FR-010 | `SyncTests` status mapping per error + UI test that Settings shows the reason | Passed | SyncTests testEachFailureShowsItsReasonAndSuccessClearsIt; SyncSettingsUITests (iOS 26.5) |
| FR-011 | `CloudKitTransportTests` (`head.format = 2` and sealed header `0x02` pause with "needs a newer version") + existing core envelope tests | Passed | CloudKitTransportTests testAFeedFromANewerBuildIsReportedAsSuch; brega-core newer_version_is_reported_as_too_new |
| FR-012 | `cargo test -p brega-storage adopt_recovery_slot`; `JoinTests` (reset reseals both; old code fails on fresh join) + quickstart scenario 4 | Passed (fake zone); manual Blocked: #249 | sync_transport a_reset_recovery_code_is_adopted_by_the_other_device; JoinTests testAResetCodeRetiresTheOldOneEverywhere |
| FR-013 | `JoinTests` (tag mismatch → choice; "Use the iCloud vault" writes a backup before replacing; "Keep" disables sync) + quickstart scenario 5 | Passed (fake zone); manual Blocked: #249 | JoinTests testADifferentVaultInICloudIsNeverMergedOrReplacedSilently, testKeepingTheLocalVaultStopsSync |
| FR-014 | `cargo test -p brega-storage --test sync_substrate focus_two_devices_offline` | Passed | sync_substrate focus_two_devices_offline (no focus code change) |
| FR-015 | `CloudKitTransportTests` (zone missing / epoch changed → feed reset → full re-upload converges) + quickstart scenario 7 | Passed (fake zone); manual Blocked: #249 | CloudKitTransportTests testADeletedZoneIsClaimedAgainAndEveryDeviceReuploads; sync_transport after_the_feed_is_lost…, a_reset_offers_each_event_once |
| FR-016 | Existing `SyncTests` lock fence + a new case: notification while locked does nothing | Passed | SyncTests testLockingStopsASyncInFlight, testAnICloudNotificationSyncsOnlyWhileUnlocked |
| SC-001 | Quickstart scenario 2, 20 trials timed | Blocked: #249 | |
| SC-002 | `sync_substrate` scenario with 100 + 100 edits and 10 conflicts; repeated by hand | Passed (core); manual Blocked: #249 | sync_substrate offline_edits_100_each |
| SC-003 | Quickstart scenario 1 with the N-07 fixture vault (5,000 tasks, 50,000 events), timed | Blocked: #249 | N-07 core timings passed (perf_baseline, slowest median 38.7 ms) |
| SC-004 | `TEST_RUNNER_BREGA_ICLOUD_TESTS=1 … -only-testing:BregaTests/ICloudLiveTests` | Blocked: #249 | fake-zone scan passed (FR-008) |
| SC-005 | Quickstart scenario 4, recorded in #245 | Blocked: #249 | |
| SC-006 | Quickstart scenario 6 (shortened: hours, not a week) + `CloudKitTransportTests` long outage queue | Passed (fake zone, short outages); manual Blocked: #249 | CloudKitTransportTests testOutagesQueueEditsAndSendThemInOrderLater |
| Lint and build | `cargo fmt --check`; `cargo clippy --all-targets --all-features -- -D warnings`; `cargo test --all-features`; `npx markdownlint-cli2 "**/*.md"`; unsigned app build in CI | Passed | cargo fmt/clippy/test --all-features, +1.95 check, wasm core, markdownlint; app tests macOS and iOS 26.5: 85 passed; UI tests 6/7 on iPhone 17 Pro Max (TasksUITests focus issue there, passes on iPhone 17 Pro) |

## Revisions

<!-- Append approved changes to the plan here instead of rewriting it. -->

### Revision 1 (2026-12-14): analysis remediation

Approved by the maintainer ("yes go ahead") after `/speckit-analyze`.

- **I1**: Spec gains an edge case and an assumption. iCloud recovery (FR-004)
  for a vault created before this feature needs the recovery code entered
  once, or reset (research R13).
- **U2**: Feed compaction is out of scope. ADR-024 notes the feed's growth.
- **C1, C2, U1, I2**: `tasks.md` changes. The existing-vault claim (T040)
  moves into the MVP. T016 adds quota and outage cases. T038 names the key
  path. Phase 1 ships in slice 3 and doesn't block Phase 2.

### Revision 2 (2026-12-14, approved): implementation details

Found while implementing slices 1–3. No requirement, ADR decision, or record
layout changes. Approved by the maintainer on 2026-12-14.

- `join_vault_with_code` returns the existing `BregaVaultRecovered` record
  (same fields as the planned `BregaJoined`).
- The transport doesn't claim a missing zone itself (claiming needs the
  workspace's sealed headers). It throws `feedMissing`; the coordinator's
  `onFeedMissing` hook claims and then resets the feed. Two more hooks:
  `beforeRound` (account and vault-tag check, so nothing from another vault
  is pulled) and `afterRound` (header upkeep). `SyncDatabase` gains
  `accountID()`.
- A claim saves `head` first, then the headers, in two saves: CloudKit can't
  mix conditional and overwrite writes in one atomic save. A later claim
  repairs headers missing after an interruption.
- First-launch states are `AppState.iCloudCheck` on `.welcome`, not new
  `Phase` cases; the vault conflict is a sheet while unlocked.
- Build opt-in: `include` of `icloud.yml` when `BREGA_ICLOUD=YES`; separate
  iOS and macOS entitlements files (the push entitlement's key differs), and
  the background mode via a partial Info.plist (`INFOPLIST_KEY_` doesn't
  cover it).
- `InMemorySyncDatabase` ships in debug builds only, for UI tests
  (`-uiTestingICloud`).
- Tests: T006's scenarios are in `crates/brega-storage/tests/sync_transport.rs`
  (the feed harness); T028 is a new `CloudKitTransportTests` case rather than
  a parameterized `SyncTests`.

## Approval

<!--
  Only the maintainer approves. Implementation needs its own explicit
  authorization, recorded as a separate row.
-->

| Date | Gate | Decision |
| --- | --- | --- |
| 2026-12-14 | Plan | Accepted by the maintainer, with ADR-024 accepted. Tasks and implementation not yet authorized. |
| 2026-12-14 | Implement | Authorized by the maintainer for plan slices 1–3 (every task not blocked on #249). Slice 4 (T025, T030, T044, T045) not authorized. |
| 2026-12-14 | Revision 2 | Approved by the maintainer. |
