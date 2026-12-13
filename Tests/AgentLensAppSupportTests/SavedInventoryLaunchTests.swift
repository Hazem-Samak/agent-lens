// SavedInventoryLaunchTests — M16-B cache-first display and live-only authority boundary.
//
// All stores, registries, clocks, scanners, and manager runners are injected. These tests never
// touch the personal Agent Lens cache and never launch a real package manager.

import Dispatch
import Foundation
import Testing
@testable import AgentLensCore
@testable import AgentLensAppSupport

private let savedLaunchOldObservation = Date(timeIntervalSince1970: 1_799_000_000)
private let savedLaunchFreshObservation = Date(timeIntervalSince1970: 1_799_000_100)
private let savedLaunchReferenceTime = Date(timeIntervalSince1970: 1_800_000_000)

@MainActor
private func waitForSavedInventory(
    in viewModel: InventoryViewModel,
    namesResolved: Bool = false,
    timeout: TimeInterval = 5
) async throws {
    let deadline = Date().addingTimeInterval(timeout)
    while viewModel.savedInventory == nil || (namesResolved && !viewModel.savedInventoryNamesResolved) {
        guard Date() < deadline else { throw SavedInventoryLaunchTimeout.cacheNotPublished }
        try await Task.sleep(nanoseconds: 2_000_000)
    }
}

private func waitForSavedDocument(
    in store: SavedInventoryStore,
    observedAt: Date,
    timeout: TimeInterval = 5
) async throws -> SavedInventory {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if let value = await store.read(), value.observedAt == observedAt { return value }
        try await Task.sleep(nanoseconds: 5_000_000)
    }
    throw SavedInventoryLaunchTimeout.documentNotReplaced
}

private func savedLaunchService(
    root: URL,
    registryRows: [RegistryRow],
    pathEntries: [String],
    scanner: (any DiagnosticScannerFactory)? = nil,
    runner: RecordingManagerRunner? = nil,
    clock: @escaping @Sendable () -> Date = fixedClock()
) -> InventoryService {
    makeService(
        registryData: registryJSON(registryRows),
        pathEntries: pathEntries,
        cacheURL: root.appendingPathComponent("update-metadata-v1.json"),
        currentDirectory: root.path,
        scanner: scanner,
        runner: runner,
        clock: clock
    )
}

private func savedLaunchStore(_ root: URL) -> SavedInventoryStore {
    SavedInventoryStore(
        fileURL: root.appendingPathComponent("inventory-display-v1.json"),
        referenceTime: { savedLaunchReferenceTime }
    )
}

private func seedSavedInventory(
    in store: SavedInventoryStore,
    from snapshot: InventorySnapshot,
    observedAt: Date = savedLaunchOldObservation
) async throws {
    #expect(await store.write(snapshot: snapshot, observedAt: observedAt))
}

private enum SavedInventoryLaunchTimeout: Error {
    case cacheNotPublished
    case documentNotReplaced
    case writerNeverEntered
    case markerNeverSet
}

private final class RetryOnceRegistry: @unchecked Sendable {
    private let lock = NSLock()
    private let data: Data
    private var attempts = 0

    init(data: Data) { self.data = data }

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
        if attempt == 0 { throw DetectorRegistryError.duplicateId("first-launch") }
        return try DetectorRegistry.validate(data: data)
    }
}

private final class BlockingSavedInventoryWriter: @unchecked Sendable {
    private let lock = NSLock()
    private var entered = false
    private var hasBlocked = false
    private var hasReleased = false
    private let releaseSemaphore = DispatchSemaphore(value: 0)

    func write(_ data: Data, to url: URL) -> Bool {
        lock.lock()
        let shouldBlock = !hasBlocked
        hasBlocked = true
        if shouldBlock { entered = true }
        lock.unlock()

        if shouldBlock { releaseSemaphore.wait() }
        do {
            try data.write(to: url, options: .atomic)
            return true
        } catch {
            return false
        }
    }

