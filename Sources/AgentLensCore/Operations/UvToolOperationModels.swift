// UvToolOperationModels — the M14-D `uv tool` Update/Uninstall vocabulary.
//
// A preparation binds a reviewable preview to internal authorization evidence. The public surface
// exposes only the preview plus the typed refusal reason; the complete uv mutation proof, the
// environment, the argv plan identity and the owned operation root stay internal and are never
// serialized. Display strings never authorize a mutation: the raw receipt requirement text and the
// live file identities behind `UvToolMutationEvidence` are internal only.
//
// Nothing here is a CLI verb. M14 keeps the shipping CLI read-only (D-022); these types are the
// Core seam the native AppSupport workflow uses in F.

import Foundation

/// The exact effect text disclosed with a uv Update preview. It is presentation only; no string is
/// executed.
public let uvToolUpdateEffectText = """
uv will upgrade the named tool inside its verified uv tool environment, resolving against the index already recorded in that environment's receipt. Update reuses the exact verified base interpreter shown in this preview; it never searches PATH for, downloads or replaces an interpreter. The tool's virtual environment, its declared console scripts and their managed shims may be rebuilt, so file identities can change, and uv may rewrite the environment receipt. The primary requirement recorded in the receipt may be re-resolved against that same index. Agent Lens adds no extra requirement, chooses no interpreter, downloads no Python, and does not sandbox uv. Nothing outside the verified tool environment, the verified shim directory and the owned invocation scratch is intentionally targeted. No rollback or atomicity is guaranteed.
"""

/// The exact effect text disclosed with a uv Uninstall preview. It is presentation only; no string
/// is executed.
public let uvToolUninstallEffectText = """
uv will remove the named tool environment from the verified uv tool directory and its receipt-declared console-script shims from the verified shim directory. The PATH winner may change and another installed copy of the executable may become visible. uv runs with the registry disabled for this removal. Agent Lens deletes nothing itself: any environment, shim or executable that remains is reported. No rollback or atomicity is guaranteed.
"""

/// A fully reviewable uv Update preview. Dynamic values are plain text/arrays; `arguments` is the
/// literal argv that will be executed, never a shell command.
public struct UvToolUpdatePreview: Equatable, Sendable {
    public let registryID: String
    public let displayName: String
    /// The declared package name, which is also the exact argv target.
    public let packageName: String
    public let selectedEntryPath: String
    public let selectedTarget: String
    public let installedVersion: String
    /// The newest stable PyPI candidate inside the receipt's recorded constraints at preview time.
    /// uv re-resolves dependencies when it runs, so this is not a promise.
    public let targetVersion: String
    /// The environment's current Python interpreter version observed from `pyvenv.cfg`.
    public let interpreterVersion: String
    /// The verified current base interpreter passed as `--python`; never the receipt's stale value.
    public let baseInterpreterPath: String
    /// Every receipt-declared console script bound by this operation, in stable sorted order.
    public let managedShimNames: [String]
    /// Redacted receipt requirement descriptors (for example `aider-chat==0.85.0`).
    public let receiptConstraints: [String]
    /// Redacted additional requirement names recorded by the receipt.
    public let extras: [String]
    /// The single supported index bound in the receipt. Never a private location.
    public let index: String
    public let managerPath: String
    public let toolDir: String
    public let binDir: String
    public let installationRoot: String
    public let workingDirectory: String
    public let executablePath: String
    public let arguments: [String]
    public let timeoutSeconds: Int
    public let effect: String

    /// A readable rendering only. It is never passed to a shell.
    public var shellEscapedCommand: String {
        ([executablePath] + arguments).map(Self.shellEscaped).joined(separator: " ")
    }

