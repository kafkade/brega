# Implementation Plan: Keep the recovery code out of memory once it's used

**Branch**: `002-recovery-code-zeroize` | **Date**: 2026-12-31 | **Spec**: [spec.md](spec.md)

**Input**: Feature specification from `specs/002-recovery-code-zeroize/spec.md`
(accepted 2026-12-31, D1: B)

## Summary

The core already wipes the recovery code on the way in: every entry point
wraps the typed code in an erasing owner, and the parser and decoder are
pre-sized and wiped. The copies it doesn't wipe are all on the way out,
when a new code is made:

1. `to_display` builds the display form with `format!`, which grows by
   reallocating and frees partial copies (research R3);
2. create and reset clone that form with `to_string()` (R4);
3. create returns the code inside a UniFFI record, which copies it into the
   record buffer and drops the original unwiped (R1, R2);
4. the base32 codec's bit buffer isn't wiped (R5).

The plan fixes all four in Rust, moves the new code out of
`BregaVaultCreated` into a one-time `Workspace::take_new_recovery_code()`
that `BregaSwift` calls for the app, adds tests, and documents what can't be
wiped (the bridge buffer, Swift strings, compiler copies) in ADR-022 §3. The
app's code doesn't change; one new app test guards that the code is never
written down.

## Technical Context

**Language/Version**: Rust 1.95.0 (pinned); Swift 5 mode, Xcode 26

**Primary Dependencies**: `zeroize` (already used), UniFFI 0.33

**Storage**: None changed

**Testing**: `cargo test` (unit tests next to the code); `swift test` in
`bindings/swift`; XCTest in `apps/brega/Tests/BregaTests`

**Target Platform**: iOS 26 and macOS 26 (`apps/brega`); the core on every
platform it builds for

**Project Type**: Rust core with a UniFFI facade and a SwiftUI app

**Performance Goals**: None; a 30-byte string per create or reset

**Constraints**: No change the owner can see (FR-009); no format change; the
`BregaSwift` API stays source-compatible for the app

**Scale/Scope**: About 6 Rust functions in 3 crates, 1 Swift wrapper
method, 1 app test, 2 docs

## Constitution Check

*GATE: Must pass before Phase 0 research. Re-check after Phase 1 design.*

| Principle | Status | Notes |
| --- | --- | --- |
| I. AGENTS.md governs | Pass | Followed throughout |
| II. Product truth and scope | Pass | R-01 and R-08 unchanged; the spec cites them |
| III. Approval gates | Pass | Spec accepted 2026-12-31 with D1: B. This plan waits for its own approval, and implementation for separate authorization |
| IV. Evidence over claims | Pass | Every FR and SC has a command or procedure below |
| V. Git and tracker boundaries | Pass | Nothing committed; the comment on #308 waits for the maintainer's go-ahead |
| VI. Specs are not releases | Pass | No version or tag; no changelog entry (nothing the owner sees) |
| Invariant 1: zero I/O in brega-core | Pass | `to_display` stays pure |
| Invariant 2: client-side encryption, no secrets to disk or logs | Pass | The aim of the feature |
| Invariant 2: don't extend formats ADR-025 replaces | Pass | No format changes; D1: B carries the requirements to the shared code |
| Conventions: errors and secrets | Pass | Errors unchanged and code-free; secrets in erasing owners |
| Conventions: UniFFI | Justified | A record field is removed, not added with a default; see Complexity Tracking |
| Conventions: UniFFI (expose new `Workspace` methods through `BregaSwift`) | Justified | The take method is reached only through `BregaWorkspace.createVault`; see Complexity Tracking |

Re-check after Phase 1: no change. The contract keeps the app's API.

## Project Structure

### Documentation (this feature)

```text
specs/002-recovery-code-zeroize/
├── spec.md
├── plan.md                       # this file
├── research.md                   # R1–R8
├── data-model.md                 # the audit: every copy of the code, per path
├── quickstart.md
├── contracts/
│   └── ffi-recovery-code.md      # brega-uniffi and BregaSwift changes
├── checklists/
│   └── requirements.md
└── tasks.md                      # /speckit-tasks, not yet
```

### Source Code (repository root)

```text
crates/brega-crypto/src/base32.rs          # wipe the bit buffer (R5)
crates/brega-core/src/vault/recovery.rs    # pre-sized to_display (R3)
crates/brega-uniffi/src/lifecycle.rs       # handover helper, record field, take method (R2, R4)
crates/brega-uniffi/src/workspace.rs       # the workspace holds the new code until taken (R2)
bindings/swift/Sources/BregaSwift/BregaWorkspace.swift   # createVault takes the code (R2)
apps/brega/Tests/BregaTests/               # new test: the code is never written down (R6)
docs/adr/ADR-022-vault-format-v3.md        # §3 "In memory" (R7)
specs/001-icloud-sync/plan.md              # link from "Conventions: errors and secrets" (R7)
```

**Structure Decision**: Existing crates and files only; no new modules.

## Complexity Tracking

| Violation | Why Needed | Simpler Alternative Rejected Because |
| --- | --- | --- |
| `BregaVaultCreated.recovery_code` is removed, though AGENTS.md says to add record fields with defaults so Swift initializers keep compiling | A record field is copied by UniFFI and the original dropped unwiped (R1); only a direct return avoids that | Keeping the field leaves two avoidable copies (FR-002). Only `BregaSwift` reads the record, and it changes in the same commit |
| `Workspace::take_new_recovery_code()` isn't exposed as a public `BregaWorkspace` method, though AGENTS.md says to expose new `Workspace` methods through `BregaSwift` | Only `BregaWorkspace.createVault` may take the code, right after creating the vault; a public method would let other code take it first, leaving `createVault` with nothing to show | Exposing it adds a way to lose the only copy the app shows, with no caller that needs it; the method is reached through `BregaSwift` via `createVault` |

