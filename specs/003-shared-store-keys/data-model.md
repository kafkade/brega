# Data model: the library, its key, and the interim keys

**Spec**: [spec.md](spec.md) | **Plan**: [plan.md](plan.md) | **Date**: 2026-12-31

No table or column changes: brega's numbered migrations are the same, now run
by the shared store. What changes is where the data lives, how it's keyed,
and where the interim vault key and header are kept.

## On disk

```text
Application Support/brega/
├── current-library                 # pointer: the library id, 32 hex characters
└── libraries/<library_id hex>/     # one folder per library; protected, out of device backups
    ├── library.db                  # SQLCipher 4, raw 32-byte key (shared store)
    ├── library.db.kchk             # key check (shared store)
    ├── library.db-wal, -shm, -journal
    └── library.db.lease            # lease (shared store; never removed while held)
```

A v3 package from an earlier build, `Application Support/brega/brega.bregavault/`
(`header`, `vault.db`), is left untouched until the owner erases it (D1).

## Entities

### Library

- **Fields**: `library_id` (16 random bytes, hex in names), `path`
  (`libraries/<id>/library.db`), `app_id` = `brega`, schema step (brega's
  last migration number).
- **Rules**: Always encrypted (FR-001); created only when an exclusive-lease
  inspection finds none of its files (FR-004); opened only by the shared
  store, never created on open (FR-005); one per device.

### Library key (Keychain item)

- **Fields**: 32 random bytes; item `database.<library_id>`, service
  `com.kafkade.brega`, the app's access group, `.whileUnlocked`,
  `.userPresence`, device only.
- **Rules**: Made in Rust, returned directly, saved by Swift before creating
  (FR-002, R6); never synced, never in a file or backup; read behind Face ID,
  Touch ID or the passcode (FR-003); deleted only by a confirmed erase
  (FR-007).

### Key check

- **Fields**: `library.db.kchk`: `"KCHK" ‖ version ‖ salt ‖ derive(key, salt,
  "kafkade/v1/key-check")`.
- **Rules**: Written on create, compared on open; explains a refusal and
  authorizes nothing (FR-006).

### Pointer

- **Fields**: `current-library`: the library id in hex.
- **Rules**: Written after creating, joining or restoring succeeds; removed by
  erase. Lives outside the library folder, so device backups keep it: a
  pointer whose folder inspects as `None` is stale and removed on launch
  (D2: the library isn't in the backup). With no pointer, a listed
  `database.<id>` key whose folder inspects as `Present` gets its pointer
  written (creation had finished). No pointer and no old package means no
  library (welcome).

### Interim vault key and header (until Phases 2 and 3)

- **Fields**: `vault_meta` rows `interim.vault_key` (32 bytes) and
  `interim.header` (the serialized v3 `VaultHeader`: `vault_id`,
  `account_id`, recovery slot, versions).
- **Rules**: Inside the encrypted library only. Read after opening by sync,
  event payload keys, backups, sealed iCloud headers and the device signing
  key. VK's iCloud Keychain copy stays for joining; its device-only copy goes.
  Removed with the formats they serve in Phases 2 and 3.

## App states

```text
          ┌────────── no pointer, no old package ──────────┐
launch ───┤                                                 ▼
          │                                              welcome ──create / join / restore──▶ locked
          ├── old package ───────────▶ refused(earlierBuild)      ▲
          ├── pointer, folder None ──▶ remove pointer, relaunch   │
          ├── pointer, no key ───────▶ waitingForKey              │
          ├── Keychain not readable yet ─▶ (wait, retry)          │
          └── pointer and key ───────▶ locked ──unlock──▶ unlocked ─┘ lock
                                          │
                                          └── open refused ──▶ refused(reason)

refused(*) / waitingForKey ──Try Again──▶ launch
refused(*) / waitingForKey ──Erase, confirmed──▶ welcome   (not offered for busy;
                                                           after kafkade-core#25 item 1)
```

Reasons: `wrongKey`, `damaged`, `wrongKeyOrDamaged`, `notEncrypted`,
`newerVersion`, `earlierBuild`, `busy`, `cantWrite`; each has one message
([contracts/ffi-library.md](contracts/ffi-library.md)).
