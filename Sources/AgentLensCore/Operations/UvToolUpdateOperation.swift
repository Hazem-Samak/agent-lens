// UvToolUpdateOperation — confirmed, one-shot `uv tool upgrade` for one verified environment
// (M14-D R5/R6).
//
// Preparation checks the D-021 grant before any observation, then performs one complete fresh uv
// mutation proof (every receipt-declared managed shim, the current base interpreter, the receipt's
// sole public index and the receipt constraints), one fresh public-PyPI candidate read filtered by
// the primary receipt specifier, and claims one owned operation root. No metadata cache is read or
// written and no mutation process is launched.
//
// Confirmation repeats the whole observation under the shared gate after a fresh local scan,
// compares every bound fact, revalidates the live proof and the owned root, re-reads the registry
// candidate, and then launches exactly one literal `uv tool upgrade` argv. After a launch the
// operation always reconciles from fresh local facts; exit zero alone is never success.
//
// The index is the one already bound in the receipt: passing `--default-index` on upgrade appends a
// duplicate index record (M14-A §4.3) and can destroy the positive provenance proof afterward.

import Darwin
import Foundation

/// The internal authorization evidence behind one public uv Update preview. Never public, never
/// persisted.
struct UvToolUpdatePlan: Sendable {
    let definition: DetectorDefinition
    let diagnostic: ToolPathDiagnostic
    let evidence: UvToolMutationEvidence
    let installedVersion: PEP440Version
    let primarySpecifier: PEP440SpecifierSet?
    let targetVersion: PEP440Version
    let environment: ShellEnvironment
    let environmentFingerprint: String
    let currentDirectory: String
    let updateRunner: UpdateCommandRunner
    let root: NpmScratchRoot
    let arguments: [String]
    let preview: UvToolUpdatePreview
}

/// An opaque Update preparation. It has no public initializer and cannot be built from display
/// strings. It retains the owned operation root until cancelled or consumed by `execute`.
public final class UvToolUpdatePreparation: @unchecked Sendable {
    public let preview: UvToolUpdatePreview
    internal let plan: UvToolUpdatePlan

    private let lock = NSLock()
    private var claimed = false
    private var released = false

    internal init(preview: UvToolUpdatePreview, plan: UvToolUpdatePlan) {
        self.preview = preview
        self.plan = plan
    }

    /// Consumes the authorization evidence exactly once.
    internal func claim() -> UvToolUpdatePlan? {
        lock.lock()
        defer { lock.unlock() }
        guard !claimed, !released else { return nil }
        claimed = true
        return plan
    }

    /// Releases a preparation that will never execute. Returns false if it was already consumed.
    internal func releaseUnconsumed() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !claimed, !released else { return false }
        released = true
        return releaseOperationRoot(plan.root)
    }

    internal var isConsumed: Bool {
        lock.lock()
        defer { lock.unlock() }
        return claimed || released
    }
}

public enum UvToolUpdateOperation {

    static let mutationTimeout: TimeInterval = 180
    private static let preparationBudgetNanoseconds: UInt64 = 60 * 1_000_000_000
    private static let confirmationBudgetNanoseconds: UInt64 = 60 * 1_000_000_000

    /// Prepares an exact preview and claims one mode-0700 owned operation root. No cache is read or
    /// written and no uv mutation process is launched. The shared gate is acquired for the whole
    /// read-only preparation and released before this returns a preview; a mutation that already
    /// owns it produces the typed `.operationBusy` refusal before any observation or I/O.
    public static func prepare(
        definition: DetectorDefinition,
        diagnostic: ToolPathDiagnostic,
        environment: ShellEnvironment,
        currentDirectory: String,
        runner: UpdateCommandRunner,
        gate: OperationExecutionGate = .shared,
        operationRootBaseURL: URL? = nil,
        uptime: @escaping @Sendable () -> UInt64 = { DispatchTime.now().uptimeNanoseconds }
    ) async -> UvToolUpdatePrepareResult {
        // D-021 guard position: cancellation first, then accepted-operation containment, before the
        // gate, any observation, query, scratch claim or process.
        if Task.isCancelled { return .unavailable(.cancelled) }
        guard definition.acceptedOperations.contains(.uvToolUpdate) else {
            return .unavailable(.operationNotAccepted)
        }
        // R4.2: prepare and execute each acquire the same shared gate separately. Contention is a
        // typed refusal, never a wait, and nothing is observed before the gate is held.
        guard await gate.acquire() else { return .unavailable(.operationBusy) }
        if Task.isCancelled {
            await gate.release()
            return .unavailable(.cancelled)
        }
        let result = await prepareUnderGate(
            definition: definition,
            diagnostic: diagnostic,
            environment: environment,
            currentDirectory: currentDirectory,
            runner: runner,
            operationRootBaseURL: operationRootBaseURL,
            uptime: uptime
        )
        await gate.release()
        return result
    }

