# Agent Lens

A macOS-native utility that tells you **which AI CLI tools are actually installed, where they came from, and which copy PATH resolves to**. Built in Swift 6 (D-001): an `AgentLensCore` engine plus an `agent-lens` CLI, with a SwiftUI native macOS development app added at M7.

This repository surfaces the diagnostic that no existing tool answers: when multiple copies of an AI CLI exist on your machine, which one wins — and why. See `AGENT_LENS_SCOPE.md` for the full scope and `DECISIONS.md` for settled design decisions.

The [complete application roadmap](ROADMAP.md) maps the remaining work through signed distribution. **M0–M14 are delivered to `main`.** M10 landed in PR #1 at `65f7a82` (2026-11-08). M11, the fourteen-entry catalogue, landed in [PR #2](https://github.com/Hazem-Samak/agent-lens/pull/2) at `8d07ba4` (2026-11-12). M12, the native diagnostic and operation workflow, landed in [PR #3](https://github.com/Hazem-Samak/agent-lens/pull/3) at `934a26c` (2026-11-13); hosted CI passed on that merge ([run 43444962792](https://github.com/Hazem-Samak/agent-lens/actions/runs/43444962792)). The M8 keyboard-only Copy/Reveal check is closed. Only Codex has accepted npm Update and Uninstall. M13, native Homebrew management, is delivered to `main` by [PR #4](https://github.com/Hazem-Samak/agent-lens/pull/4) at `37bf2f4` (2026-11-27); hosted CI on that merge passed ([run 45968760057](https://github.com/Hazem-Samak/agent-lens/actions/runs/45968760057)). M14, Python tool support, is delivered to `main` by [PR #5](https://github.com/Hazem-Samak/agent-lens/pull/5) at `24e3254` (2026-12-03); hosted CI on that merge passed ([run 47121240808](https://github.com/Hazem-Samak/agent-lens/actions/runs/47121240808)). The [M14 walkthrough](walkthroughs/M14-python-acceptance.md) records the disposable tests and native app confirmations. Aider and Hermes each carry the two separately authorized `uv tool` Update/Uninstall grants; pip stays read-only and the CLI has no mutation verb. M15 closed after the [Cargo feasibility review](walkthroughs/M15-A-evidence/report.md), with Cargo support deferred.

## Catalogue and contributing

The bundled catalogue's published claims are in the [capability matrix](docs/capability-matrix.md): one row per detector with tested fixture, declared packages, latest-check, Update/Uninstall eligibility, and known limits. Adding a tool on an existing layout is a data-only change; the exact files, closed vocabularies, evidence rules, and local gates are in [CONTRIBUTING](docs/CONTRIBUTING.md). Contributions are not publicly invited yet. The project is MIT-licensed (see [LICENSE](LICENSE)).

## Build and open the development app

A scratch-only, unsigned native macOS development app was added at M7. Build it locally with `scripts/build-dev-app.py` (default `debug`; `--configuration release` is also supported) into a fresh scratch root outside the repo and protected roots, e.g. under `$HOME/.hermes/cache/scratch`:

```sh
app_root="$HOME/.hermes/cache/scratch/agent-lens-$(uuidgen)"
mkdir -p "$app_root/tmp"
TMPDIR="$app_root/tmp" python3 scripts/build-dev-app.py \
  --scratch-root "$app_root/dev-app" --configuration debug
```

The builder prints the absolute `.app` path. Open it from Finder or with:

```sh
open "$app_root/dev-app/AgentLensApp-debug.app"
```

M7 source and acceptance documentation are delivered on `main` in commit `36a3f1c`. The app remains local development only: unsigned, with no signed/notarized app distribution or public release. See [walkthrough](walkthroughs/M7-first-ui.md) for the measured implementation/acceptance walkthrough, including debug/release builder command shapes and the packaging trust boundary.

