# Quickstart: validating spec 003

**Spec**: [spec.md](spec.md) | **Plan**: [plan.md](plan.md) | **Date**: 2026-12-31

What each piece should do is in [data-model.md](data-model.md) and
[contracts/ffi-library.md](contracts/ffi-library.md).

## Prerequisites

- macOS with Xcode 26 and XcodeGen; Rust 1.95 (pinned).
- kafkade-core pinned to the release named in the plan (`v0.4.0`, rechecked
  after kafkade-core#25).
- A signing team for runs outside tests (a free Personal Team works); an iPhone
  with Developer Mode for the device checks.
- No other project's UI tests running on the same simulator.

## 1. Rust and the shared checks

```sh
cargo test --all-features
cargo test -p brega-storage --test shared_checks
cargo test -p brega-storage --test sync_substrate
cargo clippy --all-targets --all-features -- -D warnings
cargo clippy --workspace --all-targets --all-features -- -D warnings
cargo deny --all-features check
```

Expected: all pass. The library tests cover create, open, every refusal,
interrupted creation, join and backup round trips (erase after Phase 10); the shared checks
C1–C4 pass; the dormant crates still build.

## 2. Swift wrapper and app

```sh
cargo xtask xcframework && (cd bindings/swift && swift test)
cd apps/brega && xcodegen generate
xcodebuild test -project Brega.xcodeproj -scheme Brega \
  -destination 'platform=macOS' CODE_SIGN_IDENTITY=-
```

Expected: all pass, including the app-state tests for waiting, each refusal,
the earlier-build vault, and a join or restore making a new library; erase
after tasks Phase 10 (plan Revision 2).

## 3. UI tests (iOS 26.5 simulator)

Run `BregaUITests` as CI does, then the accessibility audits. Expected:
onboarding, unlock and the new refusal screens pass (the erase confirmation
after Phase 10), and the audit covers the refusal screen.

## 4. On a device (by hand)

1. Install on an iPhone, create a library, add a task, relaunch, unlock with
   Face ID: the task is there.
2. Check the library folder's protection class reads back
   `completeUntilFirstUserAuthentication`, and that it's excluded from
   backups.
3. Join from a second device through iCloud, and restore a backup on a third
   device: each gets a new library and key; the data is there.
4. Restore the iPhone from its own iCloud device backup: the library isn't in
   the backup (D2), so brega starts at the welcome screen, and you bring the
   data back from iCloud or a brega backup. ("Waiting for this device's key"
   is covered by the app tests, which remove the key from a test Keychain.)
5. On a test device with an earlier build's vault: brega refuses it and
   changes nothing. Until Phase 10 adds the erase, remove
   `Application Support/brega/brega.bregavault` by hand (on iPhone, delete
   and reinstall the app) to start over.

## 5. Timings

Rerun the core baseline and the Mac device timings from
`docs/perf-a11y-baseline.md`. Expected: still under 100 ms (N-07).
