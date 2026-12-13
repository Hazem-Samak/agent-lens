// CLILinkService — the explicit, opt-in Terminal link service for M17 §B.
//
// One contract, in order:
//   * `inspect` is read-only. It never creates, repairs, retargets or deletes anything, including
//     when it fails;
//   * `install` only accepts a preview produced by `inspect`, revalidates the whole situation under
//     a cross-instance lock against the current captured environment, and publishes the link with
//     `linkat` — exclusive creation, no overwrite, no fallback destination;
//   * ownership is proven by a durable inode witness: the link is first created as a symlink in a
//     private 0700 directory under Application Support, the SAME symlink inode is published to the
//     destination with `linkat` (no `AT_SYMLINK_FOLLOW`), so the private name stays a hard link to
//     it. A bounded, versioned receipt records the destination, the directory identity and the
//     exact target. A path or a matching target byte string alone never proves ownership — the
//     inode does;
//   * `remove` only acts on the recorded link, and refuses a replaced directory, a replaced link
//     (including an identical new one) and tampered or missing proof.
//
// Mutation order, and why it cannot be relaxed:
//   1. the private proof directory, the witness symlink and the receipt are written, flushed and
//      read back BEFORE anything becomes visible on PATH. A failure there publishes nothing;
//   2. `linkat` is the last public commit step. There is no public check-then-unlink rollback: once
//      the public name exists, a later error is reported honestly and the valid proof is retained;
//   3. if publication fails, only the private artifacts this attempt created are removed, each one
//      verified by identity first, and anything left behind is reported with its recovery path.
//
// PATH handling: installation uses only the captured, non-degraded session PATH. Every entry is
// examined with kernel semantics (so `//`, `/.`, `/../`, a trailing slash and a symlinked parent
// mean what the kernel says they mean), and only ENOENT/ENOTDIR proves that a command is absent
// from an entry. Any `agent-lens` object already reachable through any entry is a collision, and a
// collision never causes an install elsewhere. A relative or empty entry depends on the Terminal's
// working directory, so installation is refused rather than guessed.
//
// PATH shape: an entry that names this app's private storage tree, or anything below it, is refused
// outright — whether that object already exists or not — because publishing there would put a second
// visible command on PATH inside this service's own proof storage. An entry is only a destination
// when its spelling is clean (no control character, no `.` and no `..`) and it can be walked from the
// filesystem root without crossing a symbolic link; a user-created link above it is a redirect, not
// an OS alias, and a partial walk is never treated as safe. The bundled executable must be executable
// for this user (`access(X_OK)`), not merely carry an execute bit.
//
// Privacy: every name below a trusted root — the app-specific support leaf, the proof directory, the
// witness directory and the quarantine directory — is opened one component at a time with
// `O_NOFOLLOW`, so a renamed-and-relinked support directory, or a user-created link above it, is
// refused instead of followed. Only the verified stable system aliases (`/tmp` and `/var`) are
// crossed, and the walk continues inside their real directories.
//
// Practical limitations, stated rather than hidden:
//   * a crash between writing the receipt and publishing the link leaves a private witness without
//     a public link. Nothing is adopted or repaired automatically: inspection reports invalid proof,
//     and the specific files to remove are named (never the whole private directory, which may hold
//     preserved foreign objects);
//   * a refused `install` may leave the private `CLILink/` directory and its `lock` file behind, and
//     a removal attempt may leave the empty private `quarantine/` directory behind. None of them is
//     a link, a receipt or a witness;
//   * the lock is a private, advisory `flock` with a bounded, non-blocking admission window. It
//     serializes this service across instances and processes; it cannot stop an unrelated process
//     from racing a rename, which is why removal rechecks the captured inode and restores any
//     mismatched object instead of deleting it. The lock file is created exclusively because this
//     filesystem can report a spurious ENOENT for a non-exclusive `O_CREAT` combined with
//     `O_NOFOLLOW` when two processes create the same name at once;
//   * the app-private location may be reached through an ancestor alias (`/tmp`, `/var`); the
//     physical path the kernel reports is what gets recorded, and everything below that ancestor is
//     opened without following a symbolic link;
//   * the bundled CLI must sit in the real `<App>.app/Contents/MacOS/agent-lens` layout. An `.app`
//     reached through an ancestor alias records the kernel's physical path; `Contents`, `MacOS` and
//     the executable itself are never reached through a symbolic link;
//   * removal depends on the destination and the private location remaining on one volume, which
//     installation requires up front;
//   * immediately before `linkat` the whole private chain is reopened by name and revalidated — the
//     support leaf, the proof directory, the witness directory, the witness and the receipt — as are
//     the destination's ownership and mode and the packaged target; the published path is verified
//     afterwards. This is not
//     atomic against an external process changing the filesystem in between: a detected change
//     abandons the attempt with its private artifacts removed again, an undetected one surfaces at
//     the next inspection;
//   * only the ownership record this app verified — same inode, same bytes — is deleted on removal.
//     Any other object that later holds the receipt name is preserved and reported by its path.

import AgentLensCore
import Darwin
import Dispatch
import Foundation

// MARK: - Values

/// A destination shown by an inspection and explicitly confirmed by the user. Every path is the
/// kernel's physical path, and every directory is bound by identity as well as by name.
public struct CLILinkInstallPreview: Sendable, Equatable {
    public let linkPath: String
    public let targetPath: String
    public let targetDevice: UInt64
    public let targetInode: UInt64
    public let destinationPath: String
    public let destinationDevice: UInt64
    public let destinationInode: UInt64

    init(
        linkPath: String,
        targetPath: String,
        targetDevice: UInt64,
        targetInode: UInt64,
        destinationPath: String,
        destinationDevice: UInt64,
        destinationInode: UInt64
    ) {
        self.linkPath = linkPath
        self.targetPath = targetPath
        self.targetDevice = targetDevice
        self.targetInode = targetInode
        self.destinationPath = destinationPath
        self.destinationDevice = destinationDevice
        self.destinationInode = destinationInode
    }
}

/// A recorded link shown by an inspection and explicitly confirmed for removal. It carries no
/// environment, so a moved app can offer removal of its own verified link while it is dangling or
/// off PATH.
public struct CLILinkRemovalPreview: Sendable, Equatable {
    public let linkPath: String
    public let destinationPath: String
    public let destinationDevice: UInt64
    public let destinationInode: UInt64
    public let targetPath: String
    public let witnessDevice: UInt64
    public let witnessInode: UInt64
}

/// A verified, owned link.
public struct CLILinkInstalledLink: Sendable, Equatable {
    public let linkPath: String
    public let targetPath: String
    public let destinationPath: String
    /// True when the destination directory is one of the captured session PATH entries.
    public let isOnPath: Bool
    /// True when the recorded target no longer exists (for example after the app was moved).
    public let isDangling: Bool
    public let removal: CLILinkRemovalPreview
    /// Non-fatal facts about a creation that completed with a durability warning. Empty normally.
    public let notes: [String]

    init(
        linkPath: String,
        targetPath: String,
        destinationPath: String,
        isOnPath: Bool,
        isDangling: Bool,
        removal: CLILinkRemovalPreview,
        notes: [String] = []
    ) {
        self.linkPath = linkPath
        self.targetPath = targetPath
        self.destinationPath = destinationPath
        self.isOnPath = isOnPath
        self.isDangling = isDangling
        self.removal = removal
        self.notes = notes
    }
}

/// Why an inspection, installation or removal could not proceed. Every payload is actionable
/// guidance or the exact conflicting paths; none is a silent fallback.
public enum CLILinkProblem: Sendable, Equatable {
    /// The captured session environment is degraded, so its PATH cannot authorize a destination.
    case degradedEnvironment(String)
    /// The bundled CLI is not there, or is not in the packaged `<App>.app/Contents/MacOS` layout.
    case missingBundledCLI(String)
    /// The bundled CLI exists but is not a real, executable, regular file.
    case unsafeTarget(String)
    /// No captured PATH entry is an eligible directory.
    case noSafeDirectory(String)
    /// A captured PATH entry is empty or relative, so it depends on the Terminal's working
    /// directory. Nothing is guessed: the entry is named and installation is refused.
    case relativePathEntry(String)
    /// A captured PATH entry could not be examined (inaccessible, looping or ambiguous), so the
    /// absence of `agent-lens` there cannot be proven.
    case unreadablePathEntry(String)
    /// `agent-lens` objects already exist on PATH. Carries the conflicting paths, in PATH order.
    case collision([String])
    /// The destination and the private proof location are not on one volume.
    case sameVolumeRequired(String)
    /// The confirmed preview no longer matches the current environment or filesystem.
    case stalePreview(String)
    /// A captured PATH entry names a location inside the app's private storage tree, which this
    /// service must never create or publish into.
    case privatePathEntry(String)
    /// The recorded link, or the directory recorded for it, was replaced.
    case replacedLink(String)
    /// The private proof is missing, unreadable, malformed or inconsistent with the witness.
    case invalidProof(String)
    /// A filesystem call failed; nothing was silently retried.
    case ioFailure(String)
}

public enum CLILinkInspection: Sendable, Equatable {
    case installable(CLILinkInstallPreview)
    case installed(CLILinkInstalledLink)
    case blocked(CLILinkProblem)
}

/// A refused installation, with the recovery paths of any private artifact this attempt created
/// that could not be removed again. The public destination is never part of this list.
public struct CLILinkInstallRefusal: Sendable, Equatable {
    public let problem: CLILinkProblem
    public let residualProofPaths: [String]

    init(problem: CLILinkProblem, residualProofPaths: [String] = []) {
        self.problem = problem
        self.residualProofPaths = residualProofPaths
    }
}

public enum CLILinkInstallOutcome: Sendable, Equatable {
    case installed(CLILinkInstalledLink)
    case refused(CLILinkInstallRefusal)
}

public struct CLILinkRemovalReport: Sendable, Equatable {
    public let linkPath: String
    public let targetPath: String
    /// Honest guidance about what was and was not changed.
    public let guidance: String
    /// Non-nil when the link was removed but a private proof entry could not be deleted.
    public let residualProofPath: String?
}

/// The recorded link was moved into private storage but could not be verified or restored, so it was
/// preserved rather than deleted.
public struct CLILinkPreserved: Sendable, Equatable {
    public let recoveryPath: String
    public let problem: CLILinkProblem
}

public enum CLILinkRemovalOutcome: Sendable, Equatable {
    case removed(CLILinkRemovalReport)
    case refused(CLILinkProblem)
    case preserved(CLILinkPreserved)
}

// MARK: - Test seams

/// Narrow seams for the focused tests: one runs immediately before the last public commit step, the
/// other immediately after the recorded link has been captured into private storage. They exist so
/// those two boundaries can be exercised deterministically against real filesystem calls; product
/// code always uses `.none`.
struct CLILinkTestHooks: Sendable {
    var beforePublication: (@Sendable (URL) -> Void)?
    var afterCapture: (@Sendable (String) -> Void)?

    static let none = CLILinkTestHooks()
}

// MARK: - Service

public final class CLILinkService: Sendable {

    /// The only name this service creates on PATH.
    public static let executableName = "agent-lens"

    static let proofDirectoryName = "CLILink"
    static let witnessDirectoryName = "witness"
    static let quarantineDirectoryName = "quarantine"
    static let receiptName = "receipt-v1.json"
    static let lockName = "lock"
    static let maximumReceiptBytes = 4 * 1024
    static let receiptVersion = 1
    /// Bounded, non-blocking admission window for the cross-instance lock.
    static let lockDeadline: UInt64 = 500_000_000
    static let lockPollInterval: UInt32 = 5_000