    private static func prepareUnderGate(
        definition: DetectorDefinition,
        diagnostic: ToolPathDiagnostic,
        environment: ShellEnvironment,
        currentDirectory: String,
        runner: UpdateCommandRunner,
        operationRootBaseURL: URL?,
        uptime: @escaping @Sendable () -> UInt64
    ) async -> UvToolUpdatePrepareResult {
        // The captured environment is inspected before any observation, query or scratch claim.
        guard !UvToolOperationEnvironment.hasConflictingOverrides(environment) else {
            return .unavailable(.conflictingEnvironmentOverride)
        }
        let deadline = uptime() &+ preparationBudgetNanoseconds
        let scratchBase: URL
        if let operationRootBaseURL {
            scratchBase = operationRootBaseURL
        } else if environment.raw["TMPDIR"] != nil {
            guard let captured = capturedTemporaryDirectory(environment),
                  NpmScratchBase(url: captured) != nil
            else { return .unavailable(.operationRootUnsafe) }
            scratchBase = captured
        } else {
            scratchBase = FileManager.default.temporaryDirectory
        }

        guard let pair = uvToolSelectionPair(diagnostic),
              let selection = FileIdentityObserver.observeExecutable(entryPath: pair.entry),
              selection.canonicalTarget == pair.target
        else { return .unavailable(.noVerifiedSelection) }
        guard let manager = UvToolOwnershipProbe.resolveManager(
            environment: environment, currentDirectory: currentDirectory
        ) else { return .unavailable(.managerUnavailable) }
        guard uptime() < deadline else { return .unavailable(.budgetExhausted) }

        // The published read-only ownership answer comes first: it must affirmatively select the
        // uv tool manager for this exact selection and manager.
        switch await UvToolOwnershipGate.verify(
            definition: definition,
            diagnostic: diagnostic,
            environment: environment,
            runner: runner,
            currentDirectory: currentDirectory,
            selection: selection,
            manager: manager
        ) {
        case .failure(let reason):
            return .unavailable(Task.isCancelled ? .cancelled : map(reason))
        case .success: break
        }
        if Task.isCancelled { return .unavailable(.cancelled) }
        guard uptime() < deadline else { return .unavailable(.budgetExhausted) }

        let evidence: UvToolMutationEvidence
        switch await UvToolOwnershipProbe.verifyForUpdate(
            definition: definition,
            selection: selection,
            manager: manager,
            environment: environment,
            runner: runner
        ) {
        case .failure(let failure):
            return .unavailable(Task.isCancelled ? .cancelled : map(failure))
        case .success(let value):
            evidence = value
        }
        if Task.isCancelled { return .unavailable(.cancelled) }
        guard uptime() < deadline else { return .unavailable(.budgetExhausted) }

        guard evidence.indexProvenance == .publicPyPI else {
            return .unavailable(.unsupportedProvenance)
        }
        guard let installedVersion = PEP440Version(evidence.installedVersion) else {
            return .unavailable(.unsupportedVersion)
        }
        guard !installedVersion.isPrerelease, !installedVersion.hasLocal else {
            return .unavailable(.unsupportedChannel)
        }
        let primarySpecifier: PEP440SpecifierSet?
        switch UvToolRequirementPolicy.evaluate(evidence.requirements) {
        case .allowed(let specifier): primarySpecifier = specifier
        case .pinned: return .unavailable(.pinnedRequirement)
        case .unsupportedSpecifier: return .unavailable(.unsupportedRequirements)
        case .unsupportedAdditionalRequirements:
            return .unavailable(.unsupportedRequirements)
        }

        let target: PEP440Version
        switch await selectCandidate(
            packageName: evidence.packageName,
            installed: installedVersion,
            interpreterVersion: evidence.interpreterVersion,
            specifier: primarySpecifier,
            runner: runner
        ) {
        case .failure(let reason):
            return .unavailable(Task.isCancelled ? .cancelled : reason)
        case .success(let latest):
            target = latest
        }
        if Task.isCancelled { return .unavailable(.cancelled) }
        guard uptime() < deadline else { return .unavailable(.budgetExhausted) }

        guard let baseInterpreter = evidence.baseInterpreter else {
            return .unavailable(.interpreterUnverified)
        }
        let arguments = updateArguments(
            packageDirectoryName: evidence.packageDirectoryName,
            baseInterpreterPath: baseInterpreter.entryPath
        )
        guard let root = claimOperationRoot(scratchBase) else {
            return .unavailable(.operationRootUnsafe)
        }
        if Task.isCancelled {
            _ = releaseOperationRoot(root)
            return .unavailable(.cancelled)
        }

        let environmentFacts = evidence.installation.pythonEnvironment
        let preview = UvToolUpdatePreview(
            registryID: definition.id,
            displayName: definition.displayName,
            packageName: evidence.packageName,
            selectedEntryPath: evidence.selection.entryPath,
            selectedTarget: evidence.selection.canonicalTarget,
            installedVersion: evidence.installedVersion,
            targetVersion: target.normalizedText,
            interpreterVersion: evidence.interpreterVersion,
            baseInterpreterPath: baseInterpreter.entryPath,
            managedShimNames: evidence.managedShimNames,
            receiptConstraints: environmentFacts?.receiptConstraints ?? [],
            extras: environmentFacts?.extras ?? [],
            index: UvToolPublicIndex.simpleURL,
            managerPath: evidence.manager.entryPath,
            toolDir: evidence.toolDirPath,
            binDir: evidence.binDirPath,
            installationRoot: evidence.installationRoot.canonicalPath,
            workingDirectory: root.url.path,
            executablePath: evidence.manager.canonicalTarget,
            arguments: arguments,
            timeoutSeconds: Int(mutationTimeout),
            effect: uvToolUpdateEffectText
        )
        let plan = UvToolUpdatePlan(
            definition: definition,
            diagnostic: diagnostic,
            evidence: evidence,
            installedVersion: installedVersion,
            primarySpecifier: primarySpecifier,
            targetVersion: target,
            environment: environment,
            environmentFingerprint: UvToolOperationEnvironment.contextFingerprint(
                environment: environment, currentDirectory: currentDirectory
            ),
            currentDirectory: currentDirectory,
            updateRunner: runner,
            root: root,
            arguments: arguments,
            preview: preview
        )
        return .ready(UvToolUpdatePreparation(preview: preview, plan: plan))
    }

