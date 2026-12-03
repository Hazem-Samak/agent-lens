// InventoryViewModelTests — M7 stage 3: the main-actor state contract over the accepted
// `InventoryService` (M7 brief §"Proposed architecture and state contract", stage 3).
//
// Every fixture is synthetic and immutable: a JSON registry, a closed-PATH login-shell environment,
// an injected scanner, a scripted manager runner, a fixed clock, and a test-owned cache URL in
// approved scratch. No test launches a real login shell, reads the real PATH, runs a package
// manager, or touches the real Agent Lens cache.
//
// The scratch/registry/environment/service helpers and the gated scanner seam live in
// `InventoryServiceTests.swift` (same target) and are reused here unmodified.

import Foundation
import Testing
@testable import AgentLensCore
@testable import AgentLensAppSupport

// MARK: Fixtures for the view-model tests

/// The identity of the Update presentation currently on screen. A test Confirm, Cancel or dismissal
/// carries it exactly like the sheet that reviewed that presentation; a superseded document must
/// pass the token it captured earlier instead.
@MainActor
private func presentedUpdateToken(_ viewModel: InventoryViewModel) throws -> OperationPresentationToken {
    try #require(viewModel.updatePresentationToken)
}

/// The identity of the Uninstall presentation currently on screen.
@MainActor
private func presentedUninstallToken(_ viewModel: InventoryViewModel) throws -> OperationPresentationToken {
    try #require(viewModel.uninstallPresentationToken)
}

/// A registry loader that answers with a scripted sequence and then fails, so one produced service
/// can prove "first action succeeds, later action fails" without a second service shape.
final class ScriptedRegistryLoader: @unchecked Sendable {
    private let lock = NSLock()
    private var attempts = 0
    private let payloads: [Data]
    private let failure: any Error

    /// `payloads` are used in order; every attempt after them throws `failure`.
    init(payloads: [Data], failure: any Error = DetectorRegistryError.duplicateId("fixture")) {
        self.payloads = payloads
        self.failure = failure
    }

    var attemptCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return attempts
    }

    func load() throws -> [DetectorDefinition] {
        lock.lock()
        let attempt = attempts
        attempts += 1
        lock.unlock()
        guard attempt < payloads.count else { throw failure }
        return try DetectorRegistry.validate(data: payloads[attempt])
    }
}

/// A main-actor counter. Nothing in the pipeline may monopolize the main actor, so a main-actor task
/// scheduled while a bounded scan is gated must still run.
@MainActor
final class MainActorHeartbeat {
    private(set) var beats = 0
    func beat() { beats += 1 }
}

/// Raised when the main actor never got a chance to run inside the watchdog window.
enum MainActorProbeTimeout: Error, Equatable {
    case heartbeatNeverObserved
}

/// Bounded watchdog: waits until the main actor has run a task, or fails with a typed reason rather
/// than polling forever.
@MainActor
func awaitMainActorHeartbeat(
    _ heartbeat: MainActorHeartbeat,
    timeout: TimeInterval = 5
) async throws {
    Task { @MainActor in heartbeat.beat() }
    let deadline = Date().addingTimeInterval(timeout)
    while heartbeat.beats == 0 {
        guard Date() < deadline else { throw MainActorProbeTimeout.heartbeatNeverObserved }
        try await Task.sleep(nanoseconds: 2_000_000)
    }
}

// MARK: Cycle A — idle and the initial local-only launch

@MainActor
@Test func idleViewModelHasNoFactsAndLaunchPublishesLocalOnlyCounts() async throws {
    let root = try appSupportScratchRoot("vm-launch")
    defer { try? FileManager.default.removeItem(at: root) }
    let bin = root.appendingPathComponent("bin", isDirectory: true)
    try writeFixtureExecutable(bin.appendingPathComponent("alpha"))
    let cacheURL = root.appendingPathComponent("absent/cache.json")
    let runner = RecordingManagerRunner(handler: forbiddenManagerHandler())
    let viewModel = InventoryViewModel(
        service: makeService(
            registryData: registryJSON([
                RegistryRow(id: "alpha-id", displayName: "Alpha", executableName: "alpha"),
                RegistryRow(id: "beta-id", displayName: "Beta", executableName: "beta"),
                RegistryRow(id: "gamma-id", displayName: "Gamma", executableName: "gamma"),
            ]),
            pathEntries: [bin.path],
            cacheURL: cacheURL,
            currentDirectory: root.path,
            runner: runner
        )
    )

    // Idle: no facts, no counts, nothing selected, not busy.
    #expect(viewModel.phase == .idle)
    #expect(viewModel.entries.isEmpty)
    #expect(viewModel.filteredEntries.isEmpty)
    #expect(viewModel.knownToolCount == 0)
    #expect(viewModel.installedToolCount == 0)
    #expect(viewModel.updateAvailableCount == 0)
    #expect(viewModel.selectedEntry == nil)
    #expect(viewModel.freshnessFailure == nil)
    #expect(viewModel.updateFailure == nil)
    #expect(!viewModel.isBusy)

    await viewModel.launch()

    // Launch is local-only: registry order is preserved, missing tools are counted as known but not
    // installed, no update probe ran, and the cache was never created.
    #expect(viewModel.phase == .ready)
    #expect(viewModel.entries.map(\.registryID) == ["alpha-id", "beta-id", "gamma-id"])
    #expect(viewModel.installStates == [.installedAndOnPath, .notInstalled, .notInstalled])
    #expect(viewModel.knownToolCount == 3)
    #expect(viewModel.installedToolCount == 1)
    #expect(viewModel.updateAvailableCount == 0)
    #expect(viewModel.entries.allSatisfy { $0.update == nil })
    // The full snapshot is never filtered, and selection defaults to a real entry.
    #expect(viewModel.filteredEntries.count == 3)
    #expect(viewModel.selectedRegistryID == "alpha-id")
    #expect(viewModel.selectedEntry?.registryID == "alpha-id")
    #expect(!viewModel.isDegradedEnvironment)
    #expect(runner.invocationCount == 0)
    #expect(cacheArtifactsAbsent(cacheURL))
    #expect(!viewModel.isBusy)
}

// MARK: Cycle A2 — launch is idempotent, cancellation reaches the owned pipeline

/// A view-model whose registry holds two tools and whose scans stop at a controlled gate: the
/// fixture the launch-idempotence and cancellation tests share. The registry never changes, so a
/// second scan is observable as a second scanner invocation rather than as new facts.
@MainActor
struct GatedViewModelFixture {
    let root: URL
    let scanner: GatedScanner
    let runner: RecordingManagerRunner
    let viewModel: InventoryViewModel

    init(_ label: String) throws {
        root = try appSupportScratchRoot(label)
        let bin = root.appendingPathComponent("bin", isDirectory: true)
        scanner = GatedScanner()
        runner = RecordingManagerRunner(handler: forbiddenManagerHandler())
        viewModel = InventoryViewModel(
            service: makeService(
                registryData: registryJSON([
                    RegistryRow(id: "first-id", displayName: "First", executableName: "first-tool"),
                    RegistryRow(id: "second-id", displayName: "Second", executableName: "second-tool"),
                ]),
                pathEntries: [bin.path],
                cacheURL: root.appendingPathComponent("cache.json"),
                currentDirectory: root.path,
                scanner: scanner,
                runner: runner
            )
        )
    }

    /// Ends the fixture and guarantees the utility-queue worker is never left parked inside the gate.
    func cleanUp() {
        scanner.releaseFirstCall()
        try? FileManager.default.removeItem(at: root)
    }
}

@MainActor
@Test func repeatedLaunchPerformsOneRegistryAndLocalScan() async throws {
    let fixture = try GatedViewModelFixture("vm-launch-idempotent")
    defer { fixture.cleanUp() }
    let scanner = fixture.scanner
    let runner = fixture.runner

    let firstLaunch = Task { await fixture.viewModel.launch() }
    try await scanner.waitForFirstCall()
    scanner.releaseFirstCall()
    await firstLaunch.value

    #expect(fixture.viewModel.phase == .ready)
    #expect(fixture.viewModel.entries.map(\.registryID) == ["first-id", "second-id"])
    #expect(scanner.invocationCount == 2)

    // The same window launching again: the registry is not re-read, no tool is scanned a second
    // time, no manager command runs, and the published facts are untouched.
    await fixture.viewModel.launch()
    await fixture.viewModel.launch()

    #expect(fixture.viewModel.phase == .ready)
    #expect(fixture.viewModel.entries.map(\.registryID) == ["first-id", "second-id"])
    #expect(scanner.invocationCount == 2)
    #expect(runner.invocationCount == 0)
    #expect(!fixture.viewModel.isBusy)
}

@MainActor
@Test func cancellingLaunchAbandonsTheScanAndLetsALaterRescanRun() async throws {
    let fixture = try GatedViewModelFixture("vm-cancel-launch")
    defer { fixture.cleanUp() }
    let viewModel = fixture.viewModel
    let scanner = fixture.scanner
    let runner = fixture.runner

    let launch = Task { await viewModel.launch() }
    try await scanner.waitForFirstCall()
    #expect(viewModel.phase == .loadingLocal)

    // The window's `.task` is cancelled while the first bounded tool scan is inside the gate.
    launch.cancel()
    try await awaitMainActorHeartbeat(MainActorHeartbeat())

    // Nothing further was scanned while the bounded scan is still in flight: the cancellation has
    // not been allowed to publish a partial batch or an abandoned action's failure.
    #expect(scanner.invocationCount == 1)
    #expect(viewModel.entries.isEmpty)
    #expect(viewModel.freshnessFailure == nil)
    #expect(viewModel.updateFailure == nil)

    // Releasing the in-flight bounded scan lets the abandoned pipeline finish its cleanup: the
    // cancelled caller returns, the phase settles visibly, and the pipeline slot is free again.
    scanner.releaseFirstCall()
    await launch.value

    #expect(scanner.invocationCount == 1)
    #expect(viewModel.entries.isEmpty)
    #expect(viewModel.phase == .idle)
    #expect(viewModel.freshnessFailure == nil)
    #expect(!viewModel.isBusy)

    // The explicit recovery action works normally after the cancelled launch: the abandoned action
    // left no facts, no failure, and no occupied slot behind it.
    await viewModel.rescan()
    #expect(viewModel.phase == .ready)
    #expect(viewModel.entries.map(\.registryID) == ["first-id", "second-id"])
    #expect(scanner.invocationCount == 3)
    #expect(runner.invocationCount == 0)
    #expect(!viewModel.isBusy)
}

@MainActor
@Test func explicitCancelAbandonsTheScanAndLetsALaterRescanRun() async throws {
    let fixture = try GatedViewModelFixture("vm-cancel-method")
    defer { fixture.cleanUp() }
    let viewModel = fixture.viewModel
    let scanner = fixture.scanner

    let launch = Task { await viewModel.launch() }
    try await scanner.waitForFirstCall()

    // `cancel()` waits for the abandoned pipeline's cleanup, so it is started as its own task and
    // the release follows: the explicit elevator must not be able to deadlock behind its own gate.
    let cancellation = Task { await viewModel.cancel() }
    try await awaitMainActorHeartbeat(MainActorHeartbeat())

    #expect(scanner.invocationCount == 1)
    #expect(viewModel.entries.isEmpty)
    // The slot stays occupied until the abandoned pipeline's cleanup actually finishes, so no
    // second pipeline can start behind it.
    #expect(viewModel.isBusy)
    #expect(viewModel.phase == .loadingLocal)

    scanner.releaseFirstCall()
    await cancellation.value
    await launch.value

    // The abandoned action settled without publishing: no facts, no failure, and the slot is free.
    #expect(scanner.invocationCount == 1)
    #expect(viewModel.entries.isEmpty)
    #expect(viewModel.phase == .idle)
    #expect(viewModel.freshnessFailure == nil)
    #expect(!viewModel.isBusy)

    await viewModel.rescan()
    #expect(viewModel.phase == .ready)
    #expect(viewModel.entries.map(\.registryID) == ["first-id", "second-id"])
    #expect(scanner.invocationCount == 3)
}

// MARK: Cycle B — MainActor responsiveness and one pipeline at a time

@MainActor
@Test func launchKeepsTheMainActorResponsiveWhileABoundedScanIsGated() async throws {
    let root = try appSupportScratchRoot("vm-responsive")
    defer { try? FileManager.default.removeItem(at: root) }
    let bin = root.appendingPathComponent("bin", isDirectory: true)
    let scanner = GatedScanner()
    let runner = RecordingManagerRunner(handler: forbiddenManagerHandler())
    let viewModel = InventoryViewModel(
        service: makeService(
            registryData: registryJSON([
                RegistryRow(id: "first-id", displayName: "First", executableName: "first-tool"),
                RegistryRow(id: "second-id", displayName: "Second", executableName: "second-tool"),
            ]),
            pathEntries: [bin.path],
            cacheURL: root.appendingPathComponent("cache.json"),
            currentDirectory: root.path,
            scanner: scanner,
            runner: runner
        )
    )

    let launch = Task { await viewModel.launch() }
    defer { scanner.releaseFirstCall() }
    try await scanner.waitForFirstCall()

    // The bounded scan is in flight and the launch is suspended at it: the main actor still runs
    // other work, and no update probe can have started ahead of the local facts.
    try await awaitMainActorHeartbeat(MainActorHeartbeat())
    #expect(viewModel.phase == .loadingLocal)
    #expect(viewModel.entries.isEmpty)
    #expect(scanner.invocationCount == 1)
    #expect(runner.invocationCount == 0)

    scanner.releaseFirstCall()
    await launch.value

    #expect(viewModel.phase == .ready)
    #expect(viewModel.entries.map(\.registryID) == ["first-id", "second-id"])
    // Exactly one scan of every definition: the local phase ran once, in registry order.
    #expect(scanner.invocationCount == 2)
    #expect(runner.invocationCount == 0)
    #expect(!viewModel.isBusy)
}

@MainActor
@Test func conflictingActionCoalescesRatherThanStartingASecondPipeline() async throws {
    let root = try appSupportScratchRoot("vm-coalesce")
    defer { try? FileManager.default.removeItem(at: root) }
    let bin = root.appendingPathComponent("bin", isDirectory: true)
    let scanner = GatedScanner()
    let runner = RecordingManagerRunner(handler: forbiddenManagerHandler())
    let viewModel = InventoryViewModel(
        service: makeService(
            registryData: registryJSON([
                RegistryRow(id: "first-id", displayName: "First", executableName: "first-tool"),
                RegistryRow(id: "second-id", displayName: "Second", executableName: "second-tool"),
            ]),
            pathEntries: [bin.path],
            cacheURL: root.appendingPathComponent("cache.json"),
            currentDirectory: root.path,
            scanner: scanner,
            runner: runner
        )
    )

    let launch = Task { await viewModel.launch() }
    defer { scanner.releaseFirstCall() }
    try await scanner.waitForFirstCall()
    #expect(viewModel.isBusy)

    // A conflicting action returns without disturbing the running pipeline: no second scan, no
    // probe, and the running action's phase is untouched.
    await viewModel.refreshUpdates()
    #expect(viewModel.phase == .loadingLocal)
    #expect(scanner.invocationCount == 1)
    #expect(runner.invocationCount == 0)
    await viewModel.checkForUpdates()
    #expect(viewModel.phase == .loadingLocal)
    #expect(scanner.invocationCount == 1)
    #expect(runner.invocationCount == 0)

    scanner.releaseFirstCall()
    await launch.value

    // The coalesced actions ran no further local scan and no manager command at all.
    #expect(viewModel.phase == .ready)
    #expect(viewModel.entries.map(\.registryID) == ["first-id", "second-id"])
    #expect(scanner.invocationCount == 2)
    #expect(runner.invocationCount == 0)
    #expect(!viewModel.isBusy)
}

// MARK: Cycle C — selection and search identity

