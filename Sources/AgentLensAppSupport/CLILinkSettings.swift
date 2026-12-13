// CLILinkSettings — the M17 §C Terminal section's state, kept out of SwiftUI.
//
// This type owns presentation STATE for one section, never a filesystem operation of its own: every
// read and every mutation goes through the delivered `CLILinkService` (§B), against the ONE session
// environment the inventory already uses, so no second resolver, no process PATH and no stored
// environment exists anywhere in the app. The captured environment itself is never exposed here —
// only the derived paths and the service's own honest messages reach the window.
//
// Nothing happens at launch. The state is created when the Settings destination first renders the
// section, and only an explicit button press changes anything: appearing, rescanning, refreshing or
// updating never installs, removes, repairs or retargets a link.
//
// Every read reconciles the last action's confirmation against the state it now proves, and the
// section reports its own working state to the shared model so no Rescan or Check starts while a
// link mutation is publishing.
//
// Click binding: the window renders a preview and passes exactly that value back, so a press made
// against a superseded read is refused instead of acted on; the service revalidates again against
// the current session and the filesystem. One mutation at a time: the shared busy admission is
// checked at action entry (not merely by a disabled control), a second press is refused while a
// change or a read is in flight, and a completion that is no longer current publishes nothing.

import AgentLensCore
import Foundation
import Observation

/// What the Terminal section is showing for the current session.
public enum CLILinkStatus: Equatable, Sendable {
    /// The section has not read anything yet.
    case notInspected
    /// The link can be created at `preview.linkPath`, pointing at `preview.targetPath`.
    case installable(CLILinkInstallPreview)
    /// A link this app recorded and can still prove it owns is present.
    case installed(CLILinkInstalledLink)
    /// The read-only check found a reason not to install, or could not verify the recorded link.
    case blocked(CLILinkProblem)
    /// This section's own inputs are unusable: no per-user Application Support location, or no
    /// running-app location to derive the bundled command from.
    case unavailable(String)

    /// The exact preview the Install control is rendered for.
    public var installPreview: CLILinkInstallPreview? {
        if case .installable(let preview) = self { return preview }
        return nil
    }

    /// The verified, owned link the Remove control is rendered for.
    public var installedLink: CLILinkInstalledLink? {
        if case .installed(let link) = self { return link }
        return nil
    }

    public var problem: CLILinkProblem? {
        if case .blocked(let problem) = self { return problem }
        return nil
    }
}

/// The Terminal section's state for one app session.
///
/// It is deliberately one object for the whole session (the view model memoizes it), so a link
/// installed from Settings is still shown — with its removal preview — when the section is opened
/// again, and a moved app can still offer removal of the link it recorded.
@MainActor
@Observable
public final class CLILinkSettingsModel {

    // MARK: Static copy

    /// The section heading. Also the anchor text for native verification.
    nonisolated public static let sectionTitle = "Terminal"
    nonisolated public static let purposeText = """
        Agent Lens includes its own command-line tool beside the app. Installing a link lets this \
        Mac's Terminal run it. Nothing is installed until you choose Install Command-Line Link.
        """
    /// Shown BEFORE the example. Membership of the link's folder in PATH does not prove that the
    /// name resolves to this link: an earlier command can win. The section never executes a shell or
    /// guesses a winner, so it states the check the user can run themselves.
    nonisolated public static let commandCheck = """
        In Terminal, run command -v agent-lens. Only if it prints the Link path above, run the \
        example below.
        """
    /// A safe, read-only command the bundled tool already supports. It is only ever shown for a link
    /// Agent Lens recorded, that the current session's PATH holds and whose target still exists.
    nonisolated public static let commandExample = "\(CLILinkService.executableName) scan --offline"
    nonisolated public static let commandExplanation = """
        That command runs the bundled tool and prints the same tool inventory Agent Lens shows, from \
        the same registry, without checking for updates.
        """
    /// Shown when a press is refused because the shared inventory pipeline owns the slot.
    nonisolated public static let busyMessage = """
        Another Agent Lens action is running, so this one was not started. Wait for it to finish, \
        then try again.
        """
    /// Shown when a press is refused because this section is already reading or changing.
    nonisolated public static let inFlightMessage = """
        A check or change is already running here, so nothing was done. Wait for it to finish.
        """

    // MARK: Published state

    /// The last published read. It is only replaced by a read or an action that is still current.
    public private(set) var status: CLILinkStatus = .notInspected