M8 adds **Copy Path** and **Reveal in Finder** for the selected executable entry and its recorded resolved target in tool details. Independent automated gates and two final reviews passed; the user approved the UI and Git delivery on 2026-10-18. Keyboard-only activation was unverified at that delivery and was closed later as the M12-F gate. See the [M8 walkthrough](walkthroughs/M8-path-actions.md) and the [M12 acceptance record](walkthroughs/M12-combined-acceptance.md).

M9 adds category/declared-package/official-link metadata, explicit **Verify Installation** for supported npm-global/Homebrew-formula layouts, and **Canonical Installation Versions** in Diagnostics. Separate copies keep their own versions; aliases share one observation. Source hints and package declarations are not ownership proof. Verification can return a neutral Unknown and does not enable Update or Uninstall. See the [M9 acceptance record](walkthroughs/M9-verified-installations.md).

This unsigned development app includes the real `agent-lens` executable in `Contents/MacOS`. Building or opening the app leaves your PATH unchanged. There is no signed installer, DMG, Homebrew cask or app updater yet.

## Use the bundled CLI in Terminal

For a one-time scan, run the bundled executable directly. Adjust the path if you moved the app.

```sh
"$app_root/dev-app/AgentLensApp-debug.app/Contents/MacOS/agent-lens" scan --offline
```

To use the shorter command, put the app where you plan to keep it first. A link into a temporary build directory breaks if that directory is cleaned up.

1. Open **Settings → Terminal**. Review **Link path** and **Target**, then choose **Install Command-Line Link**. Agent Lens creates one command link without editing shell startup files or asking for administrator privileges.
2. In a new Terminal window, run `command -v agent-lens`. Check that it prints the link path you approved. If the result differs, inspect your shell's PATH and aliases before running the command.
3. Run `agent-lens scan --offline`. This reads the same bundled catalogue as the app. Rescan in the app to compare live results from the same login environment.

**No destination available?** Agent Lens looks for an existing directory on the captured login PATH that you own, can search and write to, and that other users cannot write to. Choose a real directory on the same volume as your Application Support folder. A symlinked bin directory or a failed shell capture cannot authorize installation. If needed, set up a personal bin directory in your shell yourself, then choose **Rescan**. **Check Link Status** checks the filesystem using the current session's PATH.

**Already exists?** Any existing `agent-lens` entry on PATH blocks installation, including a dangling link or a link to the same app. Agent Lens leaves it alone. Check who manages that entry before changing it. You can keep it and use the full bundled path instead.

**Moving or deleting the app?** Choose **Remove Command-Line Link** first and wait for completion. Only the verified link and its ownership files are removed. Moving the app first can leave the old link dangling. Open the moved app, remove the recorded link explicitly, then install a new link if desired. Deleting the app does not run an uninstaller.

Agent Lens keeps a receipt and a second name for the same symlink under `~/Library/Application Support/AgentLens/CLILink/`. Clearing cached metadata leaves these intact. A replacement link has a different identity even if it points to the same target. If proof is missing, inconsistent or interrupted, Agent Lens refuses automatic repair or removal. Review the paths in Settings and preserve any reported recovery file. Avoid deleting the whole folder. See the [M17 checks and limitations](walkthroughs/M17-acceptance.md).

From a checkout, `swift run agent-lens scan --offline` remains available without a link.

## Saved inventory and background checks

The Overview shows the last saved inventory with its observation time while a local scan runs. It replaces the summary when fresh inventory arrives. If the scan fails, the previous summary stays visible with the failure and a Rescan action. Ownership checks and package actions use the current inventory.

The saved summary uses `~/Library/Caches/AgentLens/inventory-display-v1.json`. It stores display counts, an observation time, a degraded-environment flag and installed catalogue IDs. Update metadata has separate cache files. The CLI provides its own live diagnostics.

In Settings, **Show Agent Lens in the Menu Bar** adds an optional summary of known updates and PATH conflicts. With the item enabled, closing the main window keeps Agent Lens running. Open Agent Lens from the status menu or Dock to return to the same session.

