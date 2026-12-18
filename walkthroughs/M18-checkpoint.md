# M18 checkpoint · 18 December 2026

**Paused by owner at C2 on `codex/m18-release-candidate`.** This push preserves work in progress. C2 remains open under D-021. No capability was removed or downgraded. Do not start D while C2 is open. No PR, merge, tag or release is authorized by this checkpoint.

The [frozen plan](../briefs/M18-plan.md) and [decisions](../DECISIONS.md) still apply. The scope is arm64 (D-026). macOS 14 is the declared minimum and its untested status carries to M19 under D-027. The earlier host was macOS 27.3 arm64. No test on the proposed second Mac or guest OS is claimed.

## Candidate and completed work

- **A · Optimized build.** Release source `90539845404d8abe589f6c17149fedc30ef88a08` removed local build paths from the app and CLI. The tested branch revision `aee279cdb559f444c8357508bea424ff691bad09` changed only the SwiftPM packaging test. This checkpoint adds documentation and an evidence index. Keep the original candidate for comparisons.
- **B · Accepted.** A separate account on the same Mac could not access the checkout or builds. The first launch used the inner executable from Terminal despite its scripted Finder label. After a full quit, Finder launched the Applications copy with 14 known and zero installed. Spotlight launched that same copy after another quit. The 691 seconds recorded before search do not measure indexing. Settings explained an inaccessible Homebrew directory and created no link. A separate controlled journey passed 141 checks covering fixture npm removal and the owned CLI link through installation, relaunch and removal. Quarantine and first-open prompts remain for E.
- **C1 · Accepted with limits.** Offline run `off-1217144349` passed 507 checks and supplement `off-1217144932` passed 148. Direct online run `on-1217153924` passed 467 checks. All 14 catalogue entries and 23 enabled latest-check segments were covered. Live metadata included a prerelease refusal for dsh. Six Python provenance refusals were observed with connectivity available. Synthetic managers and representative package identities limit the scope. PyPI corroboration used a separate live capture. Exclude the earlier interposed run. The corrected record changes only the environment descriptions of all eight npm rows to disclose the native UUID directory exception. Original outcomes were preserved.
- **C2 · Partial.** MiniMax and GLM independently confirmed 33 completed cases. Grok returned an internal error and GLM served as the approved fallback. Neither review accepted C2 as a whole. The coordinator subsequently corrected the evidence index, command labels, C1 links and source history. The revised index has coordinator verification only.

## Operation and control results

| Installation | Update | Uninstall | Target changed before confirmation |
| --- | --- | --- | --- |
| Codex via npm | Passed | Passed | Both passed |
| Hermes via Homebrew formula | Passed | Passed | Both passed |
| Aider via Homebrew formula | Passed | Passed | Both passed |
| Goose via Homebrew formula | Passed | Passed | Both passed |
| Kiro CLI via Homebrew cask | Passed | Passed | Both passed |
| Hermes via uv | Blocked | Passed | Update blocked, uninstall passed |
| Aider via uv | Blocked | Passed | Update blocked, uninstall passed |

The [38-case index](M18-C2-checkpoint.csv) records 12 of 14 lifecycles, 12 of 14 target-change refusals and 9 of 10 additional controls. All four manager failure and recovery journeys passed, including uv uninstall. So did formula dependent removal refusal, cask app and uninstall-stanza refusals, and uv unknown and custom provenance refusals. The pinned uv requirement refusal is blocked. No app or manager launched for the five blocked cases.

Each completed lifecycle used a fresh disposable installation, ownership proof, preview, cancel, fresh preview, PID-bound AXPress confirmation, one recorded mutation, exit zero, receipt checks, unrelated sentinels and a rescan. Both previews were checked against the manager log, allowing distinct canceled npm scratch roots. Drift tests changed target identity. Real staged managers used logging wrappers or a Homebrew logging prelude and synthetic payloads. Homebrew used local taps and files. npm and uv setup used loopback HTTPS with no upstream. These results establish no public uv upgrade.

### Evidence decisions and limits

