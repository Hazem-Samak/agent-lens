# M16-E — Cached startup timing and combined acceptance

Base `7d5dd3da38a9ab1e3aeca1db3909fa3f05e10d35` on `codex/m16-retention` after accepted periodic checks D. See the [M16 plan](M16-plan.md) and [acceptance record](../walkthroughs/M16-acceptance.md).

The root-owned timing probe on accepted C showed a published cache at 319.6 and 318.6 ms and the saved view drawing at 349.6 and 333.7 ms after Swift app entry. An isolated experiment started the same bounded asynchronous cache read from the app controller before the window task. Cached counts published at 109–119 ms, with first saved draws at 273.8, 289.3, and 291.2 ms. These are diagnostic samples from instrumented debug copies, not an accepted product change.

## Implementation and review

- Implement app-owned early saved-display preparation through the existing optional store and model. Begin only the bounded read from the controller's production initialization. Keep file I/O asynchronous and off the main actor. Launch continues to own the fresh scan and its cancellation. Bundle preflight, CLI, and existing fixture initializers must remain free of production cache access.
- Coalesce the early read with the initial window launch. Publish the cached view only while the original startup is still applicable and before fresh facts are accepted. Resolve optional names asynchronously. A canceled or superseded launch, explicit Rescan, and a late saved read cannot republish outdated results over live inventory. The cache DTO remains outside selection and action inputs.
- Present live toolbar and sidebar inventory counts only once a live snapshot exists. The saved summary already presents its own dated counts. Keep live zero counts when a successful scan actually reported zero.
- Keep the existing late-read, cancel, missing/corrupt, failure/retry and empty-catalogue behavior. Add focused coverage for early read before window launch, adoption by the single initial launch without a duplicate read, and a late early-read result after live acceptance or a superseding action. Use isolated scratch. Do not add production timing probes.
- Implementation allow-list is `Sources/AgentLensApp/AppRetentionController.swift`, `Sources/AgentLensApp/MainWindow.swift`, `Sources/AgentLensAppSupport/InventoryViewModel.swift`, and `Tests/AgentLensAppSupportTests/SavedInventoryLaunchTests.swift`. Luna is sole product implementer. Leave the diff uncommitted so the orchestrator can review it, build, and rerun the same timing fixture.

## Orchestrator acceptance

- Run a clean Core import guard and its fixtures, Swift build, complete serial Swift tests, debug app packaging and the existing packaging suite. Independently match reviewed source hashes. Make no hosted or publication claim from local evidence.
- Repeat the native saved-then-live walkthrough with an isolated configured home. Drive the optional AppKit menu-bar setting, same-process close and reopen, explicit quit, and the periodic Settings switch. Verify an opt-in does not probe before its deadline, with cadence, busy/preview coalescing, wake and cancellation exercised with fake time. Record actual UI and non-UI evidence separately.
- Use the same Swift-entry to first native draw endpoint for an instrumented copy of the combined candidate. Record hardware, OS, build mode, sample values and endpoint limits. If there is still a measured miss, state it and retain correct concurrent behavior.
- Update the milestone log, active roadmap and user-facing feature documentation to match verified behavior. Delivery update: [PR #7](https://github.com/Hazem-Samak/agent-lens/pull/7) merged into `main` on 2026-12-13 at `d467d33` (head `3bdc112`). Hosted [CI](https://github.com/Hazem-Samak/agent-lens/actions/runs/49099871354) passed on that merge. No release was authorized. The next product milestone is M17.