    private let supportDirectory: URL
    private let hooks: CLILinkTestHooks
    private let ioQueue = DispatchQueue(label: "AgentLens.cli-link", qos: .utility)

    /// `applicationSupportDirectory` is the app-private location (for example
    /// `~/Library/Application Support/AgentLens`). The service owns `<location>/CLILink/` inside it
    /// and creates only that directory tree, only during an explicit mutation.
    public convenience init(applicationSupportDirectory: URL) {
        self.init(applicationSupportDirectory: applicationSupportDirectory, hooks: .none)
    }

    init(applicationSupportDirectory: URL, hooks: CLILinkTestHooks) {
        // Lexical only. `standardizedFileURL` resolves symlinks in the parts of the path that exist,
        // which would rewrite `/private/tmp/...` to `/tmp/...`; the location is anchored by
        // descriptor at use time instead.
        let path = Self.canonicalAbsolutePath(applicationSupportDirectory.path)
            ?? applicationSupportDirectory.path
        self.supportDirectory = URL(fileURLWithPath: path, isDirectory: true)
        self.hooks = hooks
    }

    // MARK: Public entry points

    /// Read-only. Reports an owned link when the proof verifies, otherwise the first blocking reason
    /// or an installable preview. Never creates or changes anything.
    public func inspect(
        environment: ShellEnvironment,
        bundledCLIURL: URL
    ) async -> CLILinkInspection {
        await perform { self.inspectNow(environment: environment, bundledCLIURL: bundledCLIURL) }
    }

    /// Installs exactly the confirmed preview. An identical link already recorded for the same
    /// target is reported as installed without touching the filesystem.
    public func install(
        _ preview: CLILinkInstallPreview,
        environment: ShellEnvironment,
        bundledCLIURL: URL
    ) async -> CLILinkInstallOutcome {
        await perform {
            switch self.inspectNow(environment: environment, bundledCLIURL: bundledCLIURL) {
            case .installed(let existing):
                if existing.linkPath == preview.linkPath, existing.targetPath == preview.targetPath {
                    return .installed(existing)
                }
                return .refused(CLILinkInstallRefusal(problem: .collision([existing.linkPath])))
            case .blocked(let problem):
                return .refused(CLILinkInstallRefusal(problem: problem))
            case .installable(let current):
                guard current == preview else {
                    return .refused(CLILinkInstallRefusal(problem: .stalePreview(
                        "The destination or the bundled executable changed after it was shown. Review the link before installing it."
                    )))
                }
            }
            return self.installNow(preview, environment: environment)
        }
    }

    /// Removes only the recorded link. Works with no environment, so a moved app can remove its own
    /// verified link while it is dangling or off PATH.
    public func remove(_ preview: CLILinkRemovalPreview) async -> CLILinkRemovalOutcome {
        await perform { self.removeNow(preview) }
    }

    // MARK: Inspection

    private func inspectNow(
        environment: ShellEnvironment,
        bundledCLIURL: URL
    ) -> CLILinkInspection {
        let location: PrivateLocation
        switch resolvePrivateLocation(createLeaf: false) {
        case .refused(let problem):
            return .blocked(problem)
        case .opened(let resolved):
            location = resolved
        }
        switch Self.openProofDirectory(for: location) {
        case .opened(let root):
            guard let information = Self.status(root.file), Self.isPrivateDirectory(information) else {
                return .blocked(.invalidProof(Self.proofNotPrivateMessage))
            }
            switch readProof(location: location, root: root) {
            case .invalid(let problem):
                return .blocked(problem)
            case .present(let receipt, _):
                return verifiedInstallation(receipt, location: location, environment: environment)
            case .absent:
                break
            }
        case .missing:
            break
        case .redirected, .failed:
            return .blocked(.invalidProof(Self.proofNotPrivateMessage))
        }
        return freshInstallation(location: location, environment: environment, bundledCLIURL: bundledCLIURL)
    }

    /// Everything that can block a first installation, in a fixed order: target, environment,
    /// PATH semantics, collisions, destination eligibility, volume.
    private func freshInstallation(
        location: PrivateLocation,
        environment: ShellEnvironment,
        bundledCLIURL: URL
    ) -> CLILinkInspection {
        let target: PackagedTarget
        switch Self.resolvePackagedTarget(bundledCLIURL) {
        case .missing(let path):
            return .blocked(.missingBundledCLI(
                "The bundled agent-lens executable is missing at \(path). Reinstall the app."
            ))
        case .unsafe(let path, let reason):
            return .blocked(.unsafeTarget(
                "The bundled executable at \(path) cannot be linked: \(reason). Reinstall the app."
            ))
        case .resolved(let resolved):
            target = resolved
        }
        guard !environment.isDegraded else {
            return .blocked(.degradedEnvironment(
                "The login-shell PATH could not be captured, so no destination can be authorized. Rescan the environment and try again."
            ))
        }
        let scanned: [ScannedPathEntry]
        switch scanPath(environment) {
        case .refused(let problem):
            return .blocked(problem)
        case .scanned(let entries):
            scanned = entries
        }
        // Nothing may be created inside the private storage tree, so an absent entry beneath it is
        // refused before any directory exists.
        if let conflict = Self.privateStorageConflict(in: scanned, location: location) {
            return .blocked(conflict)
        }
        var seen = Set<String>()
        var conflicts: [String] = []
        for entry in scanned where entry.occupied {
            guard seen.insert(entry.candidate).inserted else { continue }
            conflicts.append(entry.candidate)
        }
        guard conflicts.isEmpty else {
            return .blocked(.collision(conflicts))
        }
        guard let destination = eligibleDestination(
            in: scanned,
            bundle: target.bundle,
            location: location
        ) else {
            return .blocked(.noSafeDirectory(
                "No existing directory on the login-shell PATH is a private, user-owned, user-writable directory outside the app and outside the app's own data. Add a local bin directory to PATH yourself, then rescan."
            ))
        }
        guard location.device == destination.identity.device else {
            return .blocked(.sameVolumeRequired(
                "The chosen directory and the app's Application Support location are on different volumes, so a durable ownership witness cannot be kept. Choose a directory on the volume that holds the app's Application Support location."
            ))
        }
        return .installable(CLILinkInstallPreview(
            linkPath: Self.linkPath(in: destination.path),
            targetPath: target.path,
            targetDevice: target.identity.device,
            targetInode: target.identity.inode,
            destinationPath: destination.path,
            destinationDevice: destination.identity.device,
            destinationInode: destination.identity.inode
        ))
    }

    private func verifiedInstallation(
        _ receipt: CLILinkReceipt,
        location: PrivateLocation,
        environment: ShellEnvironment
    ) -> CLILinkInspection {
        guard case .opened(let destination) = Self.openPhysicalDirectory(receipt.destinationPath),
              destination.path == receipt.destinationPath,
              destination.identity == Identity(
                  device: receipt.destinationDevice,
                  inode: receipt.destinationInode
              )
        else {
            return .blocked(.replacedLink(
                "The directory recorded for the link \(receipt.linkPath) is gone or was replaced. Nothing was changed; the recorded link cannot be verified or removed from here."
            ))
        }
        guard let entry = Self.statAt(destination.file, Self.executableName, follow: false) else {
            return .blocked(.invalidProof(
                "The recorded link \(receipt.linkPath) is missing, but its ownership record remains. Nothing was changed."
            ))
        }
        guard Self.isSymbolicLink(entry) else {
            return .blocked(.replacedLink(
                "The recorded link \(receipt.linkPath) was replaced by a different kind of object. Nothing was changed."
            ))
        }
        guard Identity(entry) == Identity(device: receipt.witnessDevice, inode: receipt.witnessInode)
        else {
            return .blocked(.replacedLink(
                "The recorded link \(receipt.linkPath) was replaced by a different object, even if it points at the same target. Nothing was changed."
            ))
        }
        guard entry.st_nlink == 2 else {
            return .blocked(.invalidProof(
                "The recorded link \(receipt.linkPath) has an unexpected number of names, so its ownership cannot be proven. Nothing was changed."
            ))
        }
        guard Self.readLink(at: destination.file, name: Self.executableName) == receipt.targetPath
        else {
            return .blocked(.replacedLink(
                "The recorded link \(receipt.linkPath) now points somewhere else. Nothing was changed."
            ))
        }
        return .installed(Self.installedLink(receipt: receipt, environment: environment, notes: []))
    }

    private static func installedLink(
        receipt: CLILinkReceipt,
        environment: ShellEnvironment,
        notes: [String]
    ) -> CLILinkInstalledLink {
        CLILinkInstalledLink(
            linkPath: receipt.linkPath,
            targetPath: receipt.targetPath,
            destinationPath: receipt.destinationPath,
            isOnPath: isOnPath(receipt.destinationPath, environment: environment),
            isDangling: statPath(receipt.targetPath, follow: false) == nil,
            removal: receipt.removalPreview,
            notes: notes
        )
    }

    // MARK: The bundled executable

    private struct PackagedTarget {
        let path: String
        let identity: Identity
        let bundle: Identity
    }

    private enum TargetResolution {
        case resolved(PackagedTarget)
        case missing(String)
        case unsafe(String, String)
    }

    /// The real product is literally `agent-lens` inside `<App>.app/Contents/MacOS`. Nothing else is
    /// accepted, so an arbitrary executable — or the same layout reached through a redirected
    /// `Contents` or `MacOS` — is refused. Ancestors of the bundle may be aliases; the recorded
    /// target is always the kernel's physical path, and the file itself is never a symlink.
    private static func resolvePackagedTarget(_ url: URL) -> TargetResolution {
        guard url.isFileURL, let components = pathComponents(url.path), components.count >= 4 else {
            return .missing(url.path)
        }
        let name = components[components.count - 1]
        guard name == executableName else {
            return .unsafe(url.path, "the executable is not named \(executableName)")
        }
        guard components[components.count - 2] == "MacOS",
              components[components.count - 3] == "Contents",
              components[components.count - 4].lowercased().hasSuffix(".app")
        else {
            return .unsafe(
                url.path,
                "it is not in the packaged <App>.app/Contents/MacOS/\(executableName) layout"
            )
        }
        let bundlePath = absolutePath(Array(components[0..<(components.count - 3)]))
        guard case .opened(let bundle) = openPhysicalDirectory(bundlePath) else {
            return statPath(bundlePath, follow: false) == nil
                ? .missing(bundlePath)
                : .unsafe(bundlePath, "the app bundle cannot be opened as a directory")
        }
        guard case .opened(let contents) = openChildDirectory(in: bundle, named: "Contents") else {
            return .unsafe(bundlePath, "Contents cannot be opened as a real directory")
        }
        guard case .opened(let macos) = openChildDirectory(in: contents, named: "MacOS") else {
            return .unsafe(bundlePath, "Contents/MacOS cannot be opened as a real directory")
        }
        let expected = compose(macos.path, executableName)
        guard let entry = statAt(macos.file, executableName, follow: false) else {
            return .missing(expected)
        }
        guard isRegular(entry) else {
            return .unsafe(expected, "it is not a regular file")
        }
        guard isExecutable(entry) else {
            return .unsafe(expected, "it is not executable")
        }
        let descriptor = create(macos.file, executableName, O_RDONLY | O_CLOEXEC | O_NOFOLLOW, 0)
        guard descriptor >= 0 else {
            return .unsafe(expected, "it cannot be opened without following a symbolic link")
        }
        guard let handle = Descriptor(descriptor),
              let opened = status(handle.value),
              isRegular(opened),
              let physical = physicalPath(handle.value),
              physical == expected
        else {
            return .unsafe(expected, "it does not resolve to the expected physical file")
        }
        // The opened identity must be executable for this user, not merely carry an execute bit.
        guard isEffectiveExecutable(opened, at: physical) else {
            return .unsafe(expected, "this user cannot execute it")
        }
        return .resolved(PackagedTarget(
            path: physical,
            identity: Identity(opened),
            bundle: bundle.identity
        ))
    }

