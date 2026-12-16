# DECISIONS.md — Agent Lens

Settled decisions, with rationale.

**Every agent must read this file before proposing changes.** It exists so that settled questions are not re-litigated in every session.

---

## How to use this file

- Every entry below is **settled**. Do not re-open one without a stated reason and the builder's explicit approval.
- To change a settled decision, **add a new entry** that supersedes it. Never edit or delete the original — the history is the point.
- To add an entry, append at the bottom with the next free ID.
- **Source** points to the section of `AGENT_LENS_SCOPE.md` that justifies the decision. If you disagree with a decision, read the source before arguing.
- Status values: `settled` · `superseded by D-0xx` · `open`

---

## D-001 — Stack: native Swift 6 + SwiftUI, macOS-first

**Status:** settled
**Source:** `AGENT_LENS_SCOPE.md` §12

Agent Lens is built in Swift 6, with SwiftUI as the primary UI framework, AppKit where lower-level macOS integration is required, Foundation, and `Process` for command execution. Build system is Swift Package Manager.

**Explicitly rejected:** Electron, Tauri, React, any WebView-based UI, Rust/GPUI.

**Rationale:** the product's core job is macOS system introspection — PATH resolution, executable inspection, Finder integration, process spawning. These are AppKit/Foundation primitives. Shipping a browser runtime inside a utility whose entire purpose is *reducing* tooling sprawl would be self-contradictory.

**Consequence:** macOS-only. Windows and Linux are out of scope (§15).

---

## D-002 — The discovery engine is a separate module with no UI imports

**Status:** settled
**Source:** `AGENT_LENS_SCOPE.md` §13, §27.1, §28.4.7

The `AgentLensCore` target contains models, scanner, detectors, package-manager adapters, and operations. It must **never** import SwiftUI or AppKit.

The SwiftUI app is a separate target that consumes `AgentLensCore`.

**Rationale:** keeps the engine unit-testable and makes the command-line interface (M0–M6) possible. A non-coder cannot easily refactor a monolith later, so the boundary must be enforced from the first milestone.

**Enforcement:** a CI check that `AgentLensCore` does not import SwiftUI or AppKit. Once CI exists, this becomes a hard gate.

---

## D-003 — Zero backend, no accounts, no telemetry

**Status:** settled
**Source:** `AGENT_LENS_SCOPE.md` §16.5, §16.6

The inventory is local. There is no server, database, cloud component, user account, or telemetry in the core product.

**Rationale:** correct for a local developer tool, and anything else would be a trust liability for a utility that inspects the user's machine.

---

## D-004 — Delegate to package managers; never become one

**Status:** settled
**Source:** `AGENT_LENS_SCOPE.md` §5, §16.2

Agent Lens detects the installation mechanism and delegates the operation to the existing package manager (`npm`, `brew`, `uv`, `cargo`). It does not implement package management itself.

**Rationale:** removes roughly 70% of the scope. Reimplementing package-manager semantics is a trap.

---

## D-005 — Login-shell environment resolution is mandatory

**Status:** settled
**Source:** `AGENT_LENS_SCOPE.md` §20

`ProcessInfo.processInfo.environment["PATH"]` must **never** be the source of truth for tool discovery or command execution.

The app resolves the login-shell environment once per session — determining the shell via `getpwuid(getuid())->pw_shell` (never `$SHELL`) and capturing the environment with sentinel markers and a timeout — and passes that environment to every `Process`.

**Rationale:** a GUI `.app` does not inherit the login shell's PATH. Without this, every later milestone reports tools as "not installed" while they work perfectly in Terminal. The failure is silent and looks like a detector bug.

---

## D-006 — Installation state is tri-state

**Status:** settled
**Source:** `AGENT_LENS_SCOPE.md` §20.4

Installation is modelled as `installedAndOnPath` / `installedNotOnPath` / `notInstalled` — never as a boolean.

**Rationale:** `installedNotOnPath` is the condition that confuses users most. Surfacing it is a core diagnostic feature, not an error state.

---

## D-007 — Version status is tri-state; the latest version is never fabricated

**Status:** settled
**Source:** `AGENT_LENS_SCOPE.md` §21

`VersionStatus` is `upToDate` / `updateAvailable` / `unknown`. `unknown` is a first-class, neutral state and is rendered as a dash, never as an error and never as "up to date".

The installed version is always obtained locally. The latest version is an optional, asynchronous, network-dependent probe.

**Rationale:** standalone installs have no registry — "latest" is genuinely unknowable for them. An unreliable status indicator is worse than no indicator.

---

## D-008 — Uninstall is package-manager-only; standalone is informational

**Status:** settled
**Source:** `AGENT_LENS_SCOPE.md` §6, §22

V1 uninstalls only through package managers. For standalone or `curl | sh` installations, the app displays the install root and a link to official uninstall instructions, and **deletes nothing**.

Configuration files and caches are never touched in V1.

**Rationale:** deleting one executable while leaving `node_modules`, caches, and configuration behind produces *more* clutter than it removes, and leaves a stale PATH entry pointing at nothing.

---

## D-009 — Distribution: Developer ID + notarization + Homebrew cask

**Status:** settled
**Source:** `AGENT_LENS_SCOPE.md` §23

The app is signed with Developer ID, notarized, and distributed as a `.dmg` and a Homebrew cask.

**App Sandbox is not enabled**, and the app is therefore **not eligible for the Mac App Store**. This is a deliberate consequence of D-004 and D-005 — spawning `npm` and `brew` is incompatible with the sandbox.

**Rationale:** recorded explicitly so that contributors and agents do not attempt to sandbox the app, which would break its core function.

---

## D-010 — Detectors are data-driven with a versioned schema and fixture tests

**Status:** settled
**Source:** `AGENT_LENS_SCOPE.md` §11, §17, §27.2

Adding support for a new tool must not require modifying the core scanner. Detectors are declarative definitions in a versioned format, each with a fixture test. CI validates every detector against the schema.

**Rationale:** this is what makes the project approachable for outside contributors, and it prevents the detector registry from rotting.

**Open:** the concrete format (YAML vs JSON) is not yet decided — see O-003.

---

## D-011 — Repository layout: Swift package first, app target at M7

**Status:** settled
**Source:** `AGENT_LENS_SCOPE.md` §13, §28.3

For milestones M0–M6 the repository is a **Swift Package** with:

- `AgentLensCore` — library target (the engine)
- `agent-lens` — executable target (the CLI)
- `AgentLensCoreTests` — test target

The SwiftUI application target is added at **M7**, once the engine works.

**Rationale:** §13 sketches an Xcode-project-shaped layout including `App/` and `Features/`. That is the *destination*, not the starting point. A pure Swift package needs no Xcode project file, builds with `swift build`, and is far easier for an agent to work with and for a non-coder to verify.

---

## D-012 — Tests are the definition of done

**Status:** settled
**Source:** `AGENT_LENS_SCOPE.md` §28.2

A milestone is not complete without a test that fails before the change and passes after it. "It works" is not evidence.

**Rationale:** with AI-generated code, generation is nearly free and verification is the bottleneck. Tests are the only mechanism by which a non-coder can distinguish working code from plausible-looking code.

---

## D-013 — One branch per milestone; reviewers are read-only

**Status:** settled
**Source:** `AGENT_LENS_SCOPE.md` §29.5

- One git branch per **milestone** — not per agent, not per thread.
- The implementer's branch is the source of truth.
- Reviewers inspect and report; they never push. A proposed fix returns to the implementer as a new task.
- The orchestrator performs the merge, after acceptance passes.
- No two agents edit the same file within the same milestone.

**Rationale:** T3 Code gives every agent thread its own branch. Three branches touching the same files produce merge conflicts, and resolving a merge conflict is precisely the task a non-coder cannot do.

---

## D-014 — The orchestrator runs acceptance; no agent grades its own work

**Status:** settled
**Source:** `AGENT_LENS_SCOPE.md` §29.4

The implementer produces the change **and** the raw transcript of running the acceptance command. The **orchestrator re-runs the acceptance command independently**, in a clean shell, and must personally observe it pass.

An implementer reporting success is not sufficient. Ever.

**Rationale:** an agent that both writes and grades its own work will pass itself — reliably and in good faith. This single rule is worth more than the entire reviewer council.

---

## D-015 — Positioning: diagnose first, manage second

**Status:** settled
**Source:** `AGENT_LENS_SCOPE.md` §25

The product's primary value is diagnostic: telling the user *which* AI CLI is actually running when multiple copies exist. Management actions (update, uninstall) are secondary and delegated.

Diagnostics is a first-class UI destination, not a footnote.

**Rationale:** updates are a commodity already handled by `brew upgrade` and `npm update -g`. The PATH/duplicate diagnostic has no existing solution and is the memorable, shareable feature.

---

## D-016 — MVP ships as a command-line tool

**Status:** settled
**Source:** `AGENT_LENS_SCOPE.md` §28.3

The shipping target is **M5 or M6**. A CLI that reliably reports what is installed, where it came from, and which copy PATH resolves to is a legitimate, complete open-source project.

The GUI (M7) is an enhancement, not the product, and is the part most likely to be abandoned.

**Rationale:** protects against the most probable failure mode — a project that spends its effort on a UI and never has a working engine.

---

## D-017 — Detector schema format: JSON (settles O-003)

**Status:** settled (2026-10-13, at M4)
**Source:** `AGENT_LENS_SCOPE.md` §11, §17; supersedes the open question in D-010

Detectors are defined in **JSON**, versioned by a `schemaVersion` field in the file.

**Rationale:** JSON parses with Foundation's built-in `JSONDecoder` — the zero-dependency rule (M-series briefs: Package.swift) is preserved without authoring and maintaining a hand-rolled YAML parser. YAML's hand-editing ergonomics were weighed against JSON's mechanical validation; the detector file is small (dozens of lines per tool), so JSON verbosity costs little. Hand-written parsers are themselves a bug class; JSONDecoder is battle-tested.

