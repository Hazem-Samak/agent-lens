# M14-G Python acceptance fixture (integrated harness)

**This directory is fixture evidence, not a product capability and not an acceptance verdict.**
The acceptance decision belongs to the orchestrator (D-014). The harness provisions a pinned real
`uv` outside personal prefixes, serves a contained loopback index, seeds genuine refusal receipts,
and — on the accepted F product base — runs the seven R12 scenarios through the real
`InventoryService`/`InventoryViewModel`, including confirmed real `uv tool upgrade`/`uninstall`
launches, pip/pipx diagnostics, cross-environment isolation, provenance truthfulness,
`requires-python`, offline inventory and shipping-CLI parity. It also stages a test-only app shell
from the shipping SwiftUI sources for the orchestrator's native observation. Native Accessibility
click-through is performed separately by the orchestrator and recorded in the
[M14-G walkthrough](../../../walkthroughs/M14-python-acceptance.md).

`python_acceptance.py` is a Python 3.9+ standard-library-only script. It:

- verifies the official `uv 0.13.10` macOS arm64 archive and extracted binary against the M14-A
  SHA-256 pins, copies the verified bytes into its own fresh root, re-verifies that staged copy and
  executes only the staged copy (it never runs a personal `uv` or an artifact-directory binary);
- builds deterministic wheels for `aider-chat`, `hermes-agent` (three console scripts from one
  distribution), one compatible newer and one incompatible newer version of each, and an
  independent sibling sentinel;
- creates one exclusively owned `0700` scratch root with a nonce guard and revalidates the root's
  physical identity, ownership record and true ancestor chain before every launch;
- serves a real PEP 503 Simple Index through an ephemeral **loopback-only CONNECT/TLS proxy** with a
  scratch CA for the exact `pypi.org` host, so real `uv` records a sole, unmodified
  `https://pypi.org/simple` index in its own `uv-receipt.toml`;
- runs install, exact-vector upgrade, incompatible-only upgrade, multi-shim upgrade, custom/direct/
  unknown provenance seeds, offline local proof and exact-vector uninstall under an outer macOS
  seatbelt profile;
- records literal argv, environment, exit status, stdout/stderr, per-scenario state snapshots,
  receipt copies, wheel digests and before/after manifests of unrelated targets;
- writes a small machine-readable interface (`evidence/interface.json`) for the later
  `PythonAcceptanceHost.swift`;
- keeps every positive layout at a short physical path and refuses a layout whose console-script
  interpreter path would exceed 127 bytes **before** any install, then inspects the actual generated
  launcher and refuses a shell trampoline (see **Launcher bound**);
- can serve a host session (`--host`) that installs both packages, publishes the interface and keeps
  the loopback transport alive while `PythonAcceptanceHost.swift` runs (see **Swift-host session**).

It does not implement or approve promotion, preview, native Accessibility journeys, CLI parity,
operation refusal or D-021 grants. It never edits a receipt, never presents a custom or direct
receipt as public proof, never installs into a personal prefix, and never executes a personal `uv`
or a personal installation binary.

## Prerequisites

- macOS arm64 with `/usr/bin/sandbox-exec`, `/usr/bin/openssl`, `/usr/bin/tar` and `/usr/bin/curl`.
- Python 3.9 or newer, standard library only.
- A base Python interpreter for the scratch environments (default
  `/opt/homebrew/bin/python3.15`; override with `--base-python`).
- A provisioned pinned `uv` artifact directory containing the pinned archive, its official
  `.sha256` file and the extracted `uv` binary (see below). Provisioning and fixture execution are
  separate: only `--provision DIR --download` uses the network, and a fixture run reads the artifact
  directory without writing to it.
- A destination parent in the per-user Darwin temp route (or another safe, operator-owned tree)
  whose full ancestor chain is safe. See **Root safety**.

Nothing under the fixture root is committed to the repository.

## Modes and exit codes

```sh
# No root, no artifact: parser/wheel/proxy/schema/refusal self-checks (creates and removes its own temp dir).
python3 Tests/Fixtures/M14/python_acceptance.py --self-test

# Verify an already-staged artifact directory read-only: no writes, no extraction, no execution.
python3 Tests/Fixtures/M14/python_acceptance.py --provision "$ARTIFACT_DIR"

# Provision into a fresh, exclusively created directory and record provenance. The only networked step.
python3 Tests/Fixtures/M14/python_acceptance.py --provision "$NEW_ARTIFACT_DIR" --download

# Validate a scratch root without creating anything.
python3 Tests/Fixtures/M14/python_acceptance.py --check-root "$ROOT" --artifact-dir "$ARTIFACT_DIR"

# Bootstrap: owned root, containment, wheels, index, and the affirmative public receipt.
python3 Tests/Fixtures/M14/python_acceptance.py --root "$ROOT" --artifact-dir "$ARTIFACT_DIR" \
  --bootstrap

# Full fixture lifecycle (bootstrap plus siblings, multi-shim, witnesses, offline, uninstall).
python3 Tests/Fixtures/M14/python_acceptance.py --root "$ROOT" --artifact-dir "$ARTIFACT_DIR" --full

# Pre-F Swift host session: install both packages, serve the loopback transport, wait for the
# operator stop file, then record the session and the interface.
python3 Tests/Fixtures/M14/python_acceptance.py --root "$ROOT" --artifact-dir "$ARTIFACT_DIR" \
  --host --session-timeout 600

# Integrated G session (accepted F base): both uv tools plus pip/pipx/shadow/seed scopes, then
# serve the loopback transport and host control files until the operator stops it.
python3 Tests/Fixtures/M14/python_acceptance.py --root "$ROOT" --artifact-dir "$ARTIFACT_DIR" \
  --integrated --cli "$PRODUCTS/agent-lens" --session-timeout 1800

# Print the validated Swift-host interface from a completed root.
python3 Tests/Fixtures/M14/python_acceptance.py --root "$ROOT" --interface

# Stage the native app from a FRESH integrated session without any mutation, listener close or GUI:
# validates the serving fixture, writes the service config/staged entry/app shell/broker scripts and
# exits. The fixture keeps both tools and its loopback index alive for the native pass.
"$SCRATCH/bin/PythonAcceptanceHost" --stage-only \
  --session "$ROOT/host/session.json" \
  --registry "$PRODUCTS/AgentLens_AgentLensCore.bundle/Contents/Resources/DefaultDetectors.json" \
  --report "$ROOT/evidence/stage-report.json" \
  --service-config "$ROOT/host/service-config.json" \
  --app-entry "$ROOT/host/StagedMain.swift" \
  --app-source Sources/AgentLensApp/AgentLensApp.swift

# Test-only command broker: runs OUTSIDE the staged app's seatbelt and serves the bounded mailbox.
"$SCRATCH/bin/PythonAcceptanceHost" --broker \
  --session "$ROOT/host/session.json" \
  --service-config "$ROOT/host/service-config.json" --deadline 3600
```

