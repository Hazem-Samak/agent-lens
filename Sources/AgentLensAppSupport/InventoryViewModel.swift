// InventoryViewModel — the main-actor state contract the SwiftUI window renders (M7 brief
// §"Proposed architecture and state contract", phases `idle`/`loadingLocal`/`localReady`/
// `checkingUpdates`/`ready`/`failed`).
//
// This type owns presentation STATE, never facts: it holds the published `InventorySnapshot`
// verbatim and derives counts, filtering, and selection from it. Core's typed values
// (`ToolPathDiagnostic`, `VersionStatus`, `UpdateProvenance`) are never re-derived, and errors stay
// VALUES rather than strings where a typed reason exists.
//
// Local-first ordering is the whole point of the file: an action publishes the local snapshot
// BEFORE any optional update probe is allowed to run. Launch may read a separate, bounded
// display-only cache beside the local scan — never a manager command or update coordinator.
//
// One active pipeline at a time. A conflicting call coalesces (it neither disturbs the running
// phase nor its badges) instead of starting a second pipeline, so a user mashing Check/Refresh
// cannot interleave two scans. Generations are monotonic; a completion whose generation is no
// longer current publishes nothing. Cancellation follows ownership: a caller whose task is
// cancelled (the window's `.task` going away) cancels the pipeline it opened, waits for that
// pipeline's bounded cleanup, and publishes neither a partial snapshot nor a cancellation error.
// A window that reopens while that cleanup still drains joins the same settlement, then runs one
// initial launch if the slot settled fact-free. A last-check line is rendered from the check's own
// in-memory observation, never from the live snapshot, and is never persisted.
//
// Every production process receives `ShellEnvironment.raw` from the service. Nothing here reads
// `ProcessInfo` PATH or `$SHELL`, holds a login shell, or persists/logs a captured value.

import AgentLensCore
import Foundation
import Observation

/// Which manager owns the operation in one shared slot. The slot is the same for npm and both
/// Homebrew kinds, so a pending preview, an executing mutation, and an outcome can never be live
/// twice.
public enum OperationKind: String, Equatable, Sendable {
    case npm
    case formula
    case cask
    case uvTool
}

/// A process-local observation of the most recently finished user or scheduled Check/Refresh.
/// Per-tool outcomes still live on the published snapshot; this value is only its finish time and
/// whether the overall action reached a terminal failure.
public enum InventoryUpdateCheckOutcome: Equatable, Sendable {
    case completed
    case failed
}

public struct InventoryUpdateCheckObservation: Equatable, Sendable {
    public let finishedAt: Date
    public let outcome: InventoryUpdateCheckOutcome

    /// How much of the catalogue this check's own per-tool answers covered at the moment it
    /// finished. It is captured WITH the check so later live facts — a local-only rescan that
    /// clears every update answer, for example — can never rewrite what this check did or did not
    /// establish. nil when the observation carries no coverage of its own (a failed check, or a
    /// caller-constructed value).
    public let coverage: UpdateAnswerCoverage?

    public init(
        finishedAt: Date,
        outcome: InventoryUpdateCheckOutcome,
        coverage: UpdateAnswerCoverage? = nil
    ) {
        self.finishedAt = finishedAt
        self.outcome = outcome
        self.coverage = coverage
    }
}

/// The opaque identity of one presented Update/Uninstall sheet. The window captures the token it
/// built the sheet from, so a Confirm, Cancel or dismissal that arrives after the presentation was
/// superseded can never act on its replacement — even one with the same registry ID and manager.
/// Only the view model mints them; callers may only compare and pass them back.
public struct OperationPresentationToken: Equatable, Sendable {
    let rawValue: UInt64
}

/// The reviewed Homebrew preview in the shared Update slot.
public enum HomebrewUpdatePreviewSlot: Equatable, Sendable {
    case formula(HomebrewFormulaUpdatePreview)
    case cask(HomebrewCaskUpdatePreview)
}

/// The reviewed preview in the shared Update slot. Values are opaque authorization evidence until
/// the matching confirm consumes them; the sheet binds to these, never to the current selection.
public enum UpdatePreviewSlot: Equatable, Sendable {
    case npm(NpmUpdatePreview)
    case formula(HomebrewFormulaUpdatePreview)
    case cask(HomebrewCaskUpdatePreview)
    case uvTool(UvToolUpdatePreview)

    public var kind: OperationKind {
        switch self {
        case .npm: .npm
        case .formula: .formula
        case .cask: .cask
        case .uvTool: .uvTool
        }
    }

    public var registryID: String {
        switch self {
        case .npm(let preview): preview.registryID
        case .formula(let preview): preview.registryID
        case .cask(let preview): preview.registryID
        case .uvTool(let preview): preview.registryID
        }
    }

    public var npm: NpmUpdatePreview? {
        guard case .npm(let preview) = self else { return nil }
        return preview
    }

    public var homebrew: HomebrewUpdatePreviewSlot? {
        switch self {
        case .npm, .uvTool: nil
        case .formula(let preview): .formula(preview)
        case .cask(let preview): .cask(preview)
        }
    }

    public var uvTool: UvToolUpdatePreview? {
        guard case .uvTool(let preview) = self else { return nil }
        return preview
    }
}

/// The preparation occupying the shared Update slot.
public enum UpdatePreparationSlot: Sendable {
    case npm(NpmUpdatePreparation)
    case formula(HomebrewFormulaUpdatePreparation)
    case cask(HomebrewCaskUpdatePreparation)
    case uvTool(UvToolUpdatePreparation)

    public var kind: OperationKind {
        switch self {
        case .npm: .npm
        case .formula: .formula
        case .cask: .cask
        case .uvTool: .uvTool
        }
    }

    public var preview: UpdatePreviewSlot {
        switch self {
        case .npm(let preparation): .npm(preparation.preview)
        case .formula(let preparation): .formula(preparation.preview)
        case .cask(let preparation): .cask(preparation.preview)
        case .uvTool(let preparation): .uvTool(preparation.preview)
        }
    }
}

/// The settled Homebrew Update outcome in the shared Update slot.
public enum HomebrewUpdateOutcomeSlot: Equatable, Sendable {
    case formula(HomebrewFormulaUpdateOutcome)
    case cask(HomebrewCaskUpdateOutcome)
}

/// The settled outcome in the shared Update slot.
public enum UpdateOutcomeSlot: Equatable, Sendable {
    case npm(OperationOutcome)
    case formula(HomebrewFormulaUpdateOutcome)
    case cask(HomebrewCaskUpdateOutcome)
    case uvTool(UvToolUpdateOutcome)

    public var kind: OperationKind {
        switch self {
        case .npm: .npm
        case .formula: .formula
        case .cask: .cask
        case .uvTool: .uvTool
        }
    }

    public var registryID: String {
        switch self {
        case .npm(let outcome): outcome.preview.registryID
        case .formula(let outcome): outcome.preview.registryID
        case .cask(let outcome): outcome.preview.registryID
        case .uvTool(let outcome): outcome.preview.registryID
        }
    }

    public var processStarted: Bool {
        switch self {
        case .npm(let outcome): outcome.processStarted
        case .formula(let outcome): outcome.processStarted
        case .cask(let outcome): outcome.processStarted
        case .uvTool(let outcome): outcome.processStarted
        }
    }

    public var npm: OperationOutcome? {
        guard case .npm(let outcome) = self else { return nil }
        return outcome
    }

    public var homebrew: HomebrewUpdateOutcomeSlot? {
        switch self {
        case .npm, .uvTool: nil
        case .formula(let outcome): .formula(outcome)
        case .cask(let outcome): .cask(outcome)
        }
    }

    public var uvTool: UvToolUpdateOutcome? {
        guard case .uvTool(let outcome) = self else { return nil }
        return outcome
    }
}

/// A typed Homebrew Update refusal in the shared Update slot.
public enum HomebrewUpdateUnavailableSlot: Equatable, Sendable {
    case formula(HomebrewFormulaUpdateUnavailableReason)
    case cask(HomebrewCaskUpdateUnavailableReason)

    /// The Core enum's own message, read here and never retyped by a view.
    public var message: String {
        switch self {
        case .formula(let reason): reason.message
        case .cask(let reason): reason.message
        }
    }
}

/// A typed refusal in the shared Update slot.
public enum UpdateUnavailableSlot: Equatable, Sendable {
    case npm(NpmUpdateUnavailableReason)
    case formula(HomebrewFormulaUpdateUnavailableReason)
    case cask(HomebrewCaskUpdateUnavailableReason)
    case uvTool(UvToolUpdateUnavailableReason)

    public var kind: OperationKind {
        switch self {
        case .npm: .npm
        case .formula: .formula
        case .cask: .cask
        case .uvTool: .uvTool
        }
    }

    public var npm: NpmUpdateUnavailableReason? {
        guard case .npm(let reason) = self else { return nil }
        return reason
    }

    public var homebrew: HomebrewUpdateUnavailableSlot? {
        switch self {
        case .npm, .uvTool: nil
        case .formula(let reason): .formula(reason)
        case .cask(let reason): .cask(reason)
        }
    }

    public var uvTool: UvToolUpdateUnavailableReason? {
        guard case .uvTool(let reason) = self else { return nil }
        return reason
    }
}

/// The reviewed Homebrew preview in the shared Uninstall slot.
public enum HomebrewUninstallPreviewSlot: Equatable, Sendable {
    case formula(HomebrewFormulaUninstallPreview)
    case cask(HomebrewCaskUninstallPreview)
}

/// The reviewed preview in the shared Uninstall slot.
public enum UninstallPreviewSlot: Equatable, Sendable {
    case npm(NpmUninstallPreview)
    case formula(HomebrewFormulaUninstallPreview)
    case cask(HomebrewCaskUninstallPreview)
    case uvTool(UvToolUninstallPreview)

    public var kind: OperationKind {
        switch self {
        case .npm: .npm
        case .formula: .formula
        case .cask: .cask
        case .uvTool: .uvTool
        }
    }

    public var registryID: String {
        switch self {
        case .npm(let preview): preview.registryID
        case .formula(let preview): preview.registryID
        case .cask(let preview): preview.registryID
        case .uvTool(let preview): preview.registryID
        }
    }

    public var npm: NpmUninstallPreview? {
        guard case .npm(let preview) = self else { return nil }
        return preview
    }

    public var homebrew: HomebrewUninstallPreviewSlot? {
        switch self {
        case .npm, .uvTool: nil
        case .formula(let preview): .formula(preview)
        case .cask(let preview): .cask(preview)
        }
    }

    public var uvTool: UvToolUninstallPreview? {
        guard case .uvTool(let preview) = self else { return nil }
        return preview
    }
}