    // MARK: PATH scanning

    /// One captured PATH entry examined with kernel semantics.
    private struct ScannedPathEntry {
        /// Exactly as captured.
        let raw: String
        /// The physical directory, when the entry names an existing directory.
        let directory: OpenDirectory?
        /// The path a shell would look up, in physical spelling.
        let candidate: String
        /// True when any kind of object already holds the command name there.
        let occupied: Bool
    }

    private enum PathScan {
        case scanned([ScannedPathEntry])
        case refused(CLILinkProblem)
    }

    /// Every entry is examined, in PATH order, whether or not it could be a destination. A lookup is
    /// done through the entry's own descriptor when it is a directory, and through the kernel
    /// otherwise, so `//`, `/.`, `/../`, a trailing slash and a symlinked parent behave exactly as a
    /// shell would. Only ENOENT and ENOTDIR prove absence.
    private func scanPath(_ environment: ShellEnvironment) -> PathScan {
        var scanned: [ScannedPathEntry] = []
        for raw in environment.pathEntries {
            guard !raw.isEmpty else {
                return .refused(.relativePathEntry(
                    "The login-shell PATH contains an empty entry, whose meaning depends on the Terminal's working directory. No link was created; fix PATH and rescan."
                ))
            }
            guard raw.hasPrefix("/") else {
                return .refused(.relativePathEntry(
                    "The login-shell PATH contains the relative entry \(raw), whose meaning depends on the Terminal's working directory. No link was created; use an absolute bin directory and rescan."
                ))
            }
            let probe = raw.hasSuffix("/") ? raw + Self.executableName : raw + "/" + Self.executableName
            switch Self.openPhysicalDirectory(raw) {
            case .opened(let directory):
                if Self.statAt(directory.file, Self.executableName, follow: false) != nil {
                    scanned.append(ScannedPathEntry(
                        raw: raw,
                        directory: directory,
                        candidate: Self.compose(directory.path, Self.executableName),
                        occupied: true
                    ))
                } else {
                    let code = errno
                    guard code == ENOENT || code == ENOTDIR else {
                        return .refused(.unreadablePathEntry(
                            "The login-shell PATH entry \(raw) cannot be searched (\(Self.describe(code))), so the absence of \(Self.executableName) there cannot be proven. No link was created."
                        ))
                    }
                    scanned.append(ScannedPathEntry(
                        raw: raw,
                        directory: directory,
                        candidate: Self.compose(directory.path, Self.executableName),
                        occupied: false
                    ))
                }
            case .failed:
                // Not an existing directory. The kernel still decides whether the composed lookup
                // could name anything; an unreadable entry fails closed.
                let occupied = Self.statPath(probe, follow: false) != nil
                if !occupied {
                    let code = errno
                    guard code == ENOENT || code == ENOTDIR else {
                        return .refused(.unreadablePathEntry(
                            "The login-shell PATH entry \(raw) cannot be searched (\(Self.describe(code))), so the absence of \(Self.executableName) there cannot be proven. No link was created."
                        ))
                    }
                }
                scanned.append(ScannedPathEntry(
                    raw: raw,
                    directory: nil,
                    candidate: probe,
                    occupied: occupied
                ))
            }
        }
        return .scanned(scanned)
    }

    /// The first eligible captured PATH entry, in order. An ineligible entry is skipped, never
    /// repaired, and never created. Entries inside the app, inside the app's own private data, or
    /// above it are refused however they are spelled, because the decision is made on descriptor
    /// identity rather than on a path string.
    private func eligibleDestination(
        in scanned: [ScannedPathEntry],
        bundle: Identity,
        location: PrivateLocation
    ) -> OpenDirectory? {
        // The private location's ancestry is walked once, completely. If it cannot be walked to the
        // root, no entry can be proven to be outside it and nothing is eligible.
        var supportChain: [Identity] = []
        if let support = location.support {
            guard let chain = Self.identityChain(of: support) else { return nil }
            supportChain = chain
        }
        // The tree may not exist yet, so this one relationship is decided on the physical spelling: a
        // destination that is the tree, inside it, or above it is never chosen, and descriptor
        // identity cannot express it while the tree is absent.
        let tree = Self.physicalSpelling(ofPath: location.path)
        for entry in scanned {
            guard let directory = entry.directory,
                  let components = Self.destinationComponents(entry.raw)
            else { continue }
            // A destination needs a clean spelling — a control character, `.` or `..` can hide a
            // redirect — and every one of its names must be reachable from the root without
            // crossing a symbolic link, so a user-created link above the directory cannot disguise
            // where the command would appear. Only the verified `/tmp` and `/var` aliases are crossed.
            guard case .walked(let walked) = Self.secureWalk(components),
                  walked.missing.isEmpty,
                  walked.directory.identity == directory.identity
            else { continue }
            // The walk spells its path out of PATH, so on a case-insensitive volume `BIN` names the
            // directory the kernel spells `bin`. The preview and the receipt must carry the kernel's
            // physical spelling — otherwise a fresh install fails its own revalidation as stale — so
            // the scanned directory, the same inode opened from that entry, is what is returned.
            if let tree, Self.spellsOverlap(directory.path, tree) { continue }
            // A partial ancestry is never treated as safe: an unreadable chain is ineligible.
            guard let destinationChain = Self.identityChain(of: directory) else { continue }
            if destinationChain.contains(bundle) { continue }
            if let support = location.support, destinationChain.contains(support.identity) { continue }
            if supportChain.contains(directory.identity) { continue }
            guard let information = Self.status(directory.file),
                  Self.isEligibleDestination(information, at: directory.file)
            else {
                continue
            }
            return directory
        }
        return nil
    }

    /// A captured PATH entry that names the app's private storage tree or anything below it. This is
    /// decided before anything is created, for existing objects and for missing ones alike: an
    /// existing empty witness directory on PATH, and a dangling link pointing at where the witness is
    /// about to appear, would each turn one install into a second visible PATH command. An entry that
    /// cannot be classified fails closed.
    private static func privateStorageConflict(
        in scanned: [ScannedPathEntry],
        location: PrivateLocation
    ) -> CLILinkProblem? {
        guard let tree = physicalSpelling(ofPath: location.path) else {
            return .unreadablePathEntry(
                "The app's own private data (\(location.path)) cannot be resolved without ambiguity, so no PATH entry can be proven to be outside it. Nothing was created."
            )
        }
        let leaf = location.support?.identity
        for entry in scanned {
            if let directory = entry.directory {
                // An existing entry is decided on its opened descriptor and on the kernel's physical
                // spelling, so a final alias and a case variant of the same directory are caught.
                if let leaf, directory.identity == leaf || overlapsTree(directory.path, tree) {
                    return privateOverlapProblem(entry.raw, tree)
                }
                continue
            }
            // Nothing exists below the deepest existing ancestor, so the missing tail is folded
            // exactly where the kernel would fold it: the walk never crosses a symbolic link. A
            // control character is only hard to read and never a reason to skip the entry — a
            // dangling link spelled with one still lands where the witness is about to appear — so
            // such a spelling is resolved by the kernel like any other, for this check alone.
            guard let spelling = physicalSpelling(
                ofPath: entry.raw,
                allowingControlCharacters: true
            ) else {
                return .unreadablePathEntry(
                    "The login-shell PATH entry \(entry.raw) cannot be resolved without ambiguity, so it cannot be proven to be outside this app's own private data (\(tree)). Nothing was created."
                )
            }
            if overlapsTree(spelling, tree) {
                return privateOverlapProblem(entry.raw, tree)
            }
        }
        return nil
    }

    private static func overlapsTree(_ spelling: String, _ tree: String) -> Bool {
        isInside(spelling, directory: tree)
            || isInside(spelling.lowercased(), directory: tree.lowercased())
    }

    /// True when either spelling contains the other, including a case variant of the same path.
    private static func spellsOverlap(_ first: String, _ second: String) -> Bool {
        overlapsTree(first, second) || overlapsTree(second, first)
    }

    private static func privateOverlapProblem(_ raw: String, _ tree: String) -> CLILinkProblem {
        .privatePathEntry(
            "The login-shell PATH contains \(raw), a location that names this app's own private data (\(tree)) or a location below it. Installing there would put a second visible command on PATH, so nothing was created; remove that entry from PATH and rescan."
        )
    }

    // MARK: Install

    private func installNow(
        _ preview: CLILinkInstallPreview,
        environment: ShellEnvironment
    ) -> CLILinkInstallOutcome {
        let location: PrivateLocation
        switch resolvePrivateLocation(createLeaf: true) {
        case .refused(let problem):
            return .refused(CLILinkInstallRefusal(problem: problem))
        case .opened(let resolved):
            location = resolved
        }
        guard let support = location.support else {
            return .refused(CLILinkInstallRefusal(problem: .ioFailure(
                "The app's private location could not be opened. Nothing was linked."
            )))
        }
        let proofRoot: OpenDirectory
        switch Self.openOrCreatePrivateDirectory(in: support, named: Self.proofDirectoryName) {
        case .opened(let root):
            proofRoot = root
        case .redirected:
            return .refused(CLILinkInstallRefusal(problem: .invalidProof(Self.proofNotPrivateMessage)))
        case .missing, .failed:
            return .refused(CLILinkInstallRefusal(problem: .ioFailure(
                "The app's private link directory could not be created privately. Nothing was linked."
            )))
        }
        let witnessDirectory: OpenDirectory
        switch Self.openOrCreatePrivateDirectory(in: proofRoot, named: Self.witnessDirectoryName) {
        case .opened(let witness):
            witnessDirectory = witness
        case .redirected:
            return .refused(CLILinkInstallRefusal(problem: .invalidProof(Self.proofNotPrivateMessage)))
        case .missing, .failed:
            return .refused(CLILinkInstallRefusal(problem: .ioFailure(
                "The app's private witness location could not be created privately. Nothing was linked."
            )))
        }

        // Bounded, non-blocking admission: competing instances serialize, a stuck one is refused.
        switch Self.acquireLock(root: proofRoot) {
        case .busy:
            return .refused(CLILinkInstallRefusal(problem: .ioFailure(
                "Another link change is in progress in this app. Nothing was linked; try again in a moment."
            )))
        case .unsafe:
            return .refused(CLILinkInstallRefusal(problem: .invalidProof(Self.proofNotPrivateMessage)))
        case .failed(let code):
            return .refused(CLILinkInstallRefusal(problem: .ioFailure(
                "The app's link lock at \(Self.compose(proofRoot.path, Self.lockName)) could not be used (\(Self.describe(code))). Nothing was linked."
            )))
        case .acquired(let lock):
            defer { Self.releaseLock(lock) }
            return commitInstall(
                preview,
                environment: environment,
                location: location,
                proofRoot: proofRoot,
                witnessDirectory: witnessDirectory
            )
        }
    }

