import AppKit
import SwiftUI
import AgentLensAppSupport
import AgentLensCore

public enum NavigationDestination: String, CaseIterable, Identifiable, Hashable {
    case overview = "Overview"
    case aiAgents = "AI Agents"
    case aiCodingTools = "AI Coding Tools"
    case aiHarnesses = "AI Harnesses"
    case updates = "Updates"
    case diagnostics = "Diagnostics"
    case settings = "Settings"

    public var id: String { rawValue }
}

/// A gate entry outlives a closing window only while its owned work drains. The gate retains this
/// small handle, never an NSWindow, and the app-owned automatic refresh has a separate entry.
@MainActor
private final class WindowLifecycleRegistration {
    private let model: InventoryViewModel
    private var actionTask: Task<Void, Never>?
    private var token: UUID?
    private var drainTask: Task<Void, Never>?
    private var isVisible = false

    init(model: InventoryViewModel) {
        self.model = model
    }

    func setActionTask(_ task: Task<Void, Never>?) {
        actionTask = task
    }

    func appear() {
        isVisible = true
        if drainTask == nil, token == nil { register() }
    }

    func disappear() async {
        isVisible = false
        if let drainTask {
            await drainTask.value
            return
        }
        guard let closingToken = token else { return }
        let task = Task { @MainActor in
            await self.cancelAndJoin()
            AppLifecycleGate.shared.unregister(closingToken)
            if self.token == closingToken { self.token = nil }
            self.drainTask = nil
            if self.isVisible { self.register() }
        }
        drainTask = task
        await task.value
    }

    private func register() {
        token = AppLifecycleGate.shared.register(
            shouldWait: { [self] in
                actionTask != nil || model.isBusy || model.isUpdateSheetPresented
                    || model.isUninstallSheetPresented || drainTask != nil
            },
            cancelAndJoin: { [self] in await cancelAndJoin() }
        )
    }

    private func cancelAndJoin() async {
        let action = actionTask
        let updateToken = model.updatePresentationToken
        let uninstallToken = model.uninstallPresentationToken
        action?.cancel()
        await model.cancelWindowOwnedWork()
        if let updateToken { await model.cancelUpdate(presenting: updateToken) }
        if let uninstallToken { await model.cancelUninstall(presenting: uninstallToken) }
        if let action { await action.value }
    }
}

public struct MainWindow: View {
    @Environment(\.openWindow) private var openWindow

    private var _model: State<InventoryViewModel>
    private var model: InventoryViewModel {
        get { _model.wrappedValue }
        nonmutating set { _model.wrappedValue = newValue }
    }

    private var _selectedDestination: State<NavigationDestination?> = State(initialValue: .overview)
    private var selectedDestination: NavigationDestination? {
        get { _selectedDestination.wrappedValue }
        nonmutating set { _selectedDestination.wrappedValue = newValue }
    }

    private var _activeActionTask: State<Task<Void, Never>?> = State(initialValue: nil)
    private var activeActionTask: Task<Void, Never>? {
        get { _activeActionTask.wrappedValue }
        nonmutating set { _activeActionTask.wrappedValue = newValue }
    }

    private var _windowLifecycle: State<WindowLifecycleRegistration>
    private let retentionController: AppRetentionController?

    private var _focusedDestination = FocusState<NavigationDestination?>()
    private var focusedDestination: NavigationDestination? {
        get { _focusedDestination.wrappedValue }
        nonmutating set { _focusedDestination.wrappedValue = newValue }
    }

    public init(
        service: InventoryService = Self.makeDefaultService(),
        savedInventoryStore: SavedInventoryStore? = nil
    ) {
        let model = InventoryViewModel(
            service: service,
            savedInventoryStore: savedInventoryStore
        )
        self._model = State(initialValue: model)
        self._selectedDestination = State(initialValue: .overview)
        self._activeActionTask = State(initialValue: nil)
        self._windowLifecycle = State(initialValue: WindowLifecycleRegistration(model: model))
        self.retentionController = nil
    }

