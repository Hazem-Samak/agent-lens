# M18 plan review — Gemini 4 Hydrogen, extra-high effort

**Artifact reviewed:** [briefs/M18-plan.md](../briefs/M18-plan.md) (M18 — Release candidate and everyday installation), working-tree state on 2026-12-16, base commit `c1dfceae6287a70bdca255b7cdfdf59943b6e93f`.

**Reviewer:** `gemini-4-hydrogen` (Gemini 4 Hydrogen), `thought_level: xhigh`, through the Antigravity provider (driverKind `antigravity`), dispatched as an independent read-only reviewer through T3 Code orchestration. This is the second review of the plan; the first was GLM 5.3 (River) at maximum effort, recorded in [M18-plan-review-glm53.md](M18-plan-review-glm53.md).

**Verdict:** **REWORK** — two blockers, four major findings, three minor findings, one nit.

## Important note on the two blockers

Both blockers report a truncated phase D acceptance block and a truncated phase E acceptance block. Those truncations were **introduced by the orchestrator while landing the first reviewer's fixes** — a line-replacement edit silently replaced two whole paragraphs. The orchestrator's own structural self-check found them, and both paragraphs were restored in full before this review's result was read.

The Gemini reviewer therefore inspected a snapshot that still contained the damage, and its REWORK verdict is, in its primary cause, a correct report of a defect the orchestrator had already repaired. Every finding below was still verified against the repository and against the repaired plan before anything was landed. The review's other findings — the missing Homebrew cask operations, the phase B PATH contradiction, the missing test-environment isolation, the `DONE WHEN` contradiction and the `latest-check` lock — are new, valid, and are landed.

---

## 1. Findings

### Blocker

- **Phase E `ACCEPTANCE` is truncated mid-sentence, dropping nearly all M18 doc gates.**
  Where: briefs/M18-plan.md:127 (Phase E `ACCEPTANCE`).
  Why: Landing `m2` left line 127 ending at `Open Anyway;`. It omits D-026 (`Apple Silicon (arm64) only; Intel/x86_64 unsupported`), D-027 (`minimum macOS 14; verified on macOS 27.3 (arm64)` with macOS 14 carried to M19), installation/usage instructions, screenshots, troubleshooting (including the M17 limits required by line 34), privacy/safety docs (on-disk files, no telemetry, read-only latest checks, no App Sandbox), contributor guide sync, MIT license/notices, zero-dependency inventory (Package.swift), and verifying every documented command on the candidate.
  Correction: Restore the full Phase E `ACCEPTANCE` list matching line 56, D-026/D-027 exact phrasing, `System Settings → Privacy & Security → Open Anyway`, M17 troubleshooting disclosures, and reconciling the plugin flags in README.md:339-341 and docs/CONTRIBUTING.md:189-191.

- **Phase D lacks an `ACCEPTANCE` heading and omits all non-timing acceptance criteria.**
  Where: briefs/M18-plan.md:111-113 (Phase D).
  Why: Line 113 begins `Startup is measured...` with no `**ACCEPTANCE.**` label and omits concrete pass criteria for the complete native workflow rerun, the M8/M12 keyboard-only Copy/Reveal check, VoiceOver/large-text/narrow-window/appearance checks, and the M16 `"0 updates"` native status-item menu walk (line 33). Only timing is gated.
  Correction: Add `**ACCEPTANCE.**` before line 113 and state explicit criteria for the full native workflow, M8/M12 keyboard Copy/Reveal, VoiceOver/layout/appearance, and the `"0 updates"` menu walk ahead of the timing requirement.

### Major

- **Phase C omits Homebrew cask Update/Uninstall from operation-safety revalidation.**
  Where: briefs/M18-plan.md:99 (Phase C `ACCEPTANCE`).
  Why: Line 99 lists npm, Homebrew formula, and uv tool operations, omitting **Homebrew cask Update/Uninstall**. DefaultDetectors.json:216 grants `kiro-cli` `homebrewCaskUpdate`/`homebrewCaskUninstall`, and docs/capability-matrix.md:78 and README.md:115-140 advertise cask operations (including whole-cask companion-app disclosure and app-artifact/uninstall-stanza refusals).
  Correction: Add Homebrew cask Update/Uninstall (plus whole-cask disclosure and stanza/app-artifact refusals) to Phase C `ACCEPTANCE`.

- **Phase B requires a disposable supported operation while forbidding `PATH` or shell changes.**
  Where: briefs/M18-plan.md:85 (Phase B `ACCEPTANCE`).
  Why: On a clean macOS account with `no shell startup file is edited, and PATH is unchanged`, default `PATH` (`/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin`) contains no user-writable package manager or prefix, and real `/opt/homebrew` is off-limits. Requiring an in-app disposable Update/Uninstall without an authorized fixture substitution contradicts `PATH is unchanged`.
  Correction: Specify how a disposable fixture manager/prefix is provided without modifying real installations, or extend `M3`'s controlled disposable-PATH fixture substitution (recorded as a stated difference) to the clean-account operation check.

