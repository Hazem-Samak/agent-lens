# Task briefs

Each file in this folder is a **milestone brief**, in the format defined in `AGENT_LENS_SCOPE.md` §29.11.

---

## How to use them

1. Work on **one milestone at a time, in order.** Large milestones use sequential, separately accepted phase briefs on the same milestone branch; the milestone passes only after its combined acceptance gate.
2. The **orchestrator** owns the master plan, prepares each bounded phase brief, and dispatches it to a separate implementer using the user-selected different model, provider and CLI. The orchestrator does not implement product code or quietly fix worker defects; revisions return to the implementer. Bounding a phase does not remove requirements from the milestone.
3. When the milestone is done, **the orchestrator re-runs the acceptance command itself** and observes it pass. An implementer reporting success is not sufficient (D-014).
4. Record the result in the **Milestone log** at the bottom of `DECISIONS.md`, including the T3 Code build string.
5. Only then start the next milestone.

---

## Rules that apply to every brief

| Rule | Detail |
|---|---|
| **One branch per milestone** | Not per agent, not per thread. The implementer's branch is the source of truth (D-013). |
| **Reviewers are read-only** | They inspect and report. A proposed fix returns to the implementer as a new task (D-013). |
| **Raw transcripts only** | Never accept "it works". Require the unedited terminal output. |
| **`DO NOT TOUCH` is binding** | If the implementer needs a file outside the allow-list, it must stop and ask — not proceed. |
| **Do not give the implementer the scope document** | Give it only the brief. The full document dilutes focus and wastes context (§29.10). |

---

## Model assignment per milestone

Per §29.6: **ambiguity → strongest reasoning model. Volume → fastest model.**

| Milestone | Implementer | Why |
|---|---|---|
| M0, M1 | Flash-tier is fine | Low ambiguity, mostly scaffolding |
| **M2** | **Orchestrator, or strongest reasoning model** | Diagnostic work — see below |
| M3 | Strongest reasoning model | First real integration with the machine |
| M4, M6 | Flash-tier is fine | High volume, low ambiguity |
| M5 | Strongest reasoning model | The product's differentiator |
| M7 | Flash-tier is fine | UI over a working engine |

---

## Order