## Architecture decisions

- None. The choices are local to this feature and recorded in
  [research.md](research.md). R2 (moving the code out of the record) is the
  one to approve with this plan.

## Data, security, and recovery design *(mandatory)*

- **Migrations and compatibility**: Unchanged. No schema, header, backup,
  wire or envelope change. The UniFFI change is source-compatible for the
  app through `BregaSwift`; the generated bindings are rebuilt by
  `cargo xtask xcframework`.
- **Failure and interruption handling**: Every path that takes a typed code
  wraps it before parsing, so error returns wipe it (unchanged). If
  `create_vault` succeeds but the take is never called, the code stays in
  the workspace's erasing owner until the workspace is dropped. The wrapper
  takes it in the same blocking step, so only a crash between the two calls
  leaves it, and then the process is gone. The take can't return `nil`
  right after `create_vault`, because nothing else holds the new workspace
  yet; if a bug ever made it, the wrapper throws before the app stores the
  key, which leaves a vault no code opens, the same state as any create
  that fails after writing the vault today. A test pins that the take
  succeeds once after create.
- **Security boundaries**: The code crosses Rust → Swift as a direct
  `String` return only (create via the take method, reset), and Swift →
  Rust as a `String` argument wrapped at once. What remains unwiped is listed
  in [data-model.md](data-model.md) as **Limit** and goes into ADR-022 §3.
- **Unchanged guarantees**: How the code is made, shown, confirmed and
  checked; which codes are accepted; error messages; the sealed iCloud
  headers; the Vault Key's handling (R8: out of scope).

## Verification *(mandatory)*

| Criterion | Command or procedure | Result | Evidence |
| --- | --- | --- | --- |
| FR-001 | Review against [data-model.md](data-model.md) "Paths that take a typed code"; `cargo test -p brega-uniffi` (wrong and malformed codes on recover, join, seal, restore) | Pass | T012 review: `parse_code` and `restore_backup` wrap the typed code at once; `base32::decode`'s bit buffer is now wiped; `cargo test -p brega-uniffi` 28 passed (wrong and malformed codes on recover, join, seal, restore) |
| FR-002 | New tests: display form length and capacity are 30 (`brega-core`); the handover keeps the same allocation and leaves the owner empty; `take_new_recovery_code` returns the code once (`brega-uniffi`) | Pass | `display_is_built_in_one_allocation` failed first (capacity 32), then passed; `a_new_code_is_handed_over_without_a_copy` (same address, owner left empty) and `a_created_vault_gives_its_code_once` pass |
| FR-003 | Existing `cargo test -p brega-core sealed_header` | Pass | `cargo test --all-features` 488 passed, including `sealed_header` |
| FR-004 | Existing error-message tests in `brega-uniffi`; review: no `Debug` or log of the code | Pass | T012 review: `Workspace`'s `Debug` omits the new field; the new error text holds no code; no log calls added |
| FR-005 | New `BregaTests` test: `pendingRecoveryCode` is nil after confirming and after locking | Pass | `testTheCodeIsReleasedAndNeverWrittenDown`: nil after confirming and after locking (macOS 87/0, iOS 26.5 87/0) |
| FR-006 | Same test: the code is in no file under the test's folders and no `UserDefaults` value; quickstart §4 for the unified log | Pass (log by proxy; real app blocked) | Same test searches the test's files and preferences (negative control failed as expected); unified log after the test run: 430 lines, 0 code-shaped matches. Blocked: the real app's files and preferences (T015) need the maintainer's Mac session |
| FR-007 | [data-model.md](data-model.md) covers create, reset, recover, join, seal (three callers) and restore | Pass | data-model.md covers create, reset, recover, join, seal (three callers) and restore; T012 and T020 walked it |
| FR-008 | ADR-022 §3 "In memory" lists every **Limit** row | Pass | ADR-022 §3 "In memory" lists every Limit row |
| FR-009 | `cargo test --all-features`; `(cd bindings/swift && swift test)`; app tests on macOS and the iOS 26.5 simulator; UI tests as in CI | Pass | `cargo test --all-features` 488/0; `swift test` 16/0 unchanged; app tests macOS 87/0 and iOS 26.5 87/0; UI tests 5/5 on the first try |
| SC-001 | Quickstart §5: every **Fix** row is done | Pass | T020: every Fix row is in the diff |
| SC-002 | Same commands as FR-009. Existing tests change only to read the new code with `take_new_recovery_code()` (Rust) or not at all (Swift and the app) | Pass | Same as FR-009; only the Rust tests in `brega-uniffi/src/lib.rs` changed, to take the code once |
| SC-003 | FR-006's test and quickstart §4 | Pass (in part) | As FR-006: 0 in the test's files, preferences and the log; the real app's container is T015 (blocked) |
| SC-004 | Quickstart §5: every **Limit** row is in ADR-022 §3 | Pass | T020: every Limit row is in ADR-022 §3 |

## Revisions

- 2026-12-31, after `/speckit-analyze`, at the maintainer's request: SC-002
  now allows existing Rust tests to read a new code through the take method
  (F1); FR-005 names locking as the only other way the code is released, since
  quitting ends the process (A1); the take method stays internal, justified in
  Complexity Tracking (D1); tasks reordered (the helper first, `pub(crate)`),
  with citations and checks added (F2, U1, C1, G1, G2, U2, U3).

## Approval

| Date | Gate | Decision |
| --- | --- | --- |
| 2026-12-31 | Plan | Approved by the maintainer, including R2 (the recovery code leaves `BregaVaultCreated` for a one-time take method). Implementation not yet authorized |
| 2026-12-31 | Implement | Authorized by the maintainer (`/speckit-implement`) |
