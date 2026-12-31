# Contract: the recovery code across the UniFFI boundary

**Spec**: [spec.md](spec.md) | **Plan**: [plan.md](plan.md) | **Date**: 2026-12-31

Changes to `brega-uniffi` and the `BregaSwift` wrapper (research R2). The
app's API through `BregaSwift` doesn't change.

## `brega-uniffi` (Rust, exported)

| Item | Before | After |
| --- | --- | --- |
| `BregaVaultCreated` | `{ workspace, vault_key, recovery_code: String }` | `{ workspace, vault_key }` |
| `create_vault(path, device_label)` | Returns the code in the record | Returns the record; the new workspace holds the code |
| `Workspace::take_new_recovery_code()` | — | New. `-> Option<String>`: the code from `create_vault`, returned once and directly; `None` afterwards and for a workspace that wasn't just created |
| `Workspace::reset_recovery_code()` | `-> Result<String, BregaError>` | Unchanged signature; the code is moved out, not cloned |
| `recover_vault`, `join_vault_with_code`, `Workspace::seal_icloud_headers`, `restore_backup` | Take `recovery_code: String` | Unchanged |

Rules:

- A code leaves Rust only as a direct `String` return, never in a record
  field.
- A code entering Rust is wrapped in an erasing owner before any other use.
- Errors for a malformed code keep today's text and never include the code.

Removing a record field breaks Swift code that builds or reads
`BregaVaultCreated` directly. Only `BregaSwift` does, so the break stays
inside this change.

## `BregaSwift` (Swift wrapper)

| Item | Before | After |
| --- | --- | --- |
| `BregaWorkspace.createVault(path:deviceLabel:)` | `-> (workspace, vaultKey, recoveryCode)` | Same signature. In the same blocking step, calls `createVault`, then `takeNewRecoveryCode()` on the new workspace; throws `BregaError.InvalidState` if it returns `nil` |
| `resetRecoveryCode()`, `recover`, `join…`, `sealICloudHeaders`, `restoreBackup` | — | Unchanged |
