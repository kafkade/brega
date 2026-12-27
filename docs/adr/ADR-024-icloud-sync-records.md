# ADR-024: iCloud sync records — ordered feed, sealed headers

**Status:** Accepted; superseded by ADR-025 for the record layout
**Date:** 2026-12-14

> **Superseded (2026-12-26) by
> [ADR-025](ADR-025-shared-kafkade-vault-format.md)**, approved by the
> maintainer. iCloud will hold the shared kafkade
> [sealed records](https://github.com/kafkade/kafkade-core/blob/main/docs/vault-format.md#sealed-record)
> (XChaCha20-Poly1305, HKDF-SHA256), in one zone per library, with the `p`
> pointer in an `index` zone
> ([where a library lives](https://github.com/kafkade/kafkade-core/blob/main/docs/vault-format.md#where-a-library-lives)).
> That replaces the `brega-vault` zone, `head`, the `b-` and `i-` records,
> both sealed headers and the vault tag below. A fresh device joins with the
> recovery code or a device QR code. The zone isn't carried over. This lands
> in kafkade-core's Phase 3; until then the code described below stays as it
> is.
>
> Accepted with the plan for [spec 001](../../specs/001-icloud-sync/spec.md)
> (issue #274, R-07, R-08, N-01). Implements the CloudKit side of
> [ADR-023](ADR-023-app-sync-transport-boundary.md) and adds a persisted
> format next to the vault header of
> [ADR-022](ADR-022-vault-format-v3.md).

## Context

ADR-023 defines the transport the app syncs through: an append-only feed of
opaque blobs in first-push order that never skips one. It leaves the CloudKit
layout to #274. Two more needs came up in the spec:

- A fresh device must get the vault header (it holds the recovery-wrapped
  vault key) from iCloud, and the maintainer chose to keep iCloud
  ciphertext-only, so the header can't be stored in clear (spec D1: B).
- CloudKit's zone change feed doesn't document a total order across writers.

## Decision

1. **One private zone** `brega-vault` per Apple ID, holding:
   - `head`: `seq`, random `epoch`, opaque `vaultTag`, and `format = 1`.
   - `b-<seq>` blobs: bytes inline up to 700 KB, otherwise an asset.
   - `i-<blob id>` index records, which make pushes idempotent.
   - `header-r` and `header-k`.
2. **Ordering by explicit sequence.** A push atomically saves the blob, its
   index record, and `head` with `seq + 1`, conditional on `head`'s change
   tag; it retries on conflict. A pull fetches `b-<n>` by name up to
   `head.seq` and fails on a gap.
3. **Cursor** `0x01 ‖ epoch ‖ seq`. A missing zone or a changed epoch is a
   feed reset: the device relays its whole log (as a clone does, ADR-023 §5)
   and pulls from the start before pushing.
4. **Sealed headers.** The header is sealed twice with AES-256-GCM:
   - `header-r` under `HKDF(recovery code, salt, "brega/v1/icloud-header-recovery")`;
   - `header-k` under `HKDF(VK, salt, "brega/v1/icloud-header-key")`.

   Each is `0x01 ‖ salt ‖ nonce ‖ ciphertext`. Only the salt is in clear.
   Both are written at creation and on every recovery-code reset; other
   devices adopt a newer recovery slot from `header-k`.
5. **Vault tag** `HKDF(vault_id, "", "brega/v1/icloud-vault-tag")[..16]`
   identifies the vault without revealing its id, so a device holding a
   different vault is detected (spec D4).

The full byte layout is in the spec's
[contracts/icloud-records.md](../../specs/001-icloud-sync/contracts/icloud-records.md).

## Consequences

**Positive:**

- iCloud holds only ciphertext and opaque names; N-01 stands as written.
- Total order and exactly-once append, using only documented CloudKit
  primitives.
- A fresh device recovers with the recovery code alone, through the
  existing ADR-022 slot.

**Negative:**

- Every push reads and conditionally writes `head`, so concurrent pushes from
  two devices retry; this is acceptable for one owner and two devices.
- `header-r` can only be written while the recovery code is known, so vaults
  created before this change need the code entered once, or reset, to enable
  iCloud recovery.
- The feed is never compacted, so it grows with history and a new device's
  join takes longer over time. Compaction is deferred (spec 001, out of
  scope).
- A new persisted format with its own versions (`head.format`, the sealed
  header version, the cursor version), outside `FORMAT_VERSION`.

**Neutral:**

- Apple can see record counts, sizes, timing, and one random salt.
- The local vault format and schema don't change.