    /// True while the read-only check is running. Repeated triggers coalesce into the one in flight.
    public private(set) var isInspecting: Bool = false

    /// True while an explicit Install or Remove action is running. A second press is refused.
    public private(set) var isWorking: Bool = false

    /// The last explicit action's outcome. Kept until the next action so a refusal, a residual or a
    /// preserved object stays readable for long enough to act on it.
    public private(set) var message: String?

    /// Paths the last action left behind or moved aside — proof files or a preserved object — that
    /// the user must handle. Never a path this section will delete.
    public private(set) var recoveryPaths: [String] = []

    /// True once a read has completed, so later rescan triggers never start the first read.
    public private(set) var hasInspected: Bool = false

    /// Warnings the service returned with an install outcome. They are kept through the follow-up
    /// read, whose own inspection carries no notes, so a durability warning is not lost.
    private var actionNotes: [String] = []

    /// The last action's confirmation, kept ONLY while every later read still corroborates it.
    private enum ActionSuccess: Equatable {
        case installed(linkPath: String, targetPath: String)
        case removed(linkPath: String)
    }
    private var actionSuccess: ActionSuccess?

    /// Whether the session environment this section last used was a degraded fallback capture. The
    /// example is withheld then even if the fallback PATH still lists the link's folder.
    private var sessionIsDegraded = false

    // MARK: Injected boundary

    /// The app session's one environment provider — the same instance the inventory uses.
    private let environment: SessionEnvironmentProvider
    /// nil only when this session has no per-user Application Support location to anchor proof in.
    private let service: CLILinkService?
    /// The sibling of the running app executable, or nil when no running-app location exists.
    private let bundledCLIURL: URL?
    /// The shared model's admission rule, checked at action entry so a link mutation never races a
    /// Rescan or another inventory action.
    private let admitsSharedAction: @MainActor () -> Bool
    /// Reports this section's own working state to the shared model, so a Rescan, Check or menu
    /// command is refused for as long as a link mutation owns the section.
    private let onWorkingChanged: @MainActor (Bool) -> Void
    /// Monotonic read/action identity, so a superseded completion publishes nothing.
    private var generation: UInt64 = 0
    /// Set when a read is requested while another is in flight, so the newer request is not dropped.
    private var needsAnotherInspection = false

    /// Production wiring: the shared session provider, the current user's Application Support leaf
    /// and the command beside the running app. Both URLs are derived read-only; nothing is created.
    public convenience init(
        environment: SessionEnvironmentProvider,
        applicationSupportDirectory: URL? = CLILinkSettingsModel.defaultApplicationSupportDirectory(),
        bundledCLIURL: URL? = CLILinkSettingsModel.defaultBundledCLIURL(),
        admission: @escaping @MainActor () -> Bool = { true },
        onWorkingChanged: @escaping @MainActor (Bool) -> Void = { _ in }
    ) {
        let service = applicationSupportDirectory.map { CLILinkService(applicationSupportDirectory: $0) }
        self.init(
            environment: environment,
            service: service,
            bundledCLIURL: bundledCLIURL,
            admission: admission,
            onWorkingChanged: onWorkingChanged
        )
    }

    /// The injected boundary. Tests supply a service over a disposable fixture root and a fixture
    /// command inside an `.app` layout.
    init(
        environment: SessionEnvironmentProvider,
        service: CLILinkService?,
        bundledCLIURL: URL?,
        admission: @escaping @MainActor () -> Bool = { true },
        onWorkingChanged: @escaping @MainActor (Bool) -> Void = { _ in }
    ) {
        self.environment = environment
        self.service = service
        self.bundledCLIURL = bundledCLIURL
        self.admitsSharedAction = admission
        self.onWorkingChanged = onWorkingChanged
    }

    // MARK: Default locations (read-only derivation)

