// InventoryRetentionTests — activation/wake admission for app-local scans.

import AgentLensCore
import Foundation
import Testing
@testable import AgentLensAppSupport

private final class MutableMonotonicClock: @unchecked Sendable {
    private let lock = NSLock()
    private var value = Duration.zero

    func now() -> Duration {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    func advance(_ duration: Duration) {
        lock.lock()
        value += duration
        lock.unlock()
    }
}

private final class RefreshCountGateScanner: DiagnosticScannerFactory, @unchecked Sendable {
    private let lock = NSLock()
    private let gatedInvocation: Int?
    private let gate = DispatchSemaphore(value: 0)
    private var count = 0

    init(gatedInvocation: Int? = nil) {
        self.gatedInvocation = gatedInvocation
    }

    func makeScanner() -> InventoryService.DiagnosticScanner {
        { detector, environment, currentDirectory in
            self.lock.lock()
            self.count += 1
            let invocation = self.count
            self.lock.unlock()
            if invocation == self.gatedInvocation { self.gate.wait() }
            return PathDiagnosticsScanner.scan(
                detector: detector,
                environment: environment,
                currentDirectory: currentDirectory
            )
        }
    }

    var invocationCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }

    func waitForInvocation(_ expected: Int, timeout: TimeInterval = 5) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while invocationCount < expected {
            guard Date() < deadline else { throw GatedScannerTimeout.firstCallNeverObserved }
            try await Task.sleep(nanoseconds: 2_000_000)
        }
    }

    func releaseGate() { gate.signal() }
}

private let retentionBrewRegistry = Data("""
{"schemaVersion":2,"detectors":[{"id":"codex-id","displayName":"Codex","executableName":"codex","category":"aiAgent","packages":[{"manager":"homebrewFormula","name":"codex"}],"acceptedOperations":["homebrewFormulaUpdate","homebrewFormulaUninstall"],"versionQuery":{"arguments":["--version"],"stream":"stdout","line":"first"}}]}
""".utf8)

/// Two catalogue entries: one installed Homebrew formula and one tool that is absent.
/// The absent tool has no update question, so it must never make a check look unanswered.
private let retentionTwoToolRegistry = Data("""
{"schemaVersion":2,"detectors":[{"id":"codex-id","displayName":"Codex","executableName":"codex","category":"aiAgent","packages":[{"manager":"homebrewFormula","name":"codex"}],"acceptedOperations":["homebrewFormulaUpdate","homebrewFormulaUninstall"],"versionQuery":{"arguments":["--version"],"stream":"stdout","line":"first"}},{"id":"aider-id","displayName":"Aider","executableName":"aider","category":"aiAgent","packages":[],"versionQuery":{"arguments":["--version"],"stream":"stdout","line":"first"}}]}
""".utf8)

private func makeRetentionService(
    fixture: AppBrewFixture,
    scanner: @escaping InventoryService.DiagnosticScanner,
    runner: UpdateCommandRunner,
    registry: InventoryService.RegistryLoader? = nil
) -> (InventoryService, RecordingEnvironmentSource) {
    let environment = ShellEnvironment(
        shellPath: "/bin/zsh",
        pathEntries: [fixture.binDirectory],
        pathJoined: fixture.binDirectory,
        raw: ["PATH": fixture.binDirectory],
        isDegraded: false
    )
    let environmentSource = RecordingEnvironmentSource(
        resolveEnvironment: environment,
        capturedEnvironment: environment
    )
    let service = InventoryService(
        environment: environmentSource.provider,
        registry: registry ?? { try DetectorRegistry.validate(data: retentionBrewRegistry) },
        scanner: scanner,
        updateRunner: runner,
        updateCacheURL: fixture.cacheURL("retention"),
        currentDirectory: fixture.root.path,
        clock: fixedClock()
    )
    return (service, environmentSource)
}