- **Phase A GUI launch and Phase F Swift test gate omit mandatory home/env isolation.**
  Where: briefs/M18-plan.md:71 (Phase A) and briefs/M18-plan.md:141 (Phase F).
  Why: Phase A starts the relocated release app blocking only repository and build-tree reads, omitting disposable `HOME`/`CFFIXED_USER_HOME`/`TMPDIR` (which mutates the owner's real caches/preferences and scans real tools). Phase F omits `env -u AGENT_LENS_TEST_SCRATCH -u AGENT_LENS_TEST_PRODUCTS -u CFFIXED_USER_HOME` and `--no-parallel` (required by docs/CONTRIBUTING.md:168 after M17 proved a set `CFFIXED_USER_HOME` breaks cache sandbox isolation).
  Correction: Require disposable `HOME`/`CFFIXED_USER_HOME`/`ZDOTDIR`/`TMPDIR` (or home denials) for Phase A's GUI launch, and specify `env -u AGENT_LENS_TEST_SCRATCH -u AGENT_LENS_TEST_PRODUCTS -u CFFIXED_USER_HOME swift test --no-parallel`, `swift build`, and `git diff --check` in Phase F.

- **Phase C `DONE WHEN` contradicts `M2`, and `latest-check` cells share the same test lock.**
  Where: briefs/M18-plan.md:43, :97, :99, :103.
  Why: Lines 97/99 stop Phase C when a granted operation fails, yet line 103 still demands `evidence or a withdrawal` and line 43 demands withdrawal. Further, `latestCheckProblems` (Tests/AgentLensCoreTests/CapabilityMatrixTests.swift:317-374) enforces `latest-check` `yes:` segments from DefaultDetectors.json `packages`, so failed `latest-check` claims cannot be rewritten either without an owner-authorized registry edit.
  Correction: Update lines 43 and 103 to match the owner-stop rule and apply it to failed `latest-check` claims too.

### Minor

- **Phase D timing wording, Phase F floor allow-list, and line 59 opt-out loophole.**
  Where: briefs/M18-plan.md:59, :109, :137, :141.
  Why: Line 109 says `disposable copy of the release candidate` (cannot instrument a compiled `.app`; must be a disposable *source* copy built with `--configuration release`); line 141 permits ratcheting CI floors upward without listing .github/workflows/ci.yml in F `FILES` (line 137) or naming current floors (`875`/`311`/`1,186`/`21`/`39`/`18`/`1`); line 59's `any evidence that cannot be re-measured is disclosed` weakens strict re-measurement after late code edits.
  Correction: Clarify D's disposable source copy, allow `.github/workflows/ci.yml` floor-ratchet edits in F with exact current floors, and narrow line 59's disclosure exception to declared OS/hardware gaps (D-027).

- **Phase A omits debug transcripts in `EVIDENCE` and regression gates if A edits code.**
  Where: briefs/M18-plan.md:71-73.
  Why: Line 71 checks both release and debug builds and lets A edit `build-dev-app.py`, `Package.swift`, and product code, yet line 73 asks only for "both commands" and A omits `test_build_dev_app_accessor.py`, import guards, and `swift test` before B starts.
  Correction: Require release and debug transcripts in A `EVIDENCE`, plus running accessor, import-guard, and serial Swift tests in A whenever A edits code/builder/manifest.

- **Carried-limitations table misstates M16's build types and timing range.**
  Where: briefs/M18-plan.md:32, :35.
  Why: Line 35 calls M16 timing figures "debug builds," whereas walkthroughs/M16-acceptance.md:51 already measured both debug (`257.8–316.9 ms`) and optimized (`290.9–305.4 ms`, 2/3 >300 ms) builds; line 32 pairs "3 of 6 samples" with only the debug range.
  Correction: List both M16-E ranges and restrict the "debug-only" note to M16's menu walk and M17's native journey.

### Nit

- **Broken header link, overstated builder check, and uncommitted freeze files.**
  Where: briefs/M18-plan.md:3, :71.
  Why: Line 3 links `walkthroughs/M18-plan-review-glm53.md` without `../`; scripts/build-dev-app.py:328-373 allows `$HOME` subtrees outside `Library`/`Applications`/`.Trash` and prints only `{resolved}` rather than enumerating protected roots; four freeze-updated docs sit dirty in `git status`.
  Correction: Fix link to `../walkthroughs/M18-plan-review-glm53.md`, tighten line 71's parenthetical, and commit the accompanying freeze files when branching.

## 2. Fix audit

| Item | Status | Reasoning |
|---|---|---|
| B1 | partially | Added line 59 and F reruns, but line 59's "cannot be re-measured" opt-out weakens strict binding and F omits re-verifying E docs/commands. |
| M1 | partially | Authorized M16 method in D `FILES`/table, but omitted D's `**ACCEPTANCE.**` heading and non-timing criteria and misnamed the source copy. |
| M2 | partially | Added owner-stop rule in C `DO NOT TOUCH`/`ACCEPTANCE`, but C `DONE WHEN` still says "or a withdrawal" and `latest-check` has the same test lock. |
| M3 | applied correctly | Both clean-account `noSafeDirectory` guidance and disposable-PATH link/comparison fixture are clearly declared in B `ACCEPTANCE`. |
| m1 | applied correctly | `Tests/Packaging/test_build_dev_app_accessor.py (39 checks)` is in F's local gate list. |
| m2 | introduced a problem | Distinguished local vs downloaded unsigned copies in E `ACCEPTANCE`, but truncated the rest of E `ACCEPTANCE` at `Open Anyway;`. |
| m3 | applied correctly | Bounded Spotlight wait with Finder fallback is in B, and C1/C2 split option is in C. |
| n1 | applied correctly | Header specifies creating `codex/m18-release-candidate` from base and committing the frozen plan with it. |
| n2 | partially | Requires temp root outside repo and invoking home, but inaccurately states `build-dev-app.py` rejects all home subtrees and names protected roots. |
| n3 | applied correctly | Verified `/usr/local/bin` is group-writable/non-user-owned on a clean account (CLILinkService.swift:1923-1930) and omitted the imprecise claim. |

## 3. Requirement coverage

| Roadmap M18 requirement | Phase(s) | Acceptance criterion | Covered |
|---|---|---|---|
| Clean CI | F | Hosted CI passes at exact final SHA, both jobs | yes |
| Relocation / absence-of-repository | A | Relocated release app starts under repo+build denial; no `AGENT_LENS_*`; clean string scan | partial |
| Packaging | A, F | 18 bundle checks in release + debug; 39 accessor checks in F | yes |
| Warnings fixed, not masked | A | No release-warning suppression; fixed or listed | yes |
| Operation-safety | C | Disposable npm, formula, uv lifecycles + receipts | partial (casks omitted) |
| Catalogue / capability | C | Every matrix row re-verified or stopped for owner revision | partial (`DONE WHEN` / `latest-check`) |
| Accessibility | D | VoiceOver, keyboard, narrow, appearance | no (omitted from D acceptance) |
| macOS 14 / architectures honestly | Header, E, F | D-026 arm64-only; D-027 macOS 14 → M19 | partial (truncated in E) |
| User instructions, screenshots, troubleshooting | E | Docs + screenshots + command transcripts | no (truncated in E) |
| Privacy / safety docs | E | On-disk storage + read-only latest checks | no (truncated in E) |
| Contributor guide | E | Registry/fixture guide aligned | no (truncated in E) |
| License, notices, dependency inventory | E | MIT confirmed; zero external deps | no (truncated in E) |
| Native workflow incl. M8/M12 keyboard | D | Complete workflow + M8/M12 keyboard Copy/Reveal | no (omitted from D acceptance) |
| Clean-account journey incl. optional CLI | B | Applications copy, launch, scan, operation, quit/relaunch, dual CLI outcomes | partial (`PATH` vs operation conflict) |
| Every capability evidenced; no hidden gate | C, F | Evidence table + limitations + SHA binding | partial (line 59 opt-out) |
| M16/M17 carried limitations | D, E, F | 300 ms remeasure, `"0 updates"` menu walk, M17 limits | partial (menu walk/M17 docs missing in D/E) |

## 4. Verdict

**REWORK.**

The single most important fix first is restoring the truncated/missing `ACCEPTANCE` blocks in **Phase D** and **Phase E** (briefs/M18-plan.md:111-128) before committing or dispatching anything — as written, Phase E ends mid-sentence at `Open Anyway;` and Phase D lacks an `ACCEPTANCE` label and drops native workflow, M8/M12 keyboard, VoiceOver, and M16 menu-walk criteria.

## 5. Commands I ran

```sh
git status --short && git branch -a && sw_vers && uname -m && swift --version && grep -c "def test_" Tests/Packaging/test_dev_app_bundle.py Tests/Packaging/test_build_dev_app_accessor.py Tests/Packaging/test_core_ui_imports.py && ls -ld /usr/local/bin /Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing/libTestingMacros.dylib
```

```text
 M DECISIONS.md
 M HANDOFF.md
 M ROADMAP.md
 M briefs/README.md
?? briefs/M18-plan.md
?? walkthroughs/M18-plan-review-glm53.md
* main
  remotes/origin/HEAD -> origin/main
  remotes/origin/main
ProductName:	macOS
ProductVersion:	27.3
BuildVersion:	26C62
arm64
swift-driver version: 1.168.6 Apple Swift version 6.4.4 (swiftlang-6.4.4.3.6 clang-2100.5.3.3)
Target: arm64-apple-macosx27.3.0
Tests/Packaging/test_dev_app_bundle.py:18
Tests/Packaging/test_build_dev_app_accessor.py:39
Tests/Packaging/test_core_ui_imports.py:21
-rwxr-xr-x  1 root  wheel  751024 Nov 18 05:29 /Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing/libTestingMacros.dylib
drwxr-xr-x  4 corvette  admin     128 Nov  8 19:20 /usr/local/bin
```

```sh
git show --stat c1dfcea && git log -n 6 --oneline
```

```text
commit c1dfceae6287a70bdca255b7cdfdf59943b6e93f (HEAD -> main, origin/main, origin/HEAD)
Author: Hazem-Samak <hazemsamak101@gmail.com>
Date:   Wed Dec 16 15:05:37 2026 +0200

    Start saved inventory reads earlier and record M17 delivery

c1dfcea (HEAD -> main, origin/main, origin/HEAD) Start saved inventory reads earlier and record M17 delivery
5c87281 Merge pull request #8 from Hazem-Samak/codex/m17-bundled-cli
f0f9b1e Isolate packaging fixtures from the runner home and verify Bash and zsh PATHs
a5734f1 Avoid shadowing the refusal helper in hosted Swift Testing macros
98f8162 Raise M17 CI minimums and document Terminal linking and acceptance
82b0b49 Expose explicit Terminal link controls and recovery guidance in Settings
```

Also inspected read-only via file reads/grep: briefs/M18-plan.md, walkthroughs/M18-plan-review-glm53.md, ROADMAP.md, DECISIONS.md, .github/workflows/ci.yml, docs/CONTRIBUTING.md, docs/capability-matrix.md, README.md, Package.swift, scripts/build-dev-app.py, Sources/AgentLensCore/Detectors/DefaultDetectors.json, Sources/AgentLensAppSupport/CLILinkService.swift, Tests/AgentLensCoreTests/CapabilityMatrixTests.swift, Tests/Packaging/test_dev_app_bundle.py, walkthroughs/M16-acceptance.md, and walkthroughs/M17-acceptance.md. No files were modified.

---

## Orchestrator disposition

| Finding | Landed as |
|---|---|
| Blocker 1 — truncated phase E acceptance | Already repaired before this result was read; the full paragraph is restored and the documentation gates are all present again |
| Blocker 2 — missing phase D acceptance | Already repaired before this result was read; the full paragraph with the native workflow, M8/M12 keyboard, VoiceOver, layout and menu-walk criteria is restored |
| Major — Homebrew cask operations omitted | Phase C `ACCEPTANCE` now revalidates Homebrew cask Update/Uninstall, including the whole-cask companion-app disclosure and the app-artifact and uninstall-stanza refusals |
| Major — phase B operation versus PATH | The disposable operation now runs against a disposable fixture manager and prefix inside the controlled disposable-PATH environment, recorded as a stated difference |
| Major — missing home/env isolation | Phase A requires a disposable `HOME`, `CFFIXED_USER_HOME`, `ZDOTDIR` and `TMPDIR` for the relocated GUI launch; phase F names the exact `env -u` commands from docs/CONTRIBUTING.md plus `git diff --check` |
| Major — `DONE WHEN` contradiction and the latest-check lock | Phase C `DONE WHEN` now requires fresh evidence and a recorded owner decision, never a quiet withdrawal; a failed latest-check claim is treated exactly like a failed grant because the matrix test derives those cells from the registry |
| Minor — timing wording, floor allow-list, line 59 opt-out | Phase D names a disposable *source* copy built with `--configuration release`; phase F allows `.github/workflows/ci.yml` only to ratchet floors upward and names the current floors; the evidence-binding exception is narrowed to the owner-declared D-027 gap |
| Minor — phase A evidence and regression gates | Phase A `EVIDENCE` now requires both release and debug transcripts, and A runs the accessor suite, both import guards and the serial Swift suite whenever it edits code, the builder or the manifest |
| Minor — M16 build types and timing range | The carried-limitations table now lists the debug range 257.8–316.9 ms and the optimized range 290.9–305.4 ms, and the debug-only note is limited to the M16 menu walk and the M17 native journey |
| Nit — broken link, overstated builder check | The header links use `../walkthroughs/`; phase A describes the builder's actual protected roots instead of claiming it enumerates them |
| Nit — uncommitted freeze files | Still open by the owner's decision: no commit has been made |

Verified after the rewrite: all six phases carry all six brief parts, the acceptance paragraphs run 1,133–1,686 characters, and a phrase-level audit across nine sections passes.