    func waitUntilEntered(timeout: TimeInterval = 5) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !hasEntered() {
            guard Date() < deadline else { throw SavedInventoryLaunchTimeout.writerNeverEntered }
            try await Task.sleep(nanoseconds: 2_000_000)
        }
    }

    private func hasEntered() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return entered
    }

    func release() {
        lock.lock()
        let shouldSignal = !hasReleased
        hasReleased = true
        lock.unlock()
        if shouldSignal { releaseSemaphore.signal() }
    }
}

private final class SavedReadReferenceTimeCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var reads = 0

    func referenceTime() -> Date {
        lock.lock()
        reads += 1
        lock.unlock()
        return savedLaunchReferenceTime
    }

    var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return reads
    }
}

@MainActor
@Test func productionStartupPreparationPublishesBeforeLaunchAndLaunchAdoptsOneRead() async throws {
    let root = try appSupportScratchRoot("saved-launch-early-adopt")
    defer { try? FileManager.default.removeItem(at: root) }
    let bin = root.appendingPathComponent("bin", isDirectory: true)
    try writeFixtureExecutable(bin.appendingPathComponent("codex"))
    let rows = [
        RegistryRow(id: "codex-id", displayName: "Current Codex Name", executableName: "codex"),
        RegistryRow(id: "missing-id", displayName: "Missing", executableName: "missing"),
    ]
    let seedSnapshot = try await savedLaunchService(
        root: root, registryRows: rows, pathEntries: [bin.path]
    ).localSnapshot()
    let seedStore = savedLaunchStore(root)
    try await seedSavedInventory(in: seedStore, from: seedSnapshot)

    let referenceTime = SavedReadReferenceTimeCounter()
    let store = SavedInventoryStore(
        fileURL: root.appendingPathComponent("inventory-display-v1.json"),
        referenceTime: { referenceTime.referenceTime() }
    )
    let scanner = GatedScanner()
    let service = savedLaunchService(
        root: root,
        registryRows: rows,
        pathEntries: [bin.path],
        scanner: scanner,
        clock: fixedClock(savedLaunchFreshObservation)
    )
    let viewModel = InventoryViewModel(service: service, savedInventoryStore: store)

    // The production controller invokes this before MainWindow exists. It publishes only the
    // display DTO while the model stays idle and the live scan has not started.
    viewModel.prepareSavedInventoryForStartup()
    try await waitForSavedInventory(in: viewModel, namesResolved: true)
    #expect(viewModel.phase == .idle)
    #expect(viewModel.snapshot == nil)
    #expect(viewModel.savedInventory?.observedAt == savedLaunchOldObservation)
    #expect(viewModel.savedInventoryDisplayNames == ["Current Codex Name"])
    #expect(referenceTime.count == 1)

    let launch = Task { await viewModel.launch() }
    defer { scanner.releaseFirstCall() }
    try await scanner.waitForFirstCall()
    #expect(viewModel.phase == .loadingLocal)
    #expect(viewModel.savedInventory?.observedAt == savedLaunchOldObservation)
    #expect(viewModel.snapshot == nil)

    // A serial store read acts as a queue barrier. Only that barrier read occurs: initial launch
    // adopted the pending/completed startup read rather than enqueuing a second disk read.
    let beforeBarrier = referenceTime.count
    #expect(beforeBarrier == 1)
    let barrier = try #require(await store.read())
    #expect(barrier.observedAt == savedLaunchOldObservation)
    #expect(referenceTime.count == 2)

    scanner.releaseFirstCall()
    await launch.value
    #expect(viewModel.snapshot?.entries.map(\.registryID) == ["codex-id", "missing-id"])
    #expect(viewModel.savedInventory == nil)
    _ = try await waitForSavedDocument(in: store, observedAt: savedLaunchFreshObservation)
}

