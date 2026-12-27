# Security Policy

## Audit status: unaudited (pre-audit)

> **brega's own cryptographic protocol and implementation have not yet been
> independently audited.** As of 1.0, only the underlying
> [RustCrypto](https://github.com/RustCrypto) *primitives* brega builds on have
> had external review — brega's **composition** of them (key hierarchy, 2SKD,
> vault format & AEAD usage, the SRP-6a handshake and channel binding, the sync
> protocol, and the server's zero-knowledge claims) has **not** been reviewed by
> an external party.

This is a deliberate, documented decision for 1.0, not an oversight — see
[ADR-015](docs/adr/ADR-015-pre-1.0-security-audit-status.md). Most real-world
cryptographic failures are composition and protocol errors rather than broken
primitives, so "built on audited crates" is **not** the same as "audited
product." We are being explicit about that distinction so you can make an
informed choice.

**What this means for your threat model.** brega's marketed guarantees
(end-to-end encryption, zero-knowledge sync server, two-secret key derivation)
are designed in good faith and documented in the ADRs and the
[threat model](docs/architecture.md#55-threat-model), but they have not been
independently verified. If your use case requires an externally attested
cryptographic guarantee, treat brega as **pre-audit** and weigh that accordingly.

**Our commitment.** We have scoped an external crypto/security review — the full
surface list, artifacts, and findings process are published in the
[audit scoping brief](docs/security/audit-scope.md) — and we intend to commission
it, track and remediate findings, and publish a summary/attestation. This
"unaudited (pre-audit)" notice will be **updated when that review lands**, not
quietly removed beforehand.

If you have the expertise to review any of the surfaces in the scoping brief, we
welcome it — please coordinate via the private reporting channel below.

## Supported Versions

| Version | Supported          |
|---------|--------------------|
| 1.x     | :white_check_mark: |

Only the latest release is supported with security updates.

## Reporting a Vulnerability

**Please do not open a public issue for security vulnerabilities.**

If you discover a security vulnerability in brega, please report it through
GitHub's private vulnerability reporting feature:

1. Go to the [Security tab](https://github.com/kafkade/brega/security) of this repository
2. Click **"Report a vulnerability"**
3. Fill out the form with details about the vulnerability

### What to expect

- **Acknowledgment**: We will acknowledge your report within **48 hours**
- **Assessment**: We will assess the severity and impact within **7 days**
- **Resolution**: We aim to release a fix within **90 days** of the initial report, depending on complexity
- **Disclosure**: We will coordinate disclosure timing with you

### What to include

- A description of the vulnerability
- Steps to reproduce the issue
- The potential impact
- Any suggested fixes (if you have them)

### Scope

Security issues in brega may include:

- Cryptographic weaknesses in the vault format or key hierarchy
- Key material exposure in error messages, logs, or Debug output
- Vault key leakage through session files or memory
- Bypass of encryption (plaintext data reaching the server/sync layer)
- Argon2id parameter downgrade attacks
- SRP-6a authentication bypass or verifier leakage
- SQLite injection in the storage layer
- Path traversal in import/export file handling
- Cross-domain data leakage (task data visible in habit context without authorization)
- Memory safety issues (though `unsafe` code is forbidden in core)

### Out of scope

- Third-party forks or unofficial builds
- Issues in upstream dependencies (report those to the dependency maintainers)
- Social engineering attacks (phishing for the master password)
- Physical access to an unlocked device

## Cryptographic Details

brega defines **no custom cryptographic primitives**. It uses audited
[RustCrypto](https://github.com/RustCrypto) crates exclusively:

- **AES-256-GCM** for symmetric encryption (aes-gcm crate)
- **Argon2id** for password-based key derivation (argon2 crate)
- **HKDF-SHA256** for domain-separated key derivation (hkdf crate)
- **SRP-6a** for zero-knowledge authentication (srp crate)
- **X25519** for key exchange (x25519-dalek crate)

All key types implement `Zeroize` and `ZeroizeOnDrop` for memory safety.

> **Note:** These *primitives* are independently audited; brega's **protocol and
> its composition of them are not yet** (see
> [Audit status](#audit-status-unaudited-pre-audit) above). Using audited
> building blocks does not by itself guarantee the assembly is correct.

## Encryption at Rest

> **Planned change ([ADR-025](docs/adr/ADR-025-shared-kafkade-vault-format.md),
> approved 2026-12-26).** The app will move to the shared
> [kafkade vault format](https://github.com/kafkade/kafkade-core/blob/main/docs/vault-format.md):
> a random database key kept on the device, encryption that can't be turned
> off, a 30-character recovery code, the sync key kept out of iCloud Keychain
> unless you turn that on, age backups with a passphrase, and
> XChaCha20-Poly1305 sync records. None of that is built yet. This section
> describes the current code.

Vaults use format v3 ([ADR-022](docs/adr/ADR-022-vault-format-v3.md)): a package
directory holding a non-secret `header` and a **SQLCipher** database
(`vault.db`) keyed from the Vault Key (VK). Every database page is encrypted,
including tasks, habits, time blocks, checklists, and the undo log, so a stolen
vault exposes no domain data. Event payloads are additionally AEAD-encrypted
per item for sync.

VK is never stored in the clear in the vault:

- **App:** VK is kept in the iCloud Keychain (a synced item to set up your
  other device, plus a device-only copy that requires Face ID / Touch ID). The
  header holds VK wrapped under a key derived from your **recovery code**
  (128 bits, shown once).
- **CLI (dormant):** VK is wrapped under the MEK derived from your password
  **and** Secret Key ([ADR-011](docs/adr/ADR-011-account-based-self-host-two-secret-auth.md)).

What remains visible without a key: the header (vault and account ids, format
version, creation time, KDF parameters, and the wrapped keys) and the size of
the database. On iOS, the vault also uses Data Protection (available after the
first unlock following boot).

Vaults from builds before format v3 kept domain tables in plaintext. v3 builds
refuse them; export with the old build, re-initialize, and import.

Note that brega's protection against a **hostile sync host** does not depend on
at-rest storage encryption: sync events carry their own AEAD envelope, so the
server only ever sees opaque ciphertext regardless of the local storage format.

## Thank You

We appreciate responsible disclosure and will credit reporters (with their
permission) in our release notes and changelog.
