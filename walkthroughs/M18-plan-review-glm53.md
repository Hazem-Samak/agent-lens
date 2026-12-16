# M18 plan review — GLM 5.3 (River), maximum effort

**Artifact reviewed:** [briefs/M18-plan.md](../briefs/M18-plan.md) (M18 — Release candidate and everyday installation), uncommitted working-tree state on 2026-12-16, base commit `c1dfceae6287a70bdca255b7cdfdf59943b6e93f`.

**Reviewer:** `river/GLM-5.3` (GLM 5.3 (River)), `thinking: max`, through the Pi provider (driverKind `pi`), dispatched as an independent read-only reviewer through T3 Code orchestration.

**Verdict:** **APPROVE WITH CHANGES** — one blocker, three major findings, three minor findings, two nits. Every finding was landed in the frozen plan by the orchestrator.

The reviewer's own words follow, preserved as the record.

---

## 1. Findings

### Blocker

**B1 — Phase evidence is never bound to the final candidate.** `briefs/M18-plan.md`, "Phases" table and section F ACCEPTANCE. Phase D explicitly anticipates product changes ("accessibility and menu wording fixes return as revision briefs"), and C allows "product source only when a genuine defect is found." But F re-runs only the Swift suite, guards, packaging and hosted CI — never the B clean-account journey, the C capability/operation evidence, or the D native workflow on the final candidate. A menu-wording fix in D leaves B/C/D evidence measured on a superseded binary, so F's requirement-to-evidence table can close the milestone with stale gates — precisely what "no hidden unchecked gate remains" forbids. **Correction:** add a rule to F: any product-source change after a phase's acceptance invalidates that phase's runtime evidence on affected paths, and those earlier gates are re-run on the final candidate; otherwise every evidence row must name the exact candidate SHA it was measured on, with every difference disclosed in the acceptance record.

### Major

**M1 — The 300 ms remeasurement contradicts D's file allow-list.** Section D FILES ("No product source unless a defect is found") vs. the carried-limitations table ("Remeasure … with the same endpoint"). M16's endpoint — Swift app entry to first visible saved-summary draw — was measured with a test-only AppKit timing view in an instrumented disposable source copy (`walkthroughs/M16-acceptance.md`, M16-B/E); it cannot be reproduced externally. As written, a compliant worker cannot measure at all, and one who instruments has left scope. **Correction:** explicitly authorize the M16 method — a test-only timing view in a disposable copy of the release candidate, instrumentation diff listed, result labelled "instrumented release build," and name who runs it.

**M2 — "A withdrawn capability is a documentation change" is unachievable for granted operations.** Section C DO NOT TOUCH + ACCEPTANCE. `Tests/AgentLensCoreTests/CapabilityMatrixTests.swift` (lines 242–299) derives the required `yes:` segments from the registry's `acceptedOperations` and rejects any other cell when a grant exists; C protects "detector registry content, accepted-operation grants." If npm Update failed on the candidate, the claim cannot be withdrawn in `docs/capability-matrix.md` within C's allow-list. **Correction:** state that a failed re-verification of a granted operation stops the phase and returns to the owner (a grant is a D-021 owner decision; withdrawal is an owner-authorized registry revision), with interim disclosure only in the free-text `known limits` cell and README.

**M3 — B's "optional CLI link" is likely impossible on a genuinely clean account.** Section B ACCEPTANCE. On a clean macOS account the default PATH (`/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin`) contains no user-writable directory (`/usr/local/bin` doesn't exist on clean Apple Silicon systems); the M17 service never creates PATH directories, and B forbids editing startup files or changing PATH. The honest outcome is the app's no-eligible-destination guidance, not a link — but the acceptance reads as requiring a link, pushing a worker toward improvisation. **Correction:** pre-declare both outcomes: guidance as the expected clean-account result, with the link+inventory comparison exercised only in a controlled disposable-PATH fixture, recorded as a stated difference.

### Minor

