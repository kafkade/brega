# Third-party material

brega is licensed AGPL-3.0-only (see [`LICENSE`](LICENSE)); its name, mark and
icon are covered by the [names policy](TRADEMARKS.md). This file lists what in
this repository came from elsewhere. Each item keeps its own terms. Rust
dependencies are listed in `Cargo.lock`, and their licences are checked by
`deny.toml`; the dormant web app's npm dependencies are listed in
`apps/web/package-lock.json`.

Everything else is brega's own, under brega's licence, including the test data:
the tests build their vaults, events and tasks themselves, and the dormant
importers' samples are written inside their tests.

## Fonts

- **IBM Plex** and **Space Grotesk**, used by `brand/build.py` for the wordmark,
  lockups and `brand/preview.html`. They aren't in the app.
- **License**: SIL Open Font License 1.1, with the licence files alongside
  (`brand/fonts/OFL-IBMPlex.txt`, `brand/fonts/OFL-SpaceGrotesk.txt`).
- **Files**: `brand/fonts/`

## Code of Conduct

- **Source**: the [Contributor Covenant](https://www.contributor-covenant.org),
  version 2.1, credited at its end.
- **License**: CC BY 4.0.
- **Files**: `CODE_OF_CONDUCT.md`

## Spec Kit

- **Source**: [github/spec-kit](https://github.com/github/spec-kit) 1.5.0 and
  its Git extension 1.0.11, development tools for writing specifications.
- **Files**: the scripts, templates, workflows and skills listed in
  `.specify/integrations/speckit.manifest.json` and
  `.specify/integrations/claude.manifest.json`, the Git extension in
  `.specify/extensions/git/`, and the `speckit-git-*` skills generated from it
  in `.claude/skills/`. They aren't part of the app.
- **License**: MIT, with this notice:

```text
MIT License

Copyright GitHub, Inc.

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

## kafkade's Spec Kit preset

- **Source**: [kafkade/agentkit](https://github.com/kafkade/agentkit), by
  kafkade, installed in `.specify/presets/kafkade/` and generated from there
  into `.specify/` and `.claude/skills/`. A development tool, not part of the
  app.
- **License**: MIT, as `.specify/presets/kafkade/preset.yml` declares.