@MainActor
@Test func selectionAndSearchStayStableUnderDuplicateDisplayNamesAndRescan() async throws {
    let root = try appSupportScratchRoot("vm-selection")
    defer { try? FileManager.default.removeItem(at: root) }
    let bin = root.appendingPathComponent("bin", isDirectory: true)
    try writeFixtureExecutable(bin.appendingPathComponent("dup-b-tool"))
    try writeFixtureExecutable(bin.appendingPathComponent("other-tool"))
    // Two tools share one display name and the third is unrelated: only the registry ID may
    // distinguish `dup-a` from `dup-b`.
    let viewModel = InventoryViewModel(
        service: makeService(
            registryData: registryJSON([
                RegistryRow(id: "dup-a", displayName: "Duplicated", executableName: "dup-a-tool"),
                RegistryRow(id: "dup-b", displayName: "Duplicated", executableName: "dup-b-tool"),
                RegistryRow(id: "other", displayName: "Other", executableName: "other-tool"),
            ]),
            pathEntries: [bin.path],
            cacheURL: root.appendingPathComponent("cache.json"),
            currentDirectory: root.path
        )
    )

    await viewModel.launch()
    #expect(viewModel.filteredEntries.map(\.registryID) == ["dup-a", "dup-b", "other"])

    // Selecting the tool that is NOT first, by ID: the same display name must not steal it.
    viewModel.select(registryID: "dup-b")
    #expect(viewModel.selectedRegistryID == "dup-b")
    #expect(viewModel.selectedEntry?.definition.executableName == "dup-b-tool")
    #expect(viewModel.selectedEntry?.installState == .installedAndOnPath)

    // Selection is never stored as a filtered-row position: narrowing the search can hide the
    // selected entry without losing it.
    viewModel.searchText = "other"
    #expect(viewModel.filteredEntries.map(\.registryID) == ["other"])
    #expect(viewModel.selectedRegistryID == "dup-b")
    #expect(viewModel.selectedEntry?.registryID == "dup-b")

    // Search also reads the observed entry path, case-insensitively.
    viewModel.searchText = "DUP-B-TOOL"
    #expect(viewModel.filteredEntries.map(\.registryID) == ["dup-b"])

    // An unknown ID is refused rather than stored.
    viewModel.select(registryID: "not-a-registry-id")
    #expect(viewModel.selectedRegistryID == "dup-b")

    viewModel.searchText = ""
    #expect(viewModel.filteredEntries.count == 3)

    // A rescan republishes the same identities: the selection is retained by ID, not by index.
    await viewModel.rescan()
    #expect(viewModel.phase == .ready)
    #expect(viewModel.selectedRegistryID == "dup-b")
    #expect(viewModel.selectedEntry?.definition.executableName == "dup-b-tool")
}

/// The selection the user holds must survive a rescan that no longer contains it.
@MainActor
@Test func selectionReconcilesToFirstEntryWhenTheSelectedToolDisappears() async throws {
    let root = try appSupportScratchRoot("vm-reconcile")
    defer { try? FileManager.default.removeItem(at: root) }
    let bin = root.appendingPathComponent("bin", isDirectory: true)
    try writeFixtureExecutable(bin.appendingPathComponent("dup-a-tool"))
    try writeFixtureExecutable(bin.appendingPathComponent("dup-b-tool"))
    // The launch and the Check scan see two tools; the rescan sees only the first.
    let loader = ScriptedRegistryLoader(payloads: [
        registryJSON([
            RegistryRow(id: "dup-a", displayName: "Duplicated", executableName: "dup-a-tool"),
            RegistryRow(id: "dup-b", displayName: "Duplicated", executableName: "dup-b-tool"),
        ]),
        registryJSON([
            RegistryRow(id: "dup-a", displayName: "Duplicated", executableName: "dup-a-tool"),
        ]),
    ])
    let service = InventoryService(
        environment: RecordingEnvironmentSource(
            resolveEnvironment: ShellEnvironment(
                shellPath: "/bin/zsh",
                pathEntries: [bin.path],
                pathJoined: bin.path,
                raw: ["PATH": bin.path],
                isDegraded: false
            )
        ).provider,
        registry: { try loader.load() },
        scanner: { detector, environment, directory in
            PathDiagnosticsScanner.scan(
                detector: detector, environment: environment, currentDirectory: directory
            )
        },
        updateRunner: RecordingManagerRunner(handler: forbiddenManagerHandler()),
        updateCacheURL: root.appendingPathComponent("cache.json"),
        currentDirectory: root.path,
        clock: fixedClock()
    )
    let viewModel = InventoryViewModel(service: service)

    await viewModel.launch()
    viewModel.select(registryID: "dup-b")
    #expect(viewModel.selectedRegistryID == "dup-b")

    await viewModel.rescan()

    #expect(viewModel.entries.map(\.registryID) == ["dup-a"])
    #expect(viewModel.selectedRegistryID == "dup-a")
    #expect(viewModel.selectedEntry?.definition.executableName == "dup-a-tool")
}

// MARK: Cycle D — failed rescan keeps the useful local facts and clears verified badges

@MainActor
@Test func failedRescanRetainsLocalFactsAndClearsVerifiedUpdateBadges() async throws {
    let fixture = try makeAppBrewFixture("vm-failed-rescan")
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    // A current keg installed by the synthetic Homebrew prefix, reporting its own version.
    let keg = "0.162.1_1"
    try fixture.installKeg(formula: "codex", keg: keg, version: "0.162.1")
    let observedAt = Date(timeIntervalSince1970: 1_800_000_000)
    let cacheURL = fixture.cacheURL("vm-failed-rescan")
    let runner = RecordingManagerRunner(
        handler: healthyManagerHandler(
            cellar: fixture.cellar, formula: "codex", stable: "0.162.1", revision: 1, keg: keg
        )
    )
    // Two successful registry loads (the launch scan and the Check scan), then a typed failure.
    let loader = ScriptedRegistryLoader(payloads: [
        registryJSON([RegistryRow(id: "codex-id", displayName: "Codex", executableName: "codex")]),
        registryJSON([RegistryRow(id: "codex-id", displayName: "Codex", executableName: "codex")]),
    ])
    let service = InventoryService(
        environment: RecordingEnvironmentSource(
            resolveEnvironment: ShellEnvironment(
                shellPath: "/bin/zsh",
                pathEntries: [fixture.binDirectory],
                pathJoined: fixture.binDirectory,
                raw: ["PATH": fixture.binDirectory],
                isDegraded: false
            )
        ).provider,
        registry: { try loader.load() },
        scanner: { detector, environment, directory in
            PathDiagnosticsScanner.scan(
                detector: detector, environment: environment, currentDirectory: directory
            )
        },
        updateRunner: runner,
        updateCacheURL: cacheURL,
        currentDirectory: fixture.root.path,
        clock: fixedClock(observedAt)
    )
    let viewModel = InventoryViewModel(service: service)

    await viewModel.launch()
    #expect(viewModel.phase == .ready)
    #expect(viewModel.installedToolCount == 1)
    #expect(viewModel.entries.first?.update == nil)

    // Check publishes the fresh local facts first and then a VERIFIED badge.
    await viewModel.checkForUpdates()
    let verified = try #require(viewModel.entries.first)
    #expect(verified.updateStatus == .upToDate(installed: Version("0.162.1"), latest: Version(keg)))
    #expect(verified.updateProvenance == .freshProbe(observedAt: observedAt))
    #expect(viewModel.phase == .ready)
    #expect(viewModel.freshnessFailure == nil)

    // A rescan whose registry load fails: the failure is a typed value, the last useful local
    // facts stay published, and the earlier verified result is NOT left looking current.
    await viewModel.rescan()

    #expect(viewModel.phase == .failed)
    #expect(viewModel.freshnessFailure?.registryError == .duplicateId("fixture"))
    #expect(viewModel.entries.map(\.registryID) == ["codex-id"])
    #expect(viewModel.installedToolCount == 1)
    #expect(viewModel.updateAvailableCount == 0)
    #expect(viewModel.entries.allSatisfy { $0.update == nil })
    #expect(viewModel.entries.allSatisfy { $0.updateStatus == nil })
    #expect(viewModel.selectedRegistryID == "codex-id")
    // The typed local facts are still readable beside the freshness failure.
    #expect(viewModel.entries.first?.installState == .installedAndOnPath)
    #expect(viewModel.entries.first?.diagnostic.detectedTool.version == "0.162.1")
    #expect(!viewModel.isBusy)
}

// MARK: Cycle E — local first, cancellation across a gated manager query, and a failed refresh

/// One controlled manager seam for both gated view-model proofs: the answer script (healthy or
/// failed) and the one-shot gate are test-owned state, so one service and one view-model can first
/// verify a tool and then be told that the manager fails. The gate is opened by `releaseGate()`
/// (opened via an awaited release), never by a sleep.
final class ControlledManagerRunner: UpdateCommandRunner, @unchecked Sendable {
    typealias Script = @Sendable (String, [String]) -> CommandOutcome

    private let lock = NSLock()
    private let gate = AsyncGate()
    private var script: Script
    private var invocationCount = 0
    private var gateArmed = false
    private var gatedCallArrived = false

    init(script: @escaping Script) {
        self.script = script
    }

    /// Replaces the answer script. This is the mutable half of the seam: a tool that was verified
    /// moments ago can be re-probed against a manager that now fails, with no second fixture.
    func setScript(_ newScript: @escaping Script) {
        lock.lock()
        script = newScript
        lock.unlock()
    }

    /// Holds the NEXT manager call at the gate; later calls run normally unless re-armed.
    func armGate() {
        lock.lock()
        gateArmed = true
        gatedCallArrived = false
        lock.unlock()
    }

    func releaseGate() async { await gate.openGate() }

    func run(
        executablePath: String,
        arguments: [String],
        environment: [String: String],
        timeout: TimeInterval
    ) async -> CommandOutcome {
        let (current, gated) = beginInvocation()
        if gated {
            noteGatedCallArrived()
            // `AsyncGate` ignores task cancellation, so the query stays open until the test opens
            // it: the paused manager call is deterministic rather than a race.
            await gate.waitForOpen()
        }
        return current(executablePath, arguments)
    }

    /// `NSLock` is never locked directly from an asynchronous context: recording, the script
    /// handover, and the gate flag all move through synchronous helpers.
    private func beginInvocation() -> (Script, Bool) {
        lock.lock()
        defer { lock.unlock() }
        invocationCount += 1
        let gated = gateArmed
        gateArmed = false
        return (script, gated)
    }

    private func noteGatedCallArrived() {
        lock.lock()
        gatedCallArrived = true
        lock.unlock()
    }

    var invocations: Int {
        lock.lock()
        defer { lock.unlock() }
        return invocationCount
    }

    private var hasGatedCallArrived: Bool {
        lock.lock()
        defer { lock.unlock() }
        return gatedCallArrived
    }

    /// Bounded test-side wait for the gated call. A call that never arrives fails with a typed
    /// reason rather than polling forever.
    func waitForGatedCall(timeout: TimeInterval = 5) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !hasGatedCallArrived {
            guard Date() < deadline else { throw GatedManagerTimeout.gatedCallNeverObserved }
            try await Task.sleep(nanoseconds: 2_000_000)
        }
    }
}

/// Raised when the gated manager call never arrived inside the watchdog window.
enum GatedManagerTimeout: Error, Equatable {
    case gatedCallNeverObserved
}

/// The local-first contract at a real cancellation boundary: Check publishes the useful local
/// snapshot BEFORE its manager query finishes, and cancelling the initiating action after those
/// facts exist keeps them and publishes no update outcome for the abandoned action.
@MainActor
@Test func checkPublishesLocalFactsBeforeAGatedManagerQueryAndSurvivesCancellation() async throws {
    let fixture = try makeAppBrewFixture("vm-local-first")
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    // A current keg installed by the synthetic Homebrew prefix, reporting its own version: the
    // registry tool is eligible for the M6 probe, so a manager query really is reached.
    let keg = "0.162.1_1"
    try fixture.installKeg(formula: "codex", keg: keg, version: "0.162.1")
    let runner = ControlledManagerRunner(
        script: healthyManagerHandler(
            cellar: fixture.cellar, formula: "codex", stable: "0.162.1", revision: 1, keg: keg
        )
    )
    let viewModel = InventoryViewModel(
        service: makeService(
            registryData: registryJSON([
                RegistryRow(id: "codex-id", displayName: "Codex", executableName: "codex")
            ]),
            pathEntries: [fixture.binDirectory],
            cacheURL: fixture.cacheURL("vm-local-first"),
            currentDirectory: fixture.root.path,
            runner: runner,
            clock: fixedClock()
        )
    )

    await viewModel.launch()
    #expect(viewModel.phase == .ready)
    #expect(viewModel.installedToolCount == 1)
    #expect(viewModel.entries.first?.update == nil)

    // The manager query is held open from the first command the probe issues.
    runner.armGate()
    let check = Task { await viewModel.checkForUpdates() }
    do {
    try await runner.waitForGatedCall()

    // The local facts are already published while the manager query is still in flight: the phase
    // names the check that is running, the tool is usable, and it carries no update outcome yet —
    // nothing borrowed from a previous result. The main actor is not monopolized meanwhile.
    try await awaitMainActorHeartbeat(MainActorHeartbeat())
    #expect(viewModel.phase == .checkingUpdates)
    #expect(viewModel.installedToolCount == 1)
    #expect(viewModel.entries.map(\.registryID) == ["codex-id"])
    #expect(viewModel.entries.first?.installState == .installedAndOnPath)
    #expect(viewModel.entries.first?.diagnostic.detectedTool.version == "0.162.1")
    #expect(viewModel.entries.first?.update == nil)
    #expect(viewModel.selectedRegistryID == "codex-id")
    #expect(runner.invocations == 1)

    // Cancelled AFTER the local facts exist. The slot stays occupied until the abandoned pipeline's
    // cleanup actually finishes, so nothing can start behind it.
    check.cancel()
    try await awaitMainActorHeartbeat(MainActorHeartbeat())
    #expect(viewModel.isBusy)
    #expect(viewModel.entries.first?.update == nil)

    await runner.releaseGate()
    await check.value
    } catch let error {
    check.cancel()
    await runner.releaseGate()
    await check.value
    throw error
    }

    // The abandoned action published no update outcome and no failure: the still-true local facts
    // remain, the phase settles on them, and a later action is free to run.
    #expect(!viewModel.isBusy)
    #expect(viewModel.phase == .localReady)
    #expect(viewModel.entries.map(\.registryID) == ["codex-id"])
    #expect(viewModel.installedToolCount == 1)
    #expect(viewModel.entries.first?.update == nil)
    #expect(viewModel.entries.first?.updateStatus == nil)
    #expect(viewModel.updateAvailableCount == 0)
    #expect(viewModel.selectedRegistryID == "codex-id")
    #expect(viewModel.freshnessFailure == nil)
    #expect(viewModel.updateFailure == nil)
}

/// A verified result is never left looking current. A Refresh whose manager fails clears the old
/// badge at the start, keeps the fresh local facts usable, and ends on Core's typed
/// `.probeFailed` unknown — not the previous `upToDate`.
@MainActor
@Test func failedRefreshReplacesAVerifiedBadgeWithATypedProbeFailure() async throws {
    let fixture = try makeAppBrewFixture("vm-failed-refresh")
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let keg = "0.162.1_1"
    try fixture.installKeg(formula: "codex", keg: keg, version: "0.162.1")
    let observedAt = Date(timeIntervalSince1970: 1_800_000_000)
    let runner = ControlledManagerRunner(
        script: healthyManagerHandler(
            cellar: fixture.cellar, formula: "codex", stable: "0.162.1", revision: 1, keg: keg
        )
    )
    let viewModel = InventoryViewModel(
        service: makeService(
            registryData: registryJSON([
                RegistryRow(id: "codex-id", displayName: "Codex", executableName: "codex")
            ]),
            pathEntries: [fixture.binDirectory],
            cacheURL: fixture.cacheURL("vm-failed-refresh"),
            currentDirectory: fixture.root.path,
            runner: runner,
            clock: fixedClock(observedAt)
        )
    )

    await viewModel.launch()
    // The first Check verifies the tool against the synthetic manager.
    await viewModel.checkForUpdates()
    let verified = try #require(viewModel.entries.first)
    #expect(verified.updateStatus == .upToDate(installed: Version("0.162.1"), latest: Version(keg)))
    #expect(verified.updateProvenance == .freshProbe(observedAt: observedAt))
    #expect(viewModel.phase == .ready)
    #expect(viewModel.updateAvailableCount == 0)

    // The same seam now answers with an opaque process failure, and the Refresh's query is held so
    // the cleared state is observed while the new action is still running.
    runner.setScript { _, _ in .failure(.nonzeroExit) }
    runner.armGate()
    let refresh = Task { await viewModel.refreshUpdates() }
    do {
    try await runner.waitForGatedCall()

    // The previous verified badge is already gone while the fresh local facts are on screen: the
    // tool stays usable and no old result is presented as this action's outcome.
    #expect(viewModel.phase == .checkingUpdates)
    #expect(viewModel.installedToolCount == 1)
    #expect(viewModel.entries.first?.update == nil)
    #expect(viewModel.entries.first?.updateStatus == nil)
    #expect(viewModel.entries.first?.updateProvenance == nil)
    #expect(viewModel.entries.first?.installState == .installedAndOnPath)
    #expect(viewModel.entries.first?.diagnostic.detectedTool.version == "0.162.1")
    #expect(viewModel.selectedRegistryID == "codex-id")
    #expect(viewModel.updateAvailableCount == 0)

    await runner.releaseGate()
    await refresh.value
    } catch let error {
    refresh.cancel()
    await runner.releaseGate()
    await refresh.value
    throw error
    }

    // Core's own classification: an opaque `nonzeroExit` is `probeFailed`, never a guessed network
    // reason — and it is an unknown, not a verified comparison.
    let failed = try #require(viewModel.entries.first)
    #expect(failed.updateStatus == .unknown(installed: Version("0.162.1"), reason: .probeFailed))
    #expect(failed.updateStatus?.isVerifiedComparison == false)
    #expect(failed.updateProvenance == UpdateProvenance.none)
    #expect(viewModel.phase == .ready)
    #expect(viewModel.updateAvailableCount == 0)
    // The local facts, the selection, and the diagnostics survived the failed probe.
    #expect(viewModel.installedToolCount == 1)
    #expect(viewModel.selectedRegistryID == "codex-id")
    #expect(viewModel.entries.map(\.registryID) == ["codex-id"])
    #expect(failed.diagnostic.detectedTool.version == "0.162.1")
    #expect(failed.diagnostic.detectedTool.state == .installedAndOnPath)
    #expect(!viewModel.isBusy)
}

