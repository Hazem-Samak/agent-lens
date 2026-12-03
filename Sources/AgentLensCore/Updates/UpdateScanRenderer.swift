// UpdateScanRenderer — M6 appended VERSION / UPDATE STATUS section (brief §"User-visible command contract").
//
// Pure: no I/O, no clock reads. The caller supplies results already associated by registry
// order. The M5 report is printed first and unchanged; this section is appended after it.

import Foundation

public enum UpdateScanRenderer {

    /// Renders one section in registry order. Unknown statuses use neutral text, never a
    /// check mark or error marker. Only `updateAvailable` for installed, selected tools counts.
    public static func render(results: [ToolUpdateResult], mode: UpdateProbeMode) -> String {
        var lines: [String] = []
        lines.append("")
        lines.append("VERSION / UPDATE STATUS")
        for result in results {
            lines.append(row(for: result, mode: mode))
            if let provenance = provenanceLine(for: result) {
                lines.append("           \(provenance)")
            }
        }
        let count = results.filter(countsAsSelectedUpdate).count
        lines.append("\(count) update\(count == 1 ? "" : "s") available")
        return lines.joined(separator: "\n") + "\n"
    }

    private static func countsAsSelectedUpdate(_ result: ToolUpdateResult) -> Bool {
        guard case .updateAvailable(let installed, _) = result.status,
              result.localVersion == installed.text,
              let selectedEntryPath = result.selectedEntryPath,
              let selectedTarget = result.selectedTarget
        else {
            return false
        }
        // A Python result compares the installed METADATA version, which is authoritative even
        // when the CLI banner is missing or differs. The selection association still has to hold.
        if result.pythonContext != nil {
            switch result.diagnostic.selection {
            case .winner(let candidate):
                return result.diagnostic.detectedTool.state == .installedAndOnPath
                    && candidate.kind.isLiveExecutable
                    && candidate.entryPath == selectedEntryPath
                    && candidate.canonicalTarget == selectedTarget
            case .offPath(let candidate, _):
                return result.diagnostic.detectedTool.state == .installedNotOnPath
                    && candidate.kind.isLiveExecutable
                    && candidate.entryPath == selectedEntryPath
                    && candidate.canonicalTarget == selectedTarget
            case .notInstalled, .inconsistent:
                return false
            }
        }
        guard result.diagnostic.detectedTool.version == installed.text,
              result.diagnostic.detectedTool.resolvedPath == selectedTarget
        else {
            return false
        }

        switch result.diagnostic.selection {
        case .winner(let candidate):
            return result.diagnostic.detectedTool.state == .installedAndOnPath
                && candidate.kind.isLiveExecutable
                && candidate.entryPath == selectedEntryPath
                && candidate.canonicalTarget == selectedTarget
        case .offPath(let candidate, _):
            return result.diagnostic.detectedTool.state == .installedNotOnPath
                && candidate.kind.isLiveExecutable
                && candidate.entryPath == selectedEntryPath
                && candidate.canonicalTarget == selectedTarget
        case .notInstalled, .inconsistent:
            return false
        }
    }

    /// The visible label is the registry's display name — never the stable ID and never the
    /// executable basename. A display rename changes the text but not the association.
    static func row(for result: ToolUpdateResult, mode: UpdateProbeMode) -> String {
        let installed = installedText(result.status)
        switch result.status {
        case .upToDate(_, let latest):
            return "\(result.displayName)  installed \(installed)  latest known \(latest.text)  up to date"
        case .updateAvailable(_, let latest):
            return "\(result.displayName)  installed \(installed)  latest known \(latest.text)  update available"
        case .unknown(_, let reason):
            return "\(result.displayName)  installed \(installed)  latest known —  unknown — \(explanation(for: reason, mode: mode, npm: result.npmPackage != nil, python: result.pythonContext))"
        }
    }

    private static func installedText(_ status: VersionStatus) -> String {
        switch status {
        case .upToDate(let installed, _), .updateAvailable(let installed, _):
            return installed.text
        case .unknown(let installed, _):
            return installed?.text ?? "—"
        }
    }