**Consequence:** contributors add tools by editing `Detectors/DefaultDetectors.json` only (D-010); schema validation is test-enforced and becomes a CI gate once CI exists.

---

## D-018 — First detector set: Codex, OpenCode, Grok CLI (settles O-004)

**Status:** settled (2026-10-13, at M4)
**Source:** `AGENT_LENS_SCOPE.md` §11; resolves O-004 for the first registry

The first data-driven detector registry covers:

| Tool | Executable | Install mechanism (verified on this machine, 2026-10-13) |
|---|---|---|
| Codex | `codex` | npm — `~/.local/lib/node_modules/@openai/codex`, version 0.162.1 |
| OpenCode | `opencode` | standalone — real binary at `~/.opencode/bin/opencode`, version v2.0.28 |
| Grok CLI | `grok` | standalone — symlink to `~/.grok/downloads/grok-1.0.52-macos-aarch64`, version 1.0.52 |

All three were on the login-shell PATH per the M2 resolver at draft time. The registry format (D-010, D-017) makes adding further tools a data change, not a code change.

---

## Open questions

| ID | Question | Decide by |
|---|---|---|
| O-001 | Should a co-maintainer with Swift experience be sought? | Before M7 / OSS release (M5–M6 completed solo) |
| O-002 | When to purchase the Apple Developer Program ($99/year) | Only when preparing to ship (§23) |
| ~~O-003~~ | Detector schema format — ~~YAML or JSON~~ → **settled: JSON (D-017)** | M4 |
| ~~O-004~~ | Which tools in the first set → **settled (D-018)** | M4 |

---

## Milestone log

Record each milestone result here. Include the T3 Code build string so a regression can be attributed to a tool update rather than to the code (§29.7).