    /// Everything from revalidation to the single public commit step. Runs under the lock.
    private func commitInstall(
        _ preview: CLILinkInstallPreview,
        environment: ShellEnvironment,
        location: PrivateLocation,
        proofRoot: OpenDirectory,
        witnessDirectory: OpenDirectory
    ) -> CLILinkInstallOutcome {
        // 1. Revalidate the confirmed preview against the current environment and filesystem.
        switch inspectNow(environment: environment, bundledCLIURL: URL(fileURLWithPath: preview.targetPath)) {
        case .installed(let existing):
            if existing.linkPath == preview.linkPath, existing.targetPath == preview.targetPath {
                return .installed(existing)
            }
            return .refused(CLILinkInstallRefusal(problem: .collision([existing.linkPath])))
        case .blocked(let problem):
            return .refused(CLILinkInstallRefusal(problem: problem))
        case .installable(let current):
            guard current == preview else {
                return .refused(CLILinkInstallRefusal(problem: .stalePreview(
                    "The destination or the bundled executable changed before installation. Nothing was linked."
                )))
            }
        }
        guard case .opened(let destination) = Self.openPhysicalDirectory(preview.destinationPath),
              destination.path == preview.destinationPath,
              destination.identity == Identity(
                  device: preview.destinationDevice,
                  inode: preview.destinationInode
              )
        else {
            return .refused(CLILinkInstallRefusal(problem: .stalePreview(
                "The destination directory was replaced before installation. Nothing was linked."
            )))
        }
        guard Self.statAt(destination.file, Self.executableName, follow: false) == nil else {
            return .refused(CLILinkInstallRefusal(problem: .collision([preview.linkPath])))
        }
        // A leftover witness or receipt is never adopted, repaired or overwritten.
        if Self.statAt(witnessDirectory.file, Self.executableName, follow: false) != nil {
            return .refused(CLILinkInstallRefusal(problem: .invalidProof(
                "A previous ownership witness exists without a receipt. Nothing was linked; remove only the file \(Self.compose(witnessDirectory.path, Self.executableName)) if you want to start over."
            )))
        }
        if Self.statAt(proofRoot.file, Self.receiptName, follow: false) != nil {
            return .refused(CLILinkInstallRefusal(problem: .invalidProof(
                "A previous ownership record exists without a link. Nothing was linked; review or remove only the file \(Self.compose(proofRoot.path, Self.receiptName)) if you want to start over."
            )))
        }
        guard preview.targetDevice != 0, preview.targetInode != 0,
              let targetEntry = Self.statPath(preview.targetPath, follow: false),
              Self.isRegular(targetEntry),
              Self.isEffectiveExecutable(targetEntry, at: preview.targetPath),
              Identity(targetEntry) == Identity(device: preview.targetDevice, inode: preview.targetInode)
        else {
            return .refused(CLILinkInstallRefusal(problem: .stalePreview(
                "The bundled executable changed before installation. Nothing was linked."
            )))
        }

        // 2. Private witness first. It is the durable inode; nothing is public yet.
        guard Self.makeSymbolicLink(
            target: preview.targetPath,
            at: witnessDirectory.file,
            named: Self.executableName
        ) else {
            return .refused(CLILinkInstallRefusal(problem: .ioFailure(
                "The ownership witness could not be created, so nothing was linked."
            )))
        }
        guard let witnessEntry = Self.statAt(witnessDirectory.file, Self.executableName, follow: false),
              Self.isSymbolicLink(witnessEntry),
              Self.readLink(at: witnessDirectory.file, name: Self.executableName) == preview.targetPath
        else {
            return self.abandon(
                .ioFailure("The ownership witness could not be verified, so nothing was linked."),
                proofRoot: proofRoot,
                witnessDirectory: witnessDirectory,
                witnessIdentity: nil,
                receiptIdentity: nil
            )
        }
        let witnessIdentity = Identity(witnessEntry)

        // 3. The receipt is written, flushed and read back BEFORE publication, so an interrupted or
        //    denied install can never leave ownership that was never recorded.
        let receipt = CLILinkReceipt(
            version: Self.receiptVersion,
            linkPath: preview.linkPath,
            destinationPath: preview.destinationPath,
            destinationDevice: preview.destinationDevice,
            destinationInode: preview.destinationInode,
            targetPath: preview.targetPath,
            witnessDevice: witnessIdentity.device,
            witnessInode: witnessIdentity.inode
        )
        let written = Self.writeReceipt(receipt, in: proofRoot)
        guard written.written, let receiptIdentity = written.identity else {
            return self.abandon(
                .ioFailure("The ownership record could not be written, so nothing was linked."),
                proofRoot: proofRoot,
                witnessDirectory: witnessDirectory,
                witnessIdentity: witnessIdentity,
                receiptIdentity: written.identity
            )
        }
        guard let stored = Self.readReceipt(in: proofRoot.file)?.receipt, stored == receipt,
              let storedWitness = Self.statAt(witnessDirectory.file, Self.executableName, follow: false),
              Identity(storedWitness) == witnessIdentity,
              storedWitness.st_nlink == 1
        else {
            return self.abandon(
                .ioFailure("The ownership record could not be verified, so nothing was linked."),
                proofRoot: proofRoot,
                witnessDirectory: witnessDirectory,
                witnessIdentity: witnessIdentity,
                receiptIdentity: receiptIdentity
            )
        }
        _ = Darwin.fsync(proofRoot.file)

        // 4. The last public commit step: exclusive, no-follow publication of that same inode.
        hooks.beforePublication?(URL(fileURLWithPath: preview.destinationPath))
        // Everything the hook could have changed is reopened by NAME here, not taken from the
        // descriptors opened earlier: the private chain, the destination, the target, the witness and
        // the receipt must all still be the objects this attempt verified.
        let reopenedSupport: OpenDirectory
        switch resolvePrivateLocation(createLeaf: false) {
        case .opened(let resolved):
            guard let support = resolved.support else {
                return self.abandon(
                    Self.privateChainChanged,
                    proofRoot: proofRoot,
                    witnessDirectory: witnessDirectory,
                    witnessIdentity: witnessIdentity,
                    receiptIdentity: receiptIdentity
                )
            }
            reopenedSupport = support
        case .refused:
            return self.abandon(
                Self.privateChainChanged,
                proofRoot: proofRoot,
                witnessDirectory: witnessDirectory,
                witnessIdentity: witnessIdentity,
                receiptIdentity: receiptIdentity
            )
        }
        guard let originalSupport = location.support,
              reopenedSupport.identity == originalSupport.identity,
              let supportInformation = Self.status(reopenedSupport.file),
              Self.isSecuredDirectory(supportInformation),
              let chain = Self.reopenProofChain(
                  in: reopenedSupport,
                  proofRoot: proofRoot,
                  witnessDirectory: witnessDirectory
              ),
              let recheckedWitness = Self.statAt(
                  chain.witnessDirectory.file,
                  Self.executableName,
                  follow: false
              ),
              Identity(recheckedWitness) == witnessIdentity,
              recheckedWitness.st_nlink == 1,
              Self.readLink(at: chain.witnessDirectory.file, name: Self.executableName)
                  == preview.targetPath,
              let recheckedReceipt = Self.readReceipt(in: chain.proofRoot.file),
              recheckedReceipt.identity == receiptIdentity,
              recheckedReceipt.receipt == receipt
        else {
            return self.abandon(
                Self.privateChainChanged,
                proofRoot: proofRoot,
                witnessDirectory: witnessDirectory,
                witnessIdentity: witnessIdentity,
                receiptIdentity: receiptIdentity
            )
        }
        guard case .opened(let publishDirectory) = Self.openPhysicalDirectory(preview.destinationPath),
              publishDirectory.identity == Identity(
                  device: preview.destinationDevice,
                  inode: preview.destinationInode
              )
        else {
            return self.abandon(
                .stalePreview(
                    "The destination directory changed in the moment before the link was created, so nothing was linked. Review the link again."
                ),
                proofRoot: proofRoot,
                witnessDirectory: witnessDirectory,
                witnessIdentity: witnessIdentity,
                receiptIdentity: receiptIdentity
            )
        }
        guard let publishInformation = Self.status(publishDirectory.file),
              Self.isEligibleDestination(publishInformation, at: publishDirectory.file)
        else {
            return self.abandon(
                .ioFailure(
                    "The destination \(preview.destinationPath) is no longer a private, user-owned and user-writable directory, so nothing was linked. Review the link again."
                ),
                proofRoot: proofRoot,
                witnessDirectory: witnessDirectory,
                witnessIdentity: witnessIdentity,
                receiptIdentity: receiptIdentity
            )
        }
        guard case .resolved(let recheckedTarget) = Self.resolvePackagedTarget(
                  URL(fileURLWithPath: preview.targetPath)
              ),
              recheckedTarget.path == preview.targetPath,
              recheckedTarget.identity == Identity(
                  device: preview.targetDevice,
                  inode: preview.targetInode
              )
        else {
            return self.abandon(
                .stalePreview(
                    "The bundled executable changed in the moment before the link was created, so nothing was linked. Review the link again."
                ),
                proofRoot: proofRoot,
                witnessDirectory: witnessDirectory,
                witnessIdentity: witnessIdentity,
                receiptIdentity: receiptIdentity
            )
        }
        guard Self.statAt(publishDirectory.file, Self.executableName, follow: false) == nil else {
            return self.abandon(
                .collision([preview.linkPath]),
                proofRoot: proofRoot,
                witnessDirectory: witnessDirectory,
                witnessIdentity: witnessIdentity,
                receiptIdentity: receiptIdentity
            )
        }
        guard Self.publishSymlink(from: chain.witnessDirectory.file, to: publishDirectory.file) else {
            let failure = errno
            let problem: CLILinkProblem = failure == EEXIST
                ? .collision([preview.linkPath])
                : .ioFailure(
                    "The link could not be created in \(preview.destinationPath) (\(Self.describe(failure))). Nothing was linked."
                )
            return self.abandon(
                problem,
                proofRoot: proofRoot,
                witnessDirectory: witnessDirectory,
                witnessIdentity: witnessIdentity,
                receiptIdentity: receiptIdentity
            )
        }

        // 5. Post-publication. There is no public rollback: the proof is valid and durable, so any
        //    surprise is reported honestly and the record is retained. The final check follows the
        //    public path, so a destination moved after publication is not reported as success.
        guard case .opened(let finalDirectory) = Self.openPhysicalDirectory(preview.destinationPath),
              finalDirectory.identity == Identity(
                  device: preview.destinationDevice,
                  inode: preview.destinationInode
              ),
              let published = Self.statAt(finalDirectory.file, Self.executableName, follow: false),
              Identity(published) == witnessIdentity,
              Self.readLink(at: finalDirectory.file, name: Self.executableName) == preview.targetPath,
              let atPublicPath = Self.statPath(preview.linkPath, follow: false),
              Identity(atPublicPath) == witnessIdentity
        else {
            return .refused(CLILinkInstallRefusal(
                problem: .ioFailure(
                    "The link at \(preview.linkPath) was created from the verified witness, but the destination changed immediately afterwards. The ownership record and witness were kept so the link can be inspected and removed; nothing else was touched."
                ),
                residualProofPaths: [
                    Self.compose(witnessDirectory.path, Self.executableName),
                    Self.compose(proofRoot.path, Self.receiptName),
                ]
            ))
        }
        var notes: [String] = []
        if Darwin.fsync(finalDirectory.file) != 0 {
            notes.append(
                "The link at \(preview.linkPath) was created and recorded, but the destination directory could not be flushed to disk."
            )
        }
        _ = Darwin.fsync(proofRoot.file)
        return .installed(Self.installedLink(receipt: receipt, environment: environment, notes: notes))
    }

