# Feature Specification: Keep the recovery code out of memory once it's used

**Feature Branch**: `002-recovery-code-zeroize`

**Created**: 2026-12-31

**Status**: Accepted 2026-12-31 (D1: B)

**Input**: User description: "/speckit-specify #287": zeroize the recovery
code across the boundary between the Rust core and the Swift app. Spec 001's
plan promises that recovery code bytes are zeroized after sealing, and no task
covered it. Audit every path that takes or returns the code (create, reset,
recover, join with the code, seal the iCloud headers, restore a backup),
remove avoidable copies the core doesn't wipe, and document what the app can't
wipe.

## User Scenarios & Testing *(mandatory)*

The recovery code opens the vault on a new device. Anyone who reads it from
the device's memory gets the same power. The owner never sees this work;
what they get is a smaller chance that the code outlives its use.

### User Story 1 - The core keeps no copy of a code it has used (Priority: P1)

The owner creates a vault, replaces the recovery code in Settings, recovers
the vault on a new device, joins a second device with the code, or restores a
backup with it. Each time, the code passes between the app and the core.
When the core's part of the step is over, whether it worked or failed, the
core holds no readable copy of the code or of anything derived from it. When
the core makes a new code, the only copy left is the one the app receives to
show.

**Why this priority**: The core is where brega can actually erase memory.
This closes the promise spec 001 made, and it covers every path, including
the ones that fail.

**Independent Test**: For each path in the audit table (FR-007), a review
confirms that every copy of the code the core makes is erased when it is
dropped, and the existing tests for that path still pass. Tests of the
internal handover confirm that the core's copy of a new code is an erasing
owner until the moment it is handed over.

**Acceptance Scenarios**:

1. **Given** a new vault is being created, **When** the core returns the new
   code to the app, **Then** the core keeps no readable copy of the code
   once the call returns.
2. **Given** the owner replaces the code in Settings, **When** the core
   returns the new code, **Then** the core keeps no readable copy of it, and
   the old code no longer opens the vault (unchanged).
3. **Given** the owner types a code to recover, join, seal the iCloud
   headers, or restore a backup, **When** the call returns, **Then** the
   core has erased its copy of the typed code and every normalized form of
   it, whether the code was right, wrong, or malformed.
4. **Given** the owner types a malformed code, **When** the core rejects it,
   **Then** the message is the same as today and contains no part of the
   code.

---

### User Story 2 - The app holds the code only while the owner needs it (Priority: P2)

The app shows a new code once and asks the owner to type its last group.
The app keeps the code in memory only while that screen needs it, and lets go
of it as soon as the owner confirms it or the vault locks. The app never writes the code anywhere: not to disk, settings,
logs, crash reports, or saved window state.

**Why this priority**: Swift can't reliably erase a string, so the best the
app can do is hold the code briefly and never write it down. That limits the
exposure without promising more than the platform allows.

**Independent Test**: Create a vault and replace the code, then search the
app's container, preferences and the device log for the code: it appears in
none of them. A unit test confirms the app's state holds no code after
confirmation and after the vault locks.

**Acceptance Scenarios**:

1. **Given** the app is showing a new code, **When** the owner types the
   right last group, **Then** the app's state no longer holds the code.
2. **Given** the app is showing a new code, **When** the vault locks,
   **Then** the app's state no longer holds the code, and the next unlock
   issues a fresh code as today.
3. **Given** the owner created a vault and replaced its code, **When** the
   app's container, preferences and log are searched, **Then** the code is
   in none of them.

---

### User Story 3 - The limits are written down (Priority: P3)

A maintainer or reviewer reading the security notes can see which copies of
the code brega erases, which it can't (Swift strings, text fields, the
copies the Rust–Swift bridge makes, anything the owner copies or
screenshots), and why the code is shown once and never stored.

**Why this priority**: The issue asks for it, and without it a later change
could assume more protection than there is.

**Independent Test**: The security notes name each copy of the code that
isn't erased, with the reason, and link to this spec.

**Acceptance Scenarios**:

1. **Given** a reviewer reads the vault format's recovery code section,
   **When** they look for how the code is handled in memory, **Then** they
   find what is erased, what can't be, and a link to this spec.

### Edge Cases

- **Wrong or malformed code**: every error path erases the typed code and its
  normalized forms, the same as success.
- **Code typed with lowercase letters, dashes or spaces**: the core's
  normalized copy is erased too (today's parser already erases it; the audit
  confirms it stays that way).