    nonisolated private static func shellEscaped(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}

/// A fully reviewable uv Uninstall preview. Dynamic values are plain text/arrays; `arguments` is the
/// literal argv that will be executed, never a shell command.
public struct UvToolUninstallPreview: Equatable, Sendable {
    public let registryID: String
    public let displayName: String
    public let packageName: String
    public let selectedEntryPath: String
    public let selectedTarget: String
    public let installedVersion: String
    public let interpreterVersion: String
    /// Every receipt-declared console script uv may remove, in stable sorted order.
    public let managedShimNames: [String]
    public let receiptConstraints: [String]
    public let extras: [String]
    public let managerPath: String
    public let toolDir: String
    public let binDir: String
    /// The exact environment directory this operation expects uv to remove.
    public let installationRoot: String
    public let workingDirectory: String
    public let executablePath: String
    public let arguments: [String]
    public let timeoutSeconds: Int
    public let effect: String

    /// A readable rendering only. It is never passed to a shell.
    public var shellEscapedCommand: String {
        ([executablePath] + arguments).map(Self.shellEscaped).joined(separator: " ")
    }

    nonisolated private static func shellEscaped(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}

/// Why a uv Update preparation was refused. Every case is neutral and never authorizes a mutation.
public enum UvToolUpdateUnavailableReason: Error, Equatable, Sendable {
    case operationNotAccepted
    case cancelled
    case unsupportedManager
    case noVerifiedSelection
    case managerUnavailable
    case identityUnverified
    /// A receipt-declared console-script shim could not be proved for this exact environment.
    case managedShimUnproven
    /// More than one entry of the tool root normalizes to the package name.
    case ambiguousEnvironment
    /// The tool-root environment directory is not the canonical uv normalized package spelling,
    /// so a bare package argument could resolve a different directory.
    case noncanonicalEnvironment
    /// The current base interpreter could not be proved from `pyvenv.cfg` and the venv link.
    case interpreterUnverified
    /// Another mutation owns the shared execution gate.
    case operationBusy
    /// The captured environment carries a uv/pip resolution, interpreter, configuration, transport
    /// or offline override that could change the frozen command.
    case conflictingEnvironmentOverride
    case operationRootUnsafe
    /// The receipt does not record exactly one supported public default index.
    case unsupportedProvenance
    /// The installed version is a pre-release, a dev-release or a local version.
    case unsupportedChannel
    case unsupportedVersion
    /// A receipt requirement pins the version exactly (`==` without a wildcard, or `===`).
    case pinnedRequirement
    /// The receipt declares extra requirements, which Update has not proved in production.
    case unsupportedRequirements
    case metadataInvalid
    case notUpdateAvailable
    case newerThanMetadata
    case pythonInterpreterIncompatible
    case rateLimited
    case queryTimedOut
    case budgetExhausted
    case probeFailed

    public var message: String {
        switch self {
        case .operationNotAccepted:
            "Update is not yet accepted for this uv tool. Agent Lens detects it, but no managed update has been verified for it."
        case .cancelled:
            "Preparation was cancelled before any mutation."
        case .unsupportedManager:
            "The selected installation is not a verified uv tool package."
        case .noVerifiedSelection:
            "The selected entry does not identify a verifiable uv tool installation."
        case .managerUnavailable:
            "uv is not available on the captured PATH."
        case .identityUnverified:
            "The uv tool installation could not be freshly verified."
        case .managedShimUnproven:
            "A console-script shim recorded by the uv receipt could not be proved for this environment; no update was prepared."
        case .ambiguousEnvironment:
            "More than one entry of the uv tool root matches this package name; no update was prepared."
        case .noncanonicalEnvironment:
            "The uv tool environment directory is not the exact normalized package name, so a package-name argument could resolve a different directory; no update was prepared."
        case .interpreterUnverified:
            "The tool environment's current base interpreter could not be proved from its pyvenv configuration and interpreter link; no update was prepared."
        case .operationBusy:
            "Another mutation is running; no update was prepared."
        case .conflictingEnvironmentOverride:
            "The captured shell environment carries a uv or Python configuration override that could change resolution, the interpreter, the configuration files or offline behavior; no update was prepared."
        case .operationRootUnsafe:
            "An owned operation scratch root could not be claimed safely."
        case .unsupportedProvenance:
            "The uv receipt does not record exactly one supported public PyPI index for this tool; no update was prepared."
        case .unsupportedChannel:
            "The installed uv tool version is a pre-release, dev-release or local build; no update was prepared."
        case .unsupportedVersion:
            "The installed uv tool version is not a comparable PEP 440 release."
        case .pinnedRequirement:
            "The uv receipt pins a requirement exactly; Agent Lens never widens a pin, so no update was prepared."
        case .unsupportedRequirements:
            "The uv receipt declares additional requirements that Agent Lens has not proved for update; no update was prepared."
        case .metadataInvalid:
            "Fresh PyPI metadata for this tool was invalid."
        case .notUpdateAvailable:
            "No verified newer stable release is available within the uv receipt's recorded constraints."
        case .newerThanMetadata:
            "The installed version is newer than every compatible release PyPI reports."
        case .pythonInterpreterIncompatible:
            "Newer stable releases need a different Python interpreter than this tool's verified environment; Agent Lens never replaces the interpreter."
        case .rateLimited:
            "PyPI rate-limited the read-only metadata request."
        case .queryTimedOut:
            "Fresh PyPI metadata could not be observed within the query bound."
        case .budgetExhausted:
            "The read-only preparation budget was exhausted."
        case .probeFailed:
            "Fresh uv or PyPI observation failed."
        }
    }
}

/// Why a uv Uninstall preparation was refused. Every case is neutral and never authorizes a
/// mutation.
public enum UvToolUninstallUnavailableReason: Equatable, Sendable {
    case operationNotAccepted
    case cancelled
    case unsupportedManager
    case noVerifiedSelection
    case managerUnavailable
    case identityUnverified
    case managedShimUnproven
    case ambiguousEnvironment
    case noncanonicalEnvironment
    case operationBusy
    case operationRootUnsafe
    case budgetExhausted
    case probeFailed

