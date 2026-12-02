# ADR-003: Event-sourced sync with vector clocks

**Status:** Accepted (conflict handling amended 2026-12-01, see [Amendment](#amendment-2026-12-01-automatic-merge-with-history))  
**Date:** 2026-05-20

## Context

Brega must synchronize across multiple devices (CLI, iOS, iPad, Mac, watchOS) with unreliable connectivity. Traditional timestamp-based sync creates race conditions (last-write-wins loses concurrent edits). Operational-transform (OT) and CRDTs solve concurrency but add complexity or require mergeable data types.

We need conflict detection that is precise (never silently drops changes), resolution that is predictable, and a protocol simple enough to implement correctly across platforms.

## Decision

Brega uses **event-sourced sync with vector clocks**:

**Event structure:**
- UUIDv7 (time-ordered, globally unique)
- Device ID (16-byte random identifier per device)
- Lamport clock (monotonic per device)
- Vector clock (map of device ID → last seen Lamport value)
- Parent event ID (chain integrity)
- Entity kind + entity ID + operation
- Encrypted payload (full state for `Create`, changed fields for `Update`, append data for `Append`)

**Conflict detection:**
For each incoming event `e` on entity `E`, compare `e.vector_clock` against the vector clock of E's current head events:
- If `e` dominates all heads → `e` supersedes them (apply).
- If a head dominates `e` → `e` is stale (discard).
- If concurrent (neither dominates) → **conflict detected**.

**Resolution rules:**
- Disjoint field updates: merge both (field-level granularity).
- Same-field updates: LWW by `(lamport DESC, device_id ASC)`.
- Append-only collections (annotations, habit entries, time blocks, interruptions): apply both.
- `Update` vs. `Delete`: `Delete` wins by default (configurable).
- Open time blocks overlapping across devices: mark both with `+SYNC_OVERLAP` tag.
- Concurrent focus sessions: earlier `started_at` wins; loser marked `Aborted`.

Losing values in LWW conflicts are preserved in the event log and surfaced in `brega sync conflicts` for user review. *(Superseded by the amendment below.)*

**Snapshot compaction:**
Every 1000 events or 30 days, a snapshot event captures full materialized state for each entity, signed and encrypted. Cold sync downloads the latest snapshot, then deltas. This bounds cold-start bandwidth.

**Total order for non-conflicting events:**
Events ordered by `(lamport DESC, device_id ASC)` provide deterministic replay across devices.

## Consequences

**Positive:**
- Deterministic conflict detection (no silent data loss).
- Field-level merge precision (editing `due_date` on device A and `priority` on device B merges cleanly).
- Append-only logs (habits, time blocks) are naturally conflict-free.
- Full audit trail for forensics.

**Negative:**
- Event log grows unbounded without compaction (mitigated by snapshots).
- LWW on same-field conflicts may surprise users (surfaced in conflict log for review).
- Vector clock storage scales with device count (acceptable for personal productivity use case).

**Neutral:**
- No auto-merge heuristics (e.g., "merge tags" or "newest wins"); all rules are explicit and documented.

## Amendment (2026-12-01): automatic merge with history

[ADR-021](ADR-021-iphone-mac-first-product-direction.md) (D-14) replaces
review-only conflict handling: concurrent same-field edits merge
automatically, the latest edit wins, and the other value is kept in history
(R-07, issue #241). Review-only handling also failed to converge: each device
applied the other's whole row, so two concurrent edits swapped values.

**Per-field last-edit-wins register.** Storage records, for every synced
field, which write it holds (`sync_field_versions`: event, device, edit
time), stamped when a local change is emitted and when an incoming write
wins. Incoming `Create`/`Update`/`Snapshot` events are applied field by
field (`brega_sync::conflict::compare_writes`):

1. A write made after the other (by vector clock) wins.
2. Concurrent writes go to the later **edit time**, then the lower device id,
   then the lower event id. Edit time is the row's `modified_at` when it has
   one (events are produced at sync time, possibly long after the edit),
   otherwise the event's creation time.

Every device makes the same choice whatever order events arrive in, so all
converge. A concurrent value that loses is kept in `sync_field_history`
(`brega_storage::sync::field_history`); every device records the same
entries. Nothing goes to the review list; it remains for writes that fail to
materialize (e.g. a unique constraint).

**Delete against a concurrent write.** A delete beats a concurrent update or
re-create of the same id (default policy, now applied to every non-delete
operation). The losing write is still logged and becomes a head, but it is
not applied (`IngestAction::Lost`); its values go to history. On the device
that made the edit, the incoming delete removes the row and keeps the edit's
values in history.

**Limits.** Edit time uses device wall clocks, so a device whose clock runs
ahead wins concurrent edits. Granularity is the row's last modification, not
each field's. Callers must collect local changes before ingesting remote ones
(as `sync_round` in the tests does), so pending local edits have been stamped.
