---

description: "Tasks for spec 002: keep the recovery code out of memory once it's used"
---

# Tasks: Keep the recovery code out of memory once it's used

**Input**: Design documents from `specs/002-recovery-code-zeroize/`

**Prerequisites**: [plan.md](plan.md) (approved 2026-12-31), [spec.md](spec.md) (accepted 2026-12-31, D1: B), [research.md](research.md), [data-model.md](data-model.md), [contracts/ffi-recovery-code.md](contracts/ffi-recovery-code.md), [quickstart.md](quickstart.md)

**Tests**: Included. The plan's Verification table names a test for FR-002, FR-005 and FR-006, and FR-001 and FR-009 rely on the existing tests passing.

**Organization**: Tasks are grouped by user story. Each story can be checked on its own.

## Format: `[ID] [P?] [Story] Description`

- **[P]**: Can run in parallel (different files, no dependencies)
- **[Story]**: Which user story this task belongs to (US1, US2, US3)

## Path Conventions

Rust crates under `crates/`, the Swift wrapper under `bindings/swift/`, the
app under `apps/brega/`, docs under `docs/` and `specs/`.

## Phase 1: Setup

**Purpose**: A known-good starting point

- [x] T001 Record the baseline: run `cargo test --all-features` and `cargo clippy --all-targets --all-features -- -D warnings` from the repository root, and `cargo xtask xcframework && (cd bindings/swift && swift test)` (verified 2026-12-31: cargo test 485 passed, 0 failed; clippy clean; swift test 16 passed)

---

## Phase 2: Foundational

None. Each story works in files of its own; User Story 1's Swift wrapper task
depends on its own Rust tasks only.

---

## Phase 3: User Story 1 - The core keeps no copy of a code it has used (Priority: P1) 🎯 MVP

**Goal**: Every **Fix** row in [data-model.md](data-model.md) is fixed: the core
leaves no unwiped copy of a new code, and keeps wiping typed codes on every
path.

**Independent Test**: `cargo test -p brega-crypto -p brega-core -p brega-uniffi`
passes with the new tests below, and `(cd bindings/swift && swift test)` passes
unchanged; review the diff against the **Fix** rows.

### Tests for User Story 1

