// CLILinkSettingsView — the M17 §C Terminal section of the existing Settings destination.
//
// Native SwiftUI only, and deliberately one column: every path is shown in full, monospaced and
// selectable, and wraps instead of truncating, so a long path with spaces stays readable at a
// narrow width. The section owns no filesystem work — it renders `CLILinkSettingsModel` state and
// passes back exactly the preview it displayed — and it reads only on appearance, on an explicit
// Check Link Status press, and after a settled inventory action. Nothing is installed or removed by
// navigating here.

import AgentLensAppSupport
import SwiftUI

struct CLILinkSettingsView: View {
    let model: InventoryViewModel

    var body: some View {
        let settings = model.cliLinkSettings()
        VStack(alignment: .leading, spacing: 8) {
            Text(CLILinkSettingsModel.sectionTitle)
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            Text(CLILinkSettingsModel.purposeText)
                .font(.subheadline)
                .fixedSize(horizontal: false, vertical: true)
            statusBlock(settings)
        }
        .task {
            // Read-only, once per appearance: opening the section never changes anything.
            await settings.inspect()
        }
        .onChange(of: model.phase) { _, phase in
            switch phase {
            case .ready, .localReady:
                // A Rescan (or any settled action) may have come with a fresh PATH capture.
                Task { await settings.rescanDidSettle() }
            case .idle, .loadingLocal, .checkingUpdates, .verifyingOwnership, .failed:
                break
            }
        }
    }

    // MARK: The command

    /// Only ever rendered for a link Agent Lens recorded, whose folder the current session's PATH
    /// holds, with its target present. The check is stated BEFORE the example: being in PATH does not
    /// prove that the name resolves to this link, so the user confirms the winner themselves.
    private var commandExample: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(CLILinkSettingsModel.commandCheck)
                .font(.caption)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Text(CLILinkSettingsModel.commandExample)
                .font(.system(.subheadline, design: .monospaced))
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityLabel("Example command: \(CLILinkSettingsModel.commandExample)")
            Text(CLILinkSettingsModel.commandExplanation)
                .font(.caption)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: State

    @ViewBuilder
    private func statusBlock(_ settings: CLILinkSettingsModel) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(settings.statusTitle)
                .font(.subheadline.weight(.semibold))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)

            if settings.isInspecting {
                Text("Reading the current link...")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .accessibilityIdentifier("cli-link-reading")
            } else if settings.isWorking {
                Text("Applying the change...")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .accessibilityIdentifier("cli-link-working")
            }

            if let detail = settings.statusDetail {
                Text(detail)
                    .font(.subheadline)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let linkPath = settings.linkPath {
                path("Link path", linkPath)
            }
            if let targetPath = settings.targetPath {
                path("Target", targetPath)
            }
            if !settings.conflictingPaths.isEmpty {
                Text("Existing commands")
                    .font(.caption)
                    .foregroundColor(.secondary)
                ForEach(settings.conflictingPaths, id: \.self) { conflicting in
                    path(nil, conflicting)
                }
            }
            if settings.showsCommandExample {
                commandExample
            }
            ForEach(settings.notes, id: \.self) { note in
                Text(note)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(settings.guidance, id: \.self) { line in
                Text(line)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            controls(settings)

            if let message = settings.message {
                Text(message)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("cli-link-action-message")
            }
            if !settings.recoveryPaths.isEmpty {
                Text("Left in place")
                    .font(.caption)
                    .foregroundColor(.secondary)
                ForEach(settings.recoveryPaths, id: \.self) { recoveryPath in
                    path(nil, recoveryPath)
                }
            }
        }
    }

    @ViewBuilder
    private func controls(_ settings: CLILinkSettingsModel) -> some View {
        let admits = model.admitsCLILinkAction
        if let preview = settings.status.installPreview {
            Button("Install Command-Line Link") {
                Task { await settings.install(preview) }
            }
            .disabled(!settings.canInstall || !admits)
            .accessibilityHint(
                "Creates only the link path shown above, plus Agent Lens's own private record folder if it is missing. It does not edit shell configuration, create a PATH directory or change any tool."
            )
        } else if let link = settings.status.installedLink {
            Button("Remove Command-Line Link") {
                Task { await settings.remove(link.removal) }
            }
            .disabled(!settings.canRemove || !admits)
            .accessibilityHint(
                "Removes only the link Agent Lens recorded and can still prove it owns. Other commands on PATH are not touched."
            )
        }
        Button("Check Link Status") {
            Task { await settings.inspect() }
        }
        .disabled(settings.isInspecting || settings.isWorking)
        .accessibilityHint(
            "Re-reads the link using the PATH from the current login session. It changes nothing."
        )
    }

    /// One path row: a label and the full value, never truncated, selectable so it can be copied.
    @ViewBuilder
    private func path(_ label: String?, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            if let label {
                Text(label)
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            Text(value)
                .font(.system(.caption, design: .monospaced))
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityLabel(label.map { "\($0): \(value)" } ?? value)
        }
    }
}