private func makeRetentionRunner(_ fixture: AppBrewFixture) -> RecordingManagerRunner {
    RecordingManagerRunner { _, arguments in
        if arguments == ["--prefix"] {
            return .success(Data("\(fixture.prefix.path)\n".utf8))
        }
        if arguments == ["--cellar"] {
            return .success(Data("\(fixture.cellar)\n".utf8))
        }
        if arguments.first == "info" {
            return .success(Data("""
            {"formulae":[{"name":"codex","full_name":"codex","versions":{"stable":"0.163.0"},"revision":0,"installed":[{"version":"0.162.1"}],"pinned":false,"deprecated":false,"disabled":false,"deprecation_date":null,"deprecation_reason":null,"disable_reason":null}],"casks":[]}
            """.utf8))
        }
        if arguments == ["list", "--pinned"] { return .success(Data()) }
        if arguments.first == "list", arguments.contains("--verbose") {
            let target = fixture.prefix.appendingPathComponent(
                "Cellar/codex/0.162.1/bin/codex"
            )
            return .success(Data("\(target.path)\n".utf8))
        }
        return .success(outdatedJSON([]))
    }
}

@Test func automaticRefreshPolicyUsesSleepInclusiveStaleAgeAndBoundedRetry() {
    var policy = AutomaticLocalRefreshPolicy()
    #expect(policy.isDue(at: .zero))
    let firstAttempt = policy.beginAttempt(at: .zero, isBusy: false)
    #expect(firstAttempt)
    #expect(!policy.canBeginAttempt(at: .seconds(30), isBusy: false))
    policy.finishAttempt()

    #expect(!policy.canBeginAttempt(at: .seconds(59), isBusy: false))
    #expect(policy.canBeginAttempt(at: .seconds(60), isBusy: false))
    #expect(!policy.canBeginAttempt(at: .seconds(60), isBusy: true))
    let retryAttempt = policy.beginAttempt(at: .seconds(60), isBusy: false)
    #expect(retryAttempt)
    policy.finishAttempt()
    policy.recordCaptureBackedScan(at: .seconds(60))

    #expect(!policy.isDue(at: .seconds(959)))
    #expect(policy.isDue(at: .seconds(960)))
    #expect(policy.canBeginAttempt(at: .seconds(960), isBusy: false))
}

@MainActor
@Test func activationRefreshIsStaleCoalescedLocalOnlyAndKeepsCurrentFactsUntilAcceptance() async throws {
    let fixture = try makeAppBrewFixture("retention-activation")
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    try fixture.installKeg(formula: "codex", keg: "0.162.1", version: "0.162.1")

    let scanner = RefreshCountGateScanner(gatedInvocation: 3)
    let runner = makeRetentionRunner(fixture)
    let (service, environmentSource) = makeRetentionService(
        fixture: fixture,
        scanner: scanner.makeScanner(),
        runner: runner
    )
    let clock = MutableMonotonicClock()
    let viewModel = InventoryViewModel(
        service: service,
        monotonicClock: InventoryMonotonicClock(now: { clock.now() })
    )

    await viewModel.launch()
    #expect(scanner.invocationCount == 1)
    #expect(environmentSource.counts.capture == 0)

    // A Check scans on the existing session environment and must not reset capture age.
    clock.advance(.seconds(899))
    await viewModel.checkForUpdates()
    #expect(viewModel.updateAvailableCount == 1)
    let previousSnapshot = try #require(viewModel.snapshot)
    let managerCallsBeforeAutomaticRefresh = runner.invocationCount
    #expect(environmentSource.counts.capture == 0)

    await viewModel.refreshLocalInventoryIfStale()
    #expect(scanner.invocationCount == 2)
    #expect(runner.invocationCount == managerCallsBeforeAutomaticRefresh)

    clock.advance(.seconds(1))
    let automaticRefresh = Task { await viewModel.refreshLocalInventoryIfStale() }
    defer { scanner.releaseGate() }
    try await scanner.waitForInvocation(3)

    #expect(viewModel.phase == .loadingLocal)
    #expect(viewModel.snapshot == previousSnapshot)
    #expect(viewModel.snapshot?.updateAvailableCount == 1)
    #expect(runner.invocationCount == managerCallsBeforeAutomaticRefresh)
    #expect(environmentSource.counts.capture == 1)

    // Simultaneous wake/activation and a same-model reopen do not open a second scan pipeline.
    await viewModel.refreshLocalInventoryIfStale()
    await viewModel.launch()
    #expect(scanner.invocationCount == 3)

    scanner.releaseGate()
    await automaticRefresh.value
    #expect(viewModel.phase == .ready)
    #expect(viewModel.savedInventory == nil)
    #expect(viewModel.snapshot?.updateAvailableCount == 0)
    #expect(viewModel.snapshot?.entries.first?.update == nil)
    #expect(runner.invocationCount == managerCallsBeforeAutomaticRefresh)

    await viewModel.launch()
    await viewModel.refreshLocalInventoryIfStale()
    #expect(scanner.invocationCount == 3)
}