    /// Cancels a pending preview and releases only its owned root.
    @discardableResult
    public static func cancel(_ preparation: UvToolUpdatePreparation) -> Bool {
        preparation.releaseUnconsumed()
    }

    /// Consumes a confirmed preparation and launches at most one literal `uv tool upgrade`.
    public static func execute(
        confirmed preparation: UvToolUpdatePreparation,
        environment: ShellEnvironment,
        scan: @escaping @Sendable (DetectorDefinition, ShellEnvironment, String) -> ToolPathDiagnostic?,
        reconcileAfterLaunch: @escaping @Sendable (DetectorDefinition) async -> (ToolPathDiagnostic, ShellEnvironment)?,
        updateRunner: UpdateCommandRunner,
        operationRunner: OperationCommandRunner,
        gate: OperationExecutionGate,
        uptime: @escaping @Sendable () -> UInt64 = { DispatchTime.now().uptimeNanoseconds }
    ) async -> UvToolUpdateOutcome {
        let preview = preparation.preview
        // D-021 guard position for the execute entry point: before the gate, any observation, any
        // I/O or any scratch claim.
        guard preparation.plan.definition.acceptedOperations.contains(.uvToolUpdate) else {
            let cleanupOK = preparation.releaseUnconsumed()
            return noProcessOutcome(
                preview: preview,
                state: .failed,
                message: UvToolUpdateUnavailableReason.operationNotAccepted.message,
                cleanupOK: cleanupOK
            )
        }

        guard await gate.acquire() else {
            let wasConsumed = preparation.isConsumed
            let cleanupOK = preparation.releaseUnconsumed()
            return noProcessOutcome(
                preview: preview,
                state: .cancelled,
                message: wasConsumed
                    ? "The preparation was already consumed by another execution."
                    : "Another mutation owns the operation gate; this preparation was released.",
                cleanupOK: wasConsumed ? true : cleanupOK
            )
        }
        guard let plan = preparation.claim() else {
            await gate.release()
            return noProcessOutcome(
                preview: preview,
                state: .failed,
                message: "The preparation was already consumed.",
                cleanupOK: true
            )
        }

        let deadline = uptime() &+ confirmationBudgetNanoseconds

        func finish(
            state: OperationState,
            stdout: Data = Data(),
            stderr: Data = Data(),
            stdoutTruncated: Bool = false,
            stderrTruncated: Bool = false,
            exitStatus: Int32? = nil,
            processStarted: Bool,
            reconciliation: UvToolUpdateDelta? = nil,
            cleanupWarnings: [String] = [],
            message: String? = nil
        ) async -> UvToolUpdateOutcome {
            var warnings = cleanupWarnings
            if !releaseOperationRoot(plan.root) {
                warnings.append("The owned operation scratch root could not be removed safely.")
            }
            await gate.release()
            return UvToolUpdateOutcome(
                preview: plan.preview,
                state: state,
                stdout: stdout,
                stderr: stderr,
                stdoutTruncated: stdoutTruncated,
                stderrTruncated: stderrTruncated,
                exitStatus: exitStatus,
                processStarted: processStarted,
                reconciliation: reconciliation,
                cleanupWarnings: warnings,
                message: message
            )
        }

        guard UvToolOperationEnvironment.contextFingerprint(
            environment: environment, currentDirectory: plan.currentDirectory
        ) == plan.environmentFingerprint else {
            return await finish(
                state: .failed, processStarted: false,
                message: "The captured environment changed; a new preview is required."
            )
        }
        guard plan.root.isLive() else {
            return await finish(
                state: .failed, processStarted: false,
                message: "The owned operation root changed; a new preview is required."
            )
        }
        guard uptime() < deadline, !Task.isCancelled else {
            return await finish(
                state: Task.isCancelled ? .cancelled : .failed, processStarted: false,
                message: Task.isCancelled
                    ? "The update was cancelled before launch."
                    : "Confirmation revalidation exceeded its read-only budget."
            )
        }
        guard let freshDiagnostic = scan(
            plan.definition, plan.environment, plan.currentDirectory
        ) else {
            return await finish(
                state: .failed, processStarted: false,
                message: "A fresh local scan could not be obtained; a new preview is required."
            )
        }
        guard let freshPair = uvToolSelectionPair(freshDiagnostic),
              freshPair.entry == plan.evidence.selection.entryPath,
              freshPair.target == plan.evidence.selection.canonicalTarget
        else {
            return await finish(
                state: .failed, processStarted: false,
                message: "The selected installation changed; a new preview is required."
            )
        }
        guard let freshSelection = FileIdentityObserver.observeExecutable(
            entryPath: freshPair.entry
        ), freshSelection.canonicalTarget == freshPair.target else {
            return await finish(
                state: .failed, processStarted: false,
                message: "The selected installation changed; a new preview is required."
            )
        }
        guard let freshManager = UvToolOwnershipProbe.resolveManager(
            environment: plan.environment, currentDirectory: plan.currentDirectory
        ) else {
            return await finish(
                state: .failed, processStarted: false,
                message: UvToolUpdateUnavailableReason.managerUnavailable.message
            )
        }

        // The published read-only ownership answer must still select uv for this exact selection.
        switch await UvToolOwnershipGate.verify(
            definition: plan.definition,
            diagnostic: freshDiagnostic,
            environment: plan.environment,
            runner: updateRunner,
            currentDirectory: plan.currentDirectory,
            selection: freshSelection,
            manager: freshManager
        ) {
        case .failure(let reason):
            return await finish(
                state: Task.isCancelled ? .cancelled : .failed, processStarted: false,
                message: Task.isCancelled
                    ? "The update was cancelled before launch."
                    : "Fresh confirmation failed: \(map(reason).message)"
            )
        case .success: break
        }
        if Task.isCancelled {
            return await finish(
                state: .cancelled, processStarted: false,
                message: "The update was cancelled before launch."
            )
        }
        guard uptime() < deadline else {
            return await finish(
                state: .failed, processStarted: false,
                message: "Confirmation revalidation exceeded its read-only budget."
            )
        }

        // The whole mutation proof runs again under the gate: manager, both roots, every managed
        // shim, receipt identity and grammar, pyvenv, base interpreter and index provenance.
        let confirmed: UvToolMutationEvidence
        switch await UvToolOwnershipProbe.verifyForUpdate(
            definition: plan.definition,
            selection: freshSelection,
            manager: freshManager,
            environment: plan.environment,
            runner: updateRunner
        ) {
        case .failure(let failure):
            return await finish(
                state: Task.isCancelled ? .cancelled : .failed, processStarted: false,
                message: Task.isCancelled
                    ? "The update was cancelled before launch."
                    : "Fresh confirmation failed: \(map(failure).message)"
            )
        case .success(let value):
            confirmed = value
        }
        guard confirmed.binding == plan.evidence.binding else {
            return await finish(
                state: .failed, processStarted: false,
                message: "A bound uv identity, shim, receipt constraint or interpreter fact changed; a new preview is required."
            )
        }
        if Task.isCancelled {
            return await finish(
                state: .cancelled, processStarted: false,
                message: "The update was cancelled before launch."
            )
        }
        guard uptime() < deadline else {
            return await finish(
                state: .failed, processStarted: false,
                message: "Confirmation revalidation exceeded its read-only budget."
            )
        }

        // The preview's target version is a bound fact: the registry answer is re-read, filtered by
        // the same receipt specifier, and must still name it.
        switch await selectCandidate(
            packageName: confirmed.packageName,
            installed: plan.installedVersion,
            interpreterVersion: confirmed.interpreterVersion,
            specifier: plan.primarySpecifier,
            runner: updateRunner
        ) {
        case .failure(let reason):
            return await finish(
                state: Task.isCancelled ? .cancelled : .failed, processStarted: false,
                message: Task.isCancelled
                    ? "The update was cancelled before launch."
                    : "Fresh registry confirmation failed: \(reason.message)"
            )
        case .success(let latest):
            guard latest == plan.targetVersion else {
                return await finish(
                    state: .failed, processStarted: false,
                    message: "The registry candidate changed; a new preview is required."
                )
            }
        }
        guard plan.root.isLive() else {
            return await finish(
                state: .failed, processStarted: false,
                message: "The owned operation root changed during confirmation; a new preview is required."
            )
        }
        // Exactly one final live revalidation immediately before the spawn.
        guard confirmed.revalidate() == nil else {
            return await finish(
                state: .failed, processStarted: false,
                message: "The live uv proof changed immediately before launch; no mutation was started."
            )
        }
        guard uptime() < deadline, !Task.isCancelled else {
            return await finish(
                state: Task.isCancelled ? .cancelled : .failed, processStarted: false,
                message: Task.isCancelled
                    ? "The update was cancelled before launch."
                    : "Confirmation revalidation exceeded its read-only budget."
            )
        }

        let operationEnvironment = UvToolOperationEnvironment.mutationEnvironment(
            toolDir: plan.evidence.toolDirPath,
            binDir: plan.evidence.binDirPath,
            scratchRoot: plan.root.url.path,
            offline: false
        )
        let processResult = await operationRunner.run(
            executablePath: plan.evidence.manager.canonicalTarget,
            arguments: plan.arguments,
            environment: operationEnvironment,
            currentDirectory: plan.root.url.path,
            timeout: mutationTimeout
        )
        if !processResult.processStarted {
            return await finish(
                state: processResult.cancelled ? .cancelled : .failed,
                stdout: processResult.stdout,
                stderr: processResult.stderr,
                stdoutTruncated: processResult.stdoutTruncated,
                stderrTruncated: processResult.stderrTruncated,
                exitStatus: processResult.exitStatus,
                processStarted: false,
                message: processResult.cancelled
                    ? "The update was cancelled before the process launched."
                    : "The uv process could not be launched; no mutation retry was attempted."
            )
        }

        var warnings: [String] = []
        if processResult.cleanupWarning {
            warnings.append("The uv process group could not be fully reaped within the cleanup bound.")
        }
        let reconciliation: UvToolUpdateDelta?
        if let fresh = await reconcileAfterLaunch(plan.definition) {
            // The post-launch proof must finish independently of the caller's cancellation, so the
            // bounded observation runs in a detached child like the npm and Homebrew lifecycles.
            let reconciled = await Task.detached {
                await reconcile(plan: plan, diagnostic: fresh.0, environment: fresh.1)
            }.value
            reconciliation = reconciled
        } else {
            reconciliation = nil
        }
        let interrupted = processResult.cancelled || processResult.timedOut
            || processResult.stdoutTruncated || processResult.stderrTruncated
            || Task.isCancelled
        let state: OperationState
        if let reconciliation {
            if interrupted {
                state = .interrupted
            } else if let exitStatus = processResult.exitStatus {
                if exitStatus == 0 {
                    state = reconcilesAsSuccess(reconciliation, plan: plan) ? .succeeded : .uncertain
                } else {
                    state = .failed
                }
            } else {
                state = .uncertain
            }
        } else {
            state = .uncertain
        }

        let cleaned = releaseOperationRoot(plan.root)
        if !cleaned {
            warnings.append("The owned operation scratch root could not be removed safely.")
        }
        await gate.release()
        return UvToolUpdateOutcome(
            preview: plan.preview,
            state: state,
            stdout: processResult.stdout,
            stderr: processResult.stderr,
            stdoutTruncated: processResult.stdoutTruncated,
            stderrTruncated: processResult.stderrTruncated,
            exitStatus: processResult.exitStatus,
            processStarted: true,
            reconciliation: reconciliation,
            cleanupWarnings: warnings,
            message: message(for: state, interrupted: interrupted)
        )
    }

