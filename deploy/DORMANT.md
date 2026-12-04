# Dormant

The self-hosting files here (Helm chart, systemd unit, reverse-proxy and web
configs), plus `Dockerfile`, `Dockerfile.web`, and `docker-compose.yml` at the
repository root, deploy the dormant
[`brega-server`](../crates/brega-server/DORMANT.md) and
[web console](../apps/web/DORMANT.md). v1 syncs through iCloud and has no
server ([release-v1.md](../docs/release-v1.md), #232).

No workflow builds or publishes images from them, and CI doesn't test them.
Kept for reference; they may be stale. Don't extend them unless asked.