/// The preparation occupying the shared Uninstall slot.
public enum UninstallPreparationSlot: Sendable {
    case npm(NpmUninstallPreparation)
    case formula(HomebrewFormulaUninstallPreparation)
    case cask(HomebrewCaskUninstallPreparation)
    case uvTool(UvToolUninstallPreparation)

    public var kind: OperationKind {
        switch self {
        case .npm: .npm
        case .formula: .formula
        case .cask: .cask
        case .uvTool: .uvTool
        }
    }

    public var preview: UninstallPreviewSlot {
        switch self {
        case .npm(let preparation): .npm(preparation.preview)
        case .formula(let preparation): .formula(preparation.preview)
        case .cask(let preparation): .cask(preparation.preview)
        case .uvTool(let preparation): .uvTool(preparation.preview)
        }
    }
}

/// The settled Homebrew Uninstall outcome in the shared Uninstall slot.
public enum HomebrewUninstallOutcomeSlot: Equatable, Sendable {
    case formula(HomebrewFormulaUninstallOutcome)
    case cask(HomebrewCaskUninstallOutcome)
}

/// The settled outcome in the shared Uninstall slot.
public enum UninstallOutcomeSlot: Equatable, Sendable {
    case npm(NpmUninstallOutcome)
    case formula(HomebrewFormulaUninstallOutcome)
    case cask(HomebrewCaskUninstallOutcome)
    case uvTool(UvToolUninstallOutcome)

    public var kind: OperationKind {
        switch self {
        case .npm: .npm
        case .formula: .formula
        case .cask: .cask
        case .uvTool: .uvTool
        }
    }

    public var registryID: String {
        switch self {
        case .npm(let outcome): outcome.preview.registryID
        case .formula(let outcome): outcome.preview.registryID
        case .cask(let outcome): outcome.preview.registryID
        case .uvTool(let outcome): outcome.preview.registryID
        }
    }

    public var processStarted: Bool {
        switch self {
        case .npm(let outcome): outcome.processStarted
        case .formula(let outcome): outcome.processStarted
        case .cask(let outcome): outcome.processStarted
        case .uvTool(let outcome): outcome.processStarted
        }
    }

    public var npm: NpmUninstallOutcome? {
        guard case .npm(let outcome) = self else { return nil }
        return outcome
    }

    public var homebrew: HomebrewUninstallOutcomeSlot? {
        switch self {
        case .npm, .uvTool: nil
        case .formula(let outcome): .formula(outcome)
        case .cask(let outcome): .cask(outcome)
        }
    }

    public var uvTool: UvToolUninstallOutcome? {
        guard case .uvTool(let outcome) = self else { return nil }
        return outcome
    }
}

/// A typed Homebrew Uninstall refusal in the shared Uninstall slot.
public enum HomebrewUninstallUnavailableSlot: Equatable, Sendable {
    case formula(HomebrewFormulaUninstallUnavailableReason)
    case cask(HomebrewCaskUninstallUnavailableReason)

    public var message: String {
        switch self {
        case .formula(let reason): reason.message
        case .cask(let reason): reason.message
        }
    }
}

/// A typed refusal in the shared Uninstall slot.
public enum UninstallUnavailableSlot: Equatable, Sendable {
    case npm(NpmUninstallUnavailableReason)
    case formula(HomebrewFormulaUninstallUnavailableReason)
    case cask(HomebrewCaskUninstallUnavailableReason)
    case uvTool(UvToolUninstallUnavailableReason)

    public var kind: OperationKind {
        switch self {
        case .npm: .npm
        case .formula: .formula
        case .cask: .cask
        case .uvTool: .uvTool
        }
    }

    public var message: String {
        switch self {
        case .npm(let reason): reason.message
        case .formula(let reason): reason.message
        case .cask(let reason): reason.message
        case .uvTool(let reason): reason.message
        }
    }

    public var npm: NpmUninstallUnavailableReason? {
        guard case .npm(let reason) = self else { return nil }
        return reason
    }

    public var homebrew: HomebrewUninstallUnavailableSlot? {
        switch self {
        case .npm, .uvTool: nil
        case .formula(let reason): .formula(reason)
        case .cask(let reason): .cask(reason)
        }
    }

    public var uvTool: UvToolUninstallUnavailableReason? {
        guard case .uvTool(let reason) = self else { return nil }
        return reason
    }
}

@MainActor
@Observable
public final class InventoryViewModel {

    private enum PipelineOwner: Equatable {
        case window
        case automaticRefresh
        case periodicUpdateCheck
    }

    /// The state contract's phases. `localReady` is the window's "local facts are on screen, an
    /// optional update phase may follow" state; `ready` is a settled action.
    public enum Phase: Equatable, Sendable {
        case idle
        case loadingLocal
        case localReady
        case checkingUpdates
        case verifyingOwnership
        case ready
        case failed
    }

    /// A failure as a value. The typed Core error is preserved when the failure is one — a
    /// `DetectorRegistryError` from an invalid registry is never flattened into prose — and the
    /// message is the error's own description, not a synthesized claim.
    public struct Failure: Equatable, Sendable {
        public let message: String
        public let registryError: DetectorRegistryError?

        public init(error: any Error) {
            if let registryError = error as? DetectorRegistryError {
                self.registryError = registryError
                self.message = registryError.description
            } else {
                self.registryError = nil
                self.message = String(describing: error)
            }
        }
    }

    /// The concrete boundary, injected. Its existing seams (registry, environment, scanner,
    /// runner, clock, cache URL) are what tests replace, so no protocol is invented for it.
    private let service: InventoryService
    /// Optional by design: callers that inject a fixture service remain isolated from the user's
    /// cache. The production app entry point supplies the app-owned display store explicitly.
    private let savedInventoryStore: SavedInventoryStore?
    @ObservationIgnored private let monotonicClock: InventoryMonotonicClock
    @ObservationIgnored private var automaticRefreshPolicy = AutomaticLocalRefreshPolicy()

    /// Monotonic action identity. A completion or error is published only while its generation is
    /// still the current one, so an obsolete action can never clear or overwrite newer state.
    private var generation: UInt64 = 0

    /// The running pipeline, if any. Read and written on the main actor only, so a conflicting
    /// action observes the slot synchronously.
    private var activePipeline: Task<Void, Never>?
    @ObservationIgnored private var activePipelineOwner: PipelineOwner?
    /// The task that releases the scan pipeline's slot and settles its phase. The owning caller
    /// joins it, and so can a window that reopens while a cancelled initial launch is still
    /// draining — the only way to observe that settlement without polling.
    @ObservationIgnored private var activePipelineSettlement: Task<Void, Never>?
    /// Whether the pipeline holding the slot was opened by `launch()`. Recorded before the
    /// settlement so a reopened window can tell an interrupted startup apart from other work.
    @ObservationIgnored private var activePipelineIsInitialLaunch = false
    @ObservationIgnored private var savedInventoryReadTask: Task<Void, Never>?
    @ObservationIgnored private var savedInventoryReadGeneration: UInt64 = 0
    @ObservationIgnored private var savedInventoryReadStarted = false
    @ObservationIgnored private var savedInventoryReadBaseGeneration: UInt64?
    @ObservationIgnored private var savedInventoryReadLaunchGeneration: UInt64?

    /// Update preparation/execution is a second single-slot pipeline. Keeping it separate from the
    /// scan pipeline lets a pending preview exist without a running process while still making
    /// every UI action observe one mutually exclusive operation owner.
    private var updatePipeline: Task<Void, Never>?
    private var updateGeneration: UInt64 = 0
    private var uninstallPipeline: Task<Void, Never>?
    private var uninstallGeneration: UInt64 = 0
    private var isTearingDownMutation = false

    // MARK: Published state

    public private(set) var phase: Phase = .idle

    /// True while a requested cancellation is being awaited. The UI says Cancelling rather than
    /// Verifying, and the action still owns the pipeline until its bounded cleanup returns.
    public private(set) var isCancelling: Bool = false

    /// True only while an actual Check/Refresh with an update probe is active. Local Rescan also
    /// uses `.checkingUpdates` in the legacy phase model, so status copy must use this precise flag.
    public private(set) var isUpdateCheckInProgress = false

    /// The published local facts, with update outcomes when a probe has been performed. nil before
    /// the first successful local scan.
    public private(set) var snapshot: InventorySnapshot?

    /// A display-only saved summary used while fresh live inventory is unavailable. It never
    /// populates `snapshot`, `entries`, selection, diagnostics, or operation inputs.
    public private(set) var savedInventory: SavedInventory?

    /// Installed names resolved from this process's current registry, in saved ID order.
    /// Unresolved IDs are omitted; saved counts remain available independently.
    public private(set) var savedInventoryDisplayNames: [String] = []
    public private(set) var savedInventoryNamesResolved = false

    /// The case-insensitive search text. Selection is held by registry ID, so typing hides the
    /// selected row without losing it.
    public var searchText: String = "" {
        didSet {
            if searchText != oldValue { invalidatePendingUpdate() }
        }
    }

    /// The list's membership, orthogonal to `detailPane` and to selection. A change releases a
    /// pending preview with zero mutation; it never cancels a launched operation.
    public var listScope: ListScope = .all {
        didSet {
            if listScope != oldValue { invalidatePendingUpdate() }
        }
    }

    /// The Updates destination's status narrowing. Applies only while `listScope == .updates`.
    /// A change is a confirmation-retargeting trigger on its own, exactly like a scope change.
    public var updateStatusFilter: UpdateStatusFilter = .all {
        didSet {
            if updateStatusFilter != oldValue { invalidatePendingUpdate() }
        }
    }

    /// The detail column's content. A pure pane change neither retargets nor releases anything.
    public var detailPane: DetailPane = .tool

    /// The selected registry ID — never a row index, display name, or executable basename, so two
    /// tools sharing a display name stay distinguishable.
    public private(set) var selectedRegistryID: String?

    /// The most recent local/rescan failure. The last useful snapshot stays published beside it, so
    /// a failed rescan degrades freshness instead of blanking the window.
    public private(set) var freshnessFailure: Failure?

    /// The most recent update-phase failure. Local diagnostics stay usable beside it.
    public private(set) var updateFailure: Failure?

    /// The last completed update check in this running session, whether the user or scheduler
    /// started it. Per-tool neutral/unknown outcomes remain on `snapshot` and are not collapsed here.
    public private(set) var lastUpdateCheckObservation: InventoryUpdateCheckObservation?

    /// Settings cache clearing is a short, stage-admitted operation. It never starts a scan or
    /// query and never clears published observations.
    public private(set) var isClearingCachedMetadata: Bool = false
    public private(set) var cacheClearMessage: String?

    /// The pending preview, if any. The preparation is opaque authorization evidence; the UI only
    /// reads its preview. npm, formula and cask share this one slot.
    public private(set) var updatePreparation: UpdatePreparationSlot?