    public var message: String {
        switch self {
        case .operationNotAccepted:
            "Uninstall is not yet accepted for this uv tool. Agent Lens detects it, but no managed uninstall has been verified for it."
        case .cancelled:
            "Preparation was cancelled before any mutation."
        case .unsupportedManager:
            "The selected installation is not a verified uv tool package."
        case .noVerifiedSelection:
            "The selected entry does not identify a verifiable uv tool installation."
        case .managerUnavailable:
            "uv is not available on the captured PATH."
        case .identityUnverified:
            "The uv tool installation could not be freshly verified."
        case .managedShimUnproven:
            "A console-script shim recorded by the uv receipt could not be proved for this environment; no uninstall was prepared."
        case .ambiguousEnvironment:
            "More than one entry of the uv tool root matches this package name; no uninstall was prepared."
        case .noncanonicalEnvironment:
            "The uv tool environment directory is not the exact normalized package name, so a package-name argument could resolve a different directory; no uninstall was prepared."
        case .operationBusy:
            "Another mutation is running; no uninstall was prepared."
        case .operationRootUnsafe:
            "An owned operation scratch root could not be claimed safely."
        case .budgetExhausted:
            "The read-only preparation budget was exhausted."
        case .probeFailed:
            "Fresh uv observation failed."
        }
    }
}

/// The result of preparing one uv Update.
public enum UvToolUpdatePrepareResult: Sendable {
    case ready(UvToolUpdatePreparation)
    case unavailable(UvToolUpdateUnavailableReason)
}

/// The result of preparing one uv Uninstall.
public enum UvToolUninstallPrepareResult: Sendable {
    case ready(UvToolUninstallPreparation)
    case unavailable(UvToolUninstallUnavailableReason)
}

/// The PEP 440 relationship between the recorded and re-observed installed version.
public enum UvToolVersionAdvance: String, Equatable, Sendable {
    case newer
    case unchanged
    case downgrade
    case incomparable
    /// The version could not be re-observed at all.
    case unobserved
}

/// Measured before/after facts for one uv Update. It is a delta, never an atomicity or rollback
/// claim, and it never treats exit zero as success by itself.
public struct UvToolUpdateDelta: Equatable, Sendable {
    public let beforeVersion: String
    public let afterVersion: String?
    public let advance: UvToolVersionAdvance
    /// The preview's target version, retained so the reported outcome can be compared to it.
    public let targetVersion: String
    /// True only when the re-observed version equals the preview target by PEP 440 comparison.
    public let targetReached: Bool
    public let beforeEntryPath: String
    public let afterEntryPath: String?
    public let beforeTarget: String
    public let afterTarget: String?
    public let beforeAliases: [String]
    public let afterAliases: [String]
    public let beforeShadowedCount: Int
    public let afterShadowedCount: Int
    public let beforeInstallState: InstallState
    public let afterInstallState: InstallState
    /// True only when the post-launch uv mutation proof re-established the same roots, package,
    /// managed shim names, receipt constraints, index provenance and base interpreter.
    public let proofIntact: Bool
    /// Best available post-launch ownership answer. `.unknown` is retained honestly.
    public let ownership: InstallationOwnershipOutcome?
    /// True when the post-launch observation was incomplete or contradicted itself.
    public let observationFailed: Bool