- [x] T002 [P] [US1] In `crates/brega-core/src/vault/recovery.rs` tests, add a test that `RecoveryCode::to_display` returns 30 characters with a capacity of 30, matching the `XXXXX-XXXXX-XXXXX-XXXXX-XXXXXX` shape (data-model.md: *Recovery code*; research R3) (verified: failed first with capacity 32 under `format!`, then `cargo test -p brega-core vault::recovery` 4 passed)
- [x] T003 [P] [US1] In the `brega-uniffi` tests (`crates/brega-uniffi/src/lib.rs`, `#[cfg(test)]` module), add tests that (a) the handover helper from T006 (`pub(crate)`, reachable from the crate's tests) returns a `String` with the same `as_ptr()` as the `Zeroizing<String>` it took, and leaves that owner empty (research R4); (b) after `create_vault`, `take_new_recovery_code()` returns a 30-character code once, then `None`, and that code opens the vault with `recover_vault` (contracts/ffi-recovery-code.md); (c) a workspace from `open_vault_with_key` returns `None` (verified: `a_new_code_is_handed_over_without_a_copy` and `a_created_vault_gives_its_code_once` pass in `cargo test -p brega-uniffi`, 28 passed)

### Implementation for User Story 1

- [x] T004 [P] [US1] In `crates/brega-crypto/src/base32.rs`, wipe the `buf` and `bits` locals with `zeroize` before `encode` and `decode` return, on every return path (research R5) (verified: `buf` is a `Zeroizing<u64>` in both functions, wiped on every return; `bits` is only a count and holds no code data, so it is left as is; `cargo test -p brega-crypto base32` 7 passed)
- [x] T005 [US1] In `crates/brega-core/src/vault/recovery.rs`, rewrite `RecoveryCode::to_display` to build a `Zeroizing<String>` pre-sized to 30 bytes with `push_str` and `push`, replacing `format!` (research R3); keep the output identical (data-model.md: *Recovery code*, display form: 30 characters, five dash-separated groups) (verified: `display_is_built_in_one_allocation` and `display_parses_back_in_any_spelling` pass)
- [x] T006 [US1] In `crates/brega-uniffi/src/lifecycle.rs`, add a `pub(crate)` helper that moves the `String` out of a `Zeroizing<String>` with `std::mem::take` (no clone) for a direct return, with a comment saying why (research R4); use it in `Workspace::reset_recovery_code` instead of `to_display().to_string()` (verified: `hand_over` is `pub fn` in the private `lifecycle` module, which is crate-visible; clippy's `redundant_pub_crate` rejects `pub(crate)` there. Reset uses it)
- [x] T007 [US1] Add a `new_recovery_code: Mutex<Option<Zeroizing<String>>>` field to `Workspace` in `crates/brega-uniffi/src/workspace.rs`, empty in `Workspace::new`, with a crate-private setter, and keep it out of the `Debug` impl; add the exported method `take_new_recovery_code(&self) -> Option<String>` that takes the value and hands it over with T006's helper (contracts/ffi-recovery-code.md). If the lock is poisoned, return `None` (the wrapper then throws `InvalidState`), failing closed like the other workspace locks (verified: the field, `hold_new_recovery_code` and the `Debug` exclusion are in `workspace.rs`; the exported `take_new_recovery_code` sits next to `reset_recovery_code` in `lifecycle.rs`'s exported `impl Workspace`, beside the helper it uses. A poisoned lock returns `None`)
- [x] T008 [US1] In `crates/brega-uniffi/src/lifecycle.rs`, remove `recovery_code` from `BregaVaultCreated` and its doc comment; make `create_vault` store `code.to_display()` in the new workspace with T007's setter instead (research R2, contracts/ffi-recovery-code.md); update the doc comments of `create_vault` and the record (verified: `cargo test -p brega-uniffi` 28 passed)
- [x] T009 [US1] Update every Rust use of `BregaVaultCreated.recovery_code` in `crates/brega-uniffi/src/lib.rs` tests (and any other crate found by `grep -rn "recovery_code" crates/brega-uniffi`) to call `take_new_recovery_code()`; then run `cargo test -p brega-crypto -p brega-core -p brega-uniffi` and `cargo clippy --all-targets --all-features -- -D warnings` (verified: 12 uses in `lib.rs` tests now take the code once after `create_vault`; `cargo test -p brega-crypto -p brega-core -p brega-uniffi --all-features` 230 passed; `cargo clippy --all-targets --all-features -- -D warnings` clean)
- [x] T010 [US1] In `bindings/swift/Sources/BregaSwift/BregaWorkspace.swift`, make `createVault(path:deviceLabel:)` call `takeNewRecoveryCode()` on the new handle inside the same `performStatic` closure, throwing `BregaError.InvalidState` if it returns `nil`, and return the same tuple (contracts/ffi-recovery-code.md); update its doc comment (verified: builds; the closure returns the record and the code together)
- [x] T011 [US1] Run `cargo xtask xcframework && (cd bindings/swift && swift test)`; existing tests that read `created.recoveryCode` in `bindings/swift/Tests/BregaSwiftTests/BregaSwiftTests.swift` must pass without changes (verified: `cargo xtask xcframework` succeeded; `swift test` 16 passed, 0 failed, no test changed)
- [x] T012 [US1] Review the diff against the **Fix** and **Wiped** rows of every path in [data-model.md](data-model.md), including the typed-code paths (`parse_code`, `restore_backup`); note any row that doesn't hold on this line and stop for a plan revision if one is found. Also confirm that no `Debug` impl, log call or error message added or touched by this change can include the code (FR-004) (verified: every Fix row holds, the typed-code paths are unchanged, `Workspace`'s `Debug` omits the new field, and the new error text has no code)

**Checkpoint**: User Story 1 works on its own: the core change is complete and the wrapper keeps the app's API.

---

## Phase 4: User Story 2 - The app holds the code only while the owner needs it (Priority: P2)

**Goal**: A test pins that the app holds the code only while it's shown and
never writes it down.

**Independent Test**: The new test passes on macOS; quickstart §4 finds the
code 0 times in the log.

### Tests for User Story 2

