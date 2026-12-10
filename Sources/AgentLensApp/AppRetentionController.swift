// AppRetentionController — the single app-owned service/model and process-lifetime maintenance.

import AppKit
import AgentLensAppSupport
import AgentLensCore
import Foundation
import Observation

@MainActor
@Observable
final class AppRetentionController {
    static let shared = AppRetentionController()
    static let menuBarPreferenceKey = "AgentLens.menuBarItemEnabled"
    static let periodicChecksPreferenceKey = "AgentLens.periodicChecksEnabled"
    static let mainWindowID = "main"
    private(set) static var registeredProductionController: AppRetentionController?

    let service: InventoryService
    let model: InventoryViewModel
    private let periodicScheduler: PeriodicUpdateScheduler
    private(set) var periodicChecksEnabled = false

    @ObservationIgnored private var automaticRefreshTask: Task<Void, Never>?
    @ObservationIgnored private var lifecycleToken: UUID?
    @ObservationIgnored private var periodicLifecycleToken: UUID?
    @ObservationIgnored private var activationObserver: NSObjectProtocol?
    @ObservationIgnored private var wakeObserver: NSObjectProtocol?
    @ObservationIgnored private var preferenceObserver: NSObjectProtocol?
    @ObservationIgnored private var openMainWindowAction: (@MainActor () -> Void)?
    @ObservationIgnored private var statusItem: NSStatusItem?
    @ObservationIgnored private var statusSummaryItem: NSMenuItem?
    @ObservationIgnored private var statusItemActionTarget: StatusItemActionTarget?

    private init() {
        let service = MainWindow.makeDefaultService()
        let model = InventoryViewModel(
            service: service,
            savedInventoryStore: SavedInventoryStore()
        )
        self.service = service
        self.model = model
        model.prepareSavedInventoryForStartup()
        self.periodicScheduler = PeriodicUpdateScheduler(
            clock: .continuous(),
            attempt: { [weak model] onAdmitted in
                guard let model else { return .deferred }
                return await model.checkForUpdatesAutomatically(onAdmitted: onAdmitted)
            }
        )

        lifecycleToken = AppLifecycleGate.shared.register(
            shouldWait: { [weak self] in self?.automaticRefreshTask != nil },
            cancelAndJoin: { [weak self] in await self?.cancelAutomaticRefreshAndJoin() }
        )
        periodicLifecycleToken = AppLifecycleGate.shared.register(
            shouldWait: { [weak self] in self?.periodicScheduler.hasWork ?? false },
            cancelAndJoin: { [weak self] in await self?.periodicScheduler.stopAndJoin() }
        )
        installLifecycleObservers()
        installPreferenceObserver()
        synchronizeStatusItemWithPreference()
        observeModelStatusChanges()
        Task { @MainActor [weak self] in await self?.synchronizePeriodicPreference() }
    }

    func installOpenMainWindowAction(_ action: @escaping @MainActor () -> Void) {
        openMainWindowAction = action
    }

    static func registerProductionController(_ controller: AppRetentionController) {
        registeredProductionController = controller
    }

    func openMainWindow() {
        openMainWindowAction?()
    }

    /// A label for the inserted status item and its menu. A cached-only launch always states the
    /// saved observation date and never suggests that updates have been checked.
    var statusSummary: String {
        let inventorySummary: String
        if let snapshot = model.snapshot {
            let freshness = model.freshnessFailure == nil ? "" : " · Scan failed; showing stale results"
            inventorySummary = "\(updateSummary(for: snapshot)) · \(snapshot.conflictToolCount) conflicts\(freshness)"
        } else if let saved = model.savedInventory {
            let date = saved.observedAt.formatted(date: .abbreviated, time: .shortened)
            inventorySummary = "Updates not checked · Saved \(saved.conflictToolCount) conflicts · \(date)"
        } else {
            inventorySummary = "Updates unknown · conflicts unknown"
        }
        guard periodicChecksEnabled else { return inventorySummary }
        return "\(inventorySummary) · \(model.updateCheckStatusText)"
    }

    var compactStatusLabel: String {
        if let snapshot = model.snapshot {
            let knownUpdateCount = compactUpdateCount(for: snapshot)
            return "\(knownUpdateCount)·\(snapshot.conflictToolCount)"
        }
        if let saved = model.savedInventory { return "?·\(saved.conflictToolCount)" }
        return "?"
    }

    private func compactUpdateCount(for snapshot: InventorySnapshot) -> String {
        let statuses = snapshot.entries.compactMap { $0.update?.status }
        let available = snapshot.updateAvailableCount
        if available > 0 { return String(available) }
        guard !statuses.isEmpty,
              statuses.count == snapshot.entries.count,
              !statuses.contains(where: { if case .unknown = $0 { true } else { false } })
        else {
            return "?"
        }
        return "0"
    }