    public var changed: Bool {
        beforeVersion != afterVersion
            || beforeEntryPath != afterEntryPath
            || beforeTarget != afterTarget
            || beforeAliases != afterAliases
            || beforeShadowedCount != afterShadowedCount
            || beforeInstallState != afterInstallState
            || !proofIntact
            || observationFailed
    }
}

/// The durable removal classification for one uv Uninstall.
public enum UvToolRemovalState: Equatable, Sendable {
    case uninstalled
    case uninstalledWithRemainingExecutable(remainingPath: String)
    /// The recorded environment and/or some shims remain. Not a success.
    case partial(remainingShims: [String], environmentRemains: Bool)
    /// A recorded path now names a different node, or the shim slot is no longer this
    /// environment's shim. Agent Lens never removes a replaced entry. Not a success.
    case replaced(remainingShims: [String])
    /// The post-state could not be observed. Never inferred from the exit status.
    case unresolved
}

/// Measured before/after facts for one uv Uninstall. It is a delta, never an atomicity or rollback
/// claim.
public struct UvToolUninstallDelta: Equatable, Sendable {
    public let beforeVersion: String
    public let beforeEntryPath: String
    public let beforeTarget: String
    /// True only when the exact recorded environment path was observed absent.
    public let environmentAbsent: Bool
    /// True when a directory exists at the recorded environment path with a different identity.
    public let environmentReplaced: Bool
    /// Receipt-declared shims still present in the verified shim root and still resolving into the
    /// recorded environment.
    public let remainingShims: [String]
    /// Receipt-declared shims whose slot is occupied by something that is no longer this
    /// environment's shim (for example a replacement installed by another manager).
    public let replacedShims: [String]
    /// True only when both verified roots still have the identities recorded at preparation.
    public let rootsUnchanged: Bool
    /// A remaining executable observed on another path after the removal, if any.
    public let remainingExecutablePath: String?
    public let afterEntryPath: String?
    public let afterTarget: String?
    public let beforeAliases: [String]
    public let afterAliases: [String]
    public let beforeShadowedCount: Int
    public let afterShadowedCount: Int
    public let beforeInstallState: InstallState
    public let afterInstallState: InstallState
    public let ownership: InstallationOwnershipOutcome?
    /// True when part of the post-state could not be observed or contradicted itself.
    public let observationFailed: Bool

    /// The durable classification. Observation problems always win: an unreadable post-state is
    /// never called removed.
    public var removalState: UvToolRemovalState {
        if observationFailed || !rootsUnchanged { return .unresolved }
        if environmentReplaced || !replacedShims.isEmpty {
            return .replaced(remainingShims: replacedShims)
        }
        if !environmentAbsent || !remainingShims.isEmpty {
            return .partial(
                remainingShims: remainingShims,
                environmentRemains: !environmentAbsent
            )
        }
        if let remainingExecutablePath {
            return .uninstalledWithRemainingExecutable(remainingPath: remainingExecutablePath)
        }
        return .uninstalled
    }

    /// True only for a fully proven removal of the exact environment and every recorded shim.
    public var removedCleanly: Bool {
        environmentAbsent
            && remainingShims.isEmpty
            && replacedShims.isEmpty
            && rootsUnchanged
            && !observationFailed
    }

