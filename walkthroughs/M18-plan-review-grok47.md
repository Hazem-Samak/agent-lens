# M18 plan review — Grok 4.7, high effort

**Artifact reviewed:** [briefs/M18-plan.md](../briefs/M18-plan.md) (M18 — Release candidate and everyday installation), working-tree state on 2026-12-16, base commit `c1dfceae6287a70bdca255b7cdfdf59943b6e93f`.

**Reviewer:** `grok-4.7` (Grok 4.7), `reasoning_effort: high`, through the Grok Build local CLI provider (driverKind `acpRegistry`), dispatched as an independent read-only reviewer through T3 Code orchestration. This is the third review of the plan; the first was GLM 5.3 (River) at maximum effort through Pi and the second Gemini 4 Hydrogen at extra-high effort through Antigravity, both recorded in this folder.

**Verdict:** **APPROVE WITH CHANGES** — one blocker, four major findings, three minor findings, one nit.

---

## 1. Findings

### Blocker

**Phase B's no-account fallback cannot be the Finder/Spotlight journey.** briefs/M18-plan.md line 85, against line 83 and the stop list at line 149.

The roadmap journey is a separate macOS account. The fallback says that if the owner cannot provide one, "the same journey" still runs from Finder and Spotlight under a disposable `HOME` and a sandbox profile. Finder, Spotlight, and `open` start the app through Launch Services, which does not take the shell's `HOME`, `CFFIXED_USER_HOME`, `ZDOTDIR`, `TMPDIR`, or `PATH`. M12 already had to launch `Contents/MacOS/AgentLensApp` directly so a synthetic environment would stick (walkthroughs/M12-F-measurement.md lines 13–16). A literal fallback either writes the owner's preferences and scans the owner's tools, or records a direct launch as Finder/Spotlight. Creating the account needs an admin right, which line 149 says must stop the phase. The fallback is the path that avoids that stop.

**Correction:** Keep the separate account as the only acceptance for copy, Finder, Spotlight, quit, and relaunch. If that account is missing, stop for the owner. State that the disposable-PATH operation is a second launch of the bundle executable under `sandbox-exec` with the disposable environment, recorded as a stated difference, and that it is not the Finder launch.

### Major

**Phase F never rebuilds the release candidate it claims to close.** Lines 57, 59, and 141.

The phases table requires packaging in both configurations. The F command list builds only `--configuration debug` and checks `AgentLensApp-debug.app`. Hosted CI does the same (.github/workflows/ci.yml lines 576–595). The re-run sentence covers B, C, D, and E, and omits A. Line 59 says F never closes on a superseded binary. Line 141 re-runs earlier gates only "whenever a product change … could affect them." A later product edit can leave the release `.app` from A in place while debug CI is green.

**Correction:** F always rebuilds `--configuration release` into a fresh scratch root and reruns the 18 packaging checks on that app. Any product-source commit after A, B, C, or D invalidates that phase's runtime evidence; "could affect" is not a reason to keep it.

**Phase E requires a privacy sentence the safety decision contradicts.** Lines 45 and 127.

Line 45 says the read-only latest checks go to the network, and that the privacy note describes what is stored on disk. Line 127 tells the writer to state "what it never sends anywhere." That sentence, followed literally, publishes a false privacy claim and F will accept it because E asked for it. The restored E paragraph also dropped the latest-check exception and any mention of no App Sandbox.

**Correction:** Require the note to name the on-disk files, state that telemetry, upload, and crash reporting are absent, and state that the only network use is the existing read-only latest check.

**Line 43 still orders a withdrawal that phase C and the test both forbid.** Lines 43, 97–103.

Gemini's fix updated C's `DONE WHEN` and the latest-check stop. The product decision still says a capability without fresh evidence "is withdrawn from the user-facing claim set." Tests/AgentLensCoreTests/CapabilityMatrixTests.swift lines 242–310 and 317–349 derive Update, Uninstall, and latest-check `yes:` cells from the registry. C forbids editing that registry. A worker can "withdraw" the claim in `README.md` and leave the matrix advertising it.

**Correction:** Replace line 43 with C's rule: failed re-verification of a granted operation or a latest-check cell stops the phase for an owner decision. Interim text is allowed only in the free-text known-limits cell and the README, and the `yes:` cell stays until the owner authorizes a registry change.