// MARK: Test-side read helpers

extension InventoryViewModel {
    /// The install states in published order — a compact read for the registry-order assertions.
    var installStates: [InstallState] { entries.map(\.installState) }
}
// MARK: M10-C cancellation/state regression

private func vmWriteCodex(_ url: URL, version: String) throws {
    try FileManager.default.createDirectory(
        at: url.deletingLastPathComponent(), withIntermediateDirectories: true
    )
    try Data("#!/bin/sh\necho 'codex \(version)'\n".utf8).write(to: url)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
}

private final class VMGate: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Never>?
    private var open = false
    private var waiting = false
    var isWaiting: Bool { lock.lock(); defer { lock.unlock() }; return waiting }
    func wait() async {
        await withCheckedContinuation { continuation in
            lock.lock()
            if open { lock.unlock(); continuation.resume(); return }
            waiting = true
            self.continuation = continuation
            lock.unlock()
        }
    }
    func release() {
        lock.lock()
        open = true
        waiting = false
        let continuation = self.continuation
        self.continuation = nil
        lock.unlock()
        continuation?.resume()
    }
}

private final class VMNpmRunner: UpdateCommandRunner, @unchecked Sendable {
    let prefix: String
    let root: String
    let gate: VMGate
    private let lock = NSLock()
    private var blockOnPrefix = false
    var blockNextPrefix: Bool {
        get { lock.lock(); defer { lock.unlock() }; return blockOnPrefix }
        set { lock.lock(); blockOnPrefix = newValue; lock.unlock() }
    }
    init(prefix: String, root: String, gate: VMGate) {
        self.prefix = prefix; self.root = root; self.gate = gate
    }
    private func takeBlock() -> Bool {
        lock.lock(); defer { lock.unlock() }
        let value = blockOnPrefix
        blockOnPrefix = false
        return value
    }

    func run(executablePath: String, arguments: [String],
             environment: [String: String], timeout: TimeInterval) async -> CommandOutcome {
        if arguments.contains("prefix") {
            if takeBlock() { await gate.wait() }
            return .success(Data((prefix + "\n").utf8))
        }
        if arguments.contains("root") { return .success(Data((root + "\n").utf8)) }
        if arguments.contains("view") {
            return .success(Data("{\"name\":\"@openai/codex\",\"version\":\"2.0.0\",\"dist-tags.latest\":\"2.0.0\"}".utf8))
        }
        if arguments.contains("--version") { return .success(Data("10.9.8\n".utf8)) }
        if arguments.contains(where: { $0.hasSuffix(":registry") }) {
            return .success(Data("undefined\n".utf8))
        }
        if arguments.contains("registry") {
            return .success(Data("https://registry.npmjs.org/\n".utf8))
        }
        return .failure(.spawnFailure)
    }
}

