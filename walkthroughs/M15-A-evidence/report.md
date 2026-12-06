# M15-A — Cargo feasibility and identity evidence

**Authority:** frozen M15 plan `d2e8306` (`briefs/M15-plan.md`), planning record
`briefs/M15-planning/judgment.md`, both final nonblocking notes in
`minimax-verdict.md` / `grok-verdict.md`, `ROADMAP.md` §M15, D-012–D-014 and
D-021/D-022. Owner authorized implementation; this brief authorized **A only**.

**Date and host:** 2026-12-06, macOS 27.2.1 arm64. All vendor/registry lookups below
were made on that date; wall-clock logs below are local time, not a verified UTC range.
The surveyed base was `d2e8306218849e1687be34eeeaf7f22ac7cbd9a5` on
`milestone/m15-cargo`. The coordinator added this evidence and updated the roadmap and
handoff after the stop decision. No product diff was made.

**Verdict in one line:** A produced the required survey and passing fresh-root fixture
repeats. Across the checked public/vendor channels, **none of the 14 bundled IDs is
evidenced to have a vendor-supported Cargo distribution**. That is a scoped evidence
result, not a proof of generic or global absence. No ID × operation cell is proved. On
the evidence examined, the plan's no-authentic-distribution stop applies; a later
authentic distribution would require fresh review.

---

## 1. Scope, method and what is *not* claimed

This is evidence only. No product source, bundled registry, CI, matrix, installed tool,
or personal Cargo home was changed. No third-party binary or build was
fetched or executed. Research used public vendor documentation, public repository
metadata/source text and public package-registry metadata. The fixture executes only the
existing pinned Cargo/rustc toolchain and two dependency-free crates created inside the
scratch tree. It never builds or runs a vendor tool.

Distinctions used throughout:

- **Vendor-supported Cargo distribution** — the vendor documents `cargo install` (or
  ships crates as the official channel) and the crate/repository ownership maps to the
  vendor.
- **Source-only workspace build** — the vendor publishes Rust source and documents
  `cargo build` / `cargo run`; this is a development or self-build instruction, not an
  installable distribution.
- **Prebuilt/repackaged release** — vendor installers, npm/native packages, Homebrew
  casks/formulae or standalone archive feeds. Not a Cargo record.
- **Same-name public crate** — an unrelated crates.io package whose name or executable
  happens to match. It is not evidence of vendor distribution.
- **Official git/path/local installer** — a non-registry install route (git, path, vendor
  script). It is not a public-registry Cargo distribution and does not establish a
  curated VCS identity by itself.
- **No evidence** — research cannot support a Cargo claim. Where a negative cannot be
  decided, the cell is `not proved`, not `unsupported`.

No Cargo declaration exists in `Sources/AgentLensCore/Detectors/DefaultDetectors.json` at
this SHA. A `proved` status below would require an exact vendor crate identity and local
ownership evidence; none exists. The negative catalogue result is limited to the public
and vendor channels actually checked; private, undocumented or later distributions are
not disproved. The fixture result is likewise limited to the fixture-shaped mechanics
tested, not product eligibility or a grant.

---

## 2. Per-ID status matrix

Columns `local diagnosis`, `latest`, `uninstall`, `update` are **Cargo-only**. Existing
npm/Homebrew/uv/pip/standalone routes are not changed and are not re-graded here.

| ID | Local Cargo diagnosis | Cargo latest | Cargo uninstall | Cargo update | Finding |
|---|---|---|---|---|---|
| `codex` | **not proved** | **unsupported** | **unsupported** | **unsupported** | Rust source-only workspace build; official npm/brew/standalone; upstream `codex-cli` unpublished; `codex` is an unrelated crate |
| `goose` | **not proved** | **unsupported** | **unsupported** | **unsupported** | Rust source-only workspace build; official script/brew; upstream `goose-cli` unpublished; public `goose-cli` is a different repo |
| `grok` | **not proved** | **unsupported** | **unsupported** | **unsupported** | Rust source-only workspace build; official binary feed; `xai-grok-pager-bin` unpublished; `grok` is an unrelated regex crate |
| `kiro-cli` | **not proved** | **unsupported** | **unsupported** | **unsupported** | Official standalone binary/dmg/cask; no public CLI source found; `kiro-cli` absent from crates.io |
| `opencode` | **unsupported** | **unsupported** | **unsupported** | **unsupported** | TypeScript/npm/brew/standalone; no Cargo path |
| `claude` | **unsupported** | **unsupported** | **unsupported** | **unsupported** | TypeScript/native installer/npm/brew; no Cargo path |
| `gemini` | **unsupported** | **unsupported** | **unsupported** | **unsupported** | TypeScript/npm/brew; no Cargo path |
| `cline` | **unsupported** | **unsupported** | **unsupported** | **unsupported** | TypeScript/npm; no Cargo path |
| `hermes` | **unsupported** | **unsupported** | **unsupported** | **unsupported** | Python/PyPI/install script; no Cargo path |
| `aider` | **unsupported** | **unsupported** | **unsupported** | **unsupported** | Python/PyPI/uv; no Cargo path |
| `omp` | **unsupported** | **unsupported** | **unsupported** | **unsupported** | TypeScript/Bun/npm/native; no Cargo path |
| `agy` | **unsupported** | **unsupported** | **unsupported** | **unsupported** | Native installer; no public CLI source or Cargo path |
| `dsh` | **unsupported** | **unsupported** | **unsupported** | **unsupported** | TypeScript/npm; `dsh` on crates.io is a different KPN tool |
| `qodercli` | **unsupported** | **unsupported** | **unsupported** | **unsupported** | Native installer/npm; no public source or Cargo path |