    // MARK: - Reconciliation

    /// Success is never inferred from exit zero. The re-observed state must show a strictly newer
    /// supported PEP 440 version, an intact uv identity/constraint proof and a complete
    /// observation. Equality, a downgrade, an incomparable version or a lost proof is not success.
    private static func reconcilesAsSuccess(
        _ delta: UvToolUpdateDelta,
        plan: UvToolUpdatePlan
    ) -> Bool {
        guard !delta.observationFailed, delta.proofIntact, delta.advance == .newer else {
            return false
        }
        guard let afterVersion = delta.afterVersion,
              let parsed = PEP440Version(afterVersion),
              !parsed.isPrerelease, !parsed.hasLocal
        else { return false }
        // A strictly newer release is not enough: the observed installed version must still satisfy
        // the receipt's bound primary specifier.
        if let specifier = plan.primarySpecifier, !specifier.contains(parsed) { return false }
        guard case .verified(let installation)? = delta.ownership else { return false }
        return installation.manager == .uvTool
            && installation.packageName == plan.evidence.packageName
            && installation.managerRoot == plan.evidence.toolDirPath
            && installation.installationRoot == plan.evidence.installationRoot.canonicalPath
    }

    private static func reconcile(
        plan: UvToolUpdatePlan,
        diagnostic after: ToolPathDiagnostic,
        environment: ShellEnvironment
    ) async -> UvToolUpdateDelta {
        let afterPair = uvToolSelectionPair(after)
        let beforePair = uvToolSelectionPair(plan.diagnostic)
        let inconsistentSelection: Bool = {
            if case .inconsistent = after.selection { return true }
            return false
        }()

        var afterEvidence: UvToolMutationEvidence?
        var ownership: InstallationOwnershipOutcome?
        var observationFailed = false
        // A missing installation and an incoherent selection are different observations. The
        // read-only answer is always published when it can be observed; a lost stricter mutation
        // proof is a separate fact (`proofIntact`), not an observation failure.
        if let afterPair {
            let observed = await InstallationOwnershipVerifier.verify(
                definition: plan.definition,
                diagnostic: after,
                environment: environment,
                runner: plan.updateRunner,
                currentDirectory: plan.currentDirectory,
                now: { Date() }
            )
            ownership = observed.outcome
            if case .verified = observed.outcome,
               let afterSelection = FileIdentityObserver.observeExecutable(
                entryPath: afterPair.entry
               ),
               let afterManager = UvToolOwnershipProbe.resolveManager(
                environment: environment, currentDirectory: plan.currentDirectory
               ) {
                switch await UvToolOwnershipProbe.verifyForUpdate(
                    definition: plan.definition,
                    selection: afterSelection,
                    manager: afterManager,
                    environment: environment,
                    runner: plan.updateRunner
                ) {
                case .success(let value):
                    afterEvidence = value
                case .failure:
                    // The read-only ownership answer above stays published; success stays refused.
                    afterEvidence = nil
                }
            }
        } else if inconsistentSelection {
            ownership = .unknown(.inconsistentSelection)
            observationFailed = true
        } else {
            ownership = .unknown(.notInstalled)
        }

        let afterVersion = afterEvidence?.installedVersion
            ?? (ownership.flatMap(verifiedInstallation)?.pythonEnvironment?.installedVersion)
        let advance: UvToolVersionAdvance
        let targetReached: Bool
        if let afterVersion, let parsed = PEP440Version(afterVersion) {
            switch PEP440Version.compare(parsed, plan.installedVersion) {
            case .newer: advance = .newer
            case .equal: advance = .unchanged
            case .older: advance = .downgrade
            }
            targetReached = PEP440Version.compare(parsed, plan.targetVersion) == .equal
        } else if afterVersion == nil {
            advance = .unobserved
            targetReached = false
        } else {
            advance = .incomparable
            targetReached = false
        }

        // `proofIntact` is a complete observation of a bound fact, not an observation failure.
        let proofIntact = afterEvidence.map { intact($0, plan: plan) } ?? false

        return UvToolUpdateDelta(
            beforeVersion: plan.evidence.installedVersion,
            afterVersion: afterVersion,
            advance: advance,
            targetVersion: plan.targetVersion.normalizedText,
            targetReached: targetReached,
            beforeEntryPath: beforePair?.entry ?? plan.evidence.selection.entryPath,
            afterEntryPath: afterPair?.entry,
            beforeTarget: beforePair?.target ?? plan.evidence.selection.canonicalTarget,
            afterTarget: afterPair?.target,
            beforeAliases: uvToolAliases(plan.diagnostic),
            afterAliases: uvToolAliases(after),
            beforeShadowedCount: plan.diagnostic.shadowedInstallationCount ?? 0,
            afterShadowedCount: after.shadowedInstallationCount ?? 0,
            beforeInstallState: plan.diagnostic.detectedTool.state,
            afterInstallState: after.detectedTool.state,
            proofIntact: proofIntact,
            ownership: ownership,
            observationFailed: observationFailed
        )
    }

