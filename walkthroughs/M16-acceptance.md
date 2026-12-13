# M16 acceptance

## Baseline

The working branch is `codex/m16-retention`, based on the merged M15 closeout `ba7727257893b798da2bf3fc75d2afc187acc160`. Codex reviewed the [plan](../briefs/M16-plan.md) and reran acceptance. Luna 6 with maximum reasoning effort is the sole implementer.

In a disposable archive of the base, macOS 27.2.1 (`26B131`, arm64) with Apple Swift 6.4.2 built the debug app and passed 875 Core tests, 184 AppSupport tests, 21 Core import-guard fixtures and all 10 packaging checks. The managed outer sandbox prevented nested Seatbelt profiles from running. The successful reruns gave the existing fixtures permission to apply their own profiles from the disposable checkout. No changes to test assertions were needed.

An Accessibility read of a disposable development app observed exactly one installed tool from the synthetic fixture and a total of 14 catalogue entries. The staged bundle used a unique bundle identifier, a disposable home and cache directory, and a fixture-only shell PATH. This establishes the native test setup for the following phases.

## M16-A — Saved inventory storage

Accepted at `8082dc702fc56b70b3bbac965f2f5f0d603ca68c`. The only implementation paths are the AppSupport saved-inventory type and its tests. The disk projection contains schema version, timestamp, display counts, degraded environment and validated installed registry IDs. It cannot recreate a live inventory entry.

The orchestrator reran `swift test --no-parallel --filter SavedInventory` in a disposable checkout, then matched the tested file hashes before committing. The local invocation used writable Clang and SwiftPM module caches, `--disable-sandbox --build-system swiftbuild`, and the Command Line Tools Swift Testing plugin. All nine cases passed. They cover the projected fields and raw document keys, empty versus all-missing inventories, an installed fixture with a cache-incompatible registry ID, invalid documents, oversized and special files, a symlinked cache directory with an outside sentinel, unavailable storage, older and failed writes, and concurrent access. The scoped staged whitespace check passed. Runtime launch wiring belongs to [M16-B](../briefs/M16-B-cached-launch.md).

## M16-B — Cached launch

Accepted at `a6c79bbcdbef468601ef013d347e78fe8ca22f99` after an independent candidate bundle build and 15/15 focused Swift cases, including the nine saved-storage cases and six launch cases. The launch tests cover cache-first rendering while the live scanner is gated, zero update probes or saved-data action authorization, changed installation identity, cancellation without changing the saved timestamp, malformed cache, failed scan and retry, and late cache arrival. The subsequent full run against the accepted product hashes passed 875 Core and 199 AppSupport tests.

In a preview build of the production app, Accessibility observed the Saved Inventory heading during the fixture's gated fresh scan. It then observed one current installation and 14 known tools, and the disposable cache document showed one installed registry ID, `codex`, with a new observation time. The initial saved file had two installations.

Three separately launched, instrumented debug bundles on this MacBook Air (Mac16,12, Apple M4, 16 GB, macOS 27.2.1) measured 348.0 ms, 320.0 ms, and 360.7 ms from Swift app entry to the first native draw inside the visible saved summary. Three optimized bundles from the same preview and instrumentation measured 361.7 ms, 384.8 ms, and 314.7 ms. A test-only AppKit view recorded elapsed monotonic time in a disposable source copy. All six measurements were above the 300 ms target. The endpoint excludes dynamic loader time. Repeat with the combined candidate.

## M16-C — Menu bar and activation

Accepted at `7e5647be9a5e8ef15485f8fbe88e2dd7bde403a9`. The subsequent full Swift run passed 875 Core and 204 AppSupport tests.

The original candidate using a SwiftUI status scene froze after opening its window and before capturing the fixture shell. A targeted process sample showed repeated SwiftUI main-menu graph transactions at roughly one CPU core. A disposable comparison removed only the status scene and restored Accessibility, one shell capture, and the transition from two saved installations to one live installation. The accepted design uses AppKit's status item alongside the existing SwiftUI window.

The orchestrator built the candidate independently and reran all 204 AppSupport tests. The five new retention cases cover monotonic age and retry cooldown, stale and coalesced refresh, no automatic manager query, prepared-operation and ownership-verification admission, and failure/cancellation behavior. A real machine sleep was unnecessary for these tests. The production subscription uses the workspace wake notification.

In the disposable production bundle, the native Settings toggle started off. After enabling it and closing the window, the same process reopened one window without another shell capture or version query. After turning it off and closing again, the fixture process exited. A separate instrumented copy verified that enabling the preference inserted a visible AppKit status item whose menu showed unchecked updates, zero observed conflicts, and Open and Quit commands. The reopen and quit evidence used the operating system reopen and app command paths.

In a follow-up launch timing probe on the accepted C code, two saved-cache runs published counts at 319.6 ms and 318.6 ms after Swift entry, then drew the saved summary at 349.6 ms and 333.7 ms. The Overview had already drawn at 301.5 ms and 272.9 ms. Two launches with an absent cache drew the Overview at 315.1 ms and 300.1 ms. These instrumented debug samples identify both window startup and the publication of cached facts as contributors to the time before the saved summary became visible.

## M16-D — Periodic checks

