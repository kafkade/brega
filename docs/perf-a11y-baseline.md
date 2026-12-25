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
`cargo xtask xcframework`).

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

Measured 2026-12-03 (Release; 52,031 events). Fill in the iPhone column
from your run:

| Screen or action | Mac16,7 (M4 Pro), macOS 27.2.1 | iPhone |
| --- | ---: | ---: |
| Today / Inbox / Upcoming / Logbook / area list | 46.5–48.5 ms | |
| Task details | 0.3 ms | |
| Task details, fresh client (vault already open) | 48.4 ms | |
| Timer screen (idle / focus on a task) | 25.6 / 25.7 ms | |
| Timer totals, this week | 15.6 ms | |
| Weekly Review | 15.7 ms | |
| Habits (no history) | 0.5 ms | |
| Add task + Today reload | 49.8 ms | |
| Edit task + details reload | 1.5 ms | |
| Complete from Today + reload | 50.7 ms | |
| Timer screen: start / stop timer + reload | 25.2 / 25.1 ms | |
| Check off / undo habit + reload (no history) | 1.1 / 1.0 ms | |

## N-08: accessibility

Requirement: VoiceOver labels on all controls, Dynamic Type, no meaning by
color alone.

### Automated audit

`AccessibilityUITests` (UI tests; CI runs them [nightly](ci-jobs.md)) adds a task, an area, and a habit,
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
| Habit check-off button read only "Done today" | Named after its habit; state is its value |

### VoiceOver walkthrough (manual)

The audit checks that every element has a label, not that the labels read
well, in order, and announce changes. On the iPhone, with VoiceOver on
(Settings › Accessibility › VoiceOver) and a few tasks, an area, and two
habits:

1. **Unlock and Today.** Swipe through Today. Each task is one element that
   reads its title and its details (priority as "High priority" or "Medium
   priority", planned day, due date, estimate) in a sensible order; Low
   priority has no badge in lists. Nothing reads as just "button" or
   "image".
2. **Complete a task.** First open the rotor's Buttons list: can you tell
   which task each complete button belongs to? Then complete a task from its
   row. It leaves Today; check it's in Lists › Logbook as done.
3. **Task details.** Title, area, estimate, and tracked time read with their
   values. Set Low priority, then None, in the editor; both are announced.
4. **Timer.** Start a timer from the task. The running timer reads its
   title and elapsed time; Stop is reachable and labelled.
5. **Focus.** Start focus. The countdown reads its phase and the time left
   when you move to it, and VoiceOver doesn't speak it every second on its
   own. After Pause or Resume, note whether the change is announced; moving
   back to the countdown must read the new state.
6. **Habits.** With two habits, each check-off button reads its habit's name
   and "Not done today". Double-tap: note whether the change is announced;
   moving away and back must read "Done today", and "Not done today" after
   undo. Streak and level read as words, not symbols.
7. **Weekly Review and Settings.** Swipe through both; headings and values
   read in visual order.
8. **Largest text.** Settings › Accessibility › Display & Text Size ›
   Larger Text: turn on Larger Accessibility Sizes, then move the slider to
   the maximum. Repeat 1, 3, 5, and 6: nothing is cut off, every control can
   be reached by scrolling, and lists show without a visible delay.

Mac: VoiceOver (⌘F5) through Today, task details, and Habits, and the
largest text size in System Settings › Accessibility › Display.

| Date | Device | OS | Steps passed | Issues found |
| --- | --- | --- | --- | --- |
| | iPhone | | | |
| | Mac | | | |