**Phase C and the M16 closures are not scoreable from a record.** Lines 32, 99, and 113; walkthroughs/M16-acceptance.md lines 51 and 61.

Line 99 attaches preview, confirm, cancel, receipt, and reconciliation to the whole operation list, including read-only latest checks, which have no confirm/cancel lifecycle. "Homebrew formula Update/Uninstall" is one class, while uv names both granted tools. Formula grants exist for hermes, aider, and goose (DefaultDetectors.json lines 150, 174, and 195). Goose can be skipped. "Fresh evidence" for a matrix row is undefined, so the existing matrix unit test can stand in for a release-app run. The menu walk records "the observed wording" and does not require the M16 fixture whose corrected rendering is "0 updates." "Several samples" compared with 300 ms does not say that one sample over 300 ms is a miss. M16's rule was that three of six misses failed the target, with no sample discarded and the endpoint unchanged.

**Correction:** Give latest checks their own evidence: a disposable offline or live probe whose result matches the matrix cell. Require one disposable Update and Uninstall lifecycle per granted tool, including goose. Define a matrix-row pass as a release-candidate transcript, not `CapabilityMatrixTests`. Require the menu walk on the fixture M16 says should render "0 updates," and require every saved-summary sample to be ≤300 ms or the miss disclosed in M16's terms. Fix the sample count at three on this machine.

### Minor

**"PATH is unchanged" still fights the operation substitution.** Lines 53 and 85. The brief adds the disposable-PATH fixture and then, in the next sentence, forbids a PATH change. The phases table still says the journey uses no special environment. **Correction:** Limit "PATH is unchanged" to the clean account's login PATH and shell files. Point the table at the two recorded substitutions.

**F's gate list will fail or under-count on this machine as written.** Lines 14 and 141. Command Line Tools `swift test` fails before any test until the plugin-path rerun in docs/CONTRIBUTING.md lines 184–192. F says no failure. Accessor 39 is a local file count; `ci.yml` has no accessor floor (floors are Core 875, AppSupport 311, total 1186, guard fixtures 21, packaging 18, isolation 1). A's "serial Swift suite" omits `env -u` and `--no-parallel`. F's suite command also omits the disposable `HOME`, `ZDOTDIR`, and `TMPDIR` in CONTRIBUTING line 180. **Correction:** Quote the workaround and require both transcripts. Call accessor 39 a local count. Paste the full isolated commands into A.

**Two documentation gaps remain.** Line 113 omits the large-text check M12-F already treated as part of accessibility and left partial. Line 127 says "System Settings → Open Anyway" and skips Privacy & Security. The header commits "this frozen plan" and does not name the dirty companions `ROADMAP.md`, `DECISIONS.md`, `HANDOFF.md`, and `briefs/README.md`. **Correction:** Add the large-text check or list it as a carried limitation. Use the full Settings path. Commit the four companion edits with the plan.

### Nit

**The protected-root sentence is still short of the code.** Line 71. scripts/build-dev-app.py lines 333–363 also rejects exact `/`, `$HOME`, `/tmp`, `/var`, and `/private/tmp`, plus `/etc`, `/dev`, and `/cores`. **Correction:** Point at `validate_scratch_root` instead of paraphrasing the set.

## 2. Fix audit