    public var changed: Bool {
        beforeEntryPath != afterEntryPath
            || beforeTarget != afterTarget
            || afterAliases != beforeAliases
            || beforeShadowedCount != afterShadowedCount
            || beforeInstallState != afterInstallState
            || !removedCleanly
    }
}

/// The complete uv Update result. Output is in-memory only and separate per stream.
public struct UvToolUpdateOutcome: Equatable, Sendable {
    public let preview: UvToolUpdatePreview
    public let state: OperationState
    public let stdout: Data
    public let stderr: Data
    public let stdoutTruncated: Bool
    public let stderrTruncated: Bool
    public let exitStatus: Int32?
    /// True only when the uv mutation process was actually launched. F must invalidate the selected
    /// PyPI metadata and refresh inventory when this is true, even for a failed or interrupted
    /// attempt.
    public let processStarted: Bool
    public let reconciliation: UvToolUpdateDelta?
    public let cleanupWarnings: [String]
    public let message: String?

    public var stdoutText: String { String(decoding: stdout, as: UTF8.self) }
    public var stderrText: String { String(decoding: stderr, as: UTF8.self) }
}

/// The complete uv Uninstall result. Output is in-memory only and separate per stream.
public struct UvToolUninstallOutcome: Equatable, Sendable {
    public let preview: UvToolUninstallPreview
    public let state: OperationState
    public let stdout: Data
    public let stderr: Data
    public let stdoutTruncated: Bool
    public let stderrTruncated: Bool
    public let exitStatus: Int32?
    /// True only when the uv mutation process was actually launched.
    public let processStarted: Bool
    public let reconciliation: UvToolUninstallDelta?
    public let cleanupWarnings: [String]
    public let message: String?

    public var stdoutText: String { String(decoding: stdout, as: UTF8.self) }
    public var stderrText: String { String(decoding: stderr, as: UTF8.self) }
}

// MARK: - Internal mutation evidence

/// One receipt-declared console-script entry proved against the selected environment.
struct UvToolManagedShim: Equatable, Sendable {
    let name: String
    /// `<verified shim root>/<name>`: a lexical direct child of the verified shim directory.
    let installPath: String
    /// `<installation root>/bin/<name>`: the environment's owned script.
    let scriptPath: String
    let script: FileIdentity
    let shim: ObservedExecutable
}

/// One raw receipt requirement. `specifier` keeps the recorded operand text for internal policy;
/// only the redacted `PythonEnvironmentMetadata.receiptConstraints` strings are ever displayed.
struct UvToolRequirement: Equatable, Sendable {
    let name: String
    let specifier: String?
    let isPrimary: Bool
}

/// Why the stricter M14-D mutation proof refused an installation the read-only M14-B proof may
/// still publish as an ownership diagnostic.
enum UvToolMutationProofFailure: Error, Equatable, Sendable {
    case ownership(InstallationOwnershipReason)
    case managedShims
    case baseInterpreter
    case deletionTarget
    case noncanonicalEnvironment
}

/// The prepare-time live identities (lexical path plus device/inode and metadata fingerprint) of the
/// proof files that must still be the same nodes at confirmation. `METADATA` and `RECORD`
/// legitimately change after a real upgrade, so this binding is only compared before a launch.
struct UvToolProofIdentities: Equatable, Sendable {
    let receipt: FileIdentity
    let pyvenv: FileIdentity
    let metadata: FileIdentity
    let record: FileIdentity
}

/// The typed internal evidence behind one uv mutation preview. It is never public, never
/// serialized, and its plain strings never authorize anything: only `binding` equality plus
/// `revalidate()` under the gate may launch.
struct UvToolMutationEvidence: Sendable {
    let packageName: String
    let normalizedPackageName: String
    let installation: VerifiedInstallation
    let manager: ObservedExecutable
    let selection: ObservedExecutable
    let toolDirPath: String
    let toolDir: DirectoryIdentity
    let binDirPath: String
    let binDir: DirectoryIdentity
    let installationRoot: DirectoryIdentity
    let envBin: DirectoryIdentity
    /// The proved environment directory basename. It is the canonical uv normalized package name,
    /// and it is also the exact bare package token every mutation argv uses.
    let packageDirectoryName: String
    /// The receipt, pyvenv, metadata and record identities observed at preparation time.
    let proofIdentities: UvToolProofIdentities
    /// The verified current base interpreter for `--python`. Nil for Uninstall, which never
    /// touches an interpreter.
    let baseInterpreter: ObservedExecutable?
    let baseHome: DirectoryIdentity?
    let basePrefix: DirectoryIdentity?
    let interpreterVersion: String
    let managedShims: [UvToolManagedShim]
    let requirements: [UvToolRequirement]
    let indexProvenance: PythonIndexProvenance
    let installedVersion: String
    let requiresPython: String?
    private let revalidateEvidence: @Sendable () -> InstallationOwnershipReason?

