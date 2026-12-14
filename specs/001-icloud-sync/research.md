# Research: iCloud sync and recovery between iPhone and Mac

Phase 0 for [plan.md](plan.md). Each entry resolves an unknown from the plan's
Technical Context. The spec's decisions D1–D5 are fixed inputs; these entries
choose how to build them. Facts about Apple frameworks come from Apple's
CloudKit and CryptoKit documentation and must be confirmed against the
development container once #249 lands (see the Verification rows marked
Blocked).

## R1: Keeping the feed in first-push order in CloudKit

ADR-023 requires one append-only feed in first-push order that never skips a
blob. CloudKit's zone change feed (`recordZoneChanges` with a change token)
doesn't document a total order across writers, and a token-based cursor can't
tell "nothing new" from "a record was missed".

- **Decision**: Use an explicit sequence. One custom zone holds a `Head`
  record (`seq`, `epoch`) and one `Blob` record per sequence number, named
  `b-<seq>`. A push is a single **atomic** modify operation in the custom zone
  that saves three records: the new `Blob`, an `Index` record named after the
  blob id, and `Head` with `seq + 1`, using `ifServerRecordUnchanged` on
  `Head`. If another device advanced `Head` first, the operation fails as a
  whole, and the push re-reads `Head` and retries. If the `Index` record
  already exists, the blob is already in the feed, and the push returns
  success with no change. A pull reads `Head`, then fetches `b-<cursor+1>` …
  `b-<head>` by record name, in pages.
- **Rationale**: Gives a total order and exactly-once append with documented
  CloudKit primitives (atomic zone saves and change-tag conflicts), with no
  queries, indexes, or schema-defined sort fields. A gap is visible: a missing
  `b-<n>` below `Head` fails the pull instead of being skipped.
- **Alternatives considered**: Zone change tokens alone, rejected because
  order and completeness are undocumented. A server-side counter isn't
  available in CloudKit. Per-device sub-feeds would need causal staging in the
  core, which ADR-023 explicitly avoids.

## R2: Cursor contents and a vanished or recreated zone (FR-015)

- **Decision**: The cursor the core stores stays opaque to it. The transport
  encodes it as `version(1) ‖ epoch(16) ‖ seq(u64 BE)`. `Head.epoch` is a
  random 16-byte value chosen when the zone is created. On pull:
  - **Zone missing** (`zoneNotFound`, `userDeletedZone`): the transport
    recreates the zone, header records, and `Head` with a new epoch, then
    reports a **feed reset**.
  - **Epoch differs from the cursor's**: another device recreated the zone; the
    transport reports a feed reset.
  - On a feed reset the app calls a new core `sync_feed_reset()`. It clears
    the cursor and relays every event in the log, in log order, before the
    device's own new events, like a clone (ADR-023 §5). It then pulls the new
    feed from the start before pushing.
- **Rationale**: Reuses the clone relay (`reset_for_clone`, pending
  reconcile), which is already tested. Duplicate uploads from several devices
  are harmless because ingest is idempotent by event id.
- **Alternatives considered**: Treating a reset as a fatal error leaves the
  owner with no sync and no clear fix. Re-uploading only own events would lose
  events from a device that is no longer used.

## R3: Large blobs

A CloudKit record holds at most about 1 MB of field data. Blobs are about
512 KiB, but one large change can make a blob up to the 16 MiB batch cap.

- **Decision**: `Blob.data` holds bytes inline when the blob is ≤ 700 KB,
  otherwise a `CKAsset` written from a temporary file that is deleted after
  the save. The record has either `data` or `asset`, never both.
- **Rationale**: Most blobs stay inline (one request); large ones still sync.
  Assets are ciphertext like everything else (N-01).
- **Alternatives considered**: Always using assets doubles requests for the
  common case. Splitting blobs across records adds ordering state.

## R4: Sealed header records (D1)

