# Agent Lens — value-first application delivery roadmap

Planning revision: 2026-10-28. Original plan: 2026-10-22.

Execution update: 2026-11-08. M10-C is technically accepted on `fff287d`. M10-D and the combined npm gate are technically accepted on implementation `308b7d2`: controlled/combined/public real-npm checks, an ordinary-app Accessibility click-through with Cancel-unchanged hashes and a reconciled result, and all seven exact-SHA hosted gates (532 Swift tests, 21 guard fixtures, 9 packaging checks) passed. M10 as a whole was accepted on `codex/m10-npm-management`. A final R2 correction pass fixed the review findings (Check/Refresh scratch default, false busy-gate cleanup warning, pre-spawn cancellation, preview registry ID, combined concurrent-confirm/interruption cases, evidence hygiene) and added three regression tests. The owner explicitly waived a further independent review, authorized two documented self-reviews, and authorized merge of PR #1. PR #1 was merged on 2026-11-08 at merge commit `65f7a82`; hosted CI run 42494920522 passed at that exact SHA, and M10 is delivered to `main`. See [M10-D implementation](walkthroughs/M10-D-implementation.md) and [M10-C acceptance](walkthroughs/M10-C-implementation.md).

Execution update: 2026-11-19. M11 is delivered to `main` by [PR #2](https://github.com/Hazem-Samak/agent-lens/pull/2) at `8d07ba4` (2026-11-12); hosted CI [run 43302952564](https://github.com/Hazem-Samak/agent-lens/actions/runs/43302952564) passed at that SHA. M12 is delivered to `main` by [PR #3](https://github.com/Hazem-Samak/agent-lens/pull/3) at `934a26c` (2026-11-13); hosted CI [run 43444962792](https://github.com/Hazem-Samak/agent-lens/actions/runs/43444962792) passed at that SHA. The M8 keyboard-only Copy/Reveal measurement is closed. Merged branches `milestone/m11-catalogue` and `milestone/m12-workflow` were deleted the same day this note was written. Next product milestone was M13 (Homebrew); its master plan is frozen after Planning Council (see section 8).

Execution update: 2026-11-27. M13 is delivered to `main` by [PR #4](https://github.com/Hazem-Samak/agent-lens/pull/4) at `37bf2f4` (2026-11-27); hosted CI [run 45968760057](https://github.com/Hazem-Samak/agent-lens/actions/runs/45968760057) passed at that SHA. M13-A through M13-H and the combined Homebrew gate are delivered: 888 Swift tests (726 Core + 162 AppSupport), 21 guard fixtures, 9 packaging checks, and all seven hosted gates at the exact SHA. The owner review of the merged candidate corrected the README and `docs/CONTRIBUTING.md` truthfulness defects, the milestone-wide `git diff --check` gate, and the restored capability-matrix document assertion in `1312650`, and ratified three allow-list deviations in writing; no product source changed in that correction. The milestone branch `milestone/m13-homebrew` was deleted after the merge. No public release is authorized.

Execution update: 2026-12-04. M14 is delivered to `main` by [PR #5](https://github.com/Hazem-Samak/agent-lens/pull/5) at `24e3254` (2026-12-03); hosted CI [run 47121240808](https://github.com/Hazem-Samak/agent-lens/actions/runs/47121240808) passed at that SHA. Both jobs succeeded: macOS build, tests and packaging, and the hosted real-uv headless Python acceptance. M14-A through M14-H are on that merge. The merged milestone head is `1a82fea`. G's independent disposable evidence observed 1,046 Swift tests (862 Core + 184 AppSupport), 10 packaging checks, 124/124 Python fixture checks and 95/95 Swift host checks, four real uv mutations at exit 0, and zero upstream index connections. `aider` and `hermes` carry the two separately authorized uv grants beside their existing Homebrew grants; pip stays read-only and the CLI stays mutation-free. The milestone branch `milestone/m14-python` is fully contained in `origin/main` and is removed locally and on origin at the close of this delivery. No public release is authorized. M14 delivery did not authorize M15 (Cargo tool support). See the current M15 status below.


**2026-12-18 — M18 paused at C2.** See the [checkpoint and decision log](walkthroughs/M18-checkpoint.md). A, B and C1 are complete. C2 has 33 verified cases and five blocked cases. D through F remain pending.

Execution update: 2026-12-16. The current `main` head `c1dfcea` is green on hosted CI: [run 49803511303](https://github.com/Hazem-Samak/agent-lens/actions/runs/49803511303) attempt 2, both jobs successful — attempt 1 failed only because GitHub could not allocate macOS runners and no job started. M18 is now planned: the [phase plan](briefs/M18-plan.md) is frozen on `codex/m18-release-candidate` and requires a readiness check followed by seven sequential phases (A optimized standalone build, B everyday installation on a clean account, C1 catalogue and read-only checks, C2 operation safety, D native workflow with accessibility and startup performance, E user documentation, notices and dependency inventory, F combined acceptance and delivery). Two owner scope rulings shape it: the candidate is Apple Silicon (arm64) only (D-026), and macOS 14 is declared as the minimum but cannot be exercised in this milestone because no macOS 14 environment exists, so it is disclosed and carried to M19 (D-027). The M16 timing miss and the M16 native menu-wording gap are M18 obligations. Implementation, PR, merge and release await separate authorization.

This revision supersedes the previous **future execution order**, not completed work or acceptance evidence. M0–M9 remain delivered as recorded; M10-A/B/C/D were accepted on `codex/m10-npm-management` and are delivered to `main`. Accepted M10-B implementation is `72ffb1e`; M10-C is `fff287d`; M10-D is `308b7d2`, with R2 corrections on the merged head. PR #1 was merged on 2026-11-08 at merge commit `65f7a82` after the owner-authorized R2 corrections and two self-reviews; hosted CI passed at that exact SHA. The merge is recorded on PR #1 and in the repository history. See [M10-B acceptance](walkthroughs/M10-B-acceptance.md) and [M10-C acceptance](walkthroughs/M10-C-implementation.md).

Authority: [product scope](AGENT_LENS_SCOPE.md), [settled decisions](DECISIONS.md), and [milestone status](briefs/README.md). Historical briefs and walkthroughs are immutable evidence; this file is the living plan.

## 1. Sanity-check conclusion

The original plan had the right architecture and safety rules, but its product order was not optimal. It postponed the original tool catalogue until after npm, Homebrew, Python, and Cargo management, and postponed the complete native workflow until after all of them. That conflicted with the product's diagnostic-first value and delayed visible, user-testable progress.

The revised order therefore delivers:

1. One safe management vertical slice: npm.
2. The complete original detection catalogue.
3. The complete native diagnostic workflow and accessibility.
4. The remaining manager adapters through that proven workflow.
5. Retention, companion CLI, release engineering, and signed distribution.

No council approval or implementer was used for this planning revision. Future implementation keeps independent technical acceptance; trust in an implementer is not a verification method.

## 2. Product finish line

Agent Lens is complete when a normal, installable native Mac app can:

- Discover the originally named AI agents, coding tools, and harnesses, including supported off-PATH installations.
- Explain which copy PATH runs, aliases, shadowed copies, versions, package identity, installation source, and uncertainty.
- Report supported latest-version checks with source and observation time; unknown remains neutral and truthful.
- Preview, confirm, execute, and reconcile supported manager-backed Update and Uninstall operations.
- Provide search, categories, Updates, Diagnostics, Settings, Copy/Reveal, accessible native interaction, and understandable output.
- Offer dated cached launch, an optional menu-bar presence and opt-in checks, plus an optional bundled CLI link.
- Install through signed/notarized DMG and Homebrew cask channels and update itself through a verified app updater.

The app diagnoses first and manages second. It is not a generic package manager, Mac cleaner, security scanner, chat product, configuration editor, or backend service. Configuration/caches are not removed, arbitrary pip environments are not mutated, and standalone/ambiguous installations remain informational.

## 3. Current baseline and checkpoints

| Checkpoint | Meaning | Status |
|---|---|---|
| M0–M9 | Discovery, PATH diagnostics, native foundation, path actions, verified details | Delivered as recorded. The M8 keyboard-only check was closed in M12 |
| M10-A/B | Clean CI and verified npm latest metadata | Accepted on the M10 feature branch; delivered to `main` at `65f7a82` |
| M10-C/D | npm Update, Uninstall, and combined safety acceptance | C accepted on `fff287d`; D and combined gate accepted on `308b7d2` — all7 hosted gates, 532 tests, guard21/packaging9, controlled/combined/public npm, native click-through; M10 delivered to `main` at `65f7a82` |
| M11 | Original catalogue and contributor foundation | Delivered to `main` at `8d07ba4` (PR #2, 2026-11-12) |
| M12 | Complete native diagnostic and operation workflow | Delivered to `main` at `934a26c` (PR #3, 2026-11-13). M8 keyboard gate closed |
| M13 | Complete Homebrew management | Delivered to `main` at `37bf2f4` (PR #4, 2026-11-27) |
| M14 | Python tool support | Delivered to `main` at `24e3254` (PR #5, 2026-12-03). Hosted CI [run 47121240808](https://github.com/Hazem-Samak/agent-lens/actions/runs/47121240808) passed at that SHA |
| M15 | Cargo tool support | Closed after feasibility; Cargo support deferred, not delivered |
| M16 | Cached launch, menu bar, and opt-in refresh | Delivered to `main` via #7 on 2026-12-13 (`d467d33`). The 300 ms first saved-summary draw target was not met. [Acceptance](walkthroughs/M16-acceptance.md) |
| M17 | Bundled CLI and opt-in Terminal link | Delivered to `main` via PR #8 on 2026-12-13 at `5c87281` (head `f0f9b1e`). Hosted CI [run 49158941663](https://github.com/Hazem-Samak/agent-lens/actions/runs/49158941663) both jobs successful. [Acceptance and limitations](walkthroughs/M17-acceptance.md) |
| M18 | Clean release candidate | Requires every advertised capability measured |
| M19 | Signed public distribution and app self-update | Full scoped finish line |

An optional public **diagnostic beta** may be considered after M12, but only as a separate owner decision with release scope and signing reviewed then. It is not assumed by this roadmap and does not replace M19.

## 4. Revised execution sequence

Work one milestone and one phase at a time. Do not start a dependent milestone until the previous milestone's combined acceptance is recorded.

### M10 — npm management end to end

**Status:** Delivered to `main`. A, B, C, D, and the combined npm gate were accepted on the feature branch and merged via PR #1 at `65f7a82` (2026-11-08). The ordinary-app native journey and all seven exact-SHA hosted gates passed; hosted CI also passed at the merge SHA.

**User result:** an ownership-verified npm tool such as Codex can show a real latest-version result, then Update or Uninstall through a visible confirmation and result workflow.

- **M10-C — Update:** research and pin exact npm arguments and target-version semantics; preview actual executable/arguments/package/prefix/effect; Cancel changes nothing; revalidate identity immediately before execution; run one operation at a time; capture bounded stdout/stderr/exit status; rescan and show the inventory and PATH delta.
- **M10-D — Uninstall and combined gate:** confirmed npm removal, interruption/window-closure handling, truthful uncertain outcomes, and combined Update/Uninstall acceptance. Cancellation is not rollback; never retry a mutation automatically.
- Use executable plus argument arrays, never shell-interpolated path/user strings. A changed target, manager, package, registry, or prefix invalidates the preview.
- Keep mutation logic in Core, presentation state in AppSupport, and native interaction in the app. Do not build speculative adapters for later managers.

**Acceptance:** in a disposable npm prefix and controlled registry environment, prove old package → newer metadata → preview/Cancel unchanged → confirmed Update → correct rescan delta → confirmed Uninstall. Exercise stale identity, concurrent clicks, manager failure, offline/unsupported metadata, interruption, and unrelated package/prefix sentinels. Repeat the workflow in the actual app. No personal installation is an acceptance target.

### M11 — original catalogue and contributor foundation

**Status:** Delivered to `main`. Technically accepted on `milestone/m11-catalogue` at combined
candidate `b07e321` (2026-11-12). All six phases accepted; all seven hosted gates passed at the
exact SHA ([run 43288284409](https://github.com/Hazem-Samak/agent-lens/actions/runs/43288284409));
[combined acceptance](walkthroughs/M11-combined-acceptance.md). [PR #2](https://github.com/Hazem-Samak/agent-lens/pull/2)
merged on 2026-11-12 at `8d07ba4`; hosted CI [run 43302952564](https://github.com/Hazem-Samak/agent-lens/actions/runs/43302952564)
passed at that SHA. The license is **MIT** (owner choice 2026-11-12, D-023).

**User result:** the app detects the originally named families instead of only Codex, OpenCode, and Grok.

Target catalogue: Codex, Claude Code, Gemini CLI, OpenCode, Hermes, Cline CLI, Aider, Goose, Kiro CLI, Qoder, DSH, OMP, AGY, and Grok CLI.

- Research each exact project, executable, package identity, official installation layout, and version behavior from primary documentation before adding a detector. Ambiguous names such as DSH/AGY are named research blockers, never guesses.
- Add categories, official links, representative fixtures, and measured version-query evidence in small data-driven batches. Do not add bespoke shell scripts per tool.
- Detection may be delivered before a manager's mutation adapter. Such entries must remain informational or disabled with a specific reason; declared metadata is not ownership proof.
- Publish a capability matrix: tool, category, tested layouts, latest-check support, Update/Uninstall support, and known limits.
- Document registry/fixture contributions. Select the OSS license before inviting public contributions and no later than M18; the owner must choose MIT or Apache-2.0.

**Depends on:** M10 combined acceptance.

**Acceptance:** every named entry is resolved and has a validated fixture plus measured version behavior where available. CLI/app facts agree. A new tool using an existing layout can be contributed through registry/fixtures without scanner or UI source changes. Unobserved real layouts are not labeled verified.

### M12 — complete native diagnostic and operation workflow

**Status:** Delivered to `main` on 2026-11-13, including the M8 keyboard-only Copy/Reveal gate.
[PR #3](https://github.com/Hazem-Samak/agent-lens/pull/3) merged at `934a26c`; hosted CI
[run 43444962792](https://github.com/Hazem-Samak/agent-lens/actions/runs/43444962792) passed at
that SHA. [Combined acceptance](walkthroughs/M12-combined-acceptance.md). VoiceOver captions for
list rows and Settings stayed partial, and large-text scaling was not proven. Only Codex has
accepted npm Update and Uninstall.

**User result:** Overview, AI Agents, AI Coding Tools, AI Harnesses, Updates, Diagnostics, and focused Settings make the complete catalogue understandable and manageable.

- Add category/update filters, counts, package/source details, and a conflict summary that leads to per-installation PATH evidence and versions.
- Complete the existing npm confirmation/progress/output/result journey. Future manager capabilities use the same capability-driven UI and remain explicitly unavailable until their adapters land.
- Preserve local-first launch, search, neutral unknowns, loading/empty/failure states, and Copy/Reveal behavior. Selection or filtering cannot retarget an existing confirmation.
- Finish native menus, keyboard navigation/shortcuts, VoiceOver labels and spoken checks, large text, narrow windows, and light/dark appearance. Settings only control delivered features.
- **Close the outstanding M8 keyboard-only Copy/Reveal measurement here.** It is a required M12 gate, not something to defer to M18.

**Depends on:** M11.

**Acceptance:** actual-app journeys cover find/filter → inspect competing copies → confirm or cancel an eligible operation → review output → observe the post-rescan winner/version. Exercise empty inventory, offline, failed rescan, missing manager, permission denial, long paths, keyboard-only, and VoiceOver. No destructive acceptance touches personal installations.

### M13 — complete Homebrew management

**User result:** verified formula and supported cask installations can be checked, updated, and uninstalled through the finished native workflow.

- Reuse formula identity/metadata and add cask ownership and appropriate metadata; do not apply Cellar-shaped assumptions to casks.
- Show formula versus cask, exact manager prefix, and full package identity. Disclose that cask removal may remove a companion app, not only a CLI.
- Respect pins and manager restrictions. Never force, unpin, relink, perform broad cleanup, or run hidden `brew update`.

**Depends on:** M12.

**Acceptance:** disposable formula and cask scenarios cover preview/Cancel, Update, Uninstall, stale identity, pins/unsupported versions, manager failure, and accurate post-operation inventory. Include a real Homebrew path in a disposable environment and visible whole-cask disclosure.

### M14 — Python tool support

**Status:** Delivered to `main` on 2026-12-03 by [PR #5](https://github.com/Hazem-Samak/agent-lens/pull/5) at `24e3254`. Hosted CI [run 47121240808](https://github.com/Hazem-Samak/agent-lens/actions/runs/47121240808) passed at that SHA. [Acceptance](walkthroughs/M14-python-acceptance.md). Pip stays read-only. The CLI stays mutation-free. Only `aider` and `hermes` have the uv tool grants.

**User result:** uv-installed tools are recognized and manageable; supported pip installations show accurate environment/package details and safe guidance.

- Discover verified uv tool environments and known pip-managed executables without recursively scanning arbitrary Python projects.
- Implement PEP 440-compatible ordering and registry metadata with interpreter compatibility, prerelease, and index-provenance rules. Do not reuse semver blindly.
- Add uv Update/Uninstall through the existing workflow. Keep system/shared/ambiguous pip environments informational.

**Depends on:** M13.

**Acceptance:** disposable uv installs upgrade and uninstall through the app; environments cannot be cross-targeted; uv/pip ownership is distinguished; custom/unavailable indexes and unsupported compatibility remain truthful; local inventory works offline.

### M15 — Cargo tool support

**Closed after feasibility (2026-12-06).** [M15-A](walkthroughs/M15-A-evidence/report.md) found no authentic Cargo distribution for the 14 bundled tools in the channels checked. The owner accepted the evidence and deferred Cargo support. B–H were not dispatched and no Cargo support shipped. Reopen only when there is a specific tool to support and evidence of an official Cargo install.

**User result:** supported Cargo-installed tools show package/root/source and offer safe manager-backed actions.

- Verify install-manifest ownership, root, registry/source, executable ownership, and relevant build options before offering Update.
- Add registry metadata and ecosystem-correct ordering, caching, and unknown reasons. Preserve captured install options or provide instructions instead of a default rebuild.
- Add targeted Update/Uninstall without changing unrelated crates or roots.

**Depends on:** M14.

**Acceptance:** isolated Cargo roots demonstrate real operations; multiple binaries from one package are disclosed; alternate roots, renamed packages, VCS/custom registries, and uncertain options cannot be silently mis-targeted.

### M16 — cached launch, menu bar, and opt-in refresh

**Status:** Delivered to `main` via PR #7 on 2026-12-13 (`d467d33`). See the [acceptance evidence](walkthroughs/M16-acceptance.md). The measured first saved-summary draw was 257.8–316.9 ms over six instrumented launches, so the sub-300 ms target below was **not met**; the owner accepted the milestone with that miss disclosed rather than with the endpoint weakened.

**User result:** useful dated inventory appears immediately on relaunch, and a lightweight menu-bar item surfaces known updates/conflicts.

- Persist only minimal display facts with schema and observation times—never raw environments, credentials, ownership authority, or terminal output. Cached facts are stale/read-only until verified.
- Rescan locally on launch and refresh stale session environment on activation as appropriate. No automatic package changes.
- Add optional periodic update checks while running, off by default, with visible last-check status and explicit window/menu-bar lifetime. No silent daemon or login item.
- Preserve offline/manual behavior and prevent overlapping work after repeated activation or sleep/wake.

**Depends on:** M14 and the M15 closeout, not delivery of Cargo support.

**Acceptance:** quit/relaunch replaces dated cached facts with fresh results; changed identity blocks stale actions; corrupted/offline cache remains usable; opt-out creates no scheduled probe; cached first render is measured against the sub-300 ms target with hardware/build/method recorded.

### M17 — bundled CLI and opt-in installation

**Status:** Delivered to `main` by [PR #8](https://github.com/Hazem-Samak/agent-lens/pull/8) on 2026-12-13 at `5c87281` (head `f0f9b1e`). Hosted CI [run 49158941663](https://github.com/Hazem-Samak/agent-lens/actions/runs/49158941663) both jobs successful. [Acceptance and limitations](walkthroughs/M17-acceptance.md).

**User result:** the app includes the same-engine `agent-lens` CLI and can optionally expose it to Terminal.

- Bundle the CLI and resources so they resolve without repository/build-tree access.
- Offer explicit opt-in linking into an eligible user-writable directory already on the resolved PATH. Show the destination; never silently overwrite a command, edit shell startup files, or request broad elevation.
- Explain removal of only the app-owned link and the effect of moving/removing the app.

**Depends on:** M16.

**Acceptance:** relocated app → Terminal CLI → inventory matches app → owned link removed. Existing files/symlinks remain untouched and missing destinations produce actionable guidance.

### M18 — release candidate and everyday installation

**Status:** Planned — [phase plan](briefs/M18-plan.md) frozen 2026-12-16. Implementation has not started. Owner scope rulings: Apple Silicon (arm64) only (D-026); macOS 14 declared as the minimum but not exercised in this milestone (D-027).

**User result:** a release-built app can be copied to Applications and used without the source checkout or special environment variables.

- Run clean CI, relocation, absence-of-repository, packaging, operation-safety, catalogue/capability, and accessibility checks. Fix release-affecting warnings rather than masking them.
- Verify the arm64 candidate on macOS 27.3. Carry native macOS 14 verification to M19 under D-027. Do not claim Intel support.
- Produce user instructions, screenshots, troubleshooting, privacy/safety documentation, contributor guide, selected license, notices, and dependency inventory if applicable.
- Rerun the complete native workflow, including the M8/M12 keyboard requirement, on the release candidate.

**Depends on:** M9–M17 accepted evidence.

**Acceptance:** on a clean test account without source/build-path access: copy to Applications → Finder launch → scan/diagnose → quit/relaunch. Check Spotlight separately and disclose an indexing timeout. Verify a disposable supported operation and optional CLI link in a separate isolated launch of the same release artifact. Every advertised capability has evidence and no hidden unchecked gate remains.

### M19 — signed public distribution and app self-updates

**User result:** download a DMG or install the published cask, open normally under Gatekeeper, and receive verified Agent Lens updates.

- Obtain owner-approved Apple Developer membership/signing identity and protected release credentials. Use hardened runtime, minimal entitlements, and no App Sandbox.
- Automate Developer ID signing, notarization, ticket stapling, checksums, release notes, DMG, and the actual published Homebrew cask.
- Integrate a maintained signed updater only after an explicit dependency decision. Verify update signatures and host a static feed/artifacts; Core remains UI-free.
- Define cask-versus-updater ownership so channels do not fight. Agent Lens updates and managed-tool updates remain separate.

**Depends on:** M18 plus credentials, license, and publication destinations.

**Acceptance:** quarantined clean-Mac installation passes signature/notarization/stapling and launches without disabling Gatekeeper; both public channels work; signed upgrade succeeds; tampered metadata/artifacts are rejected; interrupted updates recover. Exercise the declared macOS 14 minimum deferred by D-027 and rerun applicable M18 regression gates on the final signed candidate.

## 5. Lean operating protocol for a non-coder and agents

The user approves product tradeoffs, UI, expenses, credentials, publication, and implementation authorization. The user is not expected to judge source code.

1. **Plan without ceremony.** The orchestrator owns research, this roadmap, phase briefs, and status. Plan changes do not require a council or an implementer.
2. **Brief one observable phase.** Pin the base commit, branch, worker route, goal/non-goals, exact files, protected files, contracts, safety envelope, acceptance matrix, commands, evidence format, and stop conditions. Later briefs are written only after dependencies are accepted.
3. **Use one milestone branch and one product writer.** Phases are sequential on that branch. Reviewers never edit; no two agents write the same candidate concurrently.
4. **Match review to risk.** Independent read-only review is mandatory for ownership/mutation, signing/updater, and other high-risk contracts. Routine low-risk phases need orchestrator acceptance, not a standing council.
5. **Freeze the candidate.** Identify the exact commit and any declared uncommitted files. Do not accept a label while the content has drifted.
6. **Verify independently.** The orchestrator reviews scope and reruns deterministic tests plus required real-runtime/native checks in clean, disposable environments. An implementer's PASS is evidence to inspect, never acceptance itself.
7. **Return defects to the implementer.** A revision brief names the failed requirement, reproduction, correction, file authority, and rerun gates. Changed safety behavior requires re-review and affected/full regression runs.
8. **Close with evidence.** Record candidate identity, requirement-to-evidence results, limitations, and technical decision. UI approval, Git delivery, and publication remain separate owner authorizations.
9. **Stop instead of improvising.** Missing isolation, ambiguous identity, scope/dependency changes, unexpected file edits, credentials, privileges, or personal-installation effects block dispatch or acceptance.

## 6. Architecture and safety invariants

- `AgentLensCore` never imports SwiftUI/AppKit. Discovery, ownership, version comparison, and operations live in Core; AppSupport owns presentation state; app code owns native effects; CLI consumes Core.
- Detectors remain versioned JSON with strict fixtures. A source hint, display name, basename, or cached fact is never ownership proof.
- Login-shell environment resolution remains mandatory for discovery and execution.
- Local inventory works offline. Latest is optional and tri-state; unknown never becomes up-to-date and never inflates update counts.
- Prepare a preview bound to verified identity, then revalidate and execute that exact confirmed plan. One mutation at a time; no update-all/remove-all.
- No shell interpolation, implicit `sudo`, hidden manager refresh, automatic retry, claimed rollback/atomicity, broad cleanup, or deletion of configuration/caches.
- Package-level effects, aliases, dependencies, and PATH-winner changes are disclosed honestly. Unsupported/custom/ambiguous cases remain informational.
- Acceptance fixtures and scratch roots must be disposable and authorized. Never mutate personal installations as a shortcut.

## 7. Owner gates

- **Before M10-C dispatch:** approve the bounded brief, implementer/route, and isolated acceptance setup.
- **Before public contribution invitations:** the license is MIT (D-023, 2026-11-12). Sending the invitation is still a separate owner decision.
- **After M12, optional:** decide whether a separately scoped diagnostic beta is worthwhile.
- **Before M19:** approve Apple Developer expense/credentials, updater dependency, signing/release automation, publication destinations, and cask/updater channel policy.

## 8. Immediate next action

M0–M14 are delivered to `main`.

- M11: [PR #2](https://github.com/Hazem-Samak/agent-lens/pull/2) merged 2026-11-12 at `8d07ba4`. Hosted CI [run 43302952564](https://github.com/Hazem-Samak/agent-lens/actions/runs/43302952564) passed at that SHA. [Combined acceptance](walkthroughs/M11-combined-acceptance.md).
- M12: [PR #3](https://github.com/Hazem-Samak/agent-lens/pull/3) merged 2026-11-13 at `934a26c`. Hosted CI [run 43444962792](https://github.com/Hazem-Samak/agent-lens/actions/runs/43444962792) passed at that SHA. The M8 keyboard-only Copy/Reveal measurement is closed. [Combined acceptance](walkthroughs/M12-combined-acceptance.md).
- M13: [PR #4](https://github.com/Hazem-Samak/agent-lens/pull/4) merged 2026-11-27 at `37bf2f4`. Hosted CI [run 45968760057](https://github.com/Hazem-Samak/agent-lens/actions/runs/45968760057) passed at that SHA. [Combined acceptance](walkthroughs/M13-combined-acceptance.md).
- M14: [PR #5](https://github.com/Hazem-Samak/agent-lens/pull/5) merged 2026-12-03 at `24e3254`. Hosted CI [run 47121240808](https://github.com/Hazem-Samak/agent-lens/actions/runs/47121240808) passed at that SHA. [Acceptance](walkthroughs/M14-python-acceptance.md).

Merged branches `milestone/m11-catalogue` and `milestone/m12-workflow` were deleted on 2026-11-19, and `milestone/m13-homebrew` was deleted after the M13 merge on 2026-11-27. `milestone/m14-python` (`1a82fea`) is fully contained in `origin/main` and is removed locally and on origin at the close of this delivery. After that removal, `origin` keeps `main` only.

**M13 — complete Homebrew management is delivered.** Its master plan was FROZEN after
Planning Council at `9208df5` on `milestone/m13-homebrew` (base `9b37a33`; plan `briefs/M13-plan.md`;
rulings R1–R16 in `briefs/M13-planning/judgment.md`). The owner settled the four planning
recommendations on 2026-11-21 (promotion set hermes/aider/goose formula + kiro-cli cask; 900s brew
timeout; ship the cask latest-check; no-uninstall-stanza CLI casks only) and authorized pushing the
branch. **M13-A through M13-H are delivered to `main`** by
[PR #4](https://github.com/Hazem-Samak/agent-lens/pull/4) at merge commit `37bf2f4` (2026-11-27);
hosted CI [run 45968760057](https://github.com/Hazem-Samak/agent-lens/actions/runs/45968760057)
passed at that SHA: 888 local Swift tests (726 Core + 162 AppSupport), all seven hosted gates at the
exact SHA, four contained promotion lifecycles, and a native cask cancel/confirm/rescan journey. See
[the M13 combined acceptance record](walkthroughs/M13-combined-acceptance.md). Each promotion had
its own controlled scenario (D-021), which the acceptance record contains. Any release remains a
separate owner decision. An optional diagnostic beta
(section 7) is a separate decision and does not replace M19. Public contribution invitations remain
a separate owner decision. The license is MIT (D-023). No public release is authorized.

**M14 — Python tool support is delivered.** Its master plan was frozen on
`milestone/m14-python` (branch base `main` at `882afd3`; plan `briefs/M14-plan.md`;
rulings R1–R16). M14-A's original blanket PASS was superseded by a dated supplement; B–G are
accepted, with G accepted at `c6f90db` and the
[M14 walkthrough](walkthroughs/M14-python-acceptance.md) recording all four disposable
confirmations. **M14-A through M14-H are delivered to `main`** by
[PR #5](https://github.com/Hazem-Samak/agent-lens/pull/5) at merge commit `24e3254` (2026-12-03);
hosted CI [run 47121240808](https://github.com/Hazem-Samak/agent-lens/actions/runs/47121240808)
passed at that SHA. The merged milestone head is `1a82fea`. The four separately authorized and
independently accepted uv grants apply to `aider` and `hermes` (D-025).

Pip and pipx support provides read-only diagnostics and guidance. The CLI exposes diagnostics
and has no mutation verb (D-022). The observed standalone `hermes` wrapper remains informational
because it lacks a uv receipt. PyPI queries require affirmative public-index evidence. Any release
remains a separate owner decision. The owner closed M15 after [feasibility](walkthroughs/M15-A-evidence/report.md)
with Cargo support deferred. [M16](#m16--cached-launch-menu-bar-and-opt-in-refresh) is delivered. [PR #7](https://github.com/Hazem-Samak/agent-lens/pull/7) merged into `main` on 2026-12-13 at `d467d33` (head `3bdc112`). Hosted [CI](https://github.com/Hazem-Samak/agent-lens/actions/runs/49099871354) passed on that merge. No release was authorized. [M17](#m17--bundled-cli-and-opt-in-installation) is delivered: [PR #8](https://github.com/Hazem-Samak/agent-lens/pull/8) merged into `main` on 2026-12-13 at `5c87281` (head `f0f9b1e`); hosted [CI](https://github.com/Hazem-Samak/agent-lens/actions/runs/49158941663) both jobs successful. See the [phase plan](briefs/M17-plan.md) and [independent evidence](walkthroughs/M17-acceptance.md); historical evidence and limitations remain on record. M18 and public distribution require separate authorization.
