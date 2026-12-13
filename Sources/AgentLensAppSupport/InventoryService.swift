// InventoryService — the typed app boundary between AgentLensCore and the SwiftUI window.
// Implements M7 brief §"Proposed architecture and state contract".
//
// The service owns the M0–M6 machinery the window must not re-implement: the validated detector
// registry (D-010/D-017), the session login-shell environment (D-005), the M5 PATH diagnostic, and
// the M6 update coordinator with its cache policy. It produces immutable `InventorySnapshot` values
// and never presentation text: the GUI does not launch the CLI or parse its renderer.
//
// Association rule: every snapshot entry keeps the definition that produced it, so the stable
// registry ID travels with the M5 diagnostic and the M6 update result. Nothing is associated by
// display name, executable basename, or completion order, and nothing is zipped after filtering.
//
// Blocking work: `PathDiagnosticsScanner.scan` performs real filesystem stats and a bounded
// `--version` query, so scans run on a utility queue behind a checked continuation — never on an
// inherited main-actor task. Cancellation is checked between bounded per-tool scans, and a scan
// that is cancelled publishes nothing.
//
// Environment: every process receives `ShellEnvironment.raw` from the session provider. Nothing in
// this file reads `ProcessInfo` PATH or `$SHELL`, and no environment value is logged or persisted.

import AgentLensCore
import Dispatch
import Foundation

public struct UpdateExecutionResult: Sendable {
    public let outcome: OperationOutcome
    public let snapshot: InventorySnapshot?

    public init(outcome: OperationOutcome, snapshot: InventorySnapshot?) {
        self.outcome = outcome
        self.snapshot = snapshot
    }
}

public struct UninstallExecutionResult: Sendable {
    public let outcome: NpmUninstallOutcome
    public let snapshot: InventorySnapshot?

    public init(outcome: NpmUninstallOutcome, snapshot: InventorySnapshot?) {
        self.outcome = outcome
        self.snapshot = snapshot
    }
}

private final class OperationSnapshotBox: @unchecked Sendable {
    private let lock = NSLock()
    private var snapshot: InventorySnapshot?
    func store(_ value: InventorySnapshot) { lock.lock(); snapshot = value; lock.unlock() }
    func take() -> InventorySnapshot? { lock.lock(); defer { lock.unlock() }; let value = snapshot; snapshot = nil; return value }
}

public struct InventoryService: Sendable {

    /// The registry loader seam. Production is Core's bundled-resource loader; tests validate
    /// synthetic JSON through Core's own validator, so no test depends on the resource.
    public typealias RegistryLoader = @Sendable () throws -> [DetectorDefinition]

    /// The M5 diagnostic scanner seam. Production is `PathDiagnosticsScanner.scan`.
    public typealias DiagnosticScanner =
        @Sendable (ToolDetector, ShellEnvironment, String) -> ToolPathDiagnostic

    /// The app-session environment (D-005).
    public let environment: SessionEnvironmentProvider

    public let registry: RegistryLoader
    public let scanner: DiagnosticScanner
    public let updateRunner: UpdateCommandRunner

    /// Operation-specific process and mutation-gate seams. Production uses the process-wide gate;
    /// tests and the controlled native host inject independent values.
    public let operationRunner: OperationCommandRunner
    public let operationGate: OperationExecutionGate
    public let operationRootBaseURL: URL?

    /// The M6 metadata cache location. Injected so tests never touch the real app cache.
    public let updateCacheURL: URL

    /// The M10-B npm scratch base. `nil` (production) makes the npm probe use Foundation's
    /// `temporaryDirectory`; tests and the controlled native host inject an owned root so no real
    /// cache/log/install path is ever touched.
    public let npmScratchBaseURL: URL?

    /// The working directory relative PATH entries resolve against, fixed for the app session.
    public let currentDirectory: String

    public let clock: @Sendable () -> Date

    public init(
        environment: SessionEnvironmentProvider,
        registry: @escaping RegistryLoader = { try DetectorRegistry.loadDefault() },
        scanner: @escaping DiagnosticScanner = { detector, environment, currentDirectory in
            PathDiagnosticsScanner.scan(
                detector: detector,
                environment: environment,
                currentDirectory: currentDirectory
            )
        },
        updateRunner: UpdateCommandRunner = ProcessUpdateCommandRunner(),
        operationRunner: OperationCommandRunner = ProcessOperationCommandRunner(),
        operationGate: OperationExecutionGate = OperationExecutionGate.shared,
        operationRootBaseURL: URL? = nil,
        updateCacheURL: URL,
        npmScratchBaseURL: URL? = nil,
        currentDirectory: String = FileManager.default.currentDirectoryPath,
        clock: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.environment = environment
        self.registry = registry
        self.scanner = scanner
        self.updateRunner = updateRunner
        self.operationRunner = operationRunner
        self.operationGate = operationGate
        self.operationRootBaseURL = operationRootBaseURL ?? npmScratchBaseURL
        self.updateCacheURL = updateCacheURL
        self.npmScratchBaseURL = npmScratchBaseURL
        self.currentDirectory = currentDirectory
        self.clock = clock
    }

    // MARK: Local inventory

    /// The complete local inventory, using the current session environment.
    public func localSnapshot() async throws -> InventorySnapshot {
        let environment = await environment.sessionEnvironment()
        return try await Self.scanAll(
            environment: environment,
            registry: registry,
            scanner: scanner,
            currentDirectory: currentDirectory
        )
    }

    /// Explicit rescan: a fresh login-shell capture, then a fresh local inventory from it.
    public func refreshedLocalSnapshot() async throws -> InventorySnapshot {
        let environment = await environment.rescanEnvironment()
        return try await Self.scanAll(
            environment: environment,
            registry: registry,
            scanner: scanner,
            currentDirectory: currentDirectory
        )
    }

