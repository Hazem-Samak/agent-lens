// UvToolUninstallOperation — confirmed, one-shot `uv tool uninstall` for one verified environment
// (M14-D R7).
//
// Preparation performs the same fresh uv mutation proof as Update (every receipt-declared managed
// shim, both roots, receipt identity, unique deletion target) without requiring an interpreter
// binding, without any registry read and without an up-to-date requirement: removal stays valid for
// pinned, direct-source and `--with` receipts. Confirmation repeats the whole proof under the shared
// gate after a fresh local scan, compares every bound fact, revalidates the live proof and the
// owned root, then launches exactly one literal `uv tool uninstall` argv.
//
// After a launch the operation always reconciles from fresh local facts. Success requires the exact
// environment and every recorded shim to be absent with unchanged roots and a zero exit; a
// replaced shim, an unreadable observation or a partial removal is never success.

import Darwin
import Foundation

/// The internal authorization evidence behind one public uv Uninstall preview. Never public, never
/// persisted.
struct UvToolUninstallPlan: Sendable {
    let definition: DetectorDefinition
    let diagnostic: ToolPathDiagnostic
    let evidence: UvToolMutationEvidence
    let environment: ShellEnvironment
    let environmentFingerprint: String
    let currentDirectory: String
    let updateRunner: UpdateCommandRunner
    let root: NpmScratchRoot
    let arguments: [String]
    let preview: UvToolUninstallPreview
}

/// An opaque Uninstall preparation. It has no public initializer and cannot be built from display
/// strings. It retains the owned operation root until cancelled or consumed by `execute`.
public final class UvToolUninstallPreparation: @unchecked Sendable {
    public let preview: UvToolUninstallPreview
    internal let plan: UvToolUninstallPlan

    private let lock = NSLock()
    private var claimed = false
    private var released = false

    internal init(preview: UvToolUninstallPreview, plan: UvToolUninstallPlan) {
        self.preview = preview
        self.plan = plan
    }

    internal func claim() -> UvToolUninstallPlan? {
        lock.lock()
        defer { lock.unlock() }
        guard !claimed, !released else { return nil }
        claimed = true
        return plan
    }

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

public enum UvToolUninstallOperation {

    static let mutationTimeout: TimeInterval = 60
    private static let preparationBudgetNanoseconds: UInt64 = 60 * 1_000_000_000
    private static let confirmationBudgetNanoseconds: UInt64 = 60 * 1_000_000_000

