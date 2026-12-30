# Roadmap after v1

Scope for the first release lives in [release-v1.md](release-v1.md), which wins
over this file on anything in v1. Items here are either **agreed** (decided, order
may still change) or **possible** (not committed). No dates are implied. The
order of work is the roadmap issue #311.

## Agreed

| Item | Notes |
| --- | --- |
| v1.1 — Calendar busy time | EventKit, busy/free only, per [ADR-020](adr/ADR-020-external-calendar-busy-time.md). Shows free hours vs estimated demand in the Weekly Review (#246). |
| Capacity `plan` | Propose blocks from free time and demand (#300); writing to calendars needs its own ADR and must never target read-only/work calendars. |
| Area-deficit urgency input | Optional and explainable in the urgency breakdown. |
| Projects and tags | Schema already exists; additive. |
| Recurrence | Schema already exists; occurrence identity must converge across devices first (#296). |
| Widgets and App Intents | Dormant Swift source is reference only: it stores titles outside the vault. Decide what may leave the vault first (#293); a focus/timer Live Activity is the first step (#298). |
| Public App Store release | Requires an external security review first (#203) and a monetization decision for the iCloud app (#292). |

## Possible (uncommitted)

- CLI revival on the shared core (dormant code retained).
- Self-hosted server sync (dormant `brega-server`), as another transport for
  kafkade-core's shared sync format, never a format of its own.
- ICS/CalDAV busy-time sources.
- watchOS app, iPad-specific layouts, web client, paid hosted sync. A
  phone-relayed Watch companion for focus, timers, and habits is #301; a
  standalone Watch vault needs its own ADR.
- Capture and planning ideas from a review of Due, Finalist, Structured,
  Sorted³, and Unforgetful (2026-12):
  - Earlier-planned tasks in their own Today section (#294).
  - Quick add that suggests planned day and estimate (#295).
  - Task reminders with complete and snooze actions (#297); repeating
    ("nagging") alerts and adaptive snooze only after that ships.
  - Mac menu-bar status for the running timer or focus (#299).
  - Copy-only import from an Apple Reminders list into the Inbox.
  - Numeric habits (targets and limits); HealthKit-fed entries need a privacy
    ADR, since Apple bars storing health data in iCloud.
  - Apple Focus filter that shows one area.
  - Energy or load signal per day, shown alongside capacity, never enforced.
  - Location-triggered reminders.
  - Brain-dump capture, starting with paste one-task-per-line; any AI must be
    on-device only (needs an ADR).

## Delivery order for v1 (current plan)

1. Rename tock → brega across code, identifiers, and GitHub references (#226; done).
2. Sync forward-compat fix (R-13).
3. Estimate, area budget, reschedule log, Weekly Review core (R-10…R-12).
4. Encrypted storage through kafkade-core's shared store and keys: always on, with a random
   device-only key ([ADR-025](adr/ADR-025-shared-kafkade-vault-format.md); N-02, N-03). Waits for
   kafkade-core's Phase 1.
5. Containment of dormant code and CI gates (N-06).
6. Single multiplatform app shell, onboarding, and unlock (R-01, N-05).
7. Tasks, areas, focus, timers, habits screens (R-02…R-06), Weekly Review screen.
8. brega's own merge rules on kafkade-core's shared sync over CloudKit, the shared recovery code
   and device QR code, and the shared backup file (R-07…R-09; ADR-025). Waits for kafkade-core's
   Phases 2 and 3.
9. Performance, accessibility, and the release gate (N-07, N-08).
