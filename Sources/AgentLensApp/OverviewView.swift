// OverviewView — M12-B summary destination (R14).
//
// Overview is a SUMMARY, never a second inventory: summary tiles derived from the published
// snapshot plus the degraded-environment banner. There is deliberately no all-tools table here —
// the three category destinations partition the catalogue, so a second full list could disagree
// with them.
//
// A non-empty search replaces the tiles with matches across every category (scope `.all`, registry
// order). Choosing a match navigates into that tool's category scope and selects its registry ID;
// those two writes are the ViewModel's own R1 triggers, so a pending confirmation is released.
//
// The conflict summary section is M12-C. Its placement is marked below; nothing is built here.

import SwiftUI
import AgentLensAppSupport
import AgentLensCore

public struct OverviewView: View {
    @Bindable var model: InventoryViewModel
    private let onRescan: (@MainActor () -> Void)?
    private let onSelectMatch: (InventoryEntry) -> Void
    private let onShowPathEvidence: (String) -> Void

    public init(
        model: InventoryViewModel,
        onRescan: (@MainActor () -> Void)? = nil,
        onSelectMatch: @escaping (InventoryEntry) -> Void,
        onShowPathEvidence: @escaping (String) -> Void
    ) {
        self.model = model
        self.onRescan = onRescan
        self.onSelectMatch = onSelectMatch
        self.onShowPathEvidence = onShowPathEvidence
    }

    public var body: some View {
        Group {
            if model.snapshot == nil, let savedInventory = model.savedInventory {
                savedSummary(savedInventory)
            } else if model.entries.isEmpty {
                InventoryEmptyStateView(model: model, onRescan: onRescan)
            } else if isSearching {
                matchResults
            } else {
                summary
            }
        }
        .navigationTitle("Overview")
        .searchable(
            text: $model.searchText,
            placement: .toolbar,
            prompt: "Search name, executable, or path"
        )
    }

    private var isSearching: Bool {
        !model.searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    // MARK: Summary

    /// Cached facts are rendered through their own value type. This view has no row selection,
    /// navigation, PATH evidence, ownership, update status, or operation controls.
    private func savedSummary(_ savedInventory: SavedInventory) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Saved Inventory")
                        .font(.title2)
                        .fontWeight(.semibold)
                    Text("Observed \(savedInventory.observedAt.formatted(date: .abbreviated, time: .shortened))")
                        .font(.subheadline)
                        .foregroundColor(.secondary)

                    if let failure = model.freshnessFailure {
                        Label("The latest local scan failed", systemImage: "exclamationmark.triangle.fill")
                            .font(.subheadline)
                            .foregroundColor(.orange)
                        Text(failure.message)
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    } else if model.isBusy {
                        ProgressView("Scanning for current local inventory…")
                            .font(.subheadline)
                    } else {
                        Text("Live inventory has not loaded yet.")
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                    }
                }

                if savedInventory.isDegradedEnvironment {
                    savedDegradedEnvironmentBanner
                }

                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: 150), spacing: 12)],
                    alignment: .leading,
                    spacing: 12
                ) {
                    tile("Known tools", count: savedInventory.knownToolCount)
                    tile("Installed", count: savedInventory.installedToolCount)
                    tile("Off PATH", count: savedInventory.offPathToolCount)
                    tile("Conflict tools", count: savedInventory.conflictToolCount)
                }

                if !model.savedInventoryDisplayNames.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Remembered installed tools")
                            .font(.headline)
                            .accessibilityAddTraits(.isHeader)
                        ForEach(Array(model.savedInventoryDisplayNames.enumerated()), id: \.offset) { _, name in
                            Text(name)
                                .font(.body)
                        }
                    }
                } else if savedInventory.installedToolCount > 0 && model.savedInventoryNamesResolved {
                    Text("Installed tool names are unavailable in the current catalogue.")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                }

                Button("Rescan") {
                    onRescan?()
                }
                .buttonStyle(.borderedProminent)
                .disabled(onRescan == nil || model.isBusy)
            }
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var summary: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if model.isDegradedEnvironment {
                    degradedEnvironmentBanner
                }

                summaryTiles

                ConflictSummaryView(
                    conflicts: model.entries.compactMap { ToolConflict(entry: $0) },
                    onShowPathEvidence: onShowPathEvidence
                )
            }
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var summaryTiles: some View {
        LazyVGrid(
            columns: [GridItem(.adaptive(minimum: 150), spacing: 12)],
            alignment: .leading,
            spacing: 12
        ) {
            tile("Known tools", count: model.knownToolCount)
            tile("Installed", count: model.installedToolCount)
            tile("Off PATH", count: model.snapshot?.offPathToolCount ?? 0)
            tile("Update available", count: model.updateAvailableCount)
            tile("Conflict tools", count: model.snapshot?.conflictToolCount ?? 0)
        }
    }

    private func tile(_ label: String, count: Int) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("\(count)")
                .font(.title2)
                .fontWeight(.semibold)
                .monospacedDigit()
            Text(label)
                .font(.caption)
                .foregroundColor(.secondary)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(label), \(count)")
    }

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

    private var savedDegradedEnvironmentBanner: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundColor(.orange)
                .font(.body)
            VStack(alignment: .leading, spacing: 2) {
                Text("Saved Scan Used Fallback PATH")
                    .font(.subheadline)
                    .fontWeight(.semibold)
                Text("The saved scan could not capture the login shell and used the fallback PATH. These results may not represent the login shell's PATH.")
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

    // MARK: Match results

    @ViewBuilder
    private var matchResults: some View {
        if model.filteredEntries.isEmpty {
            ContentUnavailableView.search(text: model.searchText)
        } else {
            List(model.filteredEntries, id: \.registryID) { entry in
                Button {
                    onSelectMatch(entry)
                } label: {
                    ToolRow(entry: entry)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .listStyle(.inset)
        }
    }
}
