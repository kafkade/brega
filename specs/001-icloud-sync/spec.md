# Feature Specification: iCloud sync and recovery between iPhone and Mac

**Feature Branch**: Not used (Spec Kit's Git extension is not installed; see `AGENTS.md`)

**Created**: 2026-12-14

**Status**: Accepted 2026-12-14 (D1: B, D2: B, D3: A, D4: A, D5: A). Plan accepted 2026-12-14 ([plan.md](plan.md)); slices 1–3 implemented 2026-12-14, slice 4 blocked on #249. D1 and User Story 1's join without a code replaced 2026-12-26 by [ADR-025](../../docs/adr/ADR-025-shared-kafkade-vault-format.md); see [D1](#d1-how-a-fresh-device-finds-the-vault-and-gets-its-key-header).

**Input**: User description: "Start with #274": the parts of #274 that need a
design. These are the CloudKit transport for the sync loop from #242, a second
device joining the same vault through iCloud, recovery on a fresh device from
the recovery code plus iCloud data, and the two-device focus question carried
over from #237. #274's 14-day dogfood is a recorded run for #245, not a
feature, and stays in #274.

## User Scenarios & Testing *(mandatory)*

### User Story 1 - Set up the second device from iCloud (Priority: P1)

The owner already uses brega on the iPhone. On the Mac, signed in to the same
Apple ID, first launch finds the vault in iCloud. After the owner confirms
with Touch ID (or the Mac password), the Mac opens the same vault and shows
everything already on the iPhone. No recovery code is needed, and no second
vault is created.

*Replaced 2026-12-26 ([ADR-025](../../docs/adr/ADR-025-shared-kafkade-vault-format.md)
D-04): by default the sync key isn't in iCloud Keychain, so the Mac joins by
scanning or typing the recovery code, or by scanning a QR code from the
iPhone. It joins without either only if the owner turned on iCloud Keychain.
No second vault is created either way.*

**Why this priority**: Without it each device creates its own vault, and no
amount of syncing makes them one. Every other story depends on both devices
holding the same vault.

**Independent Test**: Create a vault with tasks, areas, habits, and time on
device A. Install on a clean device B with the same Apple ID, choose the iCloud
vault, and compare every list on B with A.

**Acceptance Scenarios**:

1. **Given** a vault in iCloud and its key in iCloud Keychain, **When** the
   app first launches on another device with the same Apple ID, **Then** it
   offers to open that vault, not to create a new one.
2. **Given** the owner confirms with Face ID / Touch ID or the device
   password, **When** the download completes, **Then** every task, area,
   habit, focus session, and time block from the first device appears, and
   later launches unlock with this device's own biometrics.
3. **Given** the download is interrupted (app quit, network lost), **When**
   the app relaunches, **Then** it resumes or restarts the join, and never
   presents a partial vault as complete.
4. **Given** the owner cancels the user-presence check, **When** the prompt
   closes, **Then** nothing is downloaded or stored and the choice is offered
   again.

---

### User Story 2 - Edits flow both ways, including offline edits (Priority: P1)

The owner captures on the iPhone during the day and plans on the Mac. Changes
made on either device appear on the other once both are online. Edits made
while one or both devices were offline merge without losing any of them.

**Why this priority**: This is journey J6 and requirement R-07, the core
promise of the release.

**Independent Test**: With two joined devices, make edits on each (including
while offline and the same field on both), bring both online, and check that
both devices show the same data and the losing same-field value is in history.

**Acceptance Scenarios**:

1. **Given** both devices online with the app open and unlocked, **When** a
   task is added on one, **Then** it appears on the other without any manual
   action (timing per SC-001; D2).
2. **Given** both devices offline, **When** different tasks are edited on
   each and both reconnect, **Then** both devices show all edits.
3. **Given** the same field edited on both devices while offline, **When**
   they sync, **Then** both show the later edit and keep the other value in
   history.
4. **Given** a task deleted on one device and edited on the other, **When**
   they sync, **Then** the task is deleted on both.
5. **Given** a device running an older brega build, **When** it syncs data
   that includes fields it doesn't know yet, **Then** it applies what it knows
   and keeps the rest, and upgrading later creates no spurious changes (R-13).

---

### User Story 3 - Recover on a fresh device with the recovery code (Priority: P2)

The owner has lost both devices, or a new device can't reach iCloud Keychain.
On a fresh install signed in to the same Apple ID, the owner enters the
recovery code, and brega restores the vault from iCloud data (journey J7).

**Why this priority**: This is R-08's iCloud path and release gate 3 (a
clean-device recovery). Backup-file restore already exists (#272), so this
isn't the only way to recover, which is why it is P2.

**Independent Test**: On a clean device or simulator with no synced key,
choose to recover from iCloud, enter the recovery code, and compare the
restored data with the source device.

**Acceptance Scenarios**:

1. **Given** a vault in iCloud and no synced key on this device, **When** the
   owner enters the correct recovery code, **Then** the vault opens with all
   synced data and the key is stored on this device.
2. **Given** a wrong recovery code, **When** it is entered, **Then** nothing
   is restored and the message is the same as for any wrong code.
3. **Given** the recovery code was reset on another device, **When** a fresh
   device recovers, **Then** the new code works and the old one doesn't.

---

### User Story 4 - See whether sync is working (Priority: P3)

The owner can tell in Settings when this device last synced, or why it can't
sync right now (not signed in to iCloud, iCloud storage full, no network, or
data that needs a newer version of brega).

**Why this priority**: Sync failures must never block local use, but silent
failure makes "no data lost" impossible to trust or verify.

**Independent Test**: Sign out of iCloud (or fill a test account's storage)
and confirm the app keeps working locally, shows the reason in Settings, and
syncs everything once the cause is fixed.

**Acceptance Scenarios**:

1. **Given** sync is working, **When** the owner opens Settings, **Then** the
   time of the last successful sync is shown.
2. **Given** iCloud is unavailable, **When** the owner keeps editing, **Then**
   edits are kept, the reason is shown, and the edits sync after the cause is
   fixed.

---

### Edge Cases

- **A device already has its own vault** (for example, the owner set up the
  Mac before sync existed) **and iCloud holds a different one**: neither vault
  loses data, and nothing is replaced without an explicit choice (D4).
- **First launch while offline, or before iCloud data has arrived**: the app
  doesn't silently create a second vault. It says it couldn't check iCloud and
  lets the owner retry; creating a new vault anyway takes explicit confirmation.
- **A vault created before iCloud sync**: iCloud recovery with the code
  (Story 3) works only after the owner enters the recovery code once, or
  resets it, on a device that has the vault. Until then Settings says iCloud
  recovery isn't set up, and recovery uses an encrypted backup file (#272).
  The code is never stored (ADR-022), so it can't be sealed later without the
  owner (plan Revision 1).
- **iCloud Keychain off on the second device**: the synced key is missing, so
  the recovery code path (Story 3) is offered.
- **Signed out of iCloud, or signed in to a different Apple ID**: sync stops,
  local use continues, and the vault is never uploaded to another Apple ID's
  iCloud without the owner choosing to.
- **iCloud storage full or the service rate-limits requests**: edits stay
  queued and are sent later, in order.
- **Data from a newer brega version**: sync pauses with "needs a newer
  version of brega"; local use continues; nothing is skipped.
- **The iCloud copy is deleted** (for example from the iCloud storage settings
  on the device): devices notice and upload their data again rather than
  assuming it was already sent.
- **A focus session is paused or stopped on both devices while offline**: the
  outcome follows D3, and no focus time is credited twice.
- **A backup restored as a clone** on one device: it uploads its inherited
  history once and merges with the iCloud vault (ADR-023 §5).
- **The app is locked mid-sync**: syncing stops at once and the round's
  results are discarded; nothing syncs while locked.
- **A very large change** (a note of about 16 MiB) can't be sent: the owner
  sees the existing "a change is too large to sync" error rather than a silent
  stall.

## Requirements *(mandatory)*

### Functional Requirements

- **FR-001**: The vault MUST be stored in the owner's private iCloud, readable
  only by brega on devices signed in to that Apple ID.
- **FR-002**: On first launch, if a vault exists in iCloud, the app MUST offer
  to open it. It MUST NOT create a new vault while one exists in iCloud unless
  the owner explicitly confirms.
- **FR-003**: Opening an iCloud vault with the synced key MUST require user
  presence first. It then stores this device's own biometric-protected key,
  as it does today (ADR-022 §4).
- **FR-004**: When no synced key is available, the owner MUST be able to open
  the iCloud vault with the recovery code (J7).
- **FR-005**: A device joining or recovering MUST receive all of the vault's
  synced data before reporting itself complete. An interrupted join MUST
  resume or restart without leaving a vault that looks complete but isn't.
- **FR-006**: The app MUST sync on unlock, on returning to the foreground,
  shortly after local edits, and when an iCloud change notification reports
  another device's changes while the app is open and unlocked (D2). The pull
  on foreground also covers notifications that were missed.
- **FR-007**: Edits made offline on any device MUST reach the others after
  reconnecting. Concurrent edits to the same field MUST converge to the later
  edit with the other value kept in history; a delete MUST beat a concurrent
  edit.
- **FR-008**: Everything brega stores in iCloud MUST be ciphertext or opaque
  identifiers that reveal nothing without the vault key, with no exceptions
  (D1). The vault header a fresh device needs MUST be stored sealed twice:
  once under a key derived from the recovery code (only a random salt in
  clear) and once under the vault key. An automated check MUST confirm that
  no plaintext marker appears in what is stored in iCloud (N-01).
- **FR-009**: An interrupted or failed upload or download MUST lose nothing
  and MUST be retried; no change may be skipped.
- **FR-010**: Sync problems MUST NOT block local use. Settings MUST show the
  last successful sync, or the current reason sync isn't working.
- **FR-011**: Data from a newer brega version MUST pause sync with a message
  asking to update, without skipping or discarding that data.
- **FR-012**: Resetting the recovery code on any device MUST re-seal both
  stored copies of the header in iCloud, so a fresh device recovers with the
  new code and not the old one.
- **FR-013**: When a device already has its own vault and iCloud holds a
  different one, the app MUST NOT replace or merge either without the owner's
  explicit choice (D4). It MUST offer "Use the iCloud vault", which first
  saves an encrypted backup of this device's vault to Files and then replaces
  it, and "Keep this vault", which leaves it local and unsynced.
- **FR-014**: A focus session controlled on two devices while offline MUST
  resolve to one consistent state on both devices, with no focus time
  credited twice. It uses the existing per-field merge and deterministic
  credited stretches, with no device ownership rule (D3).
- **FR-015**: If the iCloud copy disappears, devices MUST detect it and upload
  their data again.
- **FR-016**: Nothing MUST sync while the vault is locked, and locking MUST
  stop a round in progress.

### Key Entities *(include if feature involves data)*

- **Vault in iCloud**: one per vault, in the owner's private iCloud. It holds
  the ordered feed of sealed change batches and the vault header, sealed
  under the recovery code and under the vault key (D1). Its record names are
  opaque.
- **Sealed change batch (blob)**: an encrypted group of changes with an opaque
  id. The feed keeps first-upload order, and uploading the same id again
  changes nothing (ADR-023).
- **Device sync state**: per device, how far it has read the feed (cursor) and
  how much of its own history it has sent (pushed mark), already stored in the
  vault.
- **Vault key copies**: the device-only biometric copy, the iCloud Keychain
  synced copy, and the recovery-code-wrapped copy in the vault header.

## Success Criteria *(mandatory)*

### Measurable Outcomes

- **SC-001**: With both devices online and brega open and unlocked on both, an
  edit on one appears on the other within 1 minute in at least 19 of 20 tries.
- **SC-002**: After 100 offline edits on each device, including 10 conflicting
  edits to the same fields, both devices show identical data after
  reconnecting, with zero lost edits and all 10 losing values in history.
- **SC-003**: A second device joins a vault of 5,000 tasks and 50,000 events
  and shows all of it within 5 minutes on a home broadband connection.
- **SC-004**: An automated check against the development iCloud environment
  finds no plaintext marker in any stored record (N-01).
- **SC-005**: A clean-device recovery from the recovery code plus iCloud data
  succeeds at least once and is recorded (release gate 3).
- **SC-006**: Edits made during a week of iCloud being unavailable all reach
  the other device after reconnecting, with none lost.

## Assumptions

- One owner, one Apple ID, two devices (iPhone and Mac), as in
  `docs/release-v1.md`.
- The Apple Developer Program, the iCloud container, and the app identifiers
  from #249 exist before implementation. Specification and planning don't
  need them, but building and verifying do.
- iCloud Keychain is usually on; the recovery code covers devices where it
  isn't.
- Sync runs while brega is open and unlocked. Syncing while the app isn't
  running or the vault is locked is not expected in v1.
- The core's merge rules, outbox, cursor, and clone handling (ADR-003
  amendment, ADR-023) are reused unchanged unless the plan finds a gap.
- SC-003's 5-minute target is a starting estimate, to be confirmed by
  measurement on the owner's devices.
- FR-004's iCloud recovery path is available once the vault's sealed
  recovery header has been uploaded: at creation, after a reset, or after the
  owner enters the code once for a vault created before this feature.

## Traceability *(mandatory)*

- **Release requirements**: R-07 (iCloud sync), R-08 (recovery from the
  recovery kit plus iCloud data), N-01 (zero-knowledge transport); R-13
  (mixed-version sync) must keep holding. Journeys J6 and J7; release gate 3.
- **Issue**: #274 (items moved there from #242, #243, and #245). Depends on
  #249.
- **Related ADRs**:
  [ADR-003](../../docs/adr/ADR-003-event-sourced-sync.md) (sync and its
  2026-12-01 amendment),
  [ADR-018](../../docs/adr/ADR-018-backup-restore-format-and-modes.md)
  (clone restore),
  [ADR-021](../../docs/adr/ADR-021-iphone-mac-first-product-direction.md)
  (product direction, Model A),
  [ADR-022](../../docs/adr/ADR-022-vault-format-v3.md) (vault header, recovery
  slot, Keychain key model),
  [ADR-023](../../docs/adr/ADR-023-app-sync-transport-boundary.md) (transport
  boundary; names #274 as the CloudKit adapter).

## Current behavior and evidence *(mandatory)*

| Surface | Current behavior | Source |
| --- | --- | --- |
| Transport contract | Swift protocol: `push` a blob and return once durable; `pull(after:)` returns blobs in feed order and never skips one. Only an in-memory fake implements it. | `apps/brega/Sources/Brega/Core/Sync/SyncTransport.swift`; `apps/brega/Tests/BregaTests/InMemorySyncTransport.swift` |
| App wiring | `AppState` takes an optional transport, and production passes none, so the shipping app never syncs. | `apps/brega/Sources/Brega/Core/AppState.swift` (`init`, `forLaunch`) |
| Sync loop | `SyncCoordinator` syncs on unlock, foreground, and after a debounce following local edits. A generation check fences rounds off on lock. It records `lastSyncedAt` and `lastError`, but no screen shows them. | `apps/brega/Sources/Brega/Core/Sync/SyncCoordinator.swift`; ADR-023 §6 |
| Core round | `sync_apply_pulled`, `sync_outbound`, `sync_mark_pushed`, `sync_cursor` seal and open blobs, collect before ingest, and fail closed. | `crates/brega-uniffi/src/sync_transport.rs`; `crates/brega-storage/src/sync/transport.rs` |
| No-plaintext check | An app test asserts no plaintext marker reaches the fake transport. It doesn't run against iCloud. | `apps/brega/Tests/BregaTests/SyncTests.swift` (`testPayloadsHandedToTheTransportHoldNoPlaintext`) |
| First launch | With no local vault the phase is `.welcome`, and the only path is creating a new vault or restoring a backup file; nothing looks in iCloud. | `AppState.refreshPhase`, `AppState.createVault`, `AppState.restoreBackup` |
| Opening a vault | `open_vault_with_key` and `recover_vault` need a local vault package (its header). Backup restore creates a clone with a new device identity. A fresh device can't open a vault from iCloud data today. | `crates/brega-uniffi/src/lifecycle.rs`; `crates/brega-uniffi/src/backup.rs` |
| Key copies | Device-only biometric copy plus an iCloud Keychain synced copy, named by vault id. The synced copy is read only after a user-presence check. | `apps/brega/Sources/Brega/Core/VaultKeyStore.swift`; ADR-022 §4 |
| Recovery slot | The recovery code wraps the vault key in the local header. Resetting the code replaces this device's slot only. | ADR-022 §2–§4; `Workspace::reset_recovery_code` in `crates/brega-uniffi/src/lifecycle.rs` |
| Focus sessions | Synced as `focus_sessions` with per-field merge. Credited time blocks use deterministic ids, and core `focus::reconcile` is written so two devices reconciling the same session agree. Two devices controlling one live session offline hasn't been tested. | `crates/brega-storage/src/sync/registry.rs`; `crates/brega-core/src/domain/focus.rs` |
| Entitlements | No iCloud, CloudKit, or push capability is configured; builds without a team can't use synced Keychain items. | `apps/brega/project.yml` |

## Data, security, and recovery *(mandatory)*

- **Persisted data and migrations**: No vault schema change is expected. The
  cursor and pushed mark already live in `sync_state`. New iCloud records hold
  sealed blobs and two sealed copies of the vault header (D1). The
  app may keep small per-device settings, such as which iCloud vault this
  device uses. The local vault header format doesn't change. The sealed
  header records are a new persisted format, with their own version byte and
  an ADR during planning; any change to the local header or blob envelope
  still needs maintainer approval (ADR-013).
- **Encryption, keys, and secrets**: Blobs are sealed with the vault key before
  they leave the core. The vault key, recovery code, and Secret Key are never
  written to iCloud records, logs, or errors. The header (with its
  recovery-wrapped key slot) leaves the device only sealed, under a key
  derived from the recovery code and under the vault key (D1). If
  sealing or opening fails, nothing is uploaded or applied; there is no
  plaintext fallback.
- **Interruption and recovery**: Uploads and downloads resume from the stored
  cursor and pushed mark (ADR-023). A join or recovery interrupted midway
  either resumes or restarts cleanly, and never shows a partial vault as
  complete. A device whose vault would be replaced (D4) first saves an
  encrypted backup of it to Files. Backup-file restore (#272) stays available
  as an independent recovery path.
- **Privacy**: Apple can see record counts, sizes, and timing, and the random
  salt of the recovery-sealed header; nothing else is readable (D1).
  Notifications and logs carry no task, habit, or focus content. iCloud
  change notifications carry no content. Sync errors shown to the owner name
  the cause without data.

## Out of scope

- Running the 14-day dogfood and recording the recovery drill (tracked in
  #274 and #245; this spec only makes them possible).
- Developer Program enrollment, identifiers, and App Store name (#249).
- Merging two separate vaults into one.
- Sharing a vault with another Apple ID, or several vaults per Apple ID.
- Syncing while the app isn't running or the vault is locked.
- Sync for the dormant CLI, server, or web console, and their frame API.
- A sync activity screen beyond the Settings status line.
- Removing the 16 MiB single-change limit.
- Compacting the iCloud feed. It grows with history, so joining a vault takes
  longer over time; SC-003 is measured on the N-07 fixture.

## Decisions

### D1: How a fresh device finds the vault and gets its key header

A device with only the recovery code needs the vault's header (with the
recovery-wrapped key) before it can derive anything. N-01 says iCloud holds
only ciphertext.

- **Options**:
  - A: Store the header as is in one iCloud record. The key stays wrapped by
    the 128-bit recovery code, but the vault id, versions, creation time, and
    salt are readable by Apple. This is the simplest option, but it needs N-01
    to be reworded to allow non-secret header metadata.
  - B: Store the header sealed twice: once under a key derived from the
    recovery code (with only a random salt in clear), and once under the vault
    key for devices that have the synced key. Discovery uses an opaque record
    name. This meets N-01 as written, but it's more work and both copies must
    be re-sealed on every recovery-code reset (FR-012).
- **Recommendation**: B. It keeps the release contract unchanged, and the
  extra work is contained in the core. Record the format in an ADR during
  planning.
- **Status**: Decided 2026-12-14 by the maintainer: B
- **Replaced**: 2026-12-26 (maintainer), by
  [ADR-025](../../docs/adr/ADR-025-shared-kafkade-vault-format.md), when brega
  adopted the shared
  [kafkade vault format](https://github.com/kafkade/kafkade-core/blob/main/docs/vault-format.md).
  There is no vault key or vault header to seal. A fresh device finds the
  library through the `p` pointer and joins with the recovery code or a
  device QR code
  ([where a library lives](https://github.com/kafkade/kafkade-core/blob/main/docs/vault-format.md#where-a-library-lives)).
  iCloud still holds only ciphertext. This lands in kafkade-core's Phase 3.
  D2 to D5 are unchanged. The plan, contracts and tasks record the build
  under the original D1.

### D2: How changes from the other device arrive while the app is open

- **Options**:
  - A: Keep today's triggers (unlock, foreground, after local edits) and add
    a periodic pull while the app is open and unlocked. No new capability is
    needed, but it is slower and polls even when nothing changed.
  - B: Keep today's triggers and add iCloud change notifications that start a
    round while the app is open and unlocked. This is near-immediate (SC-001)
    and quiet when idle, but it needs the push capability and handling for
    notifications that are missed or merged.
- **Recommendation**: B, with a pull on foreground as the safety net for
  missed notifications. The Mac often stays in the foreground, so A would
  make it feel stale.
- **Status**: Decided 2026-12-14 by the maintainer: B

### D3: A focus session controlled on two devices while offline

- **Options**:
  - A: Keep per-field last-edit-wins and the deterministic credited stretches,
    and add tests that two devices converge with no double credit.
  - B: The device that started a session owns it, and the others can only
    view it until it ends. This avoids conflicts, but it adds a rule that the
    product principles avoid and blocks stopping a session from the other
    device.
- **Recommendation**: A. The core was built for devices that agree on the
  same session; this spec adds the tests and documents the outcome.
- **Status**: Decided 2026-12-14 by the maintainer: A

### D4: A device that already has its own vault when iCloud has a different one

- **Options**:
  - A: Ask. "Use the iCloud vault" first writes an encrypted backup of this
    device's vault to Files, then replaces it; "Keep this vault" leaves it
    local and unsynced.
  - B: Merge the local vault into the iCloud vault. No data is left behind,
    but merging two unrelated vaults is a large, risky feature.
  - C: Upload it as a second vault. This needs several vaults per Apple ID,
    which is out of scope.
- **Recommendation**: A. It loses nothing and needs no new data model, and
  the backup file can be restored or inspected later.
- **Status**: Decided 2026-12-14 by the maintainer: A

### D5: Scope of this spec

- **Options**:
  - A: Transport, second-device join, iCloud recovery, focus decision, and
    sync status (this draft).
  - B: Transport and ongoing sync only, with join and recovery in a second
    spec.
- **Recommendation**: A. Join and recovery use the same iCloud discovery and
  header decisions (D1), and two devices can't sync until one can join.
- **Status**: Decided 2026-12-14 by the maintainer: A

## Approval

<!--
  Only the maintainer approves. Add a row only when the maintainer states the
  approval in the session, then update **Status** at the top
  (Draft → Accepted → Implemented). Accepting a spec doesn't authorize
  planning or implementation.
-->

| Date | Gate | Decision |
| --- | --- | --- |
| 2026-12-14 | Spec | Approved by the maintainer with D1: B, D2: B, D3: A, D4: A, D5: A. Planning not yet authorized. |
| 2026-12-26 | D1, User Story 1 | Replaced by the maintainer with the shared vault format (ADR-025). |
