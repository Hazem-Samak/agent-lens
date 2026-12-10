# M16 acceptance

## Baseline

The working branch is `codex/m16-retention`, based on the merged M15 closeout `ba7727257893b798da2bf3fc75d2afc187acc160`. Codex reviewed the [plan](../briefs/M16-plan.md) and reran acceptance. Luna 6 with maximum reasoning effort is the sole implementer.

In a disposable archive of the base, macOS 27.2.1 (`26B131`, arm64) with Apple Swift 6.4.2 built the debug app and passed 875 Core tests, 184 AppSupport tests, 21 Core import-guard fixtures and all 10 packaging checks. The managed outer sandbox prevented nested Seatbelt profiles from running. The successful reruns gave the existing fixtures permission to apply their own profiles from the disposable checkout. No changes to test assertions were needed.

An Accessibility read of a disposable development app observed exactly one installed tool from the synthetic fixture and a total of 14 catalogue entries. The staged bundle used a unique bundle identifier, a disposable home and cache directory, and a fixture-only shell PATH. This establishes the native test setup for the following phases.

## M16-A — Saved inventory storage

Accepted at `8082dc702fc56b70b3bbac965f2f5f0d603ca68c`. The only implementation paths are the AppSupport saved-inventory type and its tests. The disk projection contains schema version, timestamp, display counts, degraded environment and validated installed registry IDs. It cannot recreate a live inventory entry.

The orchestrator reran `swift test --no-parallel --filter SavedInventory` in a disposable checkout, then matched the tested file hashes before committing. The local invocation used writable Clang and SwiftPM module caches, `--disable-sandbox --build-system swiftbuild`, and the Command Line Tools Swift Testing plugin. All nine cases passed. They cover the projected fields and raw document keys, empty versus all-missing inventories, an installed fixture with a cache-incompatible registry ID, invalid documents, oversized and special files, a symlinked cache directory with an outside sentinel, unavailable storage, older and failed writes, and concurrent access. The scoped staged whitespace check passed. Runtime launch wiring belongs to [M16-B](../briefs/M16-B-cached-launch.md).

## M16-B — Cached launch

Accepted after an independent candidate bundle build and 15/15 focused Swift cases, including the nine saved-storage cases and six launch cases. The launch tests cover cache-first rendering while the live scanner is gated, zero update probes or saved-data action authorization, changed installation identity, cancellation without changing the saved timestamp, malformed cache, failed scan and retry, and late cache arrival. The prior candidate with the same product source also passed all 198 AppSupport tests before the cancellation case was added.

In a preview build of the production app, Accessibility observed the Saved Inventory heading during the fixture's gated fresh scan. It then observed one current installation and 14 known tools, and the disposable cache document showed one installed registry ID, `codex`, with a new observation time. The initial saved file had two installations.

Three separately launched, instrumented debug bundles on this arm64 macOS 27.2.1 host measured 348.0 ms, 320.0 ms, and 360.7 ms from Swift app entry to the first native draw inside the visible saved summary. A test-only AppKit view recorded elapsed monotonic time in a disposable source copy. All three measurements were above the 300 ms target. The endpoint excludes dynamic loader time and the result is specific to the instrumented debug build. Repeat with the combined candidate.