    /// The identity and constraint facts that must survive an upgrade. The console scripts and
    /// their shims are rebuilt, so their file identities legitimately change; their proved
    /// *names*, the environment, the roots, the receipt constraints and the interpreter must not.
    private static func intact(
        _ after: UvToolMutationEvidence,
        plan: UvToolUpdatePlan
    ) -> Bool {
        let before = plan.evidence
        let beforeFacts = before.installation.pythonEnvironment
        let afterFacts = after.installation.pythonEnvironment
        return after.packageName == before.packageName
            && after.normalizedPackageName == before.normalizedPackageName
            && after.packageDirectoryName == before.packageDirectoryName
            && after.manager == before.manager
            && after.toolDir == before.toolDir
            && after.binDir == before.binDir
            && after.installationRoot == before.installationRoot
            && after.envBin == before.envBin
            && after.managedShimNames == before.managedShimNames
            && after.requirements == before.requirements
            && after.indexProvenance == .publicPyPI
            && before.indexProvenance == .publicPyPI
            && after.interpreterVersion == before.interpreterVersion
            && after.baseInterpreter == before.baseInterpreter
            && after.baseHome == before.baseHome
            && after.basePrefix == before.basePrefix
            && afterFacts?.receiptConstraints == beforeFacts?.receiptConstraints
            && afterFacts?.extras == beforeFacts?.extras
        // The distribution's own `Requires-Python` belongs to the new release, and C already
        // filtered the candidate against the observed interpreter. It is deliberately not a
        // constraint that must survive the upgrade.
    }