@MainActor
@Test func cancellingAnInFlightUpdatePreparationClearsTheBusySlotAndAllowsALaterAction() async throws {
    let root = try appSupportScratchRoot("m10c-vm-cancel")
    defer { try? FileManager.default.removeItem(at: root) }
    let prefix = root.appendingPathComponent("prefix", isDirectory: true)
    let globalRoot = prefix.appendingPathComponent("lib/node_modules", isDirectory: true)
    let managerDir = root.appendingPathComponent("manager-bin", isDirectory: true)
    let aliasDir = root.appendingPathComponent("alias-bin", isDirectory: true)
    let packageRoot = globalRoot.appendingPathComponent("@openai/codex", isDirectory: true)
    let target = packageRoot.appendingPathComponent("bin/codex")
    try writeFixtureExecutable(managerDir.appendingPathComponent("npm"))
    try vmWriteCodex(target, version: "1.0.0")
    try Data("{\"name\":\"@openai/codex\",\"version\":\"1.0.0\",\"bin\":{\"codex\":\"bin/codex\"}}".utf8)
        .write(to: packageRoot.appendingPathComponent("package.json"))
    try FileManager.default.createDirectory(at: prefix.appendingPathComponent("bin"), withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(
        atPath: prefix.appendingPathComponent("bin/codex").path,
        withDestinationPath: target.path
    )
    try FileManager.default.createDirectory(at: aliasDir, withIntermediateDirectories: true)
    let alias = aliasDir.appendingPathComponent("codex")
    try FileManager.default.createSymbolicLink(atPath: alias.path, withDestinationPath: target.path)
    let path = [managerDir.path, aliasDir.path].joined(separator: ":")
    let environment = ShellEnvironment(
        shellPath: "/bin/zsh", pathEntries: [managerDir.path, aliasDir.path],
        pathJoined: path, raw: ["PATH": path, "HOME": "/synthetic/home"], isDegraded: false
    )
    let definitionData = Data("""
    {"schemaVersion":2,"detectors":[{"id":"codex-id","displayName":"Codex","executableName":"codex","category":"aiAgent","packages":[{"manager":"npm","name":"@openai/codex"}],"acceptedOperations":["npmUpdate"],"versionQuery":{"arguments":["--version"],"stream":"stdout","line":"first"}}]}
    """.utf8)
    let definition = try DetectorRegistry.validate(data: definitionData)[0]
    let gate = VMGate()
    let runner = VMNpmRunner(prefix: prefix.path, root: globalRoot.path, gate: gate)
    let scratch = root.appendingPathComponent("scratch", isDirectory: true)
    let operationBase = root.appendingPathComponent("operation-base", isDirectory: true)
    try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(
        at: operationBase, withIntermediateDirectories: false,
        attributes: [.posixPermissions: 0o700]
    )
    let source = SessionEnvironmentSource(
        resolve: { environment }, loginShellPath: { "/bin/sh" },
        capture: { _ in ShellEnvironmentResolver.CaptureOutcome(dump: environment.raw, timedOut: false) },
        build: { _, _ in environment }
    )
    let service = InventoryService(
        environment: SessionEnvironmentProvider(source: source),
        registry: { [definition] },
        scanner: { detector, env, cwd in
            PathDiagnosticsScanner.scan(detector: detector, environment: env, currentDirectory: cwd)
        },
        updateRunner: runner,
        operationRunner: ProcessOperationCommandRunner(),
        operationGate: OperationExecutionGate(),
        operationRootBaseURL: operationBase,
        updateCacheURL: root.appendingPathComponent("cache.json"),
        npmScratchBaseURL: scratch,
        currentDirectory: root.path,
        clock: fixedClock()
    )
    let viewModel = InventoryViewModel(service: service)
    await viewModel.launch()
    await viewModel.checkForUpdates()
    #expect(viewModel.updateAvailableCount == 1)
    runner.blockNextPrefix = true
    let prepare = Task { await viewModel.prepareSelectedUpdate() }
    let deadline = Date().addingTimeInterval(3)
    while !(viewModel.isBusy && viewModel.isPreparingUpdate) && Date() < deadline {
        try await Task.sleep(nanoseconds: 5_000_000)
    }
    viewModel.searchText = "x"
    gate.release()
    await prepare.value
    #expect(!viewModel.isBusy)
    #expect(!viewModel.isPreparingUpdate)
    #expect(viewModel.updatePreparation == nil)
    await viewModel.rescan()
    #expect(!viewModel.isBusy)
    #expect(viewModel.phase == .ready)
}

private final class VMRemovingOperationRunner: OperationCommandRunner, @unchecked Sendable {
    let packageRoot: URL
    let prefixBin: URL
    init(packageRoot: URL, prefixBin: URL) {
        self.packageRoot = packageRoot
        self.prefixBin = prefixBin
    }
    func run(executablePath: String, arguments: [String], environment: [String: String],
             currentDirectory: String, timeout: TimeInterval) async -> OperationCommandResult {
        try? FileManager.default.removeItem(at: prefixBin.appendingPathComponent("codex"))
        try? FileManager.default.removeItem(at: packageRoot)
        return OperationCommandResult(
            stdout: Data("removed\n".utf8), stderr: Data(),
            stdoutTruncated: false, stderrTruncated: false,
            exitStatus: 0, processStarted: true,
            timedOut: false, cancelled: false, cleanupWarning: false
        )
    }
}

@MainActor
@Test func failedPostUninstallRescanClearsOwnershipAndDisarmsUninstall() async throws {
    let root = try appSupportScratchRoot("m10d-vm-ownership-clear")
    defer { try? FileManager.default.removeItem(at: root) }
    let prefix = root.appendingPathComponent("prefix", isDirectory: true)
    let globalRoot = prefix.appendingPathComponent("lib/node_modules", isDirectory: true)
    let managerDir = root.appendingPathComponent("manager-bin", isDirectory: true)
    let aliasDir = root.appendingPathComponent("alias-bin", isDirectory: true)
    let packageRoot = globalRoot.appendingPathComponent("@openai/codex", isDirectory: true)
    let target = packageRoot.appendingPathComponent("bin/codex")
    try writeFixtureExecutable(managerDir.appendingPathComponent("npm"))
    try vmWriteCodex(target, version: "1.0.0")
    try Data("{\"name\":\"@openai/codex\",\"version\":\"1.0.0\",\"bin\":{\"codex\":\"bin/codex\"}}".utf8)
        .write(to: packageRoot.appendingPathComponent("package.json"))
    let prefixBin = prefix.appendingPathComponent("bin", isDirectory: true)
    try FileManager.default.createDirectory(at: prefixBin, withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(
        atPath: prefixBin.appendingPathComponent("codex").path,
        withDestinationPath: target.path
    )
    try FileManager.default.createDirectory(at: aliasDir, withIntermediateDirectories: true)
    let alias = aliasDir.appendingPathComponent("codex")
    try FileManager.default.createSymbolicLink(atPath: alias.path, withDestinationPath: target.path)
    let path = [managerDir.path, aliasDir.path].joined(separator: ":")
    let environment = ShellEnvironment(
        shellPath: "/bin/zsh", pathEntries: [managerDir.path, aliasDir.path],
        pathJoined: path, raw: ["PATH": path, "HOME": "/synthetic/home"], isDegraded: false
    )
    let data = Data("""
    {"schemaVersion":2,"detectors":[{"id":"codex-id","displayName":"Codex","executableName":"codex","category":"aiAgent","packages":[{"manager":"npm","name":"@openai/codex"}],"acceptedOperations":["npmUninstall"],"versionQuery":{"arguments":["--version"],"stream":"stdout","line":"first"}}]}
    """.utf8)
    let loader = ScriptedRegistryLoader(payloads: [data, data])
    let definition = try DetectorRegistry.validate(data: data)[0]
    let scratch = root.appendingPathComponent("scratch", isDirectory: true)
    let operationBase = root.appendingPathComponent("operation-base", isDirectory: true)
    try FileManager.default.createDirectory(
        at: operationBase, withIntermediateDirectories: false,
        attributes: [.posixPermissions: 0o700]
    )
    let source = SessionEnvironmentSource(
        resolve: { environment }, loginShellPath: { "/bin/sh" },
        capture: { _ in ShellEnvironmentResolver.CaptureOutcome(dump: environment.raw, timedOut: false) },
        build: { _, _ in environment }
    )
    let service = InventoryService(
        environment: SessionEnvironmentProvider(source: source),
        registry: { try loader.load() },
        scanner: { detector, env, cwd in
            PathDiagnosticsScanner.scan(detector: detector, environment: env, currentDirectory: cwd)
        },
        updateRunner: VMNpmRunner(prefix: prefix.path, root: globalRoot.path, gate: VMGate()),
        operationRunner: VMRemovingOperationRunner(packageRoot: packageRoot, prefixBin: prefixBin),
        operationGate: OperationExecutionGate(),
        operationRootBaseURL: operationBase,
        updateCacheURL: root.appendingPathComponent("cache.json"),
        npmScratchBaseURL: scratch,
        currentDirectory: root.path,
        clock: fixedClock()
    )
    _ = definition
    let viewModel = InventoryViewModel(service: service)
    await viewModel.launch()
    await viewModel.verifySelectedInstallation()
    #expect(viewModel.selectedEntry?.ownership?.verifiedInstallation != nil)
    await viewModel.prepareSelectedUninstall()
    #expect(viewModel.uninstallPreparation != nil)
    await viewModel.confirmSelectedUninstall(presenting: try presentedUninstallToken(viewModel))
    #expect(viewModel.uninstallOutcome?.processStarted == true)
    #expect(viewModel.snapshot?.entries.first { $0.registryID == "codex-id" }?.ownership == nil)
    viewModel.dismissUninstall(presenting: try presentedUninstallToken(viewModel))
    await viewModel.prepareSelectedUninstall()
    #expect(viewModel.uninstallPreparation == nil)
    #expect(!viewModel.isUninstallSheetPresented)
}

/// M11-B: npm ownership verification alone never authorizes mutation. An entry whose definition
/// carries no accepted operations refuses both preparations through the existing typed-reason
/// properties, starts no pipeline, and never reaches the operation runner.
@MainActor
@Test func unacceptedEntryWithVerifiedOwnershipRefusesBothOperationsWithoutAPipeline() async throws {
    let root = try appSupportScratchRoot("m11b-vm-gate")
    defer { try? FileManager.default.removeItem(at: root) }
    let prefix = root.appendingPathComponent("prefix", isDirectory: true)
    let globalRoot = prefix.appendingPathComponent("lib/node_modules", isDirectory: true)
    let managerDir = root.appendingPathComponent("manager-bin", isDirectory: true)
    let aliasDir = root.appendingPathComponent("alias-bin", isDirectory: true)
    let packageRoot = globalRoot.appendingPathComponent("@openai/codex", isDirectory: true)
    let target = packageRoot.appendingPathComponent("bin/codex")
    try writeFixtureExecutable(managerDir.appendingPathComponent("npm"))
    try vmWriteCodex(target, version: "1.0.0")
    try Data("{\"name\":\"@openai/codex\",\"version\":\"1.0.0\",\"bin\":{\"codex\":\"bin/codex\"}}".utf8)
        .write(to: packageRoot.appendingPathComponent("package.json"))
    let prefixBin = prefix.appendingPathComponent("bin", isDirectory: true)
    try FileManager.default.createDirectory(at: prefixBin, withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(
        atPath: prefixBin.appendingPathComponent("codex").path,
        withDestinationPath: target.path
    )
    try FileManager.default.createDirectory(at: aliasDir, withIntermediateDirectories: true)
    let alias = aliasDir.appendingPathComponent("codex")
    try FileManager.default.createSymbolicLink(atPath: alias.path, withDestinationPath: target.path)
    let path = [managerDir.path, aliasDir.path].joined(separator: ":")
    let environment = ShellEnvironment(
        shellPath: "/bin/zsh", pathEntries: [managerDir.path, aliasDir.path],
        pathJoined: path, raw: ["PATH": path, "HOME": "/synthetic/home"], isDegraded: false
    )
    let data = Data("""
    {"schemaVersion":2,"detectors":[{"id":"codex-id","displayName":"Codex","executableName":"codex","category":"aiAgent","packages":[{"manager":"npm","name":"@openai/codex"}],"versionQuery":{"arguments":["--version"],"stream":"stdout","line":"first"}}]}
    """.utf8)
    let definition = try DetectorRegistry.validate(data: data)[0]
    #expect(definition.acceptedOperations.isEmpty)
    let scratch = root.appendingPathComponent("scratch", isDirectory: true)
    let operationBase = root.appendingPathComponent("operation-base", isDirectory: true)
    try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(
        at: operationBase, withIntermediateDirectories: false,
        attributes: [.posixPermissions: 0o700]
    )
    let operationRunner = VMCountingOperationRunner()
    let source = SessionEnvironmentSource(
        resolve: { environment }, loginShellPath: { "/bin/sh" },
        capture: { _ in ShellEnvironmentResolver.CaptureOutcome(dump: environment.raw, timedOut: false) },
        build: { _, _ in environment }
    )
    let service = InventoryService(
        environment: SessionEnvironmentProvider(source: source),
        registry: { [definition] },
        scanner: { detector, env, cwd in
            PathDiagnosticsScanner.scan(detector: detector, environment: env, currentDirectory: cwd)
        },
        updateRunner: VMNpmRunner(prefix: prefix.path, root: globalRoot.path, gate: VMGate()),
        operationRunner: operationRunner,
        operationGate: OperationExecutionGate(),
        operationRootBaseURL: operationBase,
        updateCacheURL: root.appendingPathComponent("cache.json"),
        npmScratchBaseURL: scratch,
        currentDirectory: root.path,
        clock: fixedClock()
    )
    let viewModel = InventoryViewModel(service: service)
    await viewModel.launch()
    await viewModel.checkForUpdates()
    #expect(viewModel.updateAvailableCount == 1)

    await viewModel.prepareSelectedUpdate()
    #expect(viewModel.updateUnavailableReason == .npm(.operationNotAccepted))
    #expect(viewModel.updatePreparation == nil)
    #expect(viewModel.updatePreview == nil)
    #expect(!viewModel.isPreparingUpdate)
    #expect(!viewModel.isBusy)
    #expect(operationRunner.invocations == 0)

    await viewModel.verifySelectedInstallation()
    #expect(viewModel.selectedEntry?.ownership?.verifiedInstallation?.manager == .npm)
    await viewModel.prepareSelectedUninstall()
    #expect(viewModel.uninstallUnavailableReason == .npm(.operationNotAccepted))
    #expect(viewModel.uninstallPreparation == nil)
    #expect(viewModel.uninstallPreview == nil)
    #expect(!viewModel.isPreparingUninstall)
    #expect(!viewModel.isBusy)
    #expect(operationRunner.invocations == 0)
}

private final class VMCountingOperationRunner: OperationCommandRunner, @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    var invocations: Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }

    func run(executablePath: String, arguments: [String], environment: [String: String],
             currentDirectory: String, timeout: TimeInterval) async -> OperationCommandResult {
        note()
        return OperationCommandResult(
            stdout: Data(), stderr: Data(),
            stdoutTruncated: false, stderrTruncated: false,
            exitStatus: nil, processStarted: false,
            timedOut: false, cancelled: false, cleanupWarning: false
        )
    }

    private func note() {
        lock.lock()
        count += 1
        lock.unlock()
    }
}

private final class VMGatedOperationRunner: OperationCommandRunner, @unchecked Sendable {
    let gate: VMGate
    let target: URL
    let packageRoot: URL
    init(gate: VMGate, target: URL, packageRoot: URL) {
        self.gate = gate; self.target = target; self.packageRoot = packageRoot
    }
    func run(executablePath: String, arguments: [String], environment: [String: String],
             currentDirectory: String, timeout: TimeInterval) async -> OperationCommandResult {
        await gate.wait()
        try? Data("#!/bin/sh\necho 'codex 2.0.0'\n".utf8).write(to: target)
        try? Data("{\"name\":\"@openai/codex\",\"version\":\"2.0.0\",\"bin\":{\"codex\":\"bin/codex\"}}".utf8)
            .write(to: packageRoot.appendingPathComponent("package.json"))
        return OperationCommandResult(
            stdout: Data("changed 1 package\n".utf8), stderr: Data(),
            stdoutTruncated: false, stderrTruncated: false,
            exitStatus: 0, processStarted: true,
            timedOut: false, cancelled: false, cleanupWarning: false
        )
    }
}

@MainActor
@Test func invalidationDuringExecutingUpdatePreservesOutcomeAndWholeSnapshot() async throws {
    let root = try appSupportScratchRoot("m10c-vm-executing-invalidation")
    defer { try? FileManager.default.removeItem(at: root) }
    let prefix = root.appendingPathComponent("prefix", isDirectory: true)
    let globalRoot = prefix.appendingPathComponent("lib/node_modules", isDirectory: true)
    let managerDir = root.appendingPathComponent("manager-bin", isDirectory: true)
    let aliasDir = root.appendingPathComponent("alias-bin", isDirectory: true)
    let packageRoot = globalRoot.appendingPathComponent("@openai/codex", isDirectory: true)
    let target = packageRoot.appendingPathComponent("bin/codex")
    try writeFixtureExecutable(managerDir.appendingPathComponent("npm"))
    try vmWriteCodex(target, version: "1.0.0")
    try Data("{\"name\":\"@openai/codex\",\"version\":\"1.0.0\",\"bin\":{\"codex\":\"bin/codex\"}}".utf8)
        .write(to: packageRoot.appendingPathComponent("package.json"))
    try FileManager.default.createDirectory(at: prefix.appendingPathComponent("bin"), withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(
        atPath: prefix.appendingPathComponent("bin/codex").path,
        withDestinationPath: target.path
    )
    try FileManager.default.createDirectory(at: aliasDir, withIntermediateDirectories: true)
    let alias = aliasDir.appendingPathComponent("codex")
    try FileManager.default.createSymbolicLink(atPath: alias.path, withDestinationPath: target.path)
    let path = [managerDir.path, aliasDir.path].joined(separator: ":")
    let environment = ShellEnvironment(
        shellPath: "/bin/zsh", pathEntries: [managerDir.path, aliasDir.path],
        pathJoined: path, raw: ["PATH": path, "HOME": "/synthetic/home"], isDegraded: false
    )
    let definitionData = Data("""
    {"schemaVersion":2,"detectors":[{"id":"codex-id","displayName":"Codex","executableName":"codex","category":"aiAgent","packages":[{"manager":"npm","name":"@openai/codex"}],"acceptedOperations":["npmUpdate"],"versionQuery":{"arguments":["--version"],"stream":"stdout","line":"first"}}]}
    """.utf8)
    let definition = try DetectorRegistry.validate(data: definitionData)[0]
    let updateGate = VMGate()
    let updateRunner = VMNpmRunner(prefix: prefix.path, root: globalRoot.path, gate: VMGate())
    let operationRunner = VMGatedOperationRunner(gate: updateGate, target: target, packageRoot: packageRoot)
    let scratch = root.appendingPathComponent("scratch", isDirectory: true)
    let operationBase = root.appendingPathComponent("operation-base", isDirectory: true)
    try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(
        at: operationBase, withIntermediateDirectories: false,
        attributes: [.posixPermissions: 0o700]
    )
    let source = SessionEnvironmentSource(
        resolve: { environment }, loginShellPath: { "/bin/sh" },
        capture: { _ in ShellEnvironmentResolver.CaptureOutcome(dump: environment.raw, timedOut: false) },
        build: { _, _ in environment }
    )
    let service = InventoryService(
        environment: SessionEnvironmentProvider(source: source),
        registry: { [definition] },
        scanner: { detector, env, cwd in
            PathDiagnosticsScanner.scan(detector: detector, environment: env, currentDirectory: cwd)
        },
        updateRunner: updateRunner,
        operationRunner: operationRunner,
        operationGate: OperationExecutionGate(),
        operationRootBaseURL: operationBase,
        updateCacheURL: root.appendingPathComponent("cache.json"),
        npmScratchBaseURL: scratch,
        currentDirectory: root.path,
        clock: fixedClock()
    )
    let viewModel = InventoryViewModel(service: service)
    await viewModel.launch()
    await viewModel.checkForUpdates()
    #expect(viewModel.updateAvailableCount == 1)
    await viewModel.prepareSelectedUpdate()
    #expect(viewModel.updatePreparation != nil)
    let token = try presentedUpdateToken(viewModel)
    let confirm = Task { await viewModel.confirmSelectedUpdate(presenting: token) }
    let deadline = Date().addingTimeInterval(3)
    while !(viewModel.isExecutingUpdate && updateGate.isWaiting) && Date() < deadline {
        try await Task.sleep(nanoseconds: 5_000_000)
    }
    #expect(viewModel.isExecutingUpdate)
    #expect(viewModel.updatePreview != nil)
    viewModel.searchText = "x"
    updateGate.release()
    await confirm.value
    #expect(!viewModel.isBusy)
    #expect(!viewModel.isExecutingUpdate)
    #expect(viewModel.updateOutcome?.registryID == "codex-id")
    let published = viewModel.snapshot?.entries.first { $0.registryID == "codex-id" }
    #expect(published?.diagnostic.detectedTool.version == "2.0.0")
    #expect(viewModel.updatePreview != nil)
    await viewModel.rescan()
    #expect(!viewModel.isBusy)
    #expect(viewModel.phase == .ready)
}

// MARK: M12-A presentation-state foundation
//
// The invalidation matrix (R1): `listScope`, `updateStatusFilter`, `searchText`, and a selection-ID
// change each release a pending preview with zero mutation; a pure `detailPane` change does not;
// a LAUNCHED operation is never cancelled by any of them (the :621 early-return is preserved).
//
// The fixture publishes two installed tools — `codex-id` (npm-shaped, probe reports 2.0.0) and
// `beta-id` (installed, no managed source, so its probe is neutral) — plus a real pending preview
// produced by the accepted `prepareSelectedUpdate` path. No process is ever launched by the
// invalidation vectors: the operation runner is a counter that would record one.

@MainActor
private struct PresentationFixture {
    let root: URL
    let viewModel: InventoryViewModel
    let counted: VMCountingOperationRunner?
    let gate: VMGate?

    init(_ label: String, gated: Bool = false) throws {
        root = try appSupportScratchRoot(label)
        let prefix = root.appendingPathComponent("prefix", isDirectory: true)
        let globalRoot = prefix.appendingPathComponent("lib/node_modules", isDirectory: true)
        let managerDir = root.appendingPathComponent("manager-bin", isDirectory: true)
        let aliasDir = root.appendingPathComponent("alias-bin", isDirectory: true)
        let packageRoot = globalRoot.appendingPathComponent("@openai/codex", isDirectory: true)
        let target = packageRoot.appendingPathComponent("bin/codex")
        try writeFixtureExecutable(managerDir.appendingPathComponent("npm"))
        try vmWriteCodex(target, version: "1.0.0")
        try Data("{\"name\":\"@openai/codex\",\"version\":\"1.0.0\",\"bin\":{\"codex\":\"bin/codex\"}}".utf8)
            .write(to: packageRoot.appendingPathComponent("package.json"))
        try FileManager.default.createDirectory(
            at: prefix.appendingPathComponent("bin"), withIntermediateDirectories: true
        )
        try FileManager.default.createSymbolicLink(
            atPath: prefix.appendingPathComponent("bin/codex").path,
            withDestinationPath: target.path
        )
        try FileManager.default.createDirectory(at: aliasDir, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            atPath: aliasDir.appendingPathComponent("codex").path,
            withDestinationPath: target.path
        )
        // A second installed tool with no managed source: its update probe is neutral.
        try writeFixtureExecutable(aliasDir.appendingPathComponent("beta"))

        let path = [managerDir.path, aliasDir.path].joined(separator: ":")
        let environment = ShellEnvironment(
            shellPath: "/bin/zsh",
            pathEntries: [managerDir.path, aliasDir.path],
            pathJoined: path,
            raw: ["PATH": path, "HOME": "/synthetic/home"],
            isDegraded: false
        )
        let data = Data("""
        {"schemaVersion":2,"detectors":[{"id":"codex-id","displayName":"Codex","executableName":"codex","category":"aiAgent","packages":[{"manager":"npm","name":"@openai/codex"}],"acceptedOperations":["npmUpdate"],"versionQuery":{"arguments":["--version"],"stream":"stdout","line":"first"}},{"id":"beta-id","displayName":"Beta","executableName":"beta","category":"aiHarness","packages":[{"manager":"homebrewCask","name":"beta-formula"}],"versionQuery":{"arguments":["--version"],"stream":"stdout","line":"first"}}]}
        """.utf8)
        let definitions = try DetectorRegistry.validate(data: data)
        let scratch = root.appendingPathComponent("scratch", isDirectory: true)
        let operationBase = root.appendingPathComponent("operation-base", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(
            at: operationBase, withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o700]
        )
        let source = SessionEnvironmentSource(
            resolve: { environment },
            loginShellPath: { "/bin/sh" },
            capture: { _ in
                ShellEnvironmentResolver.CaptureOutcome(dump: environment.raw, timedOut: false)
            },
            build: { _, _ in environment }
        )
        let gate = gated ? VMGate() : nil
        let counted = gated ? nil : VMCountingOperationRunner()
        let operationRunner: any OperationCommandRunner = if let gate {
            VMGatedOperationRunner(gate: gate, target: target, packageRoot: packageRoot)
        } else {
            counted!
        }
        viewModel = InventoryViewModel(
            service: InventoryService(
                environment: SessionEnvironmentProvider(source: source),
                registry: { definitions },
                scanner: { detector, env, cwd in
                    PathDiagnosticsScanner.scan(
                        detector: detector, environment: env, currentDirectory: cwd
                    )
                },
                updateRunner: VMNpmRunner(prefix: prefix.path, root: globalRoot.path, gate: VMGate()),
                operationRunner: operationRunner,
                operationGate: OperationExecutionGate(),
                operationRootBaseURL: operationBase,
                updateCacheURL: root.appendingPathComponent("cache.json"),
                npmScratchBaseURL: scratch,
                currentDirectory: root.path,
                clock: fixedClock()
            )
        )
        self.gate = gate
        self.counted = counted
    }

    /// Launches, checks updates, and seeds the one pending npm Update preview.
    func loadAndPrepare() async {
        await viewModel.launch()
        await viewModel.checkForUpdates()
        await viewModel.prepareSelectedUpdate()
    }

    func cleanUp() {
        gate?.release()
        try? FileManager.default.removeItem(at: root)
    }
}

@MainActor
@Test func listScopeChangeReleasesThePendingPreviewWithoutStartingAMutation() async throws {
    let fixture = try PresentationFixture("m12a-invalidate-scope")
    defer { fixture.cleanUp() }
    let viewModel = fixture.viewModel
    await fixture.loadAndPrepare()
    #expect(viewModel.updatePreparation != nil)
    #expect(viewModel.updatePreview?.registryID == "codex-id")

    viewModel.listScope = .updates

    #expect(viewModel.updatePreparation == nil)
    #expect(viewModel.updatePreview == nil)
    #expect(viewModel.updateOutcome == nil)
    #expect(viewModel.updateUnavailableReason == nil)
    #expect(!viewModel.isExecutingUpdate)
    #expect(!viewModel.isBusy)
    #expect(viewModel.selectedRegistryID == "codex-id")
    #expect(fixture.counted?.invocations ?? 0 == 0)
}

@MainActor
@Test func updateStatusFilterChangeReleasesThePendingPreviewWithoutStartingAMutation() async throws {
    let fixture = try PresentationFixture("m12a-invalidate-filter")
    defer { fixture.cleanUp() }
    let viewModel = fixture.viewModel
    await viewModel.launch()
    await viewModel.checkForUpdates()
    viewModel.listScope = .updates
    await viewModel.prepareSelectedUpdate()
    #expect(viewModel.updatePreparation != nil)

    viewModel.updateStatusFilter = .upToDate

    #expect(viewModel.updatePreparation == nil)
    #expect(viewModel.updatePreview == nil)
    #expect(viewModel.updateOutcome == nil)
    #expect(!viewModel.isExecutingUpdate)
    #expect(!viewModel.isBusy)
    #expect(fixture.counted?.invocations ?? 0 == 0)

    // The trigger is the change itself, not the row's visibility: it releases a pending preview
    // even while the scope does not consult the filter.
    viewModel.listScope = .all
    await viewModel.prepareSelectedUpdate()
    #expect(viewModel.updatePreparation != nil)
    viewModel.updateStatusFilter = .notChecked
    #expect(viewModel.updatePreparation == nil)
    #expect(viewModel.updatePreview == nil)
    #expect(!viewModel.isBusy)
    #expect(fixture.counted?.invocations ?? 0 == 0)
}

@MainActor
@Test func searchTextChangeReleasesThePendingPreviewWithoutStartingAMutation() async throws {
    let fixture = try PresentationFixture("m12a-invalidate-search")
    defer { fixture.cleanUp() }
    let viewModel = fixture.viewModel
    await fixture.loadAndPrepare()
    #expect(viewModel.updatePreparation != nil)

    viewModel.searchText = "codex"

    #expect(viewModel.updatePreparation == nil)
    #expect(viewModel.updatePreview == nil)
    #expect(viewModel.updateOutcome == nil)
    #expect(!viewModel.isExecutingUpdate)
    #expect(!viewModel.isBusy)
    #expect(fixture.counted?.invocations ?? 0 == 0)
}

@MainActor
@Test func selectionIDChangeReleasesThePendingPreviewWithoutStartingAMutation() async throws {
    let fixture = try PresentationFixture("m12a-invalidate-selection")
    defer { fixture.cleanUp() }
    let viewModel = fixture.viewModel
    await fixture.loadAndPrepare()
    #expect(viewModel.updatePreparation != nil)

    viewModel.select(registryID: "beta-id")

    #expect(viewModel.selectedRegistryID == "beta-id")
    #expect(viewModel.updatePreparation == nil)
    #expect(viewModel.updatePreview == nil)
    #expect(viewModel.updateOutcome == nil)
    #expect(!viewModel.isExecutingUpdate)
    #expect(!viewModel.isBusy)
    #expect(fixture.counted?.invocations ?? 0 == 0)
}

@MainActor
@Test func seededPendingPreviewDiesOnlyOnATrigger() async throws {
    let fixture = try PresentationFixture("m12a-seeded-trigger")
    defer { fixture.cleanUp() }
    let viewModel = fixture.viewModel
    await fixture.loadAndPrepare()

    // The seed is real: an unconsumed preparation and its reviewed preview.
    #expect(viewModel.updatePreparation != nil)
    #expect(viewModel.updatePreview != nil)

    // These non-triggers must leave the seed in place. If the `listScope` invalidation hook were
    // removed, the final assertion below would FAIL because the preparation would stay non-nil and
    // the preview populated: the test is discriminating, not satisfied by an eventually-nil state.
    viewModel.detailPane = .diagnostics
    viewModel.listScope = .all
    viewModel.select(registryID: "codex-id")
    #expect(viewModel.updatePreparation != nil)
    #expect(viewModel.updatePreview != nil)

    viewModel.listScope = .category(.aiAgent)
    #expect(viewModel.updatePreparation == nil)
    #expect(viewModel.updatePreview == nil)
    #expect(!viewModel.isBusy)
}

@MainActor
@Test func pureDetailPaneChangeKeepsThePendingPreview() async throws {
    let fixture = try PresentationFixture("m12a-detail-pane")
    defer { fixture.cleanUp() }
    let viewModel = fixture.viewModel
    await fixture.loadAndPrepare()
    #expect(viewModel.updatePreparation != nil)

    viewModel.detailPane = .diagnostics
    #expect(viewModel.updatePreparation != nil)
    #expect(viewModel.updatePreview?.registryID == "codex-id")

    viewModel.detailPane = .settings
    #expect(viewModel.updatePreparation != nil)
    #expect(viewModel.updatePreview?.registryID == "codex-id")
    #expect(!viewModel.isBusy)
    #expect(fixture.counted?.invocations ?? 0 == 0)
}

@MainActor
@Test func showPathEvidenceForTheSelectedIDKeepsThePreviewAndSwitchesThePane() async throws {
    let fixture = try PresentationFixture("m12a-evidence-same")
    defer { fixture.cleanUp() }
    let viewModel = fixture.viewModel
    await fixture.loadAndPrepare()
    #expect(viewModel.selectedRegistryID == "codex-id")

    viewModel.showPathEvidence(registryID: "codex-id")

    #expect(viewModel.detailPane == .diagnostics)
    #expect(viewModel.selectedRegistryID == "codex-id")
    #expect(viewModel.updatePreparation != nil)
    #expect(viewModel.updatePreview?.registryID == "codex-id")
    #expect(!viewModel.isBusy)
}

@MainActor
@Test func showPathEvidenceForAnotherIDInvalidatesThenSelects() async throws {
    let fixture = try PresentationFixture("m12a-evidence-other")
    defer { fixture.cleanUp() }
    let viewModel = fixture.viewModel
    await fixture.loadAndPrepare()
    #expect(viewModel.updatePreparation != nil)

    viewModel.showPathEvidence(registryID: "beta-id")

    #expect(viewModel.detailPane == .diagnostics)
    #expect(viewModel.selectedRegistryID == "beta-id")
    #expect(viewModel.updatePreparation == nil)
    #expect(viewModel.updatePreview == nil)
    #expect(!viewModel.isBusy)
    #expect(fixture.counted?.invocations ?? 0 == 0)
}

@MainActor
@Test func showPathEvidenceRefusesAnUnknownIDAndChangesNothing() async throws {
    let fixture = try PresentationFixture("m12a-evidence-unknown")
    defer { fixture.cleanUp() }
    let viewModel = fixture.viewModel
    await fixture.loadAndPrepare()
    #expect(viewModel.updatePreparation != nil)
    #expect(viewModel.detailPane == .tool)

    viewModel.showPathEvidence(registryID: "missing-id")

    #expect(viewModel.selectedRegistryID == "codex-id")
    #expect(viewModel.detailPane == .tool)
    #expect(viewModel.updatePreparation != nil)
    #expect(viewModel.updatePreview != nil)
}

@MainActor
@Test func launchedUpdateSurvivesEveryPresentationChangeAndKeepsItsPreviewIdentity() async throws {
    let fixture = try PresentationFixture("m12a-launched-exemption", gated: true)
    defer { fixture.cleanUp() }
    let viewModel = fixture.viewModel
    await viewModel.launch()
    await viewModel.checkForUpdates()
    await viewModel.prepareSelectedUpdate()
    #expect(viewModel.updatePreparation != nil)

    let token = try presentedUpdateToken(viewModel)
    let confirm = Task { await viewModel.confirmSelectedUpdate(presenting: token) }
    let deadline = Date().addingTimeInterval(3)
    while !(viewModel.isExecutingUpdate && fixture.gate?.isWaiting == true) && Date() < deadline {
        try await Task.sleep(nanoseconds: 5_000_000)
    }
    #expect(viewModel.isExecutingUpdate)
    #expect(viewModel.updatePreview?.registryID == "codex-id")

    viewModel.listScope = .updates
    viewModel.updateStatusFilter = .upToDate
    viewModel.searchText = "beta"
    viewModel.select(registryID: "beta-id")

    #expect(viewModel.isExecutingUpdate)
    #expect(viewModel.updateOutcome == nil)
    #expect(viewModel.updatePreview?.registryID == "codex-id")
    #expect(viewModel.selectedRegistryID == "beta-id")

    fixture.gate?.release()
    await confirm.value

    #expect(!viewModel.isExecutingUpdate)
    #expect(!viewModel.isBusy)
    #expect(viewModel.updateOutcome?.registryID == "codex-id")
    #expect(viewModel.updatePreview?.registryID == "codex-id")
}

/// An operation runner that parks inside the destructive command until the test releases it, so the
/// in-flight Uninstall slot is observable while every presentation change is applied.
private final class VMGatedRemovingOperationRunner: OperationCommandRunner, @unchecked Sendable {
    let gate: VMGate
    let packageRoot: URL
    let prefixBin: URL

    init(gate: VMGate, packageRoot: URL, prefixBin: URL) {
        self.gate = gate
        self.packageRoot = packageRoot
        self.prefixBin = prefixBin
    }

    func run(executablePath: String, arguments: [String], environment: [String: String],
             currentDirectory: String, timeout: TimeInterval) async -> OperationCommandResult {
        await gate.wait()
        try? FileManager.default.removeItem(at: prefixBin.appendingPathComponent("codex"))
        try? FileManager.default.removeItem(at: packageRoot)
        return OperationCommandResult(
            stdout: Data("removed\n".utf8), stderr: Data(),
            stdoutTruncated: false, stderrTruncated: false,
            exitStatus: 0, processStarted: true,
            timedOut: false, cancelled: false, cleanupWarning: false
        )
    }
}

@MainActor
@Test func launchedUninstallSurvivesEveryPresentationChangeAndKeepsItsPreviewIdentity() async throws {
    let root = try appSupportScratchRoot("m12a-launched-uninstall")
    defer { try? FileManager.default.removeItem(at: root) }
    let prefix = root.appendingPathComponent("prefix", isDirectory: true)
    let globalRoot = prefix.appendingPathComponent("lib/node_modules", isDirectory: true)
    let managerDir = root.appendingPathComponent("manager-bin", isDirectory: true)
    let aliasDir = root.appendingPathComponent("alias-bin", isDirectory: true)
    let packageRoot = globalRoot.appendingPathComponent("@openai/codex", isDirectory: true)
    let target = packageRoot.appendingPathComponent("bin/codex")
    try writeFixtureExecutable(managerDir.appendingPathComponent("npm"))
    try vmWriteCodex(target, version: "1.0.0")
    try Data("{\"name\":\"@openai/codex\",\"version\":\"1.0.0\",\"bin\":{\"codex\":\"bin/codex\"}}".utf8)
        .write(to: packageRoot.appendingPathComponent("package.json"))
    let prefixBin = prefix.appendingPathComponent("bin", isDirectory: true)
    try FileManager.default.createDirectory(at: prefixBin, withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(
        atPath: prefixBin.appendingPathComponent("codex").path,
        withDestinationPath: target.path
    )
    try FileManager.default.createDirectory(at: aliasDir, withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(
        atPath: aliasDir.appendingPathComponent("codex").path,
        withDestinationPath: target.path
    )
    try writeFixtureExecutable(aliasDir.appendingPathComponent("beta"))

    let path = [managerDir.path, aliasDir.path].joined(separator: ":")
    let environment = ShellEnvironment(
        shellPath: "/bin/zsh", pathEntries: [managerDir.path, aliasDir.path],
        pathJoined: path, raw: ["PATH": path, "HOME": "/synthetic/home"], isDegraded: false
    )
    let data = Data("""
    {"schemaVersion":2,"detectors":[{"id":"codex-id","displayName":"Codex","executableName":"codex","category":"aiAgent","packages":[{"manager":"npm","name":"@openai/codex"}],"acceptedOperations":["npmUninstall"],"versionQuery":{"arguments":["--version"],"stream":"stdout","line":"first"}},{"id":"beta-id","displayName":"Beta","executableName":"beta","category":"aiHarness","packages":[],"versionQuery":{"arguments":["--version"],"stream":"stdout","line":"first"}}]}
    """.utf8)
    let loader = ScriptedRegistryLoader(payloads: [data, data, data])
    let scratch = root.appendingPathComponent("scratch", isDirectory: true)
    let operationBase = root.appendingPathComponent("operation-base", isDirectory: true)
    try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(
        at: operationBase, withIntermediateDirectories: false,
        attributes: [.posixPermissions: 0o700]
    )
    let source = SessionEnvironmentSource(
        resolve: { environment },
        loginShellPath: { "/bin/sh" },
        capture: { _ in
            ShellEnvironmentResolver.CaptureOutcome(dump: environment.raw, timedOut: false)
        },
        build: { _, _ in environment }
    )
    let gate = VMGate()
    let service = InventoryService(
        environment: SessionEnvironmentProvider(source: source),
        registry: { try loader.load() },
        scanner: { detector, env, cwd in
            PathDiagnosticsScanner.scan(detector: detector, environment: env, currentDirectory: cwd)
        },
        updateRunner: VMNpmRunner(prefix: prefix.path, root: globalRoot.path, gate: VMGate()),
        operationRunner: VMGatedRemovingOperationRunner(
            gate: gate, packageRoot: packageRoot, prefixBin: prefixBin
        ),
        operationGate: OperationExecutionGate(),
        operationRootBaseURL: operationBase,
        updateCacheURL: root.appendingPathComponent("cache.json"),
        npmScratchBaseURL: scratch,
        currentDirectory: root.path,
        clock: fixedClock()
    )
    let viewModel = InventoryViewModel(service: service)
    await viewModel.launch()
    await viewModel.verifySelectedInstallation()
    #expect(viewModel.selectedEntry?.ownership?.verifiedInstallation?.manager == .npm)
    await viewModel.prepareSelectedUninstall()
    #expect(viewModel.uninstallPreparation != nil)
    #expect(viewModel.uninstallPreview?.registryID == "codex-id")

    let token = try presentedUninstallToken(viewModel)
    let confirm = Task { await viewModel.confirmSelectedUninstall(presenting: token) }
    let deadline = Date().addingTimeInterval(3)
    while !(viewModel.isExecutingUninstall && gate.isWaiting) && Date() < deadline {
        try await Task.sleep(nanoseconds: 5_000_000)
    }
    #expect(viewModel.isExecutingUninstall)
    #expect(viewModel.uninstallPreview?.registryID == "codex-id")

    viewModel.listScope = .updates
    viewModel.updateStatusFilter = .upToDate
    viewModel.searchText = "beta"
    viewModel.select(registryID: "beta-id")

    #expect(viewModel.isExecutingUninstall)
    #expect(viewModel.uninstallOutcome == nil)
    #expect(viewModel.uninstallPreview?.registryID == "codex-id")
    #expect(viewModel.selectedRegistryID == "beta-id")

    gate.release()
    await confirm.value

    #expect(!viewModel.isExecutingUninstall)
    #expect(!viewModel.isBusy)
    #expect(viewModel.uninstallOutcome?.registryID == "codex-id")
    #expect(viewModel.uninstallPreview?.registryID == "codex-id")
}

@MainActor
@Test func updatesScopeListsInstalledEntriesAndNarrowsByTriState() async throws {
    let fixture = try PresentationFixture("m12a-updates-scope")
    defer { fixture.cleanUp() }
    let viewModel = fixture.viewModel
    await viewModel.launch()
    await viewModel.checkForUpdates()
    #expect(viewModel.updateAvailableCount == 1)

    viewModel.listScope = .updates
    #expect(viewModel.filteredEntries.map(\.registryID) == ["codex-id", "beta-id"])

    viewModel.updateStatusFilter = .updateAvailable
    #expect(viewModel.filteredEntries.map(\.registryID) == ["codex-id"])

    viewModel.searchText = "beta"
    #expect(viewModel.filteredEntries.isEmpty)

    viewModel.updateStatusFilter = .unknown
    #expect(viewModel.filteredEntries.map(\.registryID) == ["beta-id"])

    viewModel.searchText = ""
    viewModel.updateStatusFilter = .upToDate
    #expect(viewModel.filteredEntries.isEmpty)

    viewModel.updateStatusFilter = .notChecked
    #expect(viewModel.filteredEntries.isEmpty)

    // Counts are snapshot facts: no scope, filter, or search ever moves them.
    #expect(viewModel.knownToolCount == 2)
    #expect(viewModel.installedToolCount == 2)
    #expect(viewModel.updateAvailableCount == 1)
}

@MainActor
@Test func updateStatusFilterIsInertOutsideTheUpdatesScope() async throws {
    let fixture = try PresentationFixture("m12a-filter-inert")
    defer { fixture.cleanUp() }
    let viewModel = fixture.viewModel
    await viewModel.launch()
    await viewModel.checkForUpdates()
    #expect(viewModel.filteredEntries.map(\.registryID) == ["codex-id", "beta-id"])

    viewModel.listScope = .all
    viewModel.updateStatusFilter = .updateAvailable

    // The status filter narrows Updates only. Both installed tools stay listed under `.all` —
    // including neutral `beta-id` — so dropping the scope-conditioning guard in `filteredEntries`
    // (which would leave only `codex-id`) fails this test.
    #expect(viewModel.filteredEntries.map(\.registryID) == ["codex-id", "beta-id"])
}

@MainActor
@Test func categoryScopeIntersectsSearchAndPreservesRegistryOrder() async throws {
    let fixture = try PresentationFixture("m12a-category-scope")
    defer { fixture.cleanUp() }
    let viewModel = fixture.viewModel
    await viewModel.launch()

    viewModel.listScope = .category(.aiHarness)
    #expect(viewModel.filteredEntries.map(\.registryID) == ["beta-id"])

    viewModel.listScope = .category(.aiAgent)
    viewModel.searchText = "a"
    #expect(viewModel.filteredEntries.map(\.registryID) == ["codex-id"])

    viewModel.listScope = .all
    #expect(viewModel.filteredEntries.map(\.registryID) == ["codex-id", "beta-id"])
}

@MainActor
@Test func searchFieldsAreUnchangedByThePresentationModel() async throws {
    let fixture = try PresentationFixture("m12a-search-fields")
    defer { fixture.cleanUp() }
    let viewModel = fixture.viewModel
    await viewModel.launch()
    #expect(viewModel.filteredEntries.count == 2)

    // The category label is not a search field (R8).
    viewModel.searchText = "AI Agent"
    #expect(viewModel.filteredEntries.isEmpty)

    // A declared package name is not a search field when it appears nowhere in the paths.
    viewModel.searchText = "beta-formula"
    #expect(viewModel.filteredEntries.isEmpty)

    viewModel.searchText = "codex"
    #expect(viewModel.filteredEntries.map(\.registryID) == ["codex-id"])
}

@MainActor
@Test func detailPaneDefaultsAndCountsAreAvailableWithoutAFilter() async throws {
    let fixture = try PresentationFixture("m12a-defaults")
    defer { fixture.cleanUp() }
    let viewModel = fixture.viewModel
    await viewModel.launch()

    #expect(viewModel.listScope == .all)
    #expect(viewModel.detailPane == .tool)
    #expect(viewModel.updateStatusFilter == .all)
    #expect(viewModel.snapshot?.conflictToolCount == 0)
    #expect(viewModel.snapshot?.offPathToolCount == 0)
}

// MARK: - M13-G Homebrew operation slots and invalidation

/// A manager runner that parks exactly one chosen read-only query after the test arms it, so the
/// read-only update probe — which issues the same queries — is never blocked by accident.
private final class ArmedBrewManagerRunner: UpdateCommandRunner, @unchecked Sendable {
    private let handler: @Sendable (String, [String]) -> CommandOutcome
    private let gate: VMGate
    private let lock = NSLock()
    private var armed = false

    init(gate: VMGate, handler: @escaping @Sendable (String, [String]) -> CommandOutcome) {
        self.gate = gate
        self.handler = handler
    }

    func arm() {
        lock.lock()
        armed = true
        lock.unlock()
    }

    private func takeArmed() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let value = armed
        armed = false
        return value
    }

    func run(
        executablePath: String,
        arguments: [String],
        environment: [String: String],
        timeout: TimeInterval
    ) async -> CommandOutcome {
        if takeArmed() { await gate.wait() }
        return handler(executablePath, arguments)
    }
}

/// A mutation runner that parks before the destructive command until the test releases it.
private final class GatedOperationRunner: OperationCommandRunner, @unchecked Sendable {
    private let gate: VMGate
    private let inner: any OperationCommandRunner

    init(gate: VMGate, inner: any OperationCommandRunner) {
        self.gate = gate
        self.inner = inner
    }

    func run(
        executablePath: String,
        arguments: [String],
        environment: [String: String],
        currentDirectory: String,
        timeout: TimeInterval
    ) async -> OperationCommandResult {
        await gate.wait()
        return await inner.run(
            executablePath: executablePath,
            arguments: arguments,
            environment: environment,
            currentDirectory: currentDirectory,
            timeout: timeout
        )
    }
}

/// Runs the destructive command and then parks, so a window close lands after the mutation
/// launched and while the post-launch reconciliation is still pending.
private final class PostLaunchGatedOperationRunner: OperationCommandRunner, @unchecked Sendable {
    private let gate: VMGate
    private let inner: any OperationCommandRunner

    init(gate: VMGate, inner: any OperationCommandRunner) {
        self.gate = gate
        self.inner = inner
    }

    func run(
        executablePath: String,
        arguments: [String],
        environment: [String: String],
        currentDirectory: String,
        timeout: TimeInterval
    ) async -> OperationCommandResult {
        let result = await inner.run(
            executablePath: executablePath,
            arguments: arguments,
            environment: environment,
            currentDirectory: currentDirectory,
            timeout: timeout
        )
        await gate.wait()
        return result
    }
}

@MainActor
private func waitUntil(
    _ condition: @MainActor () -> Bool,
    timeout: TimeInterval = 5
) async {
    let deadline = Date().addingTimeInterval(timeout)
    while !condition() && Date() < deadline {
        try? await Task.sleep(nanoseconds: 5_000_000)
    }
}

@MainActor
private func assertEveryR1TriggerReleasesPendingBrewUpdatePreparation(
    viewModel: InventoryViewModel,
    expectedKind: OperationKind,
    expectedRegistryID: String,
    otherRegistryID: String,
    searchProbe: String,
    operationInvocations: () -> Int
) async {
    func prepareAndCheck() async {
        await viewModel.prepareSelectedUpdate()
        #expect(viewModel.updatePreparation?.kind == expectedKind)
        #expect(viewModel.updatePreview?.kind == expectedKind)
        #expect(viewModel.updatePreview?.registryID == expectedRegistryID)
        #expect(viewModel.isHomebrewUpdateSheetPresented)
        #expect(!viewModel.isNpmUpdateSheetPresented)
    }

    // Scope.
    await prepareAndCheck()
    viewModel.listScope = .updates
    #expect(viewModel.updatePreparation == nil)
    #expect(viewModel.updatePreview == nil)
    #expect(!viewModel.isBusy)
    viewModel.listScope = .all

    // Update-status filter.
    await prepareAndCheck()
    viewModel.updateStatusFilter = .upToDate
    #expect(viewModel.updatePreparation == nil)
    #expect(viewModel.updatePreview == nil)
    viewModel.updateStatusFilter = .all

    // Search text.
    await prepareAndCheck()
    viewModel.searchText = searchProbe
    #expect(viewModel.updatePreparation == nil)
    #expect(viewModel.updatePreview == nil)
    viewModel.searchText = ""

    // Selected registry ID.
    await prepareAndCheck()
    viewModel.select(registryID: otherRegistryID)
    #expect(viewModel.selectedRegistryID == otherRegistryID)
    #expect(viewModel.updatePreparation == nil)
    #expect(viewModel.updatePreview == nil)
    viewModel.select(registryID: expectedRegistryID)

    // A pure pane switch is not a trigger.
    await prepareAndCheck()
    viewModel.detailPane = .diagnostics
    viewModel.detailPane = .settings
    #expect(viewModel.updatePreparation != nil)
    #expect(viewModel.updatePreview != nil)
    viewModel.detailPane = .tool

    // Rescan releases the preparation; the next check republishes the badge.
    await prepareAndCheck()
    await viewModel.rescan()
    #expect(viewModel.updatePreparation == nil)
    #expect(viewModel.updatePreview == nil)

    // Check and refresh release it themselves.
    await viewModel.checkForUpdates()
    await prepareAndCheck()
    await viewModel.checkForUpdates()
    #expect(viewModel.updatePreparation == nil)
    #expect(viewModel.updatePreview == nil)

    await prepareAndCheck()
    await viewModel.refreshUpdates()
    #expect(viewModel.updatePreparation == nil)
    #expect(viewModel.updatePreview == nil)

    // Explicit ownership verification releases it too.
    await viewModel.checkForUpdates()
    await prepareAndCheck()
    await viewModel.verifySelectedInstallation()
    #expect(viewModel.updatePreparation == nil)
    #expect(viewModel.updatePreview == nil)
    #expect(!viewModel.isBusy)
    #expect(operationInvocations() == 0)
}

@MainActor
@Test func everyR1TriggerReleasesAPendingBrewUpdatePreparation() async throws {
    let fixture = try AppFormulaOperationFixture("m13g-vm-brew-triggers")
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let operations = AppFormulaCountingOperationRunner()
    let viewModel = InventoryViewModel(service: fixture.makeService(operationRunner: operations))
    await viewModel.launch()
    await viewModel.checkForUpdates()
    #expect(viewModel.updateAvailableCount == 1)
    viewModel.select(registryID: "hermes-id")
    #expect(viewModel.selectedRegistryID == "hermes-id")

    await assertEveryR1TriggerReleasesPendingBrewUpdatePreparation(
        viewModel: viewModel,
        expectedKind: .formula,
        expectedRegistryID: "hermes-id",
        otherRegistryID: "beta-id",
        searchProbe: "hermes",
        operationInvocations: { operations.invocationCount }
    )
}

@MainActor
@Test func everyR1TriggerReleasesAPendingCaskUpdatePreparation() async throws {
    let fixture = try AppCaskOperationFixture("m13g-vm-cask-triggers")
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let operations = AppFormulaCountingOperationRunner()
    let viewModel = InventoryViewModel(service: fixture.makeService(operationRunner: operations))
    await viewModel.launch()
    await viewModel.checkForUpdates()
    #expect(viewModel.updateAvailableCount == 1)
    viewModel.select(registryID: "m13cask-id")
    #expect(viewModel.selectedRegistryID == "m13cask-id")

    await assertEveryR1TriggerReleasesPendingBrewUpdatePreparation(
        viewModel: viewModel,
        expectedKind: .cask,
        expectedRegistryID: "m13cask-id",
        otherRegistryID: "beta-id",
        searchProbe: "m13",
        operationInvocations: { operations.invocationCount }
    )
}

@MainActor
@Test func aBrewPreparationInvalidatedInFlightNeverPublishesAndLaunchesNothing() async throws {
    let fixture = try AppFormulaOperationFixture("m13g-vm-brew-late")
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let gate = VMGate()
    let operations = AppFormulaCountingOperationRunner()
    let manager = ArmedBrewManagerRunner(gate: gate, handler: fixture.managerHandler)
    let viewModel = InventoryViewModel(
        service: fixture.makeService(operationRunner: operations, updateRunner: manager)
    )
    await viewModel.launch()
    await viewModel.checkForUpdates()
    viewModel.select(registryID: "hermes-id")

    manager.arm()
    let prepare = Task { await viewModel.prepareSelectedUpdate() }
    await waitUntil { viewModel.isPreparingUpdate && gate.isWaiting }
    #expect(viewModel.isPreparingUpdate)

    // A selection change while the preparation is in flight voids its identity.
    viewModel.select(registryID: "beta-id")
    gate.release()
    await prepare.value
    await waitUntil { !viewModel.isBusy }

    #expect(viewModel.selectedRegistryID == "beta-id")
    #expect(viewModel.updatePreparation == nil)
    #expect(viewModel.updatePreview == nil)
    #expect(!viewModel.isPreparingUpdate)
    #expect(operations.invocationCount == 0)
}

@MainActor
@Test func aCaskPreparationInvalidatedInFlightNeverPublishesAndLaunchesNothing() async throws {
    let fixture = try AppCaskOperationFixture("m13g-vm-cask-late")
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let gate = VMGate()
    let operations = AppFormulaCountingOperationRunner()
    let manager = ArmedBrewManagerRunner(gate: gate, handler: fixture.managerHandler)
    let viewModel = InventoryViewModel(
        service: fixture.makeService(operationRunner: operations, updateRunner: manager)
    )
    await viewModel.launch()
    await viewModel.checkForUpdates()
    viewModel.select(registryID: "m13cask-id")

    manager.arm()
    let prepare = Task { await viewModel.prepareSelectedUpdate() }
    await waitUntil { viewModel.isPreparingUpdate && gate.isWaiting }
    #expect(viewModel.isPreparingUpdate)

    // A selection change while the preparation is in flight voids its identity.
    viewModel.select(registryID: "beta-id")
    gate.release()
    await prepare.value
    await waitUntil { !viewModel.isBusy }

    #expect(viewModel.selectedRegistryID == "beta-id")
    #expect(viewModel.updatePreparation == nil)
    #expect(viewModel.updatePreview == nil)
    #expect(!viewModel.isPreparingUpdate)
    #expect(operations.invocationCount == 0)
}

@MainActor
@Test func aLaunchedBrewUpdateSurvivesPresentationChangesAndOwnsTheMutationSlot() async throws {
    let fixture = try AppFormulaOperationFixture("m13g-vm-brew-executing")
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let gate = VMGate()
    let upgrade = AppFormulaUpgradeRunner(fixture: fixture)
    let runner = GatedOperationRunner(gate: gate, inner: upgrade)
    let viewModel = InventoryViewModel(service: fixture.makeService(operationRunner: runner))
    await viewModel.launch()
    await viewModel.checkForUpdates()
    viewModel.select(registryID: "hermes-id")
    await viewModel.prepareSelectedUpdate()
    #expect(viewModel.updatePreparation?.kind == .formula)

    let token = try presentedUpdateToken(viewModel)
    let confirm = Task { await viewModel.confirmSelectedUpdate(presenting: token) }
    await waitUntil { viewModel.isExecutingUpdate && gate.isWaiting }
    #expect(viewModel.isExecutingUpdate)

    // Invalidation never cancels an executing mutation.
    viewModel.listScope = .updates
    viewModel.updateStatusFilter = .upToDate
    viewModel.searchText = "beta"
    viewModel.select(registryID: "beta-id")
    #expect(viewModel.isExecutingUpdate)
    #expect(viewModel.updateOutcome == nil)
    #expect(viewModel.updatePreview?.registryID == "hermes-id")

    // The one busy slot excludes every other preparation or confirmation. The uninstall confirm
    // carries the update presentation's token, which no uninstall presentation can match.
    await viewModel.prepareSelectedUpdate()
    await viewModel.prepareSelectedUninstall()
    await viewModel.confirmSelectedUpdate(presenting: token)
    await viewModel.confirmSelectedUninstall(presenting: token)
    #expect(viewModel.isExecutingUpdate)
    #expect(!viewModel.isExecutingUninstall)
    #expect(upgrade.invocationCount == 0)

    gate.release()
    await confirm.value
    #expect(!viewModel.isExecutingUpdate)
    #expect(!viewModel.isBusy)
    #expect(viewModel.updateOutcome?.kind == .formula)
    #expect(viewModel.updateOutcome?.registryID == "hermes-id")
    #expect(upgrade.invocationCount == 1)
}

@MainActor
@Test func formulaUninstallUsesTheSharedUninstallSlotAndItsOwnInvalidationTriggers() async throws {
    let fixture = try AppFormulaOperationFixture("m13g-vm-brew-uninstall")
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let uninstall = AppFormulaUninstallRunner(fixture: fixture)
    let viewModel = InventoryViewModel(service: fixture.makeService(operationRunner: uninstall))
    await viewModel.launch()
    viewModel.select(registryID: "hermes-id")
    await viewModel.verifySelectedInstallation()
    #expect(
        viewModel.selectedEntry?.ownership?.verifiedInstallation?.manager == .homebrewFormula
    )

    await viewModel.prepareSelectedUninstall()
    #expect(viewModel.uninstallPreparation?.kind == .formula)
    #expect(viewModel.uninstallPreview?.kind == .formula)
    #expect(viewModel.isHomebrewUninstallSheetPresented)
    #expect(!viewModel.isNpmUninstallSheetPresented)

    viewModel.searchText = "hermes"
    #expect(viewModel.uninstallPreparation == nil)
    #expect(viewModel.uninstallPreview == nil)
    viewModel.searchText = ""

    await viewModel.prepareSelectedUninstall()
    #expect(viewModel.uninstallPreparation?.kind == .formula)
    await viewModel.confirmSelectedUninstall(presenting: try presentedUninstallToken(viewModel))
    #expect(!viewModel.isBusy)
    #expect(viewModel.uninstallOutcome?.kind == .formula)
    #expect(viewModel.uninstallOutcome?.registryID == "hermes-id")
    #expect(uninstall.invocationCount == 1)
    #expect(
        viewModel.snapshot?.entries.first { $0.registryID == "hermes-id" }?.installState
            == .notInstalled
    )

    // Update remains unavailable/refused for a removed formula; the uninstall slot is reusable.
    #expect(viewModel.updateUnavailableReason == nil)
    #expect(viewModel.updateOutcome == nil)
}

@MainActor
@Test func updateAndUninstallPreparationsCannotBothBeLiveAcrossManagers() async throws {
    let fixture = try AppFormulaOperationFixture("m13g-vm-brew-one-slot")
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let operations = AppFormulaCountingOperationRunner()
    let viewModel = InventoryViewModel(service: fixture.makeService(operationRunner: operations))
    await viewModel.launch()
    await viewModel.checkForUpdates()
    viewModel.select(registryID: "hermes-id")
    await viewModel.verifySelectedInstallation()

    await viewModel.prepareSelectedUpdate()
    #expect(viewModel.updatePreparation?.kind == .formula)
    #expect(viewModel.uninstallPreparation == nil)

    // The competing preparation releases the pending update preview with zero mutation and owns
    // the single slot itself; the two sheets are never live together.
    await viewModel.prepareSelectedUninstall()
    #expect(viewModel.updatePreparation == nil)
    #expect(viewModel.uninstallPreparation?.kind == .formula)

    // A later update preparation releases the destructive preview the same way.
    await viewModel.prepareSelectedUpdate()
    #expect(viewModel.uninstallPreparation == nil)
    #expect(viewModel.updatePreparation?.kind == .formula)
    #expect(operations.invocationCount == 0)
}

@MainActor
@Test func aSupersededConfirmOrDismissalLaunchesNothingAndLeavesTheReplacementPending() async throws {
    let fixture = try AppFormulaOperationFixture("m13g-vm-brew-superseded")
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let upgrade = AppFormulaUpgradeRunner(fixture: fixture)
    let viewModel = InventoryViewModel(service: fixture.makeService(operationRunner: upgrade))
    await viewModel.launch()
    await viewModel.checkForUpdates()
    viewModel.select(registryID: "hermes-id")

    await viewModel.prepareSelectedUpdate()
    let superseded = try #require(viewModel.updatePresentationToken)
    #expect(viewModel.updatePreparation?.kind == .formula)
    #expect(viewModel.updatePreview?.registryID == "hermes-id")

    // Same registry ID and same manager: only the presentation identity tells them apart.
    await viewModel.prepareSelectedUpdate()
    let replacement = try #require(viewModel.updatePresentationToken)
    #expect(replacement != superseded)
    #expect(viewModel.updatePreparation?.kind == .formula)

    await viewModel.confirmSelectedUpdate(presenting: superseded)
    await viewModel.cancelUpdate(presenting: superseded)
    viewModel.dismissUpdate(presenting: superseded)

    #expect(viewModel.updatePreparation?.kind == .formula)
    #expect(viewModel.updatePreview?.registryID == "hermes-id")
    #expect(viewModel.isHomebrewUpdateSheetPresented)
    #expect(upgrade.invocationCount == 0)

    // The live presentation still confirms normally.
    await viewModel.confirmSelectedUpdate(presenting: replacement)
    #expect(!viewModel.isBusy)
    #expect(viewModel.updateOutcome?.kind == .formula)
    #expect(viewModel.updateOutcome?.registryID == "hermes-id")
    #expect(upgrade.invocationCount == 1)
}

@MainActor
@Test func aSupersededUninstallConfirmLaunchesNothingAndLeavesTheReplacementPending() async throws {
    let fixture = try AppFormulaOperationFixture("m13g-vm-brew-uninstall-superseded")
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let uninstall = AppFormulaUninstallRunner(fixture: fixture)
    let viewModel = InventoryViewModel(service: fixture.makeService(operationRunner: uninstall))
    await viewModel.launch()
    viewModel.select(registryID: "hermes-id")
    await viewModel.verifySelectedInstallation()
    #expect(viewModel.selectedEntry?.ownership?.verifiedInstallation?.manager == .homebrewFormula)

    await viewModel.prepareSelectedUninstall()
    let superseded = try #require(viewModel.uninstallPresentationToken)
    #expect(viewModel.uninstallPreparation?.kind == .formula)

    await viewModel.prepareSelectedUninstall()
    let replacement = try #require(viewModel.uninstallPresentationToken)
    #expect(replacement != superseded)
    #expect(viewModel.uninstallPreparation?.kind == .formula)

    await viewModel.confirmSelectedUninstall(presenting: superseded)
    viewModel.dismissUninstall(presenting: superseded)

    #expect(viewModel.uninstallPreparation?.kind == .formula)
    #expect(viewModel.uninstallPreview?.registryID == "hermes-id")
    #expect(viewModel.isHomebrewUninstallSheetPresented)
    #expect(uninstall.invocationCount == 0)

    await viewModel.confirmSelectedUninstall(presenting: replacement)
    #expect(!viewModel.isBusy)
    #expect(viewModel.uninstallOutcome?.kind == .formula)
    #expect(uninstall.invocationCount == 1)
}

// MARK: - M13-G cask presentation, one busy slot and window-close reconciliation

@MainActor
@Test func aLaunchedCaskUpdateSurvivesPresentationChangesAndOwnsTheMutationSlot() async throws {
    let fixture = try AppCaskOperationFixture("m13g-vm-cask-executing")
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let gate = VMGate()
    let upgrade = AppCaskUpgradeRunner(fixture: fixture)
    let runner = GatedOperationRunner(gate: gate, inner: upgrade)
    let viewModel = InventoryViewModel(service: fixture.makeService(operationRunner: runner))
    await viewModel.launch()
    await viewModel.checkForUpdates()
    viewModel.select(registryID: "m13cask-id")
    await viewModel.prepareSelectedUpdate()
    #expect(viewModel.updatePreparation?.kind == .cask)
    #expect(viewModel.updatePreview?.kind == .cask)

    let token = try presentedUpdateToken(viewModel)
    let confirm = Task { await viewModel.confirmSelectedUpdate(presenting: token) }
    await waitUntil { viewModel.isExecutingUpdate && gate.isWaiting }
    #expect(viewModel.isExecutingUpdate)

    // Invalidation never cancels an executing mutation.
    viewModel.listScope = .updates
    viewModel.updateStatusFilter = .upToDate
    viewModel.searchText = "beta"
    viewModel.select(registryID: "beta-id")
    #expect(viewModel.isExecutingUpdate)
    #expect(viewModel.updateOutcome == nil)
    #expect(viewModel.updatePreview?.registryID == "m13cask-id")

    // The one busy slot excludes every other preparation or confirmation, across managers.
    await viewModel.prepareSelectedUpdate()
    await viewModel.prepareSelectedUninstall()
    await viewModel.confirmSelectedUpdate(presenting: token)
    await viewModel.confirmSelectedUninstall(presenting: token)
    #expect(viewModel.isExecutingUpdate)
    #expect(!viewModel.isExecutingUninstall)
    #expect(upgrade.invocationCount == 0)

    gate.release()
    await confirm.value
    #expect(!viewModel.isExecutingUpdate)
    #expect(!viewModel.isBusy)
    #expect(viewModel.updateOutcome?.kind == .cask)
    #expect(viewModel.updateOutcome?.registryID == "m13cask-id")
    #expect(upgrade.invocationCount == 1)
    #expect(FileManager.default.fileExists(
        atPath: fixture.tokenDirectory.appendingPathComponent(fixture.targetVersion).path
    ))
}

