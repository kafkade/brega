# Quickstart: validating iCloud sync and recovery

How to show [spec.md](spec.md) works end to end. Steps marked **(signed)**
need #249 (Apple Developer Program, iCloud container) and are Blocked until
then. Everything else runs in CI.

## Prerequisites

- Rust toolchain from `rust-toolchain.toml`; Xcode 26; XcodeGen.
- **(signed)** `BREGA_DEVELOPMENT_TEAM` set to the paid team, and the iCloud
  container from #249 in `apps/brega/project.yml`.
- **(signed)** An iPhone and a Mac signed in to the same Apple ID, with iCloud
  Drive and iCloud Keychain on, plus a clean device or simulator signed in to
  the same Apple ID for recovery.

## Automated checks (CI)

```sh
cargo test -p brega-core vault::sealed_header          # header seal/open, wrong code/key, tamper, version
cargo test -p brega-storage --test sync_substrate      # join, feed reset, adopt slot, two-device focus (D3)
cargo test -p brega-uniffi                              # join/recover/reseal through the FFI
cargo xtask xcframework && (cd bindings/swift && swift test)
(cd apps/brega && xcodegen generate && xcodebuild test -project Brega.xcodeproj \
  -scheme Brega -destination 'platform=macOS' CODE_SIGN_IDENTITY=- \
  -only-testing:BregaTests/CloudKitTransportTests -only-testing:BregaTests/SyncTests \
  -only-testing:BregaTests/JoinTests)
```

Expected: everything passes. `CloudKitTransportTests` run the transport
against `FakeSyncDatabase`: ordering, dedup, conflict retry, a missing blob,
epoch reset, large blobs as assets, and error-to-status mapping.

## Signed build

```sh
cd apps/brega
BREGA_ICLOUD=1 BREGA_DEVELOPMENT_TEAM=<team> xcodegen generate
```

**(signed)** Opt-in tests against the development container, with
`TEST_RUNNER_BREGA_ICLOUD_TESTS=1`:

```sh
TEST_RUNNER_BREGA_ICLOUD_TESTS=1 xcodebuild test -project Brega.xcodeproj -scheme Brega \
  -destination 'platform=macOS' -only-testing:BregaTests/ICloudLiveTests
```

Expected: push, pull, and claim work against real CloudKit, and the
plaintext-marker scan of every stored record finds nothing (SC-004).

## Manual scenarios (signed)

1. **Join (Story 1).** On the iPhone, create a vault and add tasks, an area, a
   habit, and a focus session. On the Mac, first launch → "Open your iCloud
   vault" → Touch ID. Expected: every item appears, and relaunch unlocks with
   Touch ID. Time it for SC-003 using a 5,000-task fixture vault.
2. **Both ways and offline (Story 2).** Edit on each device online; then turn
   off networking on both, edit different tasks and the same task title on
   both, and reconnect. Expected: identical data on both; the losing title is
   in history (SC-001, SC-002).
3. **Focus on two devices (D3).** Start a focus session, go offline on both,
   pause on one and stop on the other, then reconnect. Expected: one state on
   both; the credited time appears once.
4. **Recovery (Story 3).** On a clean device with iCloud Keychain off, first
   launch → "Recover with your code". Expected: all data arrives. Reset the
   code on the iPhone, then repeat on another clean device: the old code
   fails and the new one works (SC-005, recorded in #245).
5. **Different vault (D4).** On a device with its own vault, sign in to the
   Apple ID that has another vault. Expected: the choice is offered; "Use the
   iCloud vault" saves a backup to Files first.
6. **Status (Story 4).** Sign out of iCloud on one device and keep editing.
   Expected: Settings shows the reason; edits sync after signing back in
   (SC-006).
7. **Zone deleted (FR-015).** Delete brega's data in iCloud settings. Expected:
   the next sync uploads everything again and both devices still match.
