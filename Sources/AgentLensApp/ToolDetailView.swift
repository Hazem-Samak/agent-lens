import SwiftUI
import AgentLensAppSupport
import AgentLensCore

public struct ToolDetailView: View {
    public let entry: InventoryEntry?
    public let isDegradedEnvironment: Bool
    public let freshnessFailure: InventoryViewModel.Failure?
    public let updateFailure: InventoryViewModel.Failure?
    public let isVerifyingOwnership: Bool
    public let isCancellingOwnership: Bool
    public let isPreparingUpdate: Bool
    public let isExecutingUpdate: Bool
    public let isPreparingUninstall: Bool
    public let isExecutingUninstall: Bool
    public let isBusy: Bool
    public let onVerifyOwnership: @MainActor () -> Void
    public let onCancelOwnership: @MainActor () -> Void
    public let onPrepareUpdate: @MainActor () -> Void
    public let onPrepareUninstall: @MainActor () -> Void

    public init(
        entry: InventoryEntry?,
        isDegradedEnvironment: Bool,
        freshnessFailure: InventoryViewModel.Failure?,
        updateFailure: InventoryViewModel.Failure?,
        isVerifyingOwnership: Bool = false,
        isCancellingOwnership: Bool = false,
        isPreparingUpdate: Bool = false,
        isExecutingUpdate: Bool = false,
        isPreparingUninstall: Bool = false,
        isExecutingUninstall: Bool = false,
        isBusy: Bool = false,
        onVerifyOwnership: @escaping @MainActor () -> Void = {},
        onCancelOwnership: @escaping @MainActor () -> Void = {},
        onPrepareUpdate: @escaping @MainActor () -> Void = {},
        onPrepareUninstall: @escaping @MainActor () -> Void = {}
    ) {
        self.entry = entry
        self.isDegradedEnvironment = isDegradedEnvironment
        self.freshnessFailure = freshnessFailure
        self.updateFailure = updateFailure
        self.isVerifyingOwnership = isVerifyingOwnership
        self.isCancellingOwnership = isCancellingOwnership
        self.isPreparingUpdate = isPreparingUpdate
        self.isExecutingUpdate = isExecutingUpdate
        self.isPreparingUninstall = isPreparingUninstall
        self.isExecutingUninstall = isExecutingUninstall
        self.isBusy = isBusy
        self.onVerifyOwnership = onVerifyOwnership
        self.onCancelOwnership = onCancelOwnership
        self.onPrepareUpdate = onPrepareUpdate
        self.onPrepareUninstall = onPrepareUninstall
    }

    public var body: some View {
        Group {
            if let entry {
                detailContent(entry)
            } else {
                ContentUnavailableView(
                    "No Tool Selected",
                    systemImage: "wrench.and.screwdriver",
                    description: Text("Select a tool from the inventory to view its details.")
                )
            }
        }
        .navigationTitle(entry?.definition.displayName ?? "Tool Details")
    }

    private func detailContent(_ entry: InventoryEntry) -> some View {
        let presentation = ManagementPresentation(entry: entry)
        return ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if isDegradedEnvironment {
                    degradedEnvironmentBanner
                }

                if let freshnessFailure {
                    freshnessFailureBanner(freshnessFailure)
                }

                if let updateFailure {
                    updateFailureBanner(updateFailure)
                }

                headerSection(entry)

                Divider()

                installationSection(entry)

                Divider()

                ownershipSection(entry)

                // The Manage block renders the frozen presentation: any offered uninstall
                // affordance (npm or Homebrew) plus the manager-limit sentences. A not-installed
                // Homebrew entry has neither, so it never gets an empty section.
                if hasDeclaredNpmPackage(entry) || presentation.uninstall != .hidden
                    || !presentation.otherLimits.isEmpty {
                    Divider()
                    managementSection(entry, presentation: presentation)
                }

                Divider()

                metadataSection(entry)

                Divider()

                updateSection(entry, presentation: presentation)
            }
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: Banners

    private var degradedEnvironmentBanner: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundColor(.orange)
                .font(.body)
            VStack(alignment: .leading, spacing: 2) {
                Text("Degraded Environment")
                    .font(.subheadline)
                    .fontWeight(.semibold)
                Text("The login shell could not be captured; PATH uses the documented fallback PATH. Results may not represent the login shell's authoritative PATH.")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
    }

