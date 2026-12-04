# M14-G disposable Python acceptance

> **Delivery update (2026-12-04).** [PR #5](https://github.com/Hazem-Samak/agent-lens/pull/5) merged
> to `main` on 2026-12-03 at `24e3254`. Hosted CI on that merge passed
> ([run 47121240808](https://github.com/Hazem-Samak/agent-lens/actions/runs/47121240808)). Statements
> below that place acceptance on the milestone branch were true at acceptance and are historical.
> The merged milestone head is `1a82fea`. `milestone/m14-python` is fully contained in the merge
> and is removed locally and on origin at the close of the delivery record in `DECISIONS.md`. Any
> release remains a separate owner decision, which this record does not authorize. M15 is not
> authorized.

**Accepted on the milestone branch.** Product behavior was tested on accepted M14-F
`b8e2dc34258e46b97d6c973fb899e72d6052dc93`. The final fixture code exercised
below is `75d49040c7b37a7fbf39423fded10ec8a1aa5951`, based on
`430e606eff8379bda7680b949d9fdd21ce9c983f`. Product sources, CLI and shipped
registry are byte-identical to F. The fixture registry carries its temporary
grants only in memory.

## Independent reviews and corrections

GLM reviewed the initial G candidate `2b0705f`. MiniMax identified that its
cache observer read the wrong file and accepted empty before/after facts. The
orchestrator also reproduced nested macOS sandbox refusal and found the initial
native staging reused a fixture that the headless flow had already mutated.
Both reviewers passed the corrected `07089d8` candidate, which binds the
production cache URL, compares complete sibling facts and manifests, uses a
real retired confirmation token, verifies the live cross-target witness, and
stages a fresh independent native session with a test-only command broker.

The first window-based trial exposed an additional transport limit. The
broker's 16-argument limit refused the valid 19-argument PyPI request. The
final fixture allows the bounded request and still checks the exact operation
arguments. The boundary self-check now exercises the production PyPI fetch
from the sandboxed app program. The failed trial was retained separately.
The exact final fixture was rebuilt and replayed below.

## Headless and build evidence

| Gate | Observed |
| --- | --- |
| Product build and full Swift suite on the same product/test tree | All four products built. 862 Core plus 184 AppSupport tests passed with zero failures or skips. Four regression anchors passed. |
| Packaging on the identical F debug app | 10 tests passed. Exact Python declarations and the existing Homebrew grants were present. There were zero uv or pip grants. |
| Fixture self-tests | 23 Python checks passed. Separate Swift guard probes refused existing output files, hard links, FIFOs, and an invalid session without writing outside the admitted root. |
| Exact final headless replay | 124/124 Python fixture checks and 95/95 Swift host checks. 242 recorded steps, 233 distinct guarded spawns, 134 uv queries, 13 PyPI transports, four real mutations with exit 0. |
| Index | 43 loopback requests and zero upstream connections in the headless fixture. |

The seven R12 scenarios were exercised through the production ViewModel,
ownership and update probes, and shipping diagnostic CLI where applicable.

1. Aider and Hermes each offered the compatible release, kept the install and
   cache facts through Cancel and a real stale-token refusal, and upgraded
   through explicit confirmation. Aider reached 0.86.2 and Hermes reached
   0.24.0. Each update removed its real cached project fact and preserved the
   full sibling record. The Hermes case used a seeded Aider sibling fact
   after the preceding Aider lifecycle had removed that installation.
2. Each Uninstall preview exposed all managed shims and the exact offline
   command. Cancel preserved the receipt and shims. Confirmation removed
   the named environments and all managed shims, with the separate shadow
   copies still discoverable.
3. The Hermes uv environment, pip venv, pipx venv, sentinel environment and
   sentinel shim were unchanged across Aider's lifecycle. The manifests
   included every file's hash, inode, mode, size and mtime within the
   bounded trees. A live Aider shim pointed at the installed Hermes
   launcher, was actually selected, and did not verify as a uv tool.
4. The pip venv and pipx layout verified with uv absent. They exposed no
   mutation affordance or launch, made zero PyPI requests, and agreed with
   the shipping CLI diagnostics. CLI mutation and unsupported verb
   controls refused before scanning or starting a manager.
5. The real unknown, custom-index and direct-source receipts reported their
   provenance and refused Update with zero transports. An eligible but
   unavailable registry yielded `probeFailed` after a genuine 503. Hostile
   overrides were refused before the prepare path made a spawn or transport.
6. The higher `>=3.99` candidate was never offered. A check after the
   compatible release was installed reported `pythonInterpreterIncompatible`.
7. With the listener closed, local inventory, uv and pip ownership and the
   shipping CLI's offline scan still worked, with zero additional index requests.

## Native Accessibility observations

I used the staged shipping SwiftUI app and its real F service on separate
disposable roots. Fresh staging passed 19/19 in each run, and the contained
boundary check passed 16/16 in each run. This includes a brokered production
PyPI query, an offline version query, refusal of an outside write, and a
bounded timeout test. The broker used the pinned uv binary and verified the
deterministic profiles. Off-profile commands were refused.

| Tool | Update | Uninstall |
| --- | --- | --- |
| Aider | AX preview showed the bound Aider path, exact upgrade command and 0.86.2. Explicit confirmation showed Update Succeeded, exit 0, 0.85.0 → 0.86.2. Rescan and verification confirmed the new installation. | AX preview showed `tool uninstall --no-progress aider-chat`. Explicit confirmation showed Uninstall Succeeded, exit 0. The environment and `aider` shim were gone. The standalone shadow remained. |
| Hermes | AX preview showed the bound Hermes path and exact upgrade command. Explicit confirmation showed Update Succeeded, exit 0, 0.23.1 → 0.24.0. Rescan and verification confirmed the new installation. | AX preview showed `tool uninstall --no-progress hermes-agent` and the three shims. Explicit confirmation showed Uninstall Succeeded, exit 0. The environment and `hermes`, `hermes-acp`, and `hermes-agent` were gone. The off-PATH standalone shadow remained. |

For each of the four preview types Return left the sheet open. Escape
dismissed the sheet before any mutation. Before and after Cancel, install and
shim manifest bytes matched. Each confirmation used a fresh preview and its
explicit action. Broker receipts confirm the exact commands, exit 0 and the
loopback-only Update profile or the no-network Uninstall profile. Across each
tool's complete native lifecycle the other tool, pip and pipx environments,
sentinel and standalone copies retained identical manifests. The brokered
Hermes run repeated Update in a fresh fixture after the original test terminal
ended in the middle of its Uninstall preview. The first Aider run had already
completed and retained its AX, manifests and operation receipts.

## Retained evidence and limits

The independent replay roots in the per-user Darwin temporary directory were
`alb01c406` (headless), `alne97ca` (Aider native), and `aln0ab0f` (Hermes
native). The headless host report is `evidence/integrated-report.json`. The
native roots retain `evidence/stage-report.json`,
`host/native/checks/`, and `host/native/broker-receipts.jsonl`. The
orchestrator's AX and before/after manifests are in
`/private/tmp/agent-lens-m14-g-combined.0TyXBu` under `ax-final/`,
`ax-rex/` and the associated manifest files.

The fixture exercised pinned uv 0.13.10 on macOS arm64 and Python 3.15.2.
Loopback TLS substitutes the fixture index at the test runner boundary.
This establishes local containment and product behavior, with no claim of
public PyPI reachability or networked CLI parity. The pipx layout was built
over a real pip venv in the observed pipx layout. Personal snapshots are
bounded, and the live login keychain can change independently. The isolated
launch profiles and the in-root filesystem checks cover the tested manager
commands. This evidence supports the four separately authorized H grants.
The G fixture itself carries no bundled grant.
