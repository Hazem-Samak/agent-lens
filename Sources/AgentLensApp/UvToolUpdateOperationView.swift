import SwiftUI
import AppKit
import AgentLensAppSupport
import AgentLensCore

/// Native confirmation/result sheet for one verified `uv tool upgrade`. Every dynamic value is plain
/// text; the displayed command is a rendering only and is never executed. The footer follows
/// M12-D C-1: Cancel is Escape, the confirmation has no key equivalent, and the executed argv is
/// shown literally before anything runs.
public struct UvToolUpdateOperationView: View {
    public let preview: UvToolUpdatePreview?
    public let outcome: UvToolUpdateOutcome?
    public let unavailable: UvToolUpdateUnavailableReason?
    public let isExecuting: Bool
    public let isCancelling: Bool
    public let onConfirm: @MainActor () -> Void
    public let onCancel: @MainActor () -> Void
    public let onDismiss: @MainActor () -> Void

    public init(
        preview: UvToolUpdatePreview?,
        outcome: UvToolUpdateOutcome?,
        unavailable: UvToolUpdateUnavailableReason?,
        isExecuting: Bool,
        isCancelling: Bool,
        onConfirm: @escaping @MainActor () -> Void,
        onCancel: @escaping @MainActor () -> Void,
        onDismiss: @escaping @MainActor () -> Void
    ) {
        self.preview = preview
        self.outcome = outcome
        self.unavailable = unavailable
        self.isExecuting = isExecuting
        self.isCancelling = isCancelling
        self.onConfirm = onConfirm
        self.onCancel = onCancel
        self.onDismiss = onDismiss
    }

