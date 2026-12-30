# Architecture Decision Records (ADRs)

This directory contains Architecture Decision Records for the Brega project. Each ADR documents a key architectural decision, its context, and consequences.

## Index

| ADR | Title | Status |
|-----|-------|--------|
| [ADR-001](ADR-001-rust-zero-io-core.md) | Rust with zero-I/O core crate | Accepted |
| [ADR-002](ADR-002-end-to-end-encryption.md) | End-to-end encryption with per-item envelope encryption | Accepted (amended by ADR-011; for the app, by ADR-025) |
| [ADR-003](ADR-003-event-sourced-sync.md) | Event-sourced sync with vector clocks | Accepted (conflict handling amended 2026-12-01 per ADR-021: automatic merge with history) |
| [ADR-004](ADR-004-sqlite-app-layer-encryption.md) | SQLite with app-layer encryption | Accepted (amended by ADR-014) |
| [ADR-005](ADR-005-platform-bindings.md) | Platform bindings via UniFFI and WASM | Accepted |
| [ADR-006](ADR-006-licensing-dual-license.md) | Licensing — Apache-2.0 core, AGPL-3.0 server | Accepted (superseded by its 2026-12-30 amendment: AGPL-3.0-only for all of brega) |
| [ADR-007](ADR-007-monetization-open-core.md) | Monetization — Open core with paid hosted sync | Accepted |
| [ADR-008](ADR-008-unified-domain-model.md) | Four unified domains — tasks, habits, time tracking, focus | Accepted |
| [ADR-009](ADR-009-natural-language-cli.md) | Natural language CLI with dual-mode parsing | Accepted |
| [ADR-010](ADR-010-srp-authentication.md) | SRP-6a authentication | Accepted (amended by ADR-011) |
| [ADR-011](ADR-011-account-based-self-host-two-secret-auth.md) | Account-based self-host with two-secret (1Password-style) auth | Accepted (2SKD core landed in #126; format break ratified by ADR-013; amended by ADR-016) |
| [ADR-012](ADR-012-client-account-onboarding.md) | Client account onboarding — Emergency Kit, Setup Code, shared orchestration | Accepted |
| [ADR-013](ADR-013-vault-format-versioning-policy.md) | Vault format versioning & 1.0 compatibility policy | Accepted |
| [ADR-014](ADR-014-at-rest-encryption-app-layer-aead.md) | At-rest encryption — app-layer AEAD for 1.0, SQLCipher deferred | Superseded by ADR-021 (contains a correction) |
| [ADR-015](ADR-015-pre-1.0-security-audit-status.md) | Pre-1.0 security audit status — documented unaudited stance | Accepted |
| [ADR-016](ADR-016-three-id-identity-and-adoption.md) | Three-ID identity model & local→server adoption | Accepted (amends ADR-011) |
| [ADR-018](ADR-018-backup-restore-format-and-modes.md) | Encrypted backup & restore — format and restore modes | Accepted (partly superseded by ADR-025) |
| [ADR-019](ADR-019-server-retained-snapshots-and-pitr.md) | Server data portability & retained snapshots (export, import, PITR deferral) | Accepted |
| [ADR-020](ADR-020-external-calendar-busy-time.md) | Read-only busy/free time from external calendars | Accepted |
| [ADR-021](ADR-021-iphone-mac-first-product-direction.md) | iPhone + Mac first product direction (v1 re-baseline) | Accepted (supersedes ADR-014; amends ADR-003 conflict handling; D-07 and D-14 amended by ADR-025) |
| [ADR-022](ADR-022-vault-format-v3.md) | Vault format v3 — SQLCipher package, key slots, iCloud Keychain key model | Accepted (amends ADR-013; partly superseded by ADR-025) |
| [ADR-023](ADR-023-app-sync-transport-boundary.md) | App sync transport boundary — opaque blobs, ordered feed, outbox | Accepted (§1 amended by ADR-025) |
| [ADR-024](ADR-024-icloud-sync-records.md) | iCloud sync records — ordered feed, sealed headers | Accepted (record layout superseded by ADR-025) |
| [ADR-025](ADR-025-shared-kafkade-vault-format.md) | Adopt the shared kafkade vault format | Accepted |

## Categories

### Core Architecture

- ADR-001: Zero-I/O core crate design
- ADR-004: SQLite storage strategy
- ADR-005: Cross-platform bindings

### Security & Privacy

- ADR-002: End-to-end encryption design
- ADR-004: At-rest storage encryption (app-layer AEAD; SQLCipher deferred)
- ADR-010: Zero-knowledge authentication
- ADR-011: Account-based self-host with two-secret (1Password-style) auth
- ADR-013: Vault format versioning & 1.0 compatibility policy
- ADR-014: At-rest encryption — app-layer AEAD for 1.0, SQLCipher deferred
- ADR-015: Pre-1.0 security audit status — documented unaudited stance
- ADR-016: Three-ID identity model & local→server adoption
- ADR-018: Encrypted backup & restore — format and restore modes
- ADR-019: Server data portability & retained snapshots (export, import, PITR deferral)
- ADR-025: Adopt the shared kafkade vault format (keys, recovery, backups, sync records)

### Synchronization

- ADR-003: Event-sourced sync with conflict resolution
- ADR-016: Local→server adoption (identity model & binding state machine)
- ADR-019: Server export/import round-trip (unblocks cross-server migration)
- ADR-023: App sync transport boundary (opaque blobs, ordered feed, outbox)
- ADR-024: iCloud sync records (sequenced feed, sealed headers, vault tag)
- ADR-025: Shared kafkade sealed records and joining a second device

### Domain Model

- ADR-008: Unified task/habit/time/focus model

### User Experience

- ADR-009: Natural language CLI interface

### Business Model

- ADR-006: Open source licensing strategy
- ADR-007: Monetization model

## ADR Format

All ADRs follow this format:

```markdown
# ADR-NNN: Title

**Status:** Accepted
**Date:** YYYY-MM-DD

## Context
[What is the issue/decision?]

## Decision
[What was decided?]

## Consequences
[What are the implications?]
```

## Contributing

When proposing a new architectural decision:

1. Create a new ADR file: `ADR-NNN-short-title.md`
2. Use the next available number
3. Start with **Status:** Proposed
4. Include thorough context and consequences
5. Submit for review

Once accepted, update the status and add to this index.