    private static func provenanceLine(for result: ToolUpdateResult) -> String? {
        // A result carrying Python context is a PyPI Simple observation. Its project, manager and
        // observed interpreter are safe presentation facts; no receipt or URL is carried.
        if let python = result.pythonContext {
            var identity = "project \(python.project), \(python.manager.label)"
            if let interpreter = python.interpreterVersion {
                identity += ", Python \(interpreter)"
            }
            switch result.provenance {
            case .none:
                return nil
            case .freshProbe(let observedAt):
                return "source: PyPI Simple JSON metadata (\(identity)); checked at \(timestamp(observedAt))"
            case .cache(let observedAt):
                return "source: PyPI Simple JSON metadata cache (\(identity)); observed at \(timestamp(observedAt))"
            }
        }
        // A result carrying a cask token is a cask observation. Its provenance keeps the manager's
        // full token, tap, installed version and pin flag visible beside the cached/fresh source.
        if let fullToken = result.caskFullToken, let tap = result.caskTap,
           let installed = result.caskInstalledVersion {
            let pin = result.caskPinned ? "pinned" : "not pinned"
            let identity = "cask \(fullToken) tap \(tap) installed \(installed); \(pin)"
            switch result.provenance {
            case .none:
                return nil
            case .freshProbe(let observedAt):
                return "source: Homebrew cask metadata (\(identity)); checked at \(timestamp(observedAt))"
            case .cache(let observedAt):
                return "source: Homebrew cask metadata cache (\(identity)); observed at \(timestamp(observedAt))"
            }
        }
        // A result carrying an npm package is an npm observation; everything else is Homebrew.
        if let package = result.npmPackage, let registry = result.npmRegistry, let tag = result.npmTag {
            let identity = "npm package \(package) registry \(registry) tag \(tag); npm version \(result.npmVersion ?? "unknown")"
            switch result.provenance {
            case .none:
                return nil
            case .freshProbe(let observedAt):
                return "source: npm metadata (\(identity)); checked at \(timestamp(observedAt))"
            case .cache(let observedAt):
                return "source: npm metadata cache (\(identity)); observed at \(timestamp(observedAt))"
            }
        }
        switch result.provenance {
        case .none:
            return nil
        case .freshProbe(let observedAt):
            return "source: Homebrew metadata; checked at \(timestamp(observedAt))"
        case .cache(let observedAt):
            return "source: Homebrew metadata cache; observed at \(timestamp(observedAt))"
        }
    }

    /// Neutral explanations per typed reason. Offline mode is named explicitly.
    static func explanation(
        for reason: UnknownReason,
        mode: UpdateProbeMode,
        npm: Bool = false,
        python: PythonUpdateContext? = nil
    ) -> String {
        switch reason {
        case .noRegistry: "no registry"
        case .networkUnavailable:
            switch mode {
            case .offline: "offline mode was requested"
            case .localOnly, .checkUpdates, .refresh: "network unavailable"
            }
        case .probeFailed: "update probe failed"
        case .rateLimited: "rate limited"
        case .notChecked: "update check not requested"
        case .notInstalled: "not installed"
        case .unsupportedSource: "unsupported installation manager"
        case .installedVersionUnavailable: "installed version unavailable"
        case .unsupportedVersion: "unsupported version format"
        case .managerUnavailable: npm ? "npm not available on PATH" : "Homebrew not available on PATH"
        case .managerMismatch: "selected executable is not in the Homebrew Cellar"
        case .identityUnverified: "selected package could not be verified"
        case .diagnosticInconsistent: "PATH diagnostics are inconsistent"
        case .newerThanKnownMetadata: "installed version is newer than known metadata"
        case .unsupportedRegistry:
            switch python?.provenance {
            case .customIndex:
                "Python package is from a custom index; PyPI was not queried"
            case .nonRegistrySource:
                "Python package is from a direct or non-registry source; PyPI was not queried"
            case .unknown:
                "Python package provenance is unknown; PyPI was not queried"
            case .publicPyPI, nil:
                "unsupported registry"
            }
        case .unsupportedChannel: "unsupported update channel"
        case .budgetExhausted: "update stage budget exhausted"
        case .metadataInvalid: "invalid metadata"
        case .queryTimedOut: "metadata query timed out"
        case .pythonInterpreterIncompatible:
            "No newer release was shown to support this Python interpreter"
        case .caskTracksLatest: "cask version is :latest; no comparable latest version"
        case .caskAutoUpdates: "cask manages its own updates; no comparable latest version"
        case .caskDisabled: "cask is disabled; Homebrew does not upgrade it"
        case .caskMetadataInconsistent: "cask installation and manager metadata disagree"
        }
    }

    /// ISO 8601 UTC with whole seconds, so output is deterministic for a fixed clock.
    static func timestamp(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        formatter.timeZone = TimeZone(identifier: "UTC")
        return formatter.string(from: date)
    }
}
