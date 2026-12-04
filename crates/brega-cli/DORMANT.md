# Dormant

The command-line interface and TUI are not part of the v1 release (#232): an
iPhone and Mac app syncing through iCloud
([release-v1.md](../../docs/release-v1.md)).

- Not in the workspace `default-members`: plain `cargo build`/`test` skip it.
- `publish = false`; no release artifacts.
- Compiled only by CI's non-gating `Dormant crates` job, so a break here
  doesn't block PRs.

Tagged releases no longer build CLI binaries or publish the Homebrew formula
(`release.yml`).

Keep it compiling, but don't extend it unless asked. It may return after v1
([roadmap.md](../../docs/roadmap.md)) or be removed if unused.