- **The core fails after making a new code, before returning it**: the core
  erases the code before reporting the error.
- **The app quits or is killed while showing the code**: the code is lost
  with the process; the next launch behaves as today (a fresh code is issued
  where today's flow issues one). No new state is added.
- **The owner copies the code from the screen, or takes a screenshot**: out
  of brega's control; documented as a limit (User Story 3).
- **The bridge between Rust and Swift copies a string into a buffer it frees
  without erasing**: documented as a limit if the plan can't avoid it.

## Requirements *(mandatory)*

### Functional Requirements

- **FR-001**: The core MUST erase every copy of a recovery code it receives
  from the app, including normalized forms, before the call returns, on
  success and on every error path.
- **FR-002**: When the core makes a new recovery code (creating a vault or
  replacing the code), it MUST keep the code in an erasing owner until it
  hands it to the app, and MUST keep no readable copy after the call
  returns.
- **FR-003**: The core MUST keep erasing every key it derives from the code,
  as it does today.
- **FR-004**: Errors, logs and debug output MUST NOT contain the code or any
  part of it. The message for a malformed code stays as it is today.
- **FR-005**: The app MUST hold the code only in memory, and only while the
  code screen needs it. It MUST release its reference when the owner
  confirms the code and when the vault locks; quitting ends the process,
  which drops it.
- **FR-006**: The app MUST NOT write the code to disk, preferences, logs,
  crash reports, analytics or saved window state.
- **FR-007**: The plan MUST list every path that takes or returns the code:
  create a vault, replace the code, recover a vault, join with the code, seal
  the iCloud headers (after create and reset, and when the owner sets up
  iCloud recovery for an older vault), restore a backup, and any other found
  by the audit. For each, it records each copy of the code and whether it is
  erased.
- **FR-008**: The security notes MUST say which copies of the code brega
  erases and which it can't, with the reason for each.
- **FR-009**: Behavior MUST stay the same for the owner: the same codes are
  accepted and rejected, with the same messages, and no stored data or format
  changes.

### Key Entities

- **Recovery code**: the code shown once that opens the vault on a new
  device. 26 characters, shown in five groups. Never stored by brega.
- **Copy of the code**: any place in memory that holds the code or a form of
  it (typed, normalized, displayed). Each is either erased when dropped, or
  listed as a limit. ("Erased" here is what the plan and code call "wiped" or
  zeroized.)

## Success Criteria *(mandatory)*

### Measurable Outcomes

- **SC-001**: All six paths in FR-007 are audited, and the core keeps no
  copy of the code that it could erase but doesn't (0 left after review).
- **SC-002**: Every existing test for these paths passes, changed only to read
  a new code through the new one-time step instead of the creation result, and
  no screen, message or accepted code changes (0 visible changes).
- **SC-003**: After creating a vault and replacing its code, the code occurs
  0 times in the app's container, preferences and log.
- **SC-004**: Every copy that isn't erased is named in the security notes,
  with its reason (100% of the copies found by the audit are either erased
  or documented).

## Assumptions

- The code stays the 26-character code from ADR-022 §3 for this feature.
  How this relates to kafkade-core's shared 30-character code is
  [D1](#d1-how-this-work-relates-to-the-shared-recovery-code).
- The plan decides how the code crosses between Rust and Swift (as a
  string or as bytes); kafkade-core's convention is that keys cross as bytes
  and Rust wraps them in an erasing owner on arrival.
- The parser in the core already erases its normalized copy; the audit
  confirms it and doesn't rewrite it.
- The security notes go in ADR-022 §3, as the issue suggests, with a link
  from spec 001's plan where it made the promise.
- Only the app in `apps/brega` is in scope. The dormant CLI and the other
  dormant apps aren't changed.

## Traceability *(mandatory)*

- **Release requirements**: R-01 (vault creation; the code is shown once),
  R-08 (recovery with the code). No requirement changes: this hardens how
  they are met. AGENTS.md's convention that secret types zeroize and never
  appear in errors or logs.
- **Issue**: #287
- **Related ADRs**:
  [ADR-022](../../docs/adr/ADR-022-vault-format-v3.md) §3 (the recovery
  code),
  [ADR-025](../../docs/adr/ADR-025-shared-kafkade-vault-format.md) D-03 (the
  shared code replaces it),
  [ADR-002](../../docs/adr/ADR-002-end-to-end-encryption.md) (client-side
  encryption). Spec 001's
  [plan](../001-icloud-sync/plan.md) ("Conventions: errors and secrets").

## Current behavior and evidence *(mandatory)*

| Surface | Current behavior | Source |
| --- | --- | --- |
| Typed code, entering the core | Each entry point wraps the incoming string in an erasing owner before parsing (`parse_code`; backup restore does the same) | `crates/brega-uniffi/src/lifecycle.rs` (`parse_code`), `crates/brega-uniffi/src/backup.rs` (restore) |
| Parsing | The normalized form is built in a pre-sized erasing string and the decoded bytes in an erasing buffer; the parsed code holds erasing secret bytes | `crates/brega-core/src/vault/recovery.rs` (`parse`) |
| New code, leaving the core | `create_vault` and `reset_recovery_code` turn the erasing display string into a plain `String` (`to_display().to_string()`), a copy the core never erases, then return it | `crates/brega-uniffi/src/lifecycle.rs` (`create_vault`, `Workspace::reset_recovery_code`) |
| Display form | `to_display` returns an erasing string | `crates/brega-core/src/vault/recovery.rs` (`to_display`) |
| Keys derived from the code | Erased (spec 001, T005) | `crates/brega-core/src/vault/sealed_header.rs`; `specs/001-icloud-sync/tasks.md` T005 |
| App state | `pendingRecoveryCode` holds the code while it is shown; set on create and reset, cleared on confirmation and on lock | `apps/brega/Sources/Brega/Core/AppState.swift` (`createVault`, `confirmRecoveryCode`, `resetRecoveryCode`, `lock`) |
| Code back into the core | The app passes the code back to seal the iCloud headers right after create and reset | `apps/brega/Sources/Brega/Core/AppState.swift` (`sealForICloud`) |
| Code screen | Shows the code with text selection on, so the owner can copy it; the confirmation field has autocorrection off | `apps/brega/Sources/Brega/Navigation/RecoveryCodeView.swift` |
| Persistence and logs | No write of the code to preferences, files or logs was found in the app's code screens (unverified at run time) | `apps/brega/Sources/Brega/Navigation/*.swift`, `Core/AppState.swift` |

## Data, security, and recovery *(mandatory)*

- **Persisted data and migrations**: Unchanged. No stored data, format or
  version changes; the code is never stored.
- **Encryption, keys, and secrets**: The recovery code and the keys derived
  from it. The core erases every copy it can; the app holds the code only in
  memory and only briefly. Copies that can't be erased are documented (FR-008).
  No change to what the code protects or how.
- **Interruption and recovery**: If the app stops while showing a code, the
  code is lost with the process, and the next launch behaves as today. No
  new failure modes.
- **Privacy**: The code must never appear in logs, errors, crash reports,
  exports or network requests (FR-004, FR-006).

## Out of scope

- kafkade-core's shared 30-character code and its handling (ADR-025 D-03):
  it follows kafkade-core's own conventions when brega adopts it, subject to
  D1.
- Hiding the code from screenshots, screen recording or the app switcher's
  snapshot, and turning off copying from the code screen.
- Erasing Swift strings, text fields or the pasteboard, which the platform
  doesn't allow reliably.
- The dormant CLI, server and apps (`apps/ios`, `apps/macos`, `apps/watchos`).
- Any change to how the code is made, shown, confirmed or checked.

## Decisions

### D1: How this work relates to the shared recovery code

ADR-025 D-03 replaces this 26-character code with kafkade-core's shared
30-character code, made when sync is turned on. AGENTS.md says not to extend
the formats ADR-025 replaces. This work changes no format, but the code it
hardens will be replaced.

- **Options**:
  - A: Harden today's paths only. Small and Rust-only, and it keeps spec
    001's promise for the builds that ship before the shared code. The work
    is replaced with the code.
  - B: Harden today's paths, and write the requirements so they hold for
    whichever code brega uses. The adoption of the shared code (#308 and
    the sync phase) then takes FR-001 to FR-008 as its checks. Same cost as
    A now, plus one line in those issues.
  - C: Don't change today's code. Close #287, and rely on kafkade-core's
    convention (secrets cross as bytes into an erasing owner) when brega
    adopts the shared code.
- **Recommendation**: B. The current code ships in builds until the shared
  code lands, the cost is small, and the requirements carry over as checks
  instead of being written again.
- **Status**: Decided 2026-12-31: B (maintainer)

## Approval

| Date | Gate | Decision |
| --- | --- | --- |
| 2026-12-31 | Spec | Accepted by the maintainer, with D1: B |
