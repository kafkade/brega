# Contributing to brega

Thank you for your interest in brega! Bug reports and feature ideas are welcome
as issues.

**Outside code isn't accepted for now.** brega is licensed AGPL-3.0-only, and
kafkade doesn't have a rule yet for taking in outside code that ships in the App
Store ([why](https://github.com/kafkade/kafkade-core/blob/main/docs/licensing.md#what-it-costs)).
This document covers how to build the project and the development workflow.

## Code of Conduct

This project follows the [Contributor Covenant Code of Conduct](CODE_OF_CONDUCT.md). Please be respectful and constructive in all interactions.

## Prerequisites

- **Rust 1.88.0** — pinned in [`rust-toolchain.toml`](rust-toolchain.toml); install via [rustup](https://rustup.rs/) and `rustup` will pick it up automatically.
- **wasm-pack** (optional) — for WASM builds: `cargo install wasm-pack`
- **cargo-deny** (optional, runs in CI) — install with `cargo install cargo-deny` or download a prebuilt binary from the [cargo-deny releases](https://github.com/EmbarkStudios/cargo-deny/releases) page.
- **Nix** (optional) — `nix develop` provides the full toolchain via `flake.nix`.

## Building from Source

```sh
# Clone the repository
git clone https://github.com/kafkade/brega.git
cd brega

# Build the active crates (workspace default-members)
cargo build

# Build everything, including dormant crates (see their DORMANT.md)
cargo build --workspace

# Build the CLI
cargo build -p brega-cli

# Build WASM (requires wasm-pack)
wasm-pack build crates/brega-core --target web --features core
```

## Running Tests

```sh
# Run tests for the active crates
cargo test

# Run tests for a specific crate
cargo test -p brega-core

# Run a single test by name
cargo test -p brega-core test_name

# Run tests for a specific module
cargo test -p brega-core tasks::
```

## Code Quality

All code must pass these checks before merging:

```sh
# Formatting (rustfmt)
cargo fmt --check
# Fix formatting issues:
cargo fmt

# Linting (clippy)
cargo clippy --all-targets -- -D warnings

# License + advisory audit (matches CI's `deny` job)
cargo deny check

# Run the test suite (active crates)
cargo test

# All checks run in CI on every pull request. Dormant crates are checked
# (clippy, tests, CLI localization catalogs) in a non-gating job:
cargo clippy --workspace --all-targets -- -D warnings
cargo xtask i18n-check
```

## Development Workflow

1. **Fork and clone** the repository.
2. **Create a feature branch** from `main`:

   ```sh
   git checkout -b feat/my-feature
   ```

3. **Make your changes** and ensure all checks pass.
4. **Open a pull request** against `main`.

Most changes start from a GitHub issue that cites requirement IDs from
[docs/release-v1.md](docs/release-v1.md). Larger or riskier changes (persisted
data or formats, encryption, backup, recovery, sync, the UniFFI surface, a new
user journey, or work spanning several PRs) go through
[Spec Kit](https://github.com/github/spec-kit) first, as a spec, plan, and tasks
in `specs/NNN-short-name/`. [AGENTS.md](AGENTS.md#spec-driven-workflow)
describes when a spec is required and how phases are approved.

### Commit Messages

We follow [Conventional Commits](https://www.conventionalcommits.org/):

- `feat:` — new feature
- `fix:` — bug fix
- `docs:` — documentation changes
- `test:` — adding or updating tests
- `refactor:` — code restructuring without behavior change
- `chore:` — maintenance tasks (CI, dependencies, etc.)

For multi-component changes, include the component:
`feat(core): add unified query language parser`

### Pull Request Checklist

- [ ] Tests pass (`cargo test`)
- [ ] Clippy passes (`cargo clippy --all-targets -- -D warnings`)
- [ ] Formatting passes (`cargo fmt --check`)
- [ ] PR description follows the template

## Architecture Guidelines

### brega-core Must Have Zero I/O

The core library (`crates/brega-core/`) must not depend on networking, file system
access, or platform-specific APIs. All I/O happens in platform-specific code
(CLI, iOS, web). This keeps the core testable and compilable to WASM.

### Four Unified Domains

Tasks, habits, time tracking, and focus sessions share IDs, events, and
cross-domain primitives. Changes to the domain model must consider all four
domains — never introduce domain-specific silos.

### Encryption

- All encryption uses audited [RustCrypto](https://github.com/RustCrypto) crates.
- No custom cryptographic primitives.
- Key material must implement `Zeroize` and `ZeroizeOnDrop`.
- `Debug` implementations must redact secret values.

### Error Handling

- Use `thiserror` for library errors in core crates.
- Use `anyhow` only in binary crates (`brega-cli`, `brega-server`).
- Crypto failures must never expose key material in error messages.

### Localization

User-facing CLI strings are localized with Fluent. Emit them with the `tr!`
macro and add the message to `crates/brega-cli/i18n/en-US/brega-cli.ftl` (the
`fl!` macro checks message ids at compile time). Keep `--format json` output and
`tracing` logs in English. See [`docs/TRANSLATING.md`](docs/TRANSLATING.md) for
the full guide and how to add a new language. Run `cargo xtask i18n-check` to
validate catalogs.

## License

All of brega is licensed [AGPL-3.0-only](LICENSE), following kafkade's
[licensing decision](https://github.com/kafkade/kafkade-core/blob/main/docs/licensing.md)
([ADR-006](docs/adr/ADR-006-licensing-dual-license.md)). Outside code isn't
accepted until there is a rule for it. The brega name, mark and icon are covered
by the [names policy](TRADEMARKS.md), not by the licence. Material from
elsewhere keeps its own terms; see [THIRD_PARTY.md](THIRD_PARTY.md).