    /// `<current user>/Library/Application Support/AgentLens`, never Caches: the proof of ownership
    /// has to survive a cache clear. Deriving the URL creates nothing.
    public static func defaultApplicationSupportDirectory() -> URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("AgentLens", isDirectory: true)
    }

    /// The bundled product beside the running app executable:
    /// `<App>.app/Contents/MacOS/agent-lens`. Deriving the URL creates nothing.
    public static func defaultBundledCLIURL() -> URL? {
        guard let executable = Bundle.main.executableURL else { return nil }
        return executable.deletingLastPathComponent()
            .appendingPathComponent(CLILinkService.executableName, isDirectory: false)
    }

    // MARK: Reads

    /// Read-only. Used when the section appears and when the user asks for a fresh check. A trigger
    /// that arrives while a read or an action holds the section is not dropped: one more pass runs
    /// afterwards, so the settled PATH is the one that is shown.
    public func inspect() async {
        guard !isWorking, !isInspecting else {
            needsAnotherInspection = true
            return
        }
        var passes = 0
        repeat {
            needsAnotherInspection = false
            await runInspection()
            passes += 1
        } while needsAnotherInspection && !isWorking && !isInspecting && passes < 3
    }

    /// Read-only. Used after a Rescan (or any settled action) so a PATH change made outside Agent
    /// Lens is re-read through the same session environment. Does nothing before the first read.
    public func rescanDidSettle() async {
        guard hasInspected else { return }
        await inspect()
    }

    private func runInspection() async {
        guard let service, let bundledCLIURL else {
            status = .unavailable(missingInputMessage)
            hasInspected = true
            reconcileOutcome()
            return
        }
        generation &+= 1
        let token = generation
        if !isWorking { isInspecting = true }
        defer {
            if token == generation {
                isInspecting = false
                hasInspected = true
            }
        }
        // The session environment, never a second resolver: an explicit Rescan replaces it, and
        // this section therefore sees the PATH the inventory sees.
        let environment = await self.environment.sessionEnvironment()
        guard token == generation else { return }
        sessionIsDegraded = environment.isDegraded
        let inspection = await service.inspect(environment: environment, bundledCLIURL: bundledCLIURL)
        guard token == generation else { return }
        status = Self.status(for: inspection)
        // Every read reconciles the last confirmation, so a success line cannot outlive the state it
        // described — a link replaced externally, a proof gone or a target that disappeared.
        reconcileOutcome()
    }

    private static func status(for inspection: CLILinkInspection) -> CLILinkStatus {
        switch inspection {
        case .installable(let preview): .installable(preview)
        case .installed(let link): .installed(link)
        case .blocked(let problem): .blocked(problem)
        }
    }

    // MARK: Explicit actions

    /// Installs exactly the preview the window rendered. A press that no longer matches the shown
    /// preview — or one that would race a read or the shared inventory pipeline — is refused; the
    /// service revalidates the whole situation again before publishing.
    public func install(_ preview: CLILinkInstallPreview) async {
        guard admitsAction() else { return }
        guard status.installPreview == preview else {
            message = Self.changedSinceShown
            return
        }
        guard let service, let bundledCLIURL else {
            status = .unavailable(missingInputMessage)
            return
        }
        let token = beginAction()
        setWorking(true)
        _ = await self.install(
            preview,
            service: service,
            bundledCLIURL: bundledCLIURL,
            token: token
        )
        setWorking(false)
        // Settle on the read-only truth, so the section shows what is actually on disk. The outcome
        // line survives this refresh only while that truth still corroborates it.
        await publishPendingInspection()
    }

    private func install(
        _ preview: CLILinkInstallPreview,
        service: CLILinkService,
        bundledCLIURL: URL,
        token: UInt64
    ) async -> CLILinkInstallOutcome? {
        let environment = await self.environment.sessionEnvironment()
        guard token == generation else { return nil }
        sessionIsDegraded = environment.isDegraded
        let outcome = await service.install(
            preview,
            environment: environment,
            bundledCLIURL: bundledCLIURL
        )
        guard token == generation else { return nil }
        switch outcome {
        case .installed(let link):
            status = .installed(link)
            actionNotes = link.notes
            actionSuccess = .installed(linkPath: link.linkPath, targetPath: link.targetPath)
            message = "Link installed at \(link.linkPath)."
        case .refused(let refusal):
            // The service's own account of what happened, unprefixed: an `ioFailure` can report a
            // link that WAS published with its proof retained, so a blanket "nothing was created"
            // would be untrue.
            status = .blocked(refusal.problem)
            message = Self.reason(for: refusal.problem)
            recoveryPaths = refusal.residualProofPaths
            actionNotes = []
            actionSuccess = nil
        }
        return outcome
    }

    /// Removes exactly the recorded link the window rendered. Removal needs no environment, so a
    /// moved app can remove the link it proved it created even while it is dangling or off PATH.
    public func remove(_ preview: CLILinkRemovalPreview) async {
        guard admitsAction() else { return }
        guard status.installedLink?.removal == preview else {
            message = Self.changedSinceShown
            return
        }
        guard let service else {
            status = .unavailable(missingInputMessage)
            return
        }
        let token = beginAction()
        setWorking(true)
        _ = await self.remove(preview, service: service, token: token)
        setWorking(false)
        await publishPendingInspection()
    }

    private func remove(
        _ preview: CLILinkRemovalPreview,
        service: CLILinkService,
        token: UInt64
    ) async -> CLILinkRemovalOutcome? {
        let outcome = await service.remove(preview)
        guard token == generation else { return nil }
        switch outcome {
        case .removed(let report):
            message = report.guidance
            recoveryPaths = report.residualProofPath.map { [$0] } ?? []
            actionSuccess = .removed(linkPath: report.linkPath)
        case .refused(let problem):
            status = .blocked(problem)
            message = Self.reason(for: problem)
            actionSuccess = nil
        case .preserved(let preserved):
            // A verified link can also be preserved after an unlink failure, so the line states the
            // actual problem and where the object was kept instead of calling it unverifiable.
            status = .blocked(preserved.problem)
            message = Self.reason(for: preserved.problem)
            recoveryPaths = [preserved.recoveryPath]
            actionSuccess = nil
        }
        return outcome
    }

    /// The shared admission and the section's own in-flight rules, checked at action entry so the
    /// controls' promise holds even when a press is not routed through them.
    private func admitsAction() -> Bool {
        // This section's own in-flight state first, so its own mutation reports the accurate reason.
        guard !isWorking, !isInspecting else {
            message = Self.inFlightMessage
            return false
        }
        guard admitsSharedAction() else {
            message = Self.busyMessage
            return false
        }
        return true
    }

    /// Starts one action: supersedes any read in flight, clears the previous outcome, and returns
    /// the generation this action's own completions are checked against.
    @discardableResult
    private func beginAction() -> UInt64 {
        generation &+= 1
        isInspecting = false
        needsAnotherInspection = false
        message = nil
        recoveryPaths = []
        actionNotes = []
        actionSuccess = nil
        return generation
    }

    /// Publishes this section's own working state to the shared model, which refuses a Rescan, Check
    /// or menu command for as long as a mutation owns the section.
    private func setWorking(_ working: Bool) {
        guard isWorking != working else { return }
        isWorking = working
        onWorkingChanged(working)
    }

    /// Settles the section after an action: the read-only truth, plus one more pass when a settled
    /// refresh arrived while the action held the section, so a settled PATH capture is never dropped.
    private func publishPendingInspection() async {
        var passes = 0
        repeat {
            needsAnotherInspection = false
            await runInspection()
            passes += 1
        } while needsAnotherInspection && passes < 3
    }

    /// A confirmation must not outlive the state it described. This runs after EVERY read, not just
    /// the one following the action, so an external replacement found by Check Link Status replaces
    /// the old success line instead of standing beside it.
    private func reconcileOutcome() {
        guard let success = actionSuccess else { return }
        switch success {
        case .installed(let linkPath, let targetPath):
            if case .installed(let link) = status,
               link.linkPath == linkPath,
               link.targetPath == targetPath,
               !link.isDangling
            {
                return
            }
            actionSuccess = nil
            switch status {
            case .blocked(let problem):
                message = Self.reason(for: problem)
            case .unavailable(let text):
                message = text
            case .installable:
                message = """
                    The link at \(linkPath) was not there when Agent Lens checked again. Review the \
                    state below before installing it.
                    """
            case .installed, .notInspected:
                // Still recorded, but no longer exactly what was installed (its target is gone, for
                // example). The state block and its notes are the honest account.
                message = nil
            }
        case .removed(let linkPath):
            switch status {
            case .installable:
                return
            case .blocked(let problem):
                actionSuccess = nil
                message = Self.reason(for: problem)
            case .unavailable(let text):
                actionSuccess = nil
                message = text
            case .installed:
                actionSuccess = nil
                message = """
                    A command is present at \(linkPath) again, so the removal result no longer \
                    applies. Review the state below.
                    """
            case .notInspected:
                actionSuccess = nil
                message = nil
            }
        }
    }

    private var missingInputMessage: String {
        if service == nil {
            return """
                Agent Lens could not locate its per-user Application Support folder, so this \
                section cannot install or verify a command-line link.
                """
        }
        return """
            Agent Lens could not locate its own app executable, so it cannot point a link at its \
            command-line tool.
            """
    }

    // MARK: Control availability

    /// True while the Install control may act. A read in flight or a running action disables it, so
    /// every press is bound to a settled preview.
    public var canInstall: Bool { status.installPreview != nil && !isWorking && !isInspecting }

    /// True while the Remove control may act, under the same rule.
    public var canRemove: Bool { status.installedLink != nil && !isWorking && !isInspecting }

    // MARK: Presentation

    public var statusTitle: String {
        switch status {
        case .notInspected:
            return "Not checked"
        case .installable:
            return "Link not installed"
        case .installed(let link):
            return link.isDangling ? "Link installed, target missing" : "Link installed"
        case .blocked(let problem):
            return Self.title(for: problem)
        case .unavailable:
            return "Unavailable"
        }
    }

    public var statusDetail: String? {
        switch status {
        case .notInspected:
            return nil
        case .installable:
            return """
                Nothing is installed by opening, rescanning or updating Agent Lens; only the button \
                below installs this one link.
                """
        case .installed(let link):
            if link.isDangling {
                return """
                    Agent Lens recorded creating the link below, but the file it points at no longer \
                    exists, so the command cannot run.
                    """
            }
            return """
                Agent Lens recorded creating the link below. Moving or deleting the app can break \
                it; Agent Lens removes the link only when you choose Remove Command-Line Link.
                """
        case .blocked(let problem):
            // The service's own message is the honest account of what it found; a collision carries
            // its paths instead of prose.
            if case .collision = problem { return "A command named agent-lens already exists on this PATH." }
            return Self.message(for: problem)
        case .unavailable(let text):
            return text
        }
    }

    /// The exact link path this section will create or has recorded. Full, untruncated text.
    public var linkPath: String? {
        switch status {
        case .installable(let preview): return preview.linkPath
        case .installed(let link): return link.linkPath
        case .notInspected, .blocked, .unavailable: return nil
        }
    }

    /// The exact bundled command the link points at. Full, untruncated text.
    public var targetPath: String? {
        switch status {
        case .installable(let preview): return preview.targetPath
        case .installed(let link): return link.targetPath
        case .notInspected, .blocked, .unavailable: return nil
        }
    }

    /// The example command is offered only where it can be true: a link Agent Lens recorded, whose
    /// folder the current session's PATH holds, with its target present. Membership does not prove
    /// the name wins, so the example is always preceded by the `command -v` check. Collisions,
    /// replacements, a degraded capture, a dangling link and an off-PATH link get no command.
    public var showsCommandExample: Bool {
        guard !sessionIsDegraded, case .installed(let link) = status else { return false }
        return link.isOnPath && !link.isDangling
    }

    /// Every conflicting path an inspection found, in PATH order.
    public var conflictingPaths: [String] {
        guard case .blocked(.collision(let paths)) = status else { return [] }
        return paths
    }

    /// Facts about a recorded link that the user needs beside it: off-PATH, dangling, or a warning
    /// the service returned with the install outcome.
    public var notes: [String] {
        guard case .installed(let link) = status else { return [] }
        return Self.noteLines(for: link, actionNotes: actionNotes)
    }

    /// The note lines for one installed link. Pure, so the mapping is tested without a service.
    nonisolated static func noteLines(
        for link: CLILinkInstalledLink,
        actionNotes: [String]
    ) -> [String] {
        var lines: [String] = []
        if !link.isOnPath {
            lines.append("""
                The folder holding that link is not on the PATH Agent Lens captured from your login \
                shell, so a new Terminal window may not find agent-lens. After changing PATH in your \
                shell configuration, choose Rescan in the main window: Rescan captures PATH from \
                your login shell again.
                """)
        }
        if link.isDangling {
            lines.append("""
                The app this link was made from is no longer at the target above. Remove this link, \
                then install a fresh one from the app's current location.
                """)
        }
        for note in link.notes + actionNotes where !lines.contains(note) {
            lines.append(note)
        }
        return lines
    }

    /// The next step, stated once per state. No shell configuration is ever edited by Agent Lens,
    /// nothing is adopted, repaired or deleted automatically, and no fallback directory is tried.
    public var guidance: [String] {
        switch status {
        case .notInspected:
            return []
        case .installable:
            return [
                "Agent Lens does not edit your shell configuration, create PATH directories or install anything else.",
            ]
        case .installed:
            return ["Remove the link before you move or delete Agent Lens."]
        case .unavailable:
            return []
        case .blocked(let problem):
            return Self.guidance(for: problem)
        }
    }

    // MARK: Wording

    nonisolated static let changedSinceShown = """
        The link shown here changed while the button was on screen, so nothing was done. Review the \
        current link and try again.
        """

    private static func title(for problem: CLILinkProblem) -> String {
        switch problem {
        case .degradedEnvironment: return "Login shell not captured"
        case .missingBundledCLI: return "Command-line tool missing"
        case .unsafeTarget: return "Command-line tool unusable"
        case .noSafeDirectory: return "No safe directory on PATH"
        case .relativePathEntry: return "Relative PATH entry"
        case .unreadablePathEntry: return "PATH entry cannot be checked"
        case .collision: return "agent-lens already exists"
        case .sameVolumeRequired: return "Different volumes"
        case .stalePreview: return "Link path changed"
        case .privatePathEntry: return "PATH names Agent Lens data"
        case .replacedLink: return "Recorded link replaced"
        case .invalidProof: return "Ownership record unusable"
        case .ioFailure: return "File operation failed"
        }
    }

    /// The service's own message for a problem, verbatim.
    static func message(for problem: CLILinkProblem) -> String? {
        switch problem {
        case .degradedEnvironment(let text),
             .missingBundledCLI(let text),
             .unsafeTarget(let text),
             .noSafeDirectory(let text),
             .relativePathEntry(let text),
             .unreadablePathEntry(let text),
             .sameVolumeRequired(let text),
             .stalePreview(let text),
             .privatePathEntry(let text),
             .replacedLink(let text),
             .invalidProof(let text),
             .ioFailure(let text):
            return text
        case .collision:
            return nil
        }
    }

    /// One short reason for the action's own outcome line.
    static func reason(for problem: CLILinkProblem) -> String {
        if let message = message(for: problem) { return message }
        return "A command named agent-lens already exists on this PATH."
    }

    static func guidance(for problem: CLILinkProblem) -> [String] {
        switch problem {
        case .degradedEnvironment:
            return [
                "Agent Lens will not install a command while it cannot read the login shell's PATH.",
                "Fix the login shell or its startup files, then choose Rescan: Rescan captures PATH from your login shell again.",
            ]
        case .missingBundledCLI:
            return [
                "The app's own copy of the command is expected beside the app executable.",
                "Reinstall Agent Lens to restore it. Nothing was created.",
            ]
        case .unsafeTarget:
            return [
                "The command must be a real, executable file in the app bundle's Contents/MacOS folder.",
                "Reinstall Agent Lens to restore it. Nothing was created.",
            ]
        case .noSafeDirectory:
            return [
                "Add a directory you own, such as one inside your home folder, to PATH in your login shell's configuration, then choose Rescan.",
                "Agent Lens does not create PATH directories or edit shell configuration.",
            ]
        case .relativePathEntry:
            return [
                "Use absolute directories in PATH, then choose Rescan.",
                "Agent Lens does not guess a Terminal working directory.",
            ]
        case .unreadablePathEntry:
            return [
                "Check that every PATH entry exists and that you can search it, then choose Rescan.",
            ]
        case .collision:
            return [
                "Agent Lens will not overwrite, adopt or delete it.",
                "If an entry above is yours, move or delete it yourself; otherwise leave it alone and do not delete a command you do not recognise. Choose Rescan after changing PATH.",
            ]
        case .sameVolumeRequired:
            return [
                "Removal needs the destination directory and Agent Lens application data on one volume.",
            ]
        case .stalePreview:
            return ["Review the link below before installing it again."]
        case .privatePathEntry:
            return [
                "Agent Lens never creates or publishes a command inside its own application data.",
                "Point that PATH entry at a directory of your own, then choose Rescan.",
            ]
        case .replacedLink:
            return [
                "Nothing was changed and nothing is removed automatically: the recorded link no longer matches what Agent Lens recorded.",
                "Review that entry in its own folder. If you did not create it, leave it alone and do not delete an unknown command. Choose Check Link Status to inspect the recorded link again.",
            ]
        case .invalidProof:
            return [
                "Nothing was adopted, repaired or deleted. Choose Check Link Status after reviewing the paths above.",
                "Agent Lens never removes a link it cannot prove it created.",
            ]
        case .ioFailure:
            return [
                "Nothing was retried. Review the paths above, and keep anything listed there rather than deleting it.",
            ]
        }
    }
}
