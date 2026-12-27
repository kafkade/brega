# Contract: iCloud records and sealed header

Persisted format in the owner's private CloudKit database. Accepted in
[ADR-024](../../../docs/adr/ADR-024-icloud-sync-records.md). Every byte
layout carries a version so later builds can extend it (ADR-013).

> **Superseded 2026-12-26** by
> [ADR-025](../../../docs/adr/ADR-025-shared-kafkade-vault-format.md): iCloud
> will hold the shared kafkade
> [sealed records](https://github.com/kafkade/kafkade-core/blob/main/docs/vault-format.md#sealed-record)
> instead, in kafkade-core's Phase 3. This contract describes the current
> code; it isn't carried over.

## Zone

- Container: the app's default iCloud container (identifier from #249).
- Database: private. Zone: `brega-vault`. One vault per Apple ID.

## Records

| Name | Type | Fields |
| --- | --- | --- |
| `head` | `Head` | `seq` Int64 ≥ 0; `epoch` 16 random bytes; `vaultTag` 16 bytes; `format` Int64 = 1 |
| `b-<seq>` | `Blob` | `data` Bytes (≤ 700 KB) **or** `asset` Asset |
| `i-<32 hex>` | `Index` | none |
| `header-r` | `SealedHeader` | `sealed` Bytes |
| `header-k` | `SealedHeader` | `sealed` Bytes |

No other fields. Record names other than `b-<seq>` are constants or derived
from opaque ids, and no field holds plaintext (N-01).

## Operations

**Claim** (zone empty or missing): create the zone, then save atomically
`head` (`seq = 0`, new `epoch`, `vaultTag`), `header-k`, and `header-r` when
it is available (research R13), with a policy that fails if `head` exists. If
it fails because `head` exists, re-read it and compare `vaultTag`. After a
claim the device calls `sync_feed_reset()` so its whole log is uploaded.

**Push(blob)**:

1. Read `head` (change tag *t*, `seq` *s*).
2. Atomic save of `b-<s+1>`, `i-<id>`, and `head` with `seq = s+1`, using
   `ifServerRecordUnchanged` on tag *t*.
3. If `head` changed, go to 1 (bounded retries with backoff). If `i-<id>`
   already exists, return success with no change.
4. Return only after the save completes (durable).

**Pull(after cursor)**:

1. Read `head`. If the zone is missing, claim it again and return a feed
   reset. If `head.epoch ≠ cursor.epoch`, return a feed reset.
2. Fetch `b-<cursor.seq+1>` … up to 50 records or `head.seq`, by name.
3. If any requested name is missing, fail with nothing applied.
4. Return blobs in sequence order, cursor `(epoch, last seq)`, and
   `hasMore = last seq < head.seq`.

**Reseal headers** (after a recovery-code reset): save `header-r` and
`header-k`, overwriting.

## Cursor bytes (opaque to the core)

```text
0x01 ‖ epoch[16] ‖ seq: u64 big-endian      (25 bytes)
```

A `nil` cursor, or one with an unknown version byte, means "from the start of
the current epoch".

## Sealed header bytes

```text
version: u8 = 0x01
salt:    [u8; 32]   random per seal
nonce:   [u8; 12]   random per seal
ct:      AES-256-GCM(key, nonce, aad, VaultHeader::to_bytes())

key  (header-r) = HKDF-SHA256(ikm = recovery code bytes, salt, info = "brega/v1/icloud-header-recovery")
key  (header-k) = HKDF-SHA256(ikm = VK,                  salt, info = "brega/v1/icloud-header-key")
aad             = "brega-icloud-header" ‖ version ‖ slot   (slot = b'r' or b'k')
```

Opening fails with the same `InvalidVaultOrCredentials` error for a wrong
code, a wrong key, or a tampered record (no oracle). A version byte above
`0x01` reports "needs a newer version of brega"; the byte is in clear, so this
reveals nothing.

## Vault tag

```text
vaultTag = HKDF-SHA256(ikm = vault_id (16 bytes), salt = "", info = "brega/v1/icloud-vault-tag")[..16]
```