    private static func verifiedInstallation(
        _ outcome: InstallationOwnershipOutcome
    ) -> VerifiedInstallation? {
        if case .verified(let installation) = outcome { return installation }
        return nil
    }

    // MARK: - Registry selection

    /// One fresh public-PyPI read through the existing C probe. Candidate facts are filtered by the
    /// primary receipt specifier *before* C's PEP 440 interpreter selection runs, so a release
    /// outside the recorded bounds can never become the target.
    private static func selectCandidate(
        packageName: String,
        installed: PEP440Version,
        interpreterVersion: String,
        specifier: PEP440SpecifierSet?,
        runner: UpdateCommandRunner
    ) async -> Result<PEP440Version, UvToolUpdateUnavailableReason> {
        if Task.isCancelled { return .failure(.cancelled) }
        let facts: PyPIProjectFacts
        switch await PyPIUpdateProbe.fetch(project: packageName, runner: runner) {
        case .failure(let failure):
            switch failure {
            case .rateLimited: return .failure(.rateLimited)
            case .queryTimedOut: return .failure(.queryTimedOut)
            case .probeFailed: return .failure(.probeFailed)
            case .metadataInvalid: return .failure(.metadataInvalid)
            }
        case .facts(let value):
            facts = value
        }
        if Task.isCancelled { return .failure(.cancelled) }
        guard facts.isValid else { return .failure(.metadataInvalid) }

        let filtered: PyPIProjectFacts
        if let specifier {
            let releases = facts.releases.filter { release in
                guard let version = PEP440Version(release.version) else { return false }
                return specifier.contains(version)
            }
            if releases.isEmpty { return .failure(.notUpdateAvailable) }
            filtered = PyPIProjectFacts(project: facts.project, releases: releases)
        } else {
            filtered = facts
        }
        guard filtered.isValid else { return .failure(.metadataInvalid) }

        switch PyPIUpdateProbe.evaluate(
            installed: installed,
            interpreter: PyPIUpdateProbe.interpreterVersion(interpreterVersion),
            facts: filtered
        ) {
        case .updateAvailable(let latest):
            guard let version = PEP440Version(latest) else { return .failure(.metadataInvalid) }
            return .success(version)
        case .upToDate:
            return .failure(.notUpdateAvailable)
        case .newerThanKnownMetadata:
            return .failure(.newerThanMetadata)
        case .pythonInterpreterIncompatible:
            return .failure(.pythonInterpreterIncompatible)
        case .metadataInvalid:
            return .failure(.metadataInvalid)
        }
    }