@MainActor
@Test func aSupersededCaskConfirmLaunchesNothingAndLeavesTheReplacementPending() async throws {
    let fixture = try AppCaskOperationFixture("m13g-vm-cask-superseded")
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let upgrade = AppCaskUpgradeRunner(fixture: fixture)
    let viewModel = InventoryViewModel(service: fixture.makeService(operationRunner: upgrade))
    await viewModel.launch()
    await viewModel.checkForUpdates()
    viewModel.select(registryID: "m13cask-id")

    await viewModel.prepareSelectedUpdate()
    let superseded = try #require(viewModel.updatePresentationToken)
    #expect(viewModel.updatePreparation?.kind == .cask)

    // Same registry ID and same manager: only the presentation identity tells them apart.
    await viewModel.prepareSelectedUpdate()
    let replacement = try #require(viewModel.updatePresentationToken)
    #expect(replacement != superseded)
    #expect(viewModel.updatePreparation?.kind == .cask)

    await viewModel.confirmSelectedUpdate(presenting: superseded)
    await viewModel.cancelUpdate(presenting: superseded)
    viewModel.dismissUpdate(presenting: superseded)

    #expect(viewModel.updatePreparation?.kind == .cask)
    #expect(viewModel.updatePreview?.registryID == "m13cask-id")
    #expect(viewModel.isHomebrewUpdateSheetPresented)
    #expect(upgrade.invocationCount == 0)

    await viewModel.confirmSelectedUpdate(presenting: replacement)
    #expect(!viewModel.isBusy)
    #expect(viewModel.updateOutcome?.kind == .cask)
    #expect(viewModel.updateOutcome?.registryID == "m13cask-id")
    #expect(upgrade.invocationCount == 1)
}

