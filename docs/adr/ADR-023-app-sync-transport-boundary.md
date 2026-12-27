# ADR-023: App sync transport boundary — opaque blobs, ordered feed, outbox

**Status:** Accepted (§1 amended by ADR-025)
**Date:** 2026-12-03

> **Amended (2026-12-26) by
> [ADR-025](ADR-025-shared-kafkade-vault-format.md)**, approved by the
> maintainer. §1's blob envelope and blob id, both keyed by the vault key, are
> replaced by the shared kafkade
> [sealed record](https://github.com/kafkade/kafkade-core/blob/main/docs/vault-format.md#sealed-record).
> Where kafkade-core's shared sync covers joining, the outbox and the inbox, it
> replaces this ADR's own. The boundary (the platform moves opaque bytes, the
> core decides) and brega's merge rules stay. This lands in kafkade-core's
> Phase 3; until then the code described below stays as it is.
>
> Implements the transport boundary for R-07 and N-01 in
> [release-v1.md](../release-v1.md) (issue #242). Builds on
> [ADR-003](ADR-003-event-sourced-sync.md) (event-sourced sync and its
> 2026-12-01 amendment) and [ADR-018](ADR-018-backup-restore-format-and-modes.md)
> §3B (clone restore). The CloudKit adapter is #274.

## Context

The v1 app syncs through iCloud ([ADR-021](ADR-021-iphone-mac-first-product-direction.md)).
The sync substrate (`brega_storage::sync`) already turns local edits into
signed events (`collect_local_changes`) and merges remote ones field by field
(`ingest_batch`). What was missing was the contract between the core and a
platform transport, and the app's loop around it.

Several problems with the substrate as the dormant CLI used it:

- `collect_local_changes` returns each event once. If the push then failed,
  nothing offered those events again.
- Event frames carry entity kind, entity id, device, and Lamport in clear; only
  payloads are encrypted. CloudKit records must hold only ciphertext (N-01).
- Applying a remote event can overwrite a local edit that wasn't collected yet,
  unless collection happens first under the same lock (ADR-003 amendment).
- The merge assumes an entity's events arrive in causal order. An Update that
  arrives before its entity's Create is applied, and the late Create is then
  discarded as stale, leaving field versions only partly stamped.

## Decision

The platform moves opaque **blobs**; the core decides what to send and what to
apply (`brega_storage::sync::transport`, exposed on the UniFFI `Workspace` as
`sync_outbound`, `sync_mark_pushed`, `sync_apply_pulled`, `sync_cursor`).

### 1. Blobs

A blob is one envelope-version byte (`0x01`) followed by
`seal_batch(VK, vault id, encode_batch(events))`: at most 256 events, and
about 512 KiB of batch unless one event alone is larger. The transport sees
no entity kind, device, Lamport, vault id, or payload. A blob's id is a keyed
hash of its event ids, `HKDF-SHA256(VK, info = "brega/v1/sync-blob-id" ‖
event ids)[..16]`. The same events give the same id, and the id means nothing
without VK.

Sealed blobs are authenticated, so they decode without the per-event size
cap meant for untrusted peers (`decode_authenticated_batch_tolerant`). One
event must still fit the 16 MiB batch cap. A larger one (a task note of about
16 MiB) fails `sync_outbound` with "a change is too large to sync". Nothing
after it can be sent, and there is no automatic recovery.

### 2. Transport contract

- The feed is **append-only, in first-push order**. Pushing an id the feed
  already has changes nothing.
- `push` stores one blob and returns once it is durable.
- `pull(after: cursor)` returns blobs after the cursor in feed order, never
  skipping one, plus an opaque cursor for the next pull. The core stores the
  cursor in the vault (`sync_state`).

CloudKit must keep this order (#274), for example with the zone's change order
or an explicit sequence field.

### 3. Round

1. **Pull.** For each page, `sync_apply_pulled(blobs, cursor, more)` opens and
   decodes every blob, then in one savepoint: collects local changes (only if
   the page holds new events), ingests, and stores the cursor. It fails closed.
   A blob that doesn't authenticate or decode fails the page, leaves the cursor
   where it was, and nothing is skipped. A newer envelope or wire version is
   reported as "needs a newer version of brega".
2. **React.** If anything was applied, the app reloads and refreshes focus.
   Writes this makes are collected by step 3.
3. **Push.** `sync_outbound(collect, max_blobs)` returns pending blobs in
   order. It reads the log a page at a time, so a call holds at most
   `max_blobs` blobs in memory. The app pushes them one at a time and calls `sync_mark_pushed(mark)`
   after each is stored.

### 4. Outbox

The pending events are this device's own events with a Lamport above the
pushed mark. The mark is kept in `sync_state` and keyed by device id, so a
failed push is offered again. A device's own Lamports increase with each event,
so the mark is a complete prefix. No migration is needed.

### 5. Causal order and clones

With an ordered feed, every event follows the events it depends on. A device
pushes its own events in Lamport order, and it depends only on events it
ingested, which come earlier in the feed. Merge decisions compare only events
of the same entity. An unknown entity kind's events are retained together
and replayed in arrival order.

This needs every event in the app's log to have arrived through this feed,
or to have been made on this device: the app ingests only through
`sync_apply_pulled`. The dormant server's frame API
(`sync_ingest_event_frames`) must not be used on an app vault.

A clone (ADR-018 §3B) is the exception: it inherits events its source may
never have pushed. A clone restore therefore:

- clears the stored cursor;
- relays every inherited event in log (rowid) order before its own events,
  since rowid order is the order its source applied them;
- pushes nothing until it has pulled the whole feed once. It still collects
  local edits before each ingest, so edits made before that first pull are
  kept.

The app's backups (`Workspace::create_backup`) collect local changes before
snapshotting, so a backup's journal matches its rows. The collected events
join the outbox. `backup::create` itself doesn't collect, so the dormant CLI,
which pushes only what its own collect returns, loses nothing. A clone then sends only the edits made after the backup,
which merge field by field with the source's. Restoring a backup made before
this change may send whole-row Creates instead: the later edit wins every
field, and the other values go to history.

Disaster-recovery restores (same device id) aren't used by the app. If they
were, the outbox would need a pull before pushing, to avoid reusing Lamports
the feed already has.

### 6. App loop

`SyncCoordinator` (apps/brega) syncs on unlock and on coming to the
foreground. After local changes it waits for a short debounce. A trigger
during a round runs one more round after it. Locking stops syncing: a round
in flight is fenced off by a generation check, so its results and errors are
dropped. Remote changes don't trigger another round. The iCloud layout of
the feed (an explicitly sequenced zone, sealed headers) is
[ADR-024](ADR-024-icloud-sync-records.md); iCloud change notifications also
start a round while the app is unlocked.

## Consequences

**Positive:**

- The transport (CloudKit or anything else) holds only ciphertext and opaque
  ids (N-01).
- A failed or interrupted push or pull loses nothing and can be retried.
- Local edits made at any time, including on a clone before its first pull,
  merge instead of being overwritten.
- The whole loop is tested without Apple services: two app clients and an
  in-memory fake, plus core tests with a third device.

**Negative:**

- The transport must preserve first-push order; a transport that reorders
  would need a sequence field or causal staging in the core.
- A clone uploads its whole inherited log once.
- A blob that never decodes stops sync for that device until the app is
  updated (or the record is removed).

**Neutral:**

- The dormant server's plaintext-metadata frame API
  (`sync_collect_local_changes` / `sync_ingest_event_frames`) is unchanged.