    // MARK: - Preview/argv helpers

    /// The only dynamic argv elements are the freshly verified base interpreter path and the
    /// exact proved environment directory name (which is the canonical uv normalized package
    /// spelling). The verb and every flag are literals, so `--all`, `--reinstall`,
    /// `--default-index`, a second package and a force flag are impossible by construction.
    static func updateArguments(
        packageDirectoryName: String,
        baseInterpreterPath: String
    ) -> [String] {
        [
            "tool", "upgrade",
            "--no-config",
            "--no-progress",
            "--no-python-downloads",
            "--python", baseInterpreterPath,
            packageDirectoryName,
        ]
    }

    static func map(
        _ failure: UvToolMutationProofFailure
    ) -> UvToolUpdateUnavailableReason {
        switch failure {
        case .ownership(let reason): map(reason)
        case .managedShims: .managedShimUnproven
        case .deletionTarget: .ambiguousEnvironment
        case .noncanonicalEnvironment: .noncanonicalEnvironment
        case .baseInterpreter: .interpreterUnverified
        }
    }

    /// Exhaustive M14-D mapping. The formula/cask reasons are unreachable for uv but are mapped so
    /// a future vocabulary change fails to compile here instead of silently falling through.
    static func map(
        _ reason: InstallationOwnershipReason
    ) -> UvToolUpdateUnavailableReason {
        switch reason {
        case .cancelled: .cancelled
        case .managerUnavailable: .managerUnavailable
        case .notInstalled, .selectionUnavailable, .inconsistentSelection: .noVerifiedSelection
        case .unsupportedSource, .noDeclaredPackage, .noMatchingPackage,
             .unsupportedCask, .unsupportedInstallationLayout, .managerRootMismatch,
             .formulaRecordMismatch, .selectedKegNotInstalled, .selectedKegNotConfirmed,
             .caskRecordMismatch, .caskTokenRenamed, .selectedCaskNotInstalled,
             .selectedCaskNotConfirmed, .caskArtifactUnlinked, .tooManyDeclaredCasks:
            .unsupportedManager
        case .managerQueryFailed, .invalidManagerOutput: .probeFailed
        case .managerEntryMismatch, .manifestExecutableMismatch, .executableNotDeclared:
            .managedShimUnproven
        case .manifestMissing, .manifestUnreadable, .manifestTooLarge, .manifestInvalid,
             .packageNameMismatch, .packageNotInstalled, .packagePathUnsafe,
             .executableOutsidePackage, .ambiguousOwnership, .selectedExecutableChanged,
             .managerChanged, .proofChanged:
            .identityUnverified
        }
    }