    /// The reviewed preview is retained while the opaque preparation is being consumed so the
    /// executing sheet cannot disappear between Confirm and the result.
    public private(set) var updatePreview: UpdatePreviewSlot?

    /// The last operation result, retained until the sheet is dismissed or another action starts.
    public private(set) var updateOutcome: UpdateOutcomeSlot?

    /// A typed refusal from preparation, retained for the native presentation.
    public private(set) var updateUnavailableReason: UpdateUnavailableSlot?

    /// The pending Uninstall preview and opaque authorization evidence.
    public private(set) var uninstallPreparation: UninstallPreparationSlot?
    public private(set) var uninstallPreview: UninstallPreviewSlot?
    public private(set) var uninstallOutcome: UninstallOutcomeSlot?
    public private(set) var uninstallUnavailableReason: UninstallUnavailableSlot?

    /// The opaque identity of the Update/Uninstall presentation currently on screen. It is minted
    /// whenever a new presentation value is installed, so a sheet that captured an older token can
    /// never confirm, cancel or dismiss the value that replaced it.
    public private(set) var updatePresentationToken: OperationPresentationToken?
    public private(set) var uninstallPresentationToken: OperationPresentationToken?

    public init(
        service: InventoryService,
        savedInventoryStore: SavedInventoryStore? = nil,
        monotonicClock: InventoryMonotonicClock = .continuous()
    ) {
        self.service = service
        self.savedInventoryStore = savedInventoryStore
        self.monotonicClock = monotonicClock
    }

    // MARK: Presentation identity

    private var presentationCounter: UInt64 = 0

    private func mintPresentationToken() -> OperationPresentationToken {
        presentationCounter &+= 1
        return OperationPresentationToken(rawValue: presentationCounter)
    }

    /// Installs one Update presentation. The identity is minted only when no presentation is live,
    /// so a single sheet keeps one token from its preview through its own outcome. Every path that
    /// empties the slot clears the token, so a replacement preparation always mints a new one — and
    /// a delayed callback that carries the retired token can never act on the replacement.
    private func installUpdatePresentation(
        preparation: UpdatePreparationSlot? = nil,
        preview: UpdatePreviewSlot? = nil,
        outcome: UpdateOutcomeSlot? = nil,
        unavailable: UpdateUnavailableSlot? = nil
    ) {
        updatePreparation = preparation
        updatePreview = preview
        updateOutcome = outcome
        updateUnavailableReason = unavailable
        if updatePresentationToken == nil {
            updatePresentationToken = mintPresentationToken()
        }
    }

    /// Empties the Update slot and retires its identity: the sheet is gone, so no delayed callback
    /// can match it again, and the next presentation is a genuinely different one.
    private func clearUpdatePresentation() {
        updatePreparation = nil
        updatePreview = nil
        updateOutcome = nil
        updateUnavailableReason = nil
        updatePresentationToken = nil
    }

    /// Installs one Uninstall presentation under the same one-token-per-sheet rule as Update.
    private func installUninstallPresentation(
        preparation: UninstallPreparationSlot? = nil,
        preview: UninstallPreviewSlot? = nil,
        outcome: UninstallOutcomeSlot? = nil,
        unavailable: UninstallUnavailableSlot? = nil
    ) {
        uninstallPreparation = preparation
        uninstallPreview = preview
        uninstallOutcome = outcome
        uninstallUnavailableReason = unavailable
        if uninstallPresentationToken == nil {
            uninstallPresentationToken = mintPresentationToken()
        }
    }

    /// Empties the Uninstall slot and retires its identity.
    private func clearUninstallPresentation() {
        uninstallPreparation = nil
        uninstallPreview = nil
        uninstallOutcome = nil
        uninstallUnavailableReason = nil
        uninstallPresentationToken = nil
    }

    // MARK: Derived reads (snapshot truth only)

    /// The full, never-filtered snapshot entries. Filtering belongs to `filteredEntries`.
    public var entries: [InventoryEntry] { snapshot?.entries ?? [] }

    /// Known tools: definitions, NOT installations.
    public var knownToolCount: Int { snapshot?.knownToolCount ?? 0 }

    /// Installed tools, by the typed install state (`installedNotOnPath` counts as installed).
    public var installedToolCount: Int { snapshot?.installedToolCount ?? 0 }

    /// Only verified `updateAvailable` comparisons are counted; neutral outcomes never are.
    public var updateAvailableCount: Int { snapshot?.updateAvailableCount ?? 0 }

    /// The documented degraded-environment warning (M2/D-005), never inferred from PATH text.
    public var isDegradedEnvironment: Bool { snapshot?.isDegradedEnvironment ?? false }

    /// True while an action owns a pipeline; the window disables conflicting controls with it.
    public var isBusy: Bool {
        activePipeline != nil || updatePipeline != nil || uninstallPipeline != nil
    }

    /// Honest Settings/menu copy for the shared last-check observation. A check cancelled before
    /// completion leaves the prior observation intact and returns to the prior status.
    public var updateCheckStatusText: String {
        if isUpdateCheckInProgress { return "Check in progress" }
        guard let observation = lastUpdateCheckObservation else { return "Never checked for updates" }
        let date = observation.finishedAt.formatted(date: .abbreviated, time: .shortened)
        switch observation.outcome {
        case .completed:
            // The check's OWN captured coverage decides the wording. A check that could not answer
            // for an installed tool did not establish that everything is current, and its per-tool
            // unknown reasons stay on the snapshot. Reading coverage from the observation (never
            // from the current snapshot) keeps this line honest after a later local-only refresh
            // replaces the live facts.
            if observation.coverage == .incomplete {
                return "Last check incomplete: \(date)"
            }
            return "Last check: \(date)"
        case .failed:
            return "Last check failed: \(date)"
        }
    }

    private var canBeginAutomaticRefresh: Bool {
        !isBusy
            && !isCLILinkWorking
            && !isCancelling
            && !isClearingCachedMetadata
            && !isTearingDownMutation
            && !isPreparingUpdate
            && !isExecutingUpdate
            && !isPreparingUninstall
            && !isExecutingUninstall
            && !isUpdateSheetPresented
            && !isUninstallSheetPresented
    }

    /// True while the confirmation sheet has something to present.
    public var isUpdateSheetPresented: Bool {
        updatePreview != nil || updatePreparation != nil || updateOutcome != nil
            || updateUnavailableReason != nil
    }

    /// True while the Uninstall sheet has something to present. Update and Uninstall share one
    /// mutation slot, so at most one of the four sheets can be presented.
    public var isUninstallSheetPresented: Bool {
        uninstallPreview != nil || uninstallPreparation != nil || uninstallOutcome != nil
            || uninstallUnavailableReason != nil
    }

    /// The kind currently occupying the Update slot, in the same precedence the sheet body uses:
    /// a settled outcome, then the reviewed preview, the pending preparation and finally a typed
    /// refusal.
    private var updatePresentationKind: OperationKind? {
        if let updateOutcome { return updateOutcome.kind }
        if let updatePreview { return updatePreview.kind }
        if let updatePreparation { return updatePreparation.kind }
        return updateUnavailableReason?.kind
    }

    private var uninstallPresentationKind: OperationKind? {
        if let uninstallOutcome { return uninstallOutcome.kind }
        if let uninstallPreview { return uninstallPreview.kind }
        if let uninstallPreparation { return uninstallPreparation.kind }
        return uninstallUnavailableReason?.kind
    }

    public var isNpmUpdateSheetPresented: Bool { updatePresentationKind == .npm }

    public var isHomebrewUpdateSheetPresented: Bool {
        switch updatePresentationKind {
        case .formula, .cask: true
        case .npm, .uvTool, nil: false
        }
    }

    public var isUvToolUpdateSheetPresented: Bool { updatePresentationKind == .uvTool }

    public var isNpmUninstallSheetPresented: Bool { uninstallPresentationKind == .npm }

    public var isHomebrewUninstallSheetPresented: Bool {
        switch uninstallPresentationKind {
        case .formula, .cask: true
        case .npm, .uvTool, nil: false
        }
    }

    public var isUvToolUninstallSheetPresented: Bool { uninstallPresentationKind == .uvTool }

    public private(set) var isPreparingUpdate: Bool = false
    public private(set) var isExecutingUpdate: Bool = false
    public private(set) var isPreparingUninstall: Bool = false
    public private(set) var isExecutingUninstall: Bool = false

    /// The entries the window lists: the full snapshot filtered by `listScope`, then (only in the
    /// Updates scope) by `updateStatusFilter`, then by search text — always in registry order.
    /// Nothing is re-associated or re-sorted after filtering: each entry carries its own
    /// definition, diagnostic, and update result, so a filter can never mix facts across tools.
    public var filteredEntries: [InventoryEntry] {
        let scoped = entries.filter { entry in
            guard listScope.includes(entry) else { return false }
            guard listScope == .updates else { return true }
            return updateStatusFilter.includes(entry)
        }
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else { return scoped }
        return scoped.filter { Self.matches($0, query: query) }
    }

    /// The selected entry, resolved by ID against the published snapshot. nil when nothing is
    /// selected or the selected tool is gone.
    public var selectedEntry: InventoryEntry? {
        guard let selectedRegistryID else { return nil }
        return entries.first { $0.registryID == selectedRegistryID }
    }

    /// Selection by ID. An unknown ID is refused rather than stored, so selection can never point at
    /// an entry that is not published.
    public func select(registryID: String?) {
        if registryID != selectedRegistryID { invalidatePendingUpdate() }
        guard let registryID else {
            if selectedRegistryID != nil, phase == .verifyingOwnership {
                isCancelling = true
                activePipeline?.cancel()
            }
            selectedRegistryID = nil
            return
        }
        guard entries.contains(where: { $0.registryID == registryID }) else { return }
        // A proof belongs to one selected tool. Switching selection cancels the running
        // verification instead of letting its result attach to the new tool.
        if registryID != selectedRegistryID, phase == .verifyingOwnership {
            isCancelling = true
            activePipeline?.cancel()
        }
        selectedRegistryID = registryID
    }

    /// Shows one tool's PATH evidence: selects that registry ID (a different ID releases a pending
    /// preview through `select`) and switches the detail pane to Diagnostics. An unknown ID is
    /// refused exactly as `select` refuses it, so the pane never points at unpublished facts.
    public func showPathEvidence(registryID: String) {
        guard entries.contains(where: { $0.registryID == registryID }) else { return }
        select(registryID: registryID)
        detailPane = .diagnostics
    }

    // MARK: Actions

    /// Starts only the bounded display-cache read for the production app's shared model. The
    /// initial window launch adopts this same read; fixture models remain untouched unless their
    /// caller explicitly opts into startup preparation.
    public func prepareSavedInventoryForStartup() {
        guard phase == .idle, snapshot == nil else { return }
        beginSavedInventoryRead(for: nil)
    }