    /// Prepares an exact preview and claims one mode-0700 owned operation root. No registry or cache
    /// request is made for preparation and no uv mutation process is launched. The shared gate is
    /// acquired for the whole read-only preparation and released before this returns a preview; a
    /// mutation that already owns it produces the typed `.operationBusy` refusal first.
    public static func prepare(
        definition: DetectorDefinition,
        diagnostic: ToolPathDiagnostic,
        environment: ShellEnvironment,
        currentDirectory: String,
        runner: UpdateCommandRunner,
        gate: OperationExecutionGate = .shared,
        operationRootBaseURL: URL? = nil,
        uptime: @escaping @Sendable () -> UInt64 = { DispatchTime.now().uptimeNanoseconds }
    ) async -> UvToolUninstallPrepareResult {
        // D-021 guard position: cancellation first, then accepted-operation containment, before the
        // gate, any observation, query, scratch claim or process.
        if Task.isCancelled { return .unavailable(.cancelled) }
        guard definition.acceptedOperations.contains(.uvToolUninstall) else {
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
    ) async -> UvToolUninstallPrepareResult {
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
        switch await UvToolOwnershipProbe.verifyForUninstall(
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

        let arguments = uninstallArguments(
            packageDirectoryName: evidence.packageDirectoryName
        )
        guard let root = claimOperationRoot(scratchBase) else {
            return .unavailable(.operationRootUnsafe)
        }
        if Task.isCancelled {
            _ = releaseOperationRoot(root)
            return .unavailable(.cancelled)
        }

        let environmentFacts = evidence.installation.pythonEnvironment
        let preview = UvToolUninstallPreview(
            registryID: definition.id,
            displayName: definition.displayName,
            packageName: evidence.packageName,
            selectedEntryPath: evidence.selection.entryPath,
            selectedTarget: evidence.selection.canonicalTarget,
            installedVersion: evidence.installedVersion,
            interpreterVersion: evidence.interpreterVersion,
            managedShimNames: evidence.managedShimNames,
            receiptConstraints: environmentFacts?.receiptConstraints ?? [],
            extras: environmentFacts?.extras ?? [],
            managerPath: evidence.manager.entryPath,
            toolDir: evidence.toolDirPath,
            binDir: evidence.binDirPath,
            installationRoot: evidence.installationRoot.canonicalPath,
            workingDirectory: root.url.path,
            executablePath: evidence.manager.canonicalTarget,
            arguments: arguments,
            timeoutSeconds: Int(mutationTimeout),
            effect: uvToolUninstallEffectText
        )
        let plan = UvToolUninstallPlan(
            definition: definition,
            diagnostic: diagnostic,
            evidence: evidence,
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
        return .ready(UvToolUninstallPreparation(preview: preview, plan: plan))
    }

    /// Cancels a pending preview and releases only its owned root.
    @discardableResult
    public static func cancel(_ preparation: UvToolUninstallPreparation) -> Bool {
        preparation.releaseUnconsumed()
    }

    /// Consumes a confirmed preparation and launches at most one literal `uv tool uninstall`.
    public static func execute(
        confirmed preparation: UvToolUninstallPreparation,
        environment: ShellEnvironment,
        scan: @escaping @Sendable (DetectorDefinition, ShellEnvironment, String) -> ToolPathDiagnostic?,
        reconcileAfterLaunch: @escaping @Sendable (DetectorDefinition) async -> (ToolPathDiagnostic, ShellEnvironment)?,
        updateRunner: UpdateCommandRunner,
        operationRunner: OperationCommandRunner,
        gate: OperationExecutionGate,
        uptime: @escaping @Sendable () -> UInt64 = { DispatchTime.now().uptimeNanoseconds }
    ) async -> UvToolUninstallOutcome {
        let preview = preparation.preview
        // D-021 guard position for the execute entry point: before the gate, any observation, any
        // I/O or any scratch claim.
        guard preparation.plan.definition.acceptedOperations.contains(.uvToolUninstall) else {
            let cleanupOK = preparation.releaseUnconsumed()
            return noProcessOutcome(
                preview: preview,
                state: .failed,
                message: UvToolUninstallUnavailableReason.operationNotAccepted.message,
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
            reconciliation: UvToolUninstallDelta? = nil,
            cleanupWarnings: [String] = [],
            message: String? = nil
        ) async -> UvToolUninstallOutcome {
            var warnings = cleanupWarnings
            if !releaseOperationRoot(plan.root) {
                warnings.append("The owned operation scratch root could not be removed safely.")
            }
            await gate.release()
            return UvToolUninstallOutcome(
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
                    ? "The uninstall was cancelled before launch."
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
                message: UvToolUninstallUnavailableReason.managerUnavailable.message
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
                    ? "The uninstall was cancelled before launch."
                    : "Fresh confirmation failed: \(map(reason).message)"
            )
        case .success: break
        }
        if Task.isCancelled {
            return await finish(
                state: .cancelled, processStarted: false,
                message: "The uninstall was cancelled before launch."
            )
        }
        guard uptime() < deadline else {
            return await finish(
                state: .failed, processStarted: false,
                message: "Confirmation revalidation exceeded its read-only budget."
            )
        }

        let confirmed: UvToolMutationEvidence
        switch await UvToolOwnershipProbe.verifyForUninstall(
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
                    ? "The uninstall was cancelled before launch."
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
                    ? "The uninstall was cancelled before launch."
                    : "Confirmation revalidation exceeded its read-only budget."
            )
        }

        let operationEnvironment = UvToolOperationEnvironment.mutationEnvironment(
            toolDir: plan.evidence.toolDirPath,
            binDir: plan.evidence.binDirPath,
            scratchRoot: plan.root.url.path,
            offline: true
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
                    ? "The uninstall was cancelled before the process launched."
                    : "The uv process could not be launched; no mutation retry was attempted."
            )
        }

        var warnings: [String] = []
        if processResult.cleanupWarning {
            warnings.append("The uv process group could not be fully reaped within the cleanup bound.")
        }
        let reconciliation: UvToolUninstallDelta?
        if let fresh = await reconcileAfterLaunch(plan.definition) {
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
                    state = reconciliation.removedCleanly ? .succeeded : .uncertain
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
        return UvToolUninstallOutcome(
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
            message: message(for: state, interrupted: interrupted, delta: reconciliation)
        )
    }

    // MARK: - Reconciliation

    private enum NodeObservation: Equatable {
        case absent
        case same
        case replaced
        case failed
    }

    /// Only `lstat` ENOENT/ENOTDIR is absence. Any other failure is an unresolved observation.
    private static func observeNode(
        path: String,
        recorded: DirectoryIdentity
    ) -> NodeObservation {
        var info = Darwin.stat()
        let status = path.withCString { Darwin.lstat($0, &info) }
        if status == 0 {
            guard let identity = FileIdentityObserver.observeDirectory(path: path) else {
                return .failed
            }
            return identity == recorded ? .same : .replaced
        }
        let code = errno
        return (code == ENOENT || code == ENOTDIR) ? .absent : .failed
    }

    /// One recorded shim slot. A present entry that no longer resolves into the recorded environment
    /// is someone else's entry: it is disclosed and never removed.
    private enum ShimObservation: Equatable {
        case absent
        case stillThisEnvironment
        case other
        case failed
    }

    private static func observeShim(
        root: DirectoryIdentity,
        name: String,
        scriptPath: String
    ) -> ShimObservation {
        let path = root.canonicalPath + "/" + name
        let node = PythonProofSupport.lexicalNode(in: root, name: name)
        switch node {
        case .absent:
            return .absent
        case .error:
            return .failed
        case .present:
            if let observed = FileIdentityObserver.observeExecutable(entryPath: path) {
                return observed.canonicalTarget == scriptPath ? .stillThisEnvironment : .other
            }
            // A dangling link left behind by a partial removal still names this environment's
            // script. Anything else in the slot belongs to somebody else and is never removed.
            guard let destination = symlinkDestination(of: path) else { return .other }
            let parent = (path as NSString).deletingLastPathComponent
            let resolved = destination.hasPrefix("/")
                ? destination
                : parent + "/" + destination
            let standardized = URL(fileURLWithPath: resolved).standardizedFileURL.path
            return standardized == scriptPath ? .stillThisEnvironment : .other
        }
    }

    /// The lexical destination text of one symbolic link, or nil when the node is not a link or the
    /// link cannot be read within the bound.
    private static func symlinkDestination(of path: String) -> String? {
        var info = Darwin.stat()
        guard path.withCString({ Darwin.lstat($0, &info) }) == 0,
              (info.st_mode & mode_t(S_IFMT)) == mode_t(S_IFLNK)
        else { return nil }
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
        let count = path.withCString { Darwin.readlink($0, &buffer, buffer.count) }
        guard count > 0, count < buffer.count else { return nil }
        let text = String(
            decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self
        )
        return text.isEmpty || text.utf8.contains(0) ? nil : text
    }

    private static func reconcile(
        plan: UvToolUninstallPlan,
        diagnostic after: ToolPathDiagnostic,
        environment: ShellEnvironment
    ) async -> UvToolUninstallDelta {
        let evidence = plan.evidence
        let afterPair = uvToolSelectionPair(after)
        let beforePair = uvToolSelectionPair(plan.diagnostic)

        let toolDirNode = observeNode(
            path: evidence.toolDirPath, recorded: evidence.toolDir
        )
        let binDirNode = observeNode(
            path: evidence.binDirPath, recorded: evidence.binDir
        )
        let environmentNode = observeNode(
            path: evidence.installationRoot.canonicalPath,
            recorded: evidence.installationRoot
        )

        var remainingShims: [String] = []
        var replacedShims: [String] = []
        // An incoherent selection is a contradictory observation, not an absence. It is reported
        // separately from a genuinely missing installation and always wins over a clean removal.
        let inconsistentSelection: Bool = {
            if case .inconsistent = after.selection { return true }
            return false
        }()
        var observationFailed = toolDirNode == .failed
            || binDirNode == .failed
            || environmentNode == .failed
            || toolDirNode == .replaced
            || binDirNode == .replaced
            || inconsistentSelection
        if binDirNode == .same {
            for shim in evidence.managedShims {
                switch observeShim(
                    root: evidence.binDir,
                    name: shim.name,
                    scriptPath: shim.scriptPath
                ) {
                case .absent: break
                case .stillThisEnvironment: remainingShims.append(shim.name)
                case .other: replacedShims.append(shim.name)
                case .failed: observationFailed = true
                }
            }
        }

        var ownership: InstallationOwnershipOutcome?
        if afterPair != nil {
            let observed = await InstallationOwnershipVerifier.verify(
                definition: plan.definition,
                diagnostic: after,
                environment: environment,
                runner: plan.updateRunner,
                currentDirectory: plan.currentDirectory,
                now: { Date() }
            )
            ownership = observed.outcome
        } else if inconsistentSelection {
            // Preserve the contradiction instead of collapsing it into "not installed".
            ownership = .unknown(.inconsistentSelection)
        } else {
            ownership = .unknown(.notInstalled)
        }

        return UvToolUninstallDelta(
            beforeVersion: evidence.installedVersion,
            beforeEntryPath: beforePair?.entry ?? evidence.selection.entryPath,
            beforeTarget: beforePair?.target ?? evidence.selection.canonicalTarget,
            environmentAbsent: environmentNode == .absent,
            environmentReplaced: environmentNode == .replaced,
            remainingShims: remainingShims,
            replacedShims: replacedShims,
            rootsUnchanged: toolDirNode == .same && binDirNode == .same,
            remainingExecutablePath: afterPair?.entry,
            afterEntryPath: afterPair?.entry,
            afterTarget: afterPair?.target,
            beforeAliases: uvToolAliases(plan.diagnostic),
            afterAliases: uvToolAliases(after),
            beforeShadowedCount: plan.diagnostic.shadowedInstallationCount ?? 0,
            afterShadowedCount: after.shadowedInstallationCount ?? 0,
            beforeInstallState: plan.diagnostic.detectedTool.state,
            afterInstallState: after.detectedTool.state,
            ownership: ownership,
            observationFailed: observationFailed
        )
    }

    // MARK: - Preview/argv helpers

    /// The only dynamic argv element is the exact proved environment directory name (the canonical
    /// uv normalized package spelling). `--all`, `--reinstall` and a second target are impossible by
    /// construction, and the removal is offline by environment.
    static func uninstallArguments(packageDirectoryName: String) -> [String] {
        ["tool", "uninstall", "--no-progress", packageDirectoryName]
    }

    static func map(
        _ failure: UvToolMutationProofFailure
    ) -> UvToolUninstallUnavailableReason {
        switch failure {
        case .ownership(let reason): map(reason)
        case .managedShims: .managedShimUnproven
        case .deletionTarget: .ambiguousEnvironment
        case .noncanonicalEnvironment: .noncanonicalEnvironment
        case .baseInterpreter: .identityUnverified
        }
    }

    /// Exhaustive M14-D mapping. The formula/cask reasons are unreachable for uv but are mapped so
    /// a future vocabulary change fails to compile here instead of silently falling through.
    static func map(
        _ reason: InstallationOwnershipReason
    ) -> UvToolUninstallUnavailableReason {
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

    private static func reconciliationFacts(_ delta: UvToolUninstallDelta) -> String {
        let environment: String
        if delta.environmentReplaced {
            environment = "A different directory now occupies the recorded environment path."
        } else if delta.environmentAbsent {
            environment = "The recorded environment is gone."
        } else {
            environment = "The recorded environment is still present."
        }

        var facts = [environment]
        if !delta.replacedShims.isEmpty {
            facts.append("Replaced shims: \(delta.replacedShims.joined(separator: ", ")).")
        }
        if !delta.remainingShims.isEmpty {
            facts.append("Shims still pointing to the recorded installation: \(delta.remainingShims.joined(separator: ", ")).")
        }
        if delta.replacedShims.isEmpty && delta.remainingShims.isEmpty {
            facts.append("All recorded shims are gone.")
        }
        return facts.joined(separator: " ")
    }

    private static func message(
        for state: OperationState,
        interrupted: Bool,
        delta: UvToolUninstallDelta?
    ) -> String? {
        switch state {
        case .succeeded:
            return nil
        case .cancelled:
            return "The uninstall was cancelled before the process launched; no mutation was reported."
        case .failed:
            return "uv exited nonzero; the measured post-state is reported without a rollback claim."
        case .interrupted:
            return "The uv process was interrupted; the measured post-state is reported without a rollback claim."
        case .uncertain:
            if interrupted {
                return "The uv process was interrupted and removal could not be confirmed from fresh facts."
            }
            guard let delta else {
                return "The uv process completed, but removal could not be proven from fresh facts."
            }
            switch delta.removalState {
            case .partial, .replaced:
                return reconciliationFacts(delta)
            case .unresolved:
                return "uv exited, but the post-state could not be observed completely."
            case .uninstalledWithRemainingExecutable:
                return "uv exited, but the environment and shims could not be proven absent."
            case .uninstalled:
                return "The uv process completed, but removal could not be proven from fresh facts."
            }
        }
    }

    private static func noProcessOutcome(
        preview: UvToolUninstallPreview,
        state: OperationState,
        message: String,
        cleanupOK: Bool
    ) -> UvToolUninstallOutcome {
        UvToolUninstallOutcome(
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