@MainActor
@Test func automaticRefreshCannotInvalidateAPreparedOperation() async throws {
    let fixture = try makeAppBrewFixture("retention-preview-guard")
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    try fixture.installKeg(formula: "codex", keg: "0.162.1", version: "0.162.1")

    let scanner = RefreshCountGateScanner()
    let runner = makeRetentionRunner(fixture)
    let (service, _) = makeRetentionService(
        fixture: fixture,
        scanner: scanner.makeScanner(),
        runner: runner
    )
    let clock = MutableMonotonicClock()
    let viewModel = InventoryViewModel(
        service: service,
        monotonicClock: InventoryMonotonicClock(now: { clock.now() })
    )
    await viewModel.launch()
    await viewModel.checkForUpdates()
    #expect(viewModel.updateAvailableCount == 1)

    await viewModel.prepareSelectedUpdate()
    #expect(viewModel.isUpdateSheetPresented)
    let token = try #require(viewModel.updatePresentationToken)
    let preview = try #require(viewModel.updatePreview)
    let scannerCount = scanner.invocationCount
    let managerCalls = runner.invocationCount

    clock.advance(.seconds(15 * 60))
    await viewModel.refreshLocalInventoryIfStale()

    #expect(scanner.invocationCount == scannerCount)
    #expect(runner.invocationCount == managerCalls)
    #expect(viewModel.updatePresentationToken == token)
    #expect(viewModel.updatePreview == preview)
    #expect(viewModel.isUpdateSheetPresented)
    await viewModel.cancelUpdate(presenting: token)
}

@MainActor
@Test func automaticRefreshDoesNotCompeteWithExplicitOwnershipVerification() async throws {
    let fixture = try makeAppBrewFixture("retention-verification-guard")
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let target = try fixture.installKeg(formula: "codex", keg: "1.0.0", version: "1.0.0")
    let handler: ControlledManagerRunner.Script = { _, arguments in
        if arguments == ["--cellar"] {
            return .success(Data("\(fixture.cellar)\n".utf8))
        }
        if arguments.first == "info" {
            return .success(infoJSON([
                (name: "codex", stable: "1.0.0", revision: 0, installed: ["1.0.0"])
            ]))
        }
        if arguments.first == "list" { return .success(Data("\(target)\n".utf8)) }
        return .failure(.spawnFailure)
    }
    let runner = ControlledManagerRunner(script: handler)
    let scanner = RefreshCountGateScanner()
    let (service, _) = makeRetentionService(
        fixture: fixture,
        scanner: scanner.makeScanner(),
        runner: runner
    )
    let clock = MutableMonotonicClock()
    let viewModel = InventoryViewModel(
        service: service,
        monotonicClock: InventoryMonotonicClock(now: { clock.now() })
    )
    await viewModel.launch()
    clock.advance(.seconds(15 * 60))

    runner.armGate()
    let verification = Task { await viewModel.verifySelectedInstallation() }
    try await runner.waitForGatedCall()
    #expect(viewModel.phase == .verifyingOwnership)
    #expect(viewModel.isBusy)

    await viewModel.refreshLocalInventoryIfStale()
    #expect(scanner.invocationCount == 1)
    #expect(viewModel.phase == .verifyingOwnership)
    await runner.releaseGate()
    await verification.value
    #expect(viewModel.selectedEntry?.ownership != nil)
    #expect(scanner.invocationCount == 1)
}

