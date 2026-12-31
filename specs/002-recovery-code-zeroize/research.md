# Research: Keep the recovery code out of memory once it's used

**Spec**: [spec.md](spec.md) | **Plan**: [plan.md](plan.md) | **Date**: 2026-12-31

Each item records a decision, why, and what else was considered. Facts about
the code cite it; facts about UniFFI cite `uniffi_core` 0.33.0
(`src/ffi_converter_impls.rs`, `src/ffi/rustbuffer.rs`).

## R1: How a string crosses between Rust and Swift

- **Facts**:
  - A `String` *returned directly* is lowered with `RustBuffer::from_vec(obj.into_bytes())`:
    the allocation is handed to Swift with no copy. Swift copies it into its
    own `String`, then calls `rustbuffer_free`, which drops the `Vec` in Rust
    **without wiping it**.
  - A `String` *inside a record* is written with `buf.put(obj.as_bytes())`
    into the record's buffer: a **copy**. The original `String` is then
    dropped without wiping, and the record buffer may grow (reallocate) as
    fields are written, leaving freed copies.
  - A `String` *argument* from Swift is copied by Swift into a new Rust
    buffer, then lifted in Rust with `String::from_utf8_unchecked(vec)`: **no
    copy** in Rust. Wrapping it in `Zeroizing` at once covers that
    allocation.
- **Decision**: Use direct returns, never record fields, for a code going
  to Swift. Treat the bridge buffer freed by `rustbuffer_free` and Swift's
  own copies as limits that can't be wiped (FR-008).
- **Rationale**: It's the only way UniFFI moves a string with no copy in
  Rust. UniFFI has no hook to wipe a buffer it frees.
- **Alternatives considered**: a UniFFI custom type (it converts to a
  builtin `String` first, so the same copies remain); returning bytes
  (`Vec<u8>` takes the same paths); a global allocator that wipes on free
  (affects the whole app, out of proportion for one secret).

## R2: Getting a new code out when creating a vault

- **Facts**: `create_vault` returns `BregaVaultCreated { workspace,
  vault_key, recovery_code: String }`, so the code takes the record path
  (R1). `Workspace::reset_recovery_code` already returns a `String`
  directly. The app reaches both only through `BregaSwift`:
  `BregaWorkspace.createVault` returns a tuple `(workspace, vaultKey,
  recoveryCode)` (`bindings/swift/Sources/BregaSwift/BregaWorkspace.swift`).
- **Decision**: Remove `recovery_code` from `BregaVaultCreated`. The new
  workspace keeps the code in an erasing owner, and a new method
  `Workspace::take_new_recovery_code() -> Option<String>` returns it once,
  directly, then forgets it. `BregaWorkspace.createVault` calls it right
  after `createVault` and keeps its tuple, so the app doesn't change.
  **Needs the maintainer's approval with the plan** (it changes the
  `brega-uniffi` surface).
- **Rationale**: It removes two copies Rust never wipes (the dropped
  `String`, the record buffer and its reallocations) and leaves one, the
  bridge buffer, as on the reset path.
- **Alternatives considered**:
  - Keep the field and document the copies: no API change, but two
    avoidable copies stay, against FR-002.
  - A separate exported function returning only the code: it would need
    the vault handle anyway, so it's the method above with more surface.
  - If the take is never called, the code waits in the workspace until it
    is dropped, then is wiped. The wrapper calls it in the same step, so
    that window is the call itself.

## R3: Building the display string

- **Facts**: `RecoveryCode::to_display` builds the 30-character display form
  with `format!`. `format!` sizes its string from the literal pieces, which
  total 4 bytes here, so the string starts too small and grows by
  reallocating, freeing partial copies of the code without wiping them.
  The result is then wrapped in `Zeroizing`
  (`crates/brega-core/src/vault/recovery.rs`).
- **Decision**: Build it in a `Zeroizing<String>` pre-sized to 30 bytes and
  fill it with `push_str` and `push`, as `parse` already does for its
  normalized copy. A test checks the length and capacity are both 30.