    /// Launch: the idempotent initial local-only inventory. It may read the separate bounded
    /// display cache, but runs no manager command or update probe. It runs only from the initial
    /// fact-free state (`idle`): a repeat launch — the window re-appearing, a second `.task` on the
    /// same window — performs no second scan and publishes nothing, and a launch while an action is
    /// running coalesces. Recovering a stale or failed inventory is the explicit `rescan()`.
    ///
    /// The exception is a window that reopens while a CANCELLED initial launch still drains (its
    /// previous window's `.task` was cancelled during the scan). That reopen is still interested in
    /// the initial inventory, so it waits for the previous owner's cleanup and then runs one
    /// initial launch if the cleanup settled fact-free. A launch that arrives while a
    /// non-cancelled action owns the pipeline keeps returning immediately, as before.
    public func launch() async {
        guard phase != .idle else {
            await run(isInitialLaunch: true, isRescan: false, updateMode: nil)
            return
        }
        guard activePipelineIsInitialLaunch,
              let pipeline = activePipeline,
              pipeline.isCancelled,
              let settlement = activePipelineSettlement
        else { return }
        await settlement.value
        guard !Task.isCancelled, phase == .idle else { return }
        await run(isInitialLaunch: true, isRescan: false, updateMode: nil)
    }

    /// Rescan: a fresh login-shell capture and a fresh local inventory. Local facts only.
    public func rescan() async {
        await run(isInitialLaunch: false, isRescan: true, updateMode: nil)
    }

    /// Activation/wake maintenance is deliberately narrower than manual Rescan. It admits only
    /// from a stale local observation and refuses before invalidating any published evidence or
    /// pending presentation. The app owns this task, so closing the window cannot cancel it.
    public func refreshLocalInventoryIfStale() async {
        guard canBeginAutomaticRefresh else { return }
        let now = monotonicClock.now()
        guard automaticRefreshPolicy.beginAttempt(at: now, isBusy: isBusy) else { return }
        await run(
            isInitialLaunch: false,
            isRescan: true,
            updateMode: nil,
            owner: .automaticRefresh,
            preservePublishedFactsUntilAccepted: true
        )
    }

    /// The scheduler's read-only Check path. Its admission callback runs only after the shared
    /// operation/presentation/cache-clear gate passes and before `run` clears any published update
    /// state. A rejected trigger therefore has no visible or external effect.
    public func checkForUpdatesAutomatically(
        onAdmitted: @MainActor () -> Bool
    ) async -> ScheduledUpdateCheckDisposition {
        guard !Task.isCancelled else { return .cancelled }
        guard phase != .idle, canBeginAutomaticRefresh else { return .deferred }
        guard onAdmitted() else { return .cancelled }
        await run(
            isInitialLaunch: false,
            isRescan: false,
            updateMode: .checkUpdates,
            owner: .periodicUpdateCheck,
            preservePublishedFactsUntilAccepted: false
        )
        if Task.isCancelled { return .cancelled }
        return switch phase {
        case .ready: .completed
        case .failed: .failed
        case .idle, .loadingLocal, .localReady, .checkingUpdates, .verifyingOwnership:
            .cancelled
        }
    }

    /// A closing window may cancel only work it started. An app-owned activation scan is left to
    /// the app lifecycle registration, including while no main window exists.
    public func cancelWindowOwnedWork() async {
        guard activePipelineOwner == .window else { return }
        await cancel()
    }

    /// Check: fresh local facts published first, then the cache-eligible M6 probe.
    public func checkForUpdates() async {
        await run(isInitialLaunch: false, isRescan: false, updateMode: .checkUpdates)
    }

    /// Refresh: fresh local facts published first, then an M6 probe that bypasses the cache read.
    public func refreshUpdates() async {
        await run(isInitialLaunch: false, isRescan: false, updateMode: .refresh)
    }

    /// Clear the four owned cache documents. Repeat presses are ignored while the request is in
    /// flight; success, already-clear and partial/failure outcomes are reported truthfully.
    public func clearCachedMetadata() async {
        guard !isClearingCachedMetadata else { return }
        isClearingCachedMetadata = true
        cacheClearMessage = nil
        defer { isClearingCachedMetadata = false }

        let report = await service.clearCachedMetadata()
        guard report.admitted else {
            cacheClearMessage = "Another update stage is running; cached metadata was not cleared."
            return
        }
        if report.failed > 0 {
            let cleared = report.cleared
            cacheClearMessage = "Cleared \(cleared) cached document\(cleared == 1 ? "" : "s"); "
                + "\(report.failed) could not be removed."
        } else if report.cleared == 0 {
            cacheClearMessage = "Cached metadata was already clear."
        } else {
            cacheClearMessage = "Cached metadata cleared."
        }
    }

    // MARK: Terminal link (M17 §C)

    /// The one Terminal-link section state for this session. It is created on first use — when the
    /// Settings destination first renders the section — so launching, scanning, updating or opening
    /// the window never reads, creates, installs or removes a link, and no environment is resolved
    /// for it.
    @ObservationIgnored private var cliLinkSettingsStorage: CLILinkSettingsModel?

    /// True while the Terminal-link section is publishing or removing a link. It is reported by the
    /// section itself (never read from a presented view), so the window can refuse a Rescan, Check or
    /// menu action without initializing Settings.
    public private(set) var isCLILinkWorking: Bool = false

    /// The Terminal-link section's state, bound to the SAME session environment this model uses.
    /// There is no second resolver and no process PATH anywhere in the section; an explicit Rescan
    /// replaces the session value, and the section then reads the PATH the inventory reads. The
    /// production locations are derived once, on first use, never on every render pass.
    public func cliLinkSettings() -> CLILinkSettingsModel {
        if let existing = cliLinkSettingsStorage { return existing }
        return makeCLILinkSettings(
            service: CLILinkSettingsModel.defaultApplicationSupportDirectory().map {
                CLILinkService(applicationSupportDirectory: $0)
            },
            bundledCLIURL: CLILinkSettingsModel.defaultBundledCLIURL()
        )
    }

    /// The one wiring point for the section: this model's session environment, its admission rule and
    /// its working-state report. Tests reach it with a disposable service and command location; the
    /// production entry point derives the app's own Application Support leaf and bundled command.
    func makeCLILinkSettings(
        service: CLILinkService?,
        bundledCLIURL: URL?
    ) -> CLILinkSettingsModel {
        let created = CLILinkSettingsModel(
            environment: self.service.environment,
            service: service,
            bundledCLIURL: bundledCLIURL,
            admission: { [weak self] in self?.admitsCLILinkAction ?? false },
            onWorkingChanged: { [weak self] working in self?.isCLILinkWorking = working }
        )
        cliLinkSettingsStorage = created
        return created
    }

    /// Whether the window admits a Terminal-link mutation right now. The section checks this at
    /// action entry as well, so a press never interleaves with a Rescan or another inventory action.
    public var admitsCLILinkAction: Bool { !isBusy && !isCancelling && !isCLILinkWorking }

    /// Whether a fresh scan, update check or Refresh may start. A Terminal-link mutation holds this
    /// closed for its whole publication or removal, including from the toolbar, the menu bar and the
    /// periodic scheduler, so no PATH capture interleaves with link proof.
    public var admitsInventoryAction: Bool { !isBusy && !isCLILinkWorking }

    /// The only app entry point for explicit read-only ownership verification. It owns the same
    /// single pipeline slot as scan/update actions, so a conflicting action coalesces rather than
    /// interleaving, and it never clears update badges. Verification starts from the currently
    /// published selected entry and publishes only into that same entry while the selection and
    /// its observed target identity are unchanged.
    public func verifySelectedInstallation() async {
        guard !isCLILinkWorking else { return }
        invalidatePendingUpdate()
        guard activePipeline == nil, updatePipeline == nil, uninstallPipeline == nil else { return }
        guard let entry = selectedEntry,
              Self.observedSelection(entry.diagnostic) != nil
        else { return }

        generation &+= 1
        let generation = generation
        let registryID = entry.registryID
        let observedSelection = Self.observedSelection(entry.diagnostic)
        isCancelling = false
        phase = .verifyingOwnership

        let service = self.service
        let pipeline = Task { @MainActor [weak self] in
            guard let self else { return }
            let result = await service.verifyingOwnership(of: entry)
            guard generation == self.generation,
                  !Task.isCancelled,
                  self.phase == .verifyingOwnership,
                  result.registryID == registryID,
                  self.selectedRegistryID == registryID,
                  let current = self.selectedEntry,
                  current.registryID == registryID,
                  Self.observedSelection(current.diagnostic) == observedSelection
            else { return }
            self.publishOwnership(result, for: registryID)
            self.phase = .ready
            self.isCancelling = false
        }
        activePipeline = pipeline
        activePipelineOwner = .window
        await withTaskCancellationHandler {
            await pipeline.value
        } onCancel: {
            pipeline.cancel()
        }

        let cancelled = pipeline.isCancelled || Task.isCancelled
        if generation == self.generation {
            activePipeline = nil
            activePipelineOwner = nil
        }
        guard cancelled else {
            // A non-cancelled verification that could not publish (for example, its selected
            // target changed) still settles the phase; it must never leave the window busy.
            if generation == self.generation, phase == .verifyingOwnership {
                phase = snapshot == nil ? .idle : .ready
                isCancelling = false
            }
            return
        }
        invalidate(generation: generation)
        if phase == .verifyingOwnership {
            phase = snapshot == nil ? .idle : .ready
        }
        isCancelling = false
    }

