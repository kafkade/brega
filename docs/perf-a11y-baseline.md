# Performance and accessibility baseline (v1)

Evidence for N-07 (responsiveness) and N-08 (accessibility), issue #244.
Rerun both after changes that touch lists, the core's list queries, or UI
layout.

## N-07: responsiveness

Requirement: lists render and actions complete in under 100 ms on a vault
with 5,000 tasks and 50,000 events, on the owner's devices.

A list load is a core call plus the app's work on the result (turning
records into models, then choosing and sorting the list's tasks). Each half
has a budget of 50 ms and its own check.

### Core

`crates/brega-uniffi/tests/perf_baseline.rs` builds the fixture through the
same API the app uses: 5,000 tasks (40% done, spread over four months, with
areas, estimates, priorities, and due dates), 20 areas, 2,000 timers, 10
habits with 200 days each, and edits until the sync log holds 50,000+
events. It then times each call a screen or action makes (median of 21) and
fails over 50 ms.

```sh
cargo test --release -p brega-uniffi --test perf_baseline -- --ignored --nocapture
```

Measured 2026-12-03 on an Apple M4 Pro Mac (54,031 events):

| Screen or action | Before | After |
| --- | ---: | ---: |
| Task list (`list_tasks` + `list_areas`) | 91.7 ms | 26.1 ms |
| Task details | 0.1 ms | 0.1 ms |
| Timer screen (today's totals, blocks, focus) | 97.6 ms | 32.5 ms |
| Totals this week | 94.9 ms | 28.4 ms |
| Weekly Review | 93.0 ms | 28.7 ms |
| Habits overview | 2.8 ms | 2.8 ms |
| Add task | 1.0 ms | 0.9 ms |
| Edit task | 0.5 ms | 0.4 ms |
| Start + stop timer | 0.8 ms | 0.9 ms |
| Check off + undo habit | 2.9 ms | 2.9 ms |

Fix: loading all tasks ran three queries per task (dependencies, tags,
checklist). It now runs one query each for all tasks.

### App

`PerformanceTests` (app unit tests, in CI) maps 5,000 core task records to
app models and builds each list. It fails over 200 ms, not 50 ms: as a
debug build on a shared CI runner it takes about 80 ms, so it guards against
regressions like the one below rather than checking the budget, which is
measured here. Debug build, Apple M4 Pro Mac:

| Step | Before | After |
| --- | ---: | ---: |
| Map 5,000 tasks + build a list | ~550 ms | ~26 ms |

Fix: timestamps were parsed with `ISO8601DateFormatter` (~45 µs each, three
per task) and planned/due days validated through `Calendar`. Both are now
parsed directly from the string's bytes (tests check they agree with
Foundation), with the formatter as a fallback for unusual forms.

### On the owner's iPhone (manual)

Not yet measured. Run `PerformanceTests` on the iPhone from Xcode (a free
Personal Team signs it), and use the app with a copy of the fixture vault.
Release builds are faster than the debug figures above.

## N-08: accessibility

Requirement: VoiceOver labels on all controls, Dynamic Type, no meaning by
color alone.

### Automated audit

`AccessibilityUITests` (UI tests, in CI) adds a task, an area, and a habit,
then runs Xcode's accessibility audit on every main screen on iPhone:
recovery code, Today, Inbox, task details, Lists, Weekly Review, Habits,
habit details, Timer, Focus (idle and running), and Settings. It runs twice:

- **Default text size:** labels and descriptions, contrast, hit areas,
  traits, and element detection.
- **Largest accessibility text size (AX5):** everything above plus Dynamic
  Type and clipped text, with the screens laid out at that size.

Both pass. Not counted as failures, with reasons recorded in the test:

- Contrast that "nearly passed" (the system's own secondary text styles).
- Contrast of disabled controls (exempt under WCAG 1.4.3).
- Contrast of, and unlocatable reports for, content under or within 44 pt
  above the translucent tab bar. On iOS 26 the audit measures it against the
  bar's blurred edge: a footer rendered at 5.4:1 was flagged there and passed
  once scrolled away (checked on screenshots).
- Three system list labels with an icon reported as clipped at AX5 but fully
  visible: Lists › Logbook, an area row, Weekly Review › "Nothing planned".

### Fixed

| Issue | Fix |
| --- | --- |
| Priority shown only by a dot's color | One, two, or three exclamation marks (Low, Medium, High) |
| Red error/destructive text and orange warnings below 4.5:1 | Accessible light/dark red and orange for text (≥ 5:1) |
| Blue button text (system blue) just under 4.5:1 | App tint is a slightly darker blue in light mode |
| Yellow "Lv." text in habit rows | Secondary text |
| Focus Pause/Stop low-contrast text | Neutral and accessible-red tints |
| Habit row stats squeezed unreadable at large sizes | Stacked at accessibility sizes |
| Weekly Review labels breaking mid-word at large sizes | Label and value stack when they don't fit |
| Focus countdown at a fixed font size | Scales with text size; ring grows with it |
| Focus screens cut off text at large sizes | Scroll, and text wraps |
| Timer title field cut off at large sizes | Grows to more lines |

### Remaining manual checks

- **Mac:** the audit runs on iPhone only. Check VoiceOver and larger text on
  the Mac app by hand.
- **VoiceOver walkthrough:** the audit checks every element has a label; it
  doesn't judge whether the labels read well in order. Walk Today → task
  details → focus → habits with VoiceOver on the iPhone.