    init(
        packageName: String,
        normalizedPackageName: String,
        installation: VerifiedInstallation,
        manager: ObservedExecutable,
        selection: ObservedExecutable,
        toolDirPath: String,
        toolDir: DirectoryIdentity,
        binDirPath: String,
        binDir: DirectoryIdentity,
        installationRoot: DirectoryIdentity,
        envBin: DirectoryIdentity,
        packageDirectoryName: String,
        proofIdentities: UvToolProofIdentities,
        baseInterpreter: ObservedExecutable?,
        baseHome: DirectoryIdentity?,
        basePrefix: DirectoryIdentity?,
        interpreterVersion: String,
        managedShims: [UvToolManagedShim],
        requirements: [UvToolRequirement],
        indexProvenance: PythonIndexProvenance,
        installedVersion: String,
        requiresPython: String?,
        revalidateEvidence: @escaping @Sendable () -> InstallationOwnershipReason?
    ) {
        self.packageName = packageName
        self.normalizedPackageName = normalizedPackageName
        self.installation = installation
        self.manager = manager
        self.selection = selection
        self.toolDirPath = toolDirPath
        self.toolDir = toolDir
        self.binDirPath = binDirPath
        self.binDir = binDir
        self.installationRoot = installationRoot
        self.envBin = envBin
        self.packageDirectoryName = packageDirectoryName
        self.proofIdentities = proofIdentities
        self.baseInterpreter = baseInterpreter
        self.baseHome = baseHome
        self.basePrefix = basePrefix
        self.interpreterVersion = interpreterVersion
        self.managedShims = managedShims
        self.requirements = requirements
        self.indexProvenance = indexProvenance
        self.installedVersion = installedVersion
        self.requiresPython = requiresPython
        self.revalidateEvidence = revalidateEvidence
    }

    /// Re-observes every consumed live fact. Any drift returns a reason; never a partial refresh.
    func revalidate() -> InstallationOwnershipReason? { revalidateEvidence() }

    var managedShimNames: [String] { managedShims.map(\.name) }

    /// Every fact that must be identical between preparation and confirmation.
    var binding: UvToolMutationBinding {
        UvToolMutationBinding(
            packageName: packageName,
            normalizedPackageName: normalizedPackageName,
            installation: installation,
            manager: manager,
            selection: selection,
            toolDirPath: toolDirPath,
            toolDir: toolDir,
            binDirPath: binDirPath,
            binDir: binDir,
            installationRoot: installationRoot,
            envBin: envBin,
            packageDirectoryName: packageDirectoryName,
            proofIdentities: proofIdentities,
            baseInterpreter: baseInterpreter,
            baseHome: baseHome,
            basePrefix: basePrefix,
            interpreterVersion: interpreterVersion,
            managedShims: managedShims,
            requirements: requirements,
            indexProvenance: indexProvenance,
            installedVersion: installedVersion,
            requiresPython: requiresPython
        )
    }
}

/// The comparable subset of one mutation proof.
struct UvToolMutationBinding: Equatable, Sendable {
    let packageName: String
    let normalizedPackageName: String
    let installation: VerifiedInstallation
    let manager: ObservedExecutable
    let selection: ObservedExecutable
    let toolDirPath: String
    let toolDir: DirectoryIdentity
    let binDirPath: String
    let binDir: DirectoryIdentity
    let installationRoot: DirectoryIdentity
    let envBin: DirectoryIdentity
    let packageDirectoryName: String
    let proofIdentities: UvToolProofIdentities
    let baseInterpreter: ObservedExecutable?
    let baseHome: DirectoryIdentity?
    let basePrefix: DirectoryIdentity?
    let interpreterVersion: String
    let managedShims: [UvToolManagedShim]
    let requirements: [UvToolRequirement]
    let indexProvenance: PythonIndexProvenance
    let installedVersion: String
    let requiresPython: String?
}

// MARK: - Requirement policy

/// The Update requirement policy applied to the raw receipt requirements.
///
/// Update refuses an exact pin anywhere (`==` without a wildcard, or `===`), a malformed or
/// otherwise unprovable specifier, and any additional requirement. Standardized non-exact bounds,
/// including `==X.*`, are preserved and applied to the fresh PyPI candidate facts. Extras (`--with`)
/// stay outside D's proven production scope until an equivalent isolated production-argument case
/// is accepted.
enum UvToolRequirementPolicy {
    enum Outcome: Equatable {
        case allowed(PEP440SpecifierSet?)
        case pinned
        case unsupportedSpecifier
        case unsupportedAdditionalRequirements
    }