    /// Removes only the private artifacts this attempt created, verified by identity, and reports the
    /// recovery path of anything that could not be removed. Pre-existing items are never touched.
    private func abandon(
        _ problem: CLILinkProblem,
        proofRoot: OpenDirectory,
        witnessDirectory: OpenDirectory,
        witnessIdentity: Identity?,
        receiptIdentity: Identity?
    ) -> CLILinkInstallOutcome {
        var residuals: [String] = []
        let witnessPath = Self.compose(witnessDirectory.path, Self.executableName)
        if let witnessEntry = Self.statAt(witnessDirectory.file, Self.executableName, follow: false) {
            if let witnessIdentity, Identity(witnessEntry) == witnessIdentity {
                if !Self.removeEntry(witnessDirectory.file, Self.executableName) {
                    residuals.append(witnessPath)
                }
            } else {
                // Not the witness of this attempt: preserve it and name it.
                residuals.append(witnessPath)
            }
        }
        let receiptPath = Self.compose(proofRoot.path, Self.receiptName)
        if let receiptEntry = Self.statAt(proofRoot.file, Self.receiptName, follow: false) {
            if let receiptIdentity, Identity(receiptEntry) == receiptIdentity {
                if !Self.removeEntry(proofRoot.file, Self.receiptName) {
                    residuals.append(receiptPath)
                }
            } else {
                residuals.append(receiptPath)
            }
        }
        _ = Darwin.fsync(proofRoot.file)
        return .refused(CLILinkInstallRefusal(problem: problem, residualProofPaths: residuals))
    }

    // MARK: Remove

    private func removeNow(_ preview: CLILinkRemovalPreview) -> CLILinkRemovalOutcome {
        let location: PrivateLocation
        switch resolvePrivateLocation(createLeaf: false) {
        case .refused(let problem):
            return .refused(problem)
        case .opened(let resolved):
            location = resolved
        }
        guard location.support != nil else {
            return .refused(.invalidProof("There is no recorded link to remove."))
        }
        let proofRoot: OpenDirectory
        switch Self.openProofDirectory(for: location) {
        case .opened(let root):
            proofRoot = root
        case .missing:
            return .refused(.invalidProof("There is no recorded link to remove."))
        case .redirected, .failed:
            return .refused(.invalidProof(Self.proofNotPrivateMessage))
        }
        let witnessDirectory: OpenDirectory
        switch Self.openChildDirectory(in: proofRoot, named: Self.witnessDirectoryName) {
        case .opened(let witness):
            guard let information = Self.status(witness.file), Self.isPrivateDirectory(information) else {
                return .refused(.invalidProof(Self.proofNotPrivateMessage))
            }
            witnessDirectory = witness
        case .missing, .redirected, .failed:
            return .refused(.invalidProof(
                "The ownership witness directory is missing or unsafe, so the link cannot be proven to belong to this app. Nothing was removed."
            ))
        }

        switch Self.acquireLock(root: proofRoot) {
        case .busy:
            return .refused(.ioFailure(
                "Another link change is in progress in this app. Nothing was removed; try again in a moment."
            ))
        case .unsafe:
            return .refused(.invalidProof(Self.proofNotPrivateMessage))
        case .failed(let code):
            return .refused(.ioFailure(
                "The app's link lock at \(Self.compose(proofRoot.path, Self.lockName)) could not be used (\(Self.describe(code))). Nothing was removed."
            ))
        case .acquired(let lock):
            defer { Self.releaseLock(lock) }
            return commitRemoval(
                preview,
                location: location,
                proofRoot: proofRoot,
                witnessDirectory: witnessDirectory
            )
        }
    }

    private func commitRemoval(
        _ preview: CLILinkRemovalPreview,
        location: PrivateLocation,
        proofRoot: OpenDirectory,
        witnessDirectory: OpenDirectory
    ) -> CLILinkRemovalOutcome {
        let storedReceipt: CLILinkReceipt
        let receiptIdentity: Identity
        switch readProof(location: location, root: proofRoot) {
        case .absent:
            return .refused(.invalidProof("There is no recorded link to remove."))
        case .invalid(let problem):
            return .refused(problem)
        case .present(let stored, let identity):
            guard stored.matches(preview) else {
                return .refused(.stalePreview(
                    "The recorded link changed after it was shown. Nothing was removed; review it again."
                ))
            }
            storedReceipt = stored
            receiptIdentity = identity
        }

        guard case .opened(let destination) = Self.openPhysicalDirectory(preview.destinationPath),
              destination.path == preview.destinationPath,
              destination.identity == Identity(
                  device: preview.destinationDevice,
                  inode: preview.destinationInode
              )
        else {
            return .refused(.replacedLink(
                "The directory recorded for the link is gone or was replaced. Nothing was removed."
            ))
        }
        guard let entry = Self.statAt(destination.file, Self.executableName, follow: false),
              Self.isSymbolicLink(entry),
              Identity(entry) == Identity(device: preview.witnessDevice, inode: preview.witnessInode),
              entry.st_nlink == 2,
              Self.readLink(at: destination.file, name: Self.executableName) == preview.targetPath
        else {
            return .refused(.replacedLink(
                "The recorded link is not the object this app created (it was removed, replaced or retargeted). Nothing was removed."
            ))
        }

        let quarantine: OpenDirectory
        switch Self.openOrCreatePrivateDirectory(in: proofRoot, named: Self.quarantineDirectoryName) {
        case .opened(let directory):
            quarantine = directory
        case .missing, .redirected, .failed:
            return .refused(.ioFailure(
                "The app's private quarantine directory could not be opened. Nothing was removed."
            ))
        }
        let stagedName = ".agent-lens-\(UUID().uuidString)"
        guard Self.renameExclusively(
            from: destination.file,
            name: Self.executableName,
            to: quarantine.file,
            newName: stagedName
        ) else {
            let failure = errno
            if failure == ENOENT {
                return .refused(.replacedLink(
                    "The recorded link disappeared before it could be removed. Nothing was removed."
                ))
            }
            return .refused(.ioFailure(
                "The recorded link could not be moved into private storage (\(Self.describe(failure))), so it was left untouched."
            ))
        }

        // The public name is captured. Recheck the captured inode against the witness before
        // deleting anything, and never delete an object that is not the recorded one.
        hooks.afterCapture?(stagedName)
        let staged = Self.statAt(quarantine.file, stagedName, follow: false)
        let stagedTarget = Self.readLink(at: quarantine.file, name: stagedName)
        let verified = staged.map {
            Self.isSymbolicLink($0)
                && Identity($0) == Identity(device: preview.witnessDevice, inode: preview.witnessInode)
                && $0.st_nlink == 2
        } ?? false
        guard verified, stagedTarget == preview.targetPath else {
            return restore(stagedName, from: quarantine, to: destination, under: proofRoot)
        }
        guard Self.removeEntry(quarantine.file, stagedName) else {
            return .preserved(CLILinkPreserved(
                recoveryPath: Self.compose(quarantine.path, stagedName),
                problem: .ioFailure(
                    "The verified link could not be deleted from private storage. It was preserved at \(Self.compose(quarantine.path, stagedName))."
                )
            ))
        }

        // The link is gone. The witness and the receipt follow; a failure here is reported, not
        // retried, and never hides the removal.
        var residual: String?
        let witnessPath = Self.compose(witnessDirectory.path, Self.executableName)
        if let remaining = Self.statAt(witnessDirectory.file, Self.executableName, follow: false),
           Identity(remaining) == Identity(device: preview.witnessDevice, inode: preview.witnessInode)
        {
            if !Self.removeEntry(witnessDirectory.file, Self.executableName) {
                residual = witnessPath
            }
        } else if Self.statAt(witnessDirectory.file, Self.executableName, follow: false) != nil {
            residual = witnessPath
        }
        // Only the ownership record that was verified above is deleted: the same inode with the same
        // bytes. Any other object that now holds the receipt name — a replacement, a rename, or a
        // rewritten file — is preserved and named.
        let receiptPath = Self.compose(proofRoot.path, Self.receiptName)
        var preservedReceipt = false
        if let occupant = Self.statAt(proofRoot.file, Self.receiptName, follow: false) {
            let identical = Identity(occupant) == receiptIdentity
                && Self.isRegular(occupant)
                && Self.readReceipt(in: proofRoot.file)?.receipt == storedReceipt
            if identical {
                if !Self.removeEntry(proofRoot.file, Self.receiptName) {
                    residual = receiptPath
                }
            } else {
                preservedReceipt = true
                residual = receiptPath
            }
        }
        _ = Darwin.fsync(proofRoot.file)

        var guidance =
            "The link at \(preview.linkPath) was removed. The bundled executable and the rest of the app are unchanged, so the app can be moved or deleted normally. Only this link was removed; nothing else on PATH was touched."
        if preservedReceipt {
            guidance +=
                " The ownership record name \(receiptPath) now holds a different file. It was left in place because it is not the record this app wrote."
        }

        return .removed(CLILinkRemovalReport(
            linkPath: preview.linkPath,
            targetPath: preview.targetPath,
            guidance: guidance,
            residualProofPath: residual
        ))
    }

    /// Puts a mismatched object back without overwriting a new occupant. If the destination is
    /// occupied again the object is preserved and its private recovery path is reported.
    private func restore(
        _ stagedName: String,
        from quarantine: OpenDirectory,
        to destination: OpenDirectory,
        under root: OpenDirectory
    ) -> CLILinkRemovalOutcome {
        if Self.renameExclusively(
            from: quarantine.file,
            name: stagedName,
            to: destination.file,
            newName: Self.executableName
        ) {
            _ = Darwin.fsync(destination.file)
            return .refused(.replacedLink(
                "The recorded link changed during removal, so it was put back unchanged. Nothing was removed."
            ))
        }
        let recoveryPath = Self.compose(quarantine.path, stagedName)
        _ = Darwin.fsync(root.file)
        return .preserved(CLILinkPreserved(
            recoveryPath: recoveryPath,
            problem: .replacedLink(
                "The recorded link changed during removal and the destination is occupied again, so it was preserved at \(recoveryPath) instead of being deleted."
            )
        ))
    }

    // MARK: Proof

    private enum ProofState {
        case absent
        /// The verified record, plus the identity of the file it was read from, so a later mutation
        /// can only delete that exact object.
        case present(CLILinkReceipt, Identity)
        case invalid(CLILinkProblem)
    }