**m1** — F omits `Tests/Packaging/test_build_dev_app_accessor.py` (39 checks) from the local gate list, which `docs/CONTRIBUTING.md` requires and M17-D ran. Enumerate all local gates so the closing rerun mirrors the hosted gates.
**m2** — E's unsigned-app wording must distinguish a locally built copy (no quarantine attribute; no dialog, as B will show) from a downloaded copy (quarantined; System Settings → Open Anyway). One blurred sentence would be untrue for one case.
**m3** — Spotlight launch of a freshly copied app depends on indexing; B should allow a bounded wait and name a fallback. C is also the broadest brief (14 matrix rows plus ~6 disposable operation lifecycles); be ready to split it C1/C2 if it overruns one worker.

### Nit

**n1** — The header names branch `codex/m18-release-candidate`, but the repo is on `main`, that branch doesn't exist, and the plan plus its ROADMAP/DECISIONS/briefs-README/HANDOFF references are uncommitted working-tree changes. Commit the frozen plan before dispatch so the freeze itself is history.
**n2** — A's `<fresh-absolute-temp>` should say "outside the repository and the invoking home" (M17 evidence; the builder itself rejects repo/protected roots).

## 2. Requirement coverage

| Roadmap M18 requirement | Phase | Acceptance criterion | Covered |
|---|---|---|---|
| Clean CI | F | Hosted CI green at exact final SHA, both jobs | yes |
| Relocation / absence-of-repository | A | Runs with repo+build tree denied, no `AGENT_LENS_*`, no absolute paths in bundle | yes |
| Packaging | A+F | 18 checks in debug and release | yes |
| Warnings fixed, not masked | A | No suppression flags; fixed or listed | yes |
| Operation-safety | C | Disposable npm/Homebrew/uv lifecycles, receipts, byte-comparison | yes |
| Catalogue/capability | C | Every row re-verified or withdrawn | partial (M2) |
| Accessibility | D | VoiceOver, keyboard matrix, menu walk, appearance/narrow | yes |
| macOS 14 / architectures honestly | E+F | Declared minimum; verified 27.3 arm64; macOS 14 disclosed → M19 | disclosed per D-026/D-027 |
| Instructions, screenshots, troubleshooting | E | Docs with executed documented commands | yes |
| Privacy/safety docs | E | Stored-on-disk / never-sent statements | yes |
| Contributor guide | E | Registry/fixture path; not publicly invited | yes |
| License, notices, dependency inventory | E | MIT confirmed; zero external deps | yes |
| Native workflow incl. M8/M12 keyboard | D | Full keyboard-only rerun, byte-equal + SHA | partial (M1) |
| Clean-account journey incl. optional CLI | B | End-to-end, no source/build access | partial (M3) |
| Every capability evidenced; no hidden gate | C+F | Evidence table + limitations list | partial (B1) |
| M16/M17 carried limitations | D+E+F | Timing remeasure, menu walk, M17 leftovers listed | yes |

## 3. Verdict

**APPROVE WITH CHANGES.** The plan is well-formed: phases are bounded and correctly ordered, the safety envelope is strong (disposable-only operations, immutable evidence, worker PASS never acceptance, D-014 rerun), D-026/D-027 are reflected honestly at every touchpoint, and the commands match this repo's real conventions (builder release config, 18-check packaging suite, CI floors 875/311/1186/21/18/1, plugin-path workaround, two hosted jobs). The single most important fix is **B1**: bind every phase's evidence to the exact candidate it was measured on and require affected gates to be re-run on the final candidate, otherwise "no hidden unchecked gate remains" can be claimed while B/C/D evidence belongs to a superseded binary. M1–M3 should be resolved before dispatch — each predicts a mid-phase stop the plan could resolve now.

## 4. Commands I ran

