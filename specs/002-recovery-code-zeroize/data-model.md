# Data model: the copies of the recovery code

**Spec**: [spec.md](spec.md) | **Plan**: [plan.md](plan.md) | **Date**: 2026-12-31

No stored data changes. The "data" here is every copy of the recovery code
in memory, per path, which is the audit FR-007 asks for. Status: **Wiped**
(an erasing owner wipes it when dropped), **Fix** (changed by this plan,
then wiped or removed), **Limit** (can't be wiped; documented, FR-008).

## Entities

- **Recovery code**: 16 secret bytes (`RecoveryCode(SecretBytes<16>)`,
  redacted `Debug`), shown as 26 base32 characters in five groups with
  dashes (30 characters). Never stored by brega; derived keys are wiped
  (spec 001 T005).
- **Copy**: any memory that holds the code or a form of it (bytes, encoded,
  display, typed, normalized). Owner: core (Rust), bridge (UniFFI buffers),
  or app (Swift).

## Paths that return a new code

### Create a vault (`create_vault`)

| Copy | Owner | Today | After |
| --- | --- | --- | --- |
| Secret bytes (`RecoveryCode`) | core | Wiped | Wiped |
| Encoded form (`encode`, pre-sized) | core | Wiped | Wiped |
| `base32::encode` bit buffer (`buf`) | core | Not wiped | Fix (R5) |
| Display form growing inside `format!` | core | Freed unwiped on each reallocation | Fix: pre-sized, no reallocation (R3) |
| Display form (`Zeroizing<String>`) | core | Wiped | Moved out, not copied (R4) |
| `to_display().to_string()` clone | core | Never wiped | Fix: removed (R4) |
| `String` field dropped after the record is written | core | Never wiped | Fix: the code leaves the record (R2) |
| Record buffer, and its reallocations, holding the code | bridge | Never wiped | Fix: the code leaves the record (R2) |
| Code held by the new workspace until taken | core | — | Wiped (erasing owner; taken at once) |
| Buffer returned by `take_new_recovery_code`, freed by `rustbuffer_free` | bridge | — | Limit |
| Swift `String`s: tuple, `pendingRecoveryCode`, `Text`, accessibility value | app | Limit | Limit |

### Replace the code (`Workspace::reset_recovery_code`)

| Copy | Owner | Today | After |
| --- | --- | --- | --- |
| Secret bytes, encoded form | core | Wiped | Wiped |
| `base32::encode` bit buffer | core | Not wiped | Fix (R5) |
| Display form growing inside `format!` | core | Freed unwiped | Fix (R3) |
| `to_string()` clone | core | Never wiped | Fix: removed (R4) |
| Returned buffer, freed by `rustbuffer_free` | bridge | Limit | Limit |
| Swift `String`s | app | Limit | Limit |

## Paths that take a typed code

Recover (`recover_vault`), join (`join_vault_with_code`), seal the iCloud
headers (`Workspace::seal_icloud_headers`: after create and reset, and from
`AppState.setUpICloudRecovery` for an older vault), and restore a backup
(`restore_backup`). All four enter the same way.

| Copy | Owner | Today | After |
| --- | --- | --- | --- |
| Swift `String`s: text field, state, the bytes Swift copies into the argument buffer | app | Limit | Limit |
| Argument buffer, lifted into a Rust `String` with no copy | core | Wiped (`parse_code` / `restore_backup` wrap it at once) | Wiped |
| Normalized form in `RecoveryCode::parse` (pre-sized) | core | Wiped | Wiped |
| `base32::decode` scratch and result (pre-sized) | core | Wiped | Wiped |
| `base32::decode` bit buffer (`buf`) | core | Not wiped | Fix (R5) |
| Re-encoded form compared in `parse` | core | Wiped | Wiped |
| Secret bytes, derived keys | core | Wiped | Wiped |
| Error message for a malformed code | core | Fixed text, no part of the code | Unchanged |

## Everywhere

| Copy | Owner | Status |
| --- | --- | --- |
| Register and stack copies the compiler makes | core | Limit |
| Anything the owner copies to the pasteboard, screenshots or writes down | outside brega | Limit |
| Files, preferences, logs | app | None today; checked by a test (SC-003) |

## State of the code in the app

`AppState.pendingRecoveryCode`: set when a code is made (create, reset, or a
fresh code on unlock after an unconfirmed one); cleared when the owner
confirms it and when the vault locks. No other state holds it.