    private func updateSummary(for snapshot: InventorySnapshot) -> String {
        let statuses = snapshot.entries.compactMap { $0.update?.status }
        guard !statuses.isEmpty else { return "Updates not checked" }
        let available = snapshot.updateAvailableCount
        if available > 0 { return "\(available) updates available" }
        guard statuses.count == snapshot.entries.count else { return "Updates unknown" }
        if statuses.contains(where: { if case .unknown = $0 { true } else { false } }) {
            return "Updates unknown"
        }
        return "0 updates"
    }

    private func installLifecycleObservers() {
        activationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in self?.applicationDidBecomeActive() }
        }

        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in self?.workspaceDidWake() }
        }
    }

    private func installPreferenceObserver() {
        preferenceObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.synchronizeStatusItemWithPreference()
                await self.synchronizePeriodicPreference()
            }
        }
    }

    private func observeModelStatusChanges() {
        withObservationTracking {
            _ = model.snapshot
            _ = model.savedInventory
            _ = model.freshnessFailure
            _ = model.phase
            _ = model.isUpdateCheckInProgress
            _ = model.lastUpdateCheckObservation
            _ = periodicChecksEnabled
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.updateStatusItemContents()
                self.observeModelStatusChanges()
            }
        }
    }

    private func synchronizeStatusItemWithPreference() {
        let shouldInsert = UserDefaults.standard.bool(forKey: Self.menuBarPreferenceKey)
        if shouldInsert, statusItem == nil {
            insertStatusItem()
        } else if !shouldInsert, let statusItem {
            NSStatusBar.system.removeStatusItem(statusItem)
            self.statusItem = nil
            statusSummaryItem = nil
            statusItemActionTarget = nil
        }
        updateStatusItemContents()
    }

    private func insertStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        let target = StatusItemActionTarget(controller: self)
        let menu = NSMenu()
        let summary = NSMenuItem(title: statusSummary, action: nil, keyEquivalent: "")
        summary.isEnabled = false
        menu.addItem(summary)
        menu.addItem(.separator())
        let openItem = NSMenuItem(
            title: "Open Agent Lens",
            action: #selector(StatusItemActionTarget.openAgentLens(_:)),
            keyEquivalent: ""
        )
        openItem.target = target
        menu.addItem(openItem)
        let quitItem = NSMenuItem(
            title: "Quit Agent Lens",
            action: #selector(StatusItemActionTarget.quitAgentLens(_:)),
            keyEquivalent: ""
        )
        quitItem.target = target
        menu.addItem(quitItem)
        item.menu = menu
        statusItem = item
        statusSummaryItem = summary
        statusItemActionTarget = target
        updateStatusItemContents()
    }

    private func updateStatusItemContents() {
        guard let statusItem else { return }
        if let button = statusItem.button {
            button.image = NSImage(
                systemSymbolName: "shippingbox",
                accessibilityDescription: "Agent Lens"
            )
            button.imagePosition = .imageLeading
            button.title = compactStatusLabel
            button.toolTip = statusSummary
            button.setAccessibilityLabel("Agent Lens. \(statusSummary)")
        }
        statusSummaryItem?.title = statusSummary
    }

    private func applicationDidBecomeActive() {
        // The initial loading state owns startup. Once launch has settled, a real activation can
        // request maintenance immediately if the last capture-backed scan is stale.
        requestAutomaticRefresh()
        periodicScheduler.checkIfDue()
    }

    private func workspaceDidWake() {
        requestAutomaticRefresh()
        periodicScheduler.checkIfDue()
    }

    private func synchronizePeriodicPreference() async {
        let enabled = UserDefaults.standard.bool(forKey: Self.periodicChecksPreferenceKey)
        periodicChecksEnabled = enabled
        await periodicScheduler.setEnabled(enabled && !AppLifecycleGate.shared.isTerminating)
    }

    private func requestAutomaticRefresh() {
        guard model.phase != .idle,
              !AppLifecycleGate.shared.isTerminating,
              automaticRefreshTask == nil
        else {
            return
        }
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.automaticRefreshTask = nil }
            await self.model.refreshLocalInventoryIfStale()
        }
        automaticRefreshTask = task
    }

    private func cancelAutomaticRefreshAndJoin() async {
        guard let automaticRefreshTask else { return }
        automaticRefreshTask.cancel()
        await automaticRefreshTask.value
        self.automaticRefreshTask = nil
    }
}

@MainActor
private final class StatusItemActionTarget: NSObject {
    weak var controller: AppRetentionController?

    init(controller: AppRetentionController) {
        self.controller = controller
    }

    @objc func openAgentLens(_ sender: NSMenuItem) {
        _ = sender
        controller?.openMainWindow()
    }

    @objc func quitAgentLens(_ sender: NSMenuItem) {
        _ = sender
        NSApp.terminate(nil)
    }
}