**Counts:** 14 IDs; 0 `proved` Cargo cells; 4 local-diagnosis `not proved` (the four
candidates with a Rust/source lead that cannot be ruled out); 10 local-diagnosis `unsupported`; 14/14 Cargo latest `unsupported`; 14/14
Cargo uninstall `unsupported`; 14/14 Cargo update `unsupported`. These are statuses for
the checked channels, not a universal absence claim.

Rationale for `not proved` on the four Rust/source candidates: a local tracker could exist only
from an unofficial git/path/source build. That is not a vendor-supported distribution,
and A has no exact vendor package ID, source locator, root or executable mapping to bind
to the detector. Calling it `unsupported` for a *distribution* and `not proved` for the
*diagnosis* preserves that distinction.

---

## 3. Survey of all 14 IDs

### 3.1 `codex` — Codex

- Vendor install: [Codex CLI quickstart](https://learn.chatgpt.com/docs/codex/cli)
  (canonical target of `developers.openai.com/codex/cli`); npm `@openai/codex`,
  Homebrew cask `codex`, and the standalone installer are documented. No `cargo install`.
- Current: npm `@openai/codex` **0.174.0**, published
  `2026-12-04T02:12:08.941Z`; GitHub release
  [rust-v0.174.0](https://github.com/openai/codex/releases/tag/rust-v0.174.0),
  published `2026-12-04T02:05:06Z`.
- Source: [openai/codex](https://github.com/openai/codex), Rust. Pinned source
  [codex-rs/cli/Cargo.toml at rust-v0.174.0](https://github.com/openai/codex/blob/rust-v0.174.0/codex-rs/cli/Cargo.toml)
  names package **`codex-cli`**, workspace version **0.0.0**, with bins `codex` and
  `logs_client`. The vendor
  [build-from-source instructions](https://github.com/openai/codex/blob/rust-v0.174.0/docs/install.md)
  use `cargo build` / `cargo run --bin codex`; they do not install `codex-cli` from a
  registry.
- Cargo identity: `codex-cli` is **404** on crates.io. The public `codex` 0.3.0 crate is
  `typst/codex` (owner `laurmaedje`), a Unicode-notation library with no bins. Same-name
  collision, not Codex.
- Status: local **not proved**; latest/uninstall/update **unsupported**. The vendor
  binary is a prebuilt release, not a Cargo distribution.

### 3.2 `goose` — Goose

- Vendor install: [Goose installation](https://goose-docs.ai/docs/getting-started/installation/)
  and the [Goose CLI commands](https://goose-docs.ai/docs/guides/goose-cli-commands) docs.
  The official installation page documents `brew install block-goose-cli` under CLI and
  `brew install --cask block-goose` under Desktop, alongside release/script routes; the
  README uses the release `download_cli.sh` script. These are official non-Cargo install
  routes, not a Cargo registry claim.
- Current: GitHub release [v1.62.0](https://github.com/aaif-goose/goose/releases/tag/v1.62.0),
  published `2026-12-04T18:39:36Z`.
- Source: [aaif-goose/goose](https://github.com/aaif-goose/goose), Rust. Pinned source
  [crates/goose-cli/Cargo.toml at v1.62.0](https://github.com/aaif-goose/goose/blob/v1.62.0/crates/goose-cli/Cargo.toml)
  names package **`goose-cli`**, workspace version **1.62.0**, `rust-version = 1.95.0`,
  with bins `goose`, `generate_manpages` and `mcp_conformance_driver`. Source-only build
  is documented in
  [CUSTOM_DISTROS.md](https://github.com/aaif-goose/goose/blob/v1.62.0/CUSTOM_DISTROS.md)
  (`cargo run -p goose-cli`), not as a registry install.
- Cargo identity: the public **`goose-cli` 0.2.0** crate is
  `https://github.com/Montana/goose`, owner `Montana`, description “Step-by-step install
  helper”, bin `goose`; it is a different repository and different product. The public
  **`goose` 0.19.2** crate is `tag1consulting/goose` (load testing), owner
  `jeremyandrews`, no bins. Both are collisions.
- Existing-manager note: the vendor page documents official `block-goose-cli` (CLI
  formula) and `block-goose` (Desktop cask) Homebrew routes. The bundled detector's
  manager declaration is an existing non-Cargo identity question; it is not a Cargo
  registry mismatch. A did not change it and does not re-grade it here.
- Status: local **not proved**; latest/uninstall/update **unsupported**.

### 3.3 `grok` — Grok CLI / Grok Build

- Vendor install: [Grok Build overview](https://docs.grok.com/build/overview)
  (redirect target of `docs.x.ai/build/overview`) and the official
  [unified install script](https://x.ai/cli/unified/install.sh). The feed
  [latest](https://x.ai/cli/unified/latest) read **2.0.13** on 2026-12-06. No `cargo
  install`.
- Source: [xai-org/grok-build](https://github.com/xai-org/grok-build), Rust, documented
  as periodically synced from the vendor monorepo; current HEAD
  `2bdd1d6a6369de0e8c68132ea4539e9abd9e14a8` and `SOURCE_REV`
  `559751fdcec02d413e4c57c8832ab275e4f44980`. Pinned source
  [xai-grok-pager-bin/Cargo.toml](https://github.com/xai-org/grok-build/blob/2bdd1d6a6369de0e8c68132ea4539e9abd9e14a8/crates/codegen/xai-grok-pager-bin/Cargo.toml)
  names package **`xai-grok-pager-bin` 1.0.45**, bin `xai-grok-pager`. The README says
  the artifact is shipped as `grok` and documents `cargo build -p
  xai-grok-pager-bin --release` / `cargo run -p ...`; this is a source-only workspace
  build. The official installer instead downloads an `agent-host` binary and links
  `grok`, `agent` and `gork`.
- Cargo identity: `xai-grok-pager-bin`, `xai-grok-pager` and `grok-build` are absent
  from crates.io (checked 2026-12-06); the separate `xai-grok-shell` query timed out and
  is not used as evidence. Public `grok` 2.4.1 is `mmastrac/grok` (owners `daschl`,
  `mmastrac`), a text/log grok library with no bins. Same-name collision.
- Unknown: the source tree’s package version (1.0.45) does not match the current unified
  feed (2.0.13); the source is synced, not a release tag, and the source/feed mapping is
  not established. A source build is not a vendor install.
- Status: local **not proved**; latest/uninstall/update **unsupported**.

### 3.4 `kiro-cli` — Kiro CLI

- Vendor install: [Kiro installation](https://kiro.dev/docs/getting-started/installation/)
  (CLI tab), [Kiro CLI docs](https://kiro.dev/docs/cli/) and the installer
  [cli.kiro.dev/install](https://cli.kiro.dev/install). Current stable manifest
  `https://prod.download.cli.kiro.dev/stable/latest/manifest.json` reports **3.8.2**
  (read 2026-12-06). Documented routes: standalone `kiro-cli` binary, macOS dmg/zip,
  `.deb`/rpm, and Homebrew cask `kiro-cli`; no `cargo install`.
- Source: no public Kiro CLI source repository was found. [kirodotdev/Kiro](https://github.com/kirodotdev/Kiro)
  is the TypeScript IDE/agent repository, not the CLI; the docs link no CLI source.
  Consequently the CLI implementation language/build recipe is **unknown**. There is no
  public source SHA to bind.
- Cargo identity: `kiro-cli` is **404** on crates.io. Public `kiro` 0.1.0 is
  `aelesbao/kiro` (owner `aelesbao`), a URL-routing utility, bin `kiro`; not Kiro CLI.
- Status: local **not proved** (no public implementation evidence); latest/uninstall/
  update **unsupported**. The binary/cask is a prebuilt release.

### 3.5 `opencode` — OpenCode

- Vendor install: [OpenCode docs](https://opencode.ai/docs/) shows curl, Homebrew
  `anomalyco/tap/opencode-v2`, npm `@opencode/cli`, Bun/pnpm/yarn/AUR/mise. No Cargo.
- Current: npm `@opencode/cli` **2.4.5**, published `2026-12-04T23:52:25.985Z`; GitHub
  release [v2.4.5](https://github.com/anomalyco/opencode/releases/tag/v2.4.5), published
  `2026-12-04T23:55:08Z`.
- Source: [anomalyco/opencode](https://github.com/anomalyco/opencode), TypeScript. The
  package exposes `opencode`/`opencode2`; the older `opencode-ai` npm package (1.19.6,
  published 2026-11-17) still exists but is not the current documented package.
- Cargo: no vendor Cargo instruction; `opencode` is absent from crates.io. Status:
  all Cargo columns **unsupported**.

### 3.6 `claude` — Claude Code

- Vendor install: [Claude Code setup](https://code.claude.com/docs/en/setup); native
  installer, npm `@anthropic-ai/claude-code`, Homebrew casks `claude-code` and
  `claude-code@latest`, WinGet/Linux packages. No Cargo.
- Current: npm **2.1.337**, published `2026-12-04T17:10:04.750Z`.
- Source: [anthropics/claude-code](https://github.com/anthropics/claude-code),
  TypeScript; package bin `claude`. No Cargo. Status: all Cargo columns **unsupported**.

### 3.7 `gemini` — Gemini CLI

- Vendor install: [Gemini CLI installation](https://geminicli.com/docs/get-started/installation/)
  (npm `@google/gemini-cli`, Homebrew `gemini-cli`, MacPorts, Anaconda). The page notes
  Gemini CLI was replaced by Antigravity CLI on 2026-06-18; the package remains
  installable.
- Current: npm **0.72.0**, published `2026-12-02T05:47:23.314Z`.
- Source: [google-gemini/gemini-cli](https://github.com/google-gemini/gemini-cli),
  TypeScript; bin `gemini`. No Cargo. Status: all Cargo columns **unsupported**.

### 3.8 `cline` — Cline CLI

- Vendor install: [Cline installing](https://docs.cline.bot/cli/installation); CLI route
  is `npm install -g cline` on Node.js 20+/22. No Cargo.
- Current: npm **3.0.76**, published `2026-11-26T08:58:48.635Z`.
- Source: [cline/cline](https://github.com/cline/cline), TypeScript; package
  `apps/cli`, bin `cline`. No Cargo. Status: all Cargo columns **unsupported**.

### 3.9 `hermes` — Hermes

- Vendor install: [Hermes installation](https://hermes-agent.nousresearch.com/docs/getting-started/installation);
  `install.sh` / PowerShell, desktop or CLI. No Cargo.
- Current: PyPI `hermes-agent` **0.19.0**, uploaded `2026-07-20T18:37:26.417523Z`.
- Source: [NousResearch/hermes-agent](https://github.com/NousResearch/hermes-agent),
  Python; executable `hermes`. No Cargo. Status: all Cargo columns **unsupported**.

### 3.10 `aider` — Aider

- Vendor install: [Aider installation](https://aider.chat/docs/install.html); installer
  script, `uv tool install aider-chat`, pip. No Cargo.
- Current: PyPI `aider-chat` **0.86.2**, uploaded `2026-02-12T00:42:52.678771Z`.
- Source: [Aider-AI/aider](https://github.com/Aider-AI/aider), Python; executable
  `aider`. No Cargo. Status: all Cargo columns **unsupported**.

### 3.11 `omp` — Oh My Pi

- Vendor install: [omp quickstart](https://omp.sh/docs/quickstart); `curl -fsSL
  https://omp.sh/install | sh`, npm `@oh-my-pi/pi-coding-agent`. No Cargo.
- Current: npm **19.4.6**, published `2026-12-06T13:21:17.297Z`; GitHub release
  [v19.4.6](https://github.com/can1357/oh-my-pi/releases/tag/v19.4.6), published
  `2026-12-06T13:07:33Z`.
- Source: [can1357/oh-my-pi](https://github.com/can1357/oh-my-pi), TypeScript/Bun; bin
  `omp`. Cargo identity: `oh-my-pi` is **404**; public `omp` 2.2.0 is
  `sreyas-sreelal/omprs-gdk` (owner `Sreyas-Sreelal`), an open.mp SDK with no bins.
  Same-name collision. Status: all Cargo columns **unsupported**.

### 3.12 `agy` — Antigravity CLI

- Vendor install: [Antigravity getting started](https://antigravity.google/docs/getting-started/);
  `curl -fsSL https://antigravity.google/cli/install.sh | bash`, default
  `~/.local/bin/agy`. The updater manifest
  `https://antigravity-cli-auto-updater-974169037036.us-central1.run.app/manifests/darwin_arm64.json`
  reports **1.5.25** (read 2026-12-06). No Cargo.
- Source: no public CLI source repository found in the vendor docs. The PyPI package
  `google-antigravity` 0.1.24 (uploaded 2026-11-19) is the Python SDK, not the CLI; it
  does not establish a Cargo distribution.
- Cargo: no evidence; `agy` is absent from crates.io. Status: all Cargo columns
  **unsupported**.

### 3.13 `dsh` — DeepSeek Harness

- Vendor install: [deepseek-harness README](https://github.com/deepseek-ai/deepseek-harness/blob/master/README.md)
  via `npx @deepseek-ai/dsh` or from a pnpm source checkout; no Cargo.
- Current: npm `@deepseek-ai/dsh` **0.2.2-rc.5**, published
  `2026-11-18T13:17:23.604Z`. The source `apps/cli/package.json` at `master` shows
  `0.2.3-alpha.4`; prerelease versions differ.
- Source: [deepseek-ai/deepseek-harness](https://github.com/deepseek-ai/deepseek-harness),
  TypeScript; bin `dsh`. Cargo identity: `deepseek-harness` is **404**; public `dsh`
  0.10.0 is `kpn-dsh/dsh-cli` (owner `wilbertschelvis`), bin `dsh`, a different product.
  Same-name collision. Status: all Cargo columns **unsupported**.

### 3.14 `qodercli` — Qoder

- Vendor install: [Qoder CLI installation](https://docs.qoder.com/cli/installation);
  recommended native installer (`curl -fsSL https://qoder.com/install | bash`), legacy
  npm `@qoder-ai/qodercli` on Node.js 20+. No Cargo.
- Current: npm **1.1.106**, published `2026-12-04T11:31:09.601Z`; package bins `qoder`
  and `qodercli`. No public source repository was found.
- Cargo: no evidence; `qodercli` and `qoder` are absent from crates.io. Status: all
  Cargo columns **unsupported**.

---

## 4. Cargo-lead identity and collision evidence

This is the evidence that most directly rejects a tempting catalogue mapping. All
crates.io facts below are from the public API on 2026-12-06; checksums are the published
`cksum` values.

| Upstream candidate | Upstream package / repo | Bins | Exact public crates.io result | Public owner / repo | Verdict |
|---|---|---|---|---|---|
| Codex | `codex-cli`, `openai/codex` | `codex`, `logs_client` | `codex-cli` 404; `codex` 0.3.0 (`0732ab1a…`) | `laurmaedje`, `typst/codex`, no bins | collision; source-only build |
| Goose | `goose-cli`, `aaif-goose/goose` | `goose`, `generate_manpages`, `mcp_conformance_driver` | `goose-cli` 0.2.0 (`bd340548…`); `goose` 0.19.2 (`63ea25fa…`) | `Montana`, `Montana/goose`, bin `goose`; `jeremyandrews`, `tag1consulting/goose`, no bins | collision; source-only build |
| Grok | `xai-grok-pager-bin`, `xai-org/grok-build` | `xai-grok-pager` (shipped as `grok`) | `xai-grok-pager-bin` 404; `grok` 2.4.1 (`6ddab6a9…`) | `daschl`/`mmastrac`, `mmastrac/grok`, no bins | collision; source-only build |
| Kiro | CLI source not public; IDE `kirodotdev/Kiro` | `kiro-cli` | `kiro-cli` 404; `kiro` 0.1.0 (`72bb5163…`) | `aelesbao`, `aelesbao/kiro`, bin `kiro` | collision; prebuilt only |
| DSH | TypeScript `deepseek-ai/deepseek-harness` | `dsh` (npm) | `deepseek-harness` 404; `dsh` 0.10.0 (`f17b39d8…`) | `wilbertschelvis`, `kpn-dsh/dsh-cli`, bin `dsh` | unrelated crate |
| OMP | TypeScript `can1357/oh-my-pi` | `omp` (npm) | `oh-my-pi` 404; `omp` 2.2.0 (`f8dee02b…`) | `Sreyas-Sreelal`, `omprs-gdk`, no bins | unrelated crate |

Other exact-name probes (same date): `claude` 0.4.0 (`hoodie/claude-rs`, money library),
`gemini` 0.0.5 (Pijul Gemini-protocol types), `cline` 0.1.0 (`chsitter` bash-completion
library, bin `cline_test`), `hermes` 0.1.0 (`YeluriKetan/hermes`), `antigravity` 0.0.5
(`daniel5151/antigravity`), `aider`/`opencode`/`qoder`/`qodercli`/`agy`/`kiro-cli` absent.
A matching name, executable or Rust source is not a vendor distribution.

The [independent coordinator cross-check](cross-check.md) corroborates the public registry
collisions, pins the Cargo source links used in §6, and records direct Grok install-doc
evidence. Those checks are scoped to the channels examined; they do not establish global
absence or product eligibility.

---

## 5. Fixture: what was built, contained and measured

Driver: [`cargo-feasibility.py`](./cargo-feasibility.py). Transcript:
[`transcript.txt`](./transcript.txt). The transcript contains two fresh-root driver
repeats (`r2-1`, full; `r2-2`, brief), each exit 0. These are implementer
repeats, not D-014 independent evidence; coordinator replay and independent reviewer
calls are separate and are not claimed here.

### 5.1 Required host inputs and secure pointing

The reusable driver embeds no personal toolchain, checkout, home or scratch path.
Both host inputs are required:

- `--toolchain <absolute toolchain directory>` must contain direct, regular,
  non-symlink `bin/cargo` and `bin/rustc` executables. The driver rejects a symlink
  toolchain root, symlink `bin`, symlink `cargo`/`rustc`, or missing/non-executable
  files. It does **not** inspect or invoke the common `~/.cargo/bin/cargo` rustup proxy.
  Cargo/rustc version and `-vV` commands run inside the sandbox; any pin/identity
  mismatch aborts before any fixture crate is written or installed.
- `--checkout <absolute checkout directory>` is used only for redaction, the
  read-deny profile rule and an overlap refusal. The driver does not read checkout
  contents.
- `--workdir` is optional. When supplied it must be an absolute, non-existing path
  (including no dangling symlink) whose parent already exists, under the physical
  system temp; the driver creates the fresh private parent once and never chmods,
  empties or unlinks a pre-existing path. When omitted it uses `tempfile.mkdtemp` in
  the physical system temp. The writable sandbox is `<WORKDIR>/fixture`; the escape
  canary is the checked, non-existing sibling `<WORKDIR>/.escape-canary`, outside the
  writable child and never removed.
- Redaction is initialized before the first report, argument error or check. It covers
  the toolchain, checkout, workdir, fixture root, account home and local registry URLs.
  Uncaught exceptions print only a redacted type/message, not a traceback or process
  dump. No HOME, real repo path or environment dump is printed.

Measured inputs (paths redacted). The driver enforces the version strings; the SHA-256
values are observations, not enforced pins.

- Cargo: `<TOOLCHAIN>/bin/cargo`, `cargo 1.99.1 (5f94df478 2026-08-27)`, SHA-256
  `6d576d8058f8ca643e8fce55b64ee3c614ba64c9da2e536bae843e6a2e1f3951`.
- Rustc: `<TOOLCHAIN>/bin/rustc`, `rustc 1.99.1 (58cf8f9c3 2026-10-13)`, SHA-256
  `1ba7bb8e273bd64125f4048d2ecce530e0a6470e565ab1b3aecf0b82b532f7b1`.
- `cargo -vV` reports commit `5f94df4789f005f9a352888e8355ffc645b7ed0e`; `rustc -vV`
  reports commit `58cf8f9c35b355199727627d07ae34a4e2846d67`, host
  `aarch64-apple-darwin`.
- Git `/usr/bin/git` 2.54.0. `sandbox-exec` `/usr/bin/sandbox-exec`.

### 5.2 Containment and environment

Every Cargo, rustc and fixture-registry Git operation runs through:

```text
/usr/bin/sandbox-exec -f <ROOT>/seatbelt.sb <literal argv...>
```

The generated profile (root-bound SHA-256 in the transcript) is:

```scheme
(version 1)
(allow default)
(deny network*)
(deny file-write*)
(allow file-write* (subpath "<ROOT>") (literal "/dev/null"))
(deny file-read* (subpath "<HOME>/.cargo") (subpath "<HOME>/.rustup") (subpath "<CHECKOUT>"))
(allow file-read* (subpath "<TOOLCHAIN>"))
```

The policy is deny-all network, deny all writes outside the fixture child, and deny
reads of personal Cargo/rustup state and the checkout. The observations are narrower:
an in-root write succeeds; a fixed-script write to the prechecked sibling canary is
denied; a loopback listener is reachable by the outside positive control and refused
inside. No external HTTPS request is attempted. The read-deny rules are policy, not an
observed proof, and the fixture does not print or probe personal paths.

A fixed `/bin/sh -c` script receives canary paths as positional arguments; paths are
never interpolated into script text. A full run whose workdir name literally contained
`$(touch${IFS}PWNED)` returned `RESULT PASS` with 88 checks and created no `PWNED` file;
the path stayed a literal filesystem component. Redaction also covers raw and
percent-encoded forms of host paths. Every command has an explicit private cwd and a
minimal scratch environment: `HOME`, `CARGO_HOME`, `RUSTUP_HOME`, `TMPDIR`,
`XDG_CONFIG_HOME`, `XDG_CACHE_HOME` and `CARGO_TARGET_DIR` point at private fixture
paths. `RUSTC` names the direct compiler, and `PATH` includes only that toolchain's bin
and system directories. A timeout kills the process group, and timeouts/signals are rejected rather
than counted as expected negative exits. Any failed identity or containment control
aborts before fixture installs.

### 5.3 Local registry and crates

The driver writes two dependency-free multibin versions and one unrelated crate, builds
`.crate` tarballs deterministically (zero mtime/uid/gid), writes Git-index metadata and a
`file://` download URL, and commits the indexes locally. No upstream registry is
contacted. Stable crate checksums across both runs:

| Crate | Version | Bins | `.crate` SHA-256 |
|---|---|---|---|
| `lens-cargo-fixture` | 0.1.0 | `lens-one`, `lens-two` | `cd0757efc2ab8660dc50bc6d93c3d927fea4429bc102bdd2b269294a67fd86ed` |
| `lens-cargo-fixture` | 0.1.1 | `lens-one`, `lens-two` | `9aa43b4853eb907f42262b1e3d6ec1242b1f0340c725f3b448b0a4751601cbe4` |
| `lens-cargo-other` | 0.1.0 | `lens-other` | `aa2cc3d3afb9b2deb67705cf6b58ed97d889cc2977ac98cb538ad2c31e2e1f74` |

Index commits are root-bound because the `dl` URL contains the scratch path; run 1 was
`55a6b97a13c901dbe59f782adf4bb02ad933ffae` (main) and
`d4b92b0e97cb4b6833b30f2e0f1e0c336bfaabff` (alternate). The seed installs are real local
`cargo install` runs with network denied. Main/sibling/version/root-precedence, recipe
and coexistence installs use `--offline` from the seeded private cache. The two fresh
private-home baselines (`$CARGO_HOME` and `$HOME/.cargo`), source cases and the pristine
case omit `--offline` only because their private cache is empty; they still run inside
the network-denied sandbox and use only the file registry. Every uninstall uses
`--offline`.

### 5.4 Measured results

The R2 transcript contains the baseline snapshots; the coordinator's final R3 replay
contains both additional exact-version cases and repeats the baseline checks.

- **Toolchain identity:** the required direct Cargo/rustc run only inside the sandbox,
  and both pinned version strings match before fixture build.
- **Registry-backed installs:** `cargo install --offline --root <ROOT>/roots/main
  lens-cargo-fixture@0.1.0` exits 0 and writes both tracker files. The code was served
  from the local file index, but the record says
  `registry+https://github.com/rust-lang/crates.io-index`: **recorded origin is not the
  transport**. `--registry localfile` instead records
  `registry+<LOCAL_REGISTRY>/registry/index`; the alternate index records
  `.../index-alt`.
- **Root resolution:** `--root` wins over `CARGO_INSTALL_ROOT` and `[install].root`;
  `CARGO_INSTALL_ROOT` wins over `[install].root`; config root is used when neither is
  present; with no root option the default is `$CARGO_HOME`; with `CARGO_HOME` unset the
  default is `$HOME/.cargo`. Each was checked by tracker/bin location, including
  untouched env/config roots.
- **Two versions and same-crate sibling:** 0.1.0 in `roots/main` and `roots/sibling`,
  0.1.1 in `roots/version`; all exact package IDs/sources/bin sets selected uniquely.
- **Distinct recipes:** default install and `--bins` into separate roots produce
  byte-identical `.crates2.json` and `.crates.toml` records (`v2_equal=1 v1_equal=1`).
- **Same-root coexistence, tested input set only:** with the same package name in one
  root and disjoint `--bin` selections, Cargo keeps two records:
  - 0.1.0 `--bin lens-one` then 0.1.1 `--bin lens-two`: each install exits 0; both v1/v2
    entries are present; the record bin sets are `[lens-one]` and `[lens-two]`; live bins
    `lens-one` and `lens-two` both remain. Name-only uninstall on a private copy exits
    101 `specification ... is ambiguous` and changes neither tracker body nor bin hash.
    On two separate fresh copies of the same root, actual `--offline` uninstalls for
    `name@0.1.0` and `name@0.1.1` each exit 0 and remove just their target's v1/v2 rows
    and binary. The other record bodies and binary hash are unchanged in each copy.
  - Same version 0.1.0 from two explicitly distinct file indexes (`localfile` at
    `index`, `localalt` at `index-alt`) with `--bin lens-one` then `--bin lens-two`:
    each install exits 0; both v1/v2 entries are present with distinct recorded sources
    and record bin sets; both live bins remain. On a private copy, both name-only and
    `name@0.1.0` uninstall exit 101 `specification ... is ambiguous` and change neither
    tracker body nor bin hash.
  - These are only the tested shapes. The fixture does not generalize coexistence or
    non-coexistence to all same-root installs, overlapping bins, other sources or other
    Cargo versions; such shapes are not proved here.
- **Uninstall targeting:** wrong spec `lens-cargo-fixture@0.1.1` against a root with
  0.1.0 exits **101** with Cargo's `did not match any packages` error, and both
  manifests/bin hashes are unchanged. Correct spec `lens-cargo-fixture@0.1.0` exits
  **0**, removes exactly `lens-one` and `lens-two`, and leaves the unrelated
  `lens-other` package and binary untouched. The unrelated row is compared as actual
  v1/v2 record bodies plus its live bin hash, not merely by existence:
  - main before: `.crates.toml` `6eae7719…`, `.crates2.json` `fb8395f5…`;
    bins `lens-one 5bce5e93…`, `lens-two 7a6d1f9f…`, `lens-other a287f7f3…`.
  - main after wrong: identical hashes (no mutation).
  - main after correct: `.crates.toml` `4e754bf5…`, `.crates2.json` `26514bf3…`;
    only `lens-other a287f7f3…` remains; its v1/v2 record bodies are identical to the
    before snapshot.
  - sibling before/after: `55b8ea00…` / `0adb24f2…`, both bins unchanged.
  - version root before/after main uninstall: `c1367045…` / `37c59347…`, both bins
    unchanged; its own exact `@0.1.1` uninstall exits 0 and empties the root.
- **Pristine exact uninstall:** an install into a fresh root with an empty private
  `CARGO_HOME` (file registry, network denied) is then uninstalled with a separate
  empty private `CARGO_HOME`. The exact receipt/root uninstall exits 0, removes both
  bins and both entries, and creates no registry cache in the uninstaller home. The main
  success above used the seeded private cache; this pristine case did not.
- **Name-only single case:** name-only uninstall is accepted when exactly one package of
  that name is installed. That is recorded but is not the product's stricter target.
- **Results:** both R2 worker repeats passed 88 checks. Both final coordinator repeats
  passed 103 checks, 0 failures, 0 unsupported, 0 skipped; see the
  [independent replay](coordinator-replay.txt).

---

## 6. External Cargo writer / race boundary (pinned source assessment)

The measured Cargo 1.99.1 build reports commit `5f94df4789f005f9a352888e8355ffc645b7ed0e`.
The [independent coordinator cross-check](cross-check.md) points at the same pinned
source: trackers are loaded under exclusive
file locks, v2 is synchronized with v1 rather than treated as a product-grade refusal,
and bins are removed and saved one at a time. Those locks do not connect an Agent Lens
preview to Cargo's later query.

- `InstallTracker` documents “a filesystem lock, preventing other instances of Cargo
  from modifying at the same time”
  ([common_for_install_and_uninstall.rs#L36-L37](https://github.com/rust-lang/cargo/blob/5f94df4789f005f9a352888e8355ffc645b7ed0e/src/ops/common_for_install_and_uninstall.rs#L36-L37)).
- `InstallTracker::load` takes exclusive locks on both `.crates.toml` and
  `.crates2.json`
  ([L103-L107](https://github.com/rust-lang/cargo/blob/5f94df4789f005f9a352888e8355ffc645b7ed0e/src/ops/common_for_install_and_uninstall.rs#L103-L107));
  `open_rw_exclusive_create` tries, then blocks for, an exclusive lock
  ([flock.rs#L238-L252](https://github.com/rust-lang/cargo/blob/5f94df4789f005f9a352888e8355ffc645b7ed0e/src/util/flock.rs#L238-L252)).
- `uninstall_one` loads the tracker, resolves the spec against the recorded package IDs,
  then `uninstall_pkgid` removes one binary at a time and calls
  `remove_bin_then_save` after each
  ([cargo_uninstall.rs#L73-L146](https://github.com/rust-lang/cargo/blob/5f94df4789f005f9a352888e8355ffc645b7ed0e/src/ops/cargo_uninstall.rs#L73-L146);
  [common…#L325-L337](https://github.com/rust-lang/cargo/blob/5f94df4789f005f9a352888e8355ffc645b7ed0e/src/ops/common_for_install_and_uninstall.rs#L325-L337)).

Consequences:

1. **Cargo-vs-Cargo** writers are serialized at the tracker files; the fixture did not
   attempt to disprove that.
2. **Agent Lens preview vs confirm** is not covered. Agent Lens does not hold those
   locks, and Cargo will operate on whatever tracker state exists at launch. A changed
   tracker between preview and confirm must invalidate the preview; a prior observation
   is not a lock. This is **not proved** by the fixture and remains a product gate.
3. **Multi-bin uninstall is not atomic at the filesystem level.** Cargo saves after each
   removed binary; a crash, kill or I/O error after the first bin can leave a partial
   tracker/bin state even though the process began with valid trackers. Exit zero alone
   is not sufficient evidence; the postcondition must be re-read. The fixture tests only
   successful and wrong-spec paths, not crash injection.

---

## 7. Verdict, stop rule and eligible downstream scope

**A verdict:** feasibility work is complete and reproducible, but the catalogue result is
negative **on the evidence examined**. **None of the 14 bundled IDs is evidenced in the
checked channels to have an authentic vendor-supported Cargo distribution.** That is not
a generic absence proof; a private, undocumented or later distribution could surface.
The M15 plan’s stop rule applies to these findings:

> If A finds no authentic existing distribution, stop before dispatching generic product
> work. Present three choices with costs.

**Currently eligible downstream scope:** **A only, and no product change.** M15-B through
M15-H are blocked. The fixture proves only fixture-shaped Cargo mechanics (tracker
records, root resolution, source recording, exact uninstall, tested coexistence shapes),
not product eligibility. A fixture is not a vendor distribution and cannot justify a
catalogue row, a Cargo manager, a latest probe, a grant or an Update handler. The
shipping CLI remains mutation-free (D-022); no Cargo operation is granted under D-021.

**Owner decision (2026-12-06): close M15 with the feasibility report, without shipping
Cargo support.** M16 is next. The options considered at the stop were:

1. **End M15 with this feasibility report.** Cost: no product work; zero Cargo grants;
   the evidence and fixture remain the deliverable. This is the smallest truthful
   outcome and does not claim the roadmap’s user-facing Cargo checkpoint.
2. **Separately authorize adapter/fixture-only work (B-like).** Cost: one bounded
   evidence/mechanics phase; still no production declaration, latest probe, uninstall or
   update, and no claim of a user-facing Cargo capability. Useful only if the owner wants
   reusable local-ownership scaffolding for a future named distribution. It must not
   turn a fixture into a grant by inference.
3. **Authorize research on a named new detector/distribution.** Cost: the owner must name
   a vendor that actually documents a Cargo install and owns the crate; then a fresh
   identity review plus A–H evidence would be needed. A new ID cannot be inferred from a
   binary name, a Rust source tree or a same-name crate. In this evidence set this is the
   only route that could eventually produce a positive Cargo row; an existing vendor
   distribution could surface later and would require fresh review.

No option 2 or 3 work was performed. No vendor binary was installed or executed.

---

## 8. Limitations and items requiring judgement

- **Dynamic vendor data.** Versions above are dated snapshots. Grok’s unified feed and
  Kiro’s manifest change independently of source; re-check before any later decision.
- **Grok source/feed mismatch.** The public source tree is a periodically synced tree
  (`SOURCE_REV`), not a release tag; its package version 1.0.45 does not match feed
  2.0.13. Do not infer a release identity from it.
- **Kiro CLI source is not public.** The implementation language/build recipe is unknown;
  no Rust or other source claim is made. The absence of `cargo install` in vendor docs
  supports `unsupported` for distribution in the checked channels, but a private build
  cannot be inspected.
- **Goose official non-Cargo routes.** The vendor page documents CLI Homebrew
  `block-goose-cli` and Desktop cask `block-goose`, plus release/script routes. Those are
  official non-Cargo installation routes, not a Cargo registry mismatch. The detector’s
  existing manager declaration is outside A’s Cargo scope and was not changed.
- **No `proved` ID × operation.** The only `proved` results are fixture mechanics. No
  Cargo latest, uninstall or update is accepted for any detector.
- **Catalogue negative is scoped.** “None evidenced in the checked channels” is not a
  claim that no private, undocumented or future vendor distribution exists.
- **Same-root shapes are input-specific.** A proved coexistence of two versions, or of
  two distinct sources, applies only to the tested disjoint `--bin` inputs. Overlapping
  bin sets and other Cargo versions/sources are not generalized or proved here.
- **D-014 independence is not supplied by these repeats.** Two fresh-root driver runs by
  the implementer are reproducibility checks. Coordinator replay and independent reviewer
  calls are separate evidence and are not claimed as completed by this report.
- **External writer boundary is not proved for Agent Lens.** Cargo’s own lock is real,
  but Agent Lens’s preview is not a lock; see §6. Any future Cargo action must re-prove
  under the shared gate and treat changed trackers as invalid.
- **Partial uninstall is a source-level finding, not an injected failure.** The fixture
  did not kill a process mid-uninstall; the per-bin save order is from pinned Cargo
  source.
- **Not exercised in A:** symlink/hardlink aliases, unsafe ancestors, shadowed
  duplicates, tracker corruption/duplicate-key attacks, manifest swaps between preview
  and confirm, overlapping-bin same-root installs, rustup-proxy manager binding, and
  cancellation. They remain B/G gates; A’s fixtures only cover the successful,
  wrong-spec, tested coexistence and ambiguous-spec paths.
- **Sandbox scope.** Writes and network are denied and personal Cargo/rustup plus the
  checkout are read-denied by policy. The observed probes cover the in-root write, the
  outside canary and loopback network; they do not measure every read. `(allow default)`
  remains for macOS process needs, so this is not a universal read sandbox.
- **Fixture vs vendor identity.** A local registry proves mechanics only; it is not
  public provenance and is not a loopback feed in production. The fixture’s recorded
  crates.io origin under source replacement is exactly why a logical name cannot be
  treated as transport evidence.

---

## 9. Replay commands, artifacts and Git status

Run from the checkout using Python 3.11+ and the existing pinned macOS toolchain.
Set `toolchain` to the trusted, direct toolchain directory (not the `rustup` shim).
The private scratch parent must be outside the checkout. No personal Cargo config is
needed by the fixture.

```sh
checkout=$(git rev-parse --show-toplevel) || exit
python=$(command -v python3) || exit
toolchain=/absolute/path/to/pinned/toolchain
private_parent=$(mktemp -d /tmp/agent-lens-m15-replay.XXXXXXXX) || exit
for run in 1 2; do
  env -i PATH=/usr/bin:/bin "$python" "$checkout/walkthroughs/M15-A-evidence/cargo-feasibility.py" \
    --toolchain "$toolchain" --checkout "$checkout" \
    --workdir "$private_parent/run-$run" --label "replay-$run" --brief || exit
done
```

Expected: `SUMMARY checks_passed=103 checks_failed=0 unsupported=0 skipped=0` and
`RESULT PASS` for each fresh root. Scratch roots are retained for inspection. The worker's
R2 transcript is historical; the coordinator's replay records these final checks separately
under D-014. Negative safety gates should also be replayed:
a pre-existing/symlink `--workdir` and a symlink `--toolchain` must exit 1 without
changing the sentinel; bad labels (`bad label`, `bad;label`, `bad$label`, a 65-byte
label) must exit 1 without creating a workdir.

**Artifacts:**

- [`cargo-feasibility.py`](cargo-feasibility.py) — the replayable evidence driver, not shipped code.
- [`transcript.txt`](transcript.txt) — implementer R2 keyed results, with private paths redacted.
- [`coordinator-replay.txt`](coordinator-replay.txt) — independent clean-shell replay and refusal controls.
- [`cross-check.md`](cross-check.md) — independent primary-source checks.
- [`review.md`](review.md) — independent reviewer dispositions and the coordinator decision.
- [`SHA256SUMS`](SHA256SUMS) — digests for this archive; run `shasum -a 256 -c SHA256SUMS` here.

The surveyed repository base was `d2e8306218849e1687be34eeeaf7f22ac7cbd9a5` on
`milestone/m15-cargo`. This archive and the roadmap/handoff status are the only changes.
No product, registry, CI, installed tool, toolchain, or personal Cargo state was changed.