    /// Resolves display names for saved registry IDs without capturing the login-shell environment
    /// or scanning tools. Registry loading/validation runs on the utility queue; missing IDs and a
    /// registry load failure produce fewer names, while the caller retains the saved counts.
    public func displayNames(forRegistryIDs registryIDs: [String]) async -> [String] {
        guard !registryIDs.isEmpty else { return [] }
        let registry = self.registry
        return await Self.offUtilityQueue {
            guard let definitions = try? registry() else { return [] }
            return registryIDs.compactMap { registryID in
                definitions.first { $0.id == registryID }?.displayName
            }
        }
    }

    /// Scans every registry definition in registry order, off the caller's executor.
    ///
    /// The registry is validated and the definitions are frozen BEFORE any scan, so a definition can
    /// never be paired with another tool's diagnostic and the registry ID travels with its own
    /// facts. Every definition is scanned, including ones that will be filtered out of the UI;
    /// missing tools stay in the snapshot as typed `notInstalled` facts.
    ///
    /// Caller cancellation arrives as a Swift task, but the scan body runs inside a GCD utility
    /// closure that carries no Swift task context, so `Task.isCancelled` read there would always be
    /// false. The boundary therefore converts the caller's cancellation into an explicit signal:
    /// the handler records it in a thread-safe flag that the offloaded loop re-reads before each
    /// bounded tool scan and before computing a result. Cancellation thus takes effect at the next
    /// scan boundary, the in-flight bounded scan is awaited to completion on the same utility queue
    /// (its process work never overlaps the next pipeline), and the call then throws
    /// `CancellationError` instead of returning a partial snapshot.
    private static func scanAll(
        environment: ShellEnvironment,
        registry: RegistryLoader,
        scanner: @escaping DiagnosticScanner,
        currentDirectory: String
    ) async throws -> InventorySnapshot {
        let definitions = try registry()
        let currentDirectory = currentDirectory
        // An already-cancelled caller performs no tool scan at all. This is the caller's task, so
        // `Task.isCancelled` is authoritative here — unlike inside the offloaded closure below.
        if Task.isCancelled { throw CancellationError() }
        let cancellation = ScanCancellationFlag()
        let scanned = await withTaskCancellationHandler {
            await offUtilityQueue { () -> [ToolPathDiagnostic]? in
                var diagnostics: [ToolPathDiagnostic] = []
                diagnostics.reserveCapacity(definitions.count)
                for definition in definitions {
                    if cancellation.isCancelled { break }
                    diagnostics.append(
                        scanner(definition.makeDetector(), environment, currentDirectory)
                    )
                }
                guard !cancellation.isCancelled else { return nil }
                return diagnostics
            }
        } onCancel: {
            cancellation.cancel()
        }
        guard let scanned else {
            throw CancellationError()
        }
        let entries = zip(definitions, scanned).map { definition, diagnostic in
            InventoryEntry(
                definition: definition,
                diagnostic: diagnostic,
                update: nil,
                ownership: nil
            )
        }
        return InventorySnapshot(
            entries: entries,
            isDegradedEnvironment: environment.isDegraded
        )
    }

    // MARK: Updates