Accepted at `7d5dd3da38a9ab1e3aeca1db3909fa3f05e10d35`. The independent AppSupport run passed 215 tests, and the exact final focused run passed all 16 retention and scheduling cases. The new tests cover the default-off and daily boundaries, a late wake with no replay, automatic dispatch when a fake sleeper reaches its deadline, one-minute deferral during busy work, rapid opt-out and opt-in during cancellation, and a quit that joins the scheduler's work. They also exercise the real model's admission gate with a prepared operation and a running manual check. The model cases distinguish a verified current version, a per-tool unknown result, an overall failed check, and cancellation. Check history is held in the running model.

In the disposable app, Accessibility showed the automatic setting off and no completed check in a fresh session. Enabling it caused no additional shell capture or version query before the deadline. An explicit Check action recorded a last-check time and added one version query. The app quit with the scheduled wait enabled. On relaunch the opt-in remained enabled and the last-check display reset to “Never checked for updates.”

## M16-E — Early cache read and combined acceptance

Accepted at `36747a5af5d7ca17d4d4b1f0295d75c82b2a7010` after a two-axis review of the pull-request candidate and its corrections. The production app begins its bounded asynchronous saved-display read during controller initialization. The initial window scan adopts that read. While that scan is pending, the dated saved summary provides counts, and the live toolbar and sidebar counts appear once a snapshot is accepted. The startup read never recreates an entry that can reach ownership or operation actions.

- The clean local build and serial Swift suite passed 1,099 tests, including 875 Core and 224 AppSupport, with zero failures and zero skips on the accepted bytes. The Core import guard scanned 51 source files, all 21 guard fixtures passed, and the independently built debug bundle passed all 10 packaging tests. The suite ran with `swift test --no-parallel`. The first invocation failed before any test with the Command Line Tools `TestingMacros … plugin not found` error and was rerun once with the invocation-local plugin-path workaround documented in `docs/CONTRIBUTING.md`; both runs are recorded here.
- The final eight cached-launch cases passed on the exact committed source and test hashes. The full suite used the same product bytes with an earlier revision of the launch test. The focused rerun covered the strengthened read-count assertion and synthetic gate cleanup.
- The native acceptance bundle showed Saved Inventory at launch, then 14 known tools and one live fixture installation. Both Settings switches began off. Opting in added no scan or update check before the deadline. With the menu-bar item enabled, closing and reopening kept the same process and shell capture and version-probe counts. Explicit Quit exited while an automatic wait was enabled. Scheduled deadlines, busy deferral, and wake coalescing were exercised with injected time.

The combined debug timing copy published cached counts at 101.1, 137.3, and 104.5 ms from Swift entry. The saved summary drew at 257.8, 316.9, and 289.8 ms. The optimized copy published counts at 120.1, 125.1, and 132.6 ms and drew the summary at 290.9, 303.5, and 305.4 ms. Each saved-summary draw was within 0.5 ms of its Overview draw. **The 300 ms saved-summary draw target was not met.** Three of the six samples missed it. The same MacBook Air and test-only AppKit timing method were used. These timings begin at Swift app entry and exclude loader time. The owner accepted the milestone with this miss disclosed: the endpoint was not weakened and no sample was re-run to improve the figure.

### Post-review corrections

A two-axis review of the pull-request candidate (Standards and Spec) ran before this delivery and produced the corrections accepted at `36747a5af5d7ca17d4d4b1f0295d75c82b2a7010`. The scheduler spin fix landed earlier, at `b9b369a`.

- The last-check line reported a check that could not answer for an installed tool as an unqualified success. The status item carried the same defect in a worse form: it counted a catalogue entry that is not installed as an unanswered tool, because a not-installed tool carries the neutral `.unknown(notInstalled)` result. With a fourteen-entry catalogue that made "Updates unknown" permanent and left "0 updates" unreachable in practice. One `UpdateAnswerCoverage` decision on `InventorySnapshot` now answers the question once: of the tools that are actually installed, did every one get a definitive answer? A tool that is not installed is never a gap, because it had no update question. Two regression tests cover both directions.
- The saved-inventory read task is now `@ObservationIgnored` like its neighbours.
- The README and Settings copy now state that a blocked check is retried about a minute later instead of implying a single wait.

**Uncovered requirement.** The native status-item menu was NOT re-walked after the update-answer coverage rule changed, so the menu wording observed in the M16-C section — "unchecked updates" — applies to the pre-correction build. The corrected rule reports "0 updates" for that same fixture, because its one installed tool was answered and its absent catalogue entries were never unanswered. The corrected rule is covered by unit tests; the native rendering of the corrected summary is the precise requirement left uncovered, and no native claim is made for it here.

## Delivery — 2026-12-13

After the measured candidate, `3bdc1125308130b4116f604adbf1224737f774b8` preserved incomplete-check history across later changes to live facts and made reopen wait for cancelled startup work before resuming a single scan. Regression tests cover both changes and cancellation during that wait. The measurements and counts above belong to their stated candidates, not a new native run.

[PR #7](https://github.com/Hazem-Samak/agent-lens/pull/7) merged into `main` on 2026-12-13 at `d467d33` (head `3bdc112`). Hosted [CI](https://github.com/Hazem-Samak/agent-lens/actions/runs/49099871354) passed on that merge. No release was authorized. The merge tree matches the final branch head. The timing miss and native menu coverage gap above remain on record.