- `--root` must be absolute and **must not exist**. The harness never adopts, reuses or recursively
  cleans a root. `--check-root` uses the same validation and creates nothing.
- `--artifact-dir` is required for a fixture run and is validated by the same identity guard as the
  root: it must be an operator-owned physical directory whose chain is not protected, and every
  selected member (archive, checksum, `uv-aarch64-apple-darwin/uv`) must be a regular non-symlink that
  resolves inside it. A direct `--uv PATH` binary is **not** supported and is refused at argument
  time, before any filesystem, process or network access.
- `--provision DIR` without `--download` is read-only: it verifies the staged archive, checksum and
  binary and refuses symlinked or escaping members; it writes nothing, extracts nothing and executes
  nothing. `--provision DIR --download` requires `DIR` not to exist; it is created exclusively with
  mode `0700` only after the identity guard admits it, and only then are `curl`, `tar` and the
  pinned `uv --version` check run inside that fresh directory.
- Exit codes: `0` fixture evidence passed; `1` unexpected fixture failure; `2` unsafe/invalid
  destination or usage; `3` blocked prerequisite or one or more fixture checks failed.
- `--bootstrap` is a bootstrap-only proof (no sibling, multi-shim, witness, offline or uninstall
  scenario) and labels itself `bootstrap_only: true` in `summary.json`.
- `--host` is the pre-F host session. It runs `environment` and `host-install` only: both packages
  are installed unpinned from the sole public fixture index, their launchers are inspected, and the
  compatible newer release is then published for the real Core PyPI probe. It prints
  `HOST_SESSION_READY <root>/host/session.json` and waits until the operator creates
  `<root>/host/stop`. It never runs a mutation, never renders UI and never claims F behavior.
- `--integrated` is the accepted-F session. It additionally creates a scratch pip venv, a
  pipx-0.12-shaped environment over a real pip venv, foreign shadow copies under the declared
  `~/.local/bin` root, and genuine unknown/custom/direct receipts, then waits for the integrated
  Swift host. The host drives the product journeys and issues bounded control documents
  (`<root>/host/control-<seq>.json`) that only publish versions, mark a project unavailable, or
  close the loopback listener for the offline proof. `--integrated` requires `--cli` (the shipping
  `agent-lens` executable, recorded and digest-bound read-only).

## Pinned `uv` provenance

| Item | Value |
| --- | --- |
| Pin | `uv 0.13.10 (e3e7c1eac 2026-11-24 aarch64-apple-darwin)` |
| Artifact | `https://github.com/astral-sh/uv/releases/download/0.13.10/uv-aarch64-apple-darwin.tar.gz` |
| Official checksum | `https://github.com/astral-sh/uv/releases/download/0.13.10/uv-aarch64-apple-darwin.tar.gz.sha256` |
| Archive SHA-256 | `e419bf07533bdbf48795fc793601c834dd79db57a8c49ce8e25cfe3a8639958d` |
| Archive size | `14,700,626` bytes |
| Extracted binary SHA-256 | `4ff271e49765b1d8ed72cfbf720401941efccac6b2997ce87bb05ee790312ab3` |

`--provision DIR --download` refuses an existing or alias-spelled `DIR` before any network access,
then creates it exclusively with mode `0700` under the same identity guard a fixture root uses. It
uses `/usr/bin/curl -q -fsSL --max-time 600 -o <dest> <url>` with a minimal environment, verifies
the official checksum and archive digest/size, extracts with `/usr/bin/tar -xzf`, refuses a
symlinked or escaping member, verifies the extracted binary digest and the exact `uv --version`
line inside the fresh directory, and writes `ownership.json` plus `provenance.json`. Nothing is
downloaded, extracted or written before the destination guard and exclusive creation succeed.

A fixture run re-verifies the checksum file, archive size, archive digest and extracted binary
digest, copies those verified bytes to `<root>/uv/uv`, verifies the staged file's digest and mode,
and runs the version check on the staged copy. The artifact directory is read-only to the fixture
and no artifact-directory or personal `uv` binary is ever executed.

## Launcher bound and short layouts

macOS gives a `#!` interpreter path at most 127 bytes. For a longer one, `uv 0.13.10` writes a shell
trampoline instead of the direct console-script launcher, and the accepted ownership proof does not
support that shape. The fixture therefore:

- puts every layout under the short `<root>/L/<x>` component (for example `<root>/L/m/tools`);
- computes the exact console-script interpreter path `<tools>/<package>/bin/python` and refuses a
  positive layout above `MAX_LAUNCHER_BYTES` (127) **before** any install, write or network access
  (`REFUSED: positive layout ... would need a N-byte interpreter launcher`, exit `2`);
- records that preflight in `evidence/host-install.json` (`launcher_preflight`);
- after each positive install, reads `<environment>/bin/<script>` and requires its first line to be
  exactly `#!<environment>/bin/python`. `launcher.direct` records that inspection per package and
  `launcher.shell_trampoline` would flag uv's fallback.

The owned root itself is still operator-supplied; a long root is not silently shortened. The
fixture reports the observed byte count so the operator can choose a shorter temporary root.

## Root safety, retention and inspection

`--root` is created once, exclusively, mode `0700`, and must be owned by the invoking user.
`ownership.json` records a random nonce, owner uid, device/inode, mode and the full parent chain
identities. Before every launch (and therefore every manager mutation) the harness revalidates the
root's physical identity, owner, mode, nonce, ownership record and each recorded ancestor identity,
and refuses if any changed.

Refused regardless of alias spelling (checked by device/inode identity, so `/USERS/<user>`,
`/USERS` and `/Users` all match the same protected directories):

