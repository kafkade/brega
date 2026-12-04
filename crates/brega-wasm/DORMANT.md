# Dormant

The wasm-bindgen account bindings for the web console is not part of the v1
release: an iPhone and Mac app syncing through iCloud
([release-v1.md](../../docs/release-v1.md), #232).

- Not in the workspace `default-members`: plain `cargo build`/`test` skip it.
- `publish = false`; no release artifacts.
- Compiled only by CI's non-gating `Dormant crates` job, so a break here
  doesn't block PRs.

The web console in [`apps/web`](../../apps/web/DORMANT.md) is dormant with it.

Keep it compiling, but don't extend it unless asked. It may return after v1
([roadmap.md](../../docs/roadmap.md)) or be removed if unused.