    /// Freshly prepares the selected update, whichever manager's verified result occupies the
    /// Update slot. The preparation stays in one pending slot; any selection/filter/scan/check/
    /// refresh/verify action invalidates it without mutation.
    public func prepareSelectedUpdate() async {
        guard !isCLILinkWorking else { return }
        invalidatePendingUpdate()
        guard activePipeline == nil, updatePipeline == nil, uninstallPipeline == nil else { return }
        guard let entry = selectedEntry,
              case .updateAvailable = entry.updateStatus
        else { return }

        if entry.update?.npmPackage != nil {
            guard entry.definition.acceptedOperations.contains(.npmUpdate) else {
                installUpdatePresentation(unavailable: .npm(.operationNotAccepted))
                return
            }
            updateGeneration &+= 1
            let generation = updateGeneration
            let registryID = entry.registryID
            let observed = Self.observedSelection(entry.diagnostic)
            installUpdatePresentation()
            isCancelling = false
            isPreparingUpdate = true
            let service = self.service
            let pipeline = Task { @MainActor [weak self] in
                guard let self else { return }
                let result = await service.prepareUpdate(for: entry)
                guard generation == self.updateGeneration,
                      !Task.isCancelled,
                      self.selectedRegistryID == registryID,
                      self.selectedEntry?.registryID == registryID,
                      let current = self.selectedEntry,
                      Self.observedSelection(current.diagnostic) == observed
                else {
                    if case .ready(let preparation) = result { _ = service.cancelUpdate(preparation) }
                    return
                }
                switch result {
                case .ready(let preparation):
                    self.installUpdatePresentation(
                        preparation: .npm(preparation),
                        preview: .npm(preparation.preview)
                    )
                case .unavailable(let reason):
                    self.installUpdatePresentation(unavailable: .npm(reason))
                }
            }
            await joinUpdatePipeline(pipeline, generation: generation)
            return
        }

        guard let kind = ManagementPresentation.verifiedHomebrewUpdateKind(entry) else {
            if ManagementPresentation.uvToolUpdateContext(entry) {
                await prepareSelectedUvToolUpdate(for: entry)
            }
            return
        }
        switch kind {
        case .formula:
            guard entry.definition.acceptedOperations.contains(.homebrewFormulaUpdate) else {
                installUpdatePresentation(unavailable: .formula(.operationNotAccepted))
                return
            }
        case .cask:
            guard entry.definition.acceptedOperations.contains(.homebrewCaskUpdate) else {
                installUpdatePresentation(unavailable: .cask(.operationNotAccepted))
                return
            }
        }

        updateGeneration &+= 1
        let generation = updateGeneration
        let registryID = entry.registryID
        let observed = Self.observedSelection(entry.diagnostic)
        installUpdatePresentation()
        isCancelling = false
        isPreparingUpdate = true
        let service = self.service
        let pipeline = Task { @MainActor [weak self] in
            guard let self else { return }
            switch kind {
            case .formula:
                let result = await service.prepareFormulaUpdate(for: entry)
                guard generation == self.updateGeneration,
                      !Task.isCancelled,
                      self.selectedRegistryID == registryID,
                      self.selectedEntry?.registryID == registryID,
                      let current = self.selectedEntry,
                      Self.observedSelection(current.diagnostic) == observed
                else {
                    if case .ready(let preparation) = result {
                        _ = service.cancelFormulaUpdate(preparation)
                    }
                    return
                }
                switch result {
                case .ready(let preparation):
                    self.installUpdatePresentation(
                        preparation: .formula(preparation),
                        preview: .formula(preparation.preview)
                    )
                case .unavailable(let reason):
                    self.installUpdatePresentation(unavailable: .formula(reason))
                }
            case .cask:
                let result = await service.prepareCaskUpdate(for: entry)
                guard generation == self.updateGeneration,
                      !Task.isCancelled,
                      self.selectedRegistryID == registryID,
                      self.selectedEntry?.registryID == registryID,
                      let current = self.selectedEntry,
                      Self.observedSelection(current.diagnostic) == observed
                else {
                    if case .ready(let preparation) = result {
                        _ = service.cancelCaskUpdate(preparation)
                    }
                    return
                }
                switch result {
                case .ready(let preparation):
                    self.installUpdatePresentation(
                        preparation: .cask(preparation),
                        preview: .cask(preparation.preview)
                    )
                case .unavailable(let reason):
                    self.installUpdatePresentation(unavailable: .cask(reason))
                }
            }
        }
        await joinUpdatePipeline(pipeline, generation: generation)
    }

    /// Freshly prepares the selected uv tool Update in the slot its caller already acquired. The
    /// grant is checked before the pipeline starts, so an ungranted operation performs no scan,
    /// query or claim; the service re-checks it beside the clicked, freshly rescanned selection.
    private func prepareSelectedUvToolUpdate(for entry: InventoryEntry) async {
        guard entry.definition.acceptedOperations.contains(.uvToolUpdate) else {
            installUpdatePresentation(unavailable: .uvTool(.operationNotAccepted))
            return
        }
        updateGeneration &+= 1
        let generation = updateGeneration
        let registryID = entry.registryID
        let observed = Self.observedSelection(entry.diagnostic)
        installUpdatePresentation()
        isCancelling = false
        isPreparingUpdate = true
        let service = self.service
        let pipeline = Task { @MainActor [weak self] in
            guard let self else { return }
            let result = await service.prepareUvToolUpdate(for: entry)
            guard generation == self.updateGeneration,
                  !Task.isCancelled,
                  self.selectedRegistryID == registryID,
                  self.selectedEntry?.registryID == registryID,
                  let current = self.selectedEntry,
                  Self.observedSelection(current.diagnostic) == observed
            else {
                if case .ready(let preparation) = result {
                    _ = service.cancelUvToolUpdate(preparation)
                }
                return
            }
            switch result {
            case .ready(let preparation):
                self.installUpdatePresentation(
                    preparation: .uvTool(preparation),
                    preview: .uvTool(preparation.preview)
                )
            case .unavailable(let reason):
                self.installUpdatePresentation(unavailable: .uvTool(reason))
            }
        }
        await joinUpdatePipeline(pipeline, generation: generation)
    }

    /// Joins one preparation pipeline and settles the shared slot without ever cancelling an
    /// already-executing mutation.
    private func joinUpdatePipeline(_ pipeline: Task<Void, Never>, generation: UInt64) async {
        updatePipeline = pipeline
        await withTaskCancellationHandler {
            await pipeline.value
        } onCancel: {
            pipeline.cancel()
        }
        if generation == self.updateGeneration {
            updatePipeline = nil
            isPreparingUpdate = false
        }
        if generation == self.updateGeneration, isCancelling {
            cancelPendingUpdatePreparation()
            phase = snapshot == nil ? .idle : .localReady
            isCancelling = false
        }
    }

    /// Consumes the pending preparation and executes the one confirmed mutation. The service
    /// returns a fresh local snapshot after Core's mandatory reconciliation.
    ///
    /// The confirmed preparation must still be the presentation the sheet reviewed: a superseded
    /// Confirm (`token` no longer current) launches nothing and leaves the replacement pending.
    public func confirmSelectedUpdate(presenting token: OperationPresentationToken) async {
        guard token == updatePresentationToken,
              activePipeline == nil, updatePipeline == nil, uninstallPipeline == nil,
              uninstallPreparation == nil,
              let preparation = updatePreparation
        else { return }
        updateGeneration &+= 1
        let generation = updateGeneration
        // The reviewed preparation is consumed; the reviewed preview stays on screen so the
        // executing sheet cannot disappear between Confirm and its result.
        updatePreparation = nil
        updateOutcome = nil
        updateUnavailableReason = nil
        isCancelling = false
        isExecutingUpdate = true
        let service = self.service
        let pipeline = Task { @MainActor [weak self] in
            guard let self else { return }
            let result: (outcome: UpdateOutcomeSlot, snapshot: InventorySnapshot?)
            switch preparation {
            case .npm(let preparation):
                let value = await service.executeUpdate(preparation)
                result = (.npm(value.outcome), value.snapshot)
            case .formula(let preparation):
                let value = await service.executeFormulaUpdate(preparation)
                result = (.formula(value.outcome), value.snapshot)
            case .cask(let preparation):
                let value = await service.executeCaskUpdate(preparation)
                result = (.cask(value.outcome), value.snapshot)
            case .uvTool(let preparation):
                let value = await service.executeUvToolUpdate(preparation)
                result = (.uvTool(value.outcome), value.snapshot)
            }
            guard generation == self.updateGeneration else { return }
            self.installUpdatePresentation(preview: self.updatePreview, outcome: result.outcome)
            if let snapshot = result.snapshot {
                self.publishFreshSnapshot(snapshot, observedAt: service.clock())
            } else if case .uvTool(let outcome) = result.outcome, outcome.processStarted {
                self.clearOwnership(for: outcome.preview.registryID, includingUpdate: true)
            }
            self.isExecutingUpdate = false
            self.isCancelling = false
        }
        updatePipeline = pipeline
        await withTaskCancellationHandler {
            await pipeline.value
        } onCancel: {
            pipeline.cancel()
        }
        if generation == self.updateGeneration {
            updatePipeline = nil
            isExecutingUpdate = false
        }
        if generation == self.updateGeneration, isCancelling {
            phase = snapshot == nil ? .idle : .localReady
            isCancelling = false
        }
    }

    /// Cancels a pending preview with zero mutation, or interrupts and joins a launched operation.
    ///
    /// `token` nil means the window is going away: whatever this view model currently owns is
    /// cancelled and joined, reconciliation included. A non-nil token acts only while the
    /// presentation it was minted for is still on screen, so a stale Cancel cannot touch a
    /// replacement.
    public func cancelUpdate(presenting token: OperationPresentationToken?) async {
        if let token, token != updatePresentationToken { return }
        if let pipeline = updatePipeline {
            isCancelling = true
            pipeline.cancel()
            await pipeline.value
            if pipeline.isCancelled || Task.isCancelled {
                if isPreparingUpdate { cancelPendingUpdatePreparation() }
                if isPreparingUpdate { phase = snapshot == nil ? .idle : .localReady }
                if isPreparingUpdate { clearUpdatePresentation() }
                isPreparingUpdate = false
                isCancelling = false
            }
            return
        }
        cancelPendingUpdatePreparation()
        clearUpdatePresentation()
        if phase == .ready || phase == .localReady { phase = snapshot == nil ? .idle : .ready }
        isCancelling = false
    }

    /// Closes the native update sheet. A pending preview is released; an executing operation is
    /// cancelled and joins through `cancelUpdate`. Acts only while the presentation the token was
    /// minted for is still on screen.
    public func dismissUpdate(presenting token: OperationPresentationToken) {
        guard token == updatePresentationToken else { return }
        if updatePipeline != nil {
            Task { @MainActor in await self.cancelUpdate(presenting: token) }
            return
        }
        cancelPendingUpdatePreparation()
        clearUpdatePresentation()
    }

    /// Releases the pending Update preparation, whichever manager owns it, without launching a
    /// process. The slot is cleared only after the preparation's own cancellation call.
    private func cancelPendingUpdatePreparation() {
        guard let preparation = updatePreparation else { return }
        switch preparation {
        case .npm(let preparation):
            _ = service.cancelUpdate(preparation)
        case .formula(let preparation):
            _ = service.cancelFormulaUpdate(preparation)
        case .cask(let preparation):
            _ = service.cancelCaskUpdate(preparation)
        case .uvTool(let preparation):
            _ = service.cancelUvToolUpdate(preparation)
        }
        updatePreparation = nil
    }