**Check for updates automatically** is a separate, default-off setting. Enabling it starts a daily interval while Agent Lens is running. The check reports availability through the same cache-eligible path as Check Updates. While a scan, confirmation, or package operation is active the check waits and is retried about a minute later. Settings shows when the current session last finished a manual or automatic check, and says so plainly when that check could not answer for an installed tool. [M16 verification](walkthroughs/M16-acceptance.md).

## Usage

```sh
agent-lens scan                      # local inventory and PATH diagnostics; no update checks
agent-lens scan --check-updates      # add update status; uses a valid six-hour cache when present
agent-lens scan --refresh-updates    # bypass the caches and re-query Homebrew and npm
agent-lens scan --offline            # local inventory only; no update probe, no cache read
agent-lens verify-installation codex # explicit read-only ownership check for the selected installation
agent-lens debug-env                 # show the login-shell environment used for discovery
```

The three `scan` update flags are mutually exclusive. Invalid syntax prints usage to stderr and exits 1.
The `VERSION / UPDATE STATUS` section follows PATH diagnostics and declared detector metadata. Status values are
`up to date`, `update available`, or `unknown` with a neutral reason. Plain `scan` and `--offline` do
not run manager queries or read/write update metadata; `--check-updates` uses valid cached metadata
when available, while `--refresh-updates` bypasses it.

`verify-installation <registry-id>` accepts `codex`, `opencode`, `grok`, `claude`, `gemini`, `cline`, `hermes`, `aider`, `goose`, `kiro-cli`, `omp`, `agy`, `dsh`, or `qodercli`, scans that tool locally, then explicitly verifies supported npm-global/Homebrew-formula ownership. Unknown is a valid result (exit 0); invalid syntax or an unknown registry ID exits 1 before manager queries. The native app offers the same explicit action in tool details. No manager verification runs automatically during launch, plain scan, offline scan or rescan.

Local version measurement executes the discovered tool with its validated literal argument array. Diagnostic scans query each canonical target at most once, sequentially, with up to 3 seconds per query and a 10-second monotonic aggregate probe budget per tool. Remaining targets stay visible as budget-exhausted unknowns. Process cleanup and filesystem work can extend wall time; this is not an atomic filesystem freeze. A detected identity change invalidates the value, and a changed selected executable cannot retain a known selected version.

## Confirmed npm Update

For a selected, verified **npm-global** installation whose current status is `update available`, the native app can prepare a fresh exact update preview. Preparation re-verifies ownership, the public npm route, and the current `latest` metadata without reading or writing the update cache. The preview shows the installed and exact target versions, package, registry/tag, manager, prefix, working directory, effect, and literal argv.

Cancel releases the owned operation scratch with no process. Confirm performs a fresh local scan plus complete ownership/registry/metadata and operation-root revalidation, then runs one exact-version global install with the verified manager. Lifecycle scripts may run under npm policy; Agent Lens does not sandbox them and claims no rollback or atomicity. After any launched operation the app rescans locally and verifies the resulting installation; exit zero alone is not success. stdout and stderr remain separate, bounded, and in memory.