- **Decision**: Two records, each `version(1) ‖ salt(32) ‖ nonce(12) ‖
  ciphertext`, where the plaintext is `VaultHeader::to_bytes()`:
  - `HeaderR` (recovery): key `HKDF-SHA256(code_bytes, salt,
    "brega/v1/icloud-header-recovery")`.
  - `HeaderK` (vault key): key `HKDF-SHA256(VK, salt,
    "brega/v1/icloud-header-key")`.
  - AES-256-GCM through `brega_crypto::aead` (the only AEAD brega uses), with
    a fresh random nonce per seal and a fresh salt per seal, and AAD
    `"brega-icloud-header" ‖ version ‖ slot tag`.
  - Sealing and opening are pure functions in `brega-core::vault` (no I/O),
    using `brega-crypto` primitives.
- **Rationale**: The recovery code carries 128 random bits, so HKDF is enough
  (the same reasoning as ADR-022 §3); a slow KDF adds nothing against
  guessing. The random salt is the only clear value (spec privacy note). The
  header inside still carries ADR-022's recovery slot, so the existing
  `recover_vault` path unwraps VK unchanged.
- **Alternatives considered**: A plain header (D1 option A) was rejected by
  the maintainer. Wrapping VK directly in the record would duplicate ADR-022's
  slot and drift from it.

## R5: Finding the vault and detecting a different one (D4)

- **Decision**: One fixed zone (`brega-vault`) per Apple ID, since several
  vaults per Apple ID are out of scope. `Head` also stores `vaultTag =
  HKDF-SHA256(vault_id bytes, "", "brega/v1/icloud-vault-tag")[..16]`. A
  device compares its local vault's tag with `Head.vaultTag`; a mismatch is
  D4's "iCloud holds a different vault". Creating `Head` uses a save that
  fails if the record exists, so two devices with different vaults can't both
  claim the zone; the loser sees the D4 prompt.
- **Rationale**: The tag is opaque (it reveals nothing about the vault id
  without already knowing it) and lets a device check identity without any
  key.
- **Alternatives considered**: Opening `HeaderK` to compare vault ids needs
  the iCloud vault's key, which a device with its own vault may not have.

## R6: Change notifications while open (D2)

- **Decision**: A `CKRecordZoneSubscription` on `brega-vault` with
  `shouldSendContentAvailable = true` and no alert, saved once per device.
  The app registers for remote notifications. The delegate (an
  `ApplicationDelegateAdaptor` on iOS, an `NSApplicationDelegate` on macOS)
  calls `SyncCoordinator.syncSoon()` only when the vault is unlocked;
  otherwise it ignores the notification. iOS needs the `remote-notification`
  background mode to deliver silent pushes; the handler does no work when
  locked or backgrounded, so this adds no background sync.
- **Rationale**: Content-free, near-immediate, and quiet when idle (SC-001).
  The existing foreground pull covers coalesced or dropped notifications.
- **Alternatives considered**: Polling, D2 option A, which the maintainer
  rejected.

## R7: Unsigned and CI builds

CI builds and tests the app with `CODE_SIGN_IDENTITY=-` and no team. An app
signed this way with iCloud entitlements fails to launch on macOS, and calling
`CKContainer` without the entitlement traps.

- **Decision**: The iCloud capability is opt-in at project generation.
  - `project.yml` adds `Brega-iCloud.entitlements` and the Swift condition
    `BREGA_ICLOUD` only when `BREGA_ICLOUD=1` is set with
    `BREGA_DEVELOPMENT_TEAM`.
  - Without it, the app builds as today, and `AppState` gets no transport.
  - All CloudKit code is behind `#if BREGA_ICLOUD`, except the transport's
    logic, which is tested through a fake database (R8).
- **Rationale**: Keeps CI and contributor builds green without Apple
  credentials while signed builds sync.
- **Alternatives considered**: A separate target or scheme doubles the
  project; checking entitlements at runtime can't prevent the launch
  failure.

## R8: Testing CloudKit logic without iCloud

- **Decision**: `CloudKitSyncTransport` talks to a small `SyncDatabase`
  protocol (fetch records by name, atomic save with policies, create or
  delete a zone, save a subscription). `CKDatabase` implements it in signed
  builds. An in-memory `FakeSyncDatabase` implements it in `BregaTests`, with
  injectable failures (conflict, zone missing, quota, network, a missing
  `b-<n>`). Tests are opt-in against the real development container: a
  `BREGA_ICLOUD_TESTS=1` environment flag, following the `DeviceTimingTests`
  pattern, skipped in CI.
