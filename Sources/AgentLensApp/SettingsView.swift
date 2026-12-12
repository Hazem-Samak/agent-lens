// SettingsView — M12-B read-only Settings destination (R7).
//
// Settings controls only delivered features, and M12 delivers no preference: appearance follows
// the system and nothing here can be flipped. Every statement is a published fact (catalogue
// counts, the degraded-environment observation) or an explicit absence. There is no Toggle, no
// preference write, and no second SwiftUI Settings scene.

import SwiftUI
import AgentLensAppSupport
import AgentLensCore

public struct SettingsView: View {
    @AppStorage(AppRetentionController.menuBarPreferenceKey) private var menuBarItemEnabled = false
    @AppStorage(AppRetentionController.periodicChecksPreferenceKey) private var periodicChecksEnabled = false
    let model: InventoryViewModel

    public init(model: InventoryViewModel) {
        self.model = model
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                catalogueSection

                Divider()

                managedOperationsSection

                Divider()

                cachedMetadataSection

                Divider()

                menuBarSection

                Divider()

                periodicChecksSection

                Divider()

                environmentSection

                Divider()

                absentFeaturesSection
            }
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .navigationTitle("Settings")
    }

    // MARK: Catalogue

    private var catalogueSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Catalogue")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            Text("\(model.knownToolCount) known tools")
                .font(.subheadline)
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 8) {
                ForEach(ToolCategory.allCases, id: \.rawValue) { category in
                    GridRow {
                        Text(category.label)
                            .foregroundColor(.secondary)
                        Text("\(catalogueCount(in: category))")
                            .monospacedDigit()
                    }
                }
            }
            .font(.subheadline)
        }
    }

    private func catalogueCount(in category: ToolCategory) -> Int {
        model.entries.filter { $0.definition.category == category }.count
    }

    // MARK: Managed operations

    /// Scope language, not a hard-coded per-tool list. Update eligibility and uninstall eligibility
    /// are different gates: an update needs the accepted update operation plus a newer version the
    /// matching manager observed (and re-observes before it runs); an uninstall needs the accepted
    /// uninstall operation plus exact verified ownership of the selected installation. The former
    /// "verified installation" rule described a gate the update path does not have, and the former
    /// unqualified npm refusal sentence would have read as an npm-only ban.
    private var managedOperationsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Managed Operations")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            Text("Agent Lens offers an update only for a registry entry that accepts the update operation and only while the matching package manager reports a newer version; that version is re-checked live before the update runs. It offers an uninstall only for a registry entry that accepts the uninstall operation and only after the selected installation's exact ownership is verified. Accepted operations cover npm packages and Homebrew formulas and casks; every other tool stays read-only.")
                .font(.subheadline)
                .fixedSize(horizontal: false, vertical: true)
            Text("Agent Lens runs the manager's own command for the operation you confirm; nothing is changed without your confirmation.")
                .font(.caption)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: Cached metadata

    /// The one explicit cache control. It removes the four owned documents through Core's
    /// stage-admitted clear; it never starts a scan, query or operation.
    private var cachedMetadataSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Cached Metadata")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            Text("Clearing removes the Homebrew formula, npm, cask and PyPI update metadata documents. It does not rescan tools or change any installation.")
                .font(.subheadline)
                .fixedSize(horizontal: false, vertical: true)
            Button {
                Task { await model.clearCachedMetadata() }
            } label: {
                Label(
                    model.isClearingCachedMetadata ? "Clearing..." : "Clear Cached Metadata",
                    systemImage: "trash"
                )
            }
            .disabled(model.isBusy || model.isClearingCachedMetadata)
            .accessibilityHint("Removes only Agent Lens update metadata cache documents.")
            if let message = model.cacheClearMessage {
                Text(message)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: Menu bar

    private var menuBarSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Menu Bar")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            Toggle("Show Agent Lens in the Menu Bar", isOn: $menuBarItemEnabled)
            Text("The menu bar item keeps Agent Lens available after the window closes. The app remains available from the Dock.")
                .font(.caption)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: Periodic checks

    private var periodicChecksSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Update Checks")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            Toggle("Check for updates automatically", isOn: $periodicChecksEnabled)
            Text("When enabled, Agent Lens checks for available updates once a day while the app is open. A check only reports availability; it does not install or change anything. While another operation or confirmation is active the check waits and is retried about a minute later, and no check runs while Agent Lens is closed.")
                .font(.caption)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Text(model.updateCheckStatusText)
                .font(.caption)
                .foregroundColor(.secondary)
                .accessibilityIdentifier("last-update-check-status")
        }
    }

    // MARK: Environment
    private var environmentSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Environment")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            if model.isDegradedEnvironment {
                Text("The login shell could not be captured; PATH uses the documented fallback PATH. Results may not represent the login shell's authoritative PATH.")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text("The window follows the system appearance.")
                .font(.subheadline)
        }
    }

    // MARK: Explicit absences

    private var absentFeaturesSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("What Agent Lens Does Not Do")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            Text("Agent Lens does not install a command-line tool for you.")
        }
        .font(.subheadline)
        .foregroundColor(.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }
}