@MainActor
@Test func failedAndCancelledAutomaticScansKeepFactsAndAllowOnlyBoundedRetry() async throws {
    let failedFixture = try makeAppBrewFixture("retention-failure-cooldown")
    defer { try? FileManager.default.removeItem(at: failedFixture.root) }
    try failedFixture.installKeg(formula: "codex", keg: "1.0.0", version: "1.0.0")
    let scriptedRegistry = ScriptedRegistryLoader(payloads: [retentionBrewRegistry])
    let failureScanner = RefreshCountGateScanner()
    let failureRunner = RecordingManagerRunner(handler: forbiddenManagerHandler())
    let (failureService, _) = makeRetentionService(
        fixture: failedFixture,
        scanner: failureScanner.makeScanner(),
        runner: failureRunner,
        registry: { try scriptedRegistry.load() }
    )
    let failureClock = MutableMonotonicClock()
    let failedModel = InventoryViewModel(
        service: failureService,
        monotonicClock: InventoryMonotonicClock(now: { failureClock.now() })
    )
    await failedModel.launch()
    let oldSnapshot = try #require(failedModel.snapshot)
    failureClock.advance(.seconds(15 * 60))
    await failedModel.refreshLocalInventoryIfStale()
    #expect(failedModel.phase == .failed)
    #expect(failedModel.snapshot?.entries.first?.diagnostic == oldSnapshot.entries.first?.diagnostic)
    #expect(failedModel.snapshot?.entries.first?.update == nil)
    #expect(failedModel.freshnessFailure != nil)
    #expect(scriptedRegistry.attemptCount == 2)

    failureClock.advance(.seconds(59))
    await failedModel.refreshLocalInventoryIfStale()
    #expect(scriptedRegistry.attemptCount == 2)
    failureClock.advance(.seconds(1))
    await failedModel.refreshLocalInventoryIfStale()
    #expect(scriptedRegistry.attemptCount == 3)

    let cancelledFixture = try makeAppBrewFixture("retention-cancellation")
    defer { try? FileManager.default.removeItem(at: cancelledFixture.root) }
    try cancelledFixture.installKeg(formula: "codex", keg: "1.0.0", version: "1.0.0")
    let scanner = RefreshCountGateScanner(gatedInvocation: 2)
    let cancelledRunner = RecordingManagerRunner(handler: forbiddenManagerHandler())
    let (cancelledService, _) = makeRetentionService(
        fixture: cancelledFixture,
        scanner: scanner.makeScanner(),
        runner: cancelledRunner
    )
    let cancellationClock = MutableMonotonicClock()
    let cancelledModel = InventoryViewModel(
        service: cancelledService,
        monotonicClock: InventoryMonotonicClock(now: { cancellationClock.now() })
    )
    await cancelledModel.launch()
    let retainedSnapshot = try #require(cancelledModel.snapshot)
    cancellationClock.advance(.seconds(15 * 60))
    let refresh = Task { await cancelledModel.refreshLocalInventoryIfStale() }
    defer { scanner.releaseGate() }
    try await scanner.waitForInvocation(2)
    refresh.cancel()
    try await awaitMainActorHeartbeat(MainActorHeartbeat())
    #expect(cancelledModel.isBusy)
    scanner.releaseGate()
    await refresh.value
    #expect(!cancelledModel.isBusy)
    #expect(cancelledModel.snapshot?.entries.first?.diagnostic == retainedSnapshot.entries.first?.diagnostic)
    #expect(cancelledModel.snapshot?.entries.first?.ownership == nil)

    cancellationClock.advance(.seconds(59))
    await cancelledModel.refreshLocalInventoryIfStale()
    #expect(scanner.invocationCount == 2)
    cancellationClock.advance(.seconds(1))
    await cancelledModel.refreshLocalInventoryIfStale()
    #expect(scanner.invocationCount == 3)
    #expect(cancelledModel.phase == .ready)
}

private func makeNeutralRetentionRunner(_ fixture: AppBrewFixture) -> RecordingManagerRunner {
    RecordingManagerRunner { _, arguments in
        if arguments == ["--prefix"] {
            return .success(Data("\(fixture.prefix.path)\n".utf8))
        }
        if arguments == ["--cellar"] {
            return .success(Data("\(fixture.cellar)\n".utf8))
        }
        if arguments.first == "info" {
            return .success(Data("""
            {"formulae":[{"name":"codex","full_name":"codex","versions":{"stable":"0.162.1"},"revision":0,"installed":[{"version":"0.162.1"}],"pinned":false,"deprecated":false,"disabled":false,"deprecation_date":null,"deprecation_reason":null,"disable_reason":null}],"casks":[]}
            """.utf8))
        }
        if arguments == ["list", "--pinned"] { return .success(Data()) }
        if arguments.first == "list", arguments.contains("--verbose") {
            let target = fixture.prefix.appendingPathComponent(
                "Cellar/codex/0.162.1/bin/codex"
            )
            return .success(Data("\(target.path)\n".utf8))
        }
        return .success(outdatedJSON([]))
    }
}