- the invoking account's password-database home (independent of inherited `HOME`), `/Users`,
  `/Users/Shared`, `/Applications`, `/System`, `/Library`, `/usr`, `/bin`, `/sbin`, `/opt`,
  `/Volumes`, the repository, the selected artifact directory, and the shared temp trees `/tmp`,
  `/private/tmp`, `/var/tmp`, `/private/var/tmp`;
- descendants of any of those trees, and any destination whose true parent chain to `/` reaches one;
- a destination that already exists in any form (a directory, a file, or a broken symlink), and a
  destination whose parent is a symlink or is not already a physical path;
- a destination whose immediate parent is not owned by the operator or is writable by another
  account without the sticky bit, or whose ancestor chain contains a foreign owner or a
  writable-by-others ancestor without the sticky bit.

The normal per-user Darwin temp route (`/private/var/folders/.../T/...`) is admitted because each
component is operator- or root-owned and not writable by another account. `--self-test` executes
these refusals non-destructively, including a case alias of the account home.

**The root is retained on success and failure for inspection.** Delete it manually only after
reviewing the evidence. `/usr/bin/sandbox-exec` and the scratch CA are used only with the fixture
root; no system trust store, keychain or personal installation is edited or written.

## Containment profile and probes

Each fixture command runs as:

```text
/usr/bin/sandbox-exec -f <root>/seatbelt-<network|offline>.sb <literal argv...>
```

with a cwd physically inside the root, closed stdin, a fixed minimal environment, bounded timeouts
and no inherited personal `HOME`/`XDG`/`UV_*`/`PIP_*`/proxy variables. Immediately before each launch
(refusal precedes spawn) the harness re-checks that the cwd is a real directory whose physical chain
reaches the owned root identity, that the root guard still passes, that the live seatbelt profile is
a regular non-symlink file with the recorded digest, and that the staged `uv` copy is still a regular
non-symlink file with the pinned digest. The generated profile is:

```scheme
(version 1)
(allow default)
(deny file-write*)
(allow file-write* (subpath "<root>") (literal "/dev/null"))
(deny network*)
(allow network-outbound (remote ip "localhost:<proxy-port>"))   ; network profile only
```

The offline profile has no network allow rule. There is no system temp write exception and no
`/dev/tty` allowance. `(allow default)` is required first on the tested macOS release; the deny
rules then win for matching operations. Roots and profile subpaths use physical paths because the
seatbelt canonicalizes them.

Before any manager mutation, probes under both profiles prove with explicit errno values:

- in-root file write and `/dev/null` write succeed;
- the owned external canary file outside the root cannot be write-opened and a directory there
  cannot be created; both are `EPERM`/`EACCES`;
- in the network profile, connecting to the fixture proxy succeeds and connecting to a different
  loopback port fails with `EPERM`/`EACCES`; in the offline profile both fail;
- the canary file is byte-identical afterwards and no entry was added beside it.

Negative writes target only that owned external canary. No personal file is opened for writing,
renamed or unlinked by any probe; personal trees are covered exclusively by read-only before/after
manifest comparison in the fixture process.

## Loopback index transport and what it proves

`FixtureIndex` binds `127.0.0.1:0` and serves exactly two TLS hosts through CONNECT:
`pypi.org` and `fixture-index.example.invalid`. A scratch CA and a leaf certificate for those SANs
are generated under `<root>/certs` with `/usr/bin/openssl`. Fixture children receive
`SSL_CERT_FILE=<root>/certs/ca.pem`, `HTTPS_PROXY`/`HTTP_PROXY=http://127.0.0.1:<port>`, and nothing
else; no keychain item or system trust setting is touched.

The proxy serves only generated wheels and Simple Index metadata at `/simple/<normalized-name>/` and
`/packages/<filename>`. It refuses any CONNECT to another host with `403`, records every request and
denial, and has no outbound client code path: `upstream_connections` is structurally `0`. The exact
URL passed to `uv` on the command line is `https://pypi.org/simple`, so the receipt records that URL
verbatim; the fixture never rewrites the receipt.

A fixture-side client (with the scratch CA) proves the index returns 200 for the public host, that
wheel bytes match the recorded wheel digest, and that an unknown host is refused. The environment
matrix then proves real `uv` records a sole affirmative public index:

```toml
[tool]
requirements = [{ name = "aider-chat" }]
python = "/opt/homebrew/bin/python3.15"
entrypoints = [
    { name = "aider", install-path = "<root>/.../bin/aider", from = "aider-chat" },
]

[tool.options]
index = [{ url = "https://pypi.org/simple", explicit = false, default = true, format = "simple", authenticate = "auto" }]
```

Assertions: the sole index is exactly that URL/shape, there is no other index or source option, the
requirement is unpinned, every entry point has an absolute managed-shim `install-path` and matching
`from`, `python` is the invoked base interpreter path, `pyvenv.cfg` and the venv interpreter resolve
to the same base interpreter, `INSTALLER=uv`, the console-script `RECORD` hash and size match, no
`direct_url.json` exists, and the installed script prints the installed version. The upgrade runs
the exact D vector and the receipt bytes are compared before/after.

**What this does not prove:** that public PyPI is reachable from the workstation (the transport is a
test-only substitution at the fixture boundary), or that production accepts or refuses any
provenance. It proves the exact command/flag contract records an affirmative public index and keeps
the same interpreter and receipt.

## Deterministic wheels

| Distribution | Versions (`role`) | `Requires-Python` | Console scripts |
| --- | --- | --- | --- |
| `aider-chat` | `0.85.0` (installed), `0.86.2` (compatible), `0.87.0` (incompatible) | `>=3.9`, `>=3.10`, `>=3.99` | `aider` |
| `hermes-agent` | `0.23.1` (installed), `0.24.0` (compatible), `0.25.0` (incompatible) | `>=3.9`, `>=3.10`, `>=3.99` | `hermes`, `hermes-agent`, `hermes-acp` (one distribution) |
| `m14-sentinel` | `1.0.0` (sibling) | `>=3.9` | `m14-sentinel` |