| Finding | Status | Reasoning |
|---|---|---|
| GLM B1 | partially | SHA binding and a re-run rule exist; F never rebuilds release, omits A, and "could affect" weakens the superseded-binary rule. |
| GLM M1 | applied correctly | Phase D authorizes the disposable release source copy, lists the diff, labels the figure, and assigns the run to the orchestrator. |
| GLM M2 | partially | C stops for the owner; line 43 still orders a withdrawal the registry test will reject. |
| GLM M3 | applied correctly | Clean-account guidance and the disposable-PATH link are both declared as correct outcomes. |
| GLM m1 | applied correctly | F lists the CONTRIBUTING gates plus `git diff --check`. |
| GLM m2 | applied correctly | E separates a local unsigned copy from a quarantined download. |
| GLM m3 | applied correctly | Spotlight wait, Finder fallback, and the C1/C2 split are present. |
| GLM n1 | applied correctly | The header creates the branch from the base and commits the plan with it. |
| GLM n2 | applied correctly | The scratch root is absolute and outside the repo and the invoking home. |
| Gemini E truncation | introduced a problem | The paragraph is whole again; "never sends anywhere" contradicts the latest-check exception. |
| Gemini D truncation | applied correctly | `ACCEPTANCE` is labeled and covers workflow, keyboard, VoiceOver, appearance, narrow window, and the menu walk. |
| Gemini cask operations | applied correctly | C names cask Update/Uninstall, companion-app disclosure, and both refusals. |
| Gemini B PATH vs operation | partially | The fixture substitution is present; the next sentence still says PATH is unchanged. |
| Gemini home/env isolation | partially | The four variables and the `env -u` commands are named; Finder will not apply them, and F's suite omits disposable HOME. |
| Gemini DONE WHEN / latest-check | partially | Line 103 and the latest-check stop match; line 43 does not. |
| Gemini floors / source copy / D-027 exception | partially | Release source copy, upward-only ratchet, and the D-027-only exception are in. Accessor 39 is grouped with CI floors, and line 141 reopens a softer skip. |
| Gemini A transcripts and regression | partially | Both transcripts are required; the regression suite is not the real `env -u` command. |
| Gemini M16 ranges | applied correctly | Debug 257.8–316.9 ms and optimized 290.9–305.4 ms are both in the table. |
| Gemini header link and builder text | applied correctly | Links use `../walkthroughs/`; the error is described as the resolved path. |
| Gemini uncommitted companions | not applied | `ROADMAP.md`, `DECISIONS.md`, `HANDOFF.md`, and `briefs/README.md` are still modified and unnamed in the header. |

## 3. Requirement coverage

| Roadmap M18 requirement | Phase | Acceptance criterion | Covered |
|---|---|---|---|
| Clean CI | F | Both jobs green at the final SHA | yes |
| Relocation / absence of repository | A | Denial profile, no `AGENT_LENS_*`, string scan | partial |
| Packaging | A, F | 18 checks in both configurations | partial |
| Warnings fixed, not masked | A | Fix or list; no suppression | yes |
| Operation safety | C | Disposable lifecycles, receipts, byte comparison | partial |
| Catalogue / capability | C | Every matrix row has fresh candidate evidence or an owner stop | partial |
| Accessibility | D | VoiceOver, keyboard, appearance, narrow window | partial |
| macOS 14 and architectures, honestly | Header, E, F | Arm64 only; macOS 14 declared and carried to M19 | yes |
| Instructions, screenshots, troubleshooting | E | Docs, real screenshots, commands run as written | yes |
| Privacy / safety docs | E | On-disk storage and network behavior | partial |
| Contributor guide | E | Registry and fixtures; invitations still closed | yes |
| License, notices, dependency inventory | E | MIT notice; zero external packages | yes |
| Native workflow including M8/M12 keyboard | D | Tab, Space, byte-equal SHA, exact Finder selection | yes |
| Clean-account journey and optional CLI | B | Copy, Finder/Spotlight, scan, operation, relaunch, two CLI outcomes | partial |
| No hidden unchecked gate | C, F | Evidence table bound to the candidate commit | partial |
| M16/M17 carried limitations | Table, D, E, F | Remeasure, menu walk, M17 leftovers in the record and troubleshooting | partial |

## 4. Verdict

**APPROVE WITH CHANGES**

Do not dispatch until phase B's fallback is rewritten. As written, the authorized substitute for a clean account is a Finder/Spotlight launch that cannot see a disposable home, so the run that is most likely to happen mutates the owner's account or records a false journey. The release rebuild in F is the next edit, because the milestone can otherwise close on a debug CI run and a stale release binary.

## 5. Commands I ran

```text
git rev-parse HEAD && git branch --show-current && git status --short && sw_vers && uname -m && swift --version
```

```text
c1dfceae6287a70bdca255b7cdfdf59943b6e93f
main
 M DECISIONS.md
 M HANDOFF.md
 M ROADMAP.md
 M briefs/README.md
?? briefs/M18-plan.md
?? walkthroughs/M18-plan-review-gemini4hydrogen.md
?? walkthroughs/M18-plan-review-glm53.md
ProductName:		macOS
ProductVersion:		27.3
BuildVersion:		26C62
arm64
swift-driver version: 1.168.6 Apple Swift version 6.4.4 (swiftlang-6.4.4.3.6 clang-2100.5.3.3)
Target: arm64-apple-macosx27.3.0
```