    /// Reads the durable proof and cross-checks the witness, the containment of the recorded
    /// destination and the link counts. Read-only: an absent or unreadable proof is a report, never
    /// a repair.
    private func readProof(location: PrivateLocation, root: OpenDirectory) -> ProofState {
        guard let rootInformation = Self.status(root.file),
              Self.isPrivateDirectory(rootInformation)
        else {
            return .invalid(.invalidProof(Self.proofNotPrivateMessage))
        }
        let witness: OpenDirectory?
        switch Self.openChildDirectory(in: root, named: Self.witnessDirectoryName) {
        case .opened(let directory):
            guard let information = Self.status(directory.file), Self.isPrivateDirectory(information)
            else {
                return .invalid(.invalidProof(Self.proofNotPrivateMessage))
            }
            witness = directory
        case .missing:
            witness = nil
        case .redirected, .failed:
            return .invalid(.invalidProof(Self.proofNotPrivateMessage))
        }
        let witnessEntry = witness.flatMap {
            Self.statAt($0.file, Self.executableName, follow: false)
        }

        guard let reading = Self.readReceipt(in: root.file) else {
            if Self.statAt(root.file, Self.receiptName, follow: false) == nil {
                guard witnessEntry == nil else {
                    return .invalid(.invalidProof(
                        "An ownership witness exists without a receipt. Nothing was changed; remove only the file \(Self.compose(Self.compose(root.path, Self.witnessDirectoryName), Self.executableName)) if you want to start over."
                    ))
                }
                return .absent
            }
            return .invalid(.invalidProof(
                "The app's ownership record is unreadable, not private to this user, or malformed, so no link can be proven. Nothing was changed."
            ))
        }
        let stored = reading.receipt

        guard let witness, let witnessEntry,
              Self.isSymbolicLink(witnessEntry),
              Identity(witnessEntry) == Identity(
                  device: stored.witnessDevice,
                  inode: stored.witnessInode
              ),
              witnessEntry.st_nlink <= 2,
              Self.readLink(at: witness.file, name: Self.executableName) == stored.targetPath
        else {
            return .invalid(.invalidProof(
                "The ownership witness does not match the recorded link, so no link can be proven. Nothing was changed."
            ))
        }
        guard Self.isContainmentValid(stored, location: location) else {
            return .invalid(.invalidProof(
                "The ownership record names a location inside the app's own private data as the public destination, so it cannot be trusted. Nothing was changed."
            ))
        }
        return .present(stored, reading.identity)
    }

    /// The recorded destination must be a real public directory: not the app's private location,
    /// not inside it, and not an ancestor of it. The decision uses descriptor identity, so a path
    /// spelling (or a case alias) cannot hide the relationship.
    private static func isContainmentValid(
        _ receipt: CLILinkReceipt,
        location: PrivateLocation
    ) -> Bool {
        guard receipt.destinationPath != location.path else { return false }
        guard case .opened(let destination) = openPhysicalDirectory(receipt.destinationPath) else {
            // The destination cannot be opened: it is either gone (reported as replaced later) or
            // not a directory. Fall back to the recorded spelling, which can only refuse more.
            return !isInside(receipt.destinationPath, directory: location.path)
        }
        let destinationChain = identityChain(of: destination)
        let supportChain = location.support.flatMap(identityChain(of:))
        // A chain that cannot be walked to the root cannot prove anything, so it refuses.
        guard let destinationChain, let supportChain else { return false }
        if let support = location.support, destinationChain.contains(support.identity) { return false }
        if supportChain.contains(destination.identity) { return false }
        return true
    }

    private static func readReceipt(in root: Int32) -> (receipt: CLILinkReceipt, identity: Identity)? {
        let descriptor = create(
            root,
            receiptName,
            O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK,
            0
        )
        guard descriptor >= 0 else { return nil }
        guard let handle = Descriptor(descriptor) else { return nil }
        var information = stat()
        guard Darwin.fstat(handle.value, &information) == 0,
              isRegular(information),
              information.st_uid == geteuid(),
              information.st_mode & mode_t(S_IWGRP | S_IWOTH) == 0,
              information.st_nlink == 1,
              information.st_size > 0,
              information.st_size <= off_t(maximumReceiptBytes)
        else {
            return nil
        }
        var data = Data()
        data.reserveCapacity(Int(information.st_size))
        while data.count <= maximumReceiptBytes {
            let capacity = min(4096, maximumReceiptBytes + 1 - data.count)
            var buffer = [UInt8](repeating: 0, count: capacity)
            let amount = buffer.withUnsafeMutableBytes { bytes in
                Darwin.read(handle.value, bytes.baseAddress, bytes.count)
            }
            if amount < 0 {
                if errno == EINTR { continue }
                return nil
            }
            if amount == 0 { break }
            data.append(contentsOf: buffer.prefix(amount))
        }
        guard data.count <= maximumReceiptBytes, let receipt = CLILinkReceipt(document: data) else {
            return nil
        }
        return (receipt, Identity(information))
    }

    /// Writes the receipt exclusively and closes the descriptor exactly once, on every path. The
    /// caller keeps the returned identity so a failed attempt can remove only its own file.
    private static func writeReceipt(
        _ receipt: CLILinkReceipt,
        in root: OpenDirectory
    ) -> (written: Bool, identity: Identity?) {
        guard let data = receipt.document, data.count <= maximumReceiptBytes else {
            return (false, nil)
        }
        let descriptor = create(
            root.file,
            receiptName,
            O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW,
            mode_t(0o600)
        )
        guard descriptor >= 0 else { return (false, nil) }
        var information = stat()
        guard Darwin.fstat(descriptor, &information) == 0 else {
            _ = Darwin.close(descriptor)
            return (false, nil)
        }
        let identity = Identity(information)
        var written = data.withUnsafeBytes { bytes -> Bool in
            guard let base = bytes.baseAddress else { return data.isEmpty }
            var offset = 0
            while offset < bytes.count {
                let amount = Darwin.write(descriptor, base.advanced(by: offset), bytes.count - offset)
                if amount < 0 {
                    if errno == EINTR { continue }
                    return false
                }
                guard amount > 0 else { return false }
                offset += amount
            }
            return true
        }
        if written, Darwin.fsync(descriptor) != 0 { written = false }
        if Darwin.close(descriptor) != 0 { written = false }
        return (written, identity)
    }

    // MARK: Publication helpers

    private static func makeSymbolicLink(target: String, at directory: Int32, named name: String) -> Bool {
        target.withCString { targetPointer in
            name.withCString { namePointer in
                symlinkat(targetPointer, directory, namePointer) == 0
            }
        }
    }

    /// `linkat` without `AT_SYMLINK_FOLLOW`: the symlink inode itself is published, exclusively.
    private static func publishSymlink(from witness: Int32, to destination: Int32) -> Bool {
        executableName.withCString { namePointer in
            linkat(witness, namePointer, destination, namePointer, 0) == 0
        }
    }

    private static func renameExclusively(
        from directory: Int32,
        name: String,
        to destination: Int32,
        newName: String
    ) -> Bool {
        name.withCString { namePointer in
            newName.withCString { newPointer in
                renameatx_np(directory, namePointer, destination, newPointer, UInt32(RENAME_EXCL)) == 0
            }
        }
    }

    private static func removeEntry(_ directory: Int32, _ name: String) -> Bool {
        name.withCString { unlinkat(directory, $0, 0) == 0 }
    }

    /// `openat` with an explicit creation mode; the mode is ignored unless the flags create.
    private static func create(_ directory: Int32, _ name: String, _ flags: Int32, _ mode: mode_t) -> Int32 {
        name.withCString { Darwin.openat(directory, $0, flags, mode) }
    }

    // MARK: Private location

    /// The verified app-private location, or the actionable reason it cannot be used.
    private enum LocationResult {
        case opened(PrivateLocation)
        case refused(CLILinkProblem)
    }

    private struct PrivateLocation {
        /// The opened app-specific leaf, when it already exists.
        let support: OpenDirectory?
        /// The volume of the location, measured without creating anything.
        let device: UInt64
        /// The physical path of the leaf, existing or not.
        let path: String
    }

    private func resolvePrivateLocation(
        createLeaf: Bool
    ) -> LocationResult {
        guard let components = Self.pathComponents(supportDirectory.path), !components.isEmpty else {
            return .refused(.invalidProof(Self.uncleanLocationMessage))
        }
        let walked: SecureWalk
        switch Self.secureWalk(components) {
        case .refused(let problem):
            return .refused(problem)
        case .walked(let result):
            walked = result
        }
        if walked.missing.isEmpty {
            // The app-specific leaf is where every proof object lives, so it must belong to this
            // user and must not be writable by anyone else.
            guard let information = Self.status(walked.directory.file),
                  Self.isSecuredDirectory(information)
            else {
                return .refused(.invalidProof(Self.unsecuredLocationMessage))
            }
            return .opened(PrivateLocation(
                support: walked.directory,
                device: walked.directory.identity.device,
                path: walked.directory.path
            ))
        }
        if !createLeaf {
            return .opened(PrivateLocation(
                support: nil,
                device: walked.directory.identity.device,
                path: Self.compose(
                    walked.directory.path,
                    walked.missing.joined(separator: "/")
                )
            ))
        }
        guard walked.missing.count == 1 else {
            return .refused(.ioFailure(
                "A parent of the app's Application Support location is missing, and this service never creates intermediate directories. Nothing was changed."
            ))
        }
        let name = walked.missing[0]
        guard Self.makePrivateDirectory(in: walked.directory, named: name),
              case .opened(let created) = Self.openChildDirectory(in: walked.directory, named: name),
              let information = Self.status(created.file),
              Self.isPrivateDirectory(information)
        else {
            return .refused(.ioFailure(
                "The app's Application Support location could not be created privately. Nothing was changed."
            ))
        }
        return .opened(PrivateLocation(
            support: created,
            device: created.identity.device,
            path: created.path
        ))
    }

    /// Reopens the private chain by name after the validation boundary, so a directory renamed or
    /// replaced in between is refused instead of published through.
    private static func reopenProofChain(
        in support: OpenDirectory,
        proofRoot: OpenDirectory,
        witnessDirectory: OpenDirectory
    ) -> (proofRoot: OpenDirectory, witnessDirectory: OpenDirectory)? {
        guard case .opened(let reopenedRoot) = openChildDirectory(
                  in: support,
                  named: proofDirectoryName
              ),
              reopenedRoot.identity == proofRoot.identity,
              let rootInformation = status(reopenedRoot.file),
              isPrivateDirectory(rootInformation),
              case .opened(let reopenedWitness) = openChildDirectory(
                  in: reopenedRoot,
                  named: witnessDirectoryName
              ),
              reopenedWitness.identity == witnessDirectory.identity,
              let witnessInformation = status(reopenedWitness.file),
              isPrivateDirectory(witnessInformation)
        else {
            return nil
        }
        return (reopenedRoot, reopenedWitness)
    }

    private static func openProofDirectory(for location: PrivateLocation) -> DirectoryOpen {
        guard let support = location.support else { return .missing }
        return openChildDirectory(in: support, named: Self.proofDirectoryName)
    }

    private static func openOrCreatePrivateDirectory(
        in parent: OpenDirectory,
        named name: String
    ) -> DirectoryOpen {
        switch openChildDirectory(in: parent, named: name) {
        case .opened(let directory):
            guard let information = status(directory.file), isPrivateDirectory(information) else {
                return .redirected
            }
            return .opened(directory)
        case .missing:
            guard makePrivateDirectory(in: parent, named: name),
                  case .opened(let created) = openChildDirectory(in: parent, named: name),
                  let information = status(created.file),
                  isPrivateDirectory(information)
            else {
                return .failed(EEXIST)
            }
            return .opened(created)
        case .redirected:
            return .redirected
        case .failed(let code):
            return .failed(code)
        }
    }

    private static func makePrivateDirectory(in parent: OpenDirectory, named name: String) -> Bool {
        name.withCString { mkdirat(parent.file, $0, mode_t(0o700)) == 0 || errno == EEXIST }
    }