Wheels use fixed zip timestamps, sorted entries and a fixed compression level; each is built twice
and byte-compared. `METADATA` records the accurate `Requires-Python`, `RECORD` rows carry SHA-256
and size, and every row is verified by reading the built wheel. Published versions are controlled
per scenario with the M14-A unpinned old→new index pattern: the index initially lists only the
installed version, then the newer releases are published before the unpinned upgrade.

## Scenarios

| Mode | Scenario | Evidence |
| --- | --- | --- |
| both | `environment` | artifact-directory guard, pinned digests, staged `uv` copy digest, base interpreter, profiles, launch gate, containment probes, loopback-only index, TLS/Simple/wheel round trip, host denial, initial publication |
| both | `public-positive` | real `uv tool install` from the sole public index, affirmative receipt, interpreter retention, RECORD/shim proof, script output, offline `tool list`, request-window hosts/paths |
| full | `siblings-upgrade` | independent sentinel tool environment and separate pip venv installed offline from a local wheel; exact D upgrade `0.85.0 -> 0.86.2` (not `0.87.0`); byte-identical receipt; second upgrade `Nothing to upgrade` at `0.86.2`; before/after manifests of both siblings |
| full | `multi-shim` | unpinned `hermes-agent` install with three managed shims from one distribution, exact upgrade `0.23.1 -> 0.24.0`, three entry points retained, byte-identical receipt |
| full | `provenance-witnesses` | genuine **unknown** receipt (no index record), **custom** receipt (sole `https://fixture-index.example.invalid/simple`), **direct** receipt (`path` requirement + `file://` `direct_url.json`); each copied byte-identically; no refusal is claimed |
| full | `offline-local` | proxy stopped and port closed; `uv tool list --offline` still reports both tools and the sentinel; local receipt/RECORD/shim proof needs no network; a separate offline install fails with typed "network was disabled" text and leaves no environment; zero index requests |
| full | `uninstall` | exact R7 vectors `uv tool uninstall --no-progress <package>` with `UV_NO_CONFIG=1`/`UV_OFFLINE=1`; environment and every managed shim absent; surviving sentinel and pip venv byte/inode/mtime-identical; zero index requests |
| both | `manifests` | bounded read-only before/after snapshots of personal `uv`/`pip` roots, `~/Library/Keychains`, and the personal `uv` binary identity/hash; scratch siblings compared exactly |

Exact manager vectors used:

```text
uv tool install --no-config --no-progress --no-python-downloads \
  --python <base> --default-index https://pypi.org/simple <package>
uv tool upgrade --no-config --no-progress --no-python-downloads --python <base> <package>
uv tool uninstall --no-progress <package>          # env: UV_NO_CONFIG=1 UV_OFFLINE=1
```

The install vector is fixture setup under the accepted A argument shape. The upgrade vector is the
frozen D vector; the uninstall vector is the frozen R7 vector. All fixture commands additionally use
the scratch roots, fixed minimal environment, private cwd, seatbelt profile and bounded timeout
(install/upgrade `180s`, uninstall `60s`, probes `60s`).

## Evidence layout

Everything is under `<root>/evidence/`:

- `summary.json` — mode, status, check counts, scenarios, commands, exact `uv`/interpreter/index
  provenance, wheel digests, unrelated-target comparison, retained root and limitations;
- `report.json` — every check, scenario outcome, failed checks and step count;
- `steps/*.json` — literal launch and fixture argv, cwd, environment, sandboxed flag, profile
  digest, exit, timeout, elapsed time, stdout/stderr (bounded flags);
- `commands.log` — one line per launched command;
- `snapshots/<scenario>.json` — per-scenario environment versions, receipt digests, shims and index
  request counts;
- `receipts/` — byte-identical copies of the public install/upgrade and multi-shim receipts;
- `seed-receipts/` — genuine unknown/custom/direct receipts for the later production refusal test;
- `artifact.json`, `wheels.json`, `environment.json`, `index-initial.json`, `index-final.json`,
  `public-positive.json`, `upgrade.json`, `multi-shim.json`, `provenance-witnesses.json`,
  `offline.json`, `uninstall.json`;
- `manifests/personal-before.json`, `manifests/personal-after.json` — read-only bounded snapshots of
  personal roots; no personal file is written;
- `interface.json` — the validated Swift-host contract.

`artifact.json` records the artifact-directory identity guard result, the verified archive/checksum
source path and digests, and the staged `<root>/uv/uv` copy that was actually executed
(`personal_uv_used: false`, `artifact_directory_read_only: true`). The provisioned artifact
directory itself is never modified by a fixture run.

The fixture only ever opens `uv-receipt.toml` for reading. Receipt copies are made with
`read_bytes()`; nothing in this file writes a receipt path.

## Swift-host session (pre-F host infrastructure)

`PythonAcceptanceHost.swift` is the test-only Swift host. It is NOT an F workflow assertion, not a
native UI journey and not an acceptance verdict. It binds only the facts this fixture writes.

```sh
# 1. Fixture side: install both packages, publish interface + session, serve loopback transport.
python3 Tests/Fixtures/M14/python_acceptance.py --root "$ROOT" --artifact-dir "$ARTIFACT_DIR" \
  --host --session-timeout 600
# prints: HOST_SESSION_READY <root>/host/session.json  (keeps running)

# 2. Host side: compile the one Swift file against the R16 build products.
PRODUCTS="$SCRATCH/build/out/Products/Debug"
swiftc -parse-as-library -O -I "$PRODUCTS" \
  Tests/Fixtures/M14/PythonAcceptanceHost.swift \
  "$PRODUCTS/AgentLensCore.o" "$PRODUCTS/AgentLensAppSupport.o" \
  -o "$SCRATCH/bin/PythonAcceptanceHost"

# 3. Host side: run the contained infrastructure.
"$SCRATCH/bin/PythonAcceptanceHost" \
  --session "$ROOT/host/session.json" \
  --registry "$PRODUCTS/AgentLens_AgentLensCore.bundle/Contents/Resources/DefaultDetectors.json" \
  --report "$ROOT/evidence/host-report.json" \
  --service-config "$ROOT/host/service-config.json" \
  --app-entry "$ROOT/host/StagedMain.swift" \
  --app-source Sources/AgentLensApp/AgentLensApp.swift

# 4. Fixture side: end the session; the fixture records the requests and finishes.
touch "$ROOT/host/stop"
```