```text
$ git branch --show-current; git branch -a
main
* main
  remotes/origin/HEAD -> origin/main
  remotes/origin/main

$ git status --short
 M DECISIONS.md
 M HANDOFF.md
 M ROADMAP.md
 M briefs/README.md
?? briefs/M18-plan.md

$ git log --oneline -3
c1dfcea Start saved inventory reads earlier and record M17 delivery
5c87281 Merge pull request #8 from Hazem-Samak/codex/m17-bundled-cli
f0f9b1e Isolate packaging fixtures from the runner home and verify Bash and zsh PATHs

$ grep -n -E '"floor"|total_floor' .github/workflows/ci.yml
206:                  "targets": [{"label": "isolation", "floor": 1}],
213:                      {"label": "Core", "floor": 875},
214:                      {"label": "AppSupport", "floor": 311},
216:              "total_floor": 1186,
217:              "combined_total_floor": 1186,
227:              "packaging": {"kind": "unittest", "floor": 18},
$ grep -n -E '^(  macos:|  python-acceptance:)' .github/workflows/ci.yml
31:  macos:
750:  python-acceptance:

$ grep -n -E 'choices=|AgentLensApp-{config}' scripts/build-dev-app.py
388:        "--configuration", default="debug", choices=["debug", "release"]
509:    app_dir = scratch_root / f"AgentLensApp-{config}.app"

$ grep -c "def test" Tests/Packaging/test_dev_app_bundle.py   → 18

$ sed -n '242,244p;286,296p' Tests/AgentLensCoreTests/CapabilityMatrixTests.swift
        if declaresNPM && definition.acceptedOperations.contains(.npmUpdate) {
            segments.append(exactNpmMutationYes)
        ...
        let expected = mutationYesSegments(capability: capability, definition: definition)
        if expected.isEmpty { ... }
        guard isReasonCell(cell, prefix: "informational: ") || isReasonCell(cell, prefix: "disabled: ") else {
            ... "must be an exact 'yes: <manager> ...' only for a matching accepted operation ..."

$ sed -n '1128p' Tests/Packaging/test_dev_app_bundle.py
        self.assertNotIn(str(pathlib.Path.home()), stdout,

$ cat Package.swift   (head)
    platforms: [ .macOS(.v14) ], no 'dependencies:' key — zero external packages; ls LICENSE → exists

$ sw_vers → ProductVersion 27.3, BuildVersion 26C62
$ swift --version → Apple Swift 6.4.4 … Target: arm64-apple-macosx27.3.0
```

Also read in full: `briefs/M18-plan.md`, `ROADMAP.md` (M18 `, `5–6`), `DECISIONS.md` lines 922–981 (planning freeze, D-026, D-027), `briefs/M16-plan.md`, `briefs/M17-plan.md`, `walkthroughs/M16-acceptance.md`, `walkthroughs/M17-acceptance.md`, `docs/CONTRIBUTING.md`, `.github/workflows/ci.yml` lines 160–235. No files were written; no mutating git commands were run.

---

## Orchestrator disposition

Every finding above is landed in the frozen plan:

| Finding | Landed as |
|---|---|
| B1 | New "Evidence binding" rule in the Phases section; phase F re-runs the B, C and D runtime gates on the final candidate when a product change could affect them, and every evidence row names its candidate commit |
| M1 | Phase D FILES authorizes the M16 timing method explicitly (test-only AppKit timing view, disposable copy only, diff listed, figure labelled, orchestrator runs it); the carried-limitations row points to it |
| M2 | Phase C DO NOT TOUCH and ACCEPTANCE make a failed grant re-verification an owner decision (D-021) that stops the phase, with interim disclosure only in the free-text known-limits cell and the README |
| M3 | Phase B declares both CLI-link outcomes — no-eligible-destination guidance on a clean account, link plus inventory comparison in a controlled disposable-PATH fixture — and records the substitution as a stated difference |
| m1 | Phase F enumerates the complete local gate list including `test_build_dev_app_accessor.py` (39 checks) |
| m2 | Phase E distinguishes a locally built copy from a quarantined downloaded copy |
| m3 | Phase B allows a bounded Spotlight indexing wait with a Finder fallback; phase C may be split into C1/C2 before dispatch |
| n1 | The plan header states that the branch is created from the named base and this frozen plan is committed with it |
| n2 | Phase A states that the scratch root is absolute and outside both the repository and the invoking home |