| Milestone | Date | Result | T3 Code build | Notes |
|---|---|---|---|---|
| M0 — Toolchain | 2026-10-13 | **passed** — `swift build` / `swift run agent-lens` / `swift test` all exit 0 (raw transcripts in `walkthroughs/M0-toolchain.md`) | n/a — no orchestrator build string in use; Swift 6.4, swift-driver 1.168.6 | Repo live at github.com/Hazem-Samak/agent-lens. Scaffold per D-011; walkthrough folder is a user-directed addition to the M0 allow-list. |
| M1 — Walking skeleton | 2026-10-13 | **passed** — `agent-lens scan` prints hardcoded Codex/npm report (exit 0); unknown command exits 1; `swift test` 3/3 green (transcripts in `walkthroughs/M1-walking-skeleton.md`) | n/a — Swift 6.4, swift-driver 1.168.6 | Real argument dispatch via `CommandLine.arguments`; renderer in AgentLensCore is a pure function ready to receive real detection output in M2+ |
| M2 — Environment resolution | 2026-10-13 | **passed** — `path_joined` diff vs `echo "$PATH"`: MATCH, exit 0; shell from getpwuid matches `$SHELL`; `degraded: false`; `swift test` 10/10 (transcripts in `walkthroughs/M2-environment-resolution.md`) | n/a — Swift 6.4, swift-driver 1.168.6 | Highest-risk milestone; accepted on byte-exact diff, not visual inspection. No ProcessInfo-PATH reads anywhere (M2 req. 7). Swift 6 strict-concurrency cache fix applied rather than suppressed. |
| M3 — One real detector | 2026-10-13 | **passed** — `agent-lens scan` detects Codex for real: `✓ Codex 0.162.1 npm`; version diff vs `codex --version`: VERSION MATCH; source proven against realpath; `swift test` 18/18 (transcripts in `walkthroughs/M3-real-detector.md`) | n/a — Swift 6.4, swift-driver 1.168.6 | Fixture tool: Codex at ~/.local/bin, npm-managed (real 0.162.1, stale vs M1's 0.154.0 fixture). Brief drafted in-repo per plan (M3+ briefs written after M2). Two test-caught bugs fixed: version-token regex for prerelease suffixes; stale M1 usage assertion. |
| M4 — Detector schema + registry | 2026-10-13 | **passed** — `agent-lens scan` reports all three D-018 tools from the registry; per-tool version diffs MATCH (codex 0.162.1 / opencode 2.0.28 / grok 1.0.52); 9 schema-violation cases rejected named; 4th tool via data-only edit proven live then reverted; `swift test` 22/22 (transcripts in `walkthroughs/M4-detector-registry.md`) | n/a — Swift 6.4, swift-driver 1.168.6 | O-003/O-004 settled as D-017 (JSON) / D-018 (Codex, OpenCode, Grok) before implementation. D-010 fulfilled: adding a tool requires zero source changes. Known grep-trap in the first acceptance loop fixed and recorded; the brief's check was corrected accordingly. |
| Pre-M5 stabilization | 2026-10-13 (EEST) | **passed** — 34-test stabilization baseline accepted | n/a — Hermes orchestration; Swift 6.4 | `walkthroughs/pre-m5-stabilization.md` |
| M5 — Duplicate / PATH diagnostics | 2026-10-13 (EEST) | **passed** — final review-found canonical-target fix and 2 regression tests accepted; fresh full suite 46/46 (2.016s) plus no-override rerun 46/46 (2.026s), both exit 0; three CLI winners/versions verified, aliases 0/1/1, 0 shadowed each; login+interactive PATH MATCH; dispatch unchanged | n/a — Hermes orchestration; Swift 6.4 | Acceptance: `walkthroughs/pre-m5-stabilization.md`; `walkthroughs/M5-duplicate-path-diagnostics.md` |
| M6 — Version / update probing | 2026-10-14 (EEST) | **passed / independently accepted** — two distinct fresh builds each passed 180/180 (23.447s and 22.716s, exit 0); all 12 CLI forms passed; live M5 prefix remained byte-identical; accepted source/test snapshot and real app-cache content stayed unchanged | n/a — Hermes orchestration; Swift 6.4; final test runs used invocation-local Swift Testing macro-plugin loading, with no package or toolchain change | `walkthroughs/M6-version-update-probing.md`; two independent read-only review axes and targeted blocker rereview passed. Homebrew-formula-only; latest known metadata, not guaranteed globally latest. No M7 or package operations. |
| M6 post-acceptance correction — unsupported-version reason priority | 2026-10-15 (EEST) | **passed / parent accepted** — independent fresh full gate 184/184 (23.145s, exit 0); compiled classification proof exit 0; targeted artifact-only rereview passed | n/a — Hermes orchestration; Swift 6.4; explicit Swift Testing macro-plugin fallback | Enforces the existing M6 reason-priority contract; see dated correction section in `walkthroughs/M6-version-update-probing.md`. Accepted on `fix/m6-unsupported-version-reason` from the `13afef5` checkpoint. Parent is authorized to publish the correction with the M7 plan; current Git refs/history are authoritative for integration status. Default-Darwin-TMPDIR fixture portability remained unresolved; M7 was plan-only at this correction checkpoint. M7 delivery is recorded in the following row. |
| M7 — First UI | 2026-10-16 | **passed** — initial native SwiftUI macOS app accepted; user visual approval 2026-10-16 (Africa/Cairo) for initial UI; DeepSeek R4/final PASS with no blocking findings; parent independent technical acceptance. 222 Swift (184 Core +38 AppSupport) +9 Python packaging, all exit 0; hosted selfchecks 8/8 exit 0. All 29 Core/CLI source and test files unchanged. The historical documentation closeout preserved 65 of 68 pinned files, changed only the 3 approved docs (`DECISIONS.md`, `README.md`, `briefs/README.md`), and added one walkthrough (`walkthroughs/M7-first-ui.md`, 69 total). That closeout phase made no source expansion or Git mutation; subsequent Git delivery is recorded in Notes. No signing, notarization, or app release. | 0.1.1-nightly.20261016.3218 (observed at documentation closeout 2026-10-16; earlier acceptance-gate T3 build not recorded) — macOS 27.0.1 build 26A434; Swift 6.4 (swiftlang-6.4.0.34.1), swift-driver 1.168.6, arm64-apple-macosx27.0.0 | Closeout docs: `walkthroughs/M7-first-ui.md` (measured implementation/acceptance), `briefs/README.md`, `README.md`, `DECISIONS.md`. Delivered to `main` and GitHub as `36a3f1cd4ce3c926deadb2565d8e2a6938161c9f` (`feat(ui): complete M7 native macOS app`). Local `main`, `origin/main`, and remote `main` matched in a read-only check on 2026-10-17; worktree clean before the delivery-note/M8-plan update. M8 path actions are a separate draft; implementation has not started. |
| M8 — Copy Path and Reveal in Finder | 2026-10-18 | **user-approved for delivery** — parent independently observed 246 Swift tests, fresh app build, 9 packaging tests, and invalid-target probe pass; Gemini High and MiMo final PASS; user visual approval and commit/push/cleanup authorization. Native keyboard-only activation was unverified at M8 delivery, not a passed M8 gate. M12-F closed the measurement on 2026-11-13. | n/a — Zeron orchestration (0.2.113 observed at preflight); Swift 6.4; macOS 27.0.1 (26A434) | Sole implementer: DeepSeek V4.1 Flash free / WorkBuddy Pi. Exactly four implementation files; all 69 protected baseline files unchanged before documentation closeout. See `walkthroughs/M8-path-actions.md` for native evidence and limits. No system keyboard preference changed; no signed/notarized app release. |
| M9 — Verified installation details and per-installation versions | 2026-10-25 | **technically accepted, user-UI-approved and delivered to `main`** — corrected A/B/C plus parent combined gate: 329 Swift (258 Core +71 AppSupport), fresh app build and 9 packaging; actual CLI/native, read-only real npm/Homebrew, isolated identity/budget/lifecycle scenarios; final independent safety/contract reviews clear | n/a — omp orchestration; installed T3 Code Nightly `0.1.3-nightly.20261024.3630` observed from public bundle metadata, not claimed as the orchestration build; Swift 6.4 | Sole implementer: DeepSeek V4.1 Flash Free / OpenCode, maximum effort. User approved M9 UI, then separately authorized branch delivery and main integration. Feature `eb4f586` reached `origin/main` through the fast-forward of milestone tip `1ac22c4`. See `walkthroughs/M9-verified-installations.md` for accepted hashes, corrections, raw evidence and delivery. No tool Update/Uninstall or signed distribution. M8 keyboard-only activation was unverified at this delivery; M12-F closed it on 2026-11-13. |
| M10-A — Clean CI and default-TMPDIR portability | 2026-10-26 | **technically accepted on the M10 feature branch** — parent independent local406 Swift, both real bundle layouts/9 packaging each, parser39 on Python3.9/3.15, guard21, workflow controls; hosted exact candidate all7 gates including406 Swift and original9 packaging, zero skips/failures | n/a — Codex desktop orchestration, no T3 build claimed; hosted Xcode26.3/Swift6.2.4 on macOS15.7.9 arm64 | Sole implementer DeepSeekV4.1Flash/WorkBuddy/OMP; final Qwen3.8Flash/Qoder and user-authorized replacement Gemini3.8FlashHigh/agy PASS. Feature `f442aa25f513afd2ae92af7da544b405791fafa7`; [run40389308783](https://github.com/Hazem-Samak/agent-lens/actions/runs/40389308783), attempt1; artifact digest/33 receipts independently verified. See [acceptance](walkthroughs/M10-A-acceptance.md). M10-B unstarted at this row; no PR/main merge/release at this row. M8 keyboard-only gate was unverified at this delivery; M12-F closed it on 2026-11-13. |
| M10-C R1 — Terminal-context baseline repair | 2026-11-02 | **locally technically accepted, uncommitted** — final coordinator 469/469 test events in both controlling-PTY and detached contexts; guard21, fresh app, packaging9, actual terminal CLI exact non-degraded fixture PATH; final Qoder independent PASS | n/a — OMP orchestration through Herdr; Swift 6.4 on macOS27 arm64; no T3 build claimed | River/Pi `deepseek-ai/DeepSeek-V4.1-Flash-1017`, max, sole writer. Interactive zsh stopped on SIGTTOU in the inherited controlling-terminal session; capture now disables job control with `+m`. Perch hit quota before verdict; owner explicitly waived its verdict for this repair only. [Acceptance](walkthroughs/M10-C-R1-baseline-repair.md); M10-C product implementation separately dispatched, not accepted; original two product reviewers retained; no Git/hosted/release claim. |
| M10-C — Confirmed npm Update | 2026-11-02 | **technically accepted on the feature branch** — parent510 Swift in each controlling-TTY/detached context, guard21, fresh app, packaging9; native1.0.0→2.0.0 and ordinary packaged public0.165.0→0.166.0, Cancel unchanged, active/prepared-close cleanup; hosted exact-SHA all7 gates/510 combined Swift, zero skips/failures | n/a — OMP orchestration through Herdr; Swift6.4 local; hosted macOS15.8.2 arm64/Xcode26.3/Swift6.2.4; no T3 build claimed | River/Pi `deepseek-ai/DeepSeek-V4.1-Flash-1017`, max, sole product writer. Perch `glm-5.3-flash-starter`/max and Qoder `Qwen3.8-Max`/xhigh both final PASS, no remaining material findings. Owner-authorized implementation `fff287d79884bf2163642dfa6ef3543da5682565`; [hosted run41519177534](https://github.com/Hazem-Samak/agent-lens/actions/runs/41519177534), attempt1, digest-verified33-file artifact retained. [Evidence/limits](walkthroughs/M10-C-implementation.md). No main merge, release, or M10-D authorization. |
| M13-H — Combined Homebrew acceptance | 2026-11-26 | **technically accepted on `milestone/m13-homebrew`** — 888 local Swift tests (726 Core + 162 AppSupport); all seven exact-SHA hosted gates; four contained promotion lifecycles, native Kiro Cancel/Confirm/rescan and CLI parity; personal manifests byte-identical | n/a — OMP through Rex; Swift 6.4.2 (swift-driver 1.168.6) locally | DeepSeek V4.1 Flash free / Token Harbor acceptance support; Grok 4.7 High and Gemini 4 Hydrogen Extra High independent reviews cleared the push. [Acceptance record](walkthroughs/M13-combined-acceptance.md); [hosted run 45873711857](https://github.com/Hazem-Samak/agent-lens/actions/runs/45873711857) at `17ff7fb`. No merge or release. |
| M13 — PR #4 merge and delivery to main | 2026-11-27 | **delivered to `main`** — merge commit `37bf2f4`; hosted CI on that merge passed, all seven gates green at the exact SHA; 888 Swift tests (726 Core + 162 AppSupport) | n/a — owner-authorized merge; Swift 6.4.2 (swift-driver 1.168.6) locally | The owner cleared the merge after a two-axis review of the merged candidate (Standards and Spec). The review corrections landed in `1312650` and changed documentation, one test assertion and one trailing whitespace only — no product source. [Acceptance record](walkthroughs/M13-combined-acceptance.md); [hosted run 45968760057](https://github.com/Hazem-Samak/agent-lens/actions/runs/45968760057) at `37bf2f4`. The milestone branch was deleted after the merge. No public release. |
| M14 — PR #5 merge and delivery to main | 2026-12-04 | **delivered to `main`** — merge commit `24e3254` (2026-12-03); hosted CI on that merge passed at the exact SHA; both jobs green (macOS build, tests and packaging; hosted real-uv headless Python acceptance) | n/a — owner-authorized merge already on `origin/main`; this row records it | Merged head of `milestone/m14-python` is `1a82fea`, fully contained in the merge. [Acceptance record](walkthroughs/M14-python-acceptance.md); [hosted run 47121240808](https://github.com/Hazem-Samak/agent-lens/actions/runs/47121240808) at `24e3254`. D-025 grants stand. The milestone branch is removed at the close of this delivery record. No public release. M15 is not authorized. |
| M15 — Cargo feasibility closeout | 2026-12-06 | **Owner closed after A; Cargo support deferred, not delivered.** No official Cargo distribution evidenced for the 14 bundled tools in the channels checked. | n/a — Pi through Rex | [Evidence and independent reviews](walkthroughs/M15-A-evidence/review.md), two coordinator replays with 103 checks each. No product changes or Cargo grants. M16 is next; a future Cargo effort needs a named tool and evidence of an official Cargo install. |
| M16 — Cached launch, menu bar, and opt-in refresh | 2026-12-12 | **Delivered.** [PR #7](https://github.com/Hazem-Samak/agent-lens/pull/7) merged into `main` on 2026-12-13 at `d467d33` (head `3bdc112`). Hosted [CI](https://github.com/Hazem-Samak/agent-lens/actions/runs/49099871354) passed on that merge. No release was authorized. 1,099 Swift tests, 21 guard fixtures and 10 packaging checks passed at `36747a5af5d7ca17d4d4b1f0295d75c82b2a7010`. The 300 ms saved-summary draw target was **not met** (257.8–316.9 ms over six samples); the miss is disclosed and was accepted with the disclosure, not with a weakened endpoint. Native fixture verified saved-to-live launch, menu-bar close/reopen, opt-in, and quit. | Codex desktop, Swift 6.4.2, macOS 27.2.1 arm64 | Sole implementer Luna 6 max. Codex planned, reviewed and reran acceptance. [Evidence and timing](walkthroughs/M16-acceptance.md). |
| M17 — Bundled CLI and optional Terminal link | 2026-12-13 | **Delivered.** [PR #8](https://github.com/Hazem-Samak/agent-lens/pull/8) merged into `main` on 2026-12-13 at `5c87281` (head `f0f9b1e`); hosted CI [run 49158941663](https://github.com/Hazem-Samak/agent-lens/actions/runs/49158941663) both jobs successful. Candidate `82b0b49`: the packaged CLI reads the registry from its physical app; Settings can publish an exclusive link and remove it only with verified proof. | T3 Code, Swift 6.4.2, macOS 27.2.1 arm64 | Pi DeepSeek V4.1 Flash 1017 at max implemented. Astra planned, reviewed and verified. [Evidence and limitations](walkthroughs/M17-acceptance.md). |
| M18 — Release candidate and everyday installation | 2026-12-16 | **Planned.** Plan frozen for branch delivery. Implementation has not started. | T3 Code Nightly `0.1.17-nightly.20261216.6316`; execution coordinator to be recorded at authorization; Swift 6.4.4 / swift-driver 1.168.6, macOS 27.3 (26C62) arm64 | [Plan](briefs/M18-plan.md). Readiness check followed by seven sequential phases — release build, everyday installation, catalogue checks, operation safety, native workflow with accessibility and startup performance, documentation and notices, combined acceptance and delivery. Owner rulings D-026 (arm64 only) and D-027 (macOS 14 declared, not exercised here). Implementer when authorized: River DeepSeek V4.1 Flash 1214 at max thinking via Pi. No product change, no PR, no merge, no release. |

## M10-D — acceptance (2026-11-08)

The owner authorized M10-D planning and implementation, with the orchestrator as sole product writer
and independent read-only reviewers. The plan is frozen at `3d6129d`; review corrections are frozen
at `46778d2`. Implementation candidate `308b7d2` passed all seven exact-SHA hosted gates: guard,
21 guard fixtures, package build, native-macro isolation, **532** combined Swift tests, fresh debug
app, and **9** packaging checks, with no skips. Local evidence includes 20 Core uninstall tests,
AppSupport/ViewModel coverage, controlled real-npm Uninstall, combined Update→Uninstall on one
prefix/gate, public npm Uninstall through the shipping service boundary, and unchanged sentinels.
After the owner granted Accessibility, the ordinary debug app passed the native click-through:
Verify → Uninstall preview → Cancel with byte-identical prefix hashes → fresh preview → Uninstall
Package → **Uninstall Succeeded**, exit 0, `0.165.0 → —`, install state `installedAndOnPath →
notInstalled`, package directory gone, target released, no replacement/residue/failed observation.
The shipping CLI then agreed; public sentinels were unchanged. Screenshots and the action transcript
are retained with the implementation record.

**M10-D and the combined npm gate are technically accepted on the feature branch; M10 as a whole is
accepted on `codex/m10-npm-management`.** PR #1 is open and owner-authorized for merge after the R2
corrections and two documented self-reviews (see below); no public release is authorized. mcode
issued plan and implementation BLOCKs corrected in R1/follow-up; agy's static BLOCK contained one
stale `repo` finding disproved by the passing render scenario and the pre-grant TCC finding now
resolved by the successful click-through. OpenCode GLM plan review stalled after one verified
lifecycle-script correction. See [M10-D implementation](walkthroughs/M10-D-implementation.md).

## M10-D R2 — corrections, self-reviews, and merge authorization (2026-11-08)

The owner authorized a final R2 correction pass on the accepted M10 branch, explicitly waived a
further independent post-correction implementation review because no other implementer or model was
authorized, and directed the sole implementer to review the work twice and then merge. The waiver is
recorded in `walkthroughs/M10-D-implementation-evidence/reviews/README.txt`; no independent PASS is
claimed for R2.

Corrections: Check/Refresh no longer forwards the captured login-shell `TMPDIR` and uses Foundation's
`temporaryDirectory` when no base is injected; the update busy-gate branch suppresses the false
scratch-cleanup warning for an already-consumed preparation; `runDualStream` rechecks cancellation
immediately before `posix_spawn`; both confirmation sheets show the stable registry ID; the combined
real-npm scenario now includes the required deliberate concurrent-confirm and
window-close/interruption cases; CI floors are raised to the measured final inventory; local absolute
paths in PR-added text evidence are redacted with the affected SHA manifests regenerated.

Verification: full local suite **456 Core + 79 AppSupport = 535**, zero failures/skips, exit 0
(`walkthroughs/M10-D-implementation-evidence/full-suite-r2.log`); extended combined real-npm scenario
`COMBINED-CONTROLLED OK` with update succeeded, competing confirm cancelled/no process, interrupted
uninstall reconciled, final uninstall succeeded, residue reported, and exactly one update/two
uninstall invocations (`combined-summary-r2.json`, `combined-result-r2.json`). Targeted regressions
passed. Exact-SHA hosted CI and the merge commit are recorded on PR #1.

## M10 — PR #1 merge and delivery to main (2026-11-08)

PR #1 (`codex/m10-npm-management` → `main`), "M10: npm Update, Uninstall, and combined safety
acceptance", was merged on 2026-11-08 at 15:27 UTC after the owner-authorized R2 corrections and
two documented self-reviews. Merge commit: `65f7a8225524533924db87132f2563e01d7b6432` (`65f7a82`).
[Hosted run 42494920522](https://github.com/Hazem-Samak/agent-lens/actions/runs/42494920522)
passed at that exact SHA. Local `main` and `origin/main` were verified at the merge commit in a
read-only check on 2026-11-12.

M10-A/B/C/D and the combined npm gate are delivered to `main`. The ROADMAP §8 merge-recording
gate is satisfied; M11 preparation may begin under the lean operating protocol. No public release
was published or authorized. The merged feature branch remains on origin pending a separate owner
decision.

## M8 — user-approved delivery (2026-10-18)

The user authorized implementation of [M8 path actions](briefs/M8-path-actions.md), then approved the UI and Git delivery with “all good, clean branches comm push all”. Automated gates and independent final reviews passed. At this delivery the keyboard-only activation check was unverified; user approval is not evidence that it was measured then. M12-F closed that measurement on 2026-11-13. [The walkthrough](walkthroughs/M8-path-actions.md) records the result, team, raw-evidence locations, and limits. The frozen M7/M8 briefs and historical acceptance transcripts remain unchanged.

---

## Out of scope

MCP servers, agent skills, configuration files, generic system utilities, arbitrary binaries, security scanning, generic Mac applications, Mac cleaning, AI chat, cloud sync, user accounts, telemetry, plugin marketplace, automatic broad cleanup, Windows, Linux.

See `AGENT_LENS_SCOPE.md` §15 for the authoritative list.

## D-019 — M6 update checks are opt-in Homebrew formula diagnostics

**Status:** settled (2026-10-14, at M6)
**Source:** `AGENT_LENS_SCOPE.md` §21, §27.1/3/5, §28.2–3, §29.4–5/10–12; `briefs/M6-version-update-probing.md`

M6 preserves local detection and adds an opt-in, asynchronous, tri-state update result based on the selected installation and verified Homebrew formula metadata. The adapter supports formulae only and runs at most three bounded queries per eligible batch; it does not run `brew update` or perform package operations. Unsupported managers, unsupported version schemes, and opaque process failures remain neutral `unknown` results. Only verified successful metadata is cached, in schema 3 with a six-hour TTL and a 1 MiB limit; the cache is keyed by full manager/formula/selection/context identity and does not store raw environment values. Status is recomputed from current local facts on every run.

**Consequence:** latest means latest known to Homebrew metadata at observation time, not a guarantee of the newest upstream release. npm, standalone, cask, uv/pip, and Cargo adapters remain outside M6. M7 subsequently consumed this same contract without extending manager support; see the delivered M7 milestone above.

---

## D-020 — Value-first delivery order and lean planning

**Status:** settled (2026-10-28, after M10-B)
**Source:** `AGENT_LENS_SCOPE.md` §7, §9, §25, §28.2, §29.4–5; `ROADMAP.md` (2026-10-28 revision)

The future execution order is **M10 npm management → M11 original catalogue/contributor foundation → M12 complete native diagnostic and operation workflow → M13 Homebrew → M14 Python → M15 Cargo → M16 cached launch/menu bar → M17 bundled CLI → M18 release candidate → M19 signed distribution**. This supersedes only the future ordering in the 2026-10-22 roadmap; historical milestone IDs, briefs, and acceptance evidence remain unchanged.

**Rationale:** the previous order delivered three additional manager tracks before broad detection and the complete diagnostic UI. That delayed the product's primary value and user-testable progress. The revised order proves one safe mutation lifecycle, expands diagnostic coverage, completes the native workflow, and then reuses that workflow for the remaining managers.

**Consequence:** catalogue entries whose manager adapters do not yet exist remain informational or disabled with a truthful reason. The outstanding M8 keyboard-only Copy/Reveal check becomes a required M12 acceptance gate. That gate was closed by M12-F on 2026-11-13. Planning changes require no council or implementer; independent orchestrator acceptance and risk-based read-only review for high-risk implementation remain mandatory.

---

## D-021 — Per-entry mutation acceptance gate; additive schema-2 field

**Status:** settled (2026-11-12, at M11-B)
**Source:** `ROADMAP.md` §4 M11 / §6; `briefs/M11-plan.md` R1; `briefs/M11-B-mutation-gate.md`;
`walkthroughs/M11-B-acceptance.md`

Detection never implies mutation eligibility. Each detector definition may carry an optional
`acceptedOperations` array with the closed vocabulary `npmUpdate`, `npmUninstall`; absent or empty
means no mutation is offered, even when npm ownership verifies. Both Core prepare seams refuse
with `.operationNotAccepted` before any observation, scratch claim, or process; AppSupport/App
mirror the refusal with the single-source Core reason text. `codex` is seeded from its M10
acceptance; every other entry is informational until a per-tool accepted mutation scenario is
separately owner-authorized.

The field is **additive on registry schema 2** (no version bump): absent → `[]`; present `null`,
non-array, unknown values, duplicates, and non-string elements are rejected with named
detector/field errors on both decode paths; schema 1/3 and unknown keys remain rejected.

**Rationale:** the M10 npm ownership path is generic; without the gate, adding npm-declared
catalogue entries in M11 would silently enable Update/Uninstall for tools that never had an
accepted mutation scenario. Verified in code during M11 planning (council finding, judge-confirmed).

**Consequence:** new catalogue entries (M11-C/D/E) ship without acceptance. Promotion requires its
own controlled acceptance scenario and owner authorization. Accepted at `caae348` with two
independent PASS reviews (MiniMax M3.1-Flash/xhigh, Grok 4.7/high), 543 tests, and an
orchestrator-performed native spot-check.

---

## D-022 — Shipping CLI remains read-only; M11-B CLI-mirror clause vacuous

**Status:** settled (2026-11-12, at M11-B)
**Source:** `briefs/M10-C-npm-update.md` (no CLI mutation syntax); `briefs/M10-D-npm-uninstall.md`
(shipping CLI read-only); `walkthroughs/M11-B-acceptance.md` (F-1 ruling)

The M11-B brief's contract 7 / B-AC05 assumed a CLI update/uninstall path that does not exist: the
shipping CLI dispatches only `scan`, `verify-installation`, and `debug-env`. The clause was a brief
defect. Ruling: the clause is vacuous; `main.swift` correctly unchanged; B-AC05 is recorded as
vacuous-by-ruling, not evidenced. Adding CLI mutation syntax remains forbidden by the frozen
M10-C/M10-D contracts; any future CLI mutation surface is a separate owner decision.

---

## M11 — phase acceptances (2026-11-12)

Planning Council (MiniMax M3.1-Flash/xhigh via mcode; Grok 4.7/high via grok CLI; Herdr/hc
orchestration) produced independent proposals; the orchestrator judged and froze
`briefs/M11-plan.md` on base `d0a2b41` (commit `d98bf7b`). Owner approved implementation the same
day, delegating technical decisions (license OD-7 remains the owner's open choice), naming DeepSeek
V4.1 Flash 1017 via OMP (max) as sole implementer and the council models as standing independent
reviewers; all agents summoned through Herdr/hc only.

- **M11-A — identity freeze: technically accepted** at `c48b226`. 14/14 identities frozen with
  primary-source citations; 5/5 disposable-scratch version measurements (claude 2.1.322, gemini
  0.68.0, aider 0.86.2, goose 1.59.0, kiro-cli 3.2.1); 425 protected hashes clean; scratch
  destroyed. Carry-forward: Aider cold start 3747 ms > 3 s query budget (unknown is safe);
  gemini-cli/cline formula deprecations; OpenCode/AGY canonical URL corrections.
  [Acceptance](walkthroughs/M11-A-acceptance.md).
- **M11-B — mutation acceptance gate: technically accepted** at `caae348`. D-021/D-022 recorded.
  543 tests (463 Core + 80 AppSupport), all six gates orchestrator-rerun exit 0; both mandatory
  independent reviews PASS (0 blocking); native spot-check PASS (codex M10 surface intact,
  unaccepted entries informational). [Acceptance](walkthroughs/M11-B-acceptance.md).

No merge to `main`, no release. M11 continues with M11-C (settled registry batch).

## M11 — combined acceptance (2026-11-12)

**M11 is technically accepted on `milestone/m11-catalogue` at combined candidate `b07e321`.**
Phases A–F accepted individually (A `c48b226`, B `caae348`, C `5a0fb54`, D `cdd8ccc`, E `28738dc`,
F `d3f0324`+R1); sole implementer DeepSeek V4.1 Flash 1017 via OMP max; mandatory independent
reviews (MiniMax M3.1-Flash/xhigh, Grok 4.7/high) PASS for B/D/F; one LOW (contributor guide
edit-list omission) corrected via R1. Combined gate: local 547 tests (467 Core + 80 AppSupport)
plus all seven hosted gates at the exact SHA
([run 43288284409](https://github.com/Hazem-Samak/agent-lens/actions/runs/43288284409), success);
end-to-end fifteenth-tool data-only contribution proof observed in CLI and native app, registry
restored byte-identically. The original fourteen-entry catalogue ships with the fail-closed
mutation acceptance gate (D-021), the test-enforced capability matrix, and the contributor guide.
[Combined acceptance](walkthroughs/M11-combined-acceptance.md).

**Open owner gates at acceptance:** merge to `main` (Git delivery) was not authorized by this
acceptance; license (OD-7, MIT vs Apache-2.0) before public contribution invitations; per-tool
mutation promotions; M12 dispatch. The M8 keyboard-only Copy/Reveal measurement remained a required
M12 gate. No public release was published or authorized.

**Later delivery:** PR #2 merged on 2026-11-12 at `8d07ba4`. The license was settled as MIT the
same day (D-023). The M8 keyboard gate was closed in M12. See the delivery sections at the end of
this log.

---

## D-023 — License: MIT (settles OD-7)

**Status:** settled (2026-11-12, owner decision after M11 combined acceptance)
**Source:** `ROADMAP.md` §7 owner gates; `briefs/M11-plan.md` OD-7; owner message 2026-11-12
("license will be MIT")

The owner chose **MIT** over Apache-2.0. A standard MIT `LICENSE` file (copyright notice
"Hazem-Samak", the repository owner's handle) is added, and `docs/CONTRIBUTING.md` / `README.md`
now state the MIT license instead of "pending owner choice". Both planning-council members had
recommended MIT for this solo-maintained, zero-dependency utility (lower contributor friction;
the Apache-2.0 patent grant was the alternative).

**Consequence:** the license precondition for public contribution invitations is satisfied.
Inviting public contributions remains a SEPARATE owner decision — the guide still says
contributions are not publicly invited. This is an owner-authorized documentation addition after
the M11 combined acceptance candidate `b07e321`; it changes no product code, test, or gate. The
copyright notice uses the owner's handle; the owner may substitute a legal name at any time.

---

## M12 — planning freeze and phase acceptances (2026-11-13)

Planning Council (MiniMax M3.1-Flash/xhigh via mcode; Grok 4.7/high via grok CLI; Herdr/hc
orchestration) produced independent proposals; the orchestrator judged and froze
`briefs/M12-plan.md` on base `0589fac` (`milestone/m11-catalogue` tip; M11 accepted + MIT D-023),
commit `1f251d4`, on the new branch `milestone/m12-workflow`. Rulings R1–R16
(`briefs/M12-planning/judgment.md`) bind the dispatch briefs. The owner pre-authorized the full M12
flow (implement → independent review → PR → owner merge decision); merge is NOT authorized in
advance. Sole product writer: DeepSeek V4.1 Flash 1017 via OMP (`river`, max). Standing independent
reviewers: the two council models. Verified baseline at the base: 467 Core + 80 AppSupport = 547.

- **M12-A — presentation-state foundation: technically accepted** at `64a5056` + R1 (`2ed3a77`).
  AppSupport-only safety phase: `listScope`/`detailPane`/`updateStatusFilter`, scope→filter→search
  `filteredEntries` (search predicate unchanged), three-kind conflict classification,
  `ManagementPresentation` (Core reason strings read never retyped), additive snapshot counts, and
  the extended confirmation-invalidation trigger set (executing-mutation early-return preserved).
  App visually unchanged. Both mandatory independent reviews PASS (MiniMax 0 blocking/3 low; Grok
  0 blocking/2 low); R1 added the LOW-1 filter-inertness pin + corrected the seeded-trigger comment
  and report slip (no production change). Orchestrator rerun: 467 Core + 119 AppSupport = 586, zero
  skips/failures; guard 21, packaging 9, both import guards clean, dev-app built. LOW-2 recorded as a
  documented Core coupling (R3 unchanged). [Acceptance](walkthroughs/M12-A-acceptance.md).
- **M12-B — seven-destination navigation shell: technically accepted** at `ea08ad8`. App-only phase
  wiring the frozen A model (R1/R7/R14): seven sidebar destinations with snapshot-derived badges;
  Overview summary tiles (no second inventory); read-only truthful Settings; list rows carry local
  version, source heuristic, declared packages, and extended accessibility labels (category, version,
  conflict kind). Selection persists across scope changes; operation sheets unchanged. Orchestrator
  acceptance + native spot-check (R15; no council review — App-only, no ViewModel/operation-view
  diff). Orchestrator rerun: 467 Core + 119 AppSupport = 586, zero skips/failures; guard 21,
  packaging 9, both import guards clean. Native spot-check observed Overview tiles/badges, category
  filtering, read-only Settings, keyboard navigation, selection persistence, extended row labels.
  Forward note: sidebar `AXPress` does not select (SwiftUI characteristic); M12-E owns VoiceOver
  activation. [Acceptance](walkthroughs/M12-B-acceptance.md).
- **M12-C — conflict summary + Updates status filter: technically accepted** at `e66872d`. App-only
  phase (R2/R3/R14): `ConflictSummaryView` in Overview lists each conflict tool (three kinds, copy
  count, measured local versions) with "Show PATH evidence" → the existing `DiagnosticsView` via the
  frozen `showPathEvidence`; the Updates destination gains the five-option status filter bound to the
  frozen `updateStatusFilter`; Diagnostics empty-selection copy updated. No second candidate table.
  Orchestrator acceptance + native spot-check (R15; no council review — no AppSupport diff).
  Orchestrator rerun: 467 Core + 119 AppSupport = 586, zero skips/failures; guard 21, packaging 9.
  Native spot-check observed four live conflict tools (Codex/Cline/OMP/DSH shadowed copies), Show PATH
  evidence navigating to Cline CLI Diagnostics, the Updates filter narrowing to a truthful empty
  state, and selection persistence. [Acceptance](walkthroughs/M12-C-acceptance.md).
- **M12-D — operation-journey completion: technically accepted** at `6c1405a`. Mutation-presentation
  safety phase (R4/R5/R6/R13): `ToolDetailView` renders the frozen `ManagementPresentation` (codex
  affordances + Core reason strings byte-identical; formula/cask/standalone limits as text); both
  sheets gain an in-flight progress region; **contract decision C-1** normalizes the footer (preview
  state: no `.defaultAction`, Cancel on Escape, destructive confirm has no key equivalent;
  result/unavailable keep Done/Close default). Public initializers source-compatible (M10-D fixture
  untouched). Both mandatory independent reviews PASS (MiniMax 0 blocking/1 low; Grok 0 blocking/0
  low), both adjudicating C-1 SAFE — it removes Return-to-confirm and restores the M10-D planning
  constraint the shipped M10-C update sheet had violated; no M10 safety property weakened.
  Orchestrator rerun: 467 Core + 119 AppSupport = 586, zero skips/failures; guard 21, packaging 9.
  Native C-1 proof: Return did not confirm the Uninstall preview, Escape cancelled it (zero
  mutation). [Acceptance](walkthroughs/M12-D-acceptance.md).
- **M12-E — native menus, keyboard, accessibility, layout: technically accepted** at `5214d63` + R1
  (`407882b`). App-only phase (R9/R10/R11): native menu bar via FocusedValues (no menu item confirms a
  mutation; Tool items prepare/verify only, busy/sheet/affordance gated); VoiceOver labels/hints/
  headers, sidebar VO activation, path-action feedback announced via the real AppKit
  `.announcementRequested` API; semantic text + wrapping safety copy; 760×480 content minimum; system
  appearance. Both reviews initially CHANGES_REQUIRED (0 blocking); R1 corrected MEDIUM-1 (Verify
  disabled while a sheet is presented — R9 prose governs; the brief table had dropped the conjunct),
  the sidebar spoken badge count, the Conflicts header trait, and the verify-predicate duplication;
  both re-reviews PASS. Orchestrator rerun: 467 Core + 119 AppSupport = 586, zero skips/failures;
  guard 21, packaging 9. [Acceptance](walkthroughs/M12-E-acceptance.md).

**OD-M12-1 SETTLED (owner approved 2026-11-13):** during M12-F only, the orchestrator may temporarily
enable Full Keyboard Access + VoiceOver and toggle appearance/text size, restoring each previous
value before finishing. This unblocks the M8 keyboard gate and the VoiceOver spoken checks.

No merge to `main`, no release. M12 continues with M12-F (orchestrator-run M8 keyboard gate +
VoiceOver + combined acceptance). All five implementer phases (A–E) are accepted.

## M12-F — keyboard-only Copy/Reveal gate + combined acceptance (2026-11-13)

- **M12-F R1 (keyboard focus traversal fix) at `255fd9c`: accepted.** Replaced the sidebar
  `List`/`NavigationLink` rows with a `ScrollView` + `VStack` of real `Button` destination rows so
  Tab is not trapped by list cells; `FocusState` + arrow keys + VoiceOver action all preserved the
  same `selectedDestination` write. Both mandatory independent reviews PASS (MiniMax 0
  blocking/1 low, sidebar appearance-change noted for explicit comparison vs. M12-B screenshots;
  Grok 0 blocking/1 low, Space log notes). Orchestrator rerun: 467 Core + 119 AppSupport = 586,
  zero skips/failures; guard 21, packaging 9. Full evidence:
  [implementation](walkthroughs/M12-F-implementation.md), [measurement (worker evidence)](walkthroughs/M12-F-measurement.md),
  reviews [minimax](walkthroughs/M12-F-evidence/reviews/minimax.md), [grok](walkthroughs/M12-F-evidence/reviews/grok.md).
- **M8 keyboard-only gate — CLOSED.** Real `CGEvent` Tab/Space (never `AXPress`) + AX focus reads
  against the disposable fixture: Tab reaches all four detail path buttons (stops 2–5), Space
  activates each; Copy Selected/Resolved is byte-equal with SHA match (clipboard restored); Reveal
  Selected/Resolved selects the exact symlink / canonical target in Finder; category content-list
  Tab traversal works. Fixture digest unchanged; clipboard clean before/after.
- **M12-F R2 (hint fix) at `a411661`: accepted.** `PathActions.swift:74,85` — `.help()` now carries
  the R10-required hint text ("Copies the path text." / "Asks Finder to select this path.") instead
  of the long action label, so AXHelp and the tooltip are no longer masked by the accessibility
  label; `.accessibilityHint`, `.accessibilityLabel`, visible labels, dispatch, eligibility, and
  feedback are untouched. Independent R2 reviews: MiniMax PASS (0 blocking/High/Medium; 1 low,
  visible tooltip loses the tool/target distinction which survives in the accessible name), Grok
  PASS (0 blocking).
- **Combined M12 acceptance (final SHA `c0aec94dd73042b8b6e2e95e1ef11255a8afebf1`):** all seven
  hosted CI gates green at the final SHA (run 43421859618, macos15 arm64: guard ✓, guard-fixtures
  21 ✓, swift-build ✓, isolation-gate ✓, full-test-suite 586 = 467+119 zero skips/failures ✓,
  build-dev-app ✓, packaging 9 ✓). Orchestrator rerun (D-014): build 24.91s, full suite 586/0,
  import guards clean, 21 fixture tests OK, dev app built, 9 packaging tests OK, `git diff --check`
  clean. Product diff vs M12-E base `775d5bc`: only `PathActions.swift` (hint fix); CI floors moved
  upward only in the orchestrator's own commit 3212255 (AppSupport 80→119, total 547→586; Core
  floor 467 unchanged). Zero Core/CLI/registry change; Core stays 467. M12 goal (ROADMAP §4) fully
  achieved, including closing the M8 keyboard-only Copy/Reveal measurement. Limitations: VoiceOver
  list-row/Settings captions PARTIAL (caption panel emitted help/instructions inside scroll text);
  large-text limited (semantic font sizes not triggered in the measurement environment — wrap
  behavior at narrow width proven, scale not). Full record:
  [M12-combined-acceptance.md](walkthroughs/M12-combined-acceptance.md). At acceptance time, merge
  to `main` had not happened. Delivery is recorded in the next sections.

## M11 — PR #2 merge and delivery to main (2026-11-12)

PR #2 (`milestone/m11-catalogue` → `main`), "M11: original catalogue, mutation safety gate,
contributor foundation", was merged on 2026-11-12 at 20:42 UTC. Merge commit:
`8d07ba442f8d8f06b08644e080629b07780c5779` (`8d07ba4`).
[Hosted run 43302952564](https://github.com/Hazem-Samak/agent-lens/actions/runs/43302952564)
passed at that exact SHA.

M11-A through M11-F and the combined catalogue gate are delivered to `main`. The license on that
delivery is MIT (D-023). No public release was published or authorized.

## M12 — PR #3 merge and delivery to main (2026-11-13)

PR #3 (`milestone/m12-workflow` → `main`), "M12: complete native diagnostic and operation
workflow", was merged on 2026-11-13 at 14:40 UTC. Merge commit:
`934a26c9a76f196cf956eb30567998dd31df4a25` (`934a26c`).
[Hosted run 43444962792](https://github.com/Hazem-Samak/agent-lens/actions/runs/43444962792)
passed at that exact SHA.

M12-A through M12-F and the combined workflow gate are delivered to `main`. The M8 keyboard-only
Copy/Reveal measurement is closed. VoiceOver captions for list rows and Settings stayed partial,
and large-text scaling was not proven. No public release was published or authorized.

## Housekeeping — status docs and merged branches (2026-11-19)

Living status docs were brought in line with the two merges above: `README.md`, `ROADMAP.md`,
`briefs/README.md`, `HANDOFF.md`, and the delivery banners on the M11 and M12 combined acceptance
records. Frozen briefs, council records, and the acceptance-time bodies stay as evidence of what
was true when they were written.

`milestone/m11-catalogue` (`0589fac`) and `milestone/m12-workflow` (`44258ec`) were fully contained
in `origin/main` and were deleted locally and on origin. After that deletion, `origin` had `main`
only. The old M10 feature branch was already absent. No public release was authorized.

## M13 — planning freeze and owner decisions (2026-11-21)

Planning Council (MiniMax M3.1-Flash/xhigh via mcode; Grok 4.7/high via grok CLI; Herdr/hc
orchestration with visible panels) produced independent proposals; the orchestrator judged and
froze `briefs/M13-plan.md` on base `9b37a33` (`main` tip, M0–M12 delivered), commit `9208df5`, on
the new branch `milestone/m13-homebrew`. Rulings R1–R16 (`briefs/M13-planning/judgment.md`) bind
the dispatch briefs. Verified baseline at the base: 467 Core + 119 AppSupport = 586, guard 21,
packaging 9, all eight local gates exit 0. The judge ran six disposable scratch-prefix feasibility
probe rounds (real Homebrew at a pinned revision, offline local tap, binary/app cask lifecycles,
pin/dependent/broken refusals, multi-keg uninstall truth, sudo-stanza hazard, auto_updates
provenance); personal-prefix sentinels byte-identical throughout. Integrity audit clean: only the
five new planning files; no product or historical record changed.

**Owner decisions SETTLED (owner message 2026-11-21, "I agree with your 4 recommendations"):**

- OD-M13-1 promotion set = option (b): `hermes`, `aider`, `goose` (homebrewFormulaUpdate +
  homebrewFormulaUninstall) and `kiro-cli` (homebrewCaskUpdate + homebrewCaskUninstall). Each
  promoted id still needs its own controlled acceptance scenario at implementation (D-021).
  gemini/cline never (deprecated/disabled); codex cask, claude casks, opencode, omp, agy deferred.
- OD-M13-3 brew mutation timeout = 900s (disclosed); npm stays 120s.
- OD-M13-4 ship the cask latest-check (manager-verdict oracle, separate cache document). At
  acceptance this supersedes D-019's "cask latest-check not shipped" consequence via a new entry
  (D-024); D-019 itself is not reopened.
- OD-M13-8 cask operation support class = no-uninstall-stanza CLI casks only (binary/
  command_wrapper artifacts); app-artifact and stanza-bearing casks are informational with a typed
  refusal (R7). Widening is a later owner decision.

Ruled technical decisions carried (owner did not object): OD-M13-2 pinned-newer counts in the
Updates badge; OD-M13-5 keep the standalone source heuristic and explain; OD-M13-6 bounded
`brew list --pinned` cross-check; OD-M13-7 no-controlling-TTY (SETSID) mutation spawn contract with
npm regression and both-reviewer adjudication.

**Authorization scope:** the owner authorized planning, freeze/commit, and pushing the branch to
origin ("push the branch and sync gh with local"). **Implementation is NOT authorized** ("don't
start implem. yet"); no implementer is selected. PR creation, merge, the promotion application at
implementation, publication, and any release remain separate owner decisions. No public release
was published or authorized.

---

## D-024 — Opt-in Homebrew cask latest-check

**Status:** settled at M13-H combined acceptance.
**Source:** `AGENT_LENS_SCOPE.md` §21 and §27; `briefs/M13-plan.md` (OD-M13-4);
`briefs/M13-planning/judgment.md` (R1–R3 and R9).

M13 extends the opt-in, read-only latest-check to verified Homebrew casks. A declared cask
identity is only a candidate: the manager and its Caskroom and installed-file evidence must tie
the exact cask to the selected executable. The result uses Homebrew's bounded `info` and
`outdated` metadata, not an Agent Lens cask version comparator. `:latest`, self-updating or
disabled casks, incomplete evidence, and inconsistent metadata are unknown, not up to date. A
verified pinned cask reported as outdated still counts as an available update and is labeled
pinned; that does not authorize updating it.

**Rationale:** Latest means latest known to this Homebrew instance at observation time, not
latest upstream. Verified successful cask metadata lives in a separate, bounded document,
revalidated against the live selection on use. It never supplies formula/npm lookups or
authorizes an operation; unknown results are not cached.

**Consequence:** Supersedes only D-019's exclusion of casks from the shipped latest-check.
The formula probe and cache are unchanged. A read-only cask result does not widen D-021 mutation
authority: only an accepted, revalidated Homebrew operation may run, and app-artifact or
uninstall-stanza casks remain informational. The
[M13 combined acceptance record](walkthroughs/M13-combined-acceptance.md) documents the branch
gate and its limits; merge and public release remain separate decisions.

## M13 — owner review corrections and PR #4 push (2026-11-27)

The owner reviewed [PR #4](https://github.com/Hazem-Samak/agent-lens/pull/4)
(`milestone/m13-homebrew`) and authorized the corrections below and the push of the corrected
branch. **The merge into `main` and any release remain separate owner decisions and are not
granted by this entry.** No product source changed: this correction touches documentation, one
test assertion, and one trailing whitespace only. The safety envelope (ROADMAP §6), the rulings
R1–R16, the D-021 fail-closed gate and the shipped mutation behaviour are untouched.

**Corrections, each found in the merged-candidate review and each verified against the code:**

- `README.md` asserted "Update remains unavailable for Homebrew" and "Uninstall remains unavailable
  for Homebrew, cask", and that "M13 (Homebrew management) is the next milestone and is not yet
  authorized". All three are false for the merged candidate, which ships Homebrew Update and
  Uninstall for the OD-M13-1 promotion set. The README now documents the confirmed Homebrew Update
  and Uninstall workflows, the cask latest-check tri-state, the separate cask metadata document,
  and M13's actual delivery state.
- `docs/CONTRIBUTING.md` still declared `acceptedOperations` closed to `npmUpdate`/`npmUninstall`
  while the shipped registry defines six operation cases, and still restricted the Update/Uninstall
  matrix cell to `yes: npm (verified npm-global copies only)` while the shipped matrix emits
  `yes: homebrewFormula (verified Homebrew formula copies only)` and
  `yes: homebrewCask (verified Homebrew cask copies only)`. The contributor contract contradicted
  the code it governs. Both rules, and the D-021 promotion clause, now name each manager's own
  verified kind and match the shipped registry and matrix.
- `briefs/M13-planning/proposal-grok.md:166` carried one trailing space, so `git diff --check` — a
  gate in the master plan's per-phase local gate set — failed on the whole milestone diff with exit
  2. Hosted CI does not run that gate, which is why the hosted run was green. The space is removed.
- `Tests/AgentLensCoreTests/CapabilityMatrixTests.swift` deleted the `"not yet an app button"`
  required-document substring in `17ff7fb` instead of re-pointing it, leaving the new affirmative
  cross-row claim unpinned. The replacement claim and the R7 cask support-class boundary are now
  asserted instead: the assertion is restored, not weakened.

**Allow-list deviations ratified rather than silently absorbed** (`briefs/M13-plan.md` §5):

1. `Sources/AgentLensApp/SettingsView.swift` and `Sources/AgentLensApp/OwnershipVerificationView.swift`
   are in no phase allow-list. Both edits remove user-facing sentences that the shipped Homebrew
   management makes false. The allow-list was incomplete; the edits are required truthfulness
   corrections.
2. `Sources/AgentLensCore/Operations/HomebrewOperationEnvironment.swift` adds `HOMEBREW_NO_SUDO=1`
   and removes `SUDO_ASKPASS` and `HOMEBREW_SUDO_THROUGH_SUDO_USER` for cask mutations only,
   beyond R6's closed key list. Both are fail-closed against elevation and are disclosed in the
   effect text. Removing them would weaken the no-elevation guarantee, so they stand as an additive
   safety strengthening.
3. The M13-B edit to `docs/CONTRIBUTING.md` is ratified, together with the correction of that
   file's remaining closed-vocabulary and cell-grammar rules recorded above.

**Verification on the corrected candidate:** the full local gate set passed — `swift build`;
726 Core + 162 AppSupport = 888 Swift tests with zero failures and zero skips; both Core
UI-free import guards (42 Core files, 6 AppSupport files); 21 guard fixtures; the debug app
build; 9 packaging tests; and a clean `git diff --check` over the whole milestone diff. The
shipped acceptance evidence is unchanged: see
[the M13 combined acceptance record](walkthroughs/M13-combined-acceptance.md) and D-024.

## M13 — PR #4 merge and delivery to main (2026-11-27)

PR #4 (`milestone/m13-homebrew` → `main`), "M13: Complete native Homebrew management", was merged
on 2026-11-27 at 08:50 UTC. Merge commit:
`37bf2f43438f13e177926d0937b103b49c1e03b7` (`37bf2f4`).
[Hosted run 45968760057](https://github.com/Hazem-Samak/agent-lens/actions/runs/45968760057)
passed at that exact SHA.

M13-A through M13-H and the combined Homebrew gate are delivered to `main`. The shipped promotion
set is exactly OD-M13-1: the `hermes-agent`, `aider` and `block-goose-cli` formulae and the
`kiro-cli` cask, each with its own controlled scenario (D-021). D-024 records the shipped cask
latest-check contract, which supersedes only D-019's exclusion of casks from the shipped
latest-check; D-019 itself is not reopened. The owner cleared the merge after a two-axis review of
the merged candidate (Standards and Spec against `briefs/M13-plan.md` and rulings R1–R16); the
review corrections landed in `1312650` before the merge and changed documentation, one test
assertion and one trailing whitespace only — no product source, so the delivered product is
bit-identical to the accepted candidate.

The M8 keyboard-only Copy/Reveal measurement remains closed. Native Update was not confirmed
through Accessibility at acceptance; updates were confirmed in the product-host lifecycles. No
public release was published or authorized, and signed distribution remains M18–M19.

## Housekeeping — M13 status docs and merged branch (2026-11-27)

Living status docs were brought in line with the M13 merge: `README.md`, `ROADMAP.md`,
`briefs/README.md`, `HANDOFF.md`, and the delivery banner on
`walkthroughs/M13-combined-acceptance.md`. The two appended dated notes in `briefs/M13-plan.md`
(§10) and `briefs/M13-planning/judgment.md` were updated with the merge commit; their frozen
bodies, the council records, and the acceptance-time bodies stay as evidence of what was true
when they were written.

`milestone/m13-homebrew` (`1312650`) was fully contained in `origin/main` after the merge and was
deleted locally and on origin. After that deletion, `origin` keeps `main` only. The M11 and M12
milestone branches were already deleted on 2026-11-19. No public release is authorized.

---

## M14 — planning freeze and phase acceptances (2026-11-27 → 2026-12-02)

`briefs/M14-plan.md` was frozen on a new branch `milestone/m14-python` created from `main` at
`882afd3`, with rulings R1–R16 binding the phase briefs. The plan extends the three-layer
architecture (D-001) to two distinct Python manager identities: `.uvTool` (`uv tool`, ownership,
read-only PyPI latest-check, Update and Uninstall) and `.pip` (verified read-only diagnostics,
never a mutation). Recorded technical rulings carried from the plan: PEP 440 ordering and
`Requires-Python` filtering (R2/R3), separate `uvToolUpdate`/`uvToolUninstall` D-021 vocabulary
with **no** pip cases (R4, OD-M14-1), `"~/.local/bin"` added to `aider` (OD-M14-2), bounded uv/PyPI
timeouts and size caps (R15), and the shipping CLI remaining read-only (D-022, R8).

Phase A was re-probed and its original blanket PASS superseded by a dated supplement; B–F then
landed the ownership contract, the PEP 440/PyPI engine, the uv operation adapters and the native
workflow, all with Python mutation disabled in the shipped catalogue. E declared `aider-chat` and
`hermes-agent` as read-only `.uvTool` and `.pip` candidates and parity-tested them.

G is accepted at `c6f90db` (`test(m14-g): accept isolated Python workflows and native app
evidence`) with the final fixture `75d4904` on `430e606`, exercised against accepted F product
`b8e2dc3`. Fully independent (D-014) disposable evidence, run by the orchestrator, observed:
862 Core + 184 AppSupport tests (1,046) with zero failures/skips and the four named anchors;
10 packaging checks; 23 Python fixture self-tests plus Swift guard probes; **124/124 Python
fixture checks and 95/95 Swift host checks** over 242 recorded steps, 233 guarded spawns, 134 uv
queries, 13 PyPI transports and **four real mutations at exit 0**; 43 loopback index requests and
**zero upstream connections**; and a native Accessibility journey for all four preview/confirm
types. Pins: uv 0.13.10 (macOS arm64) and Python 3.15.2, with loopback TLS substituting the fixture
index at the test-runner boundary. That establishes local containment and product behaviour only —
it is not a claim of public PyPI reachability or networked CLI parity, and the fixture registry
carried its grants in memory, never in `DefaultDetectors.json`.

## D-025 — uv tool Update/Uninstall grants for `aider` and `hermes`

**Status:** settled at M14-H (2026-12-02).
**Source:** `AGENT_LENS_SCOPE.md` §5, §6, §22.2; `briefs/M14-plan.md` (R4, R8, phase G/H);
`walkthroughs/M14-python-acceptance.md`; owner authorization 2026-12-02.

D-021's promotion clause is applied exactly twice. The owner authorized `uvToolUpdate` and
`uvToolUninstall` **individually** for the uv-managed `aider-chat` and `hermes-agent` installations,
conditional on passing independent disposable acceptance. G supplied that evidence per ID — an
explicit preview, a real stale-token refusal, Cancel without mutation, explicit confirmation, a
verified version advance, cache invalidation, and Uninstall removing the named environment and
every receipt-managed shim offline — for both IDs, and the orchestrator independently observed it
(D-014). H therefore sets, on those two definitions and no others:

`acceptedOperations: ["homebrewFormulaUpdate", "homebrewFormulaUninstall", "uvToolUpdate",
"uvToolUninstall"]`

The existing Homebrew declarations and grants are preserved, and no other catalogue entry gains a
grant. `AcceptedOperation` still has **no** pip case, so a verified pip/pipx installation stays a
read-only diagnostic (`virtualEnvironment`, `pipxEnvironment`, `externallyManagedSystem`,
`sharedPrefix`) with no mutation affordance, and a `yes: pip ...` matrix cell is invalid. The
shipping CLI still has no mutation verb (D-022).

**User-facing conditions (what `yes: uvTool (verified uv tool copies only)` promises).** The action
appears only when the matching grant is present, the entry declares a `.uvTool` candidate, and a
current ownership proof verifies the selected copy as a uv tool environment from a supported
receipt. Update additionally needs an affirmative supported source (the single public default index
record; a custom index, a direct URL/VCS source, or unknown provenance refuses), no exact pin
(`==`/`===`) on any receipt requirement, an observed interpreter compatible with the candidate's
`Requires-Python`, and a newer stable PEP 440 candidate within the receipt's non-exact constraints.
Uninstall needs exact ownership, is fully offline, and accounts for every receipt-managed shim.
Drift between preview and confirmation is refused rather than retargeted. Everything outside those
conditions — including the observed standalone `hermes` wrapper, which is a 76-byte `/bin/sh` script
from a git checkout with no uv receipt — remains informational. The standalone Hermes route is
therefore still unresolved, not verified.

**Consequence:** no identity, ownership proof, classifier, timeout or cache changed; only the four
grants and their parity/documentation surfaces. The capability matrix, its bidirectional tests, the
bundled-resource and registry grant maps and the packaged-resource assertions now pin all four
grants and continue to pin zero pip grants and unchanged unrelated IDs.

## M14-H — milestone closeout

The catalogue and CI changes were prepared in parallel from `57bb7ad` and combined on
`milestone/m14-python`. The bundled registry and capability matrix carry the D-025 grants.
The hosted job runs the pinned real-uv fixture with in-memory test grants. Its verifier checks
the packaged grants separately from the headless mutation evidence. The Swift floors match the
combined local run of 863 Core and 184 AppSupport tests.
The combined closeout gates are the isolated build, the full Swift suite and four named
anchors, import guards, debug app build and packaging parity, and the disposable headless replay.
The hosted run at the submitted head `1a82fea` passed before merge
([run 47115186047](https://github.com/Hazem-Samak/agent-lens/actions/runs/47115186047)), including
the real-uv headless job. That sentence replaces the pre-merge instruction to verify CI before
merge. The delivery itself is the next entry.

## M14 — PR #5 merge and delivery to main (2026-12-04)

PR #5 (`milestone/m14-python` → `main`), "M14 Python tool support", was merged
on 2026-12-03 at 13:57 UTC. Merge commit:
`24e3254c9f2c582bbd58137158f4a77093cf0202` (`24e3254`).
[Hosted run 47121240808](https://github.com/Hazem-Samak/agent-lens/actions/runs/47121240808)
passed at that exact SHA. Both jobs succeeded: macOS build, tests and packaging, and the hosted
real-uv headless Python acceptance.

M14-A through M14-H are delivered to `main`. The merged milestone head is `1a82fea`. D-025 remains
the promotion record: `uvToolUpdate` and `uvToolUninstall` for uv-managed `aider` and `hermes`
only, beside their existing Homebrew formula grants. Pip stays read-only. The shipping CLI stays
mutation-free (D-022). The standalone Hermes wrapper stays informational. This delivery note does
not rerun the local suite; the counts and disposable receipts stay the ones already recorded for
G and H.

No public release was published or authorized, and signed distribution remains M18–M19. M15 (Cargo
tool support) is the next product milestone and is not authorized by this delivery.

## Housekeeping — M14 status docs and merged branch (2026-12-04)

Living status docs were brought in line with the M14 merge: `README.md`, `ROADMAP.md`,
`briefs/README.md`, `HANDOFF.md`, and the delivery banner on
`walkthroughs/M14-python-acceptance.md`. A dated delivery note was appended to `briefs/M14-plan.md`
and `briefs/M14-H-python-closeout.md`. Their frozen bodies stay as evidence of what was true when
they were written.

`milestone/m14-python` (`1a82fea`) is fully contained in `origin/main`. It is removed locally and
on origin at the close of this delivery. After that removal, `origin` keeps `main` only. The M11,
M12, and M13 milestone branches were already deleted. No public release is authorized.


## M18 — plan revision and owner scope decisions (2026-12-16)

M17 is delivered to `main` and hosted CI is green on the main branch base. The M18 phase plan is
frozen at [briefs/M18-plan.md](briefs/M18-plan.md) on base
`c1dfceae6287a70bdca255b7cdfdf59943b6e93f` on branch `codex/m18-release-candidate`. The
coordinator designated at authorization owns the briefs, the independent acceptance and the
Git delivery; the sole product implementer, when implementation is authorized, is
`river/deepseek-ai/DeepSeek-V4.1-Flash-1214` with `thinking: max` dispatched as a Pi subagent
(owner instruction, 2026-12-16).

Hosted CI on this base is green: [run 49803511303](https://github.com/Hazem-Samak/agent-lens/actions/runs/49803511303)
attempt 2, both jobs successful. Attempt 1 failed only because GitHub could not allocate macOS
runners — neither job started, and no code failure was demonstrated.

After readiness checks, seven phases run sequentially on one branch — A optimized standalone build, B everyday installation
on a clean account, C1 catalogue and read-only checks, C2 operation safety, D native workflow,
accessibility and startup performance, E user documentation, notices and dependency inventory, F
combined acceptance and delivery. The M16 timing miss (300 ms saved-summary draw) and the M16
native menu-wording gap are M18 obligations, not deferred history. The M17 leftovers (a real disk
flush failure never forced, and a quit during the short filesystem change not joined by the window
termination gate) are carried into the acceptance record as known limits. No product change, no
branch, no PR, no merge and no release are authorized by this note.

**Review history.** [GLM 5.3](walkthroughs/M18-plan-review-glm53.md) requested changes to evidence binding, instrumentation and CLI eligibility. [Gemini 4 Hydrogen](walkthroughs/M18-plan-review-gemini4hydrogen.md) requested rework, including restoration of the D and E acceptance text, cask coverage and isolation. [Grok 4.7](walkthroughs/M18-plan-review-grok47.md) requested changes including separate clean-account and controlled fixture launches and a fresh release rebuild. Their records describe earlier revisions.

**Astra’s revision.** Require preflight, separate C1 and C2 matrices, seven tool-manager pairs and 14 successful operation lifecycles. Bind results to source and bundle manifests, repeat relocation on the final build and distinguish manager and script traffic from app requests. Compare each clipboard result to its own expected path and apply the strict sub-300 ms target. Record actual first-open behavior and treat an indexing timeout as unverified Spotlight coverage with Finder evidence required. The owner authorized plan delivery only. Implementation remains pending.

## D-026 — M18 release candidate is Apple Silicon (arm64) only

**Status:** settled 2026-12-16 (owner decision, M18 planning).
**Source:** [roadmap](ROADMAP.md#m18--release-candidate-and-everyday-installation) — "Do not
claim Intel support from an arm64-only run"; owner questionnaire 2026-12-16; the measured host is
arm64 (Apple M4).

The M18 release candidate targets Apple Silicon only. M18 builds no universal binary and makes no
Intel or x86_64 claim in any user-facing document. The support statement reads as **Apple Silicon
(arm64) only; Intel/x86_64 unsupported**, and the architecture line in the documentation is a
measured statement about what was exercised, not a preference. A universal build, if the owner
later wants one, is new work with its own evidence requirement: an x86_64 slice cannot be claimed
from an arm64-only run, so it needs either native Intel hardware or an explicit, labelled
limitation — the same honesty rule the roadmap already applies to macOS versions.

This ruling narrows scope; it removes no gate. The roadmap still requires that every advertised
capability is measured on the candidate, and the arm64-only statement is itself an advertised
capability that phase E must state and phase F must list.

## D-027 — macOS 14 is declared as the minimum but not exercised in M18

**Status:** settled 2026-12-16 (owner decision, M18 planning).
**Source:** [roadmap](ROADMAP.md#m18--release-candidate-and-everyday-installation) — "Exercise
macOS 14 and other supported versions/architectures actually distributed"; `Package.swift`
declares `.macOS(.v14)`; owner questionnaire 2026-12-16; the only available machine runs macOS 27.3
(Darwin 27.3.0, arm64).

`Package.swift` keeps its `.macOS(.v14)` floor, so macOS 14 remains the declared minimum
supported version. No macOS 14 machine or VM is available, so M18 cannot exercise it and does not
claim to. The user-facing support statement must read as **minimum macOS 14; verified on macOS 27.3
(arm64)**, and the acceptance record must list the macOS 14 verification as an open, disclosed
limitation that moves to M19. No document may imply that macOS 14 was tested.

The roadmap acceptance for M18 — "no hidden unchecked gate remains" — is therefore read as: every
gate that M18 can run is closed, and the one gate that cannot run is named, owned and carried
forward rather than dropped. Phase F lists it explicitly. Silently narrowing the claim, dropping
the macOS 14 sentence, or describing macOS 14 as verified would each violate this ruling.