`host/session.json` (`kind: agent-lens-m14-python-host-session`) records the owned root, the
interface path, one random session id, the loopback proxy port and the exact stop file. The host
refuses a session whose root is not physical, whose interface is outside the root, whose stop file is
not `<root>/host/stop`, or whose endpoint is not `127.0.0.1:<port>`.

### Host write boundary (containment, not a product feature)

The host trusts no path spelling. Before it writes anything — including a rejection report — it
establishes the **Python-owned root** from `<root>/ownership.json`: the record's random nonce, the
`owner_uid`, the root device/inode identity, a private `0700` mode and the recorded physical
ancestor chain to `/`. The root must be within the physical per-user Darwin temporary directory.
Every output is admitted again at write time. It must be a new, distinct file under a physical parent
inside that root. Existing leaves, including hard links, symlinks and special files, are refused.
The admitted destinations are `--report`, the
optional `--service-config`, `--app-entry` and the derived `<entry dir>/AgentLensApp.entryless.swift`,
plus the `<root>/host/cache` and `<root>/host/operation` roots (`0700`, owned, re-verified). The same
record is revalidated immediately before every `uv`/`curl` spawn.

Consequences, and the exact boundary of this claim:

- absolute destinations outside the root, `..` traversal, an unnormalized spelling, a destination
  beside the root, a symlinked parent, a symlinked leaf, a root without the ownership record, a
  record whose identity or nonce does not match, and an invalid/missing session are all refused
  **before any write**; the refusal goes to stderr with exit `2` and nothing is created at the
  requested destination;
- `--registry` (the packaged `DefaultDetectors.json`) and `--app-source` are read-only inputs,
  required to be physical regular files and digest-checked before/after; the host never writes them;
- the staged app applies the same rule to `M14G_SERVICE_CONFIG`: the config must be a physical
  regular file inside the root it names, the root must carry the ownership record, and the service
  paths are admitted the same way before `InventoryService` is constructed;
- this is a sequential admission check, not a defence against a concurrent attacker who can already
  write inside the owned root; it also does not make the fixture a security boundary for the wider
  account. Personal caches, the shipped catalogue and product source stay untouched.

The host performs, in this order, and writes every result to the admitted `--report`:

1. **Input contract** — strict interface/session validation: the Python-owned root record, pinned
   `uv` digest and staged path, both scratch seatbelt profiles, the scratch CA digest, the exact
   fixture roots, the endpoint's loopback-only/zero-upstream claims, and the two package facts.
2. **Launcher gate** — recomputes the interpreter path and byte count, reads the installed console
   script, and refuses the whole run (exit `2`, zero launches) when the launcher is not the direct
   `#!` form within the bound.
3. **Contained service** — one real `InventoryService` through its existing initializer with a
   fixture-only PATH (`<bin>:<root>/uv:/usr/bin:/bin`), `UV_TOOL_DIR`/`UV_TOOL_BIN_DIR` bound to the
   scratch layout, the scratch cache and operation roots, and a frozen session environment. No
   inherited `HOME`/`XDG`/`UV_*`/`PIP_*`/proxy/CA value enters the service environment.
4. **Guarded runner** — the only process seams:
   - the staged pinned `uv` for exactly `["tool", "dir"]` and `["tool", "dir", "--bin"]`, with the
     exact Core query environment and 5 s budget, under the recorded offline profile;
   - `/usr/bin/curl` for exactly the production PyPI Simple argv/environment/8 s budget, whose
     transport is redirected at this test boundary to the fixture loopback CONNECT proxy with the
     scratch CA, under the recorded network profile;
   - a mutation argv is recognised, recorded and **refused** (no spawn).
   Every launch re-verifies the owned root identity, nonce and ancestor chain, the cwd inside the
   root, the live profile digest and the staged uv digest, closes stdin and bounds output. Six
   adversarial redirects
   (other executable, install argv, proxy-poisoned environment, wrong timeout, custom index URL,
   CA-carrying production environment) must be refused before any spawn.
5. **Real Core sample actions** — `localSnapshot()`, `verifyingOwnership(of:)`,
   `UvToolUpdateOperation.prepare`/`cancel` and `UvToolUninstallOperation.prepare`/`cancel` for both
   packages, plus receipt/uv digest checks before and after. The two test grants
   (`.uvToolUpdate`, `.uvToolUninstall`) are declared in the fixture host only.
6. **Native entry seam** — `--app-entry` writes the staged `@main` App that builds
   `MainWindow(service:)` with the same fixture service, and `--app-source` writes the shipping
   `AgentLensApp.swift` with **only** its `@main` attribute removed so the staged entry owns the
   entry point. Nothing else in the product source is modified.
7. **Admission probes** — bounded, non-destructive: an absolute destination outside the root, a
   `..` traversal, an unnormalized spelling, a destination beside the root, a symlinked parent, a
   symlinked leaf, a symlinked read target and an adjacent directory without the ownership record
   must all be refused without creating anything.

### Staged native app build (build seam only, pre-F sessions)

> The staged app now uses the broker-backed guarded service and requires an **integrated** fixture
> session (`loadConfig` refuses a `--host` interface). Build it through
> `--stage-only` and its generated scripts (below); the manual command here documents the same
> compile seam for the pre-F host, whose service shape it no longer satisfies.

```sh
PRODUCTS="$SCRATCH/build/out/Products/Debug"
swiftc -parse-as-library -O -DM14G_STAGED_APP -I "$PRODUCTS" \
  $(ls Sources/AgentLensApp/*.swift | grep -v 'AgentLensApp.swift') \
  "$ROOT/host/AgentLensApp.entryless.swift" \
  Tests/Fixtures/M14/PythonAcceptanceHost.swift \
  "$ROOT/host/StagedMain.swift" \
  "$PRODUCTS/AgentLensCore.o" "$PRODUCTS/AgentLensAppSupport.o" \
  -o "$SCRATCH/bin/AgentLensM14GStaged" \
  -framework AppKit -framework SwiftUI

M14G_SERVICE_CONFIG="$ROOT/host/service-config.json" "$SCRATCH/bin/AgentLensM14GStaged"
```