    private static func message(for state: OperationState, interrupted: Bool) -> String? {
        switch state {
        case .succeeded:
            nil
        case .cancelled:
            "The update was cancelled before the process launched; no mutation was reported."
        case .failed:
            "uv exited nonzero; the measured delta is reported without a rollback claim."
        case .interrupted:
            "The uv process was interrupted; reconciliation is reported without a rollback claim."
        case .uncertain:
            interrupted
                ? "The uv process was interrupted and the result could not be confirmed from fresh facts."
                : "The uv process completed, but success could not be proven from fresh facts."
        }
    }

    private static func noProcessOutcome(
        preview: UvToolUpdatePreview,
        state: OperationState,
        message: String,
        cleanupOK: Bool
    ) -> UvToolUpdateOutcome {
        UvToolUpdateOutcome(
            preview: preview,
            state: state,
            stdout: Data(),
            stderr: Data(),
            stdoutTruncated: false,
            stderrTruncated: false,
            exitStatus: nil,
            processStarted: false,
            reconciliation: nil,
            cleanupWarnings: cleanupOK
                ? [] : ["The owned operation scratch root could not be removed safely."],
            message: message
        )
    }
}

/// The single supported public index. It is a literal: no captured or receipt-supplied URL is ever
/// displayed or passed on the command line.
enum UvToolPublicIndex {
    static let simpleURL = "https://pypi.org/simple"
}

/// Claims one unique mode-0700 child of the already validated scratch base. It runs only after the
/// complete read-only proof (and, for Update, the public candidate read); a failure is a hard stop
/// before any process.
func claimOperationRoot(_ scratchBase: URL) -> NpmScratchRoot? {
    guard let base = NpmScratchBase(url: scratchBase) else { return nil }
    return NpmScratchRoot.claim(base: base)
}

extension UvToolMutationProofFailure {
    /// The ownership reason carried by this failure, if any.
    var ownershipReason: InstallationOwnershipReason {
        if case .ownership(let reason) = self { return reason }
        return .proofChanged
    }
}