@MainActor
@Test func earlySavedReadThatReturnsAfterLiveAcceptanceCannotPublishOverIt() async throws {
    let root = try appSupportScratchRoot("saved-launch-early-late")
    defer { try? FileManager.default.removeItem(at: root) }
    let bin = root.appendingPathComponent("bin", isDirectory: true)
    try writeFixtureExecutable(bin.appendingPathComponent("codex"))
    let rows = [RegistryRow(id: "codex-id", displayName: "Codex", executableName: "codex")]
    let seedSnapshot = try await savedLaunchService(
        root: root, registryRows: rows, pathEntries: [bin.path]
    ).localSnapshot()
    let seedStore = savedLaunchStore(root)
    try await seedSavedInventory(in: seedStore, from: seedSnapshot)

    let writerGate = BlockingSavedInventoryWriter()
    defer { writerGate.release() }
    let gatedStore = SavedInventoryStore(
        fileURL: root.appendingPathComponent("inventory-display-v1.json"),
        referenceTime: { savedLaunchReferenceTime },
        atomicWriter: { data, url in writerGate.write(data, to: url) }
    )
    let earlierWrite = Task {
        await gatedStore.write(
            snapshot: seedSnapshot,
            observedAt: savedLaunchOldObservation.addingTimeInterval(10)
        )
    }
    try await writerGate.waitUntilEntered()

    let service = savedLaunchService(
        root: root,
        registryRows: rows,
        pathEntries: [bin.path],
        clock: fixedClock(savedLaunchFreshObservation)
    )
    let viewModel = InventoryViewModel(service: service, savedInventoryStore: gatedStore)
    viewModel.prepareSavedInventoryForStartup()
    #expect(viewModel.savedInventory == nil)

    // The cache read is queued behind the blocked write. A fast live launch can still publish;
    // acceptance retires the read before its old DTO becomes available.
    await viewModel.launch()
    #expect(viewModel.snapshot?.entries.map(\.registryID) == ["codex-id"])
    #expect(viewModel.savedInventory == nil)
    writerGate.release()
    #expect(await earlierWrite.value)

    let finalDocument = try await waitForSavedDocument(in: gatedStore, observedAt: savedLaunchFreshObservation)
    #expect(finalDocument.installedRegistryIDs == ["codex-id"])
    #expect(viewModel.snapshot?.entries.map(\.registryID) == ["codex-id"])
    #expect(viewModel.savedInventory == nil)
}