- **Rationale**: A pre-sized string never reallocates, so its only copy is
  the one that is wiped.
- **Alternatives considered**: `String::with_capacity` plus `write!`: also
  works, but `push_str` is simpler and matches `parse`.

## R4: Handing the code over without a copy

- **Facts**: Both create and reset call `code.to_display().to_string()`,
  which clones the erasing string into a plain one and wipes the original:
  the clone is never wiped (`crates/brega-uniffi/src/lifecycle.rs`).
- **Decision**: One helper in `brega-uniffi` moves the allocation out of the
  `Zeroizing<String>` with `std::mem::take`, leaving an empty string behind,
  and returns it for UniFFI to lower by move. A test checks that the
  returned string has the same address as the erasing one it came from.
- **Rationale**: The bytes then exist once, in the allocation that becomes
  the bridge buffer (R1).
- **Alternatives considered**: `to_string()` (the clone this removes).

## R5: Scratch values in the codec

- **Facts**: `brega_crypto::base32::encode` and `decode` are pre-sized and
  `decode` wipes its buffers, but both keep the bits being converted in a
  local `u64` (`buf`) that isn't wiped.
- **Decision**: Wipe `buf` (and `bits`) with `zeroize` at the end of both
  functions. Document that registers and stack copies the compiler makes
  can't be guaranteed wiped.
- **Rationale**: It's cheap, and it is the last scratch copy in the core
  that code can reach.
- **Alternatives considered**: Leave it, as most crates do: rejected,
  because FR-001 asks for every copy the core can wipe.

## R6: The app side

- **Facts**: `AppState.pendingRecoveryCode` is set on create and reset and
  cleared in `confirmRecoveryCode` and `lock()`
  (`apps/brega/Sources/Brega/Core/AppState.swift`). `sealForICloud` stores
  only the sealed header (ciphertext) in `UserDefaults`. No code screen
  writes the code to files, preferences or logs. Existing tests already
  read `pendingRecoveryCode` (`UnlockFlowTests`, `JoinTests`).
- **Decision**: No app code changes unless the audit finds a gap. Add one
  test in `BregaTests` that creates a vault, confirms the code, locks, and
  then checks that `pendingRecoveryCode` is nil and that the code appears in
  no file under the test's vault and support folders and in no
  `UserDefaults` value (SC-003). Search the unified log by hand
  (quickstart).
- **Rationale**: Swift can't wipe strings; holding the code briefly and
  never writing it is what the app can do, and the test keeps it so.
- **Alternatives considered**: Hold the code as `Data` in Swift and wipe it
  with `resetBytes`: SwiftUI's `Text` and the confirmation still need
  `String` copies, so it would add complexity and claim more than it gives.

## R7: Where the limits are written, and how they carry over (D1: B)

- **Decision**: Add a short "In memory" paragraph to ADR-022 §3 saying what
  is wiped and what can't be (the bridge buffer, Swift strings and text
  fields, copies the owner makes, compiler copies), linking this spec.
  Spec 001's plan row "Conventions: errors and secrets" links it too.
  With the maintainer's go-ahead at implementation, a comment on #308
  asks that the shared code's adoption meet FR-001 to FR-008.
- **Rationale**: ADR-022 §3 is where the code is defined (the issue's
  suggestion), and a comment on #308 is how D1's carry-over reaches the
  shared work without editing ADR-025.
- **Alternatives considered**: An ADR-025 amendment: heavier than needed
  for a check list.

## R8: Found while auditing, out of scope

- **Facts**: `BregaVaultCreated.vault_key` and `BregaVaultRecovered.vault_key`
  are `Vec<u8>` record fields, so the Vault Key takes the copying record
  path too (R1).
- **Decision**: Out of scope (the spec covers the recovery code). Suggest a
  follow-up issue to the maintainer; under ADR-025 the database key becomes
  device-only and is handled by kafkade-core.
