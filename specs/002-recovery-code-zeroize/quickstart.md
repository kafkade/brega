# Quickstart: validating spec 002

**Spec**: [spec.md](spec.md) | **Plan**: [plan.md](plan.md) | **Date**: 2026-12-31

How to check the feature end to end. What each copy of the code should do
is in [data-model.md](data-model.md); the interface is in
[contracts/ffi-recovery-code.md](contracts/ffi-recovery-code.md).

## Prerequisites

- macOS with Xcode 26 and XcodeGen, Rust 1.95 (pinned).
- From the repository root, `cargo xtask xcframework` after any Rust change.
- No other project's UI tests running on the same simulator.

## 1. Core (Rust)

```sh
cargo test -p brega-core vault::recovery
cargo test -p brega-crypto base32
cargo test -p brega-uniffi
cargo clippy --all-targets --all-features -- -D warnings
```

Expected: all pass, including the new tests:

- the display form is 30 characters with a capacity of 30 (no
  reallocation, R3);
- the handover returns the same allocation it was given (R4);
- `take_new_recovery_code` returns the code once after `create_vault`, then
  `None`, and the code opens the vault with `recover_vault`;
- malformed and wrong codes are rejected with today's messages on every
  path.

## 2. Swift wrapper

```sh
(cd bindings/swift && swift test)
```

Expected: all pass. `createVault` still returns a 30-character code that
recovers, seals and restores, as the existing tests check.

## 3. App

```sh
cd apps/brega && xcodegen generate
xcodebuild test -project Brega.xcodeproj -scheme Brega \
  -destination 'platform=macOS' CODE_SIGN_IDENTITY=-
```

Expected: all pass, including the new test that creates a vault, confirms
the code and locks, then finds `pendingRecoveryCode` nil and the code in no
file under the test's folders and in no `UserDefaults` value (SC-003).

## 4. Unified log, files and preferences (by hand)

The macOS app keeps its vault in `~/Library/Application Support/brega/`, the
owner's real one. Do this on a Mac user account with no brega vault, or move
an existing one aside first and put it back afterwards.

1. Run the app on macOS, create a vault, note the code, and confirm it.
2. In Settings, replace the code, and confirm the new one.
3. Search the log for each code, with and without dashes:

   ```sh
   log show --last 10m --predicate 'process == "Brega"' | grep -c '<code>'
   ```

4. Search the app's files and preferences for each code:

   ```sh
   grep -rIl '<code>' ~/Library/Containers/com.kafkade.brega 2>/dev/null | wc -l
   grep -rIl '<code>' ~/Library/Application\ Support/brega ~/Library/Preferences/com.kafkade.brega.plist 2>/dev/null | wc -l
   defaults read com.kafkade.brega 2>/dev/null | grep -c '<code>'
   ```

   Unsigned local builds aren't sandboxed, so their files live in Application
   Support rather than the container; check the path the build uses.

Expected: `0` for each.

## 5. Review

Walk the tables in [data-model.md](data-model.md) against the diff. Every
row marked **Fix** is fixed, and every **Limit** row is in ADR-022 §3's "In
memory" paragraph (SC-001, SC-004).