@MainActor
@Test func caskUninstallUsesTheSharedUninstallSlotAndItsOwnInvalidationTriggers() async throws {
    let fixture = try AppCaskOperationFixture("m13g-vm-cask-uninstall")
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let uninstall = AppCaskUninstallRunner(fixture: fixture)
    let viewModel = InventoryViewModel(service: fixture.makeService(operationRunner: uninstall))
    await viewModel.launch()
    viewModel.select(registryID: "m13cask-id")
    await viewModel.verifySelectedInstallation()
    #expect(viewModel.selectedEntry?.ownership?.verifiedInstallation?.manager == .homebrewCask)

    await viewModel.prepareSelectedUninstall()
    #expect(viewModel.uninstallPreparation?.kind == .cask)
    #expect(viewModel.uninstallPreview?.kind == .cask)
    #expect(viewModel.isHomebrewUninstallSheetPresented)
    #expect(!viewModel.isNpmUninstallSheetPresented)

    viewModel.searchText = "m13"
    #expect(viewModel.uninstallPreparation == nil)
    #expect(viewModel.uninstallPreview == nil)
    viewModel.searchText = ""

    await viewModel.prepareSelectedUninstall()
    #expect(viewModel.uninstallPreparation?.kind == .cask)
    await viewModel.confirmSelectedUninstall(presenting: try presentedUninstallToken(viewModel))
    #expect(!viewModel.isBusy)
    #expect(viewModel.uninstallOutcome?.kind == .cask)
    #expect(viewModel.uninstallOutcome?.registryID == "m13cask-id")
    #expect(uninstall.invocationCount == 1)
    #expect(
        viewModel.snapshot?.entries.first { $0.registryID == "m13cask-id" }?.installState
            == .notInstalled
    )

    // The update slot stays clean; the cask is gone and the uninstall slot is reusable.
    #expect(viewModel.updateUnavailableReason == nil)
    #expect(viewModel.updateOutcome == nil)
}