| Brief | Milestone | Status |
|---|---|---|
| `M0-toolchain.md` | Toolchain | passed |
| `M1-walking-skeleton.md` | Walking skeleton | passed |
| `M2-environment-resolution.md` | Environment resolution | passed — **highest risk in the project** |
| `M3-real-detector.md` | One real detector | passed |
| `M4-detector-registry.md` | Detector schema + registry | passed |
| `M5-duplicate-path-diagnostics.md` | Duplicate / PATH diagnostics | passed |
| `M6-version-update-probing.md` | Version / update probing | passed |
| `M7-first-ui.md` | First UI | passed — technical acceptance + user visual approval 2026-10-16; delivered to `main` as `36a3f1c` |
| [`M8-path-actions.md`](M8-path-actions.md) | Copy Path and Reveal in Finder | user-approved for delivery 2026-10-18; automated gates and final reviews passed; keyboard-only activation was unverified at M8 and was closed by M12-F |
| [`M9-verified-installations.md`](M9-verified-installations.md) | Metadata, explicit ownership, per-installation versions | technically accepted, user-UI-approved and delivered to `main` — 329 Swift + 9 packaging passed; feature `eb4f586`, integrated milestone tip `1ac22c4` |
| [`M10-A-clean-ci.md`](M10-A-clean-ci.md) | Clean CI and default-TMPDIR portability | technically accepted on feature branch — hosted406 Swift +9 packaging, all7 gates; `f442aa2`; M10-B separately accepted at `72ffb1e` |
| [`M10-B-npm-latest.md`](M10-B-npm-latest.md) | Verified npm latest-version lookup/cache in CLI/app | technically accepted on feature branch at `72ffb1e`; River DeepSeek recheck PASS; all7 hosted gates,468 Swift/guard21/packaging9; [acceptance](../walkthroughs/M10-B-acceptance.md) |
| [`M10-C-npm-update.md`](M10-C-npm-update.md) | Confirmed npm Update with output and post-operation delta | **technically accepted on the feature branch** at `fff287d` — River/Pi/1017/max; Perch GLM5.3/max and Qoder Qwen3.8-Max/xhigh both final PASS; parent510 Swift in each TTY/detached context, guard21/packaging9, native/public npm and close cleanup; exact-SHA hosted run41519177534 attempt1 all7 gates/510 Swift passed; [evidence](../walkthroughs/M10-C-implementation.md). No merge/release or M10-D implementation authorization. |
| [`M10-D-npm-uninstall.md`](M10-D-npm-uninstall.md) | Confirmed npm Uninstall + combined Update/Uninstall gate | **technically accepted; delivered to `main`** — plan `3d6129d`; R1 `46778d2`; implementation `308b7d2`; all7 hosted gates/532 tests, guard21/packaging9; controlled/combined/public real-npm receipts, actual-app Accessibility journey, Cancel-unchanged hashes, and result screenshots; [implementation record](../walkthroughs/M10-D-implementation.md). R2 corrections fixed the review findings and were self-reviewed twice under the owner's explicit independent-review waiver; 535 tests and the extended combined concurrent-confirm/interruption scenario passed. M10 as a whole is delivered to `main`: PR #1 merged on 2026-11-08 at `65f7a82`; hosted CI passed at the merge SHA. |
| [`M11-plan.md`](M11-plan.md) | Original catalogue + contributor foundation — master plan | **frozen 2026-11-12 after Planning Council** (MiniMax M3.1-Flash/xhigh via mcode; Grok 4.7/high via grok CLI; Herdr orchestration; orchestrator judgment). Base `d0a2b41`. Owner-approved 2026-11-12 with technical decisions delegated; license settled as MIT (D-023). Delivered to `main` with the M11 combined gate. [Council record](M11-planning/judgment.md) |
| [`M11-A-identity-freeze.md`](M11-A-identity-freeze.md) | Catalogue identity freeze (research/docs phase) | **technically accepted 2026-11-12** — 14/14 entries frozen, 5/5 disposable-scratch version measurements, all protected hashes clean; sole implementer DeepSeek V4.1 Flash 1017 via OMP max; [acceptance record](../walkthroughs/M11-A-acceptance.md); standing independent reviewers: MiniMax M3.1-Flash/xhigh (mcode) + Grok 4.7/high (grok CLI), Herdr/hc orchestration only |
| [`M11-B-mutation-gate.md`](M11-B-mutation-gate.md) | Fail-closed per-entry mutation acceptance gate | **technically accepted 2026-11-12** at `caae348` — D-021/D-022; 543 tests, all gates orchestrator-rerun; both mandatory independent reviews PASS (MiniMax M3.1-Flash/xhigh, Grok 4.7/high); native spot-check PASS; [acceptance record](../walkthroughs/M11-B-acceptance.md) |
| [`M11-C-settled-registry.md`](M11-C-settled-registry.md) | Settled registry batch: claude/gemini/cline + opencode corrections | **technically accepted 2026-11-12** — six-entry registry, anchor renamed, 543 tests orchestrator-rerun (invocation-local TestingMacros plugin path, CLT-only environment), CLI parity observed; [acceptance record](../walkthroughs/M11-C-acceptance.md) |
| [`M11-D-collision-batch.md`](M11-D-collision-batch.md) | Collision batch: hermes/aider/goose/kiro-cli/omp/agy + do-not-declare regression | **technically accepted 2026-11-12** at `cdd8ccc` — twelve-entry registry, non-vacuous collision regression, 544 tests orchestrator-rerun, both mandatory independent reviews PASS; [acceptance record](../walkthroughs/M11-D-acceptance.md) |
| [`M11-E-owner-remainder.md`](M11-E-owner-remainder.md) | Owner-confirmed remainder: dsh + qodercli (14-entry catalogue) | **technically accepted 2026-11-12** — full fourteen-entry catalogue, 544 tests orchestrator-rerun, CLI parity observed, collision regression green; [acceptance record](../walkthroughs/M11-E-acceptance.md) |
| [`M11-F-matrix-contributor.md`](M11-F-matrix-contributor.md) | Capability matrix + contributor foundation + contribution proof + measured floors | **technically accepted 2026-11-12** — candidate `d3f0324` + [R1 guide correction](M11-F-R1-guide-corrections.md); both mandatory independent reviews PASS (Grok 1 low corrected; MiniMax 5 info); 547 tests recounted, floors 467/80/547; [acceptance record](../walkthroughs/M11-F-acceptance.md) |
| M11 combined gate | Orchestrator-run combined acceptance | **delivered to `main`** — technically accepted 2026-11-12 at `b07e321`; local 547 tests + all seven hosted gates ([run 43288284409](https://github.com/Hazem-Samak/agent-lens/actions/runs/43288284409)); PR #2 merged 2026-11-12 at `8d07ba4`; hosted CI on the merge passed ([run 43302952564](https://github.com/Hazem-Samak/agent-lens/actions/runs/43302952564)); [combined acceptance](../walkthroughs/M11-combined-acceptance.md) |
| [`M12-plan.md`](M12-plan.md) | Complete native diagnostic and operation workflow — master plan | **frozen 2026-11-13 after Planning Council.** Base `0589fac`. Owner pre-authorized implementation through PR; merge was a separate decision and later happened. [Council record](M12-planning/judgment.md) |
| [`M12-A-presentation-foundation.md`](M12-A-presentation-foundation.md) | Presentation-state foundation | **technically accepted; delivered with M12** at `64a5056` + R1 `2ed3a77`. [Acceptance](../walkthroughs/M12-A-acceptance.md) |
| [`M12-B-navigation-shell.md`](M12-B-navigation-shell.md) | Seven-destination navigation shell | **technically accepted; delivered with M12** at `ea08ad8`. [Acceptance](../walkthroughs/M12-B-acceptance.md) |
| [`M12-C-conflict-summary.md`](M12-C-conflict-summary.md) | Conflict summary + Updates filter | **technically accepted; delivered with M12** at `e66872d`. [Acceptance](../walkthroughs/M12-C-acceptance.md) |
| [`M12-D-operation-journey.md`](M12-D-operation-journey.md) | Operation journey completion | **technically accepted; delivered with M12** at `6c1405a`. [Acceptance](../walkthroughs/M12-D-acceptance.md) |
| [`M12-E-native-accessibility.md`](M12-E-native-accessibility.md) | Menus, keyboard, accessibility, layout | **technically accepted; delivered with M12** at `5214d63` + R1 `407882b`. [Acceptance](../walkthroughs/M12-E-acceptance.md) |
| M12-F keyboard gate | M8 keyboard-only Copy/Reveal measurement | **closed and delivered with M12** at `255fd9c` + hint fix `a411661`. [Acceptance](../walkthroughs/M12-combined-acceptance.md) |
| M12 combined gate | Orchestrator-run combined acceptance | **delivered to `main`** — accepted 2026-11-13; 586 tests; all seven hosted gates at `e3e8c05` ([run 43433596183](https://github.com/Hazem-Samak/agent-lens/actions/runs/43433596183)); PR #3 merged 2026-11-13 at `934a26c`; hosted CI on the merge passed ([run 43444962792](https://github.com/Hazem-Samak/agent-lens/actions/runs/43444962792)); [combined acceptance](../walkthroughs/M12-combined-acceptance.md) |
| [`M13-plan.md`](M13-plan.md) | Complete Homebrew management — master plan | **frozen 2026-11-21 after Planning Council** (MiniMax M3.1-Flash/xhigh mcode; Grok 4.7/high grok CLI; Herdr panels). Base `9b37a33`, commit `9208df5` on `milestone/m13-homebrew` (pushed). Rulings R1–R16 in [`M13-planning/judgment.md`](M13-planning/judgment.md). Owner settled OD-M13-1 (hermes/aider/goose formula + kiro-cli cask) / OD-M13-3 (900s) / OD-M13-4 (ship cask latest-check) / OD-M13-8 (no-stanza CLI casks). **M13-A…M13-H delivered to `main`** by [PR #4](https://github.com/Hazem-Samak/agent-lens/pull/4) at `37bf2f4` (2026-11-27); hosted CI [run 45968760057](https://github.com/Hazem-Samak/agent-lens/actions/runs/45968760057) passed at that SHA; [Acceptance](../walkthroughs/M13-combined-acceptance.md). The milestone branch was deleted after the merge. Any release remains a separate owner decision. |
| [`M14-plan.md`](M14-plan.md) | Python tool support — master plan | **frozen on `milestone/m14-python`** from `main` at `882afd3`. Rulings R1–R16. **M14-A…M14-H delivered to `main`** by [PR #5](https://github.com/Hazem-Samak/agent-lens/pull/5) at `24e3254` (2026-12-03); hosted CI [run 47121240808](https://github.com/Hazem-Samak/agent-lens/actions/runs/47121240808) passed at that SHA; [Acceptance](../walkthroughs/M14-python-acceptance.md). The milestone branch is removed at the close of the delivery record. Any release remains a separate owner decision. M15 is not authorized. |
| [`M15-plan.md`](M15-plan.md) | Cargo feasibility | **Closed after feasibility** on 2026-12-06. Cargo support deferred. [Closeout](../walkthroughs/M15-A-evidence/report.md). |
| [`M16-plan.md`](M16-plan.md) | Cached launch, menu bar, and opt-in refresh | Delivered through [PR #7](https://github.com/Hazem-Samak/agent-lens/pull/7) at `d467d33`. The 300 ms target was missed. The native menu verification limitation remains documented. [Acceptance](../walkthroughs/M16-acceptance.md) |
| [`M17-plan.md`](M17-plan.md) | Bundled CLI and opt-in Terminal link | **Delivered to `main`** by [PR #8](https://github.com/Hazem-Samak/agent-lens/pull/8) on 2026-12-13 at `5c87281` (head `f0f9b1e`); hosted CI [run 49158941663](https://github.com/Hazem-Samak/agent-lens/actions/runs/49158941663) both jobs successful. [Evidence and limitations](../walkthroughs/M17-acceptance.md). |
| [`M18-plan.md`](M18-plan.md) | Release candidate and everyday installation | **Plan frozen 2026-12-16 on `codex/m18-release-candidate`.** Astra’s revision adds preflight and separates C1 catalogue verification from C2 operation safety. Earlier reviews ([GLM review](../walkthroughs/M18-plan-review-glm53.md), [Gemini review](../walkthroughs/M18-plan-review-gemini4hydrogen.md), [Grok review](../walkthroughs/M18-plan-review-grok47.md)); implementation not started. Owner rulings: Apple Silicon (arm64) only (D-026); macOS 14 declared but not exercised here (D-027). Unsigned candidate; signing, notarization, DMG, cask and updater remain M19. |

M0–M7 complete. M7 passed technical acceptance and user approved the initial UI 2026-10-16; source and closeout documentation were committed and pushed as `36a3f1c`. Local `main`, `origin/main`, and GitHub `main` were independently checked at that commit on 2026-10-17. M7 (`M7-first-ui.md`) implemented the first native SwiftUI macOS app; see [`../walkthroughs/M7-first-ui.md`](../walkthroughs/M7-first-ui.md) for the measured implementation/acceptance walkthrough. The frozen M7 brief remains untouched as the historical plan.

M8 implements native path actions in tool details. The user subsequently authorized implementation, selected DeepSeek V4.1 Flash free via WorkBuddy/Pi as sole implementer and Gemini 3.8 Flash High/Antigravity plus MiMo v2.6 Flash Free/OpenCode as independent reviewers, then approved the UI and Git delivery on 2026-10-18. Parent independent gates passed 246 Swift tests and 9 packaging tests; both final reviews passed. Keyboard-only activation was unverified at M8 delivery and is not represented as an M8 passed gate. M12-F closed that measurement on 2026-11-13. See the [M8 walkthrough](../walkthroughs/M8-path-actions.md). The frozen brief retains its historical planning-only header; it is not the current status record.

M9 was separately authorized with DeepSeek V4.1 Flash Free through OpenCode at maximum effort. Its bounded [A](M9-A-detector-metadata.md), [B](M9-B-installation-ownership.md), and [C](M9-C-installation-versions.md) phases and corrected candidates passed parent acceptance, followed by the combined final gate. The user confirmed “M9 UI approved”, then separately authorized branch delivery and main integration. Approved feature commit `eb4f586` reached `origin/main` through the fast-forward of milestone tip `1ac22c4`; no app release was performed. The [M9 walkthrough](../walkthroughs/M9-verified-installations.md) records findings, revisions, hashes, actual versus fixture-host observations, limits and Git delivery. No M10 implementation is authorized by this delivery.

## Current delivery

[ROADMAP.md](../ROADMAP.md) extends delivery through M19. **M0–M14 are delivered to `main`.** M11 merged as PR #2 at `8d07ba4` (2026-11-12). M12 merged as PR #3 at `934a26c` (2026-11-13); hosted CI on that merge passed ([run 43444962792](https://github.com/Hazem-Samak/agent-lens/actions/runs/43444962792)). M13 merged as PR #4 at `37bf2f4` (2026-11-27); hosted CI on that merge passed ([run 45968760057](https://github.com/Hazem-Samak/agent-lens/actions/runs/45968760057)). M14 merged as PR #5 at `24e3254` (2026-12-03); hosted CI on that merge passed ([run 47121240808](https://github.com/Hazem-Samak/agent-lens/actions/runs/47121240808)). The M8 keyboard-only Copy/Reveal measurement is closed. The license is MIT (D-023). Public contribution invitations, mutation promotions beyond the accepted grants, and a diagnostic beta are separate owner decisions. No public release is authorized. Signed distribution remains M18–M19. M14-A…M14-H are delivered to `main` by [PR #5](https://github.com/Hazem-Samak/agent-lens/pull/5) at `24e3254` (2026-12-03); [acceptance](../walkthroughs/M14-python-acceptance.md). `milestone/m14-python` is fully contained in that merge and is removed at the close of this delivery record. Any release remains a separate owner decision. M15 closed after feasibility. M16 merged on 2026-12-13 at `d467d33`. [CI run 49099871354](https://github.com/Hazem-Samak/agent-lens/actions/runs/49099871354) passed on the merge. [M16 acceptance](../walkthroughs/M16-acceptance.md).

M10 phase evidence stays in the walkthroughs linked from the table above, including [M10-A](../walkthroughs/M10-A-acceptance.md), [M10-B](../walkthroughs/M10-B-acceptance.md), [M10-C](../walkthroughs/M10-C-implementation.md), and [M10-D](../walkthroughs/M10-D-implementation.md). PR #1 merged at `65f7a82` (2026-11-08).

---

## A note on the M2 brief

M2 is the milestone where the project is most likely to go quietly wrong.

The code will compile, the output will look plausible, and the PATH will be **subtly incorrect**. Everything built on top of it will inherit that error, and it will present as a detector bug several milestones later — by which point it is expensive to find.

Do not let M2 pass on a visual inspection. Use the `diff` command in the brief. It either prints `MATCH` or it does not.

M10-B is [technically accepted on the feature branch](../walkthroughs/M10-B-acceptance.md). Planning/council history, failed reviews, coordinator corrections, final independent River PASS and exact-SHA hosted receipts are retained. The same-model Qwen review is supplemental only. M10-C is separately [technically accepted](../walkthroughs/M10-C-implementation.md); M10-D, combined M10 acceptance and PR/main integration are complete (`65f7a82`); release remains a separate authorization.