    /// Freshly prepares the selected Uninstall for the manager this entry's own exact verification
    /// proves and the registry declares. The affordance model offers the control by the same
    /// predicate (`ManagementPresentation.exactVerifiedManager`), so the offered control and the
    /// started preparation always name the same manager and selection; Core repeats full live
    /// verification and never trusts the observation.
    public func prepareSelectedUninstall() async {
        guard !isCLILinkWorking else { return }
        invalidatePendingUpdate()
        guard activePipeline == nil, updatePipeline == nil, uninstallPipeline == nil else { return }
        guard let entry = selectedEntry,
              let manager = ManagementPresentation.exactVerifiedManager(entry: entry)
        else { return }

        // The single actor slot was acquired above; each helper only states its own operation.
        switch manager {
        case .npm:
            guard entry.definition.acceptedOperations.contains(.npmUninstall) else {
                installUninstallPresentation(unavailable: .npm(.operationNotAccepted))
                return
            }
            await prepareNpmUninstall(for: entry)
        case .homebrewFormula:
            guard entry.definition.acceptedOperations.contains(.homebrewFormulaUninstall) else {
                installUninstallPresentation(unavailable: .formula(.operationNotAccepted))
                return
            }
            await prepareFormulaUninstall(for: entry)
        case .homebrewCask:
            guard entry.definition.acceptedOperations.contains(.homebrewCaskUninstall) else {
                installUninstallPresentation(unavailable: .cask(.operationNotAccepted))
                return
            }
            await prepareCaskUninstall(for: entry)
        case .uvTool:
            guard entry.definition.acceptedOperations.contains(.uvToolUninstall) else {
                installUninstallPresentation(unavailable: .uvTool(.operationNotAccepted))
                return
            }
            await prepareUvToolUninstall(for: entry)
        case .pip:
            // Pip has no mutation vocabulary (D-021); it stays read-only by construction.
            return
        }
    }

    /// Starts one npm Uninstall preparation pipeline in the slot its caller already acquired.
    private func prepareNpmUninstall(for entry: InventoryEntry) async {
        uninstallGeneration &+= 1
        let generation = uninstallGeneration
        let registryID = entry.registryID
        let observed = Self.observedSelection(entry.diagnostic)
        installUninstallPresentation()
        isCancelling = false
        isPreparingUninstall = true
        let service = self.service
        let pipeline = Task { @MainActor [weak self] in
            guard let self else { return }
            let result = await service.prepareUninstall(for: entry)
            guard generation == self.uninstallGeneration,
                  !Task.isCancelled,
                  self.selectedRegistryID == registryID,
                  self.selectedEntry?.registryID == registryID,
                  let current = self.selectedEntry,
                  Self.observedSelection(current.diagnostic) == observed
            else {
                if case .ready(let preparation) = result { _ = service.cancelUninstall(preparation) }
                return
            }
            switch result {
            case .ready(let preparation):
                self.installUninstallPresentation(
                    preparation: .npm(preparation),
                    preview: .npm(preparation.preview)
                )
            case .unavailable(let reason):
                self.installUninstallPresentation(unavailable: .npm(reason))
            }
        }
        await joinUninstallPipeline(pipeline, generation: generation)
    }

    private func prepareFormulaUninstall(for entry: InventoryEntry) async {
        uninstallGeneration &+= 1
        let generation = uninstallGeneration
        let registryID = entry.registryID
        let observed = Self.observedSelection(entry.diagnostic)
        installUninstallPresentation()
        isCancelling = false
        isPreparingUninstall = true
        let service = self.service
        let pipeline = Task { @MainActor [weak self] in
            guard let self else { return }
            let result = await service.prepareFormulaUninstall(for: entry)
            guard generation == self.uninstallGeneration,
                  !Task.isCancelled,
                  self.selectedRegistryID == registryID,
                  self.selectedEntry?.registryID == registryID,
                  let current = self.selectedEntry,
                  Self.observedSelection(current.diagnostic) == observed
            else {
                if case .ready(let preparation) = result {
                    _ = service.cancelFormulaUninstall(preparation)
                }
                return
            }
            switch result {
            case .ready(let preparation):
                self.installUninstallPresentation(
                    preparation: .formula(preparation),
                    preview: .formula(preparation.preview)
                )
            case .unavailable(let reason):
                self.installUninstallPresentation(unavailable: .formula(reason))
            }
        }
        await joinUninstallPipeline(pipeline, generation: generation)
    }

    private func prepareCaskUninstall(for entry: InventoryEntry) async {
        uninstallGeneration &+= 1
        let generation = uninstallGeneration
        let registryID = entry.registryID
        let observed = Self.observedSelection(entry.diagnostic)
        installUninstallPresentation()
        isCancelling = false
        isPreparingUninstall = true
        let service = self.service
        let pipeline = Task { @MainActor [weak self] in
            guard let self else { return }
            let result = await service.prepareCaskUninstall(for: entry)
            guard generation == self.uninstallGeneration,
                  !Task.isCancelled,
                  self.selectedRegistryID == registryID,
                  self.selectedEntry?.registryID == registryID,
                  let current = self.selectedEntry,
                  Self.observedSelection(current.diagnostic) == observed
            else {
                if case .ready(let preparation) = result {
                    _ = service.cancelCaskUninstall(preparation)
                }
                return
            }
            switch result {
            case .ready(let preparation):
                self.installUninstallPresentation(
                    preparation: .cask(preparation),
                    preview: .cask(preparation.preview)
                )
            case .unavailable(let reason):
                self.installUninstallPresentation(unavailable: .cask(reason))
            }
        }
        await joinUninstallPipeline(pipeline, generation: generation)
    }

    /// Starts one uv tool Uninstall preparation pipeline in the slot its caller already acquired.
    private func prepareUvToolUninstall(for entry: InventoryEntry) async {
        uninstallGeneration &+= 1
        let generation = uninstallGeneration
        let registryID = entry.registryID
        let observed = Self.observedSelection(entry.diagnostic)
        installUninstallPresentation()
        isCancelling = false
        isPreparingUninstall = true
        let service = self.service
        let pipeline = Task { @MainActor [weak self] in
            guard let self else { return }
            let result = await service.prepareUvToolUninstall(for: entry)
            guard generation == self.uninstallGeneration,
                  !Task.isCancelled,
                  self.selectedRegistryID == registryID,
                  self.selectedEntry?.registryID == registryID,
                  let current = self.selectedEntry,
                  Self.observedSelection(current.diagnostic) == observed
            else {
                if case .ready(let preparation) = result {
                    _ = service.cancelUvToolUninstall(preparation)
                }
                return
            }
            switch result {
            case .ready(let preparation):
                self.installUninstallPresentation(
                    preparation: .uvTool(preparation),
                    preview: .uvTool(preparation.preview)
                )
            case .unavailable(let reason):
                self.installUninstallPresentation(unavailable: .uvTool(reason))
            }
        }
        await joinUninstallPipeline(pipeline, generation: generation)
    }

    /// Joins one uninstall preparation pipeline and settles the shared slot.
    private func joinUninstallPipeline(_ pipeline: Task<Void, Never>, generation: UInt64) async {
        uninstallPipeline = pipeline
        await withTaskCancellationHandler {
            await pipeline.value
        } onCancel: {
            pipeline.cancel()
        }
        if generation == self.uninstallGeneration {
            uninstallPipeline = nil
            isPreparingUninstall = false
        }
        if generation == self.uninstallGeneration, isCancelling {
            cancelPendingUninstallPreparation()
            phase = snapshot == nil ? .idle : .localReady
            isCancelling = false
        }
    }

    /// Consumes the pending Uninstall preparation and executes the one confirmed removal. The
    /// confirmed preparation must still be the presentation the sheet reviewed: a superseded
    /// Confirm launches nothing and leaves the replacement pending.
    public func confirmSelectedUninstall(presenting token: OperationPresentationToken) async {
        guard token == uninstallPresentationToken,
              activePipeline == nil, updatePipeline == nil, uninstallPipeline == nil,
              updatePreparation == nil,
              let preparation = uninstallPreparation
        else { return }
        uninstallGeneration &+= 1
        let generation = uninstallGeneration
        let registryID = preparation.preview.registryID
        // The reviewed preparation is consumed; the reviewed preview stays on screen so the
        // executing sheet cannot disappear between Confirm and its result.
        uninstallPreparation = nil
        uninstallOutcome = nil
        uninstallUnavailableReason = nil
        isCancelling = false
        isExecutingUninstall = true
        let service = self.service
        let pipeline = Task { @MainActor [weak self] in
            guard let self else { return }
            let result: (outcome: UninstallOutcomeSlot, snapshot: InventorySnapshot?, launched: Bool)
            switch preparation {
            case .npm(let preparation):
                let value = await service.executeUninstall(preparation)
                result = (.npm(value.outcome), value.snapshot, value.outcome.processStarted)
            case .formula(let preparation):
                let value = await service.executeFormulaUninstall(preparation)
                result = (
                    .formula(value.outcome), value.snapshot, value.outcome.processStarted
                )
            case .cask(let preparation):
                let value = await service.executeCaskUninstall(preparation)
                result = (.cask(value.outcome), value.snapshot, value.outcome.processStarted)
            case .uvTool(let preparation):
                let value = await service.executeUvToolUninstall(preparation)
                result = (.uvTool(value.outcome), value.snapshot, value.outcome.processStarted)
            }
            guard generation == self.uninstallGeneration else { return }
            self.installUninstallPresentation(
                preview: self.uninstallPreview,
                outcome: result.outcome
            )
            if let snapshot = result.snapshot {
                self.publishFreshSnapshot(snapshot, observedAt: service.clock())
            } else if result.launched {
                // A launched removal must not leave the destructive action armed when the
                // post-launch rescan failed or was cancelled. Clear only this entry's observation.
                self.clearOwnership(for: registryID, includingUpdate: result.outcome.kind == .uvTool)
            }
            self.isExecutingUninstall = false
            self.isCancelling = false
        }
        uninstallPipeline = pipeline
        await withTaskCancellationHandler {
            await pipeline.value
        } onCancel: {
            pipeline.cancel()
        }
        if generation == self.uninstallGeneration {
            uninstallPipeline = nil
            isExecutingUninstall = false
        }
        if generation == self.uninstallGeneration, isCancelling {
            phase = snapshot == nil ? .idle : .localReady
            isCancelling = false
        }
    }

    /// Cancels a pending Uninstall preview with zero mutation, or interrupts and joins a launched
    /// operation. `token` nil means the window is going away; a non-nil token acts only while the
    /// presentation it was minted for is still on screen.
    public func cancelUninstall(presenting token: OperationPresentationToken?) async {
        if let token, token != uninstallPresentationToken { return }
        if let pipeline = uninstallPipeline {
            isCancelling = true
            pipeline.cancel()
            await pipeline.value
            if pipeline.isCancelled || Task.isCancelled {
                if isPreparingUninstall { cancelPendingUninstallPreparation() }
                if isPreparingUninstall { phase = snapshot == nil ? .idle : .localReady }
                if isPreparingUninstall { clearUninstallPresentation() }
                isPreparingUninstall = false
                isCancelling = false
            }
            return
        }
        cancelPendingUninstallPreparation()
        clearUninstallPresentation()
        if phase == .ready || phase == .localReady { phase = snapshot == nil ? .idle : .ready }
        isCancelling = false
    }