    // MARK: Locking

    private enum LockAdmission {
        case acquired(Descriptor)
        case busy
        case unsafe
        case failed(Int32)
    }

    /// A private lock file is created exclusively — or opened when another instance already created
    /// it — without following a link, checked for the right type and ownership, then admitted with a
    /// bounded, non-blocking `flock`. Creation is exclusive because a non-exclusive `O_CREAT`
    /// together with `O_NOFOLLOW` can report a spurious ENOENT on this filesystem when two
    /// instances create the same name at the same moment.
    private static func acquireLock(root: OpenDirectory) -> LockAdmission {
        var descriptor = create(
            root.file,
            lockName,
            O_RDWR | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW,
            mode_t(0o600)
        )
        if descriptor < 0 {
            let code = errno
            guard code == EEXIST else {
                return code == ELOOP || code == ENOTDIR || code == EISDIR ? .unsafe : .failed(code)
            }
            descriptor = create(root.file, lockName, O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0)
        }
        guard descriptor >= 0 else {
            let code = errno
            return code == ELOOP || code == ENOTDIR || code == EISDIR ? .unsafe : .failed(code)
        }
        guard let handle = Descriptor(descriptor) else { return .failed(EBADF) }
        var information = stat()
        guard Darwin.fstat(handle.value, &information) == 0,
              isRegular(information),
              information.st_uid == geteuid(),
              information.st_mode & mode_t(S_IWGRP | S_IWOTH) == 0,
              information.st_nlink == 1
        else {
            return .unsafe
        }
        let deadline = DispatchTime.now().uptimeNanoseconds + lockDeadline
        while true {
            if flock(handle.value, LOCK_EX | LOCK_NB) == 0 {
                return .acquired(handle)
            }
            let code = errno
            guard code == EWOULDBLOCK || code == EINTR else { return .failed(code) }
            if DispatchTime.now().uptimeNanoseconds >= deadline { return .busy }
            usleep(lockPollInterval)
        }
    }

    private static func releaseLock(_ lock: Descriptor) {
        _ = flock(lock.value, LOCK_UN)
    }

    // MARK: Filesystem primitives

    private static func openPhysicalDirectory(_ path: String) -> PhysicalOpen {
        // The kernel resolves the spelling: `//`, `/.`, `/../`, a trailing slash and a symlinked
        // parent all mean exactly what they mean to a shell, and the reported path is physical.
        let descriptor = path.withCString { Darwin.open($0, O_RDONLY | O_CLOEXEC | O_DIRECTORY) }
        guard descriptor >= 0 else { return .failed(errno) }
        guard let handle = Descriptor(descriptor) else { return .failed(EBADF) }
        guard let information = status(handle.value),
              isDirectory(information),
              let physical = physicalPath(handle.value)
        else {
            return .failed(ENOTDIR)
        }
        return .opened(OpenDirectory(
            descriptor: handle,
            identity: Identity(information),
            path: physical
        ))
    }

    /// Opens `name` inside `parent` without following a symbolic link, and derives the child's
    /// physical path from the verified parent: a redirect is reported, never followed.
    private static func openChildDirectory(in parent: OpenDirectory, named name: String) -> DirectoryOpen {
        let descriptor = create(
            parent.file,
            name,
            O_RDONLY | O_CLOEXEC | O_DIRECTORY | O_NOFOLLOW,
            0
        )
        guard descriptor >= 0 else {
            let code = errno
            if code == ENOENT { return .missing }
            if code == ELOOP || code == ENOTDIR { return .redirected }
            return .failed(code)
        }
        guard let handle = Descriptor(descriptor) else { return .failed(EBADF) }
        guard let information = status(handle.value), isDirectory(information) else {
            return .redirected
        }
        return .opened(OpenDirectory(
            descriptor: handle,
            identity: Identity(information),
            path: compose(parent.path, name)
        ))
    }

    /// The complete chain from a directory up to the root, by identity, so no path spelling can
    /// disguise a relationship and no depth can hide one. `nil` means the chain could not be walked:
    /// a partial chain is never returned, because a partial answer would be treated as safe.
    private static func identityChain(of directory: OpenDirectory) -> [Identity]? {
        var chain: [Identity] = [directory.identity]
        var current = directory
        for _ in 0..<maximumAncestorDepth {
            let parentDescriptor = create(
                current.file,
                "..",
                O_RDONLY | O_CLOEXEC | O_DIRECTORY,
                0
            )
            guard parentDescriptor >= 0, let handle = Descriptor(parentDescriptor),
                  let information = status(handle.value), isDirectory(information)
            else {
                return nil
            }
            let identity = Identity(information)
            if identity == current.identity { return chain }
            chain.append(identity)
            current = OpenDirectory(descriptor: handle, identity: identity, path: current.path)
        }
        return nil
    }

    private static func status(_ descriptor: Int32) -> stat? {
        var information = stat()
        return Darwin.fstat(descriptor, &information) == 0 ? information : nil
    }

    private static func statAt(_ directory: Int32, _ name: String, follow: Bool) -> stat? {
        var information = stat()
        let result = name.withCString {
            fstatat(directory, $0, &information, follow ? 0 : AT_SYMLINK_NOFOLLOW)
        }
        return result == 0 ? information : nil
    }

    private static func statPath(_ path: String, follow: Bool) -> stat? {
        var information = stat()
        let result = path.withCString {
            fstatat(AT_FDCWD, $0, &information, follow ? 0 : AT_SYMLINK_NOFOLLOW)
        }
        return result == 0 ? information : nil
    }

