# Performance and accessibility baseline (v1)

Evidence for N-07 (responsiveness) and N-08 (accessibility), issue #244.
Rerun both after changes that touch lists, the core's list queries, or UI
layout.

Runs on the owner's iPhone, and the manual walkthrough on the iPhone and the
Mac, wait for the Apple Developer Program enrollment (#249). They're tracked
in #274.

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

Measured on an Apple M4 Pro Mac (54,031 events). "Before" and "After" are
2026-12-03, around the fix below; 2026-12-31 is after iCloud sync (spec 001)
and spec 002, taken while other projects' tests were running (load average
20–70), so it can only be slower than on a quiet machine; 2027-01-01 is on a
library in kafkade-core's shared store (spec 003), on a quieter machine (load
average 5–9):

| Screen or action | Before | After | 2026-12-31 | 2027-01-01 |
| --- | ---: | ---: | ---: | ---: |
| Task list (`list_tasks` + `list_areas`) | 91.7 ms | 26.1 ms | 25.5 ms | 12.7 ms |
| Task details | 0.1 ms | 0.1 ms | 0.1 ms | 0.1 ms |
| Timer screen (today's totals, blocks, focus) | 97.6 ms | 32.5 ms | 32.9 ms | 15.6 ms |
| Totals this week | 94.9 ms | 28.4 ms | 29.0 ms | 13.7 ms |
| Weekly Review | 93.0 ms | 28.7 ms | 29.4 ms | 13.7 ms |
| Habits overview | 2.8 ms | 2.8 ms | 2.9 ms | 1.5 ms |
| Add task | 1.0 ms | 0.9 ms | 1.2 ms | 1.0 ms |
| Edit task | 0.5 ms | 0.4 ms | 0.6 ms | 0.4 ms |
| Start + stop timer | 0.8 ms | 0.9 ms | 1.0 ms | 0.8 ms |
| Check off + undo habit | 2.9 ms | 2.9 ms | 3.2 ms | 1.7 ms |

Since spec 001, it also times the sync calls an action may have to wait
for, each against the whole 100 ms budget (same runs):

| Sync call | 2026-12-31 median | Max | 2027-01-01 median | Max |
| --- | ---: | ---: | ---: | ---: |
| Outbox drain, slowest call | 44.1 ms | 44.1 ms | 33.5 ms | 33.5 ms |
| Restored copy relay, slowest call | 89.9 ms | 89.9 ms | 35.0 ms | 35.0 ms |
| Outbound after an edit (collect) | 59.2 ms | 107.7 ms | 22.1 ms | 22.5 ms |
| Apply a pulled change | 41.1 ms | 70.4 ms | 27.6 ms | 28.9 ms |

A one-off catch-up after an upgrade (46 events in 337 ms, then 274 ms) isn't
budgeted. On 2027-01-01 the restored copy is a backup restored into a new
library.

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

### On the owner's devices

`DeviceTimingTests` (app unit tests; opt-in, skipped unless enabled, so CI
never runs it) builds the same fixture through the public API and times the
data path of the main screens and actions **through the app's client**: the
core, the client, and mapping and filtering into the app's models. It
doesn't include SwiftUI rendering, launching, or opening the vault; judge
rendering during the VoiceOver walkthrough below. Each action includes the
reload its screen does afterwards, and each row checks it loaded or changed
what it names. It fails if any median (of 11) is 100 ms or more.

Differences from the core baseline: habits have no history (the app can
only log today), and all timers are logged around the time of the run, so
today's and this week's totals carry every block. Building the fixture
takes 5–7 minutes on an M4 Pro Mac. Run it in Release, as shipped (the
Rust core is always the optimized `apple-ffi` build from
`cargo xtask xcframework`). Release test builds leave out the tests that need
the debug-only in-memory iCloud zone.

Mac:

```sh
cargo xtask xcframework
cd apps/brega && xcodegen generate
TEST_RUNNER_BREGA_DEVICE_TIMING=1 xcodebuild test -project Brega.xcodeproj \
  -scheme Brega -destination 'platform=macOS' -configuration Release \
  ENABLE_TESTABILITY=YES CODE_SIGN_IDENTITY=- \
  -only-testing:BregaTests/DeviceTimingTests
```

iPhone (connected, Developer Mode on). Pass your team ID to `xcodebuild`
itself (the generated project doesn't keep it); a free Personal Team should
work, but this hasn't been tried on hardware yet. A phone that isn't
registered yet may also need `-allowProvisioningDeviceRegistration`:

```sh
cargo xtask xcframework
cd apps/brega && xcodegen generate
TEST_RUNNER_BREGA_DEVICE_TIMING=1 xcodebuild test -project Brega.xcodeproj \
  -scheme Brega -destination 'platform=iOS,name=<iPhone name>' \
  -configuration Release ENABLE_TESTABILITY=YES \
  DEVELOPMENT_TEAM='<team ID>' -allowProvisioningUpdates \
  -only-testing:BregaTests/DeviceTimingTests
```

A valid run says `Executed 1 test, with 0 failures` (not "skipped") and
prints the table; it's also attached to the test result as "Device
timings".

Measured in Release with 52,031 events. The iPhone column waits for the
Apple Developer Program enrollment (#274); fill it in from that run:

| Screen or action | Mac16,7 (M4 Pro), macOS 27.2.1, 2026-12-03 | Mac16,7, macOS 27.3.1, 2026-12-31 | Mac16,7, 2027-01-01, library (spec 003) | iPhone |
| --- | ---: | ---: | ---: | ---: |
| Today / Inbox / Upcoming / Logbook / area list | 46.5–48.5 ms | 44.1–46.4 ms | 43.5–45.8 ms | |
| Task details | 0.3 ms | 0.3 ms | 0.3 ms | |
| Task details, fresh client (vault already open) | 48.4 ms | 44.0 ms | 44.6 ms | |
| Timer screen (idle / focus on a task) | 25.6 / 25.7 ms | 23.2 / 23.4 ms | 23.3 / 22.9 ms | |
| Timer totals, this week | 15.6 ms | 14.2 ms | 15.1 ms | |
| Weekly Review | 15.7 ms | 14.4 ms | 14.9 ms | |
| Habits (no history) | 0.5 ms | 0.5 ms | 0.5 ms | |
| Add task + Today reload | 49.8 ms | 46.4 ms | 46.4 ms | |
| Edit task + details reload | 1.5 ms | 0.8 ms | 0.8 ms | |
| Complete from Today + reload | 50.7 ms | 46.9 ms | 45.0 ms | |
| Timer screen: start / stop timer + reload | 25.2 / 25.1 ms | 25.9 / 25.7 ms | 23.6 / 23.4 ms | |
| Check off / undo habit + reload (no history) | 1.1 / 1.0 ms | 1.0 / 0.9 ms | 1.0 / 0.9 ms | |

## N-08: accessibility

Requirement: VoiceOver labels on all controls, Dynamic Type, no meaning by
color alone.

### Automated audit

`AccessibilityUITests` (UI tests; CI runs them [nightly](ci-jobs.md)) adds a task, an area, and a habit,
then runs Xcode's accessibility audit on every main screen on iPhone, with
iCloud on (an empty in-memory iCloud zone): welcome, recovery code entry,
the new recovery code, the new area, task, and habit editors, Today, Inbox,
task details, Lists, Weekly Review, Habits, habit details, Timer, Focus
(idle and running), Settings (top, and its sync and backup sections), and
unlock. It runs twice:

- **Default text size:** labels and descriptions, contrast, hit areas,
  traits, and element detection.
- **Largest accessibility text size (AX5):** everything above plus Dynamic
  Type and clipped text, with the screens laid out at that size.

Both pass. Not counted as failures, with reasons recorded in the test:

- Contrast that "nearly passed" (the system's own secondary text styles).
- Contrast of disabled controls (exempt under WCAG 1.4.3).
- Contrast of, and unlocatable reports for, content under or within 44 pt
  above the translucent tab bar, or under or within 44 pt below the
  navigation bar. On iOS 26 the audit measures it against the bar's blurred
  edge: a footer rendered at 5.4:1 was flagged there and passed once scrolled
  away (checked on screenshots).
- Contrast of rows behind the keyboard in the editors, measured against the
  keyboard's blur.
- Dynamic Type of the editors' Cancel and Add toolbar buttons: system bar
  items, which iOS caps in size; a long press shows them enlarged (Large
  Content Viewer).
- System list labels with an icon reported as clipped at AX5 but fully
  visible: Lists › Logbook, an area row, Weekly Review › "Nothing planned";
  and the new area's name field, whose placeholder shows in full.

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
| Habit check-off button read only "Done today" | Named after its habit; state is its value |
| Welcome, unlock, and recovery screens cut off text at large sizes ("Tasks, focus, time, and habit…") | The screen scrolls, and text wraps |
| "I have a recovery code", "Restore from a backup", "Use recovery code", "Back" were 19 pt tall | At least 44 pt on iPhone |
| Recovery code placeholder (30 characters) didn't fit its field at large sizes | "Recovery code" at accessibility sizes |
| Sync status squeezed beside its icon at large sizes | Stacked at accessibility sizes |
| Error messages (vault, recovery code, conflict, Settings) in system red, below 4.5:1 | Accessible red, as elsewhere |
| Every task's complete button read only "Complete" (or "Reopen"), so the rotor's list of buttons couldn't tell them apart | Named after its task: "Complete Write report" |

### What VoiceOver reads

`VoiceOverUITests` (UI tests, on every pull request) checks the parts of the
walkthrough below that the element tree shows, on iPhone: each task row is
one element reading "High priority, Write report, Today, Due Today, 1h30m,
Work" (Low priority has no badge); each complete button names its task, and
reads "Reopen …" in the Logbook; task details read each field with its value;
the timer button says what it will do, and the running timer reads its title
and elapsed time; the focus countdown reads its phase, with the time left as
its value, and follows Pause and Resume. `HabitsUITests` checks that each
habit's check-off button reads its habit's name, with "Done today" or "Not
done today" as its value.

What stays manual: reading order, whether changes are announced, and
whether it all makes sense when heard.

### VoiceOver walkthrough (manual)

The audit checks that every element has a label, not that the labels read
well, in order, and announce changes. After the Apple Developer Program
enrollment (#274), on the iPhone, with VoiceOver on
(Settings › Accessibility › VoiceOver) and a few tasks, an area, and two
habits:

1. **Onboarding.** Before creating a vault, swipe through the welcome
   screen and "I have a recovery code". Create a vault; the new code reads
   as its characters, and the confirmation field says what to type. The
   audit can't reach restoring a backup (a file picker), the vault found in
   iCloud, or the vault conflict screen: walk them when you next meet them.
2. **Unlock and Today.** Swipe through Today. Each task is one element that
   reads its title and its details (priority as "High priority" or "Medium
   priority", planned day, due date, estimate) in a sensible order; Low
   priority has no badge in lists. Nothing reads as just "button" or
   "image".
3. **Complete a task.** First open the rotor's Buttons list: can you tell
   which task each complete button belongs to? Then complete a task from its
   row. It leaves Today; check it's in Lists › Logbook as done.
4. **Task details.** Title, area, estimate, and tracked time read with their
   values. Set Low priority, then None, in the editor; both are announced.
5. **Timer.** Start a timer from the task. The running timer reads its
   title and elapsed time; Stop is reachable and labelled.
6. **Focus.** Start focus. The countdown reads its phase and the time left
   when you move to it, and VoiceOver doesn't speak it every second on its
   own. After Pause or Resume, note whether the change is announced; moving
   back to the countdown must read the new state.
7. **Habits.** With two habits, each check-off button reads its habit's name
   and "Not done today". Double-tap: note whether the change is announced;
   moving away and back must read "Done today", and "Not done today" after
   undo. Streak and level read as words, not symbols.
8. **Weekly Review and Settings.** Swipe through both, including Settings'
   sync and backup sections; headings and values read in visual order.
9. **Largest text.** Settings › Accessibility › Display & Text Size ›
   Larger Text: turn on Larger Accessibility Sizes, then move the slider to
   the maximum. Repeat 2, 4, 6, and 7: nothing is cut off, every control can
   be reached by scrolling, and lists show without a visible delay.

Mac: VoiceOver (⌘F5) through Today, task details, and Habits, and the
largest text size in System Settings › Accessibility › Display.

| Date | Device | OS | Steps passed | Issues found |
| --- | --- | --- | --- | --- |
| | iPhone | | | |
| | Mac | | | |