    /// Closes the native Uninstall sheet. A pending preview is released; an executing operation is
    /// cancelled and joins through `cancelUninstall`. Acts only while the presentation the token was
    /// minted for is still on screen.
    public func dismissUninstall(presenting token: OperationPresentationToken) {
        guard token == uninstallPresentationToken else { return }
        if uninstallPipeline != nil {
            Task { @MainActor in await self.cancelUninstall(presenting: token) }
            return
        }
        cancelPendingUninstallPreparation()
        clearUninstallPresentation()
    }

    /// Releases the pending Uninstall preparation, whichever manager owns it, without launching a
    /// process.
    private func cancelPendingUninstallPreparation() {
        guard let preparation = uninstallPreparation else { return }
        switch preparation {
        case .npm(let preparation):
            _ = service.cancelUninstall(preparation)
        case .formula(let preparation):
            _ = service.cancelFormulaUninstall(preparation)
        case .cask(let preparation):
            _ = service.cancelCaskUninstall(preparation)
        case .uvTool(let preparation):
            _ = service.cancelUvToolUninstall(preparation)
        }
        uninstallPreparation = nil
    }

    /// Invalidates a pending preview on any competing selection/filter/scan/check/refresh/verify.
    private func invalidatePendingUpdate() {
        if isTearingDownMutation { return }
        // A launched mutation is not a pending preview. Its outcome is bound to its own registry
        // ID and its snapshot is the whole-inventory reconciliation, so a competing selection or
        // filter must not cancel it or discard those facts. The busy slot still blocks new actions
        // until this pipeline joins; teardown is only for an unconsumed preparation.
        if isExecutingUpdate || isExecutingUninstall { return }
        let update = updatePipeline
        let uninstall = uninstallPipeline
        guard update != nil || uninstall != nil else {
            cancelPendingUpdatePreparation()
            cancelPendingUninstallPreparation()
            clearUpdatePresentation()
            clearUninstallPresentation()
            return
        }
        updateGeneration &+= 1
        uninstallGeneration &+= 1
        isTearingDownMutation = true
        isCancelling = true
        update?.cancel()
        uninstall?.cancel()
        cancelPendingUpdatePreparation()
        cancelPendingUninstallPreparation()
        clearUpdatePresentation()
        clearUninstallPresentation()
        // Keep one joined teardown task in the update slot so no new mutation can install while
        // either old pipeline is still finishing its bounded cleanup.
        uninstallPipeline = nil
        updatePipeline = Task { @MainActor [weak self] in
            await update?.value
            await uninstall?.value
            guard let self else { return }
            self.updatePipeline = nil
            self.isTearingDownMutation = false
            self.isPreparingUpdate = false
            self.isExecutingUpdate = false
            self.isPreparingUninstall = false
            self.isExecutingUninstall = false
            self.isCancelling = false
            self.phase = self.snapshot == nil ? .idle : .localReady
        }
    }

    // MARK: The pipeline

    /// Opens one action and awaits its single pipeline. A call that arrives while a pipeline owns
    /// the slot coalesces: the running action's phase and badges are left untouched.
    ///
    /// The caller that opened the pipeline owns its lifetime: cancelling the caller's task cancels
    /// this pipeline, so a SwiftUI `.task` disappearing stops the scan instead of leaving it
    /// running unattended. A cancelled action then settles without publishing: the slot is released,
    /// its identity is voided, and neither a partial snapshot nor a cancellation failure reaches the
    /// window. Cancellation itself is not a failure state — the caller's own task carries it.
    private func run(isInitialLaunch: Bool, isRescan: Bool, updateMode: UpdateProbeMode?) async {
        await run(
            isInitialLaunch: isInitialLaunch,
            isRescan: isRescan,
            updateMode: updateMode,
            owner: .window,
            preservePublishedFactsUntilAccepted: false
        )
    }