- **Rationale**: Ordering, dedup, conflict retry, epoch reset, and error
  mapping run in CI on every PR. Only Apple's service behavior needs
  hardware and credentials.
- **Alternatives considered**: Testing only by hand leaves the hardest logic
  unchecked in CI.

## R9: Joining and recovering (FR-003–FR-005)

- **Decision**: New storage function `vault::join(path, header, vk, label)`
  checks that `vk` opens the header's identity (the vault id binds the
  SQLCipher key), creates the package through the existing `create_package`
  with a fresh device identity, and sets pending reconcile, so it pushes
  nothing until it has pulled the whole feed. The app joins into a staging
  path next to the vault, pulls every page, and only then renames it into
  place and stores the keys. An interrupted join deletes the staging package
  on next launch and starts over.
  - **With the synced key**: open `HeaderK` with VK (after the user-presence
    check), then `join`.
  - **With the recovery code**: open `HeaderR`, unwrap VK through the header's
    recovery slot (existing code), then `join`.
- **Rationale**: Restarting is simpler than resuming and SC-003 allows minutes
  for 50,000 events. Renaming after the full pull satisfies FR-005: no partial
  vault ever looks complete.
- **Alternatives considered**: A resumable join needs a "join incomplete"
  flag in the vault and UI for it. Joining in place risks a half-synced vault
  at the real path.

## R10: Recovery-code reset on another device (FR-012)

- **Decision**: After `reset_recovery_code` confirms, the app re-seals and
  saves both header records (overwriting, last writer wins). Other devices
  notice a changed `HeaderK` record on sync, open it with VK, and adopt its
  recovery slot through a new `Workspace::adopt_header(sealed)`. That call
  checks the identity fields match its own header and writes the slot.
- **Rationale**: One recovery code for the whole vault, so the old code stops
  working everywhere, including in local backups made afterwards.
- **Alternatives considered**: Updating only iCloud leaves device-local
  headers, and their backups, on an old code the owner believes is retired.

## R11: iCloud account changes

- **Decision**: On first claim or join, the app stores the iCloud user record
  id's SHA-256 per vault in `UserDefaults`. On `CKAccountChanged`, or a
  mismatch at sync time, sync pauses with the reason "Signed in to a
  different iCloud account". Nothing is uploaded until the original account
  returns. Moving a vault to another Apple ID isn't offered (out of scope).
- **Rationale**: Meets "never uploaded to another Apple ID's iCloud without
  the owner choosing" by never doing it.

## R12: Focus on two devices (D3)

- **Decision**: No code change planned. Add core tests in
  `crates/brega-storage/tests/sync_substrate.rs`: two devices pause, resume,
  and stop the same session while offline in different orders. They must
  converge to one state with one set of credited time blocks (deterministic
  stretch ids), and the total credited time must not exceed the wall-clock
  span. If a test fails, the fix goes in `focus::reconcile`, and that is
  recorded under Revisions.

## R13: Sealing `header-r` needs the recovery code

The key for `header-r` comes from the recovery code, which the app shows once
and doesn't keep. A device can seal it only while it knows the code.

- **Decision**:
  - A new vault seals both header records at creation, while the code is on
    screen.
  - A recovery-code reset seals both again (FR-012).
  - A vault created before this feature uploads `header-k` when it claims the
    zone. Settings then shows "iCloud recovery isn't set up" with two actions:
    "Enter recovery code" (checked against the vault's recovery slot, then
    used once to seal `header-r` and discarded) or "Reset recovery code".
  - Until one of them is done, a fresh device without the synced key can't
    recover from iCloud. It can still restore an encrypted backup file
    (#272).
- **Rationale**: Never stores the code (ADR-022) and doesn't block sync for
  existing vaults.
- **Alternatives considered**: Storing the code, even sealed under VK, adds a
  second copy of the strongest recovery secret. Forcing a reset on upgrade
  retires a code the owner may have printed.
