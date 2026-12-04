# Dormant

Account signup and login (2SKD + SRP-6a) against the sync server is not part
of the v1 release: an iPhone and Mac app syncing through iCloud
([release-v1.md](../../docs/release-v1.md), #232).

- Not in the workspace `default-members`: plain `cargo build`/`test` skip it.
- `publish = false`; no release artifacts.
- Its own tests run only in CI's non-gating `Dormant crates` job. It still
  compiles in the gating jobs because `brega-uniffi` depends on it.

Keep it compiling, but don't extend it unless asked. It may return after v1
([roadmap.md](../../docs/roadmap.md)) or be removed if unused.
