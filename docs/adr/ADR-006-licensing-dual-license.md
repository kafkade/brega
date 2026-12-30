# ADR-006: Licensing — Apache-2.0 core, AGPL-3.0 server

**Status:** Accepted; superseded by the 2026-12-30 amendment below  
**Date:** 2026-05-20

## Amendment — 2026-12-30: AGPL-3.0-only and the kafkade names policy

> - **Decision:** all of brega moves to `AGPL-3.0-only`, with the kafkade
>   [names policy](https://github.com/kafkade/kafkade-core/blob/main/TRADEMARKS.md),
>   like every kafkade app and shared package. The reasons and costs are in
>   kafkade-core's
>   [licensing](https://github.com/kafkade/kafkade-core/blob/main/docs/licensing.md).
>   An app must be relicensed before it ships a shared package, and brega
>   adopts kafkade-core's shared format
>   ([ADR-025](ADR-025-shared-kafkade-vault-format.md)). This replaces the
>   split below.
> - **Done on 2026-12-30** ([#307](https://github.com/kafkade/brega/issues/307)),
>   following kafkade-core's steps for
>   [changing an app](https://github.com/kafkade/kafkade-core/blob/main/docs/licensing.md#changing-an-app):
>   `LICENSE` and every package's `license` field say `AGPL-3.0-only`,
>   [`TRADEMARKS.md`](../../TRADEMARKS.md) holds the names policy,
>   [`THIRD_PARTY.md`](../../THIRD_PARTY.md) lists material from elsewhere, and
>   CI checks that every dependency allows AGPL-3.0 (`deny.toml`). The
>   rationale, the web console addendum and the commercial licence idea below
>   are history.
> - **Contributions and names, like fond, toku and ldgr:** outside code isn't
>   accepted until kafkade has a rule for taking it in for the App Store, so
>   the DCO sign-off is gone, with the `DCO` file.
>   [CONTRIBUTING.md](../../CONTRIBUTING.md) says so.
> - Versions already released under Apache-2.0 (up to v0.5.0) stay available
>   on those terms.

## Context

Brega's licensing must balance:

1. **Community contribution:** Permissive licensing encourages adoption and contributions.
2. **User freedom:** Users must be able to self-host, fork, and modify without restriction.
3. **SaaS exploitation defense:** Prevent a third party from taking the code, running a closed-source hosted service, and undermining the project's sustainability.
4. **Sustainability:** The project must support a 1–2 person team long-term without compromising its ethos.

Fully permissive licenses (MIT, Apache-2.0) allow SaaS exploitation. Fully copyleft licenses (GPL-3.0) discourage commercial adoption and integration. A single license across all components forces a compromise.

## Decision

**Dual licensing:**

1. **Core, CLI, bindings, and apps: Apache-2.0**
   - `brega-core`, `brega-crypto`, `brega-parse`, `brega-storage`, `brega-sync`, `brega-import`, `brega-export`, `brega-cli`, `brega-uniffi`.
   - Swift bindings, iOS/iPadOS/macOS/watchOS apps.
   - WASM bindings and web client.

2. **Sync server: AGPL-3.0**
   - `brega-server` (Axum-based HTTP sync server).

**Rationale:**
- Apache-2.0 client code allows integration into proprietary apps (e.g., a company embedding Brega's CLI in their internal tools).
- AGPL-3.0 server ensures any third party offering hosted sync as a service must publish their modifications (including deployment scripts, if they constitute a modified version).
- Self-hosting remains free forever (AGPL permits private modifications).
- This prevents a competitor from forking `brega-server`, adding proprietary extensions, and running a closed SaaS without contributing back.

**Compatibility:**
Apache-2.0 is GPL-compatible (clients can link AGPL server code if they choose). AGPL server cannot link Apache-2.0 client libraries without triggering AGPL obligations, but the sync protocol is pure HTTP/JSON, so no linking occurs.

## Consequences

**Positive:**
- Client code is maximally permissive (encourages adoption, corporate use, forks).
- AGPL server prevents SaaS exploitation (competitors must open-source their hosted sync forks).
- Self-hosting is free and unencumbered (AGPL allows private modifications).
- Clear licensing split aligns with Brega's open core + paid hosted sync business model.

**Negative:**
- Dual licensing adds complexity (contributors must understand which components fall under which license).
- AGPL may deter some corporate adopters from self-hosting (mitigated by offering hosted sync as a paid service).

**Neutral:**
- Enterprise users wanting proprietary modifications to the server can negotiate a commercial license (future revenue opportunity).
- Documentation must clearly explain the licensing split (`LICENSE-APACHE-2.0` and `LICENSE-AGPL-3.0` in repo root, per-crate `README.md` specifies which applies).

## Addendum: self-host deployment topology (#132)

The one-command self-host stack ships the **web console as a separate
`brega-web` container** (Apache-2.0) rather than embedding it in the AGPL
`brega-server` binary. The console talks to the server only over HTTP — the
arm's-length aggregation boundary — so it remains a separate work, and the
existing split above holds unchanged:

- `brega-server` (AGPL-3.0) satisfies its network-source obligation because its
  Corresponding Source is this public repository.
- The console stays Apache-2.0 and reusable outside the server context.

Embedding the SPA into the server binary would be *legally* permissible
(Apache-2.0 is one-way compatible with (A)GPLv3, making the combined work
AGPL), but it would pull the UI under network copyleft and blur the client/
server license split for no operational benefit on a self-host box. The
reverse proxy therefore routes `/v1`, `/health`, and `/metrics` to the server
and everything else to the web container. See
[`docs/self-hosting.md`](../self-hosting.md).