@MainActor
@Test func caskUpdateAndUninstallPreparationsCannotBothBeLive() async throws {
    let fixture = try AppCaskOperationFixture("m13g-vm-cask-one-slot")
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let operations = AppFormulaCountingOperationRunner()
    let viewModel = InventoryViewModel(service: fixture.makeService(operationRunner: operations))
    await viewModel.launch()
    await viewModel.checkForUpdates()
    viewModel.select(registryID: "m13cask-id")
    await viewModel.verifySelectedInstallation()

    await viewModel.prepareSelectedUpdate()
    #expect(viewModel.updatePreparation?.kind == .cask)
    #expect(viewModel.uninstallPreparation == nil)

    await viewModel.prepareSelectedUninstall()
    #expect(viewModel.updatePreparation == nil)
    #expect(viewModel.uninstallPreparation?.kind == .cask)

    await viewModel.prepareSelectedUpdate()
    #expect(viewModel.uninstallPreparation == nil)
    #expect(viewModel.updatePreparation?.kind == .cask)
    #expect(operations.invocationCount == 0)
}

@MainActor
@Test func closingTheWindowDuringAnExecutingCaskUpdateCancelsJoinsAndStillReconciles() async throws {
    let fixture = try AppCaskOperationFixture("m13g-vm-cask-window")
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let gate = VMGate()
    let upgrade = AppCaskUpgradeRunner(fixture: fixture)
    let runner = PostLaunchGatedOperationRunner(gate: gate, inner: upgrade)
    let viewModel = InventoryViewModel(service: fixture.makeService(operationRunner: runner))
    await viewModel.launch()
    await viewModel.checkForUpdates()
    viewModel.select(registryID: "m13cask-id")
    await viewModel.prepareSelectedUpdate()
    #expect(viewModel.updatePreparation?.kind == .cask)

    let token = try presentedUpdateToken(viewModel)
    let confirm = Task { await viewModel.confirmSelectedUpdate(presenting: token) }
    await waitUntil { viewModel.isExecutingUpdate && gate.isWaiting }
    // The mutation already committed; only the post-launch reconciliation is still running.
    #expect(upgrade.invocationCount == 1)

    let close = Task { await viewModel.cancelUpdate(presenting: nil) }
    await waitUntil { viewModel.isCancelling }
    gate.release()
    await close.value
    await confirm.value
    await waitUntil { !viewModel.isBusy }

    #expect(!viewModel.isExecutingUpdate)
    #expect(!viewModel.isCancelling)
    #expect(upgrade.invocationCount == 1)
    guard case .cask(let outcome)? = viewModel.updateOutcome else {
        Issue.record("expected the joined cask update to publish its reconciled outcome")
        return
    }
    #expect(outcome.processStarted)
    #expect(outcome.reconciliation != nil)
    #expect(outcome.reconciliation?.afterInstalledVersion == fixture.targetVersion)
    #expect(outcome.reconciliation?.versionMatchesTarget == true)
    let refreshed = try #require(viewModel.snapshot?.entries.first { $0.registryID == "m13cask-id" })
    #expect(refreshed.diagnostic.detectedTool.version?.contains(fixture.targetVersion) == true)
}

@MainActor
@Test func failedCaskPostLaunchUninstallRescanDisarmsOwnership() async throws {
    let fixture = try AppCaskOperationFixture("m13g-vm-cask-disarm")
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    // Two payloads: the launch and the preparation's fresh scan resolve the registry; the
    // post-launch rescan is the third attempt and fails.
    let loader = ScriptedRegistryLoader(
        payloads: [fixture.registryData, fixture.registryData]
    )
    let uninstall = AppCaskUninstallRunner(fixture: fixture)
    let viewModel = InventoryViewModel(
        service: fixture.makeService(
            operationRunner: uninstall, registryLoader: { try loader.load() }
        )
    )
    await viewModel.launch()
    viewModel.select(registryID: "m13cask-id")
    await viewModel.verifySelectedInstallation()
    #expect(viewModel.selectedEntry?.ownership?.verifiedInstallation?.manager == .homebrewCask)

    await viewModel.prepareSelectedUninstall()
    #expect(viewModel.uninstallPreparation?.kind == .cask)
    await viewModel.confirmSelectedUninstall(presenting: try presentedUninstallToken(viewModel))

    // The removal launched, but no fresh snapshot could be published: this entry's observation is
    // cleared so the destructive action cannot stay armed against stale proof.
    #expect(uninstall.invocationCount == 1)
    guard case .cask(let outcome)? = viewModel.uninstallOutcome else {
        Issue.record("expected the cask removal to publish its outcome")
        return
    }
    #expect(outcome.processStarted)
    #expect(viewModel.snapshot?.entries.first { $0.registryID == "m13cask-id" }?.ownership == nil)

    viewModel.dismissUninstall(presenting: try presentedUninstallToken(viewModel))
    await viewModel.prepareSelectedUninstall()
    #expect(viewModel.uninstallPreparation == nil)
    #expect(!viewModel.isUninstallSheetPresented)
}

@MainActor
@Test func mixedNpmAndCaskPreparationsShareOneSlotAndActuallyChangeManagers() async throws {
    let fixture = try AppCaskOperationFixture("m13g-vm-mixed", npmCodex: true)
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let globalRoot = try #require(fixture.npmGlobalRoot)
    let caskHandler = fixture.managerHandler
    // One runner answers both read-only manager channels: cask queries keep their exact argv, and
    // everything else is the npm probe's own query shape.
    let combined = RecordingManagerRunner { _, arguments in
        switch arguments.first {
        case "--prefix", "--caskroom", "info", "list", "outdated":
            return caskHandler("", arguments)
        default:
            if arguments.contains("prefix") {
                return .success(Data((fixture.prefix.path + "\n").utf8))
            }
            if arguments.contains("root") {
                return .success(Data((globalRoot.path + "\n").utf8))
            }
            if arguments.contains("view") {
                return .success(Data(
                    "{\"name\":\"@openai/codex\",\"version\":\"2.0.0\",\"dist-tags.latest\":\"2.0.0\"}".utf8
                ))
            }
            if arguments.contains("--version") { return .success(Data("10.9.8\n".utf8)) }
            if arguments.contains(where: { $0.hasSuffix(":registry") }) {
                return .success(Data("undefined\n".utf8))
            }
            if arguments.contains("registry") {
                return .success(Data("https://registry.npmjs.org/\n".utf8))
            }
            return .failure(.spawnFailure)
        }
    }
    let operations = AppFormulaCountingOperationRunner()
    let viewModel = InventoryViewModel(
        service: fixture.makeService(operationRunner: operations, updateRunner: combined)
    )
    await viewModel.launch()
    await viewModel.checkForUpdates()
    #expect(viewModel.updateAvailableCount == 2)

    viewModel.select(registryID: "m13cask-id")
    await viewModel.prepareSelectedUpdate()
    #expect(viewModel.updatePreparation?.kind == .cask)
    #expect(viewModel.updatePreview?.kind == .cask)

    viewModel.select(registryID: "codex-id")
    await viewModel.prepareSelectedUpdate()
    #expect(viewModel.updatePreparation?.kind == .npm)
    #expect(viewModel.updatePreview?.kind == .npm)
    #expect(viewModel.isNpmUpdateSheetPresented)

    viewModel.select(registryID: "m13cask-id")
    await viewModel.prepareSelectedUpdate()
    #expect(viewModel.updatePreparation?.kind == .cask)
    #expect(viewModel.updatePreview?.kind == .cask)
    #expect(viewModel.isHomebrewUpdateSheetPresented)
    #expect(operations.invocationCount == 0)
}

// MARK: M14-C Settings cache clear and read-only Python status