@MainActor
@Test func savedInventoryLaunchShowsDatedCountsWhileLiveOnlyActionsWaitAndThenReplacesCache() async throws {
    let root = try appSupportScratchRoot("saved-launch-cache-first")
    defer { try? FileManager.default.removeItem(at: root) }
    let bin = root.appendingPathComponent("bin", isDirectory: true)
    try writeFixtureExecutable(bin.appendingPathComponent("codex"))
    let rows = [
        RegistryRow(id: "codex-id", displayName: "Current Codex Name", executableName: "codex"),
        RegistryRow(id: "missing-id", displayName: "Missing", executableName: "missing"),
    ]
    let seedService = savedLaunchService(root: root, registryRows: rows, pathEntries: [bin.path])
    let seedSnapshot = try await seedService.localSnapshot()
    let store = savedLaunchStore(root)
    try await seedSavedInventory(in: store, from: seedSnapshot)

    let scanner = GatedScanner()
    let runner = RecordingManagerRunner(handler: forbiddenManagerHandler())
    let service = savedLaunchService(
        root: root,
        registryRows: rows,
        pathEntries: [bin.path],
        scanner: scanner,
        runner: runner,
        clock: fixedClock(savedLaunchFreshObservation)
    )
    let viewModel = InventoryViewModel(service: service, savedInventoryStore: store)
    let launch = Task { await viewModel.launch() }
    defer { scanner.releaseFirstCall() }
    try await scanner.waitForFirstCall()
    try await waitForSavedInventory(in: viewModel, namesResolved: true)

    #expect(viewModel.phase == .loadingLocal)
    #expect(viewModel.snapshot == nil)
    #expect(viewModel.entries.isEmpty)
    #expect(viewModel.savedInventory?.observedAt == savedLaunchOldObservation)
    #expect(viewModel.savedInventory?.knownToolCount == 2)
    #expect(viewModel.savedInventory?.installedToolCount == 1)
    #expect(viewModel.savedInventory?.installedRegistryIDs == ["codex-id"])
    #expect(viewModel.savedInventoryDisplayNames == ["Current Codex Name"])
    #expect(viewModel.selectedEntry == nil)
    #expect(viewModel.selectedRegistryID == nil)

    // Saved IDs never enter the live selection or action boundary before the scan publishes.
    viewModel.select(registryID: "codex-id")
    await viewModel.verifySelectedInstallation()
    await viewModel.prepareSelectedUpdate()
    await viewModel.prepareSelectedUninstall()
    viewModel.showPathEvidence(registryID: "codex-id")
    #expect(viewModel.selectedRegistryID == nil)
    #expect(viewModel.selectedEntry == nil)
    #expect(viewModel.detailPane == .tool)
    #expect(viewModel.phase == .loadingLocal)
    #expect(runner.invocationCount == 0)

    // A repeated launch joins no second scan and leaves the active launch untouched.
    await viewModel.launch()
    #expect(scanner.invocationCount == 1)

    scanner.releaseFirstCall()
    await launch.value
    #expect(viewModel.phase == .ready)
    #expect(viewModel.snapshot?.entries.map(\.registryID) == ["codex-id", "missing-id"])
    #expect(viewModel.savedInventory == nil)
    #expect(viewModel.savedInventoryDisplayNames.isEmpty)
    #expect(runner.invocationCount == 0)

    let replaced = try await waitForSavedDocument(in: store, observedAt: savedLaunchFreshObservation)
    #expect(replaced.knownToolCount == 2)
    #expect(replaced.installedToolCount == 1)
    #expect(replaced.installedRegistryIDs == ["codex-id"])
}

@MainActor
@Test func savedToolWithChangedIdentityAndMissingCurrentPathNeverBecomesLive() async throws {
    let root = try appSupportScratchRoot("saved-launch-changed-identity")
    defer { try? FileManager.default.removeItem(at: root) }
    let bin = root.appendingPathComponent("bin", isDirectory: true)
    try writeFixtureExecutable(bin.appendingPathComponent("codex"))
    let oldRows = [RegistryRow(id: "old-codex", displayName: "Old Codex", executableName: "codex")]
    let oldSnapshot = try await savedLaunchService(
        root: root, registryRows: oldRows, pathEntries: [bin.path]
    ).localSnapshot()
    let store = savedLaunchStore(root)
    try await seedSavedInventory(in: store, from: oldSnapshot)

    let currentRows = [RegistryRow(id: "renamed-codex", displayName: "Renamed Codex", executableName: "codex-v2")]
    let scanner = GatedScanner()
    let service = savedLaunchService(
        root: root,
        registryRows: currentRows,
        pathEntries: [bin.path],
        scanner: scanner,
        clock: fixedClock(savedLaunchFreshObservation)
    )
    let viewModel = InventoryViewModel(service: service, savedInventoryStore: store)
    let launch = Task { await viewModel.launch() }
    defer { scanner.releaseFirstCall() }
    try await scanner.waitForFirstCall()
    try await waitForSavedInventory(in: viewModel, namesResolved: true)

    #expect(viewModel.savedInventory?.installedToolCount == 1)
    #expect(viewModel.savedInventoryDisplayNames.isEmpty)
    #expect(viewModel.snapshot == nil)
    #expect(viewModel.entries.isEmpty)
    #expect(viewModel.selectedEntry == nil)

    scanner.releaseFirstCall()
    await launch.value
    #expect(viewModel.snapshot?.entries.map(\.registryID) == ["renamed-codex"])
    #expect(viewModel.snapshot?.entries.first?.installState == .notInstalled)
    #expect(viewModel.savedInventory == nil)
    let replaced = try await waitForSavedDocument(in: store, observedAt: savedLaunchFreshObservation)
    #expect(replaced.installedToolCount == 0)
    #expect(replaced.installedRegistryIDs.isEmpty)
}

