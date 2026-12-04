# Dormant

The self-hosted sync server (AGPL-3.0) is not part of the v1 release: an
iPhone and Mac app syncing through iCloud
([release-v1.md](../../docs/release-v1.md), #232).

- Not in the workspace `default-members`: plain `cargo build`/`test` skip it.
- `publish = false`; no release artifacts.
- Compiled only by CI's non-gating `Dormant crates` job, so a break here
  doesn't block PRs.

The Docker, Helm, and systemd files in [`deploy/`](../../deploy/DORMANT.md)
are dormant with it; v1 syncs through iCloud.

Keep it compiling, but don't extend it unless asked. It may return after v1
([roadmap.md](../../docs/roadmap.md)) or be removed if unused.