    private func freshnessFailureBanner(_ failure: InventoryViewModel.Failure) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.circle.fill")
                .foregroundColor(.orange)
                .font(.body)
            VStack(alignment: .leading, spacing: 2) {
                Text("Rescan Failed")
                    .font(.subheadline)
                    .fontWeight(.semibold)
                Text("\(failure.message). Displaying retained local inventory.")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
    }

    private func updateFailureBanner(_ failure: InventoryViewModel.Failure) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.circle.fill")
                .foregroundColor(.orange)
                .font(.body)
            VStack(alignment: .leading, spacing: 2) {
                Text("Update Check Failed")
                    .font(.subheadline)
                    .fontWeight(.semibold)
                Text("\(failure.message). Displaying retained local inventory.")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
    }

    // MARK: Header

    private func headerSection(_ entry: InventoryEntry) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(entry.definition.displayName)
                .font(.title)
                .fontWeight(.bold)
                .accessibilityAddTraits(.isHeader)

            HStack(spacing: 8) {
                Text(entry.definition.executableName)
                    .font(.subheadline)
                    .fontDesign(.monospaced)
                    .foregroundColor(.secondary)

                Text("•")
                    .foregroundColor(.secondary)

                Text(entry.registryID)
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        }
    }

    // MARK: Installation Details

    private func installationSection(_ entry: InventoryEntry) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Installation")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)

            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 10) {
                GridRow {
                    Text("State")
                        .foregroundColor(.secondary)
                    installStateText(entry.installState)
                }

                GridRow {
                    Text("Local Version")
                        .foregroundColor(.secondary)
                    Text(entry.diagnostic.detectedTool.version ?? "—")
                        .fontDesign(.monospaced)
                }

                GridRow {
                    Text("Source (heuristic)")
                        .foregroundColor(.secondary)
                    Text(entry.diagnostic.detectedTool.source.isEmpty ? "—" : entry.diagnostic.detectedTool.source)
                }

                GridRow(alignment: .top) {
                    Text("Selected Entry")
                        .foregroundColor(.secondary)
                    pathActionRow(entry, .selectedEntry, rowLabel: "Selected Entry")
                }

                GridRow(alignment: .top) {
                    Text("Resolved Target")
                        .foregroundColor(.secondary)
                    pathActionRow(entry, .resolvedTarget, rowLabel: "Resolved Target")
                }
            }
            .font(.subheadline)
        }
    }

    // MARK: Ownership Verification

    /// Explicit, read-only installation ownership. The action is only offered for a
    /// selected winner or off-PATH candidate; absent and inconsistent diagnostics never
    /// expose a trigger that could run manager queries.
    private func ownershipSection(_ entry: InventoryEntry) -> some View {
        OwnershipVerificationView(
            entry: entry,
            isVerifying: isVerifyingOwnership,
            isCancelling: isCancellingOwnership,
            canVerify: Self.canVerifyOwnership(entry),
            isBusy: isBusy,
            onVerify: onVerifyOwnership,
            onCancel: onCancelOwnership
        )
    }

    /// The single winner/off-PATH ownership-verification rule. The menu bar reuses this predicate,
    /// so the eligibility rule exists in exactly one place.
    static func canVerifyOwnership(_ entry: InventoryEntry) -> Bool {
        switch entry.diagnostic.selection {
        case .winner, .offPath:
            true
        case .notInstalled, .inconsistent:
            false
        }
    }

    // MARK: Management

    private func hasDeclaredNpmPackage(_ entry: InventoryEntry) -> Bool {
        entry.definition.packages.contains { $0.manager == .npm }
    }

    /// The Manage section renders the frozen `ManagementPresentation`: the shared uninstall slot
    /// for a declared npm or Homebrew manager, plus the manager-limit sentences as text. No
    /// eligibility predicate is re-derived here — the model already decided what is offered and
    /// why not.
    private func managementSection(
        _ entry: InventoryEntry,
        presentation: ManagementPresentation
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Manage")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            if hasDeclaredNpmPackage(entry) || presentation.uninstall != .hidden {
                uninstallAffordance(entry, affordance: presentation.uninstall)
            }
            ForEach(presentation.otherLimits, id: \.self) { limit in
                Text(limit)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder
    private func uninstallAffordance(
        _ entry: InventoryEntry,
        affordance: ManagementPresentation.UninstallAffordance
    ) -> some View {
        switch affordance {
        case .prepareNpmUninstall:
            if let verified = entry.ownership?.verifiedInstallation {
                Text("Verified npm-global package: \(verified.packageName)")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
            }
            Button(role: .destructive) {
                onPrepareUninstall()
            } label: {
                Label(isPreparingUninstall ? "Preparing Uninstall…" : "Uninstall…",
                      systemImage: "trash")
            }
            .disabled(isBusy)
            Text("Prepares an exact preview first. Confirmation, output and the post-removal PATH delta are shown before anything is removed.")
                .font(.caption)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        case .prepareFormulaUninstall, .prepareCaskUninstall:
            brewUninstallAffordance(entry, affordance: affordance)
        case .prepareUvToolUninstall:
            uvToolUninstallAffordance(entry)
        case .unavailable(let text), .needsVerification(let text):
            Text(text)
                .font(.caption)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        case .hidden:
            EmptyView()
        }
    }

    /// The Homebrew Uninstall control. The preview (not this control) carries the full identity,
    /// argv and whole-cask disclosure; the cask hint names the companion-app consequence.
    @ViewBuilder
    private func brewUninstallAffordance(
        _ entry: InventoryEntry,
        affordance: ManagementPresentation.UninstallAffordance
    ) -> some View {
        let isCask = affordance == .prepareCaskUninstall
        if let verified = entry.ownership?.verifiedInstallation {
            Text("Verified \(isCask ? "Homebrew cask" : "Homebrew formula"): \(verified.packageName)")
                .font(.subheadline)
                .foregroundColor(.secondary)
        }
        Button(role: .destructive) {
            onPrepareUninstall()
        } label: {
            Label(isPreparingUninstall ? "Preparing Uninstall..." : "Uninstall...",
                  systemImage: "trash")
        }
        .disabled(isBusy)
        .accessibilityLabel(
            isCask
                ? "Uninstall Homebrew cask \(entry.definition.displayName)"
                : "Uninstall Homebrew formula \(entry.definition.displayName)"
        )
        .accessibilityHint(
            isCask
                ? "Prepares an exact preview of the Homebrew cask removal. Cask removal may remove a companion app, not only the selected CLI."
                : "Prepares an exact preview of the Homebrew formula removal before anything is removed."
        )
        // Preview first, result afterwards: the confirmation shows the exact command and its
        // effects, and only a completed removal shows its output and the post-removal PATH delta.
        Text("Prepares an exact preview of the reviewed command and its effects for confirmation. The removal's output and the post-removal PATH delta appear when it finishes.")
            .font(.caption)
            .foregroundColor(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// The uv tool Uninstall control. The preview (not this control) carries the verified identity,
    /// the exact argv and every receipt-declared shim it may remove.
    @ViewBuilder
    private func uvToolUninstallAffordance(_ entry: InventoryEntry) -> some View {
        if let verified = entry.ownership?.verifiedInstallation {
            Text("Verified uv tool: \(verified.packageName)")
                .font(.subheadline)
                .foregroundColor(.secondary)
        }
        Button(role: .destructive) {
            onPrepareUninstall()
        } label: {
            Label(isPreparingUninstall ? "Preparing Uninstall..." : "Uninstall...",
                  systemImage: "trash")
        }
        .disabled(isBusy)
        .accessibilityLabel("Uninstall uv tool package \(entry.definition.displayName)")
        .accessibilityHint(
            "Prepares an exact preview of the uv tool uninstall, including every receipt-declared shim, before anything is removed."
        )
        Text("Prepares an exact preview of the reviewed command and its effects for confirmation. The removal's output and the post-removal PATH delta appear when it finishes.")
            .font(.caption)
            .foregroundColor(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: Metadata

    /// Registry-declared facts for the selected entry. Nothing here is cached in
    /// local view state, so switching tools replaces every value and deselecting
    /// the tool clears the whole detail view.
    private func metadataSection(_ entry: InventoryEntry) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Tool Metadata")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)

            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 10) {
                GridRow {
                    Text("Category")
                        .foregroundColor(.secondary)
                    Text(entry.definition.category.label)
                }

                GridRow(alignment: .top) {
                    Text("Declared Packages")
                        .foregroundColor(.secondary)
                    declaredPackagesView(entry.definition.packages)
                }

                if let informationURL = entry.definition.informationURL {
                    GridRow(alignment: .top) {
                        Text("Official Information")
                            .foregroundColor(.secondary)
                        metadataLink(informationURL)
                    }
                }

                if let uninstallURL = entry.definition.uninstallInstructionsURL {
                    GridRow(alignment: .top) {
                        Text("Uninstall Instructions")
                            .foregroundColor(.secondary)
                        metadataLink(uninstallURL)
                    }
                }
            }
            .font(.subheadline)
        }
    }

    @ViewBuilder
    private func declaredPackagesView(_ packages: [DeclaredPackage]) -> some View {
        if packages.isEmpty {
            Text("No declared package")
                .foregroundColor(.secondary)
        } else {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(packages.indices, id: \.self) { index in
                    Text("\(packages[index].manager.label): \(packages[index].name)")
                        .lineLimit(nil)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func metadataLink(_ url: URL) -> some View {
        Link(destination: url) {
            Text(url.absoluteString)
                .lineLimit(nil)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func installStateText(_ state: InstallState) -> some View {
        switch state {
        case .installedAndOnPath:
            Text("Installed and on PATH")
                .fontWeight(.medium)
        case .installedNotOnPath:
            Text("Installed, off PATH")
                .fontWeight(.medium)
                .foregroundColor(.orange)
        case .notInstalled:
            Text("Not installed")
                .foregroundColor(.secondary)
        }
    }

    /// Identity key for a path-action row. Distinguishes registry ID, field,
    /// both path values (nil-preserving) and their eligibility, so transient
    /// feedback resets when the tool or its paths change without flattening
    /// path contents into an ambiguous concatenation.
    private struct PathActionRowIdentity: Hashable {
        let registryID: String
        let field: PathActionTarget.Field
        let entryPath: String?
        let targetPath: String?
        let entryEligibility: PathActionTarget.Ineligibility?
        let targetEligibility: PathActionTarget.Ineligibility?
    }

    private func pathActionRow(
        _ entry: InventoryEntry,
        _ field: PathActionTarget.Field,
        rowLabel: String
    ) -> some View {
        let targets = PathActionTarget.targets(for: entry)
        let selected = targets.first { $0.field == .selectedEntry }
        let resolved = targets.first { $0.field == .resolvedTarget }
        let target = (field == .selectedEntry ? selected : resolved)
            ?? PathActionTarget(field: field, path: nil, ineligibility: .missingValue)
        let identity = PathActionRowIdentity(
            registryID: entry.registryID,
            field: field,
            entryPath: selected?.path,
            targetPath: resolved?.path,
            entryEligibility: selected?.ineligibility,
            targetEligibility: resolved?.ineligibility
        )
        return PathActionRow(
            target: target,
            toolName: entry.definition.displayName,
            rowLabel: rowLabel
        )
        .id(identity)
    }

    // MARK: Update Status

    private func updateSection(
        _ entry: InventoryEntry,
        presentation: ManagementPresentation
    ) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Update Status")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)

            if let update = entry.update {
                Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 10) {
                    GridRow {
                        Text("Status")
                            .foregroundColor(.secondary)
                        updateStatusLabel(update.status)
                    }

                    GridRow {
                        Text("Local Version")
                            .foregroundColor(.secondary)
                        Text(installedVersionText(update.status))
                            .fontDesign(.monospaced)
                    }

                    GridRow {
                        Text(latestMetadataLabel(update))
                            .foregroundColor(.secondary)
                        Text(latestVersionText(update.status))
                            .fontDesign(.monospaced)
                    }

                    if let package = update.npmPackage {
                        GridRow(alignment: .top) {
                            Text("npm Package")
                                .foregroundColor(.secondary)
                            Text(package)
                                .fontDesign(.monospaced)
                        }
                        GridRow(alignment: .top) {
                            Text("npm Registry / Tag")
                                .foregroundColor(.secondary)
                            Text("\(update.npmRegistry ?? "—") / \(update.npmTag ?? "—")")
                                .fontDesign(.monospaced)
                        }
                        GridRow(alignment: .top) {
                            Text("npm Version Observed")
                                .foregroundColor(.secondary)
                            Text(update.npmVersion ?? "unknown")
                                .fontDesign(.monospaced)
                        }
                    }

                    if let python = update.pythonContext {
                        GridRow(alignment: .top) {
                            Text("Python Project")
                                .foregroundColor(.secondary)
                            Text(python.project)
                                .fontDesign(.monospaced)
                        }
                        GridRow(alignment: .top) {
                            Text("Python Manager")
                                .foregroundColor(.secondary)
                            Text(python.manager.label)
                        }
                        GridRow(alignment: .top) {
                            Text("Python Interpreter")
                                .foregroundColor(.secondary)
                            Text(python.interpreterVersion ?? "unknown")
                                .fontDesign(.monospaced)
                        }
                        if let registry = python.registry {
                            GridRow(alignment: .top) {
                                Text("Python Registry")
                                    .foregroundColor(.secondary)
                                Text(registry)
                            }
                        }
                    }

                    if case .unknown(_, let reason) = update.status {
                        GridRow(alignment: .top) {
                            Text("Reason")
                                .foregroundColor(.secondary)
                            Text(plainLanguageReason(
                                reason,
                                npm: update.npmPackage != nil,
                                python: update.pythonContext
                            ))
                                .foregroundColor(.secondary)
                        }
                    }

                    if let kegVersion = update.selectedKegVersion {
                        GridRow {
                            Text("Selected Keg Version")
                                .foregroundColor(.secondary)
                            Text(kegVersion)
                                .fontDesign(.monospaced)
                        }
                    }

                    if let provenanceText = provenanceDescription(update) {
                        GridRow(alignment: .top) {
                            Text("Provenance")
                                .foregroundColor(.secondary)
                            Text(provenanceText)
                                .foregroundColor(.secondary)
                        }
                    }
                }
                .font(.subheadline)
            } else {
                Text("Not checked")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
            }

            updateAffordance(entry, presentation.update)
        }
    }

    /// The one update affordance, exactly as the frozen presentation decided it. The titles,
    /// system image, and disabled rule are the accepted M10 control.
    @ViewBuilder
    private func updateAffordance(
        _ entry: InventoryEntry,
        _ affordance: ManagementPresentation.UpdateAffordance
    ) -> some View {
        switch affordance {
        case .prepareNpmUpdate:
            Button {
                onPrepareUpdate()
            } label: {
                Label(isPreparingUpdate ? "Preparing Update…" : "Prepare Update…",
                      systemImage: "arrow.down.circle")
            }
            .disabled(isBusy)
        case .prepareFormulaUpdate, .prepareCaskUpdate:
            let isCask = affordance == .prepareCaskUpdate
            Button {
                onPrepareUpdate()
            } label: {
                Label(isPreparingUpdate ? "Preparing Update..." : "Prepare Update...",
                      systemImage: "arrow.down.circle")
            }
            .disabled(isBusy)
            .accessibilityLabel(
                isCask
                    ? "Prepare Homebrew cask update for \(entry.definition.displayName)"
                    : "Prepare Homebrew formula update for \(entry.definition.displayName)"
            )
            .accessibilityHint(
                isCask
                    ? "Prepares an exact preview of the reviewed Homebrew cask update before anything is changed."
                    : "Prepares an exact preview of the reviewed Homebrew formula update before anything is changed."
            )
        case .prepareUvToolUpdate:
            if let verified = entry.ownership?.verifiedInstallation {
                Text("Verified uv tool: \(verified.packageName)")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
            }
            Button {
                onPrepareUpdate()
            } label: {
                Label(isPreparingUpdate ? "Preparing Update..." : "Prepare Update...",
                      systemImage: "arrow.down.circle")
            }
            .disabled(isBusy)
            .accessibilityLabel(
                "Prepare uv tool update for \(entry.definition.displayName)"
            )
            .accessibilityHint(
                "Prepares an exact preview of the reviewed uv tool upgrade, including the verified base interpreter it reuses, before anything is changed."
            )
        case .unavailable(let text):
            Text(text)
                .font(.caption)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        case .hidden:
            EmptyView()
        }
    }

    @ViewBuilder
    private func updateStatusLabel(_ status: VersionStatus) -> some View {
        switch status {
        case .upToDate:
            Text("Up to date")
                .fontWeight(.medium)
        case .updateAvailable:
            Text("Update available")
                .fontWeight(.medium)
                .foregroundColor(.accentColor)
        case .unknown:
            Text("Unknown")
                .foregroundColor(.secondary)
        }
    }

    /// The version cell's label names the manager that produced the published result. A Homebrew
    /// cask and formula are separate owners, so they get separate labels; an npm result keeps its
    /// accepted label byte-identical.
    private func latestMetadataLabel(_ update: ToolUpdateResult) -> String {
        if update.npmPackage != nil { return "Latest Known npm Metadata" }
        if update.pythonContext != nil { return "Latest Known PyPI Metadata" }
        if update.caskToken != nil { return "Latest Known Homebrew Cask Metadata" }
        if update.formulaStem != nil { return "Latest Known Homebrew Formula Metadata" }
        return "Latest Known Homebrew Metadata"
    }

    private func installedVersionText(_ status: VersionStatus) -> String {
        switch status {
        case .upToDate(let installed, _), .updateAvailable(let installed, _):
            return installed.text
        case .unknown(let installed, _):
            return installed?.text ?? "—"
        }
    }

    private func latestVersionText(_ status: VersionStatus) -> String {
        switch status {
        case .upToDate(_, let latest), .updateAvailable(_, let latest):
            return latest.text
        case .unknown:
            return "—"
        }
    }

    private func plainLanguageReason(
        _ reason: UnknownReason,
        npm: Bool = false,
        python: PythonUpdateContext? = nil
    ) -> String {
        switch reason {
        case .noRegistry:
            "No registry"
        case .networkUnavailable:
            "Network unavailable"
        case .probeFailed:
            "Update probe failed"
        case .rateLimited:
            "Rate limited"
        case .notChecked:
            "Update check not requested"
        case .notInstalled:
            "Not installed"
        case .unsupportedSource:
            "Unsupported installation manager"
        case .installedVersionUnavailable:
            "Installed version unavailable"
        case .unsupportedVersion:
            "Unsupported version format"
        case .managerUnavailable:
            npm ? "npm not available on PATH" : "Homebrew not available on PATH"
        case .managerMismatch:
            "Selected executable is not in the Homebrew Cellar"
        case .identityUnverified:
            "Selected package could not be verified"
        case .diagnosticInconsistent:
            "PATH diagnostics are inconsistent"
        case .newerThanKnownMetadata:
            "Installed version is newer than known metadata"
        case .unsupportedRegistry:
            switch python?.provenance {
            case .customIndex:
                "Python package is from a custom index; PyPI was not queried"
            case .nonRegistrySource:
                "Python package is from a direct or non-registry source; PyPI was not queried"
            case .unknown:
                "Python package provenance is unknown; PyPI was not queried"
            case .publicPyPI, nil:
                "Unsupported registry"
            }
        case .unsupportedChannel:
            "Unsupported update channel"
        case .budgetExhausted:
            "Update stage budget exhausted"
        case .metadataInvalid:
            "Invalid metadata"
        case .queryTimedOut:
            "Metadata query timed out"
        case .pythonInterpreterIncompatible:
            "No newer release was shown to support this Python interpreter"
        case .caskTracksLatest:
            "Cask version tracks latest; no comparable latest version"
        case .caskAutoUpdates:
            "Cask manages its own updates; no comparable latest version"
        case .caskDisabled:
            "Cask is disabled; Homebrew does not upgrade it"
        case .caskMetadataInconsistent:
            "Cask installation and manager metadata disagree"
        }
    }

    private func provenanceDescription(_ result: ToolUpdateResult) -> String? {
        if let python = result.pythonContext {
            var identity = "project \(python.project), \(python.manager.label)"
            if let interpreter = python.interpreterVersion {
                identity += ", Python \(interpreter)"
            }
            switch result.provenance {
            case .none:
                return nil
            case .freshProbe(let observedAt):
                return "PyPI Simple JSON metadata (\(identity)); checked at \(formatTimestamp(observedAt))"
            case .cache(let observedAt):
                return "PyPI Simple JSON metadata cache (\(identity)); observed at \(formatTimestamp(observedAt))"
            }
        }
        if let package = result.npmPackage, let registry = result.npmRegistry, let tag = result.npmTag {
            let identity = "npm package \(package), registry \(registry), tag \(tag); npm version \(result.npmVersion ?? "unknown")"
            switch result.provenance {
            case .none:
                return nil
            case .freshProbe(let observedAt):
                return "npm metadata (\(identity)); checked at \(formatTimestamp(observedAt))"
            case .cache(let observedAt):
                return "npm metadata cache (\(identity)); observed at \(formatTimestamp(observedAt))"
            }
        }
        switch result.provenance {
        case .none:
            return nil
        case .freshProbe(let observedAt):
            return "Homebrew metadata; checked at \(formatTimestamp(observedAt))"
        case .cache(let observedAt):
            return "Homebrew metadata cache; observed at \(formatTimestamp(observedAt))"
        }
    }

    private func formatTimestamp(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        formatter.timeZone = TimeZone(identifier: "UTC")
        return formatter.string(from: date)
    }
}