@MainActor
@Test func scheduledCheckUsesSharedAdmissionAndPublishesVerifiedUpToDateCompletion() async throws {
    let fixture = try makeAppBrewFixture("retention-scheduled-neutral")
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    try fixture.installKeg(formula: "codex", keg: "0.162.1", version: "0.162.1")
    let scanner = RefreshCountGateScanner()
    let runner = makeNeutralRetentionRunner(fixture)
    let (service, _) = makeRetentionService(
        fixture: fixture,
        scanner: scanner.makeScanner(),
        runner: runner
    )
    let viewModel = InventoryViewModel(service: service)
    await viewModel.launch()

    var admissionCount = 0
    let disposition = await viewModel.checkForUpdatesAutomatically {
        admissionCount += 1
        #expect(viewModel.lastUpdateCheckObservation == nil)
        return true
    }

    #expect(disposition == .completed)
    #expect(admissionCount == 1)
    #expect(runner.invocationCount > 0)
    #expect(viewModel.snapshot?.updateAvailableCount == 0)
    guard let status = viewModel.snapshot?.entries.first?.update?.status else {
        Issue.record("the neutral manager answer should publish a per-tool status")
        return
    }
    if case .upToDate = status {
        // Verified up-to-date is neutral about action, but remains a completed comparison.
    } else {
        Issue.record("expected an up-to-date per-tool result, got \(status)")
    }
    #expect(viewModel.lastUpdateCheckObservation?.outcome == .completed)
    #expect(viewModel.updateCheckStatusText.hasPrefix("Last check:"))

    // The same observable status is updated by an explicit user Check as well.
    await viewModel.checkForUpdates()
    #expect(viewModel.lastUpdateCheckObservation?.outcome == .completed)
    #expect(viewModel.updateCheckStatusText.hasPrefix("Last check:"))
}

@MainActor
@Test func scheduledCheckWithPerToolUnknownStillCompletesTheOverallCheck() async throws {
    let fixture = try makeAppBrewFixture("retention-scheduled-unknown")
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    try fixture.installKeg(formula: "codex", keg: "0.162.1", version: "0.162.1")
    let scanner = RefreshCountGateScanner()
    let runner = RecordingManagerRunner { _, _ in .failure(.spawnFailure) }
    let (service, _) = makeRetentionService(
        fixture: fixture,
        scanner: scanner.makeScanner(),
        runner: runner
    )
    let model = InventoryViewModel(service: service)
    await model.launch()

    let disposition = await model.checkForUpdatesAutomatically { true }

    #expect(disposition == .completed)
    guard let status = model.snapshot?.entries.first?.update?.status else {
        Issue.record("the manager failure should produce a per-tool unknown status")
        return
    }
    if case .unknown = status {
        // The check completed; its tool result remains explicitly unknown.
    } else {
        Issue.record("expected an unknown per-tool result, got \(status)")
    }
    #expect(model.lastUpdateCheckObservation?.outcome == .completed)
}

@MainActor
@Test func scheduledCheckWithAnUnansweredInstalledToolReportsAnIncompleteCheck() async throws {
    let fixture = try makeAppBrewFixture("retention-scheduled-incomplete")
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    try fixture.installKeg(formula: "codex", keg: "0.162.1", version: "0.162.1")
    let scanner = RefreshCountGateScanner()
    let runner = RecordingManagerRunner { _, _ in .failure(.spawnFailure) }
    let (service, _) = makeRetentionService(
        fixture: fixture,
        scanner: scanner.makeScanner(),
        runner: runner
    )
    let model = InventoryViewModel(service: service)
    await model.launch()

    let disposition = await model.checkForUpdatesAutomatically { true }

    #expect(disposition == .completed)
    #expect(model.lastUpdateCheckObservation?.outcome == .completed)
    // The check itself ran to completion, but the installed tool could not be answered. The
    // status line must say so instead of reporting an unqualified success.
    #expect(model.snapshot?.updateAnswerCoverage == UpdateAnswerCoverage.incomplete)
    #expect(model.updateCheckStatusText.hasPrefix("Last check incomplete:"))
}