    private static func readLink(at directory: Int32, name: String) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX) + 1)
        let amount = name.withCString { readlinkat(directory, $0, &buffer, buffer.count - 1) }
        guard amount > 0, amount < buffer.count else { return nil }
        return String(decoding: buffer[0..<amount].map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    private static func physicalPath(_ descriptor: Int32) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        let result = buffer.withUnsafeMutableBufferPointer { bytes -> Int32 in
            guard let base = bytes.baseAddress else { return -1 }
            return fcntl(descriptor, F_GETPATH, base)
        }
        guard result != -1 else { return nil }
        return String(
            decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) },
            as: UTF8.self
        )
    }

    private static func canSearchAndWrite(_ descriptor: Int32) -> Bool {
        faccessat(descriptor, ".", W_OK | X_OK, 0) == 0
    }

    /// A directory this service may publish into: owned by this user, readable, writable and
    /// searchable by this user, and writable by nobody else. Shared by destination selection and by
    /// the recheck immediately before publication.
    private static func isEligibleDestination(_ information: stat, at descriptor: Int32) -> Bool {
        isDirectory(information)
            && information.st_uid == geteuid()
            && information.st_mode & mode_t(S_IWGRP | S_IWOTH) == 0
            && information.st_mode & mode_t(S_IWUSR) != 0
            && information.st_mode & mode_t(S_IXUSR) != 0
            && canSearchAndWrite(descriptor)
    }

    // MARK: Walking without following links

    /// The only symbolic links this service may cross, and the real directory each one stands for.
    private static let systemAliases: [String: String] = [
        "/tmp": "/private/tmp",
        "/var": "/private/var",
    ]

    /// A trusted path opened from the root, one component at a time, with whatever is still missing.
    private struct SecureWalk {
        /// The deepest directory that exists and was opened without crossing a link.
        let directory: OpenDirectory
        /// The components below it that do not exist.
        let missing: [String]
    }

    private enum SecureWalkResult {
        case walked(SecureWalk)
        case refused(CLILinkProblem)
    }

    /// Walks `components` from the filesystem root, one name at a time, with `O_NOFOLLOW`. A
    /// user-created symbolic link in any ancestor is a redirect and is refused; only the verified
    /// `/tmp` and `/var` aliases are crossed, and the walk continues inside their real directories. A
    /// missing component ends the existing prefix and returns it with the rest of the spelling.
    private static func secureWalk(_ components: [String]) -> SecureWalkResult {
        guard case .opened(let root) = openPhysicalDirectory("/") else {
            return .refused(.ioFailure(
                "The filesystem root could not be opened, so the app's private location cannot be verified. Nothing was changed."
            ))
        }
        var current = root
        for (index, name) in components.enumerated() {
            switch openChildDirectory(in: current, named: name) {
            case .opened(let child):
                current = child
            case .redirected:
                guard let information = statAt(current.file, name, follow: false),
                      isSymbolicLink(information)
                else {
                    return .refused(.ioFailure(
                        "\(compose(current.path, name)) is not a directory. Nothing was changed."
                    ))
                }
                guard let alias = systemAliasTarget(parent: current.path, name: name),
                      case .opened(let aliased) = openPhysicalDirectory(alias)
                else {
                    return .refused(.invalidProof(redirectedLocationMessage))
                }
                current = aliased
            case .missing:
                return .walked(SecureWalk(
                    directory: current,
                    missing: Array(components[index...])
                ))
            case .failed(let code):
                return .refused(.ioFailure(
                    "\(compose(current.path, name)) could not be opened (\(describe(code))), so the app's private location cannot be verified. Nothing was changed."
                ))
            }
        }
        return .walked(SecureWalk(directory: current, missing: []))
    }

    /// The real directory a verified system alias stands for, or `nil` when this name is not one of
    /// them or its link does not point where the system alias must point. A user-created link to the
    /// same directory is not accepted: only the exact system pair is.
    private static func systemAliasTarget(parent: String, name: String) -> String? {
        let spelling = compose(parent, name)
        guard let expected = systemAliases[spelling], let target = readLinkPath(spelling) else {
            return nil
        }
        let resolved = target.hasPrefix("/") ? target : compose(parent, target)
        return canonicalAbsolutePath(resolved) == expected ? expected : nil
    }

    private static func isDirectory(_ information: stat) -> Bool {
        information.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR)
    }

    private static func isRegular(_ information: stat) -> Bool {
        information.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG)
    }

    private static func isSymbolicLink(_ information: stat) -> Bool {
        information.st_mode & mode_t(S_IFMT) == mode_t(S_IFLNK)
    }

    private static func isExecutable(_ information: stat) -> Bool {
        information.st_mode & mode_t(S_IXUSR | S_IXGRP | S_IXOTH) != 0
    }

    /// Executable for this user, not merely carrying an execute bit: an owner-mode `0655` file has
    /// group and other execute bits but this user cannot execute it.
    private static func isEffectiveExecutable(_ information: stat, at path: String) -> Bool {
        isExecutable(information) && path.withCString { access($0, X_OK) == 0 }
    }

    /// A directory this user owns that nobody else can write to. Less than full privacy: the app
    /// support leaf is a normal Application Support directory, but it must never be shared.
    private static func isSecuredDirectory(_ information: stat) -> Bool {
        isDirectory(information)
            && information.st_uid == geteuid()
            && information.st_mode & mode_t(S_IWGRP | S_IWOTH) == 0
    }

    /// A private directory or file: owned by this user and inaccessible to group and other.
    private static func isPrivateDirectory(_ information: stat) -> Bool {
        isDirectory(information)
            && information.st_uid == geteuid()
            && information.st_mode & mode_t(0o077) == 0
    }

    // MARK: Paths

    private static func pathComponents(_ path: String) -> [String]? {
        guard path.hasPrefix("/") else { return nil }
        let components = path.dropFirst().split(separator: "/", omittingEmptySubsequences: false)
        guard !components.isEmpty else { return nil }
        var result: [String] = []
        result.reserveCapacity(components.count)
        for component in components {
            guard !component.isEmpty, component != ".", component != ".." else { return nil }
            for byte in component.utf8 where byte < 0x20 || byte == 0x7f { return nil }
            result.append(String(component))
        }
        return result
    }

    /// A clean absolute spelling: no empty, `.` or `..` component and no control characters.
    /// Symlinks are never resolved here, and `..` is never folded across one.
    static func canonicalAbsolutePath(_ path: String) -> String? {
        guard let components = pathComponents(path) else { return nil }
        return "/" + components.joined(separator: "/")
    }

    /// Components of a directory that may be used as a destination. Repeated slashes are harmless;
    /// a control character, `.` or `..` is refused because an alias can hide behind it.
    private static func destinationComponents(_ path: String) -> [String]? {
        guard path.hasPrefix("/") else { return nil }
        var result: [String] = []
        for component in path.dropFirst().split(separator: "/", omittingEmptySubsequences: true) {
            for byte in component.utf8 where byte < 0x20 || byte == 0x7f { return nil }
            guard component != ".", component != ".." else { return nil }
            result.append(String(component))
        }
        return result
    }

    /// The kernel's physical spelling of a path that may not exist yet. Existing symbolic links are
    /// followed exactly as the kernel would follow them, because a link that is dangling now can
    /// point straight at a directory this app is about to create; `.` and `..` are folded only where
    /// no link is crossed, and `..` is never folded through one. Nothing is created. `nil` means the
    /// path cannot be decided, and the caller fails closed.
    private static func physicalSpelling(
        ofPath path: String,
        depth: Int = 0,
        allowingControlCharacters: Bool = false
    ) -> String? {
        guard depth < maximumLinkDepth,
              let components = rawComponents(path, allowingControlCharacters: allowingControlCharacters)
        else { return nil }
        var current = "/"
        for (index, component) in components.enumerated() {
            if component == "." { continue }
            if component == ".." {
                current = parentOf(current)
                continue
            }
            let candidate = compose(current, component)
            guard let information = statPath(candidate, follow: false) else {
                let code = errno
                guard code == ENOENT || code == ENOTDIR else { return nil }
                // Nothing below a missing component exists, so the rest folds lexically: no link can
                // be crossed below it.
                var tail = current
                for rest in components[index...] {
                    if rest == "." { continue }
                    tail = rest == ".." ? parentOf(tail) : compose(tail, rest)
                }
                return tail
            }
            guard isSymbolicLink(information) else {
                current = candidate
                continue
            }
            guard let target = readLinkPath(candidate) else { return nil }
            let resolved = target.hasPrefix("/") ? target : compose(current, target)
            guard let head = rawComponents(
                resolved,
                allowingControlCharacters: allowingControlCharacters
            ) else { return nil }
            let rest = components[(index + 1)...]
            return physicalSpelling(
                ofPath: absolutePath(head + rest),
                depth: depth + 1,
                allowingControlCharacters: allowingControlCharacters
            )
        }
        return current
    }

    /// Raw components of an absolute path: `.`, `..` and repeated separators are kept, because the
    /// kernel, not this service, interprets them. A control character makes a spelling undecidable
    /// for a destination, where it can hide a redirect; the private-storage overlap check opts in to
    /// reading it, because refusing to look at a dangling link there would let it land unobserved.
    private static func rawComponents(
        _ path: String,
        allowingControlCharacters: Bool = false
    ) -> [String]? {
        guard path.hasPrefix("/") else { return nil }
        let parts = path.dropFirst().split(separator: "/", omittingEmptySubsequences: true)
        if !allowingControlCharacters {
            for part in parts {
                for byte in part.utf8 where byte < 0x20 || byte == 0x7f { return nil }
            }
        }
        return parts.map(String.init)
    }

    private static func parentOf(_ spelling: String) -> String {
        guard spelling != "/", let index = spelling.lastIndex(of: "/") else { return "/" }
        return index == spelling.startIndex ? "/" : String(spelling[..<index])
    }

    private static func readLinkPath(_ path: String) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX) + 1)
        let amount = path.withCString { readlink($0, &buffer, buffer.count - 1) }
        guard amount > 0, amount < buffer.count else { return nil }
        return String(decoding: buffer[0..<amount].map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    private static func absolutePath(_ components: [String]) -> String {
        components.isEmpty ? "/" : "/" + components.joined(separator: "/")
    }

    private static func compose(_ directory: String, _ name: String) -> String {
        directory == "/" ? "/" + name : directory + "/" + name
    }

    private static func linkPath(in directory: String) -> String {
        compose(directory, executableName)
    }

    /// True when `path` is `directory` itself or is nested beneath it. Used only as a conservative
    /// string fallback; every security decision uses descriptor identity.
    private static func isInside(_ path: String, directory: String) -> Bool {
        let base = directory.hasSuffix("/") && directory.count > 1
            ? String(directory.dropLast())
            : directory
        return path == base || path.hasPrefix(base == "/" ? "/" : base + "/")
    }

    /// True when the recorded destination is one of the captured PATH entries. The comparison is on
    /// the opened directory's device and inode, so a trailing slash, a trailing dot, a final alias or
    /// a case variant of the same directory is the same entry, and a replaced one is not.
    private static func isOnPath(_ directory: String, environment: ShellEnvironment) -> Bool {
        guard case .opened(let installed) = openPhysicalDirectory(directory) else { return false }
        return environment.pathEntries.contains { entry in
            guard case .opened(let candidate) = openPhysicalDirectory(entry) else { return false }
            return candidate.identity == installed.identity
        }
    }

    private static func describe(_ code: Int32) -> String {
        String(cString: strerror(code))
    }

    private static let proofNotPrivateMessage =
        "The app's private link directory is not a private directory owned by this user, so no link can be trusted. Nothing was changed."

    private static let uncleanLocationMessage =
        "The app's Application Support location is not a clean absolute path, so no link can be trusted. Nothing was changed."

    private static let redirectedLocationMessage =
        "The app's Application Support location is reached through a symbolic link, so the recorded ownership cannot be trusted. Nothing was changed."

    private static let privateChainChanged = CLILinkProblem.ioFailure(
        "The app's private link location or its ownership record changed in the moment before the link was created, so nothing was linked. Review the link again."
    )

    private static let unsecuredLocationMessage =
        "The app's Application Support location is not owned by this user, or other users can write to it, so link ownership cannot be protected. Nothing was changed."

    /// A hard bound on the ancestry walk: deep enough for any real path, and exceeding it fails
    /// closed instead of producing a partial answer.
    private static let maximumAncestorDepth = 4096

    /// A bound on how many symbolic links one path spelling may cross while it is being decided.
    private static let maximumLinkDepth = 32

    // MARK: Writing off the caller's executor

    private func perform<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { (continuation: CheckedContinuation<T, Never>) in
            ioQueue.async { continuation.resume(returning: work()) }
        }
    }
}

// MARK: - Private support types

private final class Descriptor {
    let value: Int32
    init?(_ value: Int32) {
        guard value >= 0 else { return nil }
        self.value = value
    }
    deinit { _ = Darwin.close(value) }
}

/// The identity of a filesystem object: no path spelling can forge or disguise it.
private struct Identity: Hashable {
    let device: UInt64
    let inode: UInt64

    init(_ information: stat) {
        self.device = UInt64(UInt32(bitPattern: information.st_dev))
        self.inode = UInt64(information.st_ino)
    }

    init(device: UInt64, inode: UInt64) {
        self.device = device
        self.inode = inode
    }
}

/// A directory held open by descriptor, with the kernel's physical path. Everything beneath it is
/// opened relative to this descriptor, never by re-walking a path.
private struct OpenDirectory {
    let descriptor: Descriptor
    let identity: Identity
    let path: String

    var file: Int32 { descriptor.value }
}

/// An opened directory, or the kernel's error code when the path is not an existing directory.
private enum PhysicalOpen {
    case opened(OpenDirectory)
    case failed(Int32)
}

private enum DirectoryOpen {
    case opened(OpenDirectory)
    case missing
    /// A symbolic link or a non-directory occupies the name.
    case redirected
    case failed(Int32)
}

/// The bounded, versioned receipt: only the metadata needed to prove ownership, never an
/// environment, a session value or anything display-related.
struct CLILinkReceipt: Equatable {
    let version: Int
    let linkPath: String
    let destinationPath: String
    let destinationDevice: UInt64
    let destinationInode: UInt64
    let targetPath: String
    let witnessDevice: UInt64
    let witnessInode: UInt64
}

private struct CLILinkReceiptWire: Codable {
    let version: Int
    let linkPath: String
    let destinationPath: String
    let destinationDevice: UInt64
    let destinationInode: UInt64
    let targetPath: String
    let witnessDevice: UInt64
    let witnessInode: UInt64
}

extension CLILinkReceipt {

    static let allowedKeys: Set<String> = [
        "version",
        "linkPath",
        "destinationPath",
        "destinationDevice",
        "destinationInode",
        "targetPath",
        "witnessDevice",
        "witnessInode",
    ]

    var removalPreview: CLILinkRemovalPreview {
        CLILinkRemovalPreview(
            linkPath: linkPath,
            destinationPath: destinationPath,
            destinationDevice: destinationDevice,
            destinationInode: destinationInode,
            targetPath: targetPath,
            witnessDevice: witnessDevice,
            witnessInode: witnessInode
        )
    }

    func matches(_ preview: CLILinkRemovalPreview) -> Bool {
        linkPath == preview.linkPath
            && destinationPath == preview.destinationPath
            && destinationDevice == preview.destinationDevice
            && destinationInode == preview.destinationInode
            && targetPath == preview.targetPath
            && witnessDevice == preview.witnessDevice
            && witnessInode == preview.witnessInode
    }

    var document: Data? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(CLILinkReceiptWire(
            version: version,
            linkPath: linkPath,
            destinationPath: destinationPath,
            destinationDevice: destinationDevice,
            destinationInode: destinationInode,
            targetPath: targetPath,
            witnessDevice: witnessDevice,
            witnessInode: witnessInode
        )) else {
            return nil
        }
        return data.count <= CLILinkService.maximumReceiptBytes ? data : nil
    }

    /// Strict, bounded decoding. Every field is validated, so a truncated, oversized, reordered or
    /// hand-edited receipt is refused rather than trusted.
    init?(document: Data) {
        guard let object = try? JSONSerialization.jsonObject(with: document),
              let dictionary = object as? [String: Any],
              Set(dictionary.keys) == Self.allowedKeys,
              let wire = try? JSONDecoder().decode(CLILinkReceiptWire.self, from: document),
              wire.version == CLILinkService.receiptVersion,
              wire.destinationInode != 0,
              wire.witnessInode != 0,
              let destination = CLILinkService.canonicalAbsolutePath(wire.destinationPath),
              let target = CLILinkService.canonicalAbsolutePath(wire.targetPath),
              wire.destinationPath == destination,
              wire.targetPath == target,
              wire.linkPath == destination + "/" + CLILinkService.executableName
        else {
            return nil
        }
        self.init(
            version: wire.version,
            linkPath: wire.linkPath,
            destinationPath: destination,
            destinationDevice: wire.destinationDevice,
            destinationInode: wire.destinationInode,
            targetPath: target,
            witnessDevice: wire.witnessDevice,
            witnessInode: wire.witnessInode
        )
    }
}