This proves the injection compiles and that `MainWindow(service:)` accepts a fully fixture-bound
service. Launching it performs the shipping `@main`-less view set under a scratch config and is
optional here. **Native preview/Cancel/Confirm and Accessibility click-through are NOT provided by
this file**; they belong to the integrated G phase once M14-F is accepted.

## Integrated G host on the accepted F base

`PythonAcceptanceHost.swift --integrated` drives the production product, not a fixture copy:

```sh
# 1. Fixture side (fresh owned root): uv tools + pip/pipx/shadow/seed scopes + loopback transport.
python3 Tests/Fixtures/M14/python_acceptance.py --root "$ROOT" --artifact-dir "$ARTIFACT_DIR" \
  --integrated --cli "$PRODUCTS/agent-lens" --session-timeout 1800
# prints: HOST_SESSION_READY <root>/host/session.json  (keeps running)

# 2. Host side: compile the one Swift file against the accepted F build products.
swiftc -parse-as-library -O -I "$PRODUCTS" \
  Tests/Fixtures/M14/PythonAcceptanceHost.swift \
  "$PRODUCTS/AgentLensCore.o" "$PRODUCTS/AgentLensAppSupport.o" \
  -o "$SCRATCH/bin/PythonAcceptanceHost"

# 3. Host side: the integrated pass (writes only inside the Python-owned root).
"$SCRATCH/bin/PythonAcceptanceHost" --integrated \
  --session "$ROOT/host/session.json" \
  --registry "$PRODUCTS/AgentLens_AgentLensCore.bundle/Contents/Resources/DefaultDetectors.json" \
  --report "$ROOT/evidence/integrated-report.json" \
  --service-config "$ROOT/host/service-config.json" \
  --app-entry "$ROOT/host/StagedMain.swift" \
  --app-source Sources/AgentLensApp/AgentLensApp.swift

# 4. Fixture side: end the session; the fixture records the requests and finalizes.
touch "$ROOT/host/stop"
```

The integrated pass performs, in order:

1. The strict input contract, launcher gate, pinned-digest/profile/CA revalidation and the
   Python-owned-root guard.
2. Read-only shipping-CLI parity before any mutation: `verify-installation aider` (verified uv
   tool), `scan --offline`, and refusal of `update`, `uninstall`, `updates` and
   `verify-ownership` with exit 1 and no scan or manager.
3. For **each** of `aider-chat` and `hermes-agent`, end to end through the real
   `InventoryViewModel`: Check Updates (compatible target, incompatible release skipped), a
   production preview, Cancel with an unchanged receipt/shim/launch count, a stale-token Confirm
   that launches nothing, a fresh preview and Confirm (`Update Succeeded`, exit 0, strictly newer
   PEP 440 version, project-only PyPI cache eviction), the `requires-python` refusal after the
   compatible version is installed, an unavailable-registry probe after clearing the candidate
   cache, a fresh rescan and verified ownership, then Uninstall preview, Cancel unchanged, Confirm
   (`Uninstall Succeeded`, exit 0, environment absent, every managed shim gone) and a
   post-removal rescan that discloses the foreign shadow copy.
4. Cross-environment isolation: exact inode/mtime/size/content manifests of the sibling hermes uv
   environment, the pip venv, the pipx venv, the sentinel environment and its shim across aider's
   whole lifecycle, plus a cross-targeted shim that is never verified as uv.
5. Genuine unknown/custom/direct receipts: local verification with the truthful provenance and a
   production Update refusal with zero PyPI traffic.
6. pip venv and pipx ownership with `uv` absent, no Update/Uninstall affordance through
   `ManagementPresentation`, no preparation or launch through AppSupport, no public request, and
   shipping-CLI diagnostic parity (including the pipx environment kind).
7. Hostile ambient `UV_*`/proxy/loader overrides refused before any spawn.
8. A closed loopback listener: local inventory, uv/pip ownership and the shipping CLI's
   `scan --offline` still succeed with zero further index requests.

Every diagnostic `--version` probe is routed through the same guarded seatbelt launcher (recorded
offline profile), so version processes are contained like the injected uv/curl seams. Mutations
run under the distinct profiles: loopback-only network for Upgrade, no-network offline for
Uninstall. The scratch CA and CONNECT proxy are added at the runner boundary only; Core's captured
environment and the `uv` mutation environment never carry them.

### Stage-only native preparation (`--stage-only`)

A **fresh** `--integrated` fixture session installs both tools once and publishes every built
release, then serves its loopback transport. The destructive headless pass is not needed to stage
the native app: `--stage-only` validates that fresh session and emits the staging, then exits with
no mutation, no control document, no listener close and no GUI launch. Both installations and the
listener remain available for the orchestrator's native pass.

It performs, in order:

1. The contract checks: owned root/session/interface agreement, integrated mode, loopback endpoint
   with zero upstream connections, the frozen `uv` digest, both seatbelt profiles **recomputed**
   from the owned root and fixture port (never trusted from the caller's hash fields), the scratch
   CA, the exact short roots, and the verified base interpreter (the realpath the frozen upgrade
   vector names).
2. The installation gate: both uv tools present with their direct `#!` launcher inside the
   127-byte bound, a readable `uv-receipt.toml` and every managed shim.
3. The staged contract: the service config (fixture paths, base interpreter, `uv` pin, interface
   digest, session id, mailbox), the staged `@main` entry, the entryless shipping app source, the
   test app shell, and the broker/launch/boundary scripts. The written config is re-loaded through
   the staged app's own strict loader before the mode reports success.
4. Read-only freshness proofs: a real `InventoryService.localSnapshot()` (both tools with their
   installed versions), the real ownership verifier (manager `uvTool`, receipt, installed version),
   a direct loopback listener probe, and the exact production PyPI Simple query for each project
   (HTTP 200 through the fixture proxy). It then proves zero mutation attempts, unchanged receipts
   and catalogue, no control document and no stop file.

### Staged native app and the broker process boundary

macOS refuses a nested `sandbox-exec` inside the staged app's own seatbelt:

```text
/usr/bin/sandbox-exec -f <retained network profile> \
  /usr/bin/sandbox-exec -f <retained offline profile> /usr/bin/true
sandbox-exec: sandbox_apply: Operation not permitted
```

So the staged app never spawns. Its only process seam is a bounded private file mailbox inside the
owned fixture root, and a dedicated test-only **broker** process — running outside the app's
seatbelt — launches the exact child under the correct recorded profile. The broker is not a general
execution endpoint: it accepts four named operations only.

Under `<root>/host/native/` the staging writes:

- `AgentLensM14GFixture.app/Contents/Info.plist` with a unique bundle id
  `com.agentlens.m14g.fixture.<session-id prefix>`, `CFBundleExecutable AgentLensApp` and a
  `M14GFixtureRoot` marker;
- `build-staged-app.sh` — compiles the shipping `Sources/AgentLensApp/*.swift` (except the stock
  `@main` file), the generated entryless source, the generated staged `@main`, and this host file
  (which supplies the fixture service) against the accepted build products;
- `start-broker.sh` — runs the broker outside the seatbelt, redirecting its stdout/stderr to
  `broker.log`; the broker also writes `broker-exit.json`;
- `launch-staged-app.sh` — requires a live broker, then runs the built binary under the recorded
  loopback-only profile with `CFFIXED_USER_HOME`/`HOME`/`TMPDIR`/PATH/`M14G_SERVICE_CONFIG` set,
  capturing `app.log` and `app-exit.json`;
- `check-staged-boundary.sh` — runs the same binary under the same outer profile with
  `M14G_STAGE_SELF_CHECK=1`, capturing `boundary.log` and `boundary-exit.json`;
- `stage.json` — the stage record (session, run id, canary, sleepy probe, checks dir, scripts,
  receipts, host executable digest) that both the scripts and the app bind to;
- `sleepy.sh` (a harmless deliberately slow probe) and `checks/` (boundary evidence);
- a private canary **beside** the root that the app's outer profile must not be able to write.

Mailbox protocol (all inside `<root>/host/mailbox/`): `token.json` (session-bound random token),
`requests/`, `responses/`, `rejected/`, `ready.json`, `broker-stop`. Requests are named
`NNNNNN-<32 hex>.json`, written atomically (temp + rename), capped at 64 KiB, owned `0600`; the
broker ignores dotfiles, quarantines any other name, and answers every well-named request exactly
once with an exclusive `0600` response (cap 4 MiB). Each answer and each actual launch is appended
to `broker-receipts.jsonl` (stdout/stderr digests and byte counts, argv, profile path/digest, exit,
timeout, child pid, broker pid, timestamps), refusals and quarantines to
`broker-refusals.jsonl`, and the app's own exchange log to `client-receipts.jsonl`. That is the
persistent launch/exit evidence the Accessibility and manifest comparison binds to.

The four operations and what the broker reuses:

| Operation | Accepted shape | Broker action |
| --- | --- | --- |
| `uv-query` | pinned `uv`, exactly `tool dir` / `tool dir --bin`, exact Core root-query env, 5 s | the same guarded runner under the **offline** profile |
| `pypi-query` | `/usr/bin/curl`, exactly the production PyPI Simple argv/env, 8 s | the same guarded runner under the **network** profile, transport redirected to the fixture proxy |
| `version-query` | a declared version query for a fixture path that resolves inside the root | the same guarded diagnostic launcher under the **offline** profile |
| `operation` | exactly the frozen D/R7 upgrade/uninstall vector, exact Core mutation env, 180 s/60 s, cwd inside the root | the same guarded mutation path under the network (Upgrade) or offline (Uninstall) profile |

The app-side client pre-checks the same shapes and refuses locally, so a bad call never reaches the
mailbox; the broker re-validates everything (session, token, seq/nonce, name, size, ownership,
argv, environment, timeout, profile, pinned `uv`) and is authoritative.

The staged app's service is the accepted-F guarded shape: the verified base interpreter (so the
frozen `--python` vector is accepted), the pinned staged `uv`, the exact fixture roots, a guarded
diagnostic version query, and `updateCacheURL` set to
`<root>/host/cache/update-metadata-v1.json` so Core's PyPI cache document lands in the dedicated
cache directory.

```sh
PRODUCTS="$SCRATCH/build/out/Products/Debug"
sh "$ROOT/host/native/build-staged-app.sh" "$PRODUCTS"
sh "$ROOT/host/native/start-broker.sh"          # outside the app seatbelt; waits for requests
sh "$ROOT/host/native/check-staged-boundary.sh" # contained proof, no window
sh "$ROOT/host/native/launch-staged-app.sh"     # the GUI pass, orchestrator-owned
```

### Containment evidence for the boundary (`check-staged-boundary.sh`)

The self-check runs inside the same outer seatbelt as the GUI, in the same binary, and exits from
its initializer before any scene is built. It records one JSON file under
`<root>/host/native/checks/` and covers: the stage record binding, an inside-root write, refusal of
writes to the outside canary (bytes unchanged), the *observed* OS refusal of a nested
`sandbox-exec`, the broker's four-operation readiness, a delegated uv root read returning the exact
tools root, a delegated diagnostic version read under the recorded offline profile, the guarded
service accepting exactly the frozen upgrade vector for the verified interpreter (and rejecting a
foreign or empty one), the real `InventoryService` snapshot through the boundary, malformed /
foreign-token / doctored-mutation refusals with **no** spawn, quarantine of a foreign request name,
a bounded timeout that terminates the child and reports `timedOut`, and that every child pid belongs
to the broker rather than the app.

### Native evidence sequence (orchestrator-owned)

The GUI is left unopened. Ground every action in the staged app's fresh AX tree. The reviewed F
views expose "Prepare uv tool update for Aider" / "Uninstall uv tool package Aider" (tool name
substituted for Hermes). The preview uses Cancel / Update Tool or Cancel / Uninstall Tool. Verify
Return does not confirm, then Escape and compare the receipt/manifests and the
`broker-receipts.jsonl` launch count. Reopen, use the explicit native confirmation, and at
settlement verify Update Succeeded / Uninstall Succeeded, exit 0, the exact preview-to-actual
transition, ownership/shim delta and the post-Done inventory. Record tool, action, selection,
fixture root, broker receipt ids, child pids and product source SHA with the observed UI results.
The harness stages the app. The [acceptance walkthrough](../../../walkthroughs/M14-python-acceptance.md)
records the independent native observations.

## Swift-host interface

`evidence/interface.json` (also printed by `--interface`) has `schema_version: 1` and kind
`agent-lens-m14-python-acceptance-interface`. The later `PythonAcceptanceHost.swift` binds **only**
these facts:

- `uv.executable`, `uv.sha256`, `uv.version`, `uv.version_line`, `uv.archive_sha256`;
- `root`, `environment` (home, tmp, XDG, uv cache/python/tool/bin roots, pip cache),
  `base_python` (path, realpath, version), `endpoint` (loopback proxy URL, scratch CA path/digest,
  exact public/custom index URLs, hosts, `loopback_only: true`, `upstream_connections: 0`);
- `profiles.network`/`profiles.offline` (path, digest, write allow-list, network allow-list);
- `tools.aider` and `tools.hermes`: `package`, `executable`, `entry_points`, per-role `versions`
  (`installed`, `compatible`, `incompatible` with `Requires-Python`), `installation_root`,
  `launcher` (environment, interpreter path, byte count, 127-byte limit), `managed_shims`,
  `install_argv`, `upgrade_argv`, `uninstall_argv`, the exact `uninstall_environment`, and
  `expected_receipt` (sole public index URL/shape, no `direct_url`, base-interpreter realpath);
- `launcher_limit` (127) and `layout_component` (`L`) so the host can recompute the bound itself;
- `sibling` (sentinel package/version/root/shim), `receipts`, `scenarios`, `limits` and
  `host_binding`.

`host_binding.forbidden` states the boundaries: no personal `uv` binary or personal installation
root, no receipt edit or fabricated public proof, no custom/direct/unknown receipt presented as
affirmative public provenance, and no endpoint other than the approved fixture loopback proxy. The
interface is a contract written from the fixture run; `tools.*.installation_root_present_at_interface_write`
records whether that environment still existed at write time (it is absent after a full run because
the lifecycle intentionally uninstalls both tools).

The interface intentionally contains no receipt body, credential, private key or environment
secret. It is regenerated by each run and is not a durable acceptance record.

## Limits and honest gaps

- Fixture evidence only. The integrated host exercises the R12 journeys through the production
  service/view model and the shipping CLI, and stages the native app shell — but native
  Accessibility click-through remains a separate orchestrator observation, which is recorded in the
  walkthrough rather than
  asserted here.
- Production refusal of custom/direct/unknown receipts is exercised by the integrated host against
  the genuine receipts in `seed-receipts/`; the pre-F `--full` mode still only seeds them.
- The loopback proxy is a transport substitution at the test boundary. It proves the exact command
  records an affirmative public index without public egress; it does not prove public PyPI
  reachability or a production network policy.
- `uv tool upgrade` behavior is observed for `uv 0.13.10` only. It is not a stable uv contract; the
  receipt is treated as mutable and is verified, not trusted.
- Personal-root snapshots are bounded (`4000` entries per root; content hashes only for files
  ≤ `64 KiB`, with a `32 MiB` hash budget). `~/.cache/uv` and `~/.local/share/uv` are reported as
  truncated on this workstation; a change deeper than the recorded prefix would not be seen. Scratch
  siblings are snapshotted without truncation and compared exactly (content, mode, uid/gid, inode,
  device, mtime).
- The harness does not enumerate descendant processes of `uv`, does not run cask/Homebrew code, and
  does not test interruption or concurrency. It has no automatic retry.
- Only the staged copy of the pinned `uv` under `<root>/uv/` is executed; neither a personal `uv`
  nor an artifact-directory binary is run. `--provision DIR` without `--download` deliberately does
  not execute anything, so it verifies digests but not the `uv --version` line; that line is verified
  by the provisioning download step and by every fixture run against its staged copy.
- `--self-test` executes the destination, alias, provisioning/symlink and swapped-profile/staged
  binary refusals non-destructively inside its own temporary directory. It cannot prove that a
  refusal survives a concurrent attacker; the sequential guard is what is measured.
- The fixture leaves the root behind for inspection and never claims cleanup. The index server and
  listener are closed on every ordinary exit path (including scenario failure); an uncatchable kill
  relies on the OS to close the socket.
- `--host` remains the pre-F infrastructure mode: contained service/runner/transport and Swift
  build seams plus host write admission, with no mutation. `--integrated` is the accepted-F mode
  described above; it still opens no native window, performs no Accessibility click-through and
  provides no M14-G acceptance or D-021 grant. The checked-in `README.md` commands are the
  interface; no product switch, default service or shipped catalogue entry is changed by them.
- `--stage-only` deliberately leaves the session untouched: it writes no control document, closes
  no listener and removes no installation. That is what makes a fresh native replay possible; it is
  not a substitute for the headless lifecycle evidence.
- The broker boundary is a **test-only** process split, not a product capability and not a security
  boundary. It exists because macOS refuses a nested seatbelt inside the app's own profile. It
  accepts four named operations with fixed shapes, has no shell, no free-form argv, no configurable
  executable/profile/timeout, and no network listener (the mailbox is a file directory inside the
  owned root). The mailbox is a sequential single-broker queue: a concurrent writer inside the owned
  root is not modelled.
- A request whose client deadline expires is recorded as a late/absent answer in
  `client-receipts.jsonl`; the broker still finishes that request and records the real launch in
  `broker-receipts.jsonl`, so the two logs must be read together when comparing native behaviour.
- `--integrated` and `--stage-only` create a private canary directory **beside** the owned root
  (`$TMPDIR/agent-lens-m14-canary.<run id>`) for the outside-write refusal. It is retained for
  inspection like the root itself and is never written by a product process.
- The console-script launcher bound is a real constraint of `uv 0.13.10`: with a longer root the
  tool writes a `#!/bin/sh` trampoline instead of the direct `#!` launcher even when the interpreter
  path alone is under 127 bytes, and the fixture then fails closed at the actual-launcher check. Keep
  the physical root at 89 characters or fewer (this candidate used 84; a 91-character root produced
  the trampoline for `hermes-agent` and failed closed).
- The write admission is a sequential, single-process guard. It is bounded to the owned root and its
  own record; it makes no claim about a concurrent writer that already has access to that root, and
  it does not harden the wider account.
- The staged native app build depends on the shipping `AgentLensApp.swift` having exactly one
  `@main` declaration on `AgentLensAppEntry`. The host asserts that token and fails loudly if the
  product file changes shape; it never edits the product file itself.