    init(model: InventoryViewModel, retentionController: AppRetentionController) {
        self._model = State(initialValue: model)
        self._selectedDestination = State(initialValue: .overview)
        self._activeActionTask = State(initialValue: nil)
        self._windowLifecycle = State(initialValue: WindowLifecycleRegistration(model: model))
        self.retentionController = retentionController
    }

    public static func makeDefaultService() -> InventoryService {
        let cacheURL = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)
            .first!
            .appendingPathComponent("AgentLens", isDirectory: true)
            .appendingPathComponent("update-metadata-v1.json")
        let environmentProvider = SessionEnvironmentProvider(source: .live)
        return InventoryService(
            environment: environmentProvider,
            updateCacheURL: cacheURL
        )
    }

    public var body: some View {
        let updateToken = model.updatePresentationToken
        let uninstallToken = model.uninstallPresentationToken
        NavigationSplitView {
            sidebarView
        } content: {
            contentView
        } detail: {
            detailView
        }
        .toolbar {
            toolbarItems
        }
        .frame(minWidth: 760, minHeight: 480)
        .focusedSceneValue(\.appCommandActions, commandActions)
        .onChange(of: selectedDestination) { _, destination in
            applyDestination(destination)
        }
        .onAppear {
            // The launch destination is Overview; writing the same values is a no-op for the
            // ViewModel's invalidation hooks (it compares before releasing).
            applyDestination(selectedDestination)
            _windowLifecycle.wrappedValue.appear()
            if let retentionController {
                let openWindow = openWindow
                retentionController.installOpenMainWindowAction { [openWindow] in
                    openWindow(id: AppRetentionController.mainWindowID)
                }
            }
        }
        .task {
            await model.launch()
        }
        .sheet(isPresented: npmUpdateSheetBinding(token: updateToken), onDismiss: {
            dismissUpdate(presenting: updateToken)
        }) {
            let token = model.updatePresentationToken
            UpdateOperationView(
                preview: (model.updatePreview ?? model.updatePreparation?.preview)?.npm,
                outcome: model.updateOutcome?.npm,
                unavailable: model.updateUnavailableReason?.npm,
                isExecuting: model.isExecutingUpdate,
                isCancelling: model.isCancelling,
                onConfirm: {
                    confirmUpdate(presenting: token)
                },
                onCancel: {
                    cancelUpdate(presenting: token)
                },
                onDismiss: {
                    dismissUpdate(presenting: token)
                }
            )
            .interactiveDismissDisabled(model.isExecutingUpdate)
        }
        .sheet(isPresented: homebrewUpdateSheetBinding(token: updateToken), onDismiss: {
            dismissUpdate(presenting: updateToken)
        }) {
            let token = model.updatePresentationToken
            HomebrewUpdateOperationView(
                preview: (model.updatePreview ?? model.updatePreparation?.preview)?.homebrew,
                outcome: model.updateOutcome?.homebrew,
                unavailable: model.updateUnavailableReason?.homebrew,
                isExecuting: model.isExecutingUpdate,
                isCancelling: model.isCancelling,
                onConfirm: {
                    confirmUpdate(presenting: token)
                },
                onCancel: {
                    cancelUpdate(presenting: token)
                },
                onDismiss: {
                    dismissUpdate(presenting: token)
                }
            )
            .interactiveDismissDisabled(model.isExecutingUpdate)
        }
        .sheet(isPresented: uvToolUpdateSheetBinding(token: updateToken), onDismiss: {
            dismissUpdate(presenting: updateToken)
        }) {
            let token = model.updatePresentationToken
            UvToolUpdateOperationView(
                preview: (model.updatePreview ?? model.updatePreparation?.preview)?.uvTool,
                outcome: model.updateOutcome?.uvTool,
                unavailable: model.updateUnavailableReason?.uvTool,
                isExecuting: model.isExecutingUpdate,
                isCancelling: model.isCancelling,
                onConfirm: {
                    confirmUpdate(presenting: token)
                },
                onCancel: {
                    cancelUpdate(presenting: token)
                },
                onDismiss: {
                    dismissUpdate(presenting: token)
                }
            )
            .interactiveDismissDisabled(model.isExecutingUpdate)
        }
        .sheet(isPresented: npmUninstallSheetBinding(token: uninstallToken), onDismiss: {
            dismissUninstall(presenting: uninstallToken)
        }) {
            let token = model.uninstallPresentationToken
            UninstallOperationView(
                preview: (model.uninstallPreview ?? model.uninstallPreparation?.preview)?.npm,
                outcome: model.uninstallOutcome?.npm,
                unavailable: model.uninstallUnavailableReason?.npm,
                isExecuting: model.isExecutingUninstall,
                isCancelling: model.isCancelling,
                onConfirm: {
                    confirmUninstall(presenting: token)
                },
                onCancel: {
                    cancelUninstall(presenting: token)
                },
                onDismiss: {
                    dismissUninstall(presenting: token)
                }
            )
            .interactiveDismissDisabled(model.isExecutingUninstall)
        }
        .sheet(isPresented: homebrewUninstallSheetBinding(token: uninstallToken), onDismiss: {
            dismissUninstall(presenting: uninstallToken)
        }) {
            let token = model.uninstallPresentationToken
            HomebrewUninstallOperationView(
                preview: (model.uninstallPreview ?? model.uninstallPreparation?.preview)?.homebrew,
                outcome: model.uninstallOutcome?.homebrew,
                unavailable: model.uninstallUnavailableReason?.homebrew,
                isExecuting: model.isExecutingUninstall,
                isCancelling: model.isCancelling,
                onConfirm: {
                    confirmUninstall(presenting: token)
                },
                onCancel: {
                    cancelUninstall(presenting: token)
                },
                onDismiss: {
                    dismissUninstall(presenting: token)
                }
            )
            .interactiveDismissDisabled(model.isExecutingUninstall)
        }
        .sheet(isPresented: uvToolUninstallSheetBinding(token: uninstallToken), onDismiss: {
            dismissUninstall(presenting: uninstallToken)
        }) {
            let token = model.uninstallPresentationToken
            UvToolUninstallOperationView(
                preview: (model.uninstallPreview ?? model.uninstallPreparation?.preview)?.uvTool,
                outcome: model.uninstallOutcome?.uvTool,
                unavailable: model.uninstallUnavailableReason?.uvTool,
                isExecuting: model.isExecutingUninstall,
                isCancelling: model.isCancelling,
                onConfirm: {
                    confirmUninstall(presenting: token)
                },
                onCancel: {
                    cancelUninstall(presenting: token)
                },
                onDismiss: {
                    dismissUninstall(presenting: token)
                }
            )
            .interactiveDismissDisabled(model.isExecutingUninstall)
        }
        .background(WindowCloseObserver(onClose: {
            await _windowLifecycle.wrappedValue.disappear()
        }))
        .onDisappear {
            Task { @MainActor in
                await _windowLifecycle.wrappedValue.disappear()
            }
        }
    }

    // MARK: - Sheet actions
    //
    // Every sheet callback carries the opaque presentation token the sheet was built with, so a
    // callback that arrives after the presentation was superseded acts on nothing. A missing token
    // (no presentation on screen) is a no-op.

    private func confirmUpdate(presenting token: OperationPresentationToken?) {
        guard let token else { return }
        runAction {
            await model.confirmSelectedUpdate(presenting: token)
        }
    }

    private func cancelUpdate(presenting token: OperationPresentationToken?) {
        guard let token else { return }
        Task { @MainActor in
            await model.cancelUpdate(presenting: token)
        }
    }

    private func dismissUpdate(presenting token: OperationPresentationToken?) {
        guard let token else { return }
        model.dismissUpdate(presenting: token)
    }

    private func confirmUninstall(presenting token: OperationPresentationToken?) {
        guard let token else { return }
        runAction {
            await model.confirmSelectedUninstall(presenting: token)
        }
    }

    private func cancelUninstall(presenting token: OperationPresentationToken?) {
        guard let token else { return }
        Task { @MainActor in
            await model.cancelUninstall(presenting: token)
        }
    }

    private func dismissUninstall(presenting token: OperationPresentationToken?) {
        guard let token else { return }
        model.dismissUninstall(presenting: token)
    }

    // MARK: - Action lifetime management

    private func runAction(_ perform: @escaping @MainActor () async -> Void) {
        // A Terminal-link publication or removal owns the filesystem for its duration, so no action
        // starts beside it — the same rule the toolbar and the menu bar present.
        guard activeActionTask == nil, !model.isBusy, !model.isCLILinkWorking else { return }
        let task = Task { @MainActor in
            defer {
                activeActionTask = nil
                _windowLifecycle.wrappedValue.setActionTask(nil)
            }
            guard !Task.isCancelled else { return }
            await perform()
        }
        activeActionTask = task
        _windowLifecycle.wrappedValue.setActionTask(task)
    }

    private func cancelCurrentAction() {
        guard model.isBusy || activeActionTask != nil else { return }
        if model.phase == .verifyingOwnership || model.isPreparingUpdate || model.isExecutingUpdate
            || model.isPreparingUninstall || model.isExecutingUninstall {
            // These actions report `Cancelling` immediately through the model, then let owned
            // bounded cleanup finish; do not bypass that state by only cancelling the action task.
            Task { @MainActor in
                await model.cancel()
            }
        } else if let task = activeActionTask {
            task.cancel()
            Task { @MainActor in
                await task.value
            }
        } else {
            Task { @MainActor in
                await model.cancel()
            }
        }
    }

    private func cancelActiveAction() {
        activeActionTask?.cancel()
    }

    // MARK: - Content column

    @ViewBuilder
    private var contentView: some View {
        switch selectedDestination {
        case .overview, .none:
            OverviewView(
                model: model,
                onRescan: {
                    runAction {
                        await model.rescan()
                    }
                },
                onSelectMatch: { entry in
                    selectedDestination = Self.destination(for: entry.definition.category)
                    model.select(registryID: entry.registryID)
                },
                onShowPathEvidence: { registryID in
                    selectedDestination = .diagnostics
                    model.showPathEvidence(registryID: registryID)
                }
            )
        case .settings:
            settingsContentPane
        case .aiAgents, .aiCodingTools, .aiHarnesses, .updates, .diagnostics:
            ToolListView(
                model: model,
                onRescan: {
                    runAction {
                        await model.rescan()
                    }
                },
                showsUpdateFilter: selectedDestination == .updates
            )
        }
    }

    private var settingsContentPane: some View {
        Text("Settings apply to this window. There are no preferences to turn on.")
            .foregroundColor(.secondary)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(24)
    }

    // MARK: - Destination → presentation state (R1)

    /// A destination writes scope and pane only. Scope writes go through the ViewModel's own
    /// invalidation hook, so a pending confirmation is released with zero mutation; pane writes
    /// are pure. Diagnostics and Settings keep the current scope by design, and no destination
    /// touches selection or a sheet binding.
    private func applyDestination(_ destination: NavigationDestination?) {
        switch destination {
        case .overview, .none:
            model.listScope = .all
            model.detailPane = .tool
        case .aiAgents:
            model.listScope = .category(.aiAgent)
            model.detailPane = .tool
        case .aiCodingTools:
            model.listScope = .category(.aiCodingTool)
            model.detailPane = .tool
        case .aiHarnesses:
            model.listScope = .category(.aiHarness)
            model.detailPane = .tool
        case .updates:
            model.listScope = .updates
            model.detailPane = .tool
        case .diagnostics:
            model.detailPane = .diagnostics
        case .settings:
            model.detailPane = .settings
        }
    }

    private static func destination(for category: ToolCategory) -> NavigationDestination {
        switch category {
        case .aiAgent:
            .aiAgents
        case .aiCodingTool:
            .aiCodingTools
        case .aiHarness:
            .aiHarnesses
        }
    }

    // MARK: - Menu bar wiring (R9)

    /// The focused window's menu state. Every action uses the toolbar's `runAction` lifetime, so a
    /// menu-started pipeline is visible to the termination gate and coalesces like any other.
    private var commandActions: AppCommandActions {
        let presentation = model.selectedEntry.map { ManagementPresentation(entry: $0) }
        return AppCommandActions(
            isBusy: model.isBusy || model.isCLILinkWorking,
            isSheetPresented: model.isUpdateSheetPresented || model.isUninstallSheetPresented,
            updateAffordanceIsPrepare: presentation?.update.isPrepare ?? false,
            uninstallAffordanceIsPrepare: presentation?.uninstall.isPrepare ?? false,
            canVerifyInstallation: model.selectedEntry.map(ToolDetailView.canVerifyOwnership) ?? false,
            selectDestination: { destination in
                selectedDestination = destination
            },
            rescan: {
                runAction {
                    await model.rescan()
                }
            },
            checkForUpdates: {
                runAction {
                    await model.checkForUpdates()
                }
            },
            refreshUpdates: {
                runAction {
                    await model.refreshUpdates()
                }
            },
            prepareUpdate: {
                runAction {
                    await model.prepareSelectedUpdate()
                }
            },
            prepareUninstall: {
                runAction {
                    await model.prepareSelectedUninstall()
                }
            },
            verifyInstallation: {
                runAction {
                    await model.verifySelectedInstallation()
                }
            }
        )
    }

    // MARK: - Sidebar

    private var sidebarView: some View {
        ScrollView {
            VStack(spacing: 2) {
                ForEach(NavigationDestination.allCases) { destination in
                    sidebarRow(destination)
                }
            }
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .navigationTitle("Agent Lens")
        .safeAreaInset(edge: .bottom) {
            if model.isDegradedEnvironment {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundColor(.orange)
                    Text("Degraded PATH fallback")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    /// One sidebar destination. A real Button keeps each destination a single, explicit keyboard
    /// stop: Tab enters the sidebar once per destination and then leaves for the content and detail
    /// columns. A `List` row can expose its internal cells as key-view stops and keep Tab captured
    /// inside the sidebar, which blocks the keyboard-only path-action gate.
    private func sidebarRow(_ destination: NavigationDestination) -> some View {
        Button {
            selectedDestination = destination
        } label: {
            HStack(spacing: 8) {
                Image(systemName: destinationIcon(destination))
                    .symbolRenderingMode(.multicolor)
                    .frame(width: 18, alignment: .center)
                Text(destination.rawValue)
                Spacer(minLength: 8)
                if let badge = badgeCount(destination) {
                    Text("\(badge)")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                        .monospacedDigit()
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(selectedDestination == destination
                          ? Color.accentColor.opacity(0.2)
                          : Color.clear)
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibilityLabel(for: destination))
        .accessibilityAddTraits(selectedDestination == destination ? .isSelected : [])
        // VoiceOver activation selects exactly what a click selects: the same destination state
        // write, and therefore the same single R1 invalidation path.
        .accessibilityAction {
            selectedDestination = destination
        }
        .focused(_focusedDestination.projectedValue, equals: destination)
        .onKeyPress(.downArrow) {
            moveSidebarFocus(from: destination, offset: 1)
            return .handled
        }
        .onKeyPress(.upArrow) {
            moveSidebarFocus(from: destination, offset: -1)
            return .handled
        }
    }

    /// Arrow keys keep the accepted sidebar behavior: move to the adjacent destination (wrapping)
    /// and carry keyboard focus with the selection.
    private func moveSidebarFocus(from destination: NavigationDestination, offset: Int) {
        let all = NavigationDestination.allCases
        guard let index = all.firstIndex(of: destination) else { return }
        let target = all[(index + offset + all.count) % all.count]
        selectedDestination = target
        focusedDestination = target
    }

    /// Every badge is a live published snapshot fact. Before the first accepted snapshot (including
    /// while a saved display is shown), inventory counts stay absent; a successful live zero remains
    /// an explicit `0`. Diagnostics and Settings have no count to state.
    private func badgeCount(_ destination: NavigationDestination) -> Int? {
        guard let snapshot = model.snapshot else { return nil }
        return switch destination {
        case .overview:
            snapshot.conflictToolCount
        case .aiAgents:
            installedCount(in: .aiAgent)
        case .aiCodingTools:
            installedCount(in: .aiCodingTool)
        case .aiHarnesses:
            installedCount(in: .aiHarness)
        case .updates:
            snapshot.updateAvailableCount
        case .diagnostics, .settings:
            nil
        }
    }

    /// The spoken row name keeps the destination and the same badge count the row shows. Rows
    /// without a badge (Diagnostics, Settings) stay just the name.
    private func accessibilityLabel(for destination: NavigationDestination) -> String {
        guard let badge = badgeCount(destination) else { return destination.rawValue }
        return "\(destination.rawValue), \(badge)"
    }

    /// A presentation derivation of published snapshot facts: installed tools in one category.
    /// This is not a Core re-derivation — the install state comes verbatim from the diagnostic.
    private func installedCount(in category: ToolCategory) -> Int {
        model.entries.filter { entry in
            entry.definition.category == category && entry.installState != .notInstalled
        }.count
    }

    private func destinationIcon(_ destination: NavigationDestination) -> String {
        switch destination {
        case .overview:
            "square.grid.2x2"
        case .aiAgents:
            "brain.head.profile"
        case .aiCodingTools:
            "hammer"
        case .aiHarnesses:
            "shippingbox"
        case .updates:
            "arrow.triangle.2.circlepath"
        case .diagnostics:
            "stethoscope"
        case .settings:
            "gearshape"
        }
    }

    // MARK: - Detail

    @ViewBuilder
    private var detailView: some View {
        switch selectedDestination {
        case .diagnostics:
            DiagnosticsView(
                entry: model.selectedEntry,
                isDegradedEnvironment: model.isDegradedEnvironment,
                freshnessFailure: model.freshnessFailure
            )
        case .settings:
            SettingsView(model: model)
        case .overview, .aiAgents, .aiCodingTools, .aiHarnesses, .updates, .none:
            ToolDetailView(
                entry: model.selectedEntry,
                isDegradedEnvironment: model.isDegradedEnvironment,
                freshnessFailure: model.freshnessFailure,
                updateFailure: model.updateFailure,
                isVerifyingOwnership: model.phase == .verifyingOwnership,
                isCancellingOwnership: model.isCancelling,
                isPreparingUpdate: model.isPreparingUpdate,
                isExecutingUpdate: model.isExecutingUpdate,
                isPreparingUninstall: model.isPreparingUninstall,
                isExecutingUninstall: model.isExecutingUninstall,
                isBusy: model.isBusy,
                onVerifyOwnership: {
                    runAction {
                        await model.verifySelectedInstallation()
                    }
                },
                onCancelOwnership: {
                    cancelCurrentAction()
                },
                onPrepareUpdate: {
                    runAction {
                        await model.prepareSelectedUpdate()
                    }
                },
                onPrepareUninstall: {
                    runAction {
                        await model.prepareSelectedUninstall()
                    }
                }
            )
        }
    }

    /// The four sheet bindings. Each carries the presentation token its sheet was built with, so a
    /// dismissal that arrives after a replacement is installed cannot clear the replacement.
    private func npmUpdateSheetBinding(token: OperationPresentationToken?) -> Binding<Bool> {
        Binding(
            get: { model.isNpmUpdateSheetPresented },
            set: { presented in
                if !presented, let token { model.dismissUpdate(presenting: token) }
            }
        )
    }

    private func homebrewUpdateSheetBinding(token: OperationPresentationToken?) -> Binding<Bool> {
        Binding(
            get: { model.isHomebrewUpdateSheetPresented },
            set: { presented in
                if !presented, let token { model.dismissUpdate(presenting: token) }
            }
        )
    }

    private func npmUninstallSheetBinding(token: OperationPresentationToken?) -> Binding<Bool> {
        Binding(
            get: { model.isNpmUninstallSheetPresented },
            set: { presented in
                if !presented, let token { model.dismissUninstall(presenting: token) }
            }
        )
    }

    private func homebrewUninstallSheetBinding(token: OperationPresentationToken?) -> Binding<Bool> {
        Binding(
            get: { model.isHomebrewUninstallSheetPresented },
            set: { presented in
                if !presented, let token { model.dismissUninstall(presenting: token) }
            }
        )
    }

    private func uvToolUpdateSheetBinding(token: OperationPresentationToken?) -> Binding<Bool> {
        Binding(
            get: { model.isUvToolUpdateSheetPresented },
            set: { presented in
                if !presented, let token { model.dismissUpdate(presenting: token) }
            }
        )
    }

    private func uvToolUninstallSheetBinding(token: OperationPresentationToken?) -> Binding<Bool> {
        Binding(
            get: { model.isUvToolUninstallSheetPresented },
            set: { presented in
                if !presented, let token { model.dismissUninstall(presenting: token) }
            }
        )
    }

    // MARK: - Toolbar

    private var busyLabel: String {
        if model.isPreparingUpdate { return model.isCancelling ? "Cancelling…" : "Preparing Update…" }
        if model.isExecutingUpdate { return model.isCancelling ? "Cancelling…" : "Updating…" }
        if model.isPreparingUninstall { return model.isCancelling ? "Cancelling…" : "Preparing Uninstall…" }
        if model.isExecutingUninstall { return model.isCancelling ? "Cancelling…" : "Uninstalling…" }
        return switch model.phase {
        case .verifyingOwnership:
            model.isCancelling ? "Cancelling…" : "Verifying…"
        case .loadingLocal:
            "Scanning…"
        case .idle, .localReady, .checkingUpdates, .ready, .failed:
            "Checking…"
        }
    }

    @ToolbarContentBuilder
    private var toolbarItems: some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            if let snapshot = model.snapshot {
                HStack(spacing: 6) {
                    Text("\(snapshot.knownToolCount) known, \(snapshot.installedToolCount) installed")
                        .font(.caption)
                        .foregroundColor(.secondary)
                    if snapshot.updateAvailableCount > 0 {
                        Text("• \(snapshot.updateAvailableCount) update available")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    let conflictCount = snapshot.conflictToolCount
                    if conflictCount > 0 {
                        Text(conflictCount == 1 ? "• 1 conflict tool" : "• \(conflictCount) conflict tools")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                }
            }
        }

        ToolbarItemGroup(placement: .primaryAction) {
            if model.isBusy {
                HStack(spacing: 6) {
                    ProgressView()
                        .controlSize(.small)
                    Text(busyLabel)
                        .font(.caption)
                        .foregroundColor(.secondary)
                    Button("Cancel") {
                        cancelCurrentAction()
                    }
                    .buttonStyle(.borderless)
                    .font(.caption)
                    .disabled(model.isCancelling)
                }
            }

            Button {
                runAction {
                    await model.rescan()
                }
            } label: {
                Label("Rescan", systemImage: "arrow.clockwise")
            }
            .disabled(!model.admitsInventoryAction)
            .help("Rescan login-shell environment and local tools")

            Button {
                runAction {
                    await model.checkForUpdates()
                }
            } label: {
                Label("Check Updates", systemImage: "arrow.triangle.2.circlepath")
            }
            .disabled(!model.admitsInventoryAction)
            .help("Check for updates using cached metadata when valid")

            Button {
                runAction {
                    await model.refreshUpdates()
                }
            } label: {
                Label("Refresh Updates", systemImage: "arrow.clockwise.circle")
            }
            .disabled(!model.admitsInventoryAction)
            .help("Bypass cache and refresh update metadata")
        }
    }
}


/// Observes the hosting NSWindow for the normal will-close notification. Termination is owned by
/// `AgentLensTerminationDelegate`/`AppLifecycleGate`; this observer does not replace the window
/// delegate, so optional AppKit delegate methods continue to belong to the real owner.
private struct WindowCloseObserver: NSViewRepresentable {
    let onClose: @MainActor () async -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onClose: onClose) }

    func makeNSView(context: Context) -> NSView {
        let view = HostingWindowView()
        view.onWindowChange = { window in context.coordinator.attach(to: window) }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}

    final class Coordinator: NSObject, @unchecked Sendable {
        private let onClose: @MainActor () async -> Void
        private weak var window: NSWindow?
        private var observer: NSObjectProtocol?

        init(onClose: @escaping @MainActor () async -> Void) {
            self.onClose = onClose
        }

        @MainActor
        func attach(to window: NSWindow?) {
            guard self.window !== window else { return }
            if let observer { NotificationCenter.default.removeObserver(observer) }
            self.window = window
            guard let window else { return }
            observer = NotificationCenter.default.addObserver(
                forName: NSWindow.willCloseNotification, object: window, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.onCloseSynchronously() }
            }
        }

        private func onCloseSynchronously() {
            // The willClose notification is synchronous; release any pending preview here. The
            // application termination gate separately joins an active operation/reconciliation.
            Task { @MainActor [weak self] in await self?.onClose() }
        }

        deinit {
            if let observer { NotificationCenter.default.removeObserver(observer) }
        }
    }
}

private final class HostingWindowView: NSView {
    var onWindowChange: ((NSWindow?) -> Void)?
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        onWindowChange?(window)
    }
}

/// One application-wide termination seam. The window owns the state/model; this gate only keeps the
/// existing lifecycle hook and lets the AppKit termination delegate await that same cancellation/join.
@MainActor
public final class AppLifecycleGate {
    public static let shared = AppLifecycleGate()

    private struct Entry {
        let shouldWait: @MainActor () -> Bool
        let cancelAndJoin: @MainActor () async -> Void
    }

    private var entries: [UUID: Entry] = [:]
    private var terminationInProgress = false

    private init() {}

    public func register(
        shouldWait: @escaping @MainActor () -> Bool,
        cancelAndJoin: @escaping @MainActor () async -> Void
    ) -> UUID {
        let token = UUID()
        entries[token] = Entry(shouldWait: shouldWait, cancelAndJoin: cancelAndJoin)
        return token
    }

    public func unregister(_ token: UUID) {
        entries.removeValue(forKey: token)
    }

    public var needsWait: Bool {
        entries.values.contains { $0.shouldWait() }
    }

    public var isTerminating: Bool { terminationInProgress }

    /// True exactly once for the first termination request that has active work.
    public func beginTermination() -> Bool {
        guard !terminationInProgress, needsWait else { return false }
        terminationInProgress = true
        return true
    }

    public func prepareForTermination() async {
        for entry in Array(entries.values) {
            guard entry.shouldWait() else { continue }
            await entry.cancelAndJoin()
        }
    }
}

/// Actual product termination delegate. It is shared by the shipping App and the controlled native
/// host; there is no copied lifecycle approximation in the fixture.
@MainActor
public class AgentLensTerminationDelegate: NSObject, NSApplicationDelegate {
    public func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        !UserDefaults.standard.bool(forKey: AppRetentionController.menuBarPreferenceKey)
    }

    public func applicationShouldHandleReopen(
        _ sender: NSApplication,
        hasVisibleWindows flag: Bool
    ) -> Bool {
        guard !flag else { return false }
        guard let controller = AppRetentionController.registeredProductionController else {
            return false
        }
        controller.openMainWindow()
        return true
    }

    public func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if AppLifecycleGate.shared.beginTermination() {
            Task { @MainActor in
                await AppLifecycleGate.shared.prepareForTermination()
                sender.reply(toApplicationShouldTerminate: true)
            }
            return .terminateLater
        }
        return AppLifecycleGate.shared.needsWait ? .terminateLater : .terminateNow
    }
}