    static func evaluate(_ requirements: [UvToolRequirement]) -> Outcome {
        guard !requirements.isEmpty else { return .unsupportedSpecifier }
        guard requirements.count == 1, requirements[0].isPrimary else {
            return .unsupportedAdditionalRequirements
        }
        let requirement = requirements[0]
        guard let specifierText = requirement.specifier else { return .allowed(nil) }
        let specifier: PEP440SpecifierSet
        do {
            specifier = try PEP440SpecifierSet(specifierText)
        } catch {
            return .unsupportedSpecifier
        }
        for clause in specifierText.split(separator: ",") {
            let text = clause.trimmingCharacters(in: .whitespacesAndNewlines)
            if text.hasPrefix("===") { return .pinned }
            if text.hasPrefix("==") {
                let operand = text.dropFirst(2)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                // `==X.*` is a standardized non-exact bound and stays allowed.
                if !operand.hasSuffix(".*") { return .pinned }
            }
        }
        return .allowed(specifier)
    }
}

/// The selected entry and observed canonical target taken from the M5 selection itself, so a PATH
/// winner and a verified off-PATH selection are treated identically.
func uvToolSelectionPair(
    _ diagnostic: ToolPathDiagnostic
) -> (entry: String, target: String)? {
    let candidate: PathCandidateObservation
    switch diagnostic.selection {
    case .winner(let value): candidate = value
    case .offPath(let value, _): candidate = value
    case .notInstalled, .inconsistent: return nil
    }
    guard let target = candidate.canonicalTarget, !target.isEmpty else { return nil }
    return (candidate.entryPath, target)
}

func uvToolAliases(_ diagnostic: ToolPathDiagnostic) -> [String] {
    diagnostic.pathCandidates.map(\.entryPath)
}

/// The published M14-B ownership answer is the first gate of every uv mutation. The production
/// router must affirmatively select the uv tool manager for this exact selection and manager before
/// the stricter mutation proof runs, so a read-only answer that is not `.uvTool` can never authorize
/// a mutation and the two proofs always describe the same installation.
enum UvToolOwnershipGate {
    static func verify(
        definition: DetectorDefinition,
        diagnostic: ToolPathDiagnostic,
        environment: ShellEnvironment,
        runner: UpdateCommandRunner,
        currentDirectory: String,
        selection: ObservedExecutable,
        manager: ObservedExecutable
    ) async -> Result<VerifiedInstallation, InstallationOwnershipReason> {
        let observed = await InstallationOwnershipVerifier.verify(
            definition: definition,
            diagnostic: diagnostic,
            environment: environment,
            runner: runner,
            currentDirectory: currentDirectory,
            now: { Date() }
        )
        switch observed.outcome {
        case .unknown(let reason):
            return .failure(reason)
        case .verified(let installation):
            guard installation.manager == .uvTool,
                  installation.selection.entryPath == selection.entryPath,
                  installation.selection.canonicalTarget == selection.canonicalTarget,
                  installation.selection.fingerprint == selection.fingerprint,
                  installation.managerEntryPath == manager.entryPath,
                  installation.managerTarget == manager.canonicalTarget
            else { return .failure(.unsupportedSource) }
            return .success(installation)
        }
    }
}

/// A stable, length-framed digest of the captured environment and working directory. The same
/// shape the npm and Homebrew lifecycles use, with a uv-specific prefix so the contexts are never
/// interchangeable.
enum UvToolOperationEnvironment {