@MainActor
@Test func aNotInstalledCatalogueEntryIsNotAnUnansweredTool() async throws {
    let fixture = try makeAppBrewFixture("retention-scheduled-not-installed")
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    try fixture.installKeg(formula: "codex", keg: "0.162.1", version: "0.162.1")
    let scanner = RefreshCountGateScanner()
    let runner = makeNeutralRetentionRunner(fixture)
    let (service, _) = makeRetentionService(
        fixture: fixture,
        scanner: scanner.makeScanner(),
        runner: runner,
        registry: { try DetectorRegistry.validate(data: retentionTwoToolRegistry) }
    )
    let model = InventoryViewModel(service: service)
    await model.launch()

    #expect(model.snapshot?.entries.count == 2)
    #expect(model.snapshot?.updateAnswerCoverage == UpdateAnswerCoverage.none)

    let disposition = await model.checkForUpdatesAutomatically { true }

    #expect(disposition == .completed)
    // The absent catalogue entry had no update question at all, so the check that answered the
    // installed tool is complete and must not read as unanswered.
    #expect(model.snapshot?.updateAnswerCoverage == UpdateAnswerCoverage.complete)
    #expect(model.updateCheckStatusText.hasPrefix("Last check:"))
    #expect(!model.updateCheckStatusText.hasPrefix("Last check incomplete"))
}

@MainActor
@Test func lastCheckCoverageBelongsToItsObservationNotToLaterLiveFacts() async throws {
    let fixture = try makeAppBrewFixture("retention-check-coverage-observation")
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    try fixture.installKeg(formula: "codex", keg: "0.162.1", version: "0.162.1")
    let runner = ControlledManagerRunner(script: { _, _ in .failure(.spawnFailure) })
    let (service, _) = makeRetentionService(
        fixture: fixture,
        scanner: RefreshCountGateScanner().makeScanner(),
        runner: runner
    )
    let model = InventoryViewModel(service: service)
    await model.launch()

    #expect(await model.checkForUpdatesAutomatically { true } == .completed)
    let observation = try #require(model.lastUpdateCheckObservation)
    #expect(observation.outcome == .completed)
    #expect(observation.coverage == UpdateAnswerCoverage.incomplete)
    #expect(model.snapshot?.updateAnswerCoverage == UpdateAnswerCoverage.incomplete)
    let incompleteLine = model.updateCheckStatusText
    #expect(incompleteLine.hasPrefix("Last check incomplete:"))

    // A local-only rescan replaces the live facts and, with them, every update answer. The check
    // that produced those answers is still the last check, so its line and its timestamp must
    // survive unchanged even though the live coverage no longer agrees with it.
    await model.rescan()
    #expect(model.snapshot?.updateAnswerCoverage == UpdateAnswerCoverage.none)
    #expect(model.lastUpdateCheckObservation == observation)
    #expect(model.updateCheckStatusText == incompleteLine)

    // A later check cancelled mid-probe publishes no observation either: the previous incomplete
    // line and timestamp stand, while the live coverage stays its own independent fact.
    runner.armGate()
    let cancelledCheck = Task { await model.checkForUpdates() }
    try await runner.waitForGatedCall()
    #expect(model.isUpdateCheckInProgress)
    cancelledCheck.cancel()
    try await awaitMainActorHeartbeat(MainActorHeartbeat())
    await runner.releaseGate()
    await cancelledCheck.value

    #expect(!model.isUpdateCheckInProgress)
    #expect(model.lastUpdateCheckObservation == observation)
    #expect(model.updateCheckStatusText == incompleteLine)
    #expect(model.snapshot?.updateAnswerCoverage == UpdateAnswerCoverage.none)
    #expect(!model.isBusy)
}

@MainActor
@Test func localOnlyRescanKeepsTheLastCheckStatusWithoutClaimingACheckIsActive() async throws {
    let fixture = try makeAppBrewFixture("retention-rescan-check-status")
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    try fixture.installKeg(formula: "codex", keg: "0.162.1", version: "0.162.1")
    let scanner = RefreshCountGateScanner(gatedInvocation: 3)
    let runner = makeNeutralRetentionRunner(fixture)
    let (service, _) = makeRetentionService(
        fixture: fixture,
        scanner: scanner.makeScanner(),
        runner: runner
    )
    let viewModel = InventoryViewModel(service: service)
    await viewModel.launch()
    await viewModel.checkForUpdates()
    let previousCheck = try #require(viewModel.lastUpdateCheckObservation)
    #expect(viewModel.updateCheckStatusText.hasPrefix("Last check:"))

    let rescan = Task { await viewModel.rescan() }
    defer { scanner.releaseGate() }
    try await scanner.waitForInvocation(3)

    #expect(viewModel.phase == .checkingUpdates)
    #expect(!viewModel.isUpdateCheckInProgress)
    #expect(viewModel.lastUpdateCheckObservation == previousCheck)
    #expect(viewModel.updateCheckStatusText.hasPrefix("Last check:"))
    scanner.releaseGate()
    await rescan.value
}