@MainActor
@Test func m14cSettingsClearRemovesFourDocumentsWithoutScanning() async throws {
    let root = try appSupportScratchRoot("m14c-clear")
    defer { try? FileManager.default.removeItem(at: root) }
    let formulaURL = root.appendingPathComponent("update-metadata-v1.json")
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let npmURL = NpmUpdateMetadataCache(updateCacheURL: formulaURL, now: { now }).fileURL
    let caskURL = CaskUpdateMetadataCache(updateCacheURL: formulaURL, now: { now }).fileURL
    let pypiURL = PyPIUpdateMetadataCache(updateCacheURL: formulaURL, now: { now }).fileURL
    let sentinel = root.appendingPathComponent("sentinel.json")
    for url in [formulaURL, npmURL, caskURL, pypiURL, sentinel] {
        try Data("{}".utf8).write(to: url)
    }
    let scanner = RecordingScanner()
    let runner = RecordingManagerRunner(handler: forbiddenManagerHandler())
    let service = makeService(
        registryData: registryJSON([
            RegistryRow(id: "alpha-id", displayName: "Alpha", executableName: "alpha"),
        ]),
        pathEntries: [root.path],
        cacheURL: formulaURL,
        currentDirectory: root.path,
        scanner: scanner,
        runner: runner,
        clock: { now }
    )
    let viewModel = InventoryViewModel(service: service)
    await viewModel.clearCachedMetadata()
    #expect(viewModel.cacheClearMessage == "Cached metadata cleared.")
    #expect(!viewModel.isClearingCachedMetadata)
    #expect(viewModel.phase == .idle)
    #expect(scanner.invocationCount == 0)
    #expect(runner.invocationCount == 0)
    for url in [formulaURL, npmURL, caskURL, pypiURL] {
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }
    #expect(FileManager.default.fileExists(atPath: sentinel.path))

    await viewModel.clearCachedMetadata()
    #expect(viewModel.cacheClearMessage == "Cached metadata was already clear.")
}

@MainActor
@Test func m14fPythonUpdateStatusWithoutAGrantOffersNoArmedAction() throws {
    let definition = try DetectorDefinition(
        id: "aider-id",
        displayName: "Aider",
        executableName: "aider",
        extraSearchRoots: [],
        fixture: nil,
        category: .aiCodingTool,
        packages: [try DeclaredPackage(manager: .uvTool, name: "aider-chat")],
        informationURL: nil,
        uninstallInstructionsURL: nil,
        versionQuery: .standard
    )
    let entryPath = "/synthetic/bin/aider"
    let target = "/synthetic/tools/aider-chat/bin/aider"
    let candidate = PathCandidateObservation(
        origin: .path(slotIndex: 0, directoryText: "/synthetic/bin"),
        entryPath: entryPath,
        kind: .executableSymlink,
        canonicalTarget: target
    )
    let diagnostic = ToolPathDiagnostic(
        detectedTool: DetectedTool(
            displayName: "Aider",
            executableName: "aider",
            state: .installedAndOnPath,
            entryPath: entryPath,
            resolvedPath: target,
            source: "standalone",
            version: "0.85.0"
        ),
        pathCandidates: [candidate],
        firstLiveCandidate: candidate,
        targetGroups: [
            PathTargetGroup(canonicalTarget: target, entryPaths: [entryPath], firstSlotIndex: 0)
        ],
        repeatedPathSlotCount: 0,
        sameTargetAliasCount: 0,
        selection: .winner(candidate),
        shadowedInstallationCount: 0,
        installationVersions: []
    )
    let update = ToolUpdateResult(
        registryID: definition.id,
        displayName: definition.displayName,
        diagnosticIndex: 0,
        diagnostic: diagnostic,
        localVersion: "0.85.0",
        selectedEntryPath: entryPath,
        selectedTarget: target,
        selectedKegVersion: nil,
        managerEntryPath: nil,
        managerTarget: nil,
        managerFingerprint: nil,
        managerCellar: nil,
        formulaStem: nil,
        fullFormulaName: nil,
        pythonContext: PythonUpdateContext(
            project: "aider-chat",
            manager: .uvTool,
            registry: "Public PyPI",
            interpreterVersion: "3.15.2",
            installedVersion: "0.85.0",
            bannerVersion: "0.85.0",
            provenance: .publicPyPI
        ),
        status: .updateAvailable(installed: Version("0.85.0"), latest: Version("0.86.2")),
        provenance: .freshProbe(observedAt: Date(timeIntervalSince1970: 1_800_000_000))
    )
    let entry = InventoryEntry(
        definition: definition,
        diagnostic: diagnostic,
        update: update,
        ownership: nil
    )
    let presentation = ManagementPresentation(entry: entry)
    // The C result is real, but this definition has no D-021 grant: the native surface states the
    // refusal and offers no armed control. A verified pip copy (or a declaration with no proof)
    // still never gains one.
    #expect(
        presentation.update
            == .unavailable(UvToolUpdateUnavailableReason.operationNotAccepted.message)
    )
    #expect(
        presentation.uninstall
            == .unavailable(UvToolUninstallUnavailableReason.operationNotAccepted.message)
    )
    #expect(!presentation.update.isPrepare)
    #expect(!presentation.uninstall.isPrepare)
}

// MARK: - M14-F uv tool workflow journeys

@MainActor
@Test func aStartedUvToolUpdateWithNoFreshSnapshotClearsStaleManagementFacts() async throws {
    let fixture = try AppUvToolFixture("m14f-vm-failed-reconciliation")
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let mutation = AppUvMutationRunner(onLaunch: { try? fixture.applyUpgrade(to: "0.86.2") })
    let base = fixture.makeService(operationRunner: mutation)
    let service = InventoryService(
        environment: base.environment,
        registry: {
            if mutation.invocationCount > 0 {
                throw CocoaError(.fileReadUnknown)
            }
            return try base.registry()
        },
        scanner: base.scanner,
        updateRunner: base.updateRunner,
        operationRunner: mutation,
        operationGate: base.operationGate,
        operationRootBaseURL: base.operationRootBaseURL,
        updateCacheURL: base.updateCacheURL,
        currentDirectory: base.currentDirectory,
        clock: base.clock
    )
    let viewModel = InventoryViewModel(service: service)
    await viewModel.launch()
    viewModel.select(registryID: "aider-id")
    await viewModel.checkForUpdates()
    await viewModel.verifySelectedInstallation()
    let before = try #require(viewModel.selectedEntry)
    #expect(ManagementPresentation(entry: before).update == .prepareUvToolUpdate)
    await viewModel.prepareSelectedUpdate()
    let token = try #require(viewModel.updatePresentationToken)
    await viewModel.confirmSelectedUpdate(presenting: token)

    let outcome = try #require(viewModel.updateOutcome?.uvTool)
    #expect(outcome.processStarted)
    #expect(outcome.state == .uncertain)
    #expect(mutation.invocationCount == 1)
    let after = try #require(viewModel.selectedEntry)
    #expect(after.update == nil)
    #expect(after.ownership == nil)
    #expect(!ManagementPresentation(entry: after).update.isPrepare)
}

@MainActor
@Test func uvToolUpdateJourneyPreviewsCancelsRepreparesAndReconciles() async throws {
    let fixture = try AppUvToolFixture("m14f-vm-uv-update")
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let mutation = AppUvMutationRunner(onLaunch: { try? fixture.applyUpgrade(to: "0.86.2") })
    let viewModel = InventoryViewModel(service: fixture.makeService(operationRunner: mutation))
    await viewModel.launch()
    viewModel.select(registryID: "aider-id")
    await viewModel.checkForUpdates()
    #expect(viewModel.updateAvailableCount == 1)
    let readEntry = try #require(viewModel.selectedEntry)
    #expect(
        ManagementPresentation(entry: readEntry).update
            == .unavailable("Verify Installation to enable Update for this uv tool package.")
    )

    // No explicit verification yet: no armed control and no preparation pipeline.
    await viewModel.prepareSelectedUpdate()
    #expect(viewModel.updatePreparation == nil)
    #expect(mutation.invocationCount == 0)

    await viewModel.verifySelectedInstallation()
    #expect(viewModel.selectedEntry?.ownership?.verifiedInstallation?.manager == .uvTool)
    let verifiedEntry = try #require(viewModel.selectedEntry)
    #expect(ManagementPresentation(entry: verifiedEntry).update == .prepareUvToolUpdate)

    // The C check cached this project's facts; a sibling project is added afterwards.
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let cache = PyPIUpdateMetadataCache(updateCacheURL: fixture.cacheURL, now: { now })
    _ = cache.save([
        PyPICachedFacts(
            project: "hermes-agent",
            interpreter: "3.15.2",
            observedAt: now,
            facts: PyPIProjectFacts(
                project: "hermes-agent",
                releases: [PyPIReleaseFact(
                    version: "0.24",
                    files: [PyPIReleaseFileFact(requiresPython: nil, requirementInvalid: false)]
                )]
            )
        )
    ])
    #expect(cache.lookup(project: "aider-chat", interpreter: "3.15.2") != nil)

    await viewModel.prepareSelectedUpdate()
    #expect(viewModel.isUvToolUpdateSheetPresented)
    #expect(viewModel.updatePreview?.kind == .uvTool)
    #expect(viewModel.updatePreview?.uvTool?.packageName == "aider-chat")
    #expect(viewModel.updatePreview?.uvTool?.managedShimNames == ["aider", "aider-helper"])

    let firstToken = try presentedUpdateToken(viewModel)
    await viewModel.cancelUpdate(presenting: firstToken)
    #expect(!viewModel.isUvToolUpdateSheetPresented)
    #expect(!viewModel.isBusy)
    #expect(mutation.invocationCount == 0)

    await viewModel.prepareSelectedUpdate()
    let token = try presentedUpdateToken(viewModel)
    await viewModel.confirmSelectedUpdate(presenting: token)

    #expect(mutation.invocationCount == 1)
    let outcome = try #require(viewModel.updateOutcome?.uvTool)
    #expect(outcome.state == .succeeded)
    #expect(outcome.processStarted)
    #expect(outcome.reconciliation?.advance == .newer)
    #expect(viewModel.updatePreview?.uvTool != nil)
    let refreshed = try #require(viewModel.snapshot?.entries.first { $0.registryID == "aider-id" })
    #expect(refreshed.installState == .installedAndOnPath)
    #expect(!viewModel.isBusy)

    // Only the affected project's facts were invalidated.
    #expect(cache.lookup(project: "aider-chat", interpreter: "3.15.2") == nil)
    #expect(cache.lookup(project: "hermes-agent", interpreter: "3.15.2") != nil)
}

@MainActor
@Test func uvToolUninstallJourneyReconcilesAndInvalidatesTheAffectedProject() async throws {
    let fixture = try AppUvToolFixture("m14f-vm-uv-uninstall")
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let mutation = AppUvMutationRunner(onLaunch: { fixture.applyUninstall() })
    let viewModel = InventoryViewModel(service: fixture.makeService(operationRunner: mutation))
    await viewModel.launch()
    viewModel.select(registryID: "aider-id")
    await viewModel.verifySelectedInstallation()
    let verifiedEntry = try #require(viewModel.selectedEntry)
    #expect(ManagementPresentation(entry: verifiedEntry).uninstall == .prepareUvToolUninstall)

    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let cache = PyPIUpdateMetadataCache(updateCacheURL: fixture.cacheURL, now: { now })
    _ = cache.save([
        PyPICachedFacts(
            project: "aider-chat",
            interpreter: "3.15.2",
            observedAt: now,
            facts: PyPIProjectFacts(
                project: "aider-chat",
                releases: [PyPIReleaseFact(
                    version: "0.86.2",
                    files: [PyPIReleaseFileFact(requiresPython: ">=3.10", requirementInvalid: false)]
                )]
            )
        ),
        PyPICachedFacts(
            project: "hermes-agent",
            interpreter: "3.15.2",
            observedAt: now,
            facts: PyPIProjectFacts(
                project: "hermes-agent",
                releases: [PyPIReleaseFact(
                    version: "0.24",
                    files: [PyPIReleaseFileFact(requiresPython: nil, requirementInvalid: false)]
                )]
            )
        ),
    ])

    await viewModel.prepareSelectedUninstall()
    #expect(viewModel.isUvToolUninstallSheetPresented)
    #expect(viewModel.uninstallPreview?.uvTool?.packageName == "aider-chat")
    let token = try presentedUninstallToken(viewModel)
    await viewModel.confirmSelectedUninstall(presenting: token)

    #expect(mutation.invocationCount == 1)
    let outcome = try #require(viewModel.uninstallOutcome?.uvTool)
    #expect(outcome.state == .succeeded)
    #expect(outcome.processStarted)
    #expect(outcome.reconciliation?.removedCleanly == true)
    let refreshed = try #require(viewModel.snapshot?.entries.first { $0.registryID == "aider-id" })
    #expect(refreshed.installState == .notInstalled)
    #expect(cache.lookup(project: "aider-chat", interpreter: "3.15.2") == nil)
    #expect(cache.lookup(project: "hermes-agent", interpreter: "3.15.2") != nil)
}

@MainActor
@Test func ungrantedUvToolOperationsRefuseWithoutStartingAPipeline() async throws {
    let fixture = try AppUvToolFixture("m14f-vm-uv-ungranted", accepted: [])
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let mutation = AppFormulaCountingOperationRunner()
    let viewModel = InventoryViewModel(service: fixture.makeService(operationRunner: mutation))
    await viewModel.launch()
    viewModel.select(registryID: "aider-id")
    await viewModel.checkForUpdates()

    await viewModel.prepareSelectedUpdate()
    #expect(viewModel.updatePreparation == nil)
    #expect(viewModel.updateUnavailableReason == .uvTool(.operationNotAccepted))

    await viewModel.prepareSelectedUninstall()
    #expect(viewModel.uninstallPreparation == nil)

    await viewModel.verifySelectedInstallation()
    await viewModel.prepareSelectedUninstall()
    #expect(viewModel.uninstallPreparation == nil)
    #expect(viewModel.uninstallUnavailableReason == .uvTool(.operationNotAccepted))
    #expect(mutation.invocationCount == 0)
    // Grant refusals and the explicit verification are read-only: exactly the one C check read the
    // registry, and no refused operation started another.
    #expect(fixture.queryRunner.registryRequests == 1)
}

@MainActor
@Test func aSupersededUvToolConfirmLaunchesNothingAndLeavesTheReplacementPending() async throws {
    let fixture = try AppUvToolFixture("m14f-vm-uv-superseded")
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let mutation = AppUvMutationRunner(onLaunch: { try? fixture.applyUpgrade(to: "0.86.2") })
    let viewModel = InventoryViewModel(service: fixture.makeService(operationRunner: mutation))
    await viewModel.launch()
    viewModel.select(registryID: "aider-id")
    await viewModel.checkForUpdates()
    await viewModel.verifySelectedInstallation()

    await viewModel.prepareSelectedUpdate()
    let superseded = try #require(viewModel.updatePresentationToken)
    #expect(viewModel.updatePreparation?.kind == .uvTool)

    await viewModel.prepareSelectedUpdate()
    let replacement = try #require(viewModel.updatePresentationToken)
    #expect(replacement != superseded)
    #expect(viewModel.updatePreparation?.kind == .uvTool)

    await viewModel.confirmSelectedUpdate(presenting: superseded)
    await viewModel.cancelUpdate(presenting: superseded)
    viewModel.dismissUpdate(presenting: superseded)

    #expect(viewModel.updatePreparation?.kind == .uvTool)
    #expect(viewModel.isUvToolUpdateSheetPresented)
    #expect(mutation.invocationCount == 0)

    await viewModel.confirmSelectedUpdate(presenting: replacement)
    #expect(!viewModel.isBusy)
    #expect(viewModel.updateOutcome?.kind == .uvTool)
    #expect(mutation.invocationCount == 1)
}

@MainActor
@Test func closingTheWindowDuringAnExecutingUvToolUpdateCancelsJoinsAndStillReconciles() async throws {
    let fixture = try AppUvToolFixture("m14f-vm-uv-window")
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let gate = VMGate()
    let mutation = AppUvMutationRunner(onLaunch: { try? fixture.applyUpgrade(to: "0.86.2") })
    let runner = PostLaunchGatedOperationRunner(gate: gate, inner: mutation)
    let viewModel = InventoryViewModel(service: fixture.makeService(operationRunner: runner))
    await viewModel.launch()
    viewModel.select(registryID: "aider-id")
    await viewModel.checkForUpdates()
    await viewModel.verifySelectedInstallation()

    await viewModel.prepareSelectedUpdate()
    let token = try presentedUpdateToken(viewModel)
    let confirm = Task { await viewModel.confirmSelectedUpdate(presenting: token) }
    await waitUntil { viewModel.isExecutingUpdate && gate.isWaiting }
    #expect(mutation.invocationCount == 1)

    let close = Task { await viewModel.cancelUpdate(presenting: nil) }
    await waitUntil { viewModel.isCancelling }
    gate.release()
    await close.value
    await confirm.value
    await waitUntil { !viewModel.isBusy }

    #expect(!viewModel.isExecutingUpdate)
    #expect(!viewModel.isCancelling)
    #expect(mutation.invocationCount == 1)
    let outcome = try #require(viewModel.updateOutcome?.uvTool)
    #expect(outcome.processStarted)
    #expect(outcome.reconciliation != nil)
    #expect(viewModel.updatePreview?.uvTool != nil)
    let refreshed = try #require(viewModel.snapshot?.entries.first { $0.registryID == "aider-id" })
    #expect(refreshed.installState == .installedAndOnPath)
}
