# Dormant

The web console is not part of the v1 release: an iPhone and Mac app syncing
through iCloud ([release-v1.md](../../docs/release-v1.md), #232). It depends
on the dormant [`brega-wasm`](../../crates/brega-wasm/DORMANT.md) and
[`brega-server`](../../crates/brega-server/DORMANT.md).

- CI's `Web build` job still builds and tests it when `apps/web` or its crates
  change, but the job is non-gating, so a break here doesn't block PRs.
- No deploy artifacts: `Dockerfile.web` and [`deploy/`](../../deploy/DORMANT.md)
  are dormant too.

Keep it building, but don't extend it unless asked. It may return after v1
([roadmap.md](../../docs/roadmap.md)) or be removed if unused.