@MainActor
@Test func scheduledCheckDefersBeforeTouchingAReviewedPreview() async throws {
    let fixture = try makeAppBrewFixture("retention-scheduled-preview")
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    try fixture.installKeg(formula: "codex", keg: "0.162.1", version: "0.162.1")
    let scanner = RefreshCountGateScanner()
    let runner = makeRetentionRunner(fixture)
    let (service, _) = makeRetentionService(
        fixture: fixture,
        scanner: scanner.makeScanner(),
        runner: runner
    )
    let viewModel = InventoryViewModel(service: service)
    await viewModel.launch()
    await viewModel.checkForUpdates()
    #expect(viewModel.updateAvailableCount == 1)
    await viewModel.prepareSelectedUpdate()
    let token = try #require(viewModel.updatePresentationToken)
    let preview = try #require(viewModel.updatePreview)
    let managerCalls = runner.invocationCount
    var admissionCount = 0

    let disposition = await viewModel.checkForUpdatesAutomatically {
        admissionCount += 1
        return true
    }

    #expect(disposition == .deferred)
    #expect(admissionCount == 0)
    #expect(runner.invocationCount == managerCalls)
    #expect(viewModel.updatePresentationToken == token)
    #expect(viewModel.updatePreview == preview)
    #expect(viewModel.lastUpdateCheckObservation?.outcome == .completed)
    await viewModel.cancelUpdate(presenting: token)
}

@MainActor
@Test func scheduledCheckDefersWithoutManagerWorkWhileManualCheckOwnsThePipeline() async throws {
    let fixture = try makeAppBrewFixture("retention-scheduled-busy")
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let keg = "0.162.1_1"
    try fixture.installKeg(formula: "codex", keg: keg, version: "0.162.1")
    let runner = ControlledManagerRunner(
        script: healthyManagerHandler(
            cellar: fixture.cellar,
            formula: "codex",
            stable: "0.163.0",
            revision: 1,
            keg: keg
        )
    )
    let scanner = RefreshCountGateScanner()
    let (service, _) = makeRetentionService(
        fixture: fixture,
        scanner: scanner.makeScanner(),
        runner: runner
    )
    let model = InventoryViewModel(service: service)
    await model.launch()
    runner.armGate()
    let manualCheck = Task { await model.checkForUpdates() }
    try await runner.waitForGatedCall()
    let callsWhileManualCheckIsGated = runner.invocations
    var admissionCount = 0

    let disposition = await model.checkForUpdatesAutomatically {
        admissionCount += 1
        return true
    }

    #expect(disposition == .deferred)
    #expect(admissionCount == 0)
    #expect(runner.invocations == callsWhileManualCheckIsGated)
    #expect(model.isUpdateCheckInProgress)
    await runner.releaseGate()
    await manualCheck.value
    #expect(model.lastUpdateCheckObservation?.outcome == .completed)
}