```text
rg -n '"floor"|total_floor|combined_total_floor' .github/workflows/ci.yml
201:              "guard-fixtures": {"kind": "unittest", "floor": 21},
206:                  "targets": [{"label": "isolation", "floor": 1}],
213:                      {"label": "Core", "floor": 875},
214:                      {"label": "AppSupport", "floor": 311},
216:              "total_floor": 1186,
217:              "combined_total_floor": 1186,
227:              "packaging": {"kind": "unittest", "floor": 18},

rg -n '^  [a-z].*:$' .github/workflows/ci.yml
31:  macos:
750:  python-acceptance:

rg -c 'def test_' Tests/Packaging/test_dev_app_bundle.py Tests/Packaging/test_build_dev_app_accessor.py Tests/Packaging/test_core_ui_imports.py
Tests/Packaging/test_dev_app_bundle.py:18
Tests/Packaging/test_build_dev_app_accessor.py:39
Tests/Packaging/test_core_ui_imports.py:21

wc -l briefs/M18-plan.md
     149 briefs/M18-plan.md
```

Read in full, with no writes: briefs/M18-plan.md, both review records, ROADMAP.md M18 and sections 5–6, DECISIONS.md M18 freeze plus D-026 and D-027, the M16 and M17 plans, M16 and M17 acceptance, CONTRIBUTING.md local gates, `validate_scratch_root`, the capability matrix, `CapabilityMatrixTests.swift` cell locks, `CLILinkService.swift` eligibility (`isEligibleDestination`), Settings toggles, and the CI debug packaging step. No suite, build, install, network call, or git mutation.

---

## Orchestrator disposition

Every finding above was verified against the repository before it was landed. The blocker's factual basis was confirmed in M12's own record, which states the app was "launched directly with the synthetic environment (so the login-shell capture sees the fixture PATH)"; hosted CI was confirmed to build the debug configuration only; and the goose formula grant was confirmed in the registry.

| Finding | Landed as |
|---|---|
| Blocker — phase B fallback | The separate macOS account is now the only acceptance for the copy, the Finder launch, the Spotlight launch, the quit and the relaunch; a missing account stops the phase for the owner. The disposable-PATH operation and the link comparison are now a second, separate launch of the bundle executable under `sandbox-exec`, recorded as a stated difference and never recorded as the Finder launch. The phases table points at that substitution |
| Major — F never rebuilds release | Phase F always rebuilds `--configuration release` into a fresh scratch root and reruns the 18 packaging checks on that app, because hosted CI builds debug only; the phases table and the evidence-binding rule name it |
| Major — E privacy sentence | The safety decision and phase E now state the on-disk files, the absence of telemetry, upload, crash reporting and App Sandbox, and that the only network use is the existing read-only latest check. "What it never sends anywhere" is gone |
| Major — line 43 withdrawal | The product decision now uses phase C's rule: a failed re-verification stops the phase for an owner decision, the `yes:` cell stays until the owner authorizes a registry revision, and interim text lives only in the known-limits cell and the README |
| Major — scoreability of C and the M16 closures | Phase C now requires one Update and one Uninstall lifecycle per granted tool including goose, gives the read-only latest checks their own probe evidence, defines a matrix-row pass as a release-candidate transcript rather than the unit test, and phase D requires the menu walk on the M16 "0 updates" fixture, at least three timing samples with any sample above 300 ms disclosed as a miss, and the M12-F large-text pass completed or listed |
| Minor — PATH wording | "PATH is unchanged" is now scoped to the clean account's login PATH and shell files |
| Minor — F gate list on this machine | Phase F names the accessor 39 as a local count with no CI floor, quotes the Command Line Tools plugin-path rerun and requires both transcripts, and requires the disposable HOME, ZDOTDIR and TMPDIR with CFFIXED_USER_HOME unset; phase A pastes the full isolated commands |
| Minor — documentation gaps | Phase D adds the large-text requirement, phase E uses System Settings → Privacy & Security → Open Anyway, and the header names the four companion status edits that ship with the frozen plan |
| Nit — protected roots | Phase A now points at the builder's `validate_scratch_root` and its broad roots and protected subtrees instead of paraphrasing the set |
| Uncommitted companions | Still open by the owner's decision: no commit has been made |