    /// Runs the M6 update probe for one published local snapshot and returns the same entries with
    /// typed update outcomes attached by registry ID.
    ///
    /// The local snapshot is never rebuilt here: callers publish local facts first and hand the
    /// already-published snapshot in, so an update outcome can only be attached to the exact facts
    /// it was computed from. The probe reads the SESSION environment, so a caller that wants a fresh
    /// environment calls `refreshedLocalSnapshot()` first and then probes — Check and Refresh both
    /// reuse the session environment rather than resolving a new one (M7 brief).
    ///
    /// `localOnly` and `offline` keep M6's zero-manager/zero-cache guarantee.
    public func applyingUpdates(
        to snapshot: InventorySnapshot,
        mode: UpdateProbeMode
    ) async -> InventorySnapshot {
        let probeEnvironment = await environment.sessionEnvironment()
        // Production nil intentionally reaches the probe's Foundation `temporaryDirectory`
        // fallback (M10-B B04). A captured login-shell TMPDIR is used only by the explicit
        // operation paths, which compute and validate their own owned root before any launch.
        let scratchBase = npmScratchBaseURL
        let subjects = snapshot.entries.map { entry in
            UpdateProbeSubject(
                definition: entry.definition,
                diagnostic: entry.diagnostic
            )
        }
        let results = await UpdateProbeCoordinator.run(
            subjects: subjects,
            environment: probeEnvironment,
            mode: mode,
            runner: updateRunner,
            cacheURL: updateCacheURL,
            currentDirectory: currentDirectory,
            now: clock,
            npmScratchBaseURL: scratchBase
        )
        let resultByRegistryID = Dictionary(
            results.map { ($0.registryID, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let entries = snapshot.entries.map { entry in
            InventoryEntry(
                definition: entry.definition,
                diagnostic: entry.diagnostic,
                update: resultByRegistryID[entry.registryID],
                ownership: entry.ownership
            )
        }
        return InventorySnapshot(
            entries: entries,
            isDegradedEnvironment: snapshot.isDegradedEnvironment
        )
    }

    /// Clear exactly the four owned cache documents through Core's stage-admitted operation. This
    /// never scans, queries or mutates a tool.
    public func clearCachedMetadata() async -> PyPICacheClearReport {
        await UpdateProbeCoordinator.clearCachedMetadata(
            cacheURL: updateCacheURL,
            now: clock
        )
    }

    // MARK: Ownership

    /// Explicit, read-only ownership verification for one published entry. The verification uses
    /// the session environment, the existing injected runner, the fixed session working directory
    /// and the service clock, exactly as the rest of the app boundary does. It never scans tools,
    /// consults the update cache, or runs an update batch.
    ///
    /// The Core verifier runs in a detached utility task so its filesystem stats and bounded
    /// manager processes never occupy the main actor. Cancelling the caller cancels that task and
    /// then awaits it, so bounded in-flight cleanup finishes before this call returns. Core maps
    /// cancellation to a neutral `.cancelled` result; it never publishes a late verified value.
    public func verifyingOwnership(of entry: InventoryEntry) async -> InstallationOwnershipResult {
        let definition = entry.definition
        let diagnostic = entry.diagnostic
        let environment = await environment.sessionEnvironment()
        let runner = updateRunner
        let currentDirectory = currentDirectory
        let clock = clock
        let task = Task.detached(priority: .utility) {
            await InstallationOwnershipVerifier.verify(
                definition: definition,
                diagnostic: diagnostic,
                environment: environment,
                runner: runner,
                currentDirectory: currentDirectory,
                now: clock
            )
        }
        return await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    // MARK: Update operation

    /// Freshly prepares one selected npm update. The service resolves the session environment
    /// once and runs the blocking inventory/ownership work off the caller's executor.
    public func prepareUpdate(for entry: InventoryEntry) async -> NpmUpdatePrepareResult {
        guard case .updateAvailable = entry.updateStatus,
              entry.update?.npmPackage != nil
        else { return .unavailable(.notUpdateAvailable) }
        guard let clickedPair = entry.diagnostic.observedSelectionPair else {
            return .unavailable(.noVerifiedSelection)
        }
        let environment = await environment.sessionEnvironment()
        let registry = self.registry
        let scanner = self.scanner
        let runner = updateRunner
        let currentDirectory = currentDirectory
        let rootBase = operationRootBaseURL
        let registryID = entry.registryID
        let task = Task.detached(priority: .utility) {
            // C01.2: a fresh local inventory from the already-captured session environment must
            // still identify the exact clicked registry entry and canonical target. A changed
            // selection refuses; it never silently retargets the fresh winner.
            let fresh: InventorySnapshot
            do {
                fresh = try await Self.scanAll(
                    environment: environment,
                    registry: registry,
                    scanner: scanner,
                    currentDirectory: currentDirectory
                )
            } catch {
                return NpmUpdatePrepareResult.unavailable(
                    Task.isCancelled ? .cancelled : .probeFailed
                )
            }
            guard !Task.isCancelled else { return .unavailable(.cancelled) }
            guard let freshEntry = fresh.entries.first(where: { $0.registryID == registryID }),
                  let freshPair = freshEntry.diagnostic.observedSelectionPair,
                  freshPair.entry == clickedPair.entry,
                  freshPair.target == clickedPair.target
            else { return .unavailable(.identityUnverified) }
            return await NpmUpdateOperation.prepare(
                definition: freshEntry.definition,
                diagnostic: freshEntry.diagnostic,
                environment: environment,
                currentDirectory: currentDirectory,
                runner: runner,
                operationRootBaseURL: rootBase,
                uptime: { DispatchTime.now().uptimeNanoseconds }
            )
        }
        return await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    /// Consumes one approved preparation. The Core operation performs all revalidation and the
    /// single mutation; this service then refreshes the local inventory for presentation.
    public func executeUpdate(_ preparation: NpmUpdatePreparation) async -> UpdateExecutionResult {
        let environment = await environment.sessionEnvironment()
        let scanner = self.scanner
        let runner = updateRunner
        let operationRunner = self.operationRunner
        let gate = operationGate
        let snapshotBox = OperationSnapshotBox()
        let service = self
        let task = Task.detached(priority: .utility) {
            // This closure is called by Core only after a process actually launched. It performs
            // one fresh login-shell/local rescan independently of the caller's cancellation and
            // supplies the fresh environment to Core's ownership/version reconciliation.
            let reconcileAfterLaunch: @Sendable (DetectorDefinition) async -> (ToolPathDiagnostic, ShellEnvironment)? = { definition in
                let freshTask = Task.detached(priority: .utility) {
                    try? await service.refreshedLocalSnapshot()
                }
                guard let fresh = await freshTask.value,
                      let entry = fresh.entries.first(where: { $0.registryID == definition.id })
                else { return nil }
                snapshotBox.store(fresh)
                let freshEnvironment = await service.environment.sessionEnvironment()
                return (entry.diagnostic, freshEnvironment)
            }
            let outcome = await NpmUpdateOperation.execute(
                confirmed: preparation,
                environment: environment,
                scan: { definition, shellEnvironment, directory in
                    scanner(definition.makeDetector(), shellEnvironment, directory)
                },
                reconcileAfterLaunch: reconcileAfterLaunch,
                updateRunner: runner,
                operationRunner: operationRunner,
                gate: gate,
                uptime: { DispatchTime.now().uptimeNanoseconds }
            )
            return UpdateExecutionResult(outcome: outcome, snapshot: snapshotBox.take())
        }
        return await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    /// Releases a pending preview without launching a process.
    @discardableResult
    public func cancelUpdate(_ preparation: NpmUpdatePreparation) -> Bool {
        NpmUpdateOperation.cancel(preparation)
    }

    // MARK: Uninstall operation

    /// Freshly prepares one selected npm uninstall. The published ownership observation gates the
    /// UI, but Core repeats full live verification; it is never treated as authority.
    public func prepareUninstall(for entry: InventoryEntry) async -> NpmUninstallPrepareResult {
        guard let published = entry.ownership?.verifiedInstallation,
              published.manager == .npm,
              let clickedPair = entry.diagnostic.observedSelectionPair,
              published.selection.entryPath == clickedPair.entry,
              published.selection.canonicalTarget == clickedPair.target
        else { return .unavailable(.identityUnverified) }
        let environment = await environment.sessionEnvironment()
        let registry = self.registry
        let scanner = self.scanner
        let runner = updateRunner
        let currentDirectory = currentDirectory
        let rootBase = operationRootBaseURL
        let registryID = entry.registryID
        let task = Task.detached(priority: .utility) {
            let fresh: InventorySnapshot
            do {
                fresh = try await Self.scanAll(
                    environment: environment,
                    registry: registry,
                    scanner: scanner,
                    currentDirectory: currentDirectory
                )
            } catch {
                return NpmUninstallPrepareResult.unavailable(
                    Task.isCancelled ? .cancelled : .probeFailed
                )
            }
            guard !Task.isCancelled else { return .unavailable(.cancelled) }
            guard let freshEntry = fresh.entries.first(where: { $0.registryID == registryID }),
                  let freshPair = freshEntry.diagnostic.observedSelectionPair,
                  freshPair.entry == clickedPair.entry,
                  freshPair.target == clickedPair.target
            else { return .unavailable(.identityUnverified) }
            return await NpmUninstallOperation.prepare(
                definition: freshEntry.definition,
                diagnostic: freshEntry.diagnostic,
                environment: environment,
                currentDirectory: currentDirectory,
                runner: runner,
                operationRootBaseURL: rootBase,
                uptime: { DispatchTime.now().uptimeNanoseconds }
            )
        }
        return await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    /// Consumes one approved preparation. Core performs all revalidation and the single mutation;
    /// this service then refreshes the local inventory for presentation.
    public func executeUninstall(_ preparation: NpmUninstallPreparation) async -> UninstallExecutionResult {
        let environment = await environment.sessionEnvironment()
        let scanner = self.scanner
        let runner = updateRunner
        let operationRunner = self.operationRunner
        let gate = operationGate
        let snapshotBox = OperationSnapshotBox()
        let service = self
        let task = Task.detached(priority: .utility) {
            let reconcileAfterLaunch: @Sendable (DetectorDefinition) async -> (ToolPathDiagnostic, ShellEnvironment)? = { definition in
                let freshTask = Task.detached(priority: .utility) {
                    try? await service.refreshedLocalSnapshot()
                }
                guard let fresh = await freshTask.value,
                      let entry = fresh.entries.first(where: { $0.registryID == definition.id })
                else { return nil }
                snapshotBox.store(fresh)
                let freshEnvironment = await service.environment.sessionEnvironment()
                return (entry.diagnostic, freshEnvironment)
            }
            let outcome = await NpmUninstallOperation.execute(
                confirmed: preparation,
                environment: environment,
                scan: { definition, shellEnvironment, directory in
                    scanner(definition.makeDetector(), shellEnvironment, directory)
                },
                reconcileAfterLaunch: reconcileAfterLaunch,
                updateRunner: runner,
                operationRunner: operationRunner,
                gate: gate,
                uptime: { DispatchTime.now().uptimeNanoseconds }
            )
            return UninstallExecutionResult(outcome: outcome, snapshot: snapshotBox.take())
        }
        return await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    /// Releases a pending uninstall preview without launching a process.
    @discardableResult
    public func cancelUninstall(_ preparation: NpmUninstallPreparation) -> Bool {
        NpmUninstallOperation.cancel(preparation)
    }

    // MARK: Homebrew formula update operation

    /// Freshly prepares one selected Homebrew formula update. The published update result supplies
    /// the manager-verified kind and the clicked selection; a fresh scan must still identify that
    /// exact registry entry and canonical target before Core re-observes the manager.
    public func prepareFormulaUpdate(for entry: InventoryEntry) async -> HomebrewFormulaUpdatePrepareResult {
        guard case .updateAvailable = entry.updateStatus,
              ManagementPresentation.verifiedHomebrewUpdateKind(entry) == .formula
        else { return .unavailable(.notUpdateAvailable) }
        guard let clickedPair = entry.diagnostic.observedSelectionPair else {
            return .unavailable(.noVerifiedSelection)
        }
        let environment = await environment.sessionEnvironment()
        let registry = self.registry
        let scanner = self.scanner
        let runner = updateRunner
        let currentDirectory = currentDirectory
        let rootBase = operationRootBaseURL
        let registryID = entry.registryID
        let task = Task.detached(priority: .utility) {
            let fresh: InventorySnapshot
            do {
                fresh = try await Self.scanAll(
                    environment: environment,
                    registry: registry,
                    scanner: scanner,
                    currentDirectory: currentDirectory
                )
            } catch {
                return HomebrewFormulaUpdatePrepareResult.unavailable(
                    Task.isCancelled ? .cancelled : .probeFailed
                )
            }
            guard !Task.isCancelled else { return .unavailable(.cancelled) }
            guard let freshEntry = fresh.entries.first(where: { $0.registryID == registryID }),
                  let freshPair = freshEntry.diagnostic.observedSelectionPair,
                  freshPair.entry == clickedPair.entry,
                  freshPair.target == clickedPair.target
            else { return .unavailable(.identityUnverified) }
            return await HomebrewFormulaUpdateOperation.prepare(
                definition: freshEntry.definition,
                diagnostic: freshEntry.diagnostic,
                environment: environment,
                currentDirectory: currentDirectory,
                runner: runner,
                operationRootBaseURL: rootBase,
                uptime: { DispatchTime.now().uptimeNanoseconds }
            )
        }
        return await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    /// Consumes one approved formula update preparation. Core performs all revalidation and the
    /// single mutation; this service refreshes the local inventory for presentation. Only this
    /// manager kind's Core outcome is returned, beside the reconciliation's fresh snapshot.
    public func executeFormulaUpdate(
        _ preparation: HomebrewFormulaUpdatePreparation
    ) async -> (outcome: HomebrewFormulaUpdateOutcome, snapshot: InventorySnapshot?) {
        await executeHomebrewUpdate(preparation)
    }

    /// Releases a pending formula update preview without launching a process.
    @discardableResult
    public func cancelFormulaUpdate(_ preparation: HomebrewFormulaUpdatePreparation) -> Bool {
        HomebrewFormulaUpdateOperation.cancel(preparation)
    }

    // MARK: Homebrew cask update operation

    /// Freshly prepares one selected Homebrew cask update. The published update result supplies the
    /// manager-verified kind and the clicked selection; a fresh scan must still identify that exact
    /// registry entry and canonical target before Core re-observes the manager.
    public func prepareCaskUpdate(for entry: InventoryEntry) async -> HomebrewCaskUpdatePrepareResult {
        guard case .updateAvailable = entry.updateStatus,
              ManagementPresentation.verifiedHomebrewUpdateKind(entry) == .cask
        else { return .unavailable(.notUpdateAvailable) }
        guard let clickedPair = entry.diagnostic.observedSelectionPair else {
            return .unavailable(.noVerifiedSelection)
        }
        let environment = await environment.sessionEnvironment()
        let registry = self.registry
        let scanner = self.scanner
        let runner = updateRunner
        let currentDirectory = currentDirectory
        let rootBase = operationRootBaseURL
        let registryID = entry.registryID
        let task = Task.detached(priority: .utility) {
            let fresh: InventorySnapshot
            do {
                fresh = try await Self.scanAll(
                    environment: environment,
                    registry: registry,
                    scanner: scanner,
                    currentDirectory: currentDirectory
                )
            } catch {
                return HomebrewCaskUpdatePrepareResult.unavailable(
                    Task.isCancelled ? .cancelled : .probeFailed
                )
            }
            guard !Task.isCancelled else { return .unavailable(.cancelled) }
            guard let freshEntry = fresh.entries.first(where: { $0.registryID == registryID }),
                  let freshPair = freshEntry.diagnostic.observedSelectionPair,
                  freshPair.entry == clickedPair.entry,
                  freshPair.target == clickedPair.target
            else { return .unavailable(.identityUnverified) }
            return await HomebrewCaskUpdateOperation.prepare(
                definition: freshEntry.definition,
                diagnostic: freshEntry.diagnostic,
                environment: environment,
                currentDirectory: currentDirectory,
                runner: runner,
                operationRootBaseURL: rootBase,
                uptime: { DispatchTime.now().uptimeNanoseconds }
            )
        }
        return await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    /// Consumes one approved cask update preparation.
    public func executeCaskUpdate(
        _ preparation: HomebrewCaskUpdatePreparation
    ) async -> (outcome: HomebrewCaskUpdateOutcome, snapshot: InventorySnapshot?) {
        await executeHomebrewUpdate(preparation)
    }

    /// Releases a pending cask update preview without launching a process.
    @discardableResult
    public func cancelCaskUpdate(_ preparation: HomebrewCaskUpdatePreparation) -> Bool {
        HomebrewCaskUpdateOperation.cancel(preparation)
    }

    // MARK: Homebrew formula uninstall operation

    /// Freshly prepares one selected Homebrew formula uninstall. A verified formula ownership
    /// observation for the exact clicked selection gates the request; Core repeats the live proof.
    public func prepareFormulaUninstall(
        for entry: InventoryEntry
    ) async -> HomebrewFormulaUninstallPrepareResult {
        guard let published = entry.ownership?.verifiedInstallation,
              published.manager == .homebrewFormula,
              let clickedPair = entry.diagnostic.observedSelectionPair,
              published.selection.entryPath == clickedPair.entry,
              published.selection.canonicalTarget == clickedPair.target
        else { return .unavailable(.identityUnverified) }
        let environment = await environment.sessionEnvironment()
        let registry = self.registry
        let scanner = self.scanner
        let runner = updateRunner
        let currentDirectory = currentDirectory
        let rootBase = operationRootBaseURL
        let registryID = entry.registryID
        let task = Task.detached(priority: .utility) {
            let fresh: InventorySnapshot
            do {
                fresh = try await Self.scanAll(
                    environment: environment,
                    registry: registry,
                    scanner: scanner,
                    currentDirectory: currentDirectory
                )
            } catch {
                return HomebrewFormulaUninstallPrepareResult.unavailable(
                    Task.isCancelled ? .cancelled : .probeFailed
                )
            }
            guard !Task.isCancelled else { return .unavailable(.cancelled) }
            guard let freshEntry = fresh.entries.first(where: { $0.registryID == registryID }),
                  let freshPair = freshEntry.diagnostic.observedSelectionPair,
                  freshPair.entry == clickedPair.entry,
                  freshPair.target == clickedPair.target
            else { return .unavailable(.identityUnverified) }
            return await HomebrewFormulaUninstallOperation.prepare(
                definition: freshEntry.definition,
                diagnostic: freshEntry.diagnostic,
                environment: environment,
                currentDirectory: currentDirectory,
                runner: runner,
                operationRootBaseURL: rootBase,
                uptime: { DispatchTime.now().uptimeNanoseconds }
            )
        }
        return await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    /// Consumes one approved formula uninstall preparation.
    public func executeFormulaUninstall(
        _ preparation: HomebrewFormulaUninstallPreparation
    ) async -> (outcome: HomebrewFormulaUninstallOutcome, snapshot: InventorySnapshot?) {
        await executeHomebrewUninstall(preparation)
    }

    /// Releases a pending formula uninstall preview without launching a process.
    @discardableResult
    public func cancelFormulaUninstall(_ preparation: HomebrewFormulaUninstallPreparation) -> Bool {
        HomebrewFormulaUninstallOperation.cancel(preparation)
    }

    // MARK: Homebrew cask uninstall operation

    /// Freshly prepares one selected Homebrew cask uninstall. A verified cask ownership observation
    /// for the exact clicked selection gates the request; Core repeats the live proof.
    public func prepareCaskUninstall(
        for entry: InventoryEntry
    ) async -> HomebrewCaskUninstallPrepareResult {
        guard let published = entry.ownership?.verifiedInstallation,
              published.manager == .homebrewCask,
              let clickedPair = entry.diagnostic.observedSelectionPair,
              published.selection.entryPath == clickedPair.entry,
              published.selection.canonicalTarget == clickedPair.target
        else { return .unavailable(.identityUnverified) }
        let environment = await environment.sessionEnvironment()
        let registry = self.registry
        let scanner = self.scanner
        let runner = updateRunner
        let currentDirectory = currentDirectory
        let rootBase = operationRootBaseURL
        let registryID = entry.registryID
        let task = Task.detached(priority: .utility) {
            let fresh: InventorySnapshot
            do {
                fresh = try await Self.scanAll(
                    environment: environment,
                    registry: registry,
                    scanner: scanner,
                    currentDirectory: currentDirectory
                )
            } catch {
                return HomebrewCaskUninstallPrepareResult.unavailable(
                    Task.isCancelled ? .cancelled : .probeFailed
                )
            }
            guard !Task.isCancelled else { return .unavailable(.cancelled) }
            guard let freshEntry = fresh.entries.first(where: { $0.registryID == registryID }),
                  let freshPair = freshEntry.diagnostic.observedSelectionPair,
                  freshPair.entry == clickedPair.entry,
                  freshPair.target == clickedPair.target
            else { return .unavailable(.identityUnverified) }
            return await HomebrewCaskUninstallOperation.prepare(
                definition: freshEntry.definition,
                diagnostic: freshEntry.diagnostic,
                environment: environment,
                currentDirectory: currentDirectory,
                runner: runner,
                operationRootBaseURL: rootBase,
                uptime: { DispatchTime.now().uptimeNanoseconds }
            )
        }
        return await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    /// Consumes one approved cask uninstall preparation.
    public func executeCaskUninstall(
        _ preparation: HomebrewCaskUninstallPreparation
    ) async -> (outcome: HomebrewCaskUninstallOutcome, snapshot: InventorySnapshot?) {
        await executeHomebrewUninstall(preparation)
    }

    /// Releases a pending cask uninstall preview without launching a process.
    @discardableResult
    public func cancelCaskUninstall(_ preparation: HomebrewCaskUninstallPreparation) -> Bool {
        HomebrewCaskUninstallOperation.cancel(preparation)
    }

    // MARK: uv tool update operation

    /// Freshly prepares one selected uv tool Update. The D-021 grant and this entry's exact
    /// published uv identity are checked before any work; a fresh local scan must still identify
    /// the clicked registry entry, its exact selection and the same grant before Core re-observes
    /// the installation. The same service gate is handed to Core, which acquires it.
    public func prepareUvToolUpdate(for entry: InventoryEntry) async -> UvToolUpdatePrepareResult {
        guard case .updateAvailable = entry.updateStatus,
              ManagementPresentation.uvToolUpdateContext(entry)
        else { return .unavailable(.notUpdateAvailable) }
        // D-021 guard position: an ungranted uv operation performs no scan, query or claim.
        guard entry.definition.acceptedOperations.contains(.uvToolUpdate) else {
            return .unavailable(.operationNotAccepted)
        }
        guard let clickedPair = entry.diagnostic.observedSelectionPair,
              ManagementPresentation.verifiedUvToolUpdate(entry)
        else { return .unavailable(.identityUnverified) }
        let environment = await environment.sessionEnvironment()
        let registry = self.registry
        let scanner = self.scanner
        let runner = updateRunner
        let gate = operationGate
        let currentDirectory = currentDirectory
        let rootBase = operationRootBaseURL
        let registryID = entry.registryID
        let task = Task.detached(priority: .utility) {
            let fresh: InventorySnapshot
            do {
                fresh = try await Self.scanAll(
                    environment: environment,
                    registry: registry,
                    scanner: scanner,
                    currentDirectory: currentDirectory
                )
            } catch {
                return UvToolUpdatePrepareResult.unavailable(
                    Task.isCancelled ? .cancelled : .probeFailed
                )
            }
            guard !Task.isCancelled else { return .unavailable(.cancelled) }
            // The clicked selection and the grant must still hold in the fresh scan. A changed
            // selection refuses; the fresh winner is never adopted in its place.
            guard let freshEntry = fresh.entries.first(where: { $0.registryID == registryID }),
                  freshEntry.definition == entry.definition,
                  let freshPair = freshEntry.diagnostic.observedSelectionPair,
                  freshPair.entry == clickedPair.entry,
                  freshPair.target == clickedPair.target
            else { return .unavailable(.identityUnverified) }
            return await UvToolUpdateOperation.prepare(
                definition: freshEntry.definition,
                diagnostic: freshEntry.diagnostic,
                environment: environment,
                currentDirectory: currentDirectory,
                runner: runner,
                gate: gate,
                operationRootBaseURL: rootBase,
                uptime: { DispatchTime.now().uptimeNanoseconds }
            )
        }
        return await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    /// Consumes one approved uv tool Update preparation. Core performs all revalidation and the
    /// single mutation under the same gate; this service then publishes the fresh reconciliation
    /// snapshot and invalidates only the affected PyPI project's cached facts once a process
    /// actually started, including changed-on-error, interrupted and unresolved outcomes.
    public func executeUvToolUpdate(
        _ preparation: UvToolUpdatePreparation
    ) async -> (outcome: UvToolUpdateOutcome, snapshot: InventorySnapshot?) {
        let environment = await environment.sessionEnvironment()
        let scanner = self.scanner
        let runner = updateRunner
        let operationRunner = self.operationRunner
        let gate = operationGate
        let snapshotBox = OperationSnapshotBox()
        let reconcile = operationReconcileAfterLaunch(snapshotBox: snapshotBox)
        let project = preparation.preview.packageName
        let cacheURL = updateCacheURL
        let clock = self.clock
        let task = Task.detached(priority: .utility) {
            let outcome = await UvToolUpdateOperation.execute(
                confirmed: preparation,
                environment: environment,
                scan: { definition, shellEnvironment, directory in
                    scanner(definition.makeDetector(), shellEnvironment, directory)
                },
                reconcileAfterLaunch: reconcile,
                updateRunner: runner,
                operationRunner: operationRunner,
                gate: gate,
                uptime: { DispatchTime.now().uptimeNanoseconds }
            )
            if outcome.processStarted {
                Self.evictPyPIProject(project, cacheURL: cacheURL, now: clock)
            }
            return (outcome: outcome, snapshot: snapshotBox.take())
        }
        return await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    /// Releases a pending uv tool Update preview without launching a process.
    @discardableResult
    public func cancelUvToolUpdate(_ preparation: UvToolUpdatePreparation) -> Bool {
        UvToolUpdateOperation.cancel(preparation)
    }

    // MARK: uv tool uninstall operation

    /// Freshly prepares one selected uv tool Uninstall from exact, explicitly verified uv
    /// ownership, the matching declaration and the D-021 grant. Core repeats the whole live proof.
    public func prepareUvToolUninstall(
        for entry: InventoryEntry
    ) async -> UvToolUninstallPrepareResult {
        guard let clickedPair = entry.diagnostic.observedSelectionPair,
              ManagementPresentation.exactVerifiedManager(entry: entry) == .uvTool
        else { return .unavailable(.identityUnverified) }
        guard entry.definition.acceptedOperations.contains(.uvToolUninstall) else {
            return .unavailable(.operationNotAccepted)
        }
        let environment = await environment.sessionEnvironment()
        let registry = self.registry
        let scanner = self.scanner
        let runner = updateRunner
        let gate = operationGate
        let currentDirectory = currentDirectory
        let rootBase = operationRootBaseURL
        let registryID = entry.registryID
        let task = Task.detached(priority: .utility) {
            let fresh: InventorySnapshot
            do {
                fresh = try await Self.scanAll(
                    environment: environment,
                    registry: registry,
                    scanner: scanner,
                    currentDirectory: currentDirectory
                )
            } catch {
                return UvToolUninstallPrepareResult.unavailable(
                    Task.isCancelled ? .cancelled : .probeFailed
                )
            }
            guard !Task.isCancelled else { return .unavailable(.cancelled) }
            guard let freshEntry = fresh.entries.first(where: { $0.registryID == registryID }),
                  freshEntry.definition == entry.definition,
                  let freshPair = freshEntry.diagnostic.observedSelectionPair,
                  freshPair.entry == clickedPair.entry,
                  freshPair.target == clickedPair.target
            else { return .unavailable(.identityUnverified) }
            return await UvToolUninstallOperation.prepare(
                definition: freshEntry.definition,
                diagnostic: freshEntry.diagnostic,
                environment: environment,
                currentDirectory: currentDirectory,
                runner: runner,
                gate: gate,
                operationRootBaseURL: rootBase,
                uptime: { DispatchTime.now().uptimeNanoseconds }
            )
        }
        return await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    /// Consumes one approved uv tool Uninstall preparation. Core performs all revalidation and the
    /// single offline removal under the same gate; this service publishes the fresh delta and
    /// invalidates the affected project's cached PyPI facts once a process actually started.
    public func executeUvToolUninstall(
        _ preparation: UvToolUninstallPreparation
    ) async -> (outcome: UvToolUninstallOutcome, snapshot: InventorySnapshot?) {
        let environment = await environment.sessionEnvironment()
        let scanner = self.scanner
        let runner = updateRunner
        let operationRunner = self.operationRunner
        let gate = operationGate
        let snapshotBox = OperationSnapshotBox()
        let reconcile = operationReconcileAfterLaunch(snapshotBox: snapshotBox)
        let project = preparation.preview.packageName
        let cacheURL = updateCacheURL
        let clock = self.clock
        let task = Task.detached(priority: .utility) {
            let outcome = await UvToolUninstallOperation.execute(
                confirmed: preparation,
                environment: environment,
                scan: { definition, shellEnvironment, directory in
                    scanner(definition.makeDetector(), shellEnvironment, directory)
                },
                reconcileAfterLaunch: reconcile,
                updateRunner: runner,
                operationRunner: operationRunner,
                gate: gate,
                uptime: { DispatchTime.now().uptimeNanoseconds }
            )
            if outcome.processStarted {
                Self.evictPyPIProject(project, cacheURL: cacheURL, now: clock)
            }
            return (outcome: outcome, snapshot: snapshotBox.take())
        }
        return await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    /// Releases a pending uv tool Uninstall preview without launching a process.
    @discardableResult
    public func cancelUvToolUninstall(_ preparation: UvToolUninstallPreparation) -> Bool {
        UvToolUninstallOperation.cancel(preparation)
    }

    /// Evicts only the named normalized project's PyPI candidate facts, using Core's bounded
    /// locked document read and atomic replacement. Sibling projects and every other manager's
    /// cache document are untouched, and a cache document is never read or written through a
    /// symlink.
    private static func evictPyPIProject(
        _ project: String,
        cacheURL: URL,
        now: @escaping @Sendable () -> Date
    ) {
        _ = PyPIUpdateMetadataCache(updateCacheURL: cacheURL, now: now).evictProject(project)
    }

    // MARK: Homebrew execution plumbing

    /// One shared post-launch reconciliation closure: a fresh login-shell/local rescan supplies the
    /// post-mutation facts to Core and the snapshot the window publishes. It runs independently of
    /// the caller's cancellation, so an interrupted operation still settles honestly.
    private func operationReconcileAfterLaunch(
        snapshotBox: OperationSnapshotBox
    ) -> @Sendable (DetectorDefinition) async -> (ToolPathDiagnostic, ShellEnvironment)? {
        let service = self
        return { definition in
            let freshTask = Task.detached(priority: .utility) {
                try? await service.refreshedLocalSnapshot()
            }
            guard let fresh = await freshTask.value,
                  let entry = fresh.entries.first(where: { $0.registryID == definition.id })
            else { return nil }
            snapshotBox.store(fresh)
            let freshEnvironment = await service.environment.sessionEnvironment()
            return (entry.diagnostic, freshEnvironment)
        }
    }

    private func executeHomebrewUpdate(
        _ preparation: HomebrewFormulaUpdatePreparation
    ) async -> (outcome: HomebrewFormulaUpdateOutcome, snapshot: InventorySnapshot?) {
        let environment = await environment.sessionEnvironment()
        let scanner = self.scanner
        let runner = updateRunner
        let operationRunner = self.operationRunner
        let gate = operationGate
        let snapshotBox = OperationSnapshotBox()
        let reconcile = operationReconcileAfterLaunch(snapshotBox: snapshotBox)
        let task = Task.detached(priority: .utility) {
            let outcome = await HomebrewFormulaUpdateOperation.execute(
                confirmed: preparation,
                environment: environment,
                scan: { definition, shellEnvironment, directory in
                    scanner(definition.makeDetector(), shellEnvironment, directory)
                },
                reconcileAfterLaunch: reconcile,
                updateRunner: runner,
                operationRunner: operationRunner,
                gate: gate,
                uptime: { DispatchTime.now().uptimeNanoseconds }
            )
            return (outcome: outcome, snapshot: snapshotBox.take())
        }
        return await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    private func executeHomebrewUpdate(
        _ preparation: HomebrewCaskUpdatePreparation
    ) async -> (outcome: HomebrewCaskUpdateOutcome, snapshot: InventorySnapshot?) {
        let environment = await environment.sessionEnvironment()
        let scanner = self.scanner
        let runner = updateRunner
        let operationRunner = self.operationRunner
        let gate = operationGate
        let snapshotBox = OperationSnapshotBox()
        let reconcile = operationReconcileAfterLaunch(snapshotBox: snapshotBox)
        let task = Task.detached(priority: .utility) {
            let outcome = await HomebrewCaskUpdateOperation.execute(
                confirmed: preparation,
                environment: environment,
                scan: { definition, shellEnvironment, directory in
                    scanner(definition.makeDetector(), shellEnvironment, directory)
                },
                reconcileAfterLaunch: reconcile,
                updateRunner: runner,
                operationRunner: operationRunner,
                gate: gate,
                uptime: { DispatchTime.now().uptimeNanoseconds }
            )
            return (outcome: outcome, snapshot: snapshotBox.take())
        }
        return await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    private func executeHomebrewUninstall(
        _ preparation: HomebrewFormulaUninstallPreparation
    ) async -> (outcome: HomebrewFormulaUninstallOutcome, snapshot: InventorySnapshot?) {
        let environment = await environment.sessionEnvironment()
        let scanner = self.scanner
        let runner = updateRunner
        let operationRunner = self.operationRunner
        let gate = operationGate
        let snapshotBox = OperationSnapshotBox()
        let reconcile = operationReconcileAfterLaunch(snapshotBox: snapshotBox)
        let task = Task.detached(priority: .utility) {
            let outcome = await HomebrewFormulaUninstallOperation.execute(
                confirmed: preparation,
                environment: environment,
                scan: { definition, shellEnvironment, directory in
                    scanner(definition.makeDetector(), shellEnvironment, directory)
                },
                reconcileAfterLaunch: reconcile,
                updateRunner: runner,
                operationRunner: operationRunner,
                gate: gate,
                uptime: { DispatchTime.now().uptimeNanoseconds }
            )
            return (outcome: outcome, snapshot: snapshotBox.take())
        }
        return await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    private func executeHomebrewUninstall(
        _ preparation: HomebrewCaskUninstallPreparation
    ) async -> (outcome: HomebrewCaskUninstallOutcome, snapshot: InventorySnapshot?) {
        let environment = await environment.sessionEnvironment()
        let scanner = self.scanner
        let runner = updateRunner
        let operationRunner = self.operationRunner
        let gate = operationGate
        let snapshotBox = OperationSnapshotBox()
        let reconcile = operationReconcileAfterLaunch(snapshotBox: snapshotBox)
        let task = Task.detached(priority: .utility) {
            let outcome = await HomebrewCaskUninstallOperation.execute(
                confirmed: preparation,
                environment: environment,
                scan: { definition, shellEnvironment, directory in
                    scanner(definition.makeDetector(), shellEnvironment, directory)
                },
                reconcileAfterLaunch: reconcile,
                updateRunner: runner,
                operationRunner: operationRunner,
                gate: gate,
                uptime: { DispatchTime.now().uptimeNanoseconds }
            )
            return (outcome: outcome, snapshot: snapshotBox.take())
        }
        return await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    // MARK: Offload

    /// The explicit cancellation signal across the offload boundary: the caller's task
    /// cancellation sets it, the offloaded scan body reads it. `NSLock`-guarded so the flag is
    /// correct regardless of which threads the handler and the utility queue run on.
    private final class ScanCancellationFlag: @unchecked Sendable {
        private let lock = NSLock()
        private var cancelled = false

        var isCancelled: Bool {
            lock.lock()
            defer { lock.unlock() }
            return cancelled
        }

        func cancel() {
            lock.lock()
            cancelled = true
            lock.unlock()
        }
    }

    /// Runs blocking filesystem/process work on a utility queue. A checked continuation resumes
    /// exactly once; the caller's executor is never blocked.
    private static func offUtilityQueue<T: Sendable>(
        _ work: @escaping @Sendable () -> T
    ) async -> T {
        await withCheckedContinuation { (continuation: CheckedContinuation<T, Never>) in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(returning: work())
            }
        }
    }
}
