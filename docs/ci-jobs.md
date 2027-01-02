# Which CI jobs run, and when

`.github/workflows/ci.yml` runs on pull requests, merges, every night, and by hand. The Apple job is
slow and GitHub is often short of Macs, so it runs only when it can tell something new.

| When | Rust and other Linux jobs | Apple job | Accessibility audits |
| --- | --- | --- | --- |
| Pull request that changes the app (`apps/brega`, `bindings`) | No | Yes, without the Rust tests | No |
| Pull request that changes the crates v1 uses, or CI itself | Yes | Yes | No |
| Pull request that changes only dormant crates | Yes | No | No |
| Merge to `main` | Yes | No | No |
| Every night, if `main` changed | Yes | Yes | Yes |
| By hand | Yes | Yes | Yes |

The Apple job tests the Rust crates on macOS, builds the bindings, and runs the app's unit tests on
the Mac and the iPhone simulator, and its five UI tests. They take about a minute each, so every
pull request that runs the job runs them all. A path that isn't on any list runs no job except the Markdown lint, so add new folders to the
filters in `ci.yml` when a build or test reads them.

## Run everything on a branch

```sh
gh workflow run ci.yml --ref <branch>
```

## Before a release

A full run must have passed on the exact commit being released. Start it by hand on that commit's
branch or tag, or find the run that already covered it:

```sh
gh run list --workflow ci.yml --commit <sha> --status success
```

It has to be a `schedule` or `workflow_dispatch` run. A `push` run leaves out the Apple job.

## When the nightly run fails

It opens an issue named *Nightly CI failed on main*, adds a comment for each night that still
fails, and closes the issue when a run passes. The nightly run always uses GitHub's runners.

A nightly run can fail on a commit that passed before. *cargo-deny* checks `Cargo.lock` against
the advisory database as it is that night, so a new advisory fails an old commit. Look for
`error[vulnerability]` and the `advisories FAILED` line in its log, then update the crate
(`cargo update -p <crate>`). Ignore the `override toolchain … is not installed` error at the top
of that log: every run prints it, and the action then installs the toolchain.

When GitHub has no Mac free, a job is cancelled after about 15 minutes. `ci-retry.yml` reruns such
jobs, up to twice, on pull requests as well; it never reruns a real failure.

## Accessibility audits

`AccessibilityUITests` runs Apple's accessibility audit (`performAccessibilityAudit`) on every main
screen. It's worth having, but its verdicts can vary from run to run with no code change, and it
takes longer than all the other UI tests together. So it never decides whether a pull request can
merge, and no pull request runs it, not even one that edits it.

[`run-audits.py`](../.github/scripts/run-audits.py) runs the audits after the other tests, runs
those that fail once more, and counts only the findings both attempts report. The others show as
warnings on the run. *Accessibility audits* then fails, which marks the run (a release commit needs
one without findings), and at night opens its own issue, *Nightly accessibility audit failed on
main*, which lists each screen and element and closes when the audits pass. *Nightly CI failed on
main* never mentions them.

When a finding is real, fix it and pin the fix with an exact check in a UI test. When a system
control causes it, allow that one report in `AccessibilityUITests`, with the reason. New audits go in
that class, and print their findings as `AUDIT FINDING: <screen>: <issue>`.

## What makes the Apple job faster

- **`BregaFFI.xcframework` is reused** when its crates, build code, Rust, and Xcode haven't changed.
- **The simulator boots while Rust builds.**
- **Only runs on `main` save the Rust build caches**, and pull requests read them. GitHub keeps
  10 GB per repository, which the copies saved by each pull request used to fill.

## Why merging doesn't use a Mac again

The branch rules require a pull request to be up to date with `main` before it merges, so a merge
leaves `main` with exactly the files that were tested. If that rule is ever dropped (*Require
branches to be up to date*, in `kafkade/github-infra`), turn it back on for pushes: `on_a_mac` in
*Decide which jobs run*, in `ci.yml`.