@MainActor
@Test func cancelledCachedLaunchKeepsSavedObservationWithoutWritingALiveTimestamp() async throws {
    let root = try appSupportScratchRoot("saved-launch-cancelled")
    defer { try? FileManager.default.removeItem(at: root) }
    let bin = root.appendingPathComponent("bin", isDirectory: true)
    try writeFixtureExecutable(bin.appendingPathComponent("codex"))
    let rows = [RegistryRow(id: "codex-id", displayName: "Codex", executableName: "codex")]
    let seedSnapshot = try await savedLaunchService(
        root: root, registryRows: rows, pathEntries: [bin.path]
    ).localSnapshot()
    let store = savedLaunchStore(root)
    try await seedSavedInventory(in: store, from: seedSnapshot)

    let scanner = GatedScanner()
    let service = savedLaunchService(
        root: root,
        registryRows: rows,
        pathEntries: [bin.path],
        scanner: scanner,
        clock: fixedClock(savedLaunchFreshObservation)
    )
    let viewModel = InventoryViewModel(service: service, savedInventoryStore: store)
    let launch = Task { await viewModel.launch() }
    defer { scanner.releaseFirstCall() }
    try await scanner.waitForFirstCall()
    try await waitForSavedInventory(in: viewModel, namesResolved: true)
    #expect(viewModel.savedInventory?.observedAt == savedLaunchOldObservation)
    #expect(viewModel.snapshot == nil)

    // Cancellation owns the still-gated scan; the saved display remains useful after cleanup.
    launch.cancel()
    try await awaitMainActorHeartbeat(MainActorHeartbeat())
    #expect(viewModel.isBusy)
    scanner.releaseFirstCall()
    await launch.value

    #expect(!viewModel.isBusy)
    #expect(viewModel.phase == .idle)
    #expect(viewModel.snapshot == nil)
    #expect(viewModel.savedInventory?.observedAt == savedLaunchOldObservation)
    #expect(viewModel.savedInventoryDisplayNames == ["Codex"])
    let unchanged = try #require(await store.read())
    #expect(unchanged.observedAt == savedLaunchOldObservation)
}

@MainActor
@Test func rejectedCacheDoesNotDelayTheLiveLaunch() async throws {
    let root = try appSupportScratchRoot("saved-launch-invalid-cache")
    defer { try? FileManager.default.removeItem(at: root) }
    let bin = root.appendingPathComponent("bin", isDirectory: true)
    try writeFixtureExecutable(bin.appendingPathComponent("codex"))
    let rows = [RegistryRow(id: "codex-id", displayName: "Codex", executableName: "codex")]
    let store = savedLaunchStore(root)
    try Data("{malformed".utf8).write(to: root.appendingPathComponent("inventory-display-v1.json"))

    let scanner = GatedScanner()
    let service = savedLaunchService(
        root: root,
        registryRows: rows,
        pathEntries: [bin.path],
        scanner: scanner,
        clock: fixedClock(savedLaunchFreshObservation)
    )
    let viewModel = InventoryViewModel(service: service, savedInventoryStore: store)
    let launch = Task { await viewModel.launch() }
    defer { scanner.releaseFirstCall() }
    try await scanner.waitForFirstCall()

    #expect(viewModel.phase == .loadingLocal)
    #expect(viewModel.snapshot == nil)
    #expect(viewModel.savedInventory == nil)
    scanner.releaseFirstCall()
    await launch.value

    #expect(viewModel.phase == .ready)
    #expect(viewModel.snapshot?.entries.map(\.registryID) == ["codex-id"])
    #expect(viewModel.savedInventory == nil)
    let repaired = try await waitForSavedDocument(in: store, observedAt: savedLaunchFreshObservation)
    #expect(repaired.installedToolCount == 1)
}