    /// Captured ambient keys that can change uv resolution, the interpreter, configuration files,
    /// transport trust, dynamic loading or offline behavior. Update refuses them before any public
    /// I/O instead of silently ignoring them: a user's ambient uv configuration is not evidence that
    /// the frozen command is the one they expect. Uninstall is offline and never reads a registry,
    /// and its process environment is the same fixed allowlist.
    private static let conflictingExactKeys: Set<String> = [
        "HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY", "NO_PROXY",
        "REQUESTS_CA_BUNDLE", "CURL_CA_BUNDLE", "SSL_CERT_FILE", "SSL_CERT_DIR",
    ]

    private static let conflictingPrefixes = [
        "UV_", "PIP_", "PIPX_", "PYTHON", "DYLD_", "LD_",
    ]

    /// True when the captured environment carries an override that could change package
    /// resolution, the configured index, the selected interpreter, configuration discovery,
    /// transport trust, a loader injection or offline mode. Ordinary shell controls (`PATH`,
    /// `HOME`, `TMPDIR`, locale, terminal) stay allowed.
    static func hasConflictingOverrides(_ environment: ShellEnvironment) -> Bool {
        environment.raw.contains { key, value in
            switch key.uppercased() {
            case "UV_TOOL_DIR", "UV_TOOL_BIN_DIR":
                // The ownership queries observe these inputs. The mutation binds their verified
                // directory identities and passes the canonical paths to uv.
                return !PythonProofSupport.isAbsolute(value)
            case "UV_NO_CONFIG", "UV_NO_CACHE", "UV_NO_PROGRESS":
                return value != "1" && value.lowercased() != "true"
            case "UV_PYTHON_DOWNLOADS":
                return value != "never"
            case let upper:
                return conflictingExactKeys.contains(upper)
                    || conflictingPrefixes.contains { upper.hasPrefix($0) }
            }
        }
    }

    /// The exact mutation environment. Every key is fixed; every value is a literal, the owned
    /// scratch directory, or one of the two freshly verified canonical roots. No caller value is
    /// inherited, so a captured `UV_PYTHON`, `UV_INDEX_URL`, `UV_CONFIG_FILE`, proxy, certificate,
    /// loader override or unrelated uv setting cannot reach the process.
    static func mutationEnvironment(
        toolDir: String,
        binDir: String,
        scratchRoot: String,
        offline: Bool
    ) -> [String: String] {
        var values: [String: String] = [
            "HOME": scratchRoot,
            "TMPDIR": scratchRoot,
            "PATH": "/usr/bin:/bin",
            "LC_ALL": "C",
            "UV_TOOL_DIR": toolDir,
            "UV_TOOL_BIN_DIR": binDir,
            "UV_NO_CACHE": "1",
            "UV_NO_CONFIG": "1",
            "UV_NO_PROGRESS": "1",
            "UV_PYTHON_DOWNLOADS": "never",
        ]
        if offline { values["UV_OFFLINE"] = "1" }
        return values
    }

    static func contextFingerprint(
        environment: ShellEnvironment,
        currentDirectory: String
    ) -> String {
        let working = URL(fileURLWithPath: currentDirectory, isDirectory: true)
            .standardizedFileURL.path
        let values = environment.raw.keys.sorted().map {
            "\($0.utf8.count):\($0)\(environment.raw[$0]!.utf8.count):\(environment.raw[$0]!)"
        }.joined()
        return UpdateMetadataKey.stableDigest(
            "uv-environment-context-v1" + "\(working.utf8.count):\(working)" + values
        )
    }
}
