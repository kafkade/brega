# Data model: iCloud sync and recovery

Entities for [spec.md](spec.md), with layouts decided in
[research.md](research.md). The byte layouts are the contract in
[contracts/icloud-records.md](contracts/icloud-records.md).

## Local vault (unchanged format)

No schema migration. The vault header format (`FORMAT_VERSION = 3`) doesn't
change. New `sync_state` keys reuse the existing key-value table.

| Item | Where | Change |
| --- | --- | --- |
| Transport cursor | `sync_state` `transport_cursor` | Unchanged key. The value now encodes `epoch ‖ seq` (opaque to the core). |
| Pushed mark | `sync_state` `transport_pushed:<device>` | Unchanged. |
| Relay range | `sync_state` `transport_relay_until`, `transport_relay_pushed` | Unchanged keys, now also set by a feed reset (not only by a clone restore). |
| Pending reconcile | `sync_state` `pending_reconcile` | Unchanged key, now also set by a join and a feed reset. |
| Recovery slot | `header` file | Unchanged format. May now be replaced from iCloud (`adopt_header`). |

## iCloud zone `brega-vault` (new)

One per Apple ID, in the app's private database.

| Record | Name | Fields | Lifecycle |
| --- | --- | --- | --- |
| Head | `head` | `seq: Int64`, `epoch: Bytes(16)`, `vaultTag: Bytes(16)`, `format: Int64` | Created with the zone (claim). Bumped by every push. |
| Blob | `b-<seq>` | `data: Bytes` or `asset: Asset` | Created by a push; never modified or deleted by the app. |
| Index | `i-<blob id hex>` | none | Created with its blob; existence means "already in the feed". |
| HeaderR | `header-r` | `sealed: Bytes` | Written at claim and on every recovery-code reset. |
| HeaderK | `header-k` | `sealed: Bytes` | Written at claim and on every recovery-code reset. |

Validation:

- `Head.format` is 1. A higher value pauses sync with "needs a newer version of
  brega" (FR-011).
- `b-<n>` exists for every `1 ≤ n ≤ Head.seq`. A missing one fails the pull
  (FR-009) and leaves the cursor unchanged.
- Exactly one of `Blob.data` or `Blob.asset` is set.

## Device state (app, `UserDefaults`, per vault id)

| Key | Meaning |
| --- | --- |
| `icloudAccount:<vault>` | SHA-256 of the iCloud user record id that this vault syncs with (R11). |
| `icloudSubscription:<vault>` | The zone subscription is saved (R6). |
| `icloudLocalOnly:<vault>` | The owner chose "Keep this vault" (D4); no sync. |

The join staging directory, `<vault path>.joining`, is deleted on launch if
present (R9).

## Sync status (app, in memory)

```text
idle(lastSyncedAt?) | syncing | paused(reason)
reason ∈ notSignedIn | differentAccount | storageFull | offline |
         needsNewerVersion | changeTooLarge | localOnly | other(message)
```

Transitions: unlock → `syncing`; round ok → `idle(now)`; round error →
`paused(reason)` mapped from the CloudKit or core error; lock → `idle` with
nothing in flight (FR-016). Settings shows the last sync time or the reason
(FR-010).

## Vault lifecycle on launch (app)

```text
no local vault ─┬─ zone has Head ─┬─ synced key present → offer "Open your iCloud vault" (Story 1)
                │                 └─ no synced key     → offer "Recover with your code" (Story 3)
                ├─ zone empty     → create vault, claim zone
                └─ can't check    → "Couldn't check iCloud", Retry; "Create a new vault" needs confirmation
local vault ────┬─ zone empty     → claim zone (upload header records, Head; relay all events)
                ├─ tag matches    → sync
                └─ tag differs    → D4 prompt: "Use the iCloud vault" (backup to Files, then join) or "Keep this vault"
```