@MainActor
@Test func savedSummarySurvivesScanFailureAndExplicitRetryReplacesIt() async throws {
    let root = try appSupportScratchRoot("saved-launch-failure-retry")
    defer { try? FileManager.default.removeItem(at: root) }
    let bin = root.appendingPathComponent("bin", isDirectory: true)
    try writeFixtureExecutable(bin.appendingPathComponent("codex"))
    let store = savedLaunchStore(root)
    try await seedSavedInventory(
        in: store,
        from: InventorySnapshot(entries: [], isDegradedEnvironment: false)
    )

    let rows = [RegistryRow(id: "codex-id", displayName: "Codex", executableName: "codex")]
    let retryRegistry = RetryOnceRegistry(data: registryJSON(rows))
    let environment = ShellEnvironment(
        shellPath: "/bin/zsh",
        pathEntries: [bin.path],
        pathJoined: bin.path,
        raw: ["PATH": bin.path],
        isDegraded: false
    )
    let runner = RecordingManagerRunner(handler: forbiddenManagerHandler())
    let service = InventoryService(
        environment: RecordingEnvironmentSource(resolveEnvironment: environment).provider,
        registry: { try retryRegistry.load() },
        updateRunner: runner,
        updateCacheURL: root.appendingPathComponent("update-metadata-v1.json"),
        currentDirectory: root.path,
        clock: fixedClock(savedLaunchFreshObservation)
    )
    let viewModel = InventoryViewModel(service: service, savedInventoryStore: store)

    await viewModel.launch()
    try await waitForSavedInventory(in: viewModel, namesResolved: true)
    #expect(viewModel.phase == .failed)
    #expect(viewModel.freshnessFailure?.registryError == .duplicateId("first-launch"))
    #expect(viewModel.snapshot == nil)
    #expect(viewModel.savedInventory?.observedAt == savedLaunchOldObservation)
    #expect(viewModel.savedInventory?.knownToolCount == 0)

    await viewModel.rescan()
    #expect(retryRegistry.attemptCount == 2)
    #expect(viewModel.phase == .ready)
    #expect(viewModel.snapshot?.entries.map(\.registryID) == ["codex-id"])
    #expect(viewModel.savedInventory == nil)
    #expect(runner.invocationCount == 0)
    let replaced = try await waitForSavedDocument(in: store, observedAt: savedLaunchFreshObservation)
    #expect(replaced.knownToolCount == 1)
}