@MainActor
@Test func scheduledCheckFailureIsRecordedButCancellationDoesNotReplaceLastCompletion() async throws {
    let failedFixture = try makeAppBrewFixture("retention-scheduled-failure")
    defer { try? FileManager.default.removeItem(at: failedFixture.root) }
    let scriptedRegistry = ScriptedRegistryLoader(payloads: [retentionBrewRegistry])
    let failureRunner = RecordingManagerRunner(handler: forbiddenManagerHandler())
    let (failureService, _) = makeRetentionService(
        fixture: failedFixture,
        scanner: PathDiagnosticsScanner.scan,
        runner: failureRunner,
        registry: { try scriptedRegistry.load() }
    )
    let failedModel = InventoryViewModel(service: failureService)
    await failedModel.launch()
    let failed = await failedModel.checkForUpdatesAutomatically { true }
    #expect(failed == .failed)
    #expect(failureRunner.invocationCount == 0)
    #expect(failedModel.lastUpdateCheckObservation?.outcome == .failed)
    #expect(failedModel.updateCheckStatusText.hasPrefix("Last check failed:"))

    let cancelledFixture = try makeAppBrewFixture("retention-scheduled-cancel")
    defer { try? FileManager.default.removeItem(at: cancelledFixture.root) }
    let keg = "0.162.1_1"
    try cancelledFixture.installKeg(formula: "codex", keg: keg, version: "0.162.1")
    let runner = ControlledManagerRunner(
        script: healthyManagerHandler(
            cellar: cancelledFixture.cellar,
            formula: "codex",
            stable: "0.162.1",
            revision: 1,
            keg: keg
        )
    )
    let scanner = RefreshCountGateScanner()
    let (service, _) = makeRetentionService(
        fixture: cancelledFixture,
        scanner: scanner.makeScanner(),
        runner: runner
    )
    let model = InventoryViewModel(service: service)
    await model.launch()
    runner.armGate()
    let scheduledCheck = Task {
        await model.checkForUpdatesAutomatically { true }
    }
    try await runner.waitForGatedCall()
    let factsBeforeCancel = try #require(model.snapshot)
    #expect(model.isUpdateCheckInProgress)

    // A manual Check coalesces while the scheduled check owns the same pipeline; it does not
    // cancel or duplicate the scheduled manager query.
    await model.checkForUpdates()
    #expect(runner.invocations == 1)
    #expect(model.isUpdateCheckInProgress)

    scheduledCheck.cancel()
    try await awaitMainActorHeartbeat(MainActorHeartbeat())
    #expect(model.isBusy)
    await runner.releaseGate()
    let cancelledDisposition = await scheduledCheck.value

    #expect(cancelledDisposition == .cancelled)
    #expect(!model.isUpdateCheckInProgress)
    #expect(model.snapshot?.entries.first?.diagnostic == factsBeforeCancel.entries.first?.diagnostic)
    #expect(model.lastUpdateCheckObservation == nil)

    // The user's next explicit Check still runs and supplies the shared last-check status.
    await model.checkForUpdates()
    #expect(runner.invocations > 1)
    #expect(model.lastUpdateCheckObservation?.outcome == .completed)
}

@MainActor
@Test func scheduledCheckRejectedAdmissionDoesNotLeaveTheDeadlineDue() async throws {
    let fixture = try makeAppBrewFixture("retention-scheduled-rejected-admission")
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    try fixture.installKeg(formula: "codex", keg: "0.162.1", version: "0.162.1")
    let runner = makeNeutralRetentionRunner(fixture)
    let (service, _) = makeRetentionService(
        fixture: fixture,
        scanner: RefreshCountGateScanner().makeScanner(),
        runner: runner
    )
    let clock = MutableMonotonicClock()
    let model = InventoryViewModel(
        service: service,
        monotonicClock: InventoryMonotonicClock(now: { clock.now() })
    )
    await model.launch()
    let managerCallsBefore = runner.invocationCount
    var observedDisposition: ScheduledUpdateCheckDisposition?

    let scheduler = PeriodicUpdateScheduler(
        clock: InventoryMonotonicClock(now: { clock.now() }),
        sleeper: { duration in
            try await Task.sleep(for: duration, clock: ContinuousClock())
        },
        attempt: { _ in
            // A refusing callback models the model rejecting the scheduled admission. The model
            // returns .cancelled without touching the pipeline or publishing a last-check fact.
            let disposition = await model.checkForUpdatesAutomatically { false }
            observedDisposition = disposition
            return disposition
        }
    )
    await scheduler.setEnabled(true)
    let dueAt = clock.now() + PeriodicUpdateSchedule.interval
    #expect(scheduler.nextAttemptAt == dueAt)

    clock.advance(PeriodicUpdateSchedule.interval)
    scheduler.checkIfDue()

    let retryAt = clock.now() + PeriodicUpdateSchedule.blockedRetryDelay
    let deadline = Date().addingTimeInterval(5)
    while scheduler.nextAttemptAt != retryAt {
        guard Date() < deadline else {
            Issue.record("a rejected admission left the schedule immediately due")
            break
        }
        try await Task.sleep(nanoseconds: 2_000_000)
    }

    #expect(observedDisposition == .cancelled)
    #expect(scheduler.nextAttemptAt! > clock.now())
    #expect(!scheduler.isAttemptInFlight)
    #expect(runner.invocationCount == managerCallsBefore)
    #expect(model.lastUpdateCheckObservation == nil)

    await scheduler.stopAndJoin()
    #expect(!scheduler.hasWork)
}