- Carry forward individual verified cases only. Some completed before a later failure in their batch. A duplicate drift directory name stopped batch 061309 after six successful controls. The harness subsequently used unique names. Retries used fresh roots. Retain failed attempts and never infer a full-suite pass.
- Three passes used the final executable harness code, two used revision 2 and 28 used earlier revision 3 code. All 33 have receipts, matching candidate identity and independent review. For ten rows a historical helper is unavailable. The CSV names it. Repeat those rows for an exact replay under the final harness. Apply the plan's fresh-result rule to every changed test or instruction.
- Shared temporary ancestor names were visible. Unrelated temp file reads were denied after the isolation fix. The exploratory one-byte marker in a prior test directory is excluded. The final npm scan profile allowed only UUID-v4 directory nodes in native temp, with existing entries denied and rechecked. A concurrent creation race remains. Operation scratch used fixture temp. Earlier cleanup counts and the isolated cleanup error were observations without retained transcripts and are excluded from acceptance evidence.
- Use the private audit-v2 index over the original C2 narrative. The CSV contains SHA-256 digests of each receipt, batch summary, harness manifest and applicable C1 row. Harness and C1 row digests use compact sorted-key JSON with ASCII escaping. All 14 operation IDs join to the corrected C1 references.

## Parked environment decision

The release PyPI probe uses curl with `--noproxy *`. uv rejects proxy and trust overrides and runs with a fixed environment. Local sandbox rules rejected named and numeric remote hosts. A blanket outbound HTTPS allowance does not enforce the intended restriction. The app requires an available update before the pinned refusal can be exercised. Keep the five cases blocked until a separately enforced route is demonstrated. No product defect has been established.

The second MacBook Air M4 has 16 GB RAM and ran Tahoe 26.0. The last storage screen showed 98.91 GB free. VirtualBuddy reached configuration for **Agent Lens Test** with Tahoe 26.3.2, 64 GB virtual disk, 5 CPUs and 8 GB RAM. The owner paused over the 19.33 GB download. Download completion, guest creation and network isolation are unverified. NAT alone does not satisfy the test.

A separate standard account plus a temporary outbound filter such as Little Snitch was investigated as a lower-data option. It requires system-wide extension permission. No filter, account change, purchase or network change was approved for this route. No data budget is guaranteed. A metadata check returned Hermes 0.19.0, below the synthetic 0.23.1 starting version, and Aider 0.86.2. Recheck the live index, interpreter compatibility and executable identities before selecting older disposable fixtures. Never change the shipped registry or fabricate public provenance.

## Resume only on owner request

1. Verify branch history, the saved release manifest and all build inputs. Follow the plan's invalidation rules if anything changed. Preserve the original raw records.
2. Agree on the environment and data budget with the owner before installing anything. Give one simple step at a time. Prove that only the intended PyPI HTTPS hosts (`pypi.org` and `files.pythonhosted.org`) and required name resolution are reachable, including child processes. Test denied destinations, private-file isolation, scratch writes, cleanup and restoration before any real update. Stop if isolation cannot be proven.
3. Recheck the requested Pi implementer (Token Harbor DeepSeek V4.1 Flash 1214, max), Grok 4.7 High and MiniMax M3.1 Flash Max reviewers, with Pi Token Harbor GLM 5.3 Flash Max as first reviewer fallback. Use a bounded brief and independent safety review. Run the two uv updates, both drift controls and pinned refusal against the same release, plus any required reruns.
4. Require coordinator verification and independent clearance of the joined C1/C2 record before D. Keep the M16 startup and native menu checks for D, documentation and notices for E, and combined acceptance for F.

## Private archive

On the coordinating Mac, look under `~/Library/Application Support/AgentLens-M18-pause.*` for the candidate, phase records, selected transcripts, harness sources and `PAUSE.sha256`. Verify with `shasum -a 256 -c PAUSE.sha256` inside that directory. Raw screenshots, local paths, binaries, fixture trees and personal data stay out of Git. The archive does not recreate every disposable installation. Original scripts may reference temporary paths.

| Artifact | SHA-256 |
| --- | --- |
| Release manifest, 11 entries | `f911a6a1b00e5211db7ae7e65f2f184ae0942131c62f2b389c96bd2a6904608d` |
| Bundled registry | `c19566708f08a58accec07a78558bc2ddd708b2056e80414b9a01fad444e1058` |
| Capability matrix | `64370189b08ba701da5c516ce1e01fec0b9ed84984a4f9e1d0b8ad58f9cd575a` |
| Corrected C1 online rows | `8321afe4f44099952ddd6036fb0b354bf7ac75a0db99fb42fc7dfe2b4e0df0f8` |
| C2 staged sources manifest | `63353392ef8fc00c6a885d3c34fb25a1d6f756f28ae2fe22ecabf26f10b70cb0` |
| Private archive checksum list | `205e4816dc140d29596283bf9d60f8177360167d3e3904ed26924a233be022df` |