@MainActor
@Test func lateSavedReadCannotReplaceALiveSnapshot() async throws {
    let root = try appSupportScratchRoot("saved-launch-late-read")
    defer { try? FileManager.default.removeItem(at: root) }
    let bin = root.appendingPathComponent("bin", isDirectory: true)
    try writeFixtureExecutable(bin.appendingPathComponent("codex"))
    let rows = [RegistryRow(id: "codex-id", displayName: "Codex", executableName: "codex")]
    let seedSnapshot = try await savedLaunchService(
        root: root, registryRows: rows, pathEntries: [bin.path]
    ).localSnapshot()
    let seedStore = savedLaunchStore(root)
    try await seedSavedInventory(in: seedStore, from: seedSnapshot)

    let writerGate = BlockingSavedInventoryWriter()
    let fileURL = root.appendingPathComponent("inventory-display-v1.json")
    let gatedStore = SavedInventoryStore(
        fileURL: fileURL,
        referenceTime: { savedLaunchReferenceTime },
        atomicWriter: { data, url in writerGate.write(data, to: url) }
    )
    let earlierWrite = Task {
        await gatedStore.write(snapshot: seedSnapshot, observedAt: savedLaunchOldObservation.addingTimeInterval(10))
    }
    try await writerGate.waitUntilEntered()

    let scanner = GatedScanner()
    let service = savedLaunchService(
        root: root,
        registryRows: rows,
        pathEntries: [bin.path],
        scanner: scanner,
        clock: fixedClock(savedLaunchFreshObservation)
    )
    let viewModel = InventoryViewModel(service: service, savedInventoryStore: gatedStore)
    let launch = Task { await viewModel.launch() }
    defer {
        scanner.releaseFirstCall()
        writerGate.release()
    }
    try await scanner.waitForFirstCall()
    #expect(viewModel.savedInventory == nil) // The store's serial read is still behind its gated write.

    scanner.releaseFirstCall()
    await launch.value
    #expect(viewModel.snapshot?.entries.map(\.registryID) == ["codex-id"])
    #expect(viewModel.savedInventory == nil)
    writerGate.release()
    #expect(await earlierWrite.value)

    let finalDocument = try await waitForSavedDocument(in: gatedStore, observedAt: savedLaunchFreshObservation)
    #expect(finalDocument.installedRegistryIDs == ["codex-id"])
    #expect(viewModel.snapshot?.entries.map(\.registryID) == ["codex-id"])
    #expect(viewModel.savedInventory == nil)
}

/// One bit a test task records, so whether that task has started (or returned) is observable
/// without polling the model itself.
private final class LaunchProgressMarker: @unchecked Sendable {
    private let lock = NSLock()
    private var marked = false

    func mark() {
        lock.lock()
        marked = true
        lock.unlock()
    }

    var isMarked: Bool {
        lock.lock()
        defer { lock.unlock() }
        return marked
    }
}

private func waitForMarker(
    _ marker: LaunchProgressMarker,
    timeout: TimeInterval = 5
) async throws {
    let deadline = Date().addingTimeInterval(timeout)
    while !marker.isMarked {
        guard Date() < deadline else { throw SavedInventoryLaunchTimeout.markerNeverSet }
        try await Task.sleep(nanoseconds: 2_000_000)
    }
}

@MainActor
@Test func reopenWhileACancelledStartupDrainsWaitsThenRunsOneLiveScan() async throws {
    let root = try appSupportScratchRoot("saved-launch-cancelled-reopen")
    defer { try? FileManager.default.removeItem(at: root) }
    let bin = root.appendingPathComponent("bin", isDirectory: true)
    try writeFixtureExecutable(bin.appendingPathComponent("codex"))
    let rows = [RegistryRow(id: "codex-id", displayName: "Codex", executableName: "codex")]
    let seedSnapshot = try await savedLaunchService(
        root: root, registryRows: rows, pathEntries: [bin.path]
    ).localSnapshot()
    let store = savedLaunchStore(root)
    try await seedSavedInventory(in: store, from: seedSnapshot)

    let scanner = GatedScanner()
    let service = savedLaunchService(
        root: root,
        registryRows: rows,
        pathEntries: [bin.path],
        scanner: scanner,
        clock: fixedClock(savedLaunchFreshObservation)
    )
    let viewModel = InventoryViewModel(service: service, savedInventoryStore: store)
    let launch = Task { await viewModel.launch() }
    defer { scanner.releaseFirstCall() }
    try await scanner.waitForFirstCall()
    try await waitForSavedInventory(in: viewModel, namesResolved: true)

    // A status-enabled window closes during the initial scan: its SwiftUI `.task` is cancelled
    // while the bounded tool scan is still draining.
    launch.cancel()
    try await awaitMainActorHeartbeat(MainActorHeartbeat())
    #expect(viewModel.isBusy)
    #expect(viewModel.phase == .loadingLocal)
    #expect(scanner.invocationCount == 1)

    // The quick reopen is still interested in the initial inventory. It must wait for the previous
    // owner's cleanup instead of returning half-launched, and it must not start a second live scan
    // behind the draining one.
    let reopenStarted = LaunchProgressMarker()
    let reopenReturned = LaunchProgressMarker()
    let reopen = Task {
        reopenStarted.mark()
        await viewModel.launch()
        reopenReturned.mark()
    }
    try await waitForMarker(reopenStarted)
    try await awaitMainActorHeartbeat(MainActorHeartbeat())
    #expect(!reopenReturned.isMarked)
    #expect(scanner.invocationCount == 1)
    #expect(viewModel.isBusy)

    // Releasing the abandoned scan lets the old owner settle idle; the waiting reopen then runs
    // exactly one initial scan of its own and publishes those facts.
    scanner.releaseFirstCall()
    await launch.value
    await reopen.value

    #expect(reopenReturned.isMarked)
    #expect(scanner.invocationCount == 2)
    #expect(viewModel.phase == .ready)
    #expect(viewModel.snapshot?.entries.map(\.registryID) == ["codex-id"])
    #expect(viewModel.savedInventory == nil)
    #expect(!viewModel.isBusy)
    _ = try await waitForSavedDocument(in: store, observedAt: savedLaunchFreshObservation)
}