    public var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                Group {
                    if let outcome {
                        resultView(outcome)
                    } else if let preview {
                        previewView(preview)
                    } else if let unavailable {
                        unavailableView(unavailable)
                    }
                }
                .padding(24)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: .infinity)

            Divider()
            footer
                .padding(.horizontal, 24)
                .padding(.vertical, 14)
        }
        .frame(minWidth: 660, minHeight: 520)
    }

    @ViewBuilder
    private var footer: some View {
        HStack {
            Spacer()
            if outcome != nil {
                Button("Done") { onDismiss() }
                    .keyboardShortcut(.defaultAction)
            } else if unavailable != nil {
                Button("Close") { onDismiss() }
                    .keyboardShortcut(.defaultAction)
            } else if preview != nil {
                Button("Cancel") { onCancel() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(isCancelling)
                    .accessibilityHint(isExecuting
                        ? "Requests cancellation and checks for changes."
                        : "Closes this confirmation without a change.")
                Button {
                    onConfirm()
                } label: {
                    Text(isExecuting
                         ? (isCancelling ? "Cancelling..." : "Updating...")
                         : "Update Tool")
                }
                .disabled(isExecuting || isCancelling)
                .accessibilityHint(
                    "Runs the reviewed uv tool upgrade for this verified environment after this confirmation."
                )
            }
        }
    }

    // MARK: Preview

    private func previewView(_ preview: UvToolUpdatePreview) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            if isExecuting {
                progressRegion(preview)
            }

            Text("Update \(preview.displayName)")
                .font(.title2)
                .fontWeight(.bold)
                .accessibilityAddTraits(.isHeader)

            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 8) {
                row("Registry ID", preview.registryID)
                row("Manager", "uv tool")
                row("Package", preview.packageName)
                row("Installed Version", preview.installedVersion)
                row("Candidate Version", preview.targetVersion)
                row("Python Interpreter", "Python \(preview.interpreterVersion)")
                row("Base Interpreter", preview.baseInterpreterPath)
                row("Manager Executable", preview.managerPath)
                row("uv Tool Directory", preview.toolDir)
                row("uv Tool Bin Directory", preview.binDir)
                row("Installation Root", preview.installationRoot)
                row("Working Directory", preview.workingDirectory)
                row("Selected Entry", preview.selectedEntryPath)
                row("Selected Target", preview.selectedTarget)
                row("Registry", preview.index)
                row("Timeout", "\(preview.timeoutSeconds) seconds")
            }
            .font(.subheadline)

            VStack(alignment: .leading, spacing: 4) {
                Text("Managed Shims")
                    .font(.headline)
                ForEach(preview.managedShimNames, id: \.self) { name in
                    Text(name)
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("Receipt Constraints")
                    .font(.headline)
                ForEach(preview.receiptConstraints, id: \.self) { constraint in
                    Text(constraint)
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                }
                if !preview.extras.isEmpty {
                    Text("Additional requirements: \(preview.extras.joined(separator: ", "))")
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Text(preview.effect)
                .font(.callout)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            commandSection(preview.executablePath, arguments: preview.arguments)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(
            "uv tool update preview for \(preview.packageName), tool directory \(preview.toolDir)"
        )
    }

    private func commandSection(_ executablePath: String, arguments: [String]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Exact executable and arguments")
                .font(.headline)
            Text(executablePath)
                .font(.system(.caption, design: .monospaced))
                .textSelection(.enabled)
            VStack(alignment: .leading, spacing: 2) {
                ForEach(Array(arguments.enumerated()), id: \.offset) { _, argument in
                    Text(argument)
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                }
            }
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
            .accessibilityElement(children: .combine)
            .accessibilityLabel(
                "Exact executable \(executablePath), arguments \(arguments.joined(separator: " "))"
            )
        }
    }

    private func progressRegion(_ preview: UvToolUpdatePreview) -> some View {
        HStack(alignment: .top, spacing: 12) {
            ProgressView()
                .controlSize(.small)
            VStack(alignment: .leading, spacing: 4) {
                Text("uv tool update in progress")
                    .font(.headline)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Registry ID: \(preview.registryID)")
                    Text("Package: \(preview.packageName)")
                    Text("Tool Directory: \(preview.toolDir)")
                }
                .font(.caption)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
        .accessibilityElement(children: .combine)
        .accessibilityLabel(
            "uv tool update in progress, registry ID \(preview.registryID), package \(preview.packageName)"
        )
    }

    // MARK: Unavailable

    private func unavailableView(_ reason: UvToolUpdateUnavailableReason) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Update Unavailable")
                .font(.title2)
                .fontWeight(.bold)
                .accessibilityAddTraits(.isHeader)
            Text(reason.message)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Update unavailable. \(reason.message)")
        .onAppear {
            Self.announce("Update unavailable. \(reason.message)")
        }
    }

    // MARK: Result

    private func resultView(_ outcome: UvToolUpdateOutcome) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(resultTitle(outcome.state))
                .font(.title2)
                .fontWeight(.bold)
                .accessibilityAddTraits(.isHeader)
                .accessibilityLabel(
                    "\(resultTitle(outcome.state)), exit status "
                        + (outcome.exitStatus.map(String.init) ?? "unavailable")
                )
            if let message = outcome.message {
                Text(message)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text("Exit status: \(outcome.exitStatus.map(String.init) ?? "unavailable")")
                .font(.subheadline)
                .fontDesign(.monospaced)
            Text(outcome.processStarted
                 ? "uv was launched; the resulting installation state was re-observed from fresh local facts."
                 : "uv was not launched; no installation change is claimed.")
                .font(.caption)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if let delta = outcome.reconciliation {
                updateDelta(delta)
            }
            if !outcome.cleanupWarnings.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(outcome.cleanupWarnings, id: \.self) { Text($0) }
                }
                .font(.caption)
                .foregroundColor(.orange)
            }

            outputView("stdout", outcome.stdoutText, truncated: outcome.stdoutTruncated)
            outputView("stderr", outcome.stderrText, truncated: outcome.stderrTruncated)
        }
        .onAppear {
            Self.announce(
                "\(resultTitle(outcome.state)), exit status "
                    + (outcome.exitStatus.map(String.init) ?? "unavailable")
            )
        }
    }

    private func updateDelta(_ delta: UvToolUpdateDelta) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Reconciliation")
                .font(.headline)
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 4) {
                row("Version", "\(delta.beforeVersion) → \(delta.afterVersion ?? "—")")
                row("Version Advance", delta.advance.rawValue)
                row("Candidate Reached", delta.targetReached ? "yes" : "no")
                row("Entry", "\(delta.beforeEntryPath) → \(delta.afterEntryPath ?? "—")")
                row("Target", "\(delta.beforeTarget) → \(delta.afterTarget ?? "—")")
                row("Aliases", "\(delta.beforeAliases.count) → \(delta.afterAliases.count)")
                row("Shadowed", "\(delta.beforeShadowedCount) → \(delta.afterShadowedCount)")
                row(
                    "Install State",
                    "\(delta.beforeInstallState.rawValue) → \(delta.afterInstallState.rawValue)"
                )
                row("Proof Intact", delta.proofIntact ? "yes" : "no")
                row("Observation Failed", delta.observationFailed ? "yes" : "no")
                ownershipRow(delta.ownership)
            }
            .font(.system(.caption, design: .monospaced))
        }
    }

    @ViewBuilder
    private func ownershipRow(_ ownership: InstallationOwnershipOutcome?) -> some View {
        if let ownership {
            switch ownership {
            case .verified(let installation):
                row(
                    "Remaining Ownership",
                    "verified \(installation.manager.label) \(installation.packageName)"
                )
            case .unknown(let reason):
                row("Remaining Ownership", "unknown: \(reason.message)")
            }
        }
    }

    private func outputView(_ title: String, _ text: String, truncated: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                    .font(.headline)
                if truncated {
                    Text("truncated")
                        .font(.caption)
                        .foregroundColor(.orange)
                }
            }
            ScrollView {
                Text(text.isEmpty ? "—" : text)
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(minHeight: 70, maxHeight: 140)
            .padding(8)
            .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
        }
    }

    private func row(_ label: String, _ value: String) -> some View {
        GridRow(alignment: .top) {
            Text(label)
                .foregroundColor(.secondary)
            Text(value)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func resultTitle(_ state: OperationState) -> String {
        switch state {
        case .succeeded: "Update Succeeded"
        case .failed: "Update Failed"
        case .cancelled: "Update Cancelled"
        case .interrupted: "Update Interrupted"
        case .uncertain: "Update Result Uncertain"
        }
    }

    /// VoiceOver announcement for the terminal state (M12-E/R10). The visible content is unchanged.
    private static func announce(_ message: String) {
        NSAccessibility.post(
            element: NSApplication.shared,
            notification: .announcementRequested,
            userInfo: [
                .announcement: message,
                .priority: NSAccessibilityPriorityLevel.high.rawValue,
            ]
        )
    }
}
