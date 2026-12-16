# M18 — Release candidate and everyday installation

**Planning status.** Revised 2026-12-16 after Astra’s review. Plan frozen for branch delivery. Implementation awaits separate authorization. The [roadmap](../ROADMAP.md#m18--release-candidate-and-everyday-installation) sets the scope. M17 landed in [PR #8](https://github.com/Hazem-Samak/agent-lens/pull/8) at `5c87281`. The planned base is `c1dfceae6287a70bdca255b7cdfdf59943b6e93f`. Neither job acquired a runner on the first attempt. Both passed on [attempt 2](https://github.com/Hazem-Samak/agent-lens/actions/runs/49803511303/attempts/2).

Earlier reviews cover earlier revisions. [GLM](../walkthroughs/M18-plan-review-glm53.md) and [Grok](../walkthroughs/M18-plan-review-grok47.md) requested changes. [Gemini](../walkthroughs/M18-plan-review-gemini4hydrogen.md) requested rework. This revision supersedes their proposed wording where the criteria below differ.

**Roles.** At implementation authorization, record the owner-approved coordinator in T3 Code. The coordinator owns briefs, independent acceptance and Git delivery. The sole product implementer is Pi `river/deepseek-ai/DeepSeek-V4.1-Flash-1214` with `thinking: max`. Keep one branch and one writer. Reviewers are read-only. The planning commit on `codex/m18-release-candidate` contains the plan, three review records and four companion edits (`ROADMAP.md`, `DECISIONS.md`, `HANDOFF.md`, `briefs/README.md`). Opening a PR, merging and publishing each require separate owner authorization.

**Owner scope decisions (2026-12-16).**

- **D-026 — arm64 only.** The release candidate is Apple Silicon (arm64) only. M18 builds no universal binary and makes no Intel/x86_64 claim anywhere in the user-facing documentation. Only an arm64 machine is available, and the roadmap forbids claiming Intel support from an arm64-only run.
- **D-027 — macOS 14 is declared, not verified.** `Package.swift` declares `.macOS(.v14)`, so macOS 14 is the minimum supported version. No macOS 14 machine or VM is available, so M18 cannot exercise it natively. The support statement must therefore read as "minimum macOS 14; verified on macOS 27.3 (arm64)", the macOS 14 verification gate moves to M19, and the gap stays on the record as a disclosed open limitation.
- The license is **MIT** (D-023, owner choice 2026-11-12) and `LICENSE` is already in place. M18 confirms the notice and contributor wording; it does not reopen the choice.
- The candidate is **unsigned**. Developer ID signing, notarization, ticket stapling, DMG, Homebrew cask publication and the self-updater are M19.

**Measured host for this milestone.** macOS 27.3 (26C62), arm64 (Apple M4), Apple Swift 6.4.4 / swift-driver 1.168.6, Command Line Tools toolchain. Hosted CI runs on `macos-15` with `DEVELOPER_DIR=/Applications/Xcode_26.3.app/Contents/Developer`. Local suites therefore need the invocation-local TestingMacros plugin-path workaround documented in `docs/CONTRIBUTING.md` when the first invocation fails before any test; hosted CI uses a full Xcode and must pass without the flag.

## What M18 is

The roadmap user result: a release-built app can be copied to Applications and used without the source checkout or special environment variables.

On a clean test account without source or build access, copy the app to Applications, launch from Finder, scan, diagnose, quit, relaunch and check Spotlight. In a separate controlled launch of the same artifact, verify a disposable operation and the optional CLI link. Every advertised capability needs evidence. Record every limitation.

## What M18 is not

- No signing, notarization, stapling, DMG, cask, updater or public channel. That is M19.
- No new detector, catalogue entry, mutation grant, CLI verb or dependency. The shipping CLI stays read-only (D-022).
- No new product feature. M18 is measurement, repair of release-affecting defects, documentation and honest disclosure.

## Carried limitations this milestone must close or disclose

| Source | Limitation | M18 obligation |
|---|---|---|
| M16 | Saved-summary draw missed the 300 ms target (3 of 6 samples across both configurations; debug 257.8–316.9 ms, optimized 290.9–305.4 ms) | Remeasure on the optimized release candidate with the same endpoint and machine, using the M16 method authorized in phase D (a test-only AppKit timing view in a disposable instrumented source copy built in release configuration). Meet the target, or disclose the miss with M16's discipline. The endpoint is never weakened and no sample is re-run to improve the figure. |
| M16 | The native status-item menu was not re-walked after the update-answer coverage correction, so the native "0 updates" rendering stayed unverified | Walk the native menu in phase D on the release candidate and record the observed wording. |
| M17 | A real disk flush failure was never forced; a quit during the short filesystem change is not joined by the window-termination gate | Do not re-open as work. Carry both into the acceptance record and the troubleshooting text as known limits. |
| M16/M17 | The timing figures were measured on instrumented debug and optimized copies; the native menu walk and the M17 native journey were measured on debug builds | Phase D measures the optimized candidate; phase F states which figure belongs to which build and never mixes them. |

## Product and safety decisions

- The release candidate comes from the existing `scripts/build-dev-app.py` with `--configuration release`. No second builder, no hand-assembled bundle, no ad-hoc copy of a build product.
- The shipped app must not depend on files in the repository, build tree or build account’s home. Prove it from a relocated copy with the repository and build tree denied and no Agent Lens environment variable set.
- Release-affecting warnings are fixed, not suppressed. No `-suppress-warnings`, no silencing of Swift concurrency diagnostics to reach green.
- No product change may weaken a safety rule to make the candidate pass. A gate that fails for a safety reason is disclosed; the phase is not accepted.
- Every advertised capability in `docs/capability-matrix.md` is re-verified against the release candidate. A capability without fresh evidence is neither quietly kept nor quietly withdrawn: a failed re-verification of a granted operation or of a `latest-check` cell stops the phase for an owner decision (D-021), the `yes:` cell stays until the owner authorizes a registry revision, and interim text is allowed only in the free-text known-limits cell and the README.
- Operation safety is revalidated on disposable installations only: fixture data, disposable homes, receipts proving the owner's real tools and account were untouched.
- Document network behavior by actor. Verify the absence of built-in telemetry, file uploads and automatic crash reporting by Agent Lens. Identify metadata requests during manual and opt-in scheduled checks, operation previews and confirmation. Package managers can contact registries and download software during authorized operations. Invoked CLIs, shell startup scripts and package lifecycle scripts can have independent network effects. Make no blanket offline guarantee. Distinguish the app’s lack of App Sandbox from the temporary isolation used in testing.

- Detector, catalogue, ownership, version-comparison and operation contracts are unchanged. M18 does not change what the app detects.

## Readiness check before A

Before any implementation dispatch, the coordinator records a pass or blocker for each prerequisite. Confirm the separate clean macOS account is available, the copied bundle can be isolated from source and build paths, Finder and Spotlight are available, and native Accessibility access and a reversible VoiceOver and keyboard test session are available. Verify that disposable tool roots, test managers, network controls and a writable temporary volume with enough free space for concurrent retained artifacts, fresh builds and fixtures are available. Record free space and the estimated requirement. Check the pinned base, coordinator and Pi route. Missing access, capacity or isolation stops dispatch. This check permits no account creation, permission changes or installation. D-027 is the explicit macOS 14 exception.

## Phases

| Phase | Deliverable | Acceptance criteria |
|---|---|---|
| A | Optimized standalone build with no build-tree or repository dependency | Release build succeeds; app runs relocated with the repository and build tree denied; no absolute build paths in the shipped bundle; release warnings fixed; packaging checks pass in both configurations |
| B | Everyday installation on a clean account | Verify Finder launch, diagnosis, quit and relaunch on a separate account. Record Spotlight status. Exercise the operation and CLI in a separate isolated launch. |
| C1 | Catalogue and read-only checks | Every detector and advertised probe has a candidate result and a recorded control |
| C2 | Operation safety | All seven granted tool-manager pairs pass both lifecycles and negative controls |
| D | Native workflow, accessibility and startup performance | Full native workflow including the M8/M12 keyboard-only Copy/Reveal requirement, VoiceOver, the menu-bar walk that closes the M16 gap, and the 300 ms remeasurement |
| E | User documentation, notices and dependency inventory | Everyday instructions, screenshots, troubleshooting, privacy/safety note, contributor guide, MIT notices and the dependency inventory; every support claim matches D-026 and D-027 |
| F | Combined acceptance and delivery | Clean exact-SHA CI, a fresh release rebuild with the 18 packaging checks, the full local suite, guards and debug packaging, requirement-to-evidence table with every limitation listed, PR ready for owner review, opened only when authorized |

**Evidence binding.** For each build record the exact source commit, clean export, toolchain, build command and configuration. Before launch, generate a sorted manifest of bundle-relative paths, types, modes, symlink targets and SHA-256 hashes of all regular files, including the app executable, CLI, metadata and resources. Hash the manifest itself. Verify the relocated copy against it. Bind each evidence row to the tested commit, manifest digest, method, environment, expected result, observed result and transcript. Identify debug, instrumented and fixture builds separately. Keep raw evidence in isolated storage and redact account identifiers and secrets before sharing.

Any change to product code, builder, manifest, dependencies, resources, registry, metadata, toolchain or build settings invalidates prior runtime evidence. A different bundle manifest also invalidates it, even on the same commit. Repeat A through E on the final candidate as specified in F. Evidence may carry forward only for identical artifacts with unchanged build inputs and applicable tests. Record both commits and the comparison. A changed test or instruction requires a fresh result. D-027 remains the sole deferred platform gate.

**Order.** Readiness → A → B → C1 → C2 → D → E → F. Issue separate bounded briefs with exact files, test environments and stop conditions. The coordinator independently reruns each gate (D-014). A fix requires a scoped revision brief, independent read-only review for ownership or mutation changes, and fresh acceptance before proceeding. Record measurement-only phases without empty commits.

## A — Optimized standalone build

**GOAL.** A release-built app that runs from a relocated path with no repository, build tree or special environment.

**FILES.** `scripts/build-dev-app.py`, `Tests/Packaging/test_dev_app_bundle.py`, `Package.swift`, and only the product files named in the brief to fix a release-affecting warning. Any other file is out of scope: stop and report.

**DO NOT TOUCH.** `Sources/AgentLensCore/Detectors/DefaultDetectors.json`, the CLI grammar, ownership and mutation contracts, the capability matrix, `.github/workflows/ci.yml`, and every detector, catalogue and grant decision.

**ACCEPTANCE.** `python3 scripts/build-dev-app.py --scratch-root <fresh-absolute-temp> --configuration release`, then `python3 Tests/Packaging/test_dev_app_bundle.py --app <temp>/AgentLensApp-release.app`: exit 0, and the same 18 checks also pass against a fresh debug build. `<fresh-absolute-temp>` is an absolute path outside the repository and outside the invoking home; the builder's own `validate_scratch_root` rejects the broad system and user roots — including `/`, `$HOME` and the temporary roots — and its protected subtrees: the system application, library and tool trees, the user's Library, Applications and Trash subtrees, and the repository. It reports the offending resolved path in its error text. The relocated release app starts under a denial profile that blocks reads of the repository and the build tree, with no `AGENT_LENS_*` variable set and a disposable `HOME`, `CFFIXED_USER_HOME`, `ZDOTDIR` and `TMPDIR`, so the owner's real caches, preferences and installed tools are never read or touched. A string scan of the shipped bundle finds no absolute path into the repository, the build tree or the producing machine's home. No warning that affects release behaviour is suppressed; every other warning is either fixed or listed with its reason. If A edits product code, the builder or the manifest, the accessor suite, both import guards and the serial Swift suite are run on the edited bytes before B starts, with the full isolated commands from `docs/CONTRIBUTING.md`: `env -u AGENT_LENS_TEST_SCRATCH -u AGENT_LENS_TEST_PRODUCTS swift build` and `env -u AGENT_LENS_TEST_SCRATCH -u AGENT_LENS_TEST_PRODUCTS -u CFFIXED_USER_HOME swift test --no-parallel`, under a disposable `HOME`, `ZDOTDIR`, `TMPDIR` and build cache, with the first run and any plugin-path rerun both recorded.

**EVIDENCE.** Raw stdout/stderr of the release build and packaging run and of the debug build and packaging run, the denial-profile run with its disposable environment, the string-scan output, the release and debug manifests, the list of changed files with SHA-256, and — when A edits product code, the builder or the manifest — the accessor, import-guard and serial Swift suite transcripts.

**DONE WHEN.** The acceptance commands pass, the release candidate contains no build-tree dependency, and the orchestrator has rerun them.

## B — Everyday installation on a clean account

**GOAL.** The roadmap journey: copy to Applications and use the app without the source checkout or special environment variables.

**FILES.** No product source. This phase is measurement against a built candidate; any product change discovered here returns as a revision brief.

**DO NOT TOUCH.** Everything in the repository. The owner's real tools, installations, preferences and accounts are not fixtures and are never mutated.

**ACCEPTANCE.** Use the separate clean account with no access to the repository or build tree. Copy the verified release bundle to that account’s `Applications` folder. Launch from Finder, scan and diagnose in Overview, quit fully and relaunch. Record the running bundle path each time. Leave the account’s PATH and shell startup files unchanged and set no Agent Lens overrides. If no eligible CLI destination exists, require actionable guidance and no newly created link. If one exists, record it without installing into that account’s PATH.

Quit fully before testing Spotlight. Allow up to five minutes for indexing after the copy. If the app is absent, retain a screenshot and mark Spotlight unverified. The verified Finder journey satisfies the launch requirement in that case. Make no claim of verified Spotlight launch. If Spotlight finds the app but cannot launch it or opens a different copy, stop and investigate. No synthetic environment can substitute for the separate account.

For the operation and eligible link checks, launch the same verified bundle executable separately under `sandbox-exec` with disposable home, preferences, temporary roots, login environment and fixture-only PATH. Deny source and build access and writes outside the fixture. Preview and confirm one supported operation against a disposable manager and prefix, then verify the resulting state. In an eligible disposable directory, install the optional link, verify its ownership proof, compare app and CLI inventories and remove the owned link. Record the substitution, fixture manager and resulting evidence separately from Launch Services. Do not infer the Finder environment from this run.

**EVIDENCE.** Screenshots of each step, the launch method used, the account used, the fixture data, receipts showing the real account and tools were untouched, and the raw CLI and app output.

**DONE WHEN.** The clean-account journey and separate controlled operation and link checks pass on the same release artifact, with Spotlight status and every substitution recorded.

## C1 — Catalogue and read-only verification

**GOAL.** Verify all 14 detector rows and each advertised read-only capability on the release candidate.

**FILES.** `docs/capability-matrix.md`, `docs/catalogue-identities.md`, `README.md` and named fixture and test files in the brief.

**DO NOT TOUCH.** Product source, registry, grants, CLI grammar and ownership or mutation contracts. Stop for an owner decision on any failed claim. Keep registry-derived cells intact until an authorized revision. Interim disclosures belong only in known limits and the README.

**ACCEPTANCE.** Map each [capability matrix](../docs/capability-matrix.md) row to its registry identity, layout, package managers, PATH winner, version and supported ownership checks. Run the packaged app or bundled CLI on disposable positive and missing or ambiguous fixtures. For each latest-check segment record the manager, provenance, request or refusal, expected answer and observed result. A positive query needs a fresh response through the candidate’s normal probe path. A cache hit or generic offline error cannot prove it. Exercise unknown provenance and offline behavior separately, including no PyPI request for unsupported pip/pipx provenance. Record synthetic layouts as synthetic.

**EVIDENCE.** Keep a row per capability with candidate identity, inputs, expected and actual results, raw output and any matrix diff. Label real managers, fake executables, controlled endpoints, injected hosts and unit tests separately. A test host, injected registry or `CapabilityMatrixTests` alone cannot establish shipped behavior. Link each mutation cell to its required C2 case.

**DONE WHEN.** The coordinator reproduces all read-only results and every row is accounted for. Any unverified claim blocks acceptance.

## C2 — Operation safety

**GOAL.** Exercise Update and Uninstall separately on every granted installation type using the release app.

**FILES.** Only the disposable fixture and test files named in the brief, plus known-limit disclosures in `docs/capability-matrix.md` and `README.md`.

**DO NOT TOUCH.** Personal installations, registry, grants, product code, CLI grammar and mutation contracts. Stop on a failed grant and return it to the owner under D-021. No quiet withdrawal or weakening of a safety rule.

**ACCEPTANCE.** Compare this list with [acceptedOperations](../Sources/AgentLensCore/Detectors/DefaultDetectors.json) before testing. Stop on drift. Each cell requires an independent successful lifecycle on a fresh disposable installation.

| Registry ID | Manager | Update | Uninstall |
|---|---|---|---|
| codex | npm | Required | Required |
| hermes | homebrewFormula | Required | Required |
| aider | homebrewFormula | Required | Required |
| goose | homebrewFormula | Required | Required |
| kiro-cli | homebrewCask | Required | Required |
| hermes | uvTool | Required | Required |
| aider | uvTool | Required | Required |

For every cell, prove ownership, inspect the preview, cancel and verify zero mutation. Start a fresh preview, confirm, capture the exact manager invocation and exit, check receipts and reconcile the rescan with the expected version or removal. Separately change ownership or target identity between preview and confirmation and require refusal before mutation. Exercise manager failure and recovery per manager, verify unrelated installations remain unchanged, and check whole-cask companion-app disclosure plus refusals for app artifacts and uninstall stanzas.

**EVIDENCE.** Record one row per cell and separate control results. Capture release-app transcripts, isolated real-manager receipts, before/after manifests, sandbox boundaries and denied-access evidence. Document any controlled network substitution. A simulated manager or instrumented host can supplement the evidence but cannot alone prove a successful real operation. If isolation or an actual candidate path is unavailable, stop and record the gap.

**DONE WHEN.** The coordinator independently verifies all seven pairs, 14 successful lifecycles and every negative control, and joins these results to C1. No failed claim can pass by disclosure alone.

## D — Native workflow, accessibility and startup performance

**GOAL.** The complete native workflow passes on the release candidate, including the keyboard-only requirement, and the startup figure is honestly measured.

**FILES.** No product source unless a defect is found; accessibility and menu wording fixes return as revision briefs. One exception is authorized explicitly: the M16 timing method — a test-only AppKit timing view applied to a disposable source copy built with `--configuration release` from the candidate's commit — is permitted, and only in that disposable source copy, never in the shipped product. The instrumentation diff is listed with the result, the figure is labelled an instrumented release build, and the orchestrator runs and records the measurement.

**DO NOT TOUCH.** No system preference is changed and left changed. Any accessibility setting used for measurement (Full Keyboard Access, VoiceOver, appearance) is restored and the restoration is recorded. No personal installation is touched.

**ACCEPTANCE.** On the release candidate, using native Accessibility rather than a simulator: the full workflow runs from launch through scan, diagnosis, the path actions, the saved-inventory launch path, both Settings switches, the menu-bar item and quit.

Rerun the M8/M12 keyboard-only requirement. Tab reaches all four path buttons and Space activates each. Copy Selected matches the independently prepared symlink path byte for byte and Copy Resolved matches the independently prepared canonical target path byte for byte. Record separate expected and observed SHA-256 values for each pair. The two expected paths must differ. Verify that Reveal Selected and Reveal Resolved select the exact symlink and canonical target in Finder, and category-list traversal works — with the clipboard and the fixture restored afterwards.

The native status-item menu is walked on the same fixture M16 says renders `0 updates` after the update-answer coverage correction, and its update-count wording recorded, closing the M16 gap.

Startup is measured on the optimized candidate with the authorized M16 method, from Swift app entry to the first visible saved summary, with at least three samples on this machine and every endpoint and sample count recorded. Only a sample strictly below 300 ms meets the target. Any sample at or above 300 ms is a miss and is disclosed in M16's terms — the endpoint is not weakened, no sample is discarded and none is re-run to improve the figure. A figure measured on an instrumented copy is reported as such and never presented as a plain release-build measurement.

VoiceOver captions are captured for the primary controls, and light and dark appearance plus a narrow window are recorded. The large-text pass M12-F left partial is either completed here or listed in the acceptance record as an uncovered requirement with its reason; it is not silently dropped.

**EVIDENCE.** The Accessibility transcripts, the keyboard-only matrix, the menu-walk screenshot, the timing samples with their endpoints and machine, and the recorded restoration of every changed system setting.

**DONE WHEN.** The native workflow, keyboard checks, VoiceOver, appearance, layout and restoration checks pass on the optimized candidate. The menu shows `0 updates` on the specified fixture. Record the large-text result or its explicit limitation and report all instrumented samples, disclosing any miss.

## E — User documentation, notices and dependency inventory

**GOAL.** Someone who has never seen the repository can install and use the app from the documentation alone, and every support claim is true.

**FILES.** `README.md`, `docs/` (installation and everyday use, troubleshooting, privacy and safety, contributing, notices), `LICENSE`, and the screenshots they reference.

**DO NOT TOUCH.** Historical walkthroughs and acceptance records — they are immutable evidence. The detector registry and capability matrix content are not edited here; C1 and C2 own that.

**ACCEPTANCE.** Verify the following against the actual candidate.

- Describe the unsigned local build, copying to Applications, first launch, optional Terminal link, removal and troubleshooting. Record the observed quarantine state, launch method and prompts. Explain that origin, macOS version and policy can affect first-open behavior. Avoid promising a particular dialog or a successful override. Do not instruct users to bypass security controls. Downloaded distribution belongs to M19.
- State **Apple Silicon (arm64) only, Intel/x86_64 unsupported** and **minimum macOS 14, verified on macOS 27.3 (arm64), macOS 14 not exercised in this milestone** once supported by the measurements. Include the actual Spotlight outcome and M16 and M17 limitations.
- List saved inventory, preferences, metadata caches, CLI-link receipts and ownership witness. Apply the network disclosure in Product and safety decisions, including the distinction between app requests, package-manager downloads and third-party scripts. Verify each claim against code and observed behavior.
- Include the MIT notice, registry and fixture contribution guide, the status of public invitations and a dependency inventory verifying zero external package dependencies. Distinguish external tools invoked at runtime.
- Capture real release screenshots. Run every documented command as written in isolated fixtures and record output. Stop on unsafe or unverifiable instructions.

**EVIDENCE.** The documentation diff, the screenshots, and the transcripts of every documented command.

**DONE WHEN.** A reviewer who has not seen the repository can follow the documentation to a working launch, and no support statement exceeds what the evidence covers.

## F — Combined acceptance and delivery

**GOAL.** The milestone closes with an exact-SHA green run, a complete evidence table and an honest limitations list.

**FILES.** The acceptance record `walkthroughs/M18-acceptance.md`, the milestone log entry in `DECISIONS.md`, and the status lines in `README.md`, `ROADMAP.md` and `briefs/README.md`. `.github/workflows/ci.yml` is writable only to ratchet the CI floors upward, never downward. Any product defect requires a separate revision brief and renewed acceptance.

**DO NOT TOUCH.** Historical evidence. No public release, no publication, no tag, no merge without the owner's decision.

**ACCEPTANCE.** Use a clean isolated checkout at the candidate SHA. Run from its root with disposable `HOME`, `ZDOTDIR`, `TMPDIR` and build caches. Unset both Agent Lens test overrides. For Swift, unset `CFFIXED_USER_HOME` and verify the parent and minimal child resolve the same denied cache path. Require zero failures and skips.

```sh
unset AGENT_LENS_TEST_SCRATCH AGENT_LENS_TEST_PRODUCTS CFFIXED_USER_HOME
swift build
swift test --no-parallel
python3 scripts/check-core-ui-imports.py
python3 scripts/check-core-ui-imports.py --source-root Sources/AgentLensAppSupport
python3 Tests/Packaging/test_build_dev_app_accessor.py
python3 Tests/Packaging/test_core_ui_imports.py
git diff --check
```

If Command Line Tools fail before tests with `TestingMacros … plugin not found`, use the [documented invocation-local workaround](../docs/CONTRIBUTING.md#local-gates) once. Retain both transcripts. Hosted CI must pass without this flag.

Set `DEBUG_ROOT` and `RELEASE_ROOT` to distinct fresh absolute scratch paths meeting A’s rules. Set the disposable Foundation home for app and packaging probes only. Capture each artifact manifest immediately after building and before the packaging test.

```sh
export CFFIXED_USER_HOME="$HOME"
python3 scripts/build-dev-app.py --scratch-root "${DEBUG_ROOT:?}" --configuration debug
python3 Tests/Packaging/test_dev_app_bundle.py --app "$DEBUG_ROOT/AgentLensApp-debug.app"
python3 scripts/build-dev-app.py --scratch-root "${RELEASE_ROOT:?}" --configuration release
python3 Tests/Packaging/test_dev_app_bundle.py --app "$RELEASE_ROOT/AgentLensApp-release.app"
unset CFFIXED_USER_HOME
```

Both hosted jobs must pass on the exact final SHA. CI builds the debug app only. Keep or raise the CI floors of Core 875, AppSupport 311, total 1,186, guard fixtures 21, packaging 18 and isolation 1. Require the 18 packaging tests on each local configuration. The accessor suite has 39 local tests and no CI floor.

Always repeat A’s release relocation, denied-source and denied-build launch, path scan and warning review on this fresh bundle. Verify the architecture and deployment metadata of both executables and the app’s declared minimum. Compare the final manifest before any reuse of evidence.

Apply Evidence binding to this build. If invalidated, repeat B on the clean account and in the controlled fixture, both C1 and C2 matrices, D including fresh instrumentation from the matching source, and E including commands and screenshots. Use the same final release bundle for all uninstrumented checks. Record each difference and the exact candidate commit and artifact digest for every row.

Map every roadmap requirement and advertised capability to evidence. List all limitations together, including D-027, arm64 scope, Spotlight status, large text, M16 timing and M17 link limits. Keep final hosted run URLs and conclusions in the delivery report keyed to the pushed SHA so recording a run does not itself change that SHA. If the head moves, verify CI again and apply the evidence rules before handoff.

**EVIDENCE.** Raw transcripts of every gate, the hosted run identifier and its conclusions, the requirement-to-evidence table, and the limitations list.

**DONE WHEN.** The coordinator independently verifies all gates, both hosted jobs pass on the exact final head and the evidence table is complete. Present the result for owner review. Open a PR only when authorized. Stop before merge or release.

## Stop conditions

Stop and report instead of improvising when: the isolation of the test environment is missing or ambiguous; the candidate's identity drifts from the frozen commit; a phase needs a file outside its allow-list; a gate fails for a safety reason; a credential, entitlement, admin right or Apple ID is required; the owner's real tools, account or preferences would be affected; or a capability claim would have to be softened to pass.
