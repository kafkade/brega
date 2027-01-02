# Contract: the library across the UniFFI boundary and in the app

**Spec**: [spec.md](spec.md) | **Plan**: [plan.md](plan.md) | **Date**: 2026-12-31

## `brega-uniffi` (Rust, exported)

| Item | Before | After |
| --- | --- | --- |
| `new_library_id() -> Vec<u8>` | — | New. 16 random bytes, returned directly |
| `new_library_key() -> Vec<u8>` | — | New. 32 random bytes, returned directly (spec 002's rule) |
| `library_status(folder, old_package) -> BregaLibraryStatus` | — | New. No key needed: `Absent`, `Present`, `LeftoversOnly`, `EarlierBuild` (an old `.bregavault` package at `old_package`) |
| `create_library(folder, key, device_label) -> BregaLibraryCreated` (workspace, and the vault key for the synced iCloud Keychain item) | `create_vault(path, device_label)` | New. Inspects under an exclusive lease, creates, stores VK and the header in `vault_meta`; the code comes from `take_new_recovery_code()` (spec 002). `create_vault` leaves the app |
| `open_library(folder, key) -> Arc<Workspace>` | `open_vault_with_key(path, vault_key)` | New. Never creates. Errors are `BregaError::Refused { reason }`, or `VaultNotFound` when no library is there |
| `recover_vault(path, code)` | Opens this device's vault with the code | Removed from the app (kept for the dormant CLI's v3 path) |
| `join_library_with_key(folder, key, sealed_header_k, vault_key, device_label)`, `join_library_with_code(folder, key, sealed_header_r, recovery_code, device_label)` | `join_vault_with_key`, `join_vault_with_code` | New library, then VK and the header from iCloud into it |
| `restore_library_backup(backup, folder, key, recovery_code)`, `restore_library_backup_with_key(…, vault_key)` | `restore_backup`, `restore_backup_with_key` into a v3 package | Restore into a new library (re-keyed snapshot, R10; plan Revision 3) |
| `erase_library(folder) -> bool` | — | New (plan Revision 5): removes the library's files under its lease with kafkade-core `v0.4.1`'s `remove`, then the folder if empty. The library must be closed (`Busy` otherwise) |
| `erase_earlier_build(path) -> bool` | — | New. Removes the old package folder, never through a link (D1) |
| `Workspace::create_backup`, `seal_icloud_headers`, `seal_icloud_header_key`, `adopt_header`, `vault_tag`, `reset_recovery_code`, `take_new_recovery_code` | Read VK and the header from the open v3 vault | Same signatures; read them from `vault_meta` |

Keys cross as `Vec<u8>` and are wrapped in a zeroizing owner on arrival;
a key or code leaves Rust only as a direct return.

### `BregaRefusal`

| Reason | From | Message (iPhone and Mac) |
| --- | --- | --- |
| `WrongKey` | `ProbablyWrongKey` | "This device's key doesn't open your library." |
| `Damaged` | `ProbablyDamaged` | "Your library is damaged and can't be opened." |
| `WrongKeyOrDamaged` | `WrongKeyOrDamaged` | "Your library can't be opened: the key doesn't fit, or the library is damaged." |
| `NotEncrypted` | `NotEncrypted` | "These files aren't an encrypted brega library." |
| `NewerVersion` | migration standing, `KeyCheckNewer` | "Your library was made by a newer version of brega. Update brega to open it." |
| `EarlierBuild` | `library_status` | "This vault was made by an earlier test build and can't be opened." |
| `Busy` | `Busy`, `LeaseError::Busy` | "brega is still using your library. Try again in a moment." |
| `CantWrite` | `CantWrite`, `AlreadyExists`, I/O | "brega can't write to your library's folder." |

`NeedsRepair` is handled by `Repair::AllowIfKeyCheckMatches`; with no
matching key check it's `WrongKeyOrDamaged`. `NotFound` isn't a refusal: the
app checks `library_status` before opening, and a folder with none of the
library's files means no library (the stale pointer is removed, then welcome).
`AlreadyExists` can only come from create, which inspects first; if it
happens, it's `CantWrite`. Every refusal screen except `Busy` adds: "Your
library and its key are kept. You can try again, or erase this device's
library and bring your data back from iCloud or a backup." `Busy` offers only
Try Again. The earlier-build screen closes with: "Erase it to start over; you
can bring your data back from iCloud or a backup."

## App (`BregaSwift` and `apps/brega`)

- `LibraryKeyStore` over `KafkadeKeychain` (`database.<id>`, service
  `com.kafkade.brega`, access group from `BregaKeychainAccessGroup`,
  `.whileUnlocked`, `.userPresence`); an in-memory store for tests and
  `-uiTesting`.
- `AppState.Phase`: `welcome`, `locked`, `waitingForKey`, `refused(reason)`,
  `unlocked` ([data-model.md](data-model.md)).
- Waiting and refusal screens: Try Again; Erase This Device's Library…, with a
  confirmation that says what's removed and what isn't (iCloud, other devices,
  backups); not on the `Busy` screen. Erasing removes the library, then the
  pointer, then this device's `database.*` items, never the synced vault key;
  for an earlier build, the old package and its `device:*` items.
- Welcome keeps Create, "Open your iCloud vault" and "Restore from a backup";
  the recovery code is asked for only to join from iCloud or restore a backup.
- The synced VK item (`synced:<vault_id>`) stays for joining until Phase 3; the
  device VK item (`device:<vault_id>`) goes.