@MainActor
@Test func reopenCancelledWhileWaitingForTheDrainingStartupStartsNoScan() async throws {
    let root = try appSupportScratchRoot("saved-launch-cancelled-reopen-cancel")
    defer { try? FileManager.default.removeItem(at: root) }
    let bin = root.appendingPathComponent("bin", isDirectory: true)
    try writeFixtureExecutable(bin.appendingPathComponent("codex"))
    let rows = [RegistryRow(id: "codex-id", displayName: "Codex", executableName: "codex")]
    let seedSnapshot = try await savedLaunchService(
        root: root, registryRows: rows, pathEntries: [bin.path]
    ).localSnapshot()
    let store = savedLaunchStore(root)
    try await seedSavedInventory(in: store, from: seedSnapshot)

    let scanner = GatedScanner()
    let service = savedLaunchService(
        root: root,
        registryRows: rows,
        pathEntries: [bin.path],
        scanner: scanner,
        clock: fixedClock(savedLaunchFreshObservation)
    )
    let viewModel = InventoryViewModel(service: service, savedInventoryStore: store)
    let launch = Task { await viewModel.launch() }
    defer { scanner.releaseFirstCall() }
    try await scanner.waitForFirstCall()
    try await waitForSavedInventory(in: viewModel, namesResolved: true)
    launch.cancel()
    try await awaitMainActorHeartbeat(MainActorHeartbeat())
    #expect(viewModel.isBusy)

    // The reopened window is closed again before the previous owner settles, so its own `.task` is
    // cancelled too. It still waits for the drain, then starts nothing.
    let reopenStarted = LaunchProgressMarker()
    let reopen = Task {
        reopenStarted.mark()
        await viewModel.launch()
    }
    try await waitForMarker(reopenStarted)
    try await awaitMainActorHeartbeat(MainActorHeartbeat())
    reopen.cancel()
    try await awaitMainActorHeartbeat(MainActorHeartbeat())

    scanner.releaseFirstCall()
    await launch.value
    await reopen.value

    // The abandoned startup settled fact-free and no cancelled reopen started a scan of its own.
    #expect(scanner.invocationCount == 1)
    #expect(viewModel.phase == .idle)
    #expect(viewModel.snapshot == nil)
    #expect(viewModel.savedInventory?.observedAt == savedLaunchOldObservation)
    #expect(viewModel.savedInventoryDisplayNames == ["Codex"])
    #expect(!viewModel.isBusy)
    let unchanged = try #require(await store.read())
    #expect(unchanged.observedAt == savedLaunchOldObservation)
}