- [x] T013 [P] [US2] In `apps/brega/Tests/BregaTests/UnlockFlowTests.swift`, add a test that creates a vault with `createAndConfirm`, then (a) asserts `pendingRecoveryCode` is nil; (b) resets the code from an unlocked state, reads the new `pendingRecoveryCode`, locks, and asserts it is nil; (c) searches every file under the test's `dir` and every value in the test's `defaults` (`dictionaryRepresentation()`, with values as strings and data decoded as UTF-8) for both codes with and without dashes, expecting none (FR-005, FR-006, SC-003); (d) for a fresh code after an unconfirmed one, rely on the existing `testQuittingBeforeConfirmingIssuesANewCode` and `testRecoveringWhileACodeIsUnconfirmedIssuesANewOne` in the same file, and note that on this line (verified: `testTheCodeIsReleasedAndNeverWrittenDown` passes; a negative control that wrote the code into the test's preferences made it fail with "the preference negativeControlProbe holds a code", then was removed. (d): the two existing tests are cited in its doc comment)

### Implementation for User Story 2

- [x] T014 [US2] Run the app tests on macOS (`cd apps/brega && xcodegen generate && xcodebuild test -project Brega.xcodeproj -scheme Brega -destination 'platform=macOS' CODE_SIGN_IDENTITY=-`); if T013 finds a copy or a path that keeps the code, fix it in `apps/brega/Sources/Brega/Core/AppState.swift` and note the fix on this line, otherwise note that no app change was needed (verified: `xcodebuild test -scheme Brega -destination platform=macOS` 87 tests, 2 skipped, 0 failures; no app change was needed)
- [ ] T015 [US2] Do quickstart §4 by hand (create and replace a code in the macOS app; search the log, the app's files and its preferences for both codes); record the counts on this line, or mark it `Blocked: needs the maintainer's Mac session` if the app can't be run here (partly done: after the macOS test run, which creates and resets codes in the app process, `log show --last 20m --predicate 'process == "Brega"'` returned 430 lines with 0 code-shaped matches (dashed form and bare 26-character runs). Blocked: the walk-through in the real app and the search of its real files and preferences need the maintainer's Mac session)

**Checkpoint**: User Stories 1 and 2 both hold.

---

## Phase 5: User Story 3 - The limits are written down (Priority: P3)

**Goal**: A reviewer can find which copies are wiped and which can't be.

**Independent Test**: Every **Limit** row in [data-model.md](data-model.md)
appears in ADR-022 §3, which links this spec.

- [x] T016 [P] [US3] In `docs/adr/ADR-022-vault-format-v3.md` §3, add an "In memory" paragraph: the core wipes every copy it holds; what can't be wiped and why (the UniFFI buffer freed by `rustbuffer_free`, Swift strings and text fields, register and stack copies, anything the owner copies or screenshots); the code is shown once and never stored; link `specs/002-recovery-code-zeroize/spec.md`. Note that ADR-025 replaces the code itself and the rules carry over (D1: B) (verified: ADR-022 §3 "In memory" lists every Limit row of data-model.md and links spec 002; markdownlint clean)
- [x] T017 [P] [US3] In `specs/001-icloud-sync/plan.md`, extend the "Conventions: errors and secrets" row's note with a link to spec 002 and ADR-022 §3 "In memory" (verified: the row links spec 002 and ADR-022 §3; markdownlint clean)

**Checkpoint**: All user stories hold.

---

## Phase 6: Polish & Cross-Cutting Concerns

- [x] T018 Run the full checks: `cargo fmt --check`, `cargo clippy --all-targets --all-features -- -D warnings`, `cargo test --all-features`, `cargo clippy --workspace --all-targets --all-features -- -D warnings` (dormant crates), `cargo build -p brega-core --target wasm32-unknown-unknown --no-default-features --features core`, and `npx markdownlint-cli2 "**/*.md"` (verified 2026-12-31: fmt clean; clippy clean on active and all crates; `cargo test --all-features` 488 passed, 0 failed (485 plus 3 new); WASM build succeeded; markdownlint 0 issues in 109 files)
- [x] T019 Run the app tests on the iOS 26.5 simulator and the UI tests as CI does (`-skip-testing:BregaUITests/AccessibilityUITests`), on a simulator no other project is using (verified on a new iOS 26.5 iPhone 17 Pro simulator, deleted afterwards: `-scheme Brega` 87 tests, 2 skipped, 0 failures; `-scheme BregaUITests -skip-testing:BregaUITests/AccessibilityUITests` 5 passed on the first try, including onboarding)
- [x] T020 Do quickstart §5: walk every row of [data-model.md](data-model.md) against the diff (SC-001, SC-004) (verified: every Fix row is in the diff (`base32.rs`, `recovery.rs`, `lifecycle.rs`, `workspace.rs`, `BregaWorkspace.swift`); every Limit row is in ADR-022 §3 "In memory")
- [x] T021 With the maintainer's go-ahead, comment on #308 that adopting the shared recovery code must meet spec 002's FR-001 to FR-008 (D1: B); otherwise list the comment as left for the maintainer (done with the maintainer's go-ahead: <https://github.com/kafkade/brega/issues/308#issuecomment-8254622247>)
- [x] T022 Suggest to the maintainer a follow-up issue for the Vault Key's record copies (research R8); don't open it without their go-ahead (done: suggested in the implementation report, not opened)

---

## Phase 7: Verification and documentation

- [x] TV01 Fill the plan's Verification table with each command, result, and evidence (verified: no row left Pending; FR-006 and SC-003 note the blocked real-app check)
- [x] TV02 Update directly related documentation and the changelog's Unreleased section (no changelog entry expected: nothing the owner sees changes; say so in the PR) (verified: ADR-022 §3 and spec 001's plan updated; no changelog entry, since nothing the owner sees changes; the PR will say so)
- [x] TV03 Update the release contract or issue checklists only as far as the evidence supports (#287's two checkboxes) (done with the maintainer's go-ahead: #287's two checkboxes ticked, with evidence in <https://github.com/kafkade/brega/issues/287#issuecomment-8254627194>; the release contract is unchanged)

---

## Dependencies & Execution Order

### Phase Dependencies

- **Setup (Phase 1)**: none.
- **User Story 1 (Phase 3)**: after Setup.
- **User Story 2 (Phase 4)**: T013 can be written any time; T014 runs the app against the core, so it runs after T011.
- **User Story 3 (Phase 5)**: independent of the code; best done after T012 so the limits match the final audit.
- **Polish and verification (Phases 6 and 7)**: after the stories.

### Within User Story 1

- T002, T003 and T004 can start together (different files); T005 follows T002 in the same file.
- T006 → T007 → T008 → T009 (the same crate; T007 uses T006's helper, T008 uses both).
- T010 after T008 (the regenerated bindings drop the field); T011 after T010.
- T012 last.

### Parallel Opportunities

- US1: T002 (then T005, same file), T003, T004.
- US2's T013 alongside US1.
- US3's T016 and T017 together.

---

## Parallel Example: User Story 1

```text
Task: "T002 to_display length and capacity test in crates/brega-core/src/vault/recovery.rs"
Task: "T003 handover and take tests in crates/brega-uniffi/src/lib.rs"
Task: "T004 wipe buf and bits in crates/brega-crypto/src/base32.rs"
Task: "T005 pre-sized to_display in crates/brega-core/src/vault/recovery.rs"
```

T002 and T005 touch the same file: write the test first, then the change.

---

## Implementation Strategy

### MVP First (User Story 1 Only)

1. Phase 1, then Phase 3.
2. Stop and check: the Rust tests and `swift test` pass, and the **Fix** rows hold.
3. User Story 1 alone closes spec 001's promise in the core.

### Incremental Delivery

1. User Story 1: the core fixes and the wrapper.
2. User Story 2: the app test that keeps the code from being written down.
3. User Story 3: the documentation.
4. One pull request for all three, since they are small.

---

## Notes

- [P] tasks = different files, no dependencies.
- No migration, format or version change; no changelog entry.
- Don't change the code's text, its checks, or error messages (FR-009).

## Completion rules

- Tick a task only after its check passes, and note the evidence on the task
  line, for example `- [x] T012 … (verified: cargo test -p core passed)`.
- If the implementation contradicts the plan, stop and propose a revision for
  the plan's "Revisions" section instead of changing the design silently.
- Follow the repository's Git policy. Never commit: when a phase of tasks is
  done, stage it and propose a commit as `/speckit-git-commit` describes.
