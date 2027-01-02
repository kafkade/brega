<!-- markdownlint-disable MD024 -->

# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Added

- **Task effort estimates** (#228): tasks take an optional estimate entered as
  `90m`, `2h`, or `1h30m`; zero, negative, and malformed values are rejected.
  Estimates sync between devices and carry over to the next instance of a
  recurring task.
- **Area weekly budgets** (#229): areas can be renamed, recolored, archived, and
  given an optional weekly time budget (no budget unless set).
- **Reschedule history** (#230): each time a task's planned day or due date
  moves to a later day it is recorded, and moves made on two devices at once are
  both kept.
- **Weekly Review data** (#231): per area for the current ISO week in the local
  time zone — budget, tracked time, planned time from estimates, unestimated,
  overdue, and slipped tasks, and high-priority tasks with no planned day.
  Correct across DST changes and for timers spanning midnight or the week
  boundary.
- **Onboarding and unlock in the app** (#235): first launch creates the vault
  and shows the recovery code once, and you confirm it by typing its last
  group. Later launches unlock with Face ID / Touch ID (or the device password
  where there's no sensor); cancelling keeps the vault locked. A new device
  opens the vault with the key from iCloud Keychain or the recovery code, and
  Settings can reset the code. No master password or account.
- **brega app for iPhone and Mac** (#234): one SwiftUI app for iOS 26 and
  macOS 26 over the Rust core, built and tested in CI on both platforms. Early
  build: unlock and screens are being reworked for v1.
- **Recovery code** (#233): creating a vault shows a 26-character recovery code
  once. With it, a new device can open the vault or restore an encrypted backup
  without a password; it can be reset, which retires the old code.
- **Tasks and areas in the app** (#236): Today (planned or due today, plus
  overdue), Inbox, Upcoming, Logbook, and one list per area. Create and edit
  tasks with a planned day, due date, estimate (`45m`, `1h30m`), and priority;
  complete, reopen, plan for today or tomorrow, move between areas, and delete.
  Areas have an optional weekly budget; when one is archived, its unplanned
  open tasks show in the Inbox. On the Mac, drag tasks onto Today or an area in the sidebar.
  Projects, tags, and Evening are no longer shown in the app.
- **Timers and time totals in the app** (#238, R-04): start a timer on a task
  from its details (or ⌘T on the Mac) or on free-form work from the
  Timer screen; starting one stops the running timer, so at most one runs. The
  Timer screen shows today's and this week's tracked time by area and by task,
  and a task's details show all time tracked on it. Days and ISO weeks follow
  the local time zone, so timers across midnight are split between days and
  DST days count their real 23 or 25 hours.
- **Focus in the app** (#237, R-03, R-05): start focus on a task from its
  details (or ⌘⇧F on the Mac) or from the Timer screen; it defaults to one
  25-minute interval. The countdown keeps going while the app is in the
  background or closed, and a notification fires when the interval and the
  break after it end. Focused time is logged on the task as it actually
  happened: pauses don't count, and an interval that ran out while the app
  was away is logged up to its end, not until you return. Pause, resume,
  finish early, and stop. Starting focus stops a running timer and vice
  versa, so no minute counts twice, and completing a task stops its timer and
  focus. A habit to build can opt in to "Focus sessions count toward this
  habit": any focus time then logs it for the day, at most once a day.
- **Habits in the app** (#239, R-06): add a daily habit (with an optional
  identity line), check it off for today, and tap again to undo. Each habit
  shows its current and best streak; a streak stays alive until the end of
  the day after the last one done. Archive a habit from its row or details;
  its history is kept. A day counts once however it was logged (by hand,
  by focus, or on another device), and it is the local day you logged it on,
  so streaks stay right across midnight, daylight saving time, and travel.
- **Weekly Review in the app** (#240, R-12): from Lists on iPhone or the
  sidebar on the Mac (⌘7), see each area's week: time tracked and time
  planned from estimates against its weekly budget, plus tasks overdue,
  slipped (moved later twice), without an estimate, and high priority with no
  planned day, and areas with nothing planned. Work outside any area shows in
  a "No area" row.
- **Encrypted backup and restore in the app** (#243, R-08, R-09): Settings ›
  Back Up Now saves an encrypted copy of the whole vault to a file you choose
  (Files, iCloud Drive). On a new device, "Restore from a backup" opens it
  with the recovery code you had when it was made, or with no code when the
  device already has the vault key from iCloud Keychain. Restoring never
  replaces an existing vault, and a wrong code or a damaged file is refused.
- **The brega app icon** (#318): the ember dot and arrow, cut from paper, on
  the Home Screen and in the Mac Dock, in light, dark, tinted and clear
  appearances. The README logo uses the same redrawn mark.

### Changed

<!-- Maintainer: change the date below to the day this pull request merges, if it isn't 2026-12-30. -->
- **brega is now licensed AGPL-3.0-only** (2026-12-30, #307), all of it,
  following kafkade's [licensing decision](https://github.com/kafkade/kafkade-core/blob/main/docs/licensing.md)
  and the amended [ADR-006](docs/adr/ADR-006-licensing-dual-license.md):
  anyone who distributes a changed version, or runs a changed server for
  others, must offer its source. Before, everything except the sync server
  was Apache-2.0. The brega name, mark and icon are covered by the new
  [names policy](TRADEMARKS.md), and material from elsewhere is listed in
  [THIRD_PARTY.md](THIRD_PARTY.md). Releases up to v0.5.0 stay available under
  their earlier licences. Outside code isn't accepted for now, so the DCO
  sign-off is gone ([CONTRIBUTING](CONTRIBUTING.md)). Settings → About links
  to the new licence.
- **Your data is stored with kafkade's shared code and a key made on your
  device** (#308, [spec 003](specs/003-shared-store-keys/spec.md)): the
  library is always encrypted, its key never leaves this device's Keychain
  (behind Face ID, Touch ID or the passcode) and never goes to iCloud, a file
  or a device backup, and the library itself is left out of device backups. A
  library that can't be opened (a missing key, another key, damage, a newer
  version) is explained and kept, never replaced with an empty one, and brega
  waits when the key isn't on this device yet; you can erase this device's
  copy after confirming, which leaves iCloud, your other devices and your
  backups alone. Your recovery code now opens
  your vault from iCloud or a backup, not this device's copy; joining from
  iCloud or restoring a backup makes a new library with its own key.
  Building the app yourself now needs a signing team (a free Personal Team
  works). **Breaking:** vaults from earlier test builds aren't opened or
  carried over: erase them, then bring their data back from iCloud or a
  backup.
- **Planned encryption design (partly built)**: brega will use the shared
  kafkade vault format (ADR-025). The database key stays on the device and
  encryption can't be turned off. The sync key stays out of iCloud Keychain
  unless you turn that on, and a second device joins with a 30-character
  recovery code or a QR code from a device already set up. Backups become age
  files with a passphrase. Vaults, backups and iCloud data from earlier builds
  won't carry over.
- **CLI, server, web console, CalDAV, and import/export are dormant** (#232):
  tagged releases no longer ship CLI binaries or update the Homebrew formula,
  and these crates are no longer published or built by default. The code stays
  in the repository; 0.5.0 remains installable.
- **Faster with large vaults** (#244, N-07): task lists, the Timer screen's
  totals, and the Weekly Review load about 3× faster in the core, and the app
  turns thousands of tasks into a list about 20× faster. With 5,000 tasks and
  50,000 sync events every list and action takes well under 100 ms.
- **Accessibility** (#244, N-08): priority is shown with one to three
  exclamation marks, not color alone; error, warning, and button text meet
  WCAG AA contrast; habits, the Weekly Review, focus, and the timer lay
  out without cutting off text at the largest text sizes; and VoiceOver reads
  each habit's check-off button with the habit's name, and each task's
  complete button with the task's title.
- **Concurrent edits merge automatically** (#241, R-07): when two devices
  change the same field while apart, both end up with the latest edit and the
  other value is kept in history, instead of the edit being flagged for
  review. A delete beats a concurrent edit on every device, and the edit's
  values are kept.
- **Vault format v3** (#233, [ADR-022](docs/adr/ADR-022-vault-format-v3.md)):
  a vault is now a `.bregavault` folder holding a header and an encrypted
  database. **Breaking:** vaults from earlier builds no longer open; export them
  with the old build, re-initialize, and import.

- **Renamed tock → brega** (#226): crates (`brega-*`), binaries (`brega`, `brega-server`), environment variables (`BREGA_*`), config directory, vault/backup file extensions (`.bregavault`, `.bregabak`), Swift modules (`BregaFFI`, `BregaSwift`), and docs. Cryptographic labels moved to `brega` with vault format v3 (#233); only `TOCK1:` setup codes and server database filenames keep the old name while that code is dormant.
- **Product direction re-baselined** (2026-11-26): the first release becomes an
  iPhone + Mac app renamed **brega**, with iCloud sync; the CLI, self-hosted
  server, and web console are dormant. See [docs/release-v1.md](docs/release-v1.md),
  [docs/roadmap.md](docs/roadmap.md), and
  [ADR-021](docs/adr/ADR-021-iphone-mac-first-product-direction.md). Proposed
  [ADR-020](docs/adr/ADR-020-external-calendar-busy-time.md) covers read-only
  busy/free calendar reads.
- **SQLite library updated**: `rusqlite` 0.44, the version every other kafkade
  app uses, which brings SQLCipher 4.21. Existing databases open unchanged.

### Fixed

- **Sync convergence** (#241): two devices editing the same field, or one
  deleting what the other edited, no longer end up with different data after
  syncing.
- **Habit streaks** (#239): streaks no longer use UTC days (a late-evening
  log could count for the next day), drop to 0 as soon as a day is missed
  instead of at the next log, and logging the same habit twice in a day no
  longer counts twice.
- **Focus logs actual time** (#237): a focus interval no longer logs its full
  planned length when finished early (it logs the time actually focused), and
  pausing a break resumes the break instead of starting a new interval.
- **Sync across app versions** (#227, R-13): a device on an older schema now
  applies the columns it knows from a newer device's changes instead of
  dropping the whole update as a conflict, and keeps the columns it doesn't
  know so they survive its own edits. Adding a column in an upgrade no longer
  re-sends every unchanged row, and values a newer device
  sent are kept when the older device upgrades. Synced edits to an area no
  longer risk detaching its tasks.
- **Sync with a newer app version** (#251): a device on an older version no
  longer stops syncing when a newer device sends a kind of data it doesn't
  know; it keeps that data aside and applies it after updating.
- Lists ordered by time (annotations, time blocks, focus sessions) could show
  items out of order when a timestamp's fractional seconds ended in zero (most
  often on Windows); stored timestamps now sort chronologically.
- **Accessibility at first launch and unlock** (#244, N-08): at the largest
  text sizes the welcome, unlock, and recovery screens scroll instead of
  cutting off text, the recovery code field shows a placeholder that fits,
  and the sync status in Settings stacks under its icon. "I have a recovery
  code", "Restore from a backup", "Use recovery code", and "Back" are easier
  to tap, and error messages use a red that's readable against the
  background.

### Security

- **Whole-vault encryption at rest** (#233, N-02): the vault database is
  encrypted with SQLCipher under a key derived from the vault key, so task,
  habit, time, and focus data, the undo history, and backups no longer contain
  readable text. The vault key is kept wrapped by the recovery code (app) or by
  password + Secret Key (CLI), never in the clear.

- Upgrade bundled SQLite and URL parsing dependencies to address
  RUSTSEC-2026-0459 and RUSTSEC-2026-0592.
- **Corrected the at-rest encryption documentation**: SECURITY.md and ADR-014
  claimed task and habit contents were encrypted at rest. Only event-log payloads
  and device keys are; the domain tables are plaintext in the vault file. The
  first release fixes this with SQLCipher.

### Added

- **`tock account export` and `tock account import`** (#202): one-command
  client-side round-trip through a sync server, closing the wrapper deferral
  recorded in [ADR-019](docs/adr/ADR-019-server-retained-snapshots-and-pitr.md)
  §6. `tock account export [--out FILE]` downloads your vault's ciphertext
  archive (non-secret header + full event log) from the server it is bound to and
  reminds you that decrypting it still needs your password and the Secret Key from
  your Emergency Kit. `tock account import FILE` uploads an archive back,
  reporting accepted/duplicate counts; it is idempotent, and it refuses an archive
  belonging to a different vault so foreign events can never be injected into your
  bucket. Import always targets the server the vault is **bound** to — there is no
  `--server` override, because pointing an import at an arbitrary server would make
  that server claim your vault and split your history across two of them; changing
  servers stays `adopt --migrate`'s job. Both authenticate with the existing SRP
  session (bearer + channel binding) and move ciphertext only — the client never
  decodes an event payload. On import the vault's **current local header** is
  uploaded rather than the archived one, so replaying an old archive after a
  password rotation cannot strand your other devices.

- **`tock account adopt --migrate` now warns when history is left behind**
  (#202): a migration moves the vault's *binding*, but adoption's initial push
  only carries changes the device had not yet synced — so a fully-synced vault
  arrives at the new server with its header and an **empty event log**, and a new
  device signing in there would see an empty vault. `--migrate` now prints a
  `Binding moved:` summary saying so and pointing at the remaining
  `tock account import` + `tock sync` steps.

- **Server-migration & "download my data" guide** (#202): new
  [docs/migration.md](docs/migration.md) walks the end-to-end move between servers
  (`account export` → `adopt --migrate` → `account import` → `sync`), preserving
  the client-minted crypto identity **A**/**V**. It documents *why* that ordering
  is the one that works — `import` needs a live session on the destination server,
  `export` must precede `--migrate` (which revokes the old server's credentials
  first), and `adopt --migrate` alone pushes only pending local deltas, so a
  fully-synced vault would otherwise arrive with an empty event log. It also
  covers the authoritative-server invariant and how `--migrate` / `disconnect`
  interact ([ADR-016](docs/adr/ADR-016-three-id-identity-and-adoption.md) §4), the
  ciphertext-export + Emergency-Kit "download my data" path, the unencrypted
  `tock export` escape hatch and its warning, and the no-lock-in argument behind
  [ADR-007](docs/adr/ADR-007-monetization-open-core.md). The whole sequence is
  proven end to end against two live servers in
  `crates/tock-cli/tests/e2e_migration.rs`.

- **Server ciphertext export + import (round-trip) and scheduled retained
  snapshots** (#201): three **distinct** server-side data capabilities, all of
  which move ciphertext only and never decrypt.
  - *Export (portability).* `GET /v1/vaults/:vault_id/export` streams an
    account's non-secret vault header plus its full event log as a portable
    archive. An offline operator equivalent, `tock-server admin export
    [--all | --account <id>]`, writes per-user ciphertext archives straight from
    the database with no running server — complementing (not replacing) the
    whole-volume `tar`.
  - *Import (restore / round-trip).* `POST /v1/vaults/:vault_id/import` loads an
    exported archive back into a vault, making export a real, reversible
    round-trip and enabling cross-server migration (#202). It is idempotent
    (duplicate event ids are ignored), claims a fresh unowned vault for the
    caller, and refuses a vault owned by another account.
  - *Server-retained snapshots (survive DB loss).* A background task periodically
    writes a consistent, ciphertext-only `VACUUM INTO` copy of the whole database
    to a retention directory and prunes to the newest *N* — so data survives even
    if the live DB is lost before anyone downloads an export. Configurable via
    `--snapshot-interval-secs` / `TOCK_SNAPSHOT_INTERVAL_SECS` (default daily,
    `0` disables), `--snapshot-dir` / `TOCK_SNAPSHOT_DIR`, and `--snapshot-keep`
    / `TOCK_SNAPSHOT_KEEP` (default 7); `tock-server admin snapshot` forces one
    offline. Strict WAL point-in-time recovery is intentionally deferred. See
    [docs/self-hosting.md](docs/self-hosting.md) and
    [ADR-019](docs/adr/ADR-019-server-retained-snapshots-and-pitr.md).

- **`tock backup create` and `tock backup restore`** (#200): create an
  outer-encrypted, transactionally-consistent full snapshot of your vault and
  restore it later — the first true backup path for Tock. `tock backup create
  [--out FILE]` takes a `VACUUM INTO` snapshot, hashes it, and seals it with
  AES-256-GCM under a domain-separated backup key derived from your Vault Key,
  binding an authenticated manifest (format tag/version, account id, vault id,
  event high-water mark, snapshot hash, salt, nonce) as the AEAD AAD. `tock
  backup restore FILE --mode <disaster-recovery|clone>` re-derives the key from
  your password and Secret Key, verifies the manifest, and swaps the database
  in place. The mode is **explicit, never inferred**: `disaster-recovery` keeps
  the original device identity, Lamport clock, sync cursor, and server binding
  so you resume as the same writer; `clone` mints a fresh device identity,
  resets the sync cursor, and clears the server binding so a second device
  reconciles remote history before its first push. See
  [ADR-018](docs/adr/ADR-018-backup-restore-format-and-modes.md).

### Security

- **Vault export is IDOR-safe** (#201): the new ciphertext export route
  authorizes with the same **double check** as every sync route — the session's
  bearer (`authorize_sync`) **and** vault ownership (`require_vault_access`),
  plus the SRP channel-binding tag — evaluated *before* any read. Guarding an
  export by "the vault's session" alone would be an insecure direct object
  reference (R7): it would let account A pull account B's ciphertext. The import
  route is guarded the same way, but by **claim-semantics** (`ensure_vault` +
  `claim_vault_for_account`) rather than the issue's literal `require_vault_access`
  wording — a deliberate choice so a restore/migration can import into a *fresh,
  unowned* vault while still returning `403` for a vault owned by another account
  (proven by the `import_authorization_is_idor_safe` test importing into an
  already-owned vault). This matches the existing push/put_header/put_onboarding
  ownership pattern; see
  [ADR-019](docs/adr/ADR-019-server-retained-snapshots-and-pitr.md). The server
  still never decrypts — export and import move ciphertext only.

- **Backups are outer-encrypted; export is not a backup** (#200): because
  materialized domain tables (task titles/notes, habit text, checklist item
  titles) are plaintext at rest (see
  [ADR-014](docs/adr/ADR-014-at-rest-encryption-app-layer-aead.md)), a naive file
  copy would leak them. `tock backup` seals the whole snapshot under
  `HKDF-SHA256(VK)` so the archive reveals nothing without your password **and**
  Secret Key — an archive made without the Secret Key is undecryptable by
  design. The authenticated manifest (bound as AEAD AAD, with the event
  high-water mark and snapshot hash) rejects tampered, truncated, or
  rolled-back archives, as well as cross-vault and cross-account restores.
  Separately, `tock export json`/`md` now prints a loud stderr warning that its
  output is **unencrypted portability data, not a backup**.

- **`tock account adopt` and `tock account disconnect`** (#197): connect an
  existing local-only vault to a sync server — and disconnect it again —
  without ever re-creating or re-encrypting it. `tock account adopt --server
  <url> --email <you>` keeps the vault's crypto identity intact (its account id
  and vault id are unchanged), lets the server mint its own principal, uploads
  the already-wrapped vault header, and runs an initial push. The server still
  only ever receives your SRP verifier, KDF parameters, vault id, and encrypted
  header — never your password, Secret Key, or any plaintext. A vault binds to
  exactly one server, so adopting a different server is refused unless you pass
  `--migrate`; re-running `adopt` from a second device is safe, continuing only
  when the crypto identity matches. `tock account disconnect` is the inverse: it
  revokes the server principal, resets the sync cursor, and clears stored
  credentials, returning the vault to local-only with every task preserved.
  `tock account status` now shows the current server binding. See
  [ADR-016](docs/adr/ADR-016-three-id-identity-and-adoption.md).

### Security

- **First-run local onboarding gate** (#198): creating a local-only vault now
  starts it with a **real password and a saved Emergency Kit** instead of a
  silent empty-password default, closing the data-lock + weak-default risk. The
  first command that would create a vault now **refuses an empty password**
  (rejecting `--password ""` / an empty `TOCK_PASSWORD`, and — with no terminal
  to prompt at — failing loudly rather than defaulting to empty), prompts
  interactively for a non-empty password with basic strength feedback, lets you
  **name the local account** (kept email-free until you `adopt` a server, per
  [ADR-016](docs/adr/ADR-016-three-id-identity-and-adoption.md) §9), shows the
  **Emergency Kit / Secret Key once** and requires an explicit "I saved it"
  confirmation, then **caches the Secret Key in the OS keyring** (never the
  password) so later commands open the vault without re-entering it. Scripts
  stay non-interactive: a non-empty `--password` / `TOCK_PASSWORD` is accepted
  without prompting. Existing vaults are unaffected — the vault format is
  unchanged (stays v2, [ADR-013](docs/adr/ADR-013-vault-format-versioning-policy.md)).

- **Backup & restore format and restore modes ratified** (#196): specified how a
  client-side backup is produced and restored **before** the feature is built
  (#200). Because materialized domain tables are plaintext at rest (ADR-014), a
  raw copy of the local SQLite file is a **plaintext archive**, not a safe backup.
  The ratified default is an **outer-encrypted full snapshot**: the whole database
  is sealed with AES-256-GCM under a domain-separated backup key
  `HKDF(VK, info="Tock/v1/backup", salt=random)` plus an **authenticated manifest**
  (format tag, account/vault ids, `kdf_version`, event high-water mark, snapshot
  hash) that defeats truncation/rollback. An event-log-only archive is documented
  as an alternative. Two restore modes are defined — **disaster recovery** (keep
  the device id + Lamport clock, resume sync) and **clone / second-device** (mint a
  new device id + signing key, reset the sync cursor, reconcile remote history
  before any push). Restore needs only your **password + Secret Key**; the
  Emergency Kit must be kept separate. Backup is explicitly distinct from
  `tock-export` (plaintext, lossy → portability). See
  [ADR-018](docs/adr/ADR-018-backup-restore-format-and-modes.md), building on
  [ADR-002](docs/adr/ADR-002-end-to-end-encryption.md) and
  [ADR-014](docs/adr/ADR-014-at-rest-encryption-app-layer-aead.md).

- **Pre-1.0 security audit status documented** (#173): tock 1.0 ships with an
  explicit **"unaudited (pre-audit)"** disclosure. tock's own cryptographic
  protocol and implementation (key hierarchy + 2SKD, vault format & AEAD usage,
  the SRP-6a handshake + channel binding, the sync protocol, and the server's
  zero-knowledge claims) have **not** yet been independently reviewed — only the
  underlying RustCrypto primitives have. `SECURITY.md` and `README.md` now carry
  a prominent audit-status notice, the threat model
  (`docs/architecture.md` §5.5) records the assurance-level caveat, and an
  auditor scoping brief is published at
  [`docs/security/audit-scope.md`](docs/security/audit-scope.md) so an external
  review can be commissioned as a hand-off. This is a deliberate, documented
  decision — see
  [ADR-015](docs/adr/ADR-015-pre-1.0-security-audit-status.md). The notice will
  be updated (not silently removed) once a genuine review lands and its findings
  are addressed.

- **At-rest encryption model ratified for 1.0** (#172): documented that 1.0
  protects data at rest with **application-layer AEAD** — task, habit, time,
  and focus payloads plus per-device keys are AES-256-GCM-encrypted under the
  Vault Key before being written — rather than full-database SQLCipher
  encryption. The local SQLite file is plain, so a stolen database exposes
  structural metadata (schema, event timestamps/ordering, entity IDs, device
  IDs, ciphertext sizes) but **no plaintext payloads**; for full at-rest file
  opacity today, layer OS full-disk encryption. `SECURITY.md` and the threat
  model now describe exactly what this does and does not protect, and
  SQLCipher page-level encryption is captured as a tracked post-1.0
  enhancement (#182) rather than an unmet commitment. See
  [ADR-014](docs/adr/ADR-014-at-rest-encryption-app-layer-aead.md), which
  amends [ADR-004](docs/adr/ADR-004-sqlite-app-layer-encryption.md).

- **Three-ID identity model & local→server adoption ratified** (#195):
  documented that tock uses **three distinct identifiers** and specified how a
  local-only vault is later published to a server. The three are: the
  **client crypto `account_id`** (minted on-device at first use, bound into the
  vault's key derivation, stable for the life of the vault), the **`vault_id`**
  (the sync bucket key), and the **server principal `account_id`** (minted by
  the server at registration). This corrects earlier "server-assigned
  `account_id`" wording that conflated the client crypto identity with the
  server principal. The ADR pins the adoption lifecycle
  (`LocalOnly → Adopting → ServerBacked`, with `disconnect` and abort/rollback),
  an authoritative-server invariant (a vault binds to one server; a second bind
  needs an explicit `--migrate`), the zero-knowledge invariant with an honest
  metadata-disclosure table, a UUIDv7 correlation mitigation, a threat model,
  and the recommendation to bind email at adopt rather than at first init. No
  plaintext or key material leaves the device and there is no vault-format
  change (stays `v2`). See
  [ADR-016](docs/adr/ADR-016-three-id-identity-and-adoption.md), which amends
  [ADR-011](docs/adr/ADR-011-account-based-self-host-two-secret-auth.md).

- **Sync-server registration hardening and identifier normalization** (#199):
  the sync server now **validates the vault header you upload at registration**
  — it parses the public header and, if the submitted vault id doesn't match the
  id embedded in the header, rejects the request with a clean `400` **before
  anything is stored** (a malformed header is likewise a `400`, never a `500`),
  so inconsistent material can never be persisted. The server still only ever
  reads public header fields and never sees your password, keys, or any
  plaintext. Login identifiers are now **normalized (Unicode NFKC + case
  folding)** consistently at both registration and login, so `Alice`, `alice`,
  and full-width or combining-mark variants resolve to one account and can't be
  used to register confusable near-duplicates; the SRP proof is unchanged and no
  client update is required. Residual limitation, documented deliberately:
  normalization does not defend against cross-script homoglyphs (e.g. Cyrillic
  `а` vs Latin `a`). `tock account adopt --migrate` reconciliation is now
  defined as disconnect-old-then-adopt-new, sharing the same teardown as
  `disconnect` (revoke the old server principal, reset the sync cursor, clear
  credentials) so a failed or retried migration leaves the vault local-only
  rather than split across two servers. See
  [ADR-016](docs/adr/ADR-016-three-id-identity-and-adoption.md).

### CI

- **macOS code signing + notarization wired into releases** (#174): the
  `build` job in [`release.yml`](.github/workflows/release.yml) now signs the
  macOS `tock` CLI binary with the Developer ID Application certificate
  (hardened runtime + secure timestamp) and notarizes it via `notarytool`, so
  tagged releases can ship macOS artifacts that install without Gatekeeper
  friction. The step is **gated on the Apple signing secrets**
  (`APPLE_TEAM_ID`, `APPLE_DEVELOPER_ID_APPLICATION_P12` + password, and the
  `APPLE_NOTARY_*` notary creds): until those are provisioned it emits a loud
  warning and ships an unsigned binary, so the workflow never hard-fails
  before the certificate exists. No workflow **job** names changed (only a
  step was added), so branch protection in
  `kafkade/github-infra:repo_tock.tf` needs no update. See
  [`docs/distribution/README.md`](docs/distribution/README.md).

- **Homebrew tap publishing wired into releases** (#175): a new `homebrew` job
  in [`release.yml`](.github/workflows/release.yml) runs after the GitHub
  Release is created, reads the per-target `.sha256` files from the release
  artifacts, renders a populated `Formula/tock.rb`, and pushes it to the
  `kafkade/homebrew-tap` tap so `brew install kafkade/tap/tock` resolves the
  just-built binaries. The job is **gated on the `HOMEBREW_TAP_TOKEN` secret**:
  until it (and the tap repo) are provisioned the job emits a loud warning and
  skips, so releases never hard-fail. Published from the hand-written
  `release.yml` rather than cargo-dist (which does not drive this repo's
  release), mirroring how macOS signing is handled. `release.yml` runs on tags
  only, so no branch-protection / `required_status_checks` change is needed. See
  [`docs/distribution/README.md`](docs/distribution/README.md).

### Changed

- **Vault format 1.0 compatibility policy** (#171): ratified the pre-1.0
  `v1` (password-only) → `v2` (two-secret / 2SKD) vault-format break as the
  **final** pre-1.0 break, and committed to a **forward** compatibility
  guarantee for the `v2` format from 1.0 onward. See
  [ADR-013](docs/adr/ADR-013-vault-format-versioning-policy.md).
  - **One-time upgrade note:** legacy `v1` vaults (created by pre-#126 builds)
    are not migrated automatically and must be re-initialized. If tock reports
    the legacy-format error, **export** from the old build, re-initialize with
    a current build (`tock account signup` / `tock init`), then **re-import**.
    Save the new Emergency Kit and Secret Key. No official release ever shipped
    `v1`, so this affects only early dogfooders.
  - **From 1.0 onward:** any `v2` vault written by a 1.x build opens on every
    later 1.x build (`MIN_COMPAT_VERSION` stays `2`); KDF/parameter hardening
    happens transparently via a `kdf_version` re-wrap with no data loss; and any
    future structural format change ships with an automatic in-place migration —
    you are never asked to re-init or re-enter data to keep an existing vault.
- **Web console scope ratified for 1.0** (#176): documented that the web
  surface (`apps/web`) is a self-host **admin + onboarding console** —
  signup, the first-run admin wizard, Emergency Kit + Setup Code, SRP login,
  account self-service (password rotation, device/session management), and the
  admin console — and that a **full productivity web client (tasks, habits,
  time, and focus in the browser) is explicitly out of scope for 1.0** (the
  browser has no local vault yet, so the tasks view is only an authenticated
  smoke check). The critical self-host path — first-run admin → save Emergency
  Kit → SRP login → authenticated call, with all SRP/2SKD performed in-browser
  and **no password or Secret Key ever transmitted** — is now covered by a
  real-WASM smoke test that runs in the `web` CI job, plus an opt-in true
  end-to-end test against a live `tock-server` (`TOCK_E2E=1`). The WASM bundle
  stays well under the 2 MB gzip budget.

### Documentation

- **1.0 readiness pass** (#177): validated the self-hosting quickstart against
  the actual stack and fixed doc drift in
  [`docs/self-hosting.md`](docs/self-hosting.md) — the CLI section now shows that
  `tock account signup`/`login` take the password via `--password` /
  `TOCK_PASSWORD` (they do not prompt) and that explicit `login` needs the Secret
  Key via `--secret-key` / `TOCK_SECRET_KEY`. Updated `README.md` and
  `SECURITY.md` to 1.0 maturity wording (supported-version line, ADR count),
  while **keeping** the deliberate "unaudited (pre-audit)" audit stance (#173,
  [ADR-015](docs/adr/ADR-015-pre-1.0-security-audit-status.md)). Added a clear
  note in the README and the self-hosting guide that the native
  iOS/iPadOS/macOS/watchOS apps are **not** part of 1.0 and arrive in a later
  **1.x** GA, and re-verified the backup/restore + upgrade instructions against
  `docker-compose.yml`.

- **Distribution channels for 1.0 documented** (#175): brought the Homebrew tap
  online in-repo and recorded explicit Nix and crates.io decisions in
  [`docs/distribution/README.md`](docs/distribution/README.md). `README.md` now
  documents `brew install kafkade/tap/tock`; the Homebrew section carries the
  remaining maintainer steps (create `kafkade/homebrew-tap`, add
  `HOMEBREW_TAP_TOKEN`). **Nix packaging is deferred for 1.0** (the flake ships
  the dev shell only; note strengthened in [`flake.nix`](flake.nix)) and
  **crates.io publishing is deferred for 1.0** (binary-first CLI release; the
  manual `workflow_dispatch` publish path remains available). The template
  [`homebrew/tock.rb`](docs/distribution/homebrew/tock.rb) URLs were corrected
  to match the real `tock-vX.Y.Z-<target>` artifact naming.

## [0.5.0] - 2026-07-02

### Added

- **Idle detection for active timers** (#155): tock now notices when you walk away while a timer or focus session is running and offers to reclaim the idle time instead of silently over-counting it. Because the timer isn't a background daemon, detection is in-terminal: every command records a lightweight "last activity" heartbeat while tracking is active, and on `tock time stop` (or `tock focus done`) tock measures the gap since your last activity. If it meets the configurable threshold, tock resolves the idle interval one of three ways — **keep** it as worked time (the old behavior), **discard** it by trimming the block back to your last activity, or **split** it off into a separate `(idle)` time block so the active portion stays intact. On an interactive terminal it prompts you to choose; otherwise it applies your configured default (never silently discarding). Three new `[time]` config keys drive it — `idle_detection` (on/off), `idle_threshold` (e.g. `10m`), and `idle_default` (`prompt`/`keep`/`discard`/`split`)
- **Scheduled tasks / calendar-slot scheduling** (#154): tasks now have a first-class `scheduled_for` slot — the GTD distinction between a *deadline* (when a task is due) and when you actually plan to work on it — with optional time-of-day. Set it inline with a `sched:`/`scheduled:` sigil in `tock add` and `tock modify` (e.g. `sched:2026-06-01` or `sched:2026-06-01T14:30`), or with the dedicated `tock schedule <sid> <when>` command, which accepts natural-language day-and-time phrases (`tomorrow 9am`, `next friday 15:30`, `2026-06-01 14:00`); `tock unschedule <sid>` clears the slot. A new `scheduled` view (`tock scheduled` / `tock view scheduled`) lists every open task that has a planned slot, and `tock agenda [day]` shows a day's agenda — scheduled tasks (timed first in chronological order, then all-day) interleaved with that day's time blocks, flagging any task whose start time falls inside a time block as an overlap. Tasks scheduled for today (or earlier) now also surface in the Today view and under the `+TODAY` filter, and you can filter on the slot directly with `+SCHEDULED` and `scheduled:<date>`. The slot shows in `tock show`, in compact list rows (`sched:…`), and in list/detail JSON, and round-trips through JSON import/export and the Apple (UniFFI) bindings
- **Checklist items** (sub-task checkboxes, #153): tasks can now carry an ordered list of lightweight checklist items — a title plus a done state, nothing else (no scheduling, tags, or nesting), per architecture §2.1. A new `tock checklist` command (alias `cl`) manages them by 1-based position: `add <sid> <text…>` appends an item, `ls <sid>` lists them with `[x]`/`[ ]` markers and a `done/total` header, `check`/`uncheck <sid> <index>` toggle completion, `rm <sid> <index>` removes and renumbers, and `reorder <sid> <from> <to>` moves an item. Checklist progress (e.g. `1/3`) surfaces in `tock list`/compact rows, in `tock show`, and in the TUI detail pane. Items round-trip through JSON export/import via a `checklist` array (the target shape for the future Things 3 checklist mapping) and are covered by `tock undo`/`redo`
- **Task annotations** (`annotate` command + storage, #151): tasks can now carry append-only, timestamped annotations — short notes that accumulate over time, separate from a task's single free-form `notes` field. `tock annotate <sid> "<text>"` attaches a note; `tock denotate <sid> <index>` removes one by the 1-based index shown in `tock show`. `tock show` lists annotations (numbered, with dates) in both table and `--json` output. Annotations round-trip through JSON export/import (`annotations: [{ body, created_at }]`) and render nested under each task in the Markdown `task-list` export. The Taskwarrior importer now maps `annotations` to real annotations — preserving each note's `entry` timestamp — instead of flattening them into `notes`. Annotations are covered by the existing sync and undo machinery
- **User configuration file** (`~/.config/tock/config.toml`, #149): tock now reads a typed TOML config on startup, so preferences persist across invocations instead of living only in flags. The file layers under env vars and CLI flags (precedence: defaults → file → env → flag) and every section is optional. `[general] default_view` sets the view shown by a bare `tock`; `[urgency]` overrides the urgency coefficients (`deadline`, `start_date`, `priority`, `age`, `tag`, `project`, `next`, `blocked`, `waiting`) plus per-tag boosts via `[urgency.tags]`, and the weights flow through the storage layer so the cached urgency always reflects your config; `[focus]` supplies Pomodoro defaults (work/short-break/long-break/cycles) that CLI flags still override; `[uda.<key>]` declares user-defined attributes that merge over the per-vault DB (config wins) and surface in `tock uda list`; `[keys]` remaps the TUI keybindings; and `[notifications] enabled = false` silences desktop/terminal notifications globally. A new `tock config` command inspects and scaffolds it: `config show` (effective merged config as TOML, or `--json`), `config path` (the resolved file location), and `config init` (writes a documented sample, `--force` to overwrite). The location honors `--config <path>`/`TOCK_CONFIG` and `XDG_CONFIG_HOME`. See the new [configuration guide](docs/configuration.md)

- **Account signup & login with Secret Key onboarding across all clients** (#129): a new zero-I/O `tock-account` crate orchestrates the full account lifecycle — generate a Secret Key, derive the SRP verifier (2SKD), register, and sign in on a fresh device with only email + password + Secret Key. Signup emits an **Emergency Kit** (printable text + PDF) and a **Setup Code** (`TOCK1:` text + scannable QR). The CLI gains `tock account signup/login/logout/status`, storing session credentials in the OS keyring (file fallback for headless) and authenticating every sync request with `Authorization: Bearer` + `X-Tock-Channel-Binding`. Apple apps gain a UniFFI account API (`account_signup_bundle`, SRP login state machine, Setup-Code parsing), Keychain-backed token + channel-binding storage, and channel-bound authed sync. The server stores the wrapped vault header so a new device can recover its keys after SRP login (`PUT`/`GET /v1/vaults/:id/header`), and `srp/start` now returns `kdf_params` so a fresh device derives its Unlock Root Key before authenticating. The password is never persisted or transmitted
- **Web app** (`apps/web`): a new React + TypeScript + Vite app drives signup, login, and authed sync entirely in the browser via a new `tock-wasm` (wasm-bindgen) binding that exposes the `tock-account` orchestration; signup shows the Emergency Kit + Setup Code (with QR), credentials default to in-memory (sessionStorage opt-in) and the Secret Key is never persisted in the browser. The WASM bundle stays well under the 2 MB gzip budget; a `web` CI job builds the package, enforces the size gate, and runs the Vitest suite
- **Undo / redo** (#150): `tock undo` reverses the last mutating command and `tock redo` re-applies it, with clear feedback (`Undid: done #42` / `Redid: done #42`, or `Nothing to undo` / `Nothing to redo`). It covers task, tag, dependency, project/area/heading, annotation, time-tracking, focus, habit, UDA, saved-report, and context mutations, and cascade effects revert together as one step — completing a task that spawns the next recurrence, auto-stops a linked focus session, and closes an open time block all undo in a single `tock undo`. The undo history is persisted across invocations, linear (starting a new action clears the redo stack), depth-bounded, and kept device-local — it is never synced
- **Browser self-service portal + admin console polish** (#131): the self-hosted web console gains the account-management pieces that previously required the CLI. A signed-in user gets a **Your account** portal to manage their own **devices** and **sessions** (list, revoke a single one, or "sign out all other sessions" — the current session is flagged), re-display their add-device **Setup Code** (with QR + print) without a server round-trip, and perform a full **password rotation** end-to-end in the browser: the new password re-derives the Unlock Root Key, re-wraps the Vault Key, and mints a fresh SRP verifier entirely in WASM, uploading only the non-secret verifier material and re-wrapped header (the server stays zero-knowledge; the Secret Key and Emergency Kit are unchanged). The **first-run wizard** now sets the registration policy and public server address (defaulting to the current origin) right after admin creation, and the **admin console** adds an editable public-address setting plus a usage/health panel (accounts by role/status, vault/device/event counts, encrypted storage size, and a live `/health` check). New self-scoped server endpoints back the portal (`PUT /v1/account/srp-verifier`, `GET/DELETE /v1/account/sessions…`, `GET/DELETE /v1/account/devices…`), a new `GET /v1/admin/stats` feeds the panel, `GET/PUT /v1/admin/settings` and `GET /v1/server/info` carry the public address, and account registration now uploads the wrapped vault header so browser-only accounts can rotate and new devices can recover their keys
- **One-command self-hosting** (#132): a polished, Immich-style "run it yourself" path. `docker compose up -d` now brings up an `.env`-driven stack — `tock-server` behind a new `tock-web` **admin console** (separate Apache-2.0 nginx container, `Dockerfile.web`) that serves the SPA and proxies the API on a single HTTP entrypoint. A **first-run wizard** creates the admin account and forces saving the Emergency Kit; the console adds user management (invite/enable/disable/delete) and a registration-policy control, backed by a new public `GET /v1/server/info` endpoint for setup gating and an optional `TOCK_ADMIN_USERNAME` env bootstrap. Optional **TLS** via a bundled Caddy profile (auto Let's-Encrypt), with nginx and Traefik samples in `deploy/proxy/`. `deploy/helm` and `deploy/systemd` gain the account/auth env vars. A new [self-hosting guide](docs/self-hosting.md) covers compose + `.env`, the first-run flow, TLS, connecting the CLI and Apple apps, user management, and backup/restore/upgrades/health
- **Things 3 import** (#152): `tock import things3 -f <file>` imports a Things 3 canonical JSON export, recreating the full hierarchy — Areas → areas, Projects → projects (area inherited), Headings → project headings, and To-Dos → tasks. Field mapping follows the Things model: `when` (today/evening/`<date>`) maps to the task start date (with the evening flag), `someday` moves the task to the Someday view with a `+someday` tag, `deadline` maps to the due date, and tags (with `/` paths preserved), notes, open/completed/canceled status, and repeat rules carry over. Checklist items degrade gracefully into the task's notes as `- [ ]`/`- [x]` lines until a native checklist domain lands. Trashed items are skipped unless you pass `--include-trash`, and the importer prints a summary of everything created, degraded, skipped, and any fields it couldn't map

## [0.4.0] - 2026-06-28

### Added

- **SRP login + account-scoped, authenticated sync** for `tock-server` (#130): an SRP-6a login handshake (`POST /v1/auth/srp/start` → `B` + salt, `POST /v1/auth/srp/finish` → `M2` + a short-lived bearer session) authenticates a client without the server ever seeing the password, Secret Key, or session key `K`. Both sides derive the bearer token and a channel-binding tag from `K` via HKDF (the token is never sent in the handshake bodies); the server stores only a SHA-256 hash of the token. All sync routes (`devices`, `events/push`, `events/pull`, onboarding) now require a valid session — unauthenticated requests are rejected with `401`. Vaults are bound to the account that first claims them, and a session may only touch its own account's vaults (`403` otherwise). The channel-binding tag is verified on the event routes as defense-in-depth. `POST /v1/auth/refresh` slides the session TTL forward. Admin endpoints now accept an SRP session token from an admin account (the interim admin api-token still works). Payloads remain ciphertext-only — the server still cannot decrypt user data
- Self-hosted **account system** for `tock-server` (admin/user management, Immich-style): the server now stores first-class accounts carrying an SRP verifier (`srp_salt`, `srp_verifier`, `srp_group`, `kdf_params`) — never a plaintext password, Secret Key, or 2SKD root, so the server stays zero-knowledge. The first registration on a fresh instance is bootstrapped as an `admin` (first-run guard against hijack); thereafter a configurable **registration policy** (`open` / `invite-only` / `disabled`, default `disabled`) governs who may register, set via the `TOCK_REGISTRATION_POLICY` env var or the admin API. New admin endpoints `POST /v1/accounts/register` and `/v1/admin/users…` + `/v1/admin/settings` let an admin invite, disable, enable, and delete users and change the policy (admins mint single-use invite tokens rather than setting passwords). A `tock-server admin` CLI (`create-admin`, `list-users`, `reset-registration`) provides offline administration. Registration is rate-limited per client IP by the existing limiter. Hosted billing (`--mode hosted`) is unchanged. SRP login handshake, session tokens, and vault binding land in #130
- Account **Secret Key** and two-secret key derivation (2SKD), per ADR-011: the vault's Unlock Root Key is now derived from **both** your password and a 128-bit, client-generated Secret Key (`URK = Argon2id(password) XOR HKDF(secret_key)`), so a stolen vault file or server verifier is uncrackable without the Secret Key. The Secret Key is generated locally on `tock init` and printed once as an Emergency Kit string (`A4-…`); it is never written to the vault file or sent to any server. Opening a vault now requires the Secret Key via `--secret-key` or the `TOCK_SECRET_KEY` env var. Device pairing (`tock onboard accept`, Apple "Join Existing Vault") prompts for the account Secret Key so the new device joins the same account. Crockford Base32 now lives in `tock-crypto::base32` as the canonical codec
- iOS, macOS, and watchOS apps now run on the real Rust core instead of mock data (#121): each app opens a real encrypted vault via `TockSwift.TockWorkspace` (UniFFI). The iOS/macOS vault lives in the App Group container (`group.com.kafkade.tock`) so the app, widgets, App Intents, and the Share Extension share one CLI-readable vault; iOS biometric unlock caches the master password in the Keychain. The watch runs as a read-replica: the new iPhone-side `PhoneSessionManager` pushes a snapshot of today's tasks/habits/timer/focus over WatchConnectivity and applies watch-originated mutation intents back to the vault. `MockCoreClient`/`MockWatchCoreClient` are retained only for SwiftUI previews and tests; a `LockedCoreClient` sentinel ensures no production path falls back to mock data while locked
- Apple apps can configure a sync server, pair a new device with QR or manual codes, and push or pull encrypted changes from Settings with an optional hosted auth token
- Multi-device sync over HTTP: `tock sync` pushes local changes and pulls remote ones against a self-hosted `tock-server`, runs the conflict-resolution engine, and prints a `pushed N, pulled M, conflicts K` summary. `--server <url>` configures and persists the server on first use; `--dry-run` reports pending local changes without contacting the server
- Sync conflict review: `tock sync conflicts` lists unresolved concurrent-edit conflicts and `tock sync resolve <id>` acknowledges one — no silent last-write-wins for productivity data (ADR-003)
- Device pairing: `tock onboard invite` (existing device) and `tock onboard accept` (new device) transfer the vault key over an end-to-end-encrypted X25519 channel with an out-of-band fingerprint check, then create and back-fill a local vault for the new device
- Device management: `tock device ls` lists registered devices with status and `tock device revoke <id>` revokes one; the revocation propagates to peers on the next sync
- `HttpTransport` (in `tock-cli`, per ADR-001): a concrete `tock_sync::Transport` implementation over the server's `push`/`pull`/`devices`/`onboarding` REST endpoints; the server only ever stores ciphertext
- Event-sourcing sync substrate (`tock-storage::sync`): synthesizes signed, AEAD-encrypted events by diffing domain state against a journal at sync time, covering tasks, projects, areas, headings, tags, time blocks, focus sessions, habits, and devices through one code path
- Localization (i18n) framework for the CLI: user-facing strings are now translatable via [Fluent](https://projectfluent.org/) (`i18n-embed`). English (`en-US`) ships fully localized in `crates/tock-cli/i18n/`, with a `--lang`/`TOCK_LANG` override and automatic OS-locale detection (falls back to English). Adds `cargo xtask i18n-check` to validate catalog id parity (wired into CI), a translator guide ([`docs/TRANSLATING.md`](docs/TRANSLATING.md)), and a `tr!` macro with compile-time message-id checking for contributors
- UniFFI Swift bindings now link against the real Rust core: `import TockSwift` exposes a working `TockWorkspace` with idiomatic async/await wrappers across all domains (tasks, projects, areas, tags, time tracking, focus sessions, habits). Bindings and the `TockFFI.xcframework` (macOS + iOS device + iOS simulator slices) are regenerated reproducibly via `cargo xtask xcframework`
- Markdown export with Tera templates: `tock export md` with three built-in templates (`--builtin task-list`, `habit-report`, `time-report`), custom template support (`--template <path>`), and optional task filtering (`--filter <expr>`)
- Taskwarrior import: `tock import taskwarrior -f <file>` parses `task export` JSON with field mapping (status, priority, dates, annotations), project creation, dependency linking, recurrence conversion, and UDA registration
- CSV import: `tock import csv -f <file>` with automatic column detection from headers and optional TOML mapping file (`--map config.toml`) for custom column assignments, date formats, and field overrides
- watchOS companion app (`apps/watchos/`): three-tab layout (Today, Habits, Timer) with today's tasks (up to 20, sorted by urgency), tap-to-complete with haptic feedback, habit tracking with tap-to-log and streak display, quick timer and Pomodoro focus sessions with progress ring. WatchConnectivity sync with paired iPhone and persistent intent queue for offline mutations. WidgetKit complications for all accessory families (circular habit ring, rectangular task list/timer, inline status line, corner habit gauge)
- TUI help overlay: press `?` to see all keyboard shortcuts in the detail pane, with arrow key (←/→) pane navigation
- CalDAV bidirectional sync engine (`tock-caldav`): iCalendar parser/serializer (RFC 5545 subset), Task↔VTODO and TimeBlock↔VEVENT mapping, pull→resolve→push sync with ETag conflict retry. CLI commands `tock caldav setup/sync/status/remove` for managing CalDAV collections

### Changed

- **Breaking (vault format v2):** the encrypted vault header now records an `account_id` and `kdf_version` and roots key derivation in the 2SKD Unlock Root Key. Pre-1.0 password-only (v1) vaults are not auto-migrated: they are detected and rejected with a clear "re-initialize required" error. Re-run `tock init` to create a fresh v2 vault and Secret Key, then re-import your data
- `tock_sync::Transport` is now an `async` trait (`async-trait`), enabling real network transports; the CLI drives it via a Tokio runtime for sync commands. `tock-sync` itself stays runtime-free and WASM-safe
- Sync server pull cursor is now a monotonic server-assigned position (row order) instead of a per-device Lamport value, so an offline device whose Lamport lags can no longer miss events on pull
- Allowed the `CDLA-Permissive-2.0` license in `deny.toml` for the Mozilla root-certificate data in `webpki-roots`, pulled in transitively by `reqwest` for the CLI's HTTP sync transport
- Accessibility audit across iOS, macOS, watchOS, and CLI TUI: added VoiceOver labels for icon-only buttons, color-coded indicators, and stateful controls; decorative images hidden from assistive technology; task/time-block rows combined into single accessibility elements; disabled buttons include explanatory hints; theme files documented with WCAG AA contrast notes

### Fixed

- Lifecycle operations (`tock add`, `modify`, `done`, and other hooked commands) are no longer silently cancelled when no matching hook script is installed; cancellation is now reserved for an installed hook that explicitly exits non-zero

### Security

- Self-hosted **and** hosted `tock-server` sync, device registration, and onboarding routes now require an authenticated session before a vault can be claimed or synchronized (#130): self-hosted instances authenticate via SRP login session tokens, hosted instances via their bearer token. Unauthenticated requests are rejected with `401`. Vaults are bound to the account that first claims them and a session may only touch its own account's vaults (`403` otherwise); the SRP channel-binding tag is verified on the event routes as defense-in-depth. Payloads remain ciphertext-only — the server still cannot decrypt user data
- Zero-knowledge account login with SRP-6a (RFC 5054, 4096-bit group, SHA-256), per ADR-010: the server authenticates you without ever receiving your password, account Secret Key, or the derived Unlock Root Key. Registration sends only a verifier folded over **both** secrets, so a stolen verifier cannot be brute-forced without the Secret Key, and login proves knowledge of both secrets with mutual client/server proofs — a wrong password **or** a wrong Secret Key is rejected. The resulting session key is bound into a short-lived sync bearer token and an event channel-binding tag

## [0.3.0] - 2026-05-30

### Added

- macOS native app (`apps/macos/`): full-window `NavigationSplitView` with three-column layout (sidebar, content, detail), `MenuBarExtra` with compact popover (timer/focus status, today tasks, quick-add, focus controls), and global hotkey (`⌃⌥Space`) floating quick-entry panel via AppKit `NSPanel`. macOS-native `Settings` scene with vault/sync/about tabs. Full command menu structure with keyboard shortcuts per architecture §8.3 (`⌘N` new task, `⌘1`–`⌘7` view switching, `Space` complete, `⌘E` evening, `⌘T` timer, `⌘⇧F` focus, `⌘⌥L` lock vault). Uses `@SceneStorage` for per-window state restoration and shared `AppSessionState` across scenes. Carbon `RegisterEventHotKey` for reliable system-wide hotkey. Uses `CoreClient` protocol with mock data for development until UniFFI bindings are connected
- CI path-based job skipping: Rust, CI/infra, and docs change detection via `dorny/paths-filter` to skip irrelevant jobs on PRs
- CI WASM bundle-size gate: enforces 2 MB compressed budget on `tock-core` WASM builds
- CI MSRV job: verifies the workspace compiles on the minimum supported Rust version (1.95)
- CI markdown lint job: runs `markdownlint-cli2` on all markdown files
- Scheduled weekly security audit workflow (`cargo audit`) with automatic issue creation on failure
- Release version/tag validation: verifies git tag matches `Cargo.toml` workspace version before publishing
- Release crates.io publishing: manual workflow with dependency-ordered dry-run, publish, and index-wait per crate
- SwiftUI iOS app (`apps/ios/`): five-tab navigation (Today, Inbox, Projects, Habits, Timer), vault unlock gate, quick-add sheet, task/habit/project detail views, focus session UI with Pomodoro cycle tracking, and settings view. Uses `CoreClient` protocol with mock data for development until UniFFI bindings are connected
- iPadOS adaptive layout: three-column `NavigationSplitView` (sidebar, content, detail) on iPad with automatic fallback to tab bar on iPhone. Sidebar shows smart views, projects, areas, habits, and timer
- iPad keyboard shortcuts: `⌘N` (new task), `⌘1`–`⌘5` (switch view), `⌘6`/`⌘7` (habits/timer), `Space` (mark done), `⌘E` (evening), `⌘T` (timer), `⌘⇧F` (focus session). Routed per-window via `FocusedValues`
- iPad drag-and-drop: drag tasks onto sidebar projects to reassign. Uses ID-only `Transferable` wrapper to avoid leaking plaintext task data via pasteboard
- Stage Manager multi-window support: each window owns independent `AppState` for sidebar selection and task detail
- Biometric vault unlock: Face ID and Touch ID support via `LAContext` and iOS Keychain. Vault key cached with `.biometryCurrentSet` access control (auto-invalidated on biometric enrollment changes). Includes reinstall detection, auto-trigger on lock screen, explicit error messaging, and enable/disable toggle in Settings
- WidgetKit widgets in seven size families: small (timer/next task), medium (today list with interactive checkboxes), large (tasks + habit strip + timer), extra-large iPadOS two-column (today + inbox), and lock screen accessories (habit ring, next task, status line). Interactive buttons use App Intents for completing tasks and logging habits. Deep-links into the app on tap. Shows lock icon when vault is locked
- App Intents for Siri and Shortcuts: 11 intents covering task capture, completion, timer control, focus sessions, habit logging, streak queries, navigation, and reports. Four AppEntity types (Task, Habit, Project, Report) with string-based search for voice resolution. Six pre-built shortcuts installable from the Shortcuts app. Deep-link URL handling for navigation intents
- Share extension for quick capture from Safari, Mail, Notes, and other apps. Extracts URLs with page title metadata, plain text, and file/image references. Editable capture form with project picker, tags, priority, and destination chooser (Inbox/Today/Evening/Someday). Pending captures stored as JSON and drained on next app launch

## [0.2.1] - 2026-05-30

### Changed

- Update CI pinned rust version

## [0.2.0] - 2026-05-30

### Added

- Event log wire format: binary serialization/deserialization for `SignedEvent` batches with encrypted batch envelope for E2EE transport
- Sync transport trait and types: `SyncCursor`, `PushAck`, `PullBatch`, `Transport` trait for pluggable sync backends
- Conflict resolution engine: vector-clock-based detection (supersedes/stale/duplicate/concurrent), per-field merge for disjoint updates, last-writer-wins for overlapping fields, configurable delete-vs-update policy, conflict log for user review
- Stateless sync engine: `process_incoming_event` with transactional head classification and merged device clock
- Device pairing flow: X25519 key exchange, SHA-256 fingerprint verification, onboarding blob with AAD-bound VK encryption, 5-minute invite expiry
- Device revocation: append-only status changes preserving verifying keys for historical signature verification
- Recovery key: Crockford Base32 encoding (52 chars), HKDF-derived key, VK wrap/unwrap via recovery path
- Password rotation: re-derives MK/MEK from new password, re-wraps VK without changing item keys
- Vault key rotation planning: generates new VK and lists entities requiring re-encryption (plan-only, no mutation)
- Self-hosted sync server (`tock-server`): Axum HTTP API with push/pull events, device registration, onboarding blob storage, and health check endpoint. Server stores only opaque encrypted blobs and never decrypts user data (AGPL-3.0)
- Dockerfile: multi-stage build producing a minimal Debian-based container image for tock-server
- Docker Compose configuration for simple self-hosting with persistent storage
- Helm chart for Kubernetes deployment with resource limits, health/readiness probes, and persistent volume claim
- systemd unit file for traditional server deployments with security hardening
- Hosted sync service skeleton: `--mode hosted` enables user accounts, subscription tiers (Free/Personal/Family/Pro), per-account rate limiting, usage tracking (encrypted byte counts only), and a `/metrics` endpoint
- User-defined attributes (UDAs): `tock uda add effort --type number` to declare custom fields on tasks. Set values with `tock mod <sid> uda.effort:5`. Filter with `uda.effort:5` in list/view commands
- Urgency scoring engine with configurable coefficients and `tock urgency <sid>` breakdown. Tasks auto-sorted by urgency in list views
- Hook scripts API: external scripts at `~/.config/tock/hooks/` for lifecycle events (`on-add`, `on-complete`). Pre-hooks can modify or cancel operations. `tock hooks ls/path`
- Custom report definitions: `tock report define/show/ls/rm` with saved filters, sorting, and column selection
- Task dependencies: `tock depend/undepend`, dependency-aware blocked/blocking filters (`+BLOCKED`, `+BLOCKING`), blocked urgency penalties, and dependency details in `tock show`
- Recurring tasks: `tock add --recur daily|weekly|monthly|yearly|every-3d|every-2w`, automatic next-instance creation on completion, and recurrence details in `tock show`
- Named contexts: `tock context define/set/clear/list/rm` for reusable filters, with active contexts automatically applied to `tock ls`, `tock view`, and `tock report show`
- Pomodoro focus timer: `tock focus start/done/skip-break/pause/resume/stop/status/stats` with configurable intervals and automatic time-block logging
- Focus session history per task: `tock focus history <sid>` and auto-stop on `tock done`
- Time block editing: `tock time edit <sid>` with `--title/--start/--end/--task/--billable` flags
- Habit tracking: CRUD, identity statements, stacking, cadences (daily/weekly/specific-days), Fibonacci leveling, streak tracking with skip/freeze grace days, backfill logging, break-bad-habit mode, and per-habit reminders
- UniFFI bindings (`tock-uniffi`): full FFI facade exposing all four domains (tasks, habits, time tracking, focus sessions) to Apple platforms via a `Workspace` object with 30+ methods, UniFFI proc-macro types, and a `uniffi-bindgen` CLI for Swift code generation
- Swift Package Manager layout (`bindings/swift/`): `TockFFI` target for generated bindings and `TockSwift` target with idiomatic async/await wrapper, targeting iOS 17+ and macOS 14+
- Cross-platform notifications on focus events (stderr-based, upgradeable to desktop)
- Interactive ratatui TUI launched with `tock tui`, with sidebar views/projects, task list, detail pane, vim-style navigation, refresh, complete, and delete actions
- README rewritten with full feature documentation and install instructions

## [0.1.0] - 2026-05-21

### Added

- Repository scaffolding: GitHub templates, CI/release workflows, copilot instructions, contribution guide, and licensing (Apache-2.0 for client code, AGPL-3.0 for sync server)
- Architecture design document (`docs/architecture.md`) and Architecture Decision Records (`docs/adr/ADR-001` through `ADR-010`)
- Cargo workspace scaffold per `docs/architecture.md` §4.1: `tock-core`, `tock-crypto`, `tock-parse`, `tock-storage`, `tock-sync`, `tock-import`, `tock-export`, `tock-cli`, `tock-server`, `tock-uniffi`, plus `xtask`. Every crate is a minimal compilable placeholder
- Workspace lint table enforcing `unsafe_code = forbid`, `missing_docs`, clippy pedantic/nursery, and `deny` on `unwrap`/`expect`/`panic`/`todo` (`tock-uniffi` opts out of `unsafe_code` for FFI generation per ADR-005)
- `rust-toolchain.toml` pinning Rust 1.88.0 (edition 2024) with `rustfmt`, `clippy`, and the `wasm32-unknown-unknown` target
- `deny.toml` cargo-deny configuration (license allow-list, advisory and bans gates, registry-only sources)
- `.cargo/config.toml` with `cargo xtask` alias
- `dist-workspace.toml` for `cargo dist` (validated in CI; release workflow migration deferred)
- `flake.nix` Nix dev shell wired to the pinned toolchain plus `cargo-deny`, `cargo-llvm-cov`, `wasm-pack`
- `docs/distribution/` documenting release channels, including a Homebrew formula template at `docs/distribution/homebrew/tock.rb`
- CI pipeline expanded with `cargo deny`, `cargo dist plan`, and code coverage (Linux-only via `cargo-llvm-cov` + Codecov; non-gating initially)
- CI pinned to Rust 1.88.0 in every job to match `rust-toolchain.toml`
- Cryptographic primitives in `tock-crypto`: AES-256-GCM authenticated encryption, Argon2id password hashing with validated `Argon2Params::TOCK_V1` matching the vault format, HKDF-SHA256 key derivation (with 32-byte convenience), X25519 Diffie-Hellman with rejection of contributory (all-zero) shared secrets, Ed25519 sign/verify with strict verification
- `SecretBytes<N>` wrapper providing zeroize-on-drop, constant-time equality, and a redacted `Debug` impl; `Zeroizing<Vec<u8>>` returned from AEAD decrypt so plaintext is wiped on drop
- All RNG-touching constructors in `tock-crypto` (`try_random`, `try_generate`) return `Result` so callers can handle OS RNG failure without panicking
- Vault format and key hierarchy: `tock vault init/open/lock/status` operations with a SQLite-backed on-disk format. Password → MK (Argon2id) → MEK (HKDF) → wraps Vault Key (AES-256-GCM, header bound as AAD so tampering invalidates the wrap). VK derives per-entity-kind domain keys and per-item keys for the event log
- Append-only event log signed with Ed25519 and per-entity AEAD-encrypted payloads. Events are written and read through a single `EventLog` API; signatures must match the device registry, and plaintext payloads never touch disk
- Embedded SQL migration framework: numbered migrations are applied in a transaction with SHA-256 checksums tracked in `schema_migrations`; checksum mismatches refuse to open the vault (developer/schema integrity check)
- Device registry: each vault registers its local device's Ed25519 verifying key under a random 16-byte device id; event verification rejects events signed by unregistered devices
- Vault open/init returns `InvalidVaultOrCredentials` for both wrong passwords and tampered headers so the cause is indistinguishable to a caller; missing-file remains distinct
- `tracing`-based structured logging with vault-data redaction: span instrumentation on vault init/open and event append; deny-list of sensitive field names; human-readable and JSON output formats selectable via `TOCK_LOG_FORMAT` environment variable
- Task management CLI: `tock add`, `tock mod`, `tock done`, `tock cancel`, `tock delete`, `tock ls`, `tock show` commands with sigil syntax for tags (`#tag`), priority (`!H/M/L`), and deadline (`due:YYYY-MM-DD`). Human-readable table and JSON output formats
- Project and area management: `tock project add/ls/archive`, `tock area add/ls` with per-project headings
- Flat tag system with `#tag` sigil syntax: `tock tag ls`, `tock tag rename`. Tags are automatically created on first use and applied via the N:N `entity_tags` join table
- Domain types for tasks, projects, areas, headings, and tags in `tock-core` with SID (short ID) allocation per entity kind
- SQLite repository layer in `tock-storage` with typed CRUD: `task_repo`, `project_repo`, `area_repo`, `heading_repo`, `tag_repo`, `sid_repo`
- Natural language date parser: `tomorrow`, `next friday`, `in 3 days`, `eow` (end of week), `eom` (end of month), ISO dates (`YYYY-MM-DD`), and weekday names. Used automatically when setting deadlines via `due:tomorrow`
- Filter language with `status:X`, `tag:X`, `priority:X`, `project:X`, virtual tags `+TODAY`, `+OVERDUE`, `+EVENING`, logical `NOT`, and implicit `AND` for multiple filter terms
- Six built-in views: `tock view inbox`, `tock view today`, `tock view upcoming`, `tock view anytime`, `tock view someday`, `tock view logbook`. List available views with `tock views`
- Output formatters: `--format table` (default), `--format compact` (one-liner per task), `--format json`. Per-command `--json` shorthand
- Shell completion generation: `tock completions bash|zsh|fish|elvish|powershell` prints completions to stdout
- JSON import/export for testing and backup: `tock export json` (to stdout or `--out file.json`) and `tock import json --file tasks.json`
- Time tracking: `tock time start/stop/resume/current` commands with automatic task creation on `start` when given a description instead of a task SID
- Time block listing: `tock time blocks today|week|month|all` with table and JSON output
- Time reports: `tock time report today|week|month` with per-title aggregation and totals