    private func run(
        isInitialLaunch: Bool,
        isRescan: Bool,
        updateMode: UpdateProbeMode?,
        owner: PipelineOwner,
        preservePublishedFactsUntilAccepted: Bool
    ) async {
        // A Terminal-link mutation owns the filesystem for its whole publication or removal. The check
        // runs BEFORE any published evidence is invalidated, so a refused Rescan or Check has no
        // visible effect at all.
        guard !isCLILinkWorking else {
            if owner == .automaticRefresh { automaticRefreshPolicy.finishAttempt() }
            return
        }
        if owner == .window { invalidatePendingUpdate() }
        guard activePipeline == nil, updatePipeline == nil, uninstallPipeline == nil else {
            if owner == .automaticRefresh { automaticRefreshPolicy.finishAttempt() }
            return
        }

        generation &+= 1
        let generation = generation
        if isInitialLaunch {
            beginSavedInventoryRead(for: generation)
        } else {
            // A user action that supersedes startup may not be overwritten by a delayed display
            // read. Live facts still replace the cached summary only when accepted below.
            cancelSavedInventoryRead()
        }
        // Every new action clears the previous verified update results and the previous failure
        // report BEFORE the scan: an old badge must never look like this action's result, and an old
        // error must not be presented as current while the new local facts are still loading.
        if !preservePublishedFactsUntilAccepted { publishClearedUpdates() }
        freshnessFailure = nil
        updateFailure = nil
        isCancelling = false
        if updateMode != nil { isUpdateCheckInProgress = true }
        phase = isInitialLaunch || owner == .automaticRefresh ? .loadingLocal : .checkingUpdates

        let service = self.service
        let pipeline = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.runPipeline(
                generation: generation,
                isInitialLaunch: isInitialLaunch,
                isRescan: isRescan,
                updateMode: updateMode,
                owner: owner,
                service: service
            )
        }
        activePipeline = pipeline
        activePipelineOwner = owner
        activePipelineIsInitialLaunch = isInitialLaunch
        // Releasing the slot and settling the phase happens in its own task, not on the caller's:
        // the caller joins it (a cancelled caller must still be able to reach the cleanup), and a
        // window reopening during a cancelled startup can join exactly this settlement too. The
        // task is unstructured, so the caller's cancellation never abandons the cleanup it owes.
        let settlement = Task { @MainActor [weak self] in
            await pipeline.value
            guard let self else { return }
            self.settleRun(
                generation: generation,
                pipeline: pipeline,
                isInitialLaunch: isInitialLaunch,
                updateMode: updateMode,
                owner: owner
            )
        }
        activePipelineSettlement = settlement
        // The cancellation handler forwards THIS caller's cancellation to the pipeline it opened.
        // It runs synchronously on the cancelling thread and touches no actor state — `Task.cancel()`
        // is thread-safe and the pipeline observes it at its next suspension — so no isolated state
        // is accessed from `onCancel`.
        //
        // The join must stay reachable from a cancelled caller (otherwise the abandoned pipeline
        // would hold the slot). `Task<Void, Never>.value` is non-throwing — its failure type is
        // `Never` — so this action's non-throwing surface is preserved without a `try`/`catch`:
        // there is no error to absorb and none to rethrow, and a cancelled caller simply holds its
        // own cancellation from the task that was cancelled.
        await withTaskCancellationHandler {
            await settlement.value
        } onCancel: {
            pipeline.cancel()
        }
    }

    /// Releases one settled scan pipeline's slot and settles the visible phase. Runs on the
    /// main actor from the pipeline's own settlement task, so its state changes are one synchronous
    /// step and a waiter that observes a non-idle phase always has a settlement left to join.
    private func settleRun(
        generation: UInt64,
        pipeline: Task<Void, Never>,
        isInitialLaunch: Bool,
        updateMode: UpdateProbeMode?,
        owner: PipelineOwner
    ) {
        // The pipeline's own cancellation state is authoritative: it is set whether this
        // caller's task was cancelled (the window's `.task` went away) or the pipeline was
        // cancelled explicitly through `cancel()`.
        let cancelled = pipeline.isCancelled
        // Only the owning action clears the slot; a superseded action cannot release a newer one.
        if generation == self.generation {
            activePipeline = nil
            activePipelineOwner = nil
            activePipelineSettlement = nil
            activePipelineIsInitialLaunch = false
            if updateMode != nil { isUpdateCheckInProgress = false }
        }

        // A cancelled action settles by cancellation, never by failure: no obsolete snapshot and no
        // freshness error is published for it, and its identity is voided so a late completion from
        // the abandoned pipeline cannot publish either. There is nothing to rethrow — this action's
        // surface is non-throwing (the window's `.task` closure cannot throw) and the caller already
        // holds its own cancellation from the task that was cancelled.
        guard !cancelled else {
            cancelSavedInventoryRead()
            invalidate(generation: generation)
            if owner == .automaticRefresh {
                // A fresh capture may already have replaced the session environment before the
                // bounded scan observed cancellation. Keep visible local diagnostics, but revoke
                // evidence that depended on the previous session environment.
                disarmEnvironmentBoundEvidence()
                automaticRefreshPolicy.finishAttempt()
            }
            // Cancellation cleanup settles the visible phase rather than leaving the window
            // mid-load. An action cancelled before its local facts existed has nothing to show but
            // the initial state; one cancelled after they were published keeps them, because those
            // facts are still true and were already on screen.
            switch phase {
            case .loadingLocal, .checkingUpdates, .verifyingOwnership:
                phase = snapshot == nil ? .idle : .localReady
            case .idle, .localReady, .ready, .failed:
                break
            }
            if isInitialLaunch, snapshot == nil, savedInventory == nil {
                // A later explicit initial launch may retry a read that was cancelled before any
                // display summary was obtained.
                savedInventoryReadStarted = false
                savedInventoryReadBaseGeneration = nil
                savedInventoryReadLaunchGeneration = nil
            }
            return
        }
        if owner == .automaticRefresh { automaticRefreshPolicy.finishAttempt() }
    }

    /// Cancels the action that currently owns the pipeline and waits for it, so a window going away
    /// leaves no scan running behind it and no snapshot from the cancelled action is published.
    /// Cancelling an idle view-model does nothing; it never starts a pipeline. A live presentation
    /// is cancelled regardless of which sheet minted it — this is the window's own teardown.
    public func cancel() async {
        let canRetryStartupRead = activePipeline == nil
            && phase == .idle
            && snapshot == nil
            && savedInventory == nil
        cancelSavedInventoryRead()
        if canRetryStartupRead { savedInventoryReadStarted = false }
        if updatePipeline != nil {
            await cancelUpdate(presenting: nil)
            return
        }
        if uninstallPipeline != nil {
            await cancelUninstall(presenting: nil)
            return
        }
        guard let pipeline = activePipeline else { return }
        if phase == .verifyingOwnership { isCancelling = true }
        pipeline.cancel()
        // A scan opened by `run` settles (and frees the slot) in its settlement task; an ownership
        // verification has none and is joined directly.
        if let settlement = activePipelineSettlement {
            await settlement.value
        } else {
            await pipeline.value
        }
    }

    /// Voids one action's identity. A pipeline that already observed the cancellation publishes
    /// nothing further, because every publication is guarded by the generation check.
    private func invalidate(generation: UInt64) {
        guard generation == self.generation else { return }
        self.generation &+= 1
    }

    /// The pipeline body. Every terminal path runs after the service call it started has returned,
    /// so nothing here abandons in-flight bounded scanning work: the service itself waits for its
    /// current bounded tool scan before reporting a cancellation.
    private func runPipeline(
        generation: UInt64,
        isInitialLaunch: Bool,
        isRescan: Bool,
        updateMode: UpdateProbeMode?,
        owner: PipelineOwner,
        service: InventoryService
    ) async {
        if Task.isCancelled || generation != self.generation { return }

        do {
            let local = isRescan
                ? try await service.refreshedLocalSnapshot()
                : try await service.localSnapshot()

            // Obsolete generations publish nothing at all — not even the local batch.
            guard generation == self.generation, !Task.isCancelled else { return }
            self.publishFreshSnapshot(local, observedAt: service.clock())
            if (isInitialLaunch || isRescan) && !local.isDegradedEnvironment {
                automaticRefreshPolicy.recordCaptureBackedScan(at: monotonicClock.now())
            }
            self.phase = .localReady
        } catch {
            // An obsolete action's error is not this action's error — and a cancellation is not a
            // failure at all: the abandoned action publishes no freshness error for the window.
            guard generation == self.generation, !Task.isCancelled else { return }
            if isRescan && owner == .automaticRefresh { disarmEnvironmentBoundEvidence() }
            self.freshnessFailure = Failure(error: error)
            if updateMode != nil {
                self.lastUpdateCheckObservation = InventoryUpdateCheckObservation(
                    finishedAt: service.clock(),
                    outcome: .failed
                )
            }
            self.phase = .failed
            return
        }

        guard let updateMode else {
            self.phase = .ready
            return
        }

        guard let local = snapshot else { return }
        self.phase = .checkingUpdates
        if Task.isCancelled || generation != self.generation { return }

        // The M6 probe reads the CURRENT session environment (the service's own rule), so Check and
        // Refresh act on exactly the environment the published local facts came from.
        let probed = await service.applyingUpdates(to: local, mode: updateMode)
        guard generation == self.generation, !Task.isCancelled else { return }

        // A neutral probe outcome is not a failure: M6 reports per-tool typed reasons, and those
        // reasons are exactly what the window must keep showing.
        self.publish(probed, updateFailure: nil)
        // The just-published probe snapshot is this check's own basis, so its coverage is captured
        // here rather than re-read from whatever the live snapshot says later.
        self.lastUpdateCheckObservation = InventoryUpdateCheckObservation(
            finishedAt: service.clock(),
            outcome: .completed,
            coverage: self.snapshot?.updateAnswerCoverage
        )
        self.phase = .ready
    }

    /// Publishes a snapshot and reconciles selection by registry ID. The previous selected ID is
    /// preserved when it still exists; otherwise the first entry is chosen, or nil when the
    /// snapshot is empty.
    private func publish(_ snapshot: InventorySnapshot, updateFailure: Failure?) {
        cancelSavedInventoryRead()
        savedInventory = nil
        savedInventoryDisplayNames = []
        savedInventoryNamesResolved = false
        self.snapshot = snapshot
        self.updateFailure = updateFailure
        self.freshnessFailure = nil
        reconcileSelection()
    }

    /// Starts the saved read beside the live scan. A cache result may publish only while the
    /// original launch is still current and no accepted live snapshot exists.
    private func beginSavedInventoryRead(for launchGeneration: UInt64?) {
        guard let store = savedInventoryStore else { return }
        if savedInventoryReadStarted {
            if let launchGeneration { savedInventoryReadLaunchGeneration = launchGeneration }
            return
        }
        savedInventoryReadStarted = true
        savedInventoryReadBaseGeneration = generation
        savedInventoryReadLaunchGeneration = launchGeneration
        let readGeneration = savedInventoryReadGeneration
        let service = self.service
        // The bounded read starts on a detached task so disk access begins at controller
        // initialization instead of waiting for the main actor's first scheduling turn. State is
        // still published and checked only on the main actor, under the same read generation.
        savedInventoryReadTask = Task.detached { [weak self] in
            let cached = await store.read()
            let publishedCounts = await MainActor.run { [weak self] () -> Bool in
                guard let self else { return false }
                guard self.isSavedInventoryReadCurrent(readGeneration),
                      let cached
                else {
                    if self.savedInventoryReadGeneration == readGeneration {
                        self.savedInventoryReadTask = nil
                    }
                    return false
                }
                self.savedInventory = cached
                self.savedInventoryDisplayNames = []
                self.savedInventoryNamesResolved = false
                return true
            }
            guard publishedCounts, let cached else { return }

            let names = await service.displayNames(forRegistryIDs: cached.installedRegistryIDs)
            await MainActor.run { [weak self] in
                guard let self else { return }
                defer {
                    if self.savedInventoryReadGeneration == readGeneration {
                        self.savedInventoryReadTask = nil
                    }
                }
                guard self.isSavedInventoryReadCurrent(readGeneration),
                      self.savedInventory == cached
                else {
                    return
                }
                self.savedInventoryDisplayNames = names
                self.savedInventoryNamesResolved = true
            }
        }
    }

    private func isSavedInventoryReadCurrent(_ readGeneration: UInt64) -> Bool {
        guard !Task.isCancelled,
              activePipeline?.isCancelled != true,
              savedInventoryReadGeneration == readGeneration,
              snapshot == nil
        else {
            return false
        }
        if let launchGeneration = savedInventoryReadLaunchGeneration {
            return generation == launchGeneration
        }
        return phase == .idle && generation == savedInventoryReadBaseGeneration
    }

    private func cancelSavedInventoryRead() {
        savedInventoryReadGeneration &+= 1
        savedInventoryReadTask?.cancel()
        savedInventoryReadTask = nil
        savedInventoryReadBaseGeneration = nil
        savedInventoryReadLaunchGeneration = nil
    }

    /// Publishes accepted fresh local facts immediately and schedules the cache write separately.
    /// The caller never waits for disk I/O; `SavedInventoryStore` uses its utility serial queue.
    private func publishFreshSnapshot(_ snapshot: InventorySnapshot, observedAt: Date) {
        publish(snapshot, updateFailure: nil)
        guard let store = savedInventoryStore else { return }
        Task { @MainActor in
            _ = await store.write(snapshot: snapshot, observedAt: observedAt)
        }
    }

    /// Clears every update badge while keeping the local facts: the entries stay exactly as
    /// published, with the update outcome removed. No other fact is touched.
    private func publishClearedUpdates() {
        guard let snapshot else { return }
        self.snapshot = InventorySnapshot(
            entries: snapshot.entries.map {
                InventoryEntry(
                    definition: $0.definition,
                    diagnostic: $0.diagnostic,
                    update: nil,
                    ownership: nil
                )
            },
            isDegradedEnvironment: snapshot.isDegradedEnvironment
        )
        reconcileSelection()
    }

    /// Keeps the last useful local diagnostics after a fresh environment capture cannot be
    /// rescanned, while dropping update and ownership observations that depended on the old
    /// session environment. The fact surgery is exactly the update-clearing surgery, so it is
    /// shared rather than duplicated.
    private func disarmEnvironmentBoundEvidence() {
        publishClearedUpdates()
    }

    /// Publishes one verification result into exactly its own registry entry. Update results and
    /// every other entry are retained unchanged; a verification never rewrites local facts.
    private func publishOwnership(
        _ result: InstallationOwnershipResult,
        for registryID: String
    ) {
        guard let snapshot else { return }
        let entries = snapshot.entries.map { entry in
            guard entry.registryID == registryID else { return entry }
            return InventoryEntry(
                definition: entry.definition,
                diagnostic: entry.diagnostic,
                update: entry.update,
                ownership: result
            )
        }
        self.snapshot = InventorySnapshot(
            entries: entries,
            isDegradedEnvironment: snapshot.isDegradedEnvironment
        )
        reconcileSelection()
    }

    /// Discards affected management observations after a launched operation whose reconciliation
    /// could not publish a fresh snapshot.
    private func clearOwnership(for registryID: String, includingUpdate: Bool = false) {
        guard let snapshot else { return }
        let entries = snapshot.entries.map { entry in
            guard entry.registryID == registryID else { return entry }
            return InventoryEntry(
                definition: entry.definition,
                diagnostic: entry.diagnostic,
                update: includingUpdate ? nil : entry.update,
                ownership: nil
            )
        }
        self.snapshot = InventorySnapshot(
            entries: entries,
            isDegradedEnvironment: snapshot.isDegradedEnvironment
        )
        reconcileSelection()
    }

    /// Selection reconciliation, by ID only.
    private func reconcileSelection() {
        let entries = self.entries
        guard !entries.isEmpty else {
            selectedRegistryID = nil
            return
        }
        if let selectedRegistryID, entries.contains(where: { $0.registryID == selectedRegistryID }) {
            return
        }
        selectedRegistryID = entries.first?.registryID
    }

    /// The selected entry and canonical target, compared across the verification boundary so a
    /// late result can never attach to a retargeted or different installation.
    private struct ObservedSelection: Equatable {
        let entryPath: String
        let canonicalTarget: String?
    }

    private static func observedSelection(_ diagnostic: ToolPathDiagnostic) -> ObservedSelection? {
        switch diagnostic.selection {
        case .winner(let candidate), .offPath(let candidate, _):
            return ObservedSelection(
                entryPath: candidate.entryPath,
                canonicalTarget: candidate.canonicalTarget
            )
        case .notInstalled, .inconsistent:
            return nil
        }
    }

    /// Search matches the identity a user reads and the paths the diagnostics observed. Selection
    /// is never part of this predicate, so filtering cannot change it.
    private static func matches(_ entry: InventoryEntry, query: String) -> Bool {
        var haystack: [String] = [
            entry.definition.displayName,
            entry.definition.executableName,
            entry.registryID,
        ]
        if let entryPath = entry.diagnostic.detectedTool.entryPath { haystack.append(entryPath) }
        if let resolved = entry.diagnostic.detectedTool.resolvedPath { haystack.append(resolved) }
        for candidate in entry.diagnostic.pathCandidates {
            haystack.append(candidate.entryPath)
            if let target = candidate.canonicalTarget { haystack.append(target) }
        }
        switch entry.diagnostic.selection {
        case .winner(let candidate):
            haystack.append(candidate.entryPath)
        case .offPath(let candidate, let root):
            haystack.append(candidate.entryPath)
            haystack.append(root)
        case .notInstalled, .inconsistent:
            break
        }
        return haystack.contains { $0.lowercased().contains(query) }
    }
}