There is no update mutation CLI command. Update remains unavailable for standalone, ambiguous, unverified, custom-registry, prerelease, non-newer, or offline cases. Homebrew formula and cask updates are covered in [Confirmed Homebrew Update](#confirmed-homebrew-update).

Implementation and local verification evidence: [M10-C implementation](walkthroughs/M10-C-implementation.md).

## Confirmed npm Uninstall

For a selected npm-global installation with a current **Verify Installation** result, the native app can prepare an exact uninstall preview. Preparation repeats full live ownership verification; the displayed verification result is never authority. The preview shows the package, verified prefix and installation root, the locally tool-reported version (or `unavailable`), the public-registry pins, working directory, effect, and literal argv. It does not query latest metadata and does not read or write either update cache.

Cancel releases the owned operation scratch with no process. Confirm repeats a fresh local scan and complete ownership/proof/operation-root comparison, then runs one literal global `npm uninstall` with the verified manager and prefix. npm v7+ does not run uninstall lifecycle scripts; Agent Lens adds no script-policy override. Dependency directories, caches, configuration, logs, and other installations outside the verified package are not intentionally targeted and may remain. Removal may leave a dangling alias residue or reveal another PATH winner; both are reported.

After any launched removal the app rescans locally. Exit zero alone is not success: the exact recorded package directory must be observed absent and the selected target released, with no failed observation. A replacement directory, unreadable prefix, still-live target, nonzero exit, timeout, or cancellation is never reported as clean removal. The destructive sheet keeps Cancel as the default action; closing the window or quitting cancels and joins a launched operation and performs bounded reconciliation.

Uninstall shares one mutation gate with Update; Update and Uninstall cannot run concurrently. There is no uninstall mutation CLI command. Uninstall remains unavailable for pip, standalone, ambiguous, unverified, unprotected-source, or ungranted `uv tool` cases. Homebrew formula and cask uninstalls are covered in [Confirmed Homebrew Uninstall](#confirmed-homebrew-uninstall), and the granted uv tool cases in [Confirmed uv tool Uninstall](#confirmed-uv-tool-uninstall).

Implementation and local verification evidence: [M10-D implementation](walkthroughs/M10-D-implementation.md).

## Confirmed Homebrew Update

For a selected, **verified** Homebrew formula or supported cask whose status is `update available`, the native app can prepare an exact update preview. Verification is the manager's own evidence: a declared package is a candidate, never ownership proof and never permission to run a manager command. The preview shows the installed and target versions, the full package identity (the formula's full name, or the cask token and its tap), the manager prefix and cellar, the working directory, the effect, and the literal argv.

The support class is narrow by design. A formula update runs `brew upgrade --formula --yes <full_name>`; a cask update runs `brew upgrade --cask --yes <full_token>`. Only CLI casks qualify. A cask whose fresh manager metadata declares an uninstall stanza, an app artifact, a disabled state, a `:latest` version, or a self-updating state is refused with a typed reason before any mutation process starts. Ownership of an app-bundle cask can still be verified diagnostically — verified ownership is not mutation eligibility.

Cancel releases the owned operation scratch with no process. Confirm revalidates the live proof, the pinned state, the support class and the operation root, then runs exactly one Homebrew command. Every mutation runs in its own session with no controlling terminal, so no interactive prompt can block it, and Homebrew's own automatic update, analytics, install cleanup and autoremove are disabled for the run; an upgrade additionally suppresses Homebrew's outdated-dependents check so dependents are not upgraded as a side effect. The operation is bounded to 900 seconds.

After any launched operation the app rescans locally and reconciles the result; exit zero alone is not success. stdout and stderr remain separate, bounded, and in memory. The shipping CLI stays read-only: there is no Homebrew mutation verb in `agent-lens`.

Implementation and local verification evidence: [M13 combined acceptance](walkthroughs/M13-combined-acceptance.md).

## Confirmed Homebrew Uninstall

For a selected, **verified** Homebrew formula or supported cask, the native app can prepare an exact uninstall preview. It shows the full package identity, the manager prefix and cellar, the installed version, every installed keg, the working directory, the effect, and the literal argv: `brew uninstall --formula <full_name>` or `brew uninstall --cask <full_token>`.

The support class is the same as for Update: only CLI casks qualify, so a cask with an app artifact or an uninstall stanza is refused with a typed reason before any mutation process starts. Uninstall is otherwise more permissive than Update — a deprecated, disabled, `:latest` or self-updating cask can still be removed, because removal stays valid for those states — but a pinned cask is refused and needs a new preview.

The preview states the whole-cask consequence: removal targets the whole named cask, including every verified installed command-line artifact, and **cask removal may remove a companion app, not only the selected CLI**. The zap step is never run — Agent Lens does not ask Homebrew to clean the configuration and caches that zap names, so zap-listed files survive.

Cancel releases the owned operation scratch with no process. Confirm revalidates and then runs exactly one Homebrew command under the same suppression environment and session rules as Update. Homebrew's dependent refusal is surfaced honestly and never bypassed: Agent Lens does not use `--ignore-dependencies` and does not retry. Uninstall removes the linked keg only; older kegs of the same formula may remain installed but unlinked, and the result reports them as disclosed residue rather than claiming the formula was completely removed. An interrupted or failed removal may leave a partial state that must be re-observed.

After any launched removal the app rescans locally and reconciles the result; exit zero alone is not success. The shipping CLI stays read-only: there is no Homebrew mutation verb in `agent-lens`.

Implementation and local verification evidence: [M13 combined acceptance](walkthroughs/M13-combined-acceptance.md).

## Confirmed uv tool Update

For a selected, **verified** `uv tool` installation on one of the two granted entries (`aider`,
`hermes`) whose status is `update available`, the native app can prepare an exact update preview.
Ownership proof is the uv receipt and the manager's own roots, never the declared package name: the
environment must resolve inside `uv tool dir`, the selected script must be the environment's managed
shim, and a fresh proof binds the package, environment directory, shim, base interpreter and
receipt settings. A declaration alone, a verified copy without a grant, or a grant without a
declared candidate is never sufficient.

The support class is narrow. Update runs exactly one command —
`uv tool upgrade --no-config --no-progress --no-python-downloads --python <verified interpreter>
<environment>` — with `UV_TOOL_DIR` and `UV_TOOL_BIN_DIR` bound to the verified roots, ambient uv
configuration disabled, and no `--all`, force, reinstall, second package or index flag: the index is
the one the receipt already bound. The app refuses to start the upgrade and reports the reason when the
effective source is a custom index, a direct URL/VCS source or unknown provenance; when any receipt
requirement carries an exact pin (`==` or `===`); when the receipt, channel or settings are
unsupported; when no newer stable PEP 440 candidate satisfies the primary requirement and the
observed interpreter's `Requires-Python`; or when live evidence drifts between preview and
confirmation. The preview names the environment, interpreter, receipt constraints and the literal
argv; it never promises a version.

Cancel releases the owned operation scratch with no process. Confirm revalidates the live proof,
roots, configuration and interpreter, then runs the command under the shared mutation gate, bounded
to 180 seconds. After any launched operation the app rescans and reconciles: success requires exit
zero, intact identity and constraints, and a strictly newer supported PEP 440 version. Version
equality, a downgrade, an incomparable version, verification loss, cancellation and timeout are
never reported as success, and a failed command may have mutated state.

## Confirmed uv tool Uninstall

For the same selected, verified uv tool installation, the app can prepare an exact offline
uninstall preview naming the environment and every receipt-managed shim it may remove. Confirmation
revalidates ownership and runs `uv tool uninstall --no-progress <environment>`, bounded to 60
seconds. It needs no registry access and does not care about pins.

After any launched removal the app rescans: clean removal requires the named environment to be gone
and every managed shim accounted for. A shim replaced by another manager is reported and never
deleted, a still-present or partially removed state is reported as observed, and a remaining copy of
the executable on a different path is disclosed rather than hidden. Cancel, nonzero exit and
timeout are never clean removal.

The standalone `hermes` wrapper and every pip/pipx installation are out of scope: they are
informational. A verified pip or pipx installation is a **read-only diagnostic** with environment
root, environment kind (venv, pipx, PEP 668 externally managed, shared prefix), Python interpreter
and installed package version — never a mutation affordance. The shipping CLI stays read-only:
there is no uv or pip mutation verb in `agent-lens`.

Implementation and independent verification evidence: [M14-G acceptance](walkthroughs/M14-python-acceptance.md).

## Update status limitations

- **Homebrew formulae**, **supported Homebrew casks**, **npm-global** tools and conditionally
  **uv tool** tools are checked. An npm tool
  is only checked when its installation ownership and its effective registry were verified in the same
  probe stage; standalone, unsupported managers, and npm tools whose ownership or registry could not
  be verified show `unknown`.
- Python tools are checked only when local proof is affirmative. A uv tool copy needs a receipt that
  records the single supported public default index (`https://pypi.org/simple`, default, simple,
  `explicit = false`, no direct source); an ordinary implicit uv index, a custom index, a direct or
  VCS source and unknown provenance make **no** request and stay `unknown`. Every currently
  supported pip/pipx layout carries unknown index provenance, so it performs no PyPI request and no
  cache access. Candidate releases are filtered against the observed interpreter's `Requires-Python`;
  when only newer releases need a newer Python, the status is `unknown` with an interpreter reason
  and nothing newer is recommended. A compatible candidate is release metadata, not a promise that
  uv's resolver or constraints will install it. Python metadata is reused for six hours from a
  separate document (`~/Library/Caches/AgentLens/pypi-update-metadata-v1.json`, schema 1, capped at
  1 MiB) keyed by normalized package name and interpreter version.
- Latest values are **the latest known to Homebrew metadata**, not guaranteed newest upstream releases. The
  checker never runs `brew update`, so the displayed time is the observation time, not an upstream refresh time.
- For a cask, the latest value is the manager's own verdict from bounded `brew info` and `brew outdated`
  queries — Agent Lens has no cask version comparator. A `:latest` cask, a self-updating cask, a disabled
  cask and inconsistent metadata are `unknown`, never "up to date", and a pinned cask reported as outdated
  still counts as an available update and is labelled pinned; that does not authorize updating it.
- For npm the latest value is the public registry's `dist-tags.latest` for the package recorded by the
  verified installation, read with a bounded `npm view` against the pinned public registry; prerelease and
  unsupported version text stays unknown.
- Homebrew metadata is reused for six hours (`~/Library/Caches/AgentLens/update-metadata-v1.json`). The JSON
  document is schema 3, capped at 1 MiB, and stores only validated successful selected-formula metadata;
  status is recalculated from the current local version and selection. Keys include verified manager,
  formula, selected-target, and probe-context identities; context is stored as a stable digest, not raw
  environment values. Invalid or older-schema documents are cache misses.
- npm metadata is reused for six hours from a **separate** document
  (`~/Library/Caches/AgentLens/npm-update-metadata-v1.json`, schema 1, capped at 1 MiB) so an npm result can
  never be read as, or overwrite, a Homebrew result. Its keys bind the tool, package, registry, tag, verified
  manager and selected-target paths and fingerprints, installation root, ownership-proof fingerprint and a
  stable probe-context digest — never raw environment values. Only fully validated successful observations are
  stored; an ambiguous or unverifiable identity is a cache miss, never a guess, and is repaired only by that
  tool's own newly verified metadata.
- Verified cask metadata is reused for six hours from a third, **separate** document
  (`~/Library/Caches/AgentLens/cask-update-metadata-v1.json`, schema 1, capped at 1 MiB). It is never an
  extension of the formula or npm documents, never supplies a formula or npm lookup, and never authorizes an
  operation. Only successful, unambiguous comparisons are stored; an unknown or ambiguous cask result is never
  cached.
- The npm registry-config, metadata and version invocations each run with their own private cache and log
  directory under the app-owned scratch base, and that directory is removed when the invocation returns; npm
  never writes your own cache or configuration, and no probe reads or writes a project's `node_modules`. If
  that cleanup cannot be completed safely, the result is reported as unknown instead of being published.
- Unsupported version formats (dates, `HEAD`, `1.x`, malformed text) remain unknown, keeping the local text.
- Generic process failures remain `unknown` (`probeFailed`); network or rate-limit reasons are used only
  with explicit policy or typed evidence. No failure is guessed to mean “up to date.”
- Update checking never installs, upgrades, uninstalls, pins, relinks a tool, refreshes Homebrew metadata,
  or changes any npm registry configuration.

## Tests and fixture safety

Run `swift build` and `swift test`. M6 integration fixtures use `AGENT_LENS_TEST_SCRATCH` when it is
nonempty, otherwise the standard macOS `TMPDIR`; they fail closed if neither supplies an authorized,
writable root. `AGENT_LENS_TEST_PRODUCTS` is optional and, when set, names a **directory** containing a
regular executable `agent-lens`; it is also the single configuration root from which Core probe
compilation/linking resolves its module and objects in either build layout. Tests use synthetic
tools/managers and must not change installed tools or the real Agent Lens cache.

### Check commands

```sh
python3 scripts/check-core-ui-imports.py        # D-002: no SwiftUI/AppKit imports in AgentLensCore
python3 scripts/check-core-ui-imports.py --source-root Sources/AgentLensAppSupport
python3 Tests/Packaging/test_build_dev_app_accessor.py
python3 Tests/Packaging/test_core_ui_imports.py # behavioral fixtures for that guard
swift build
env -u CFFIXED_USER_HOME swift test --no-parallel  # inherit TMPDIR, leave both test overrides unset
python3 scripts/build-dev-app.py --scratch-root <fresh-root> --configuration debug
python3 Tests/Packaging/test_dev_app_bundle.py --app <fresh-root>/AgentLensApp-debug.app
```

`--no-parallel` keeps the real-process timing bounds meaningful. The Core/UI guard exits nonzero on a
forbidden import and reports path and line; `--source-root` lets its fixtures inspect a disposable copy
instead of the real `Sources/AgentLensCore`.

The login-shell capture probe runs as `-l -i +m -c` so login and interactive startup still load the
shell rc files, while interactive job control cannot make the probe stop on terminal job-control
signals when the CLI is launched from a terminal. The suite includes a `/usr/bin/script`-backed PTY
regression for the production capture seam in `ShellEnvironmentResolverTests`. When changing shell
capture, run the full suite both normally and from a controlling terminal; the terminal-context
baseline repair evidence is in [M10-C-R1](walkthroughs/M10-C-R1-baseline-repair.md).

### Default TMPDIR and the two overrides

Leave `CFFIXED_USER_HOME` unset for the Swift suite. The CLI integration tests drop it in their
child processes. A parent-only override can cause the sandbox to protect the wrong cache.
See the [test isolation guidance](docs/CONTRIBUTING.md) before running these checks.

With `AGENT_LENS_TEST_SCRATCH` unset (or empty) the fixtures use the inherited `TMPDIR`. With neither
set they fail closed. An explicit scratch root is an operator-authorized base for new uniquely named
children only; it is never a cleanup target. `AGENT_LENS_TEST_PRODUCTS` is optional and must name a
**directory** containing a regular executable `agent-lens` — an invalid value fails loudly rather than
using another build.

On the workstation where these fixtures were measured, `TMPDIR` is spelled `/var/folders/.../T/`, an
alias of `/private/var/folders/.../T/`, and the sandbox profile written for the CLI launch seams must use
the **physical** spelling for denial to take effect: in that observation the Seatbelt profile matched
physical pathnames only. This is measured behavior on that machine, not a claim about every macOS
release or every sandbox consumer. Accordingly the fixture scratch root keeps the display spelling for
its returned and asserted paths (`cliScratch` returns `/var/...`), while the profile receives the
`realpath(3)`-resolved physical spelling. Foundation's `resolvingSymlinksInPath()` returned the
un-resolved `/var/...` spelling in that same observation, which is why it is not used to build the
profile. The sandbox decoy proves mechanism behavior at its measured path; it is not a direct syscall
guarantee about the personal cache. The two-run `--check-updates` test is indirect no-reuse evidence
(six manager queries), not proof that every cache access was blocked.

### Continuous integration and its limits

The build, tests and packaging job in `.github/workflows/ci.yml` runs on `macos-15` with `DEVELOPER_DIR=/Applications/Xcode_26.3.app/Contents/Developer`,
no caches, no dependency install, read-only permissions and a 30-minute budget. It builds, runs the
guard and its fixtures, an early isolation capacity gate, the full suite with `--no-parallel`, the debug app
build and all 18 packaging checks. The `macos-15` label is a mutable image: the job records the observed
versions rather than assuming them. Requiring the check in branch protection is a separate
repository-settings action and is not covered here.

Each of those seven gates runs through a runner-temp helper that keeps the producer's raw stdout and
stderr in separate receipts, records the producer exit verbatim, and then runs a generated count
verifier that writes a per-gate metrics JSON. The step's effective exit is the producer's nonzero exit
unchanged, otherwise the verifier's exit, so a producer failure and a count-verification failure stay
distinguishable. The M17 thresholds come from the full local run. The verifier accepts either a
combined Swift Testing summary with at least 1,186 tests or two component summaries meeting
both the Core and AppSupport minimums (875 and 311) and the same overall minimum. Both layouts
require named tests for the registry, schema, queries, login shell, link replacement and Settings
status to pass. The isolation gate requires at least one case, the guard requires 21 fixtures
and packaging requires 18 tests. XCTest's `Executed 0 tests` wrapper is not counted as Swift
Testing cases. Failed events, skips and contradictory summaries fail verification.

Two component summaries are matched to floors by count, not emission order; they are not attributed
to a target by position. Combined mode reports only the observed combined count, without inventing
separate target totals. Parsing searches both captured streams; a summary split mid-line across
streams fails closed. The summary step reports passed / failed / NOT RUN, counts and elapsed time,
and fails when required evidence is missing.

The separate real-uv job provisions pinned uv 0.13.10, builds the checkout, then drives
the shipping Swift workflow through the disposable fixture and loopback index. It requires
at least 124 fixture checks and 95 app-host checks, all four Aider and Hermes mutations to
succeed, and zero upstream connections. The host applies fixture grants in memory. The
verifier separately checks the grants in the packaged catalogue. The workflow uploads
the evidence it collected on success or failure.
The [M14 walkthrough](walkthroughs/M14-python-acceptance.md) records the native macOS
Accessibility verification separately.

Local tooling note (this workstation only, not a supported CI command): where Swift Testing macro
discovery is intermittent, the invocation-local fallback adds `-Xswiftc -load-plugin-library -Xswiftc
/Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing/libTestingMacros.dylib` together
with `--build-system swiftbuild`. CI uses native macro discovery and must pass on its own.

The final M9 gate passed all 329 Swift tests with `--no-parallel` and 9 packaging checks; no assertion was loosened or test skipped. An unchanged M6 real-process timing bound had failed under worker parallel load. Those are historical M9 results. M10-A subsequently passed all seven hosted gates on implementation commit `f442aa2`, including 406 Swift tests and all nine packaging checks; the closeout commit `b667be6` also passed CI. See the [M10-A acceptance record](walkthroughs/M10-A-acceptance.md) and [closeout run](https://github.com/Hazem-Samak/agent-lens/actions/runs/40390296000). M10-B subsequently passed all seven exact-SHA hosted gates at `72ffb1e`, including468 Swift tests,21 guard fixtures and9 packaging checks; see the [M10-B acceptance record](walkthroughs/M10-B-acceptance.md).

M10-B planning is [frozen after council review](walkthroughs/M10-B-planning.md). Qwen3.8-Flash/Qoder completed implementation; the coordinator made and verified the bounded River review corrections. The Qwen Flash review is supplemental because it used the implementer’s model/provider. [River Pi DeepSeek V4.1 Flash1017 independently reviewed and rechecked](walkthroughs/M10-B-river-review-r2.md) the corrected candidate: PASS, no blockers or required changes. The user-authorized feature-branch delivery is implementation commit `72ffb1e`; [hosted run40558867751](https://github.com/Hazem-Samak/agent-lens/actions/runs/40558867751) passed all seven gates at that exact SHA. See [acceptance and retained receipts](walkthroughs/M10-B-acceptance.md). The [bounded brief](briefs/M10-B-npm-latest.md) covers latest metadata/caching only; M10-C/D remain separate.
