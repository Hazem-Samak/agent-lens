// CLILinkSettingsTests — M17 §C. Disposable fixture roots only; no real PATH, no real destination,
// no login shell, no installation and no personal state.
//
// The section's state is exercised against REAL filesystem transitions — a link created, a
// destination renamed and recreated, a public link replaced, an app bundle moved, a private witness
// directory made read-only — and against the delivered `CLILinkService`, never a fake of it. A
// refusal is proven by comparing a full snapshot of the fixture tree (kind, inode, link count,
// content digest) before and after, so nothing is silently created, repaired or deleted.

import Darwin
import Foundation
import Testing
@testable import AgentLensCore
@testable import AgentLensAppSupport

// MARK: - Fixtures

private struct Sandbox {
    let root: URL
    let support: URL
    let cli: URL
    let firstBin: URL
    let secondBin: URL

    var appBundle: URL { root.appendingPathComponent("Agent Lens.app", isDirectory: true) }
    var proofDirectory: URL { support.appendingPathComponent("CLILink", isDirectory: true) }
    var witnessDirectory: URL { proofDirectory.appendingPathComponent("witness", isDirectory: true) }
    var witness: URL { witnessDirectory.appendingPathComponent("agent-lens") }
    var receipt: URL { proofDirectory.appendingPathComponent("receipt-v1.json") }
    func link(in directory: URL) -> URL { directory.appendingPathComponent("agent-lens") }
}

@discardableResult
private func makeDirectory(_ url: URL, mode: Int = 0o755) throws -> URL {
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: url.path)
    return url
}

@discardableResult
private func makeFile(_ url: URL, bytes: String = "sentinel-bytes\n", mode: Int = 0o644) throws -> URL {
    try FileManager.default.createDirectory(
        at: url.deletingLastPathComponent(),
        withIntermediateDirectories: true
    )
    try Data(bytes.utf8).write(to: url)
    try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: url.path)
    return url
}

private func physicalURL(_ url: URL) -> URL {
    var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
    guard url.path.withCString({ realpath($0, &buffer) }) != nil else { return url }
    let length = buffer.firstIndex(of: 0) ?? buffer.count
    let path = String(decoding: buffer[..<length].map { UInt8(bitPattern: $0) }, as: UTF8.self)
    return URL(fileURLWithPath: path, isDirectory: true)
}

/// `FileManager.temporaryDirectory` ignores `TMPDIR` on macOS, so the run's own private root wins.
private func fixtureRootDirectory() -> URL {
    if let override = ProcessInfo.processInfo.environment["TMPDIR"],
       override.hasPrefix("/"),
       override.count > 1
    {
        return physicalURL(URL(fileURLWithPath: override, isDirectory: true))
    }
    return physicalURL(FileManager.default.temporaryDirectory)
}

private func makeSandbox(_ label: String, createSupportLeaf: Bool = true) throws -> Sandbox {
    let root = fixtureRootDirectory()
        .appendingPathComponent("CLILinkSettingsTests", isDirectory: true)
        .appendingPathComponent("\(label)-\(UUID().uuidString)", isDirectory: true)
    try makeDirectory(root)
    let sandbox = Sandbox(
        root: root,
        support: root.appendingPathComponent("Application Support/Agent Lens", isDirectory: true),
        cli: root.appendingPathComponent("Agent Lens.app/Contents/MacOS/agent-lens", isDirectory: false),
        firstBin: root.appendingPathComponent("first bin", isDirectory: true),
        secondBin: root.appendingPathComponent("second bin", isDirectory: true)
    )
    try makeDirectory(root.appendingPathComponent("Application Support", isDirectory: true))
    if createSupportLeaf {
        try makeDirectory(sandbox.support)
    }
    try makeDirectory(sandbox.firstBin)
    try makeDirectory(sandbox.secondBin)
    try makeFile(sandbox.cli, bytes: "#!/bin/sh\nexit 0\n", mode: 0o755)
    return sandbox
}

private func makeEnvironment(_ entries: [String], degraded: Bool = false) -> ShellEnvironment {
    let joined = entries.joined(separator: ":")
    return ShellEnvironment(
        shellPath: "/bin/zsh",
        pathEntries: entries,
        pathJoined: joined,
        raw: ["PATH": joined],
        isDegraded: degraded
    )
}

/// The app session's one environment source, faked so no test launches a login shell. It records
/// how often the session is resolved and how often a fresh capture is taken, which is what proves
/// the section reuses the shared session instead of resolving its own.
private final class EnvironmentProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var current: ShellEnvironment
    private var next: ShellEnvironment?
    private var resolveCalls = 0
    private var captureCalls = 0

    init(_ environment: ShellEnvironment) {
        self.current = environment
    }

    var source: SessionEnvironmentSource {
        SessionEnvironmentSource(
            resolve: { [self] in
                locked {
                    resolveCalls += 1
                    return current
                }
            },
            loginShellPath: { "/bin/zsh" },
            capture: { [self] _ in
                locked { captureCalls += 1 }
                return ShellEnvironmentResolver.CaptureOutcome(dump: nil, timedOut: false)
            },
            build: { [self] _, _ in
                locked {
                    let fresh = next ?? current
                    current = fresh
                    next = nil
                    return fresh
                }
            }
        )
    }

    /// The environment a subsequent explicit rescan produces.
    func scheduleRescan(_ environment: ShellEnvironment) {
        locked { next = environment }
    }

    var resolveCount: Int { locked { resolveCalls } }
    var captureCount: Int { locked { captureCalls } }

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }
}

/// The shared pipeline's admission as the app supplies it: closed while another action is busy.
private final class AdmissionGate: @unchecked Sendable {
    private let lock = NSLock()
    private var open: Bool

    init(open: Bool) {
        self.open = open
    }

    var isOpen: Bool {
        lock.lock()
        defer { lock.unlock() }
        return open
    }

    func setOpen(_ value: Bool) {
        lock.lock()
        defer { lock.unlock() }
        open = value
    }
}

private func status(_ url: URL, follow: Bool) -> stat? {
    var information = stat()
    let result = url.path.withCString {
        fstatat(AT_FDCWD, $0, &information, follow ? 0 : AT_SYMLINK_NOFOLLOW)
    }
    return result == 0 ? information : nil
}

private func linkTarget(_ url: URL) -> String? {
    try? FileManager.default.destinationOfSymbolicLink(atPath: url.path)
}

private func exists(_ url: URL) -> Bool {
    status(url, follow: false) != nil
}

private func contentDigest(_ url: URL) -> String {
    guard let data = try? Data(contentsOf: url) else { return "unreadable" }
    var hash: UInt64 = 0xcbf2_9ce4_8422_2325
    for byte in data {
        hash ^= UInt64(byte)
        hash = hash &* 0x0000_0100_0000_01b3
    }
    return String(hash, radix: 16)
}

/// Every entry below `root` with its kind, identity, link count and content. Any write changes it.
private func snapshot(_ root: URL) -> [String] {
    var lines: [String] = []
    func walk(_ url: URL) {
        guard let information = status(url, follow: false) else {
            lines.append("\(url.path)|unstattable")
            return
        }
        let kind: String
        switch information.st_mode & mode_t(S_IFMT) {
        case mode_t(S_IFLNK):
            kind = "link->\(linkTarget(url) ?? "?")"
        case mode_t(S_IFDIR):
            kind = "dir:\(information.st_mode & 0o777)"
        case mode_t(S_IFREG):
            kind = "file:\(information.st_size):\(contentDigest(url))"
        default:
            kind = "other"
        }
        lines.append("\(url.path)|\(kind)|ino=\(information.st_ino)|nlink=\(information.st_nlink)")
        guard kind.hasPrefix("dir"),
              let children = try? FileManager.default.contentsOfDirectory(atPath: url.path)
        else {
            return
        }
        for child in children.sorted() {
            walk(url.appendingPathComponent(child))
        }
    }
    walk(root)
    return lines.sorted()
}

/// One section over a disposable fixture root, wired exactly as the app wires it.
private struct Section {
    let sandbox: Sandbox
    let probe: EnvironmentProbe
    let provider: SessionEnvironmentProvider
    let model: CLILinkSettingsModel

    @MainActor
    init(_ label: String, createSupportLeaf: Bool = true, entries: [String]? = nil) throws {
        let sandbox = try makeSandbox(label, createSupportLeaf: createSupportLeaf)
        let probe = EnvironmentProbe(makeEnvironment(entries ?? [sandbox.firstBin.path]))
        let provider = SessionEnvironmentProvider(source: probe.source)
        self.sandbox = sandbox
        self.probe = probe
        self.provider = provider
        self.model = CLILinkSettingsModel(
            environment: provider,
            service: CLILinkService(applicationSupportDirectory: sandbox.support),
            bundledCLIURL: sandbox.cli
        )
    }

    /// A second section over the same fixture — the app after a relaunch — with its own service
    /// instance, exactly like a new process.
    @MainActor
    func reopened(bundledCLIURL: URL? = nil) -> CLILinkSettingsModel {
        CLILinkSettingsModel(
            environment: provider,
            service: CLILinkService(applicationSupportDirectory: sandbox.support),
            bundledCLIURL: bundledCLIURL ?? sandbox.cli
        )
    }

    /// A section over the same support location with a service that runs the given test hook.
    @MainActor
    func withHooks(_ hooks: CLILinkTestHooks) -> CLILinkSettingsModel {
        CLILinkSettingsModel(
            environment: provider,
            service: CLILinkService(applicationSupportDirectory: sandbox.support, hooks: hooks),
            bundledCLIURL: sandbox.cli
        )
    }
}

@MainActor
private func requireInstalled(_ model: CLILinkSettingsModel) throws -> CLILinkInstalledLink {
    guard let link = model.status.installedLink else {
        Issue.record("expected an installed link, saw \(model.status)")
        throw SectionFailure()
    }
    return link
}

private struct SectionFailure: Error {}

/// Awaits one signal without blocking the main actor, bounded so a missing signal fails the test
/// instead of hanging the run.
private func signalled(_ stream: AsyncStream<Void>, within seconds: Double = 30) async -> Bool {
    await withTaskGroup(of: Bool.self) { group in
        group.addTask {
            var iterator = stream.makeAsyncIterator()
            return await iterator.next() != nil
        }
        group.addTask {
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            return false
        }
        let first = await group.next() ?? false
        group.cancelAll()
        return first
    }
}

// MARK: - Tests

@MainActor
@Test func inspectionIsReadOnlyAndShowsTheExactLink() async throws {
    let section = try Section("read-only", createSupportLeaf: false)
    let before = snapshot(section.sandbox.root)

    await section.model.inspect()

    #expect(section.model.hasInspected)
    #expect(!section.model.isInspecting)
    #expect(section.model.statusTitle == "Link not installed")
    let preview = try #require(section.model.status.installPreview)
    #expect(section.model.linkPath == preview.linkPath)
    #expect(section.model.targetPath == section.sandbox.cli.path)
    #expect(section.model.linkPath == section.sandbox.firstBin.appendingPathComponent("agent-lens").path)
    #expect(section.model.canInstall)
    #expect(!section.model.canRemove)
    // The path with a space is shown in full, never shortened by the model.
    #expect(try #require(section.model.linkPath).contains("first bin"))
    // Nothing was created: not the support leaf, not the proof tree, not the link.
    #expect(snapshot(section.sandbox.root) == before)
    #expect(!FileManager.default.fileExists(atPath: section.sandbox.support.path))
}

@MainActor
@Test func theSessionIsResolvedOnceAndReusedForInstall() async throws {
    let section = try Section("session")
    await section.model.inspect()
    await section.model.rescanDidSettle()
    #expect(section.probe.resolveCount == 1)
    #expect(section.probe.captureCount == 0)

    let preview = try #require(section.model.status.installPreview)
    await section.model.install(preview)

    let installed = try requireInstalled(section.model)
    #expect(installed.linkPath == preview.linkPath)
    #expect(installed.targetPath == preview.targetPath)
    #expect(installed.isOnPath)
    #expect(!installed.isDangling)
    #expect(section.model.message == "Link installed at \(preview.linkPath).")
    // The line says Agent Lens recorded the link, never that this copy owns it.
    #expect(section.model.statusDetail?.contains("Agent Lens recorded creating the link") == true)
    #expect(section.model.statusDetail?.contains("this copy") == false)
    #expect(section.model.statusDetail?.contains("Moving or deleting the app can break") == true)
    #expect(section.model.canRemove)
    #expect(!section.model.canInstall)
    // The installed link is exactly one symlink to the bundled command, and the proof exists.
    let link = section.sandbox.link(in: section.sandbox.firstBin)
    #expect(linkTarget(link) == section.sandbox.cli.path)
    #expect(FileManager.default.fileExists(atPath: section.sandbox.witness.path))
    #expect(FileManager.default.fileExists(atPath: section.sandbox.receipt.path))
    // Still the one session resolution: no second resolver, and the rescan never ran a capture.
    #expect(section.probe.resolveCount == 1)
    #expect(section.probe.captureCount == 0)
}

@MainActor
@Test func aRescanSettlesIntoTheFreshPathCapture() async throws {
    let section = try Section("rescan")
    await section.model.inspect()
    let firstPreview = try #require(section.model.status.installPreview)
    #expect(firstPreview.destinationPath == section.sandbox.firstBin.path)

    // The user changed PATH in their shell configuration and pressed Rescan.
    section.probe.scheduleRescan(makeEnvironment([section.sandbox.secondBin.path]))
    let fresh = await section.provider.rescanEnvironment()
    #expect(fresh.pathEntries == [section.sandbox.secondBin.path])
    await section.model.rescanDidSettle()

    let secondPreview = try #require(section.model.status.installPreview)
    #expect(secondPreview.destinationPath == section.sandbox.secondBin.path)
    #expect(secondPreview != firstPreview)
    #expect(section.probe.captureCount == 1)
    // The earlier row is a different destination, and the fresh one is the one installed.
    await section.model.install(secondPreview)
    let installed = try requireInstalled(section.model)
    #expect(installed.destinationPath == section.sandbox.secondBin.path)
    #expect(!FileManager.default.fileExists(atPath: section.sandbox.link(in: section.sandbox.firstBin).path))
}

@MainActor
@Test func aPressBoundToASupersededPreviewIsRefused() async throws {
    let section = try Section("stale-binding")
    await section.model.inspect()
    let shown = try #require(section.model.status.installPreview)

    section.probe.scheduleRescan(makeEnvironment([section.sandbox.secondBin.path]))
    _ = await section.provider.rescanEnvironment()
    await section.model.rescanDidSettle()
    let before = snapshot(section.sandbox.root)

    await section.model.install(shown)

    #expect(section.model.message == CLILinkSettingsModel.changedSinceShown)
    #expect(!FileManager.default.fileExists(atPath: section.sandbox.link(in: section.sandbox.firstBin).path))
    #expect(snapshot(section.sandbox.root) == before)
    // The current preview is still offered; nothing was installed by the refused press.
    #expect(section.model.status.installPreview?.destinationPath == section.sandbox.secondBin.path)
}

@MainActor
@Test func aShownPreviewIsRevalidatedAgainstTheFilesystem() async throws {
    let section = try Section("revalidate")
    await section.model.inspect()
    let shown = try #require(section.model.status.installPreview)

    // The destination directory is replaced under the same path before the press lands.
    let replacement = section.sandbox.root.appendingPathComponent("replaced bin", isDirectory: true)
    try FileManager.default.moveItem(at: section.sandbox.firstBin, to: replacement)
    try makeDirectory(section.sandbox.firstBin)

    await section.model.install(shown)

    // The section adds nothing to the service's own account: an ioFailure may report a link that
    // was published with its proof retained, so no blanket denial of creation is prefixed.
    let message = try #require(section.model.message)
    #expect(!message.isEmpty)
    #expect(!message.hasPrefix("The link was not installed"))
    #expect(!FileManager.default.fileExists(atPath: section.sandbox.link(in: section.sandbox.firstBin).path))
    // Inspection settled on the replacement directory, which is a different destination.
    let current = try #require(section.model.status.installPreview)
    #expect(current.destinationInode != shown.destinationInode)
}

@MainActor
@Test func aSecondActionIsRefusedWhileThePublicationIsBlocked() async throws {
    let section = try Section("busy-gate")
    // The last publication step is held only for the length of the assertions below, so the window
    // in which a second press must be refused is proven rather than hoped for.
    let (reached, reachedContinuation) = AsyncStream<Void>.makeStream()
    let release = DispatchSemaphore(value: 0)
    let model = section.withHooks(
        CLILinkTestHooks(beforePublication: { _ in
            reachedContinuation.yield()
            _ = release.wait(timeout: .now() + 30)
        })
    )
    await model.inspect()
    let preview = try #require(model.status.installPreview)

    let first = Task { await model.install(preview) }
    #expect(await signalled(reached))
    #expect(model.isWorking)
    #expect(!model.canInstall)
    #expect(!model.canRemove)
    let before = snapshot(section.sandbox.root)

    // The promise is enforced at action entry, not by the disabled control alone.
    await model.install(preview)
    #expect(model.message == CLILinkSettingsModel.inFlightMessage)
    #expect(model.isWorking)
    #expect(snapshot(section.sandbox.root) == before)

    // A settled refresh that arrives during the action is not dropped: the follow-up read uses the
    // newly captured PATH, so the link is settled as off-PATH rather than as the one it was
    // installed from.
    section.probe.scheduleRescan(makeEnvironment([section.sandbox.secondBin.path]))
    _ = await section.provider.rescanEnvironment()
    await model.rescanDidSettle()
    #expect(model.isWorking)
    #expect(section.probe.captureCount == 1)

    release.signal()
    await first.value

    #expect(!model.isWorking)
    let installed = try requireInstalled(model)
    #expect(installed.linkPath == preview.linkPath)
    #expect(!installed.isOnPath)
    #expect(!model.showsCommandExample)
    let link = section.sandbox.link(in: section.sandbox.firstBin)
    #expect(status(link, follow: false)?.st_nlink == 2)
    // The session is reused, never resolved again for the section's own reads.
    #expect(section.probe.resolveCount == 1)
}

@MainActor
@Test func aCollisionShowsEveryConflictingPathAndCreatesNothing() async throws {
    let section = try Section(
        "collision",
        entries: nil
    )
    // A colliding command in a LATER eligible entry of the same PATH: the first entry is still a
    // perfectly good destination, and it must never be used as a fallback.
    section.probe.scheduleRescan(
        makeEnvironment([section.sandbox.firstBin.path, section.sandbox.secondBin.path])
    )
    _ = await section.provider.rescanEnvironment()
    let occupied = section.sandbox.link(in: section.sandbox.secondBin)
    try makeFile(occupied, bytes: "#!/bin/sh\nexit 1\n", mode: 0o755)
    let before = snapshot(section.sandbox.root)

    await section.model.inspect()

    #expect(section.model.statusTitle == "agent-lens already exists")
    #expect(section.model.conflictingPaths == [occupied.path])
    #expect(section.model.statusDetail == "A command named agent-lens already exists on this PATH.")
    #expect(section.model.guidance.contains("Agent Lens will not overwrite, adopt or delete it."))
    #expect(!section.model.canInstall)
    #expect(section.model.linkPath == nil)
    // No fallback into the other eligible directory, and no write of any kind.
    #expect(snapshot(section.sandbox.root) == before)
}

@MainActor
@Test func degradedEnvironmentIsRefusedWithGuidance() async throws {
    let section = try Section("degraded")
    let degradedProbe = EnvironmentProbe(makeEnvironment([section.sandbox.firstBin.path], degraded: true))
    let model = CLILinkSettingsModel(
        environment: SessionEnvironmentProvider(source: degradedProbe.source),
        service: CLILinkService(applicationSupportDirectory: section.sandbox.support),
        bundledCLIURL: section.sandbox.cli
    )
    let before = snapshot(section.sandbox.root)

    await model.inspect()

    #expect(model.statusTitle == "Login shell not captured")
    #expect(model.status.problem?.isDegraded == true)
    #expect(model.guidance.contains {
        $0.contains("will not install a command while it cannot read the login shell's PATH")
    })
    #expect(!model.canInstall)
    #expect(snapshot(section.sandbox.root) == before)
}

@MainActor
@Test func aMissingBundledCommandIsRefusedWithRecovery() async throws {
    let section = try Section("missing-cli")
    let model = CLILinkSettingsModel(
        environment: section.provider,
        service: CLILinkService(applicationSupportDirectory: section.sandbox.support),
        bundledCLIURL: section.sandbox.root
            .appendingPathComponent("Absent Lens.app/Contents/MacOS/agent-lens")
    )
    let before = snapshot(section.sandbox.root)

    await model.inspect()

    #expect(model.statusTitle == "Command-line tool missing")
    guard case .missingBundledCLI(let path) = try #require(model.status.problem) else {
        Issue.record("expected a missing bundled command, saw \(model.status)")
        return
    }
    #expect(path.contains("Absent Lens.app"))
    #expect(path.contains("Reinstall the app."))
    #expect(model.statusDetail == path)
    #expect(model.guidance.contains("Reinstall Agent Lens to restore it. Nothing was created."))
    #expect(snapshot(section.sandbox.root) == before)
}

@MainActor
@Test func aCommandOutsideTheAppLayoutIsRefusedAsUnsafe() async throws {
    let section = try Section("unsafe-cli")
    let stray = section.sandbox.root.appendingPathComponent("agent-lens")
    try makeFile(stray, bytes: "#!/bin/sh\nexit 0\n", mode: 0o755)
    let model = CLILinkSettingsModel(
        environment: section.provider,
        service: CLILinkService(applicationSupportDirectory: section.sandbox.support),
        bundledCLIURL: stray
    )
    let before = snapshot(section.sandbox.root)

    await model.inspect()

    #expect(model.statusTitle == "Command-line tool unusable")
    #expect(model.status.problem != nil)
    #expect(!model.canInstall)
    #expect(snapshot(section.sandbox.root) == before)
}

@MainActor
@Test func removalLeavesNothingAndOffersAFreshInstall() async throws {
    let section = try Section("removal")
    await section.model.inspect()
    let preview = try #require(section.model.status.installPreview)
    await section.model.install(preview)
    let installed = try requireInstalled(section.model)

    await section.model.remove(installed.removal)

    let link = section.sandbox.link(in: section.sandbox.firstBin)
    #expect(!exists(link))
    #expect(!FileManager.default.fileExists(atPath: section.sandbox.witness.path))
    #expect(!FileManager.default.fileExists(atPath: section.sandbox.receipt.path))
    #expect(section.model.message?.hasPrefix("The link at \(installed.linkPath) was removed.") == true)
    #expect(section.model.recoveryPaths.isEmpty)
    // The next state is an honest offer to install the same link again.
    #expect(section.model.status.installPreview?.linkPath == installed.linkPath)
    #expect(section.model.canInstall)
    #expect(!section.model.canRemove)
}

@MainActor
@Test func removalLeavesAResidualWitnessVisibleAsARecoveryPath() async throws {
    let section = try Section("residual")
    await section.model.inspect()
    let preview = try #require(section.model.status.installPreview)
    await section.model.install(preview)
    let installed = try requireInstalled(section.model)

    // The private witness directory can no longer be written, so the link goes but its witness
    // cannot; the outcome has to stay visible instead of being reported as a clean removal.
    try FileManager.default.setAttributes(
        [.posixPermissions: 0o500],
        ofItemAtPath: section.sandbox.witnessDirectory.path
    )
    await section.model.remove(installed.removal)
    try FileManager.default.setAttributes(
        [.posixPermissions: 0o700],
        ofItemAtPath: section.sandbox.witnessDirectory.path
    )

    #expect(!exists(section.sandbox.link(in: section.sandbox.firstBin)))
    #expect(FileManager.default.fileExists(atPath: section.sandbox.witness.path))
    #expect(section.model.recoveryPaths == [section.sandbox.witness.path])
    #expect(section.model.message?.isEmpty == false)
    // The proof that is left is reported honestly rather than silently adopted.
    #expect(section.model.statusTitle == "Ownership record unusable")
    #expect(section.model.guidance.contains("Agent Lens never removes a link it cannot prove it created."))
}

@MainActor
@Test func aMovedAppShowsTheDanglingLinkAndCanStillRemoveIt() async throws {
    let section = try Section("moved")
    await section.model.inspect()
    let preview = try #require(section.model.status.installPreview)
    await section.model.install(preview)
    _ = try requireInstalled(section.model)

    // The app is moved: the recorded target no longer exists, and the link is now dangling.
    let moved = section.sandbox.root.appendingPathComponent("Moved Lens.app", isDirectory: true)
    try FileManager.default.moveItem(at: section.sandbox.appBundle, to: moved)
    await section.model.inspect()

    let dangling = try requireInstalled(section.model)
    #expect(dangling.isDangling)
    #expect(section.model.statusTitle == "Link installed, target missing")
    #expect(section.model.notes.contains { $0.contains("Remove this link, then install a fresh one") })
    #expect(section.model.guidance.contains("Remove the link before you move or delete Agent Lens."))
    #expect(section.model.canRemove)

    // Removal needs no environment and no bundled command: the old link can still be removed.
    await section.model.remove(dangling.removal)
    #expect(!exists(section.sandbox.link(in: section.sandbox.firstBin)))
    #expect(section.model.recoveryPaths.isEmpty)
    // With no command beside the app there is nothing to install: the section says so plainly.
    #expect(section.model.statusTitle == "Command-line tool missing")

    // A separate, fresh install uses the moved app's own command.
    let movedCLI = moved.appendingPathComponent("Contents/MacOS/agent-lens")
    let relaunched = section.reopened(bundledCLIURL: movedCLI)
    await relaunched.inspect()
    let freshPreview = try #require(relaunched.status.installPreview)
    #expect(freshPreview.targetPath == movedCLI.path)
    await relaunched.install(freshPreview)
    let reinstalled = try requireInstalled(relaunched)
    #expect(reinstalled.linkPath == preview.linkPath)
    #expect(!reinstalled.isDangling)
    #expect(linkTarget(section.sandbox.link(in: section.sandbox.firstBin)) == movedCLI.path)
}

@MainActor
@Test func aMissingDestinationIsReportedAndTheRecordedLinkIsPreserved() async throws {
    let section = try Section("missing-destination")
    await section.model.inspect()
    let preview = try #require(section.model.status.installPreview)
    await section.model.install(preview)
    _ = try requireInstalled(section.model)

    // The destination directory is moved away with the link inside it.
    let movedBin = section.sandbox.root.appendingPathComponent("moved bin", isDirectory: true)
    try FileManager.default.moveItem(at: section.sandbox.firstBin, to: movedBin)
    let before = snapshot(movedBin)

    await section.model.inspect()

    #expect(section.model.statusTitle == "Recorded link replaced")
    guard case .replacedLink = try #require(section.model.status.problem) else {
        Issue.record("expected a replaced-link refusal, saw \(section.model.status)")
        return
    }
    #expect(section.model.statusDetail?.contains("gone or was replaced") == true)
    // The recorded path is part of the refusal, so the user can find it.
    #expect(section.model.statusDetail?.contains(preview.linkPath) == true)
    #expect(section.model.guidance.contains {
        $0.contains("Nothing was changed and nothing is removed automatically")
    })
    #expect(section.model.linkPath == nil)
    #expect(!section.model.canInstall)
    // The recorded link that moved with its directory is untouched.
    #expect(snapshot(movedBin) == before)
}

@MainActor
@Test func aReplacedLinkIsNeverAdoptedRetargetedOrDeleted() async throws {
    let section = try Section("replaced")
    await section.model.inspect()
    let preview = try #require(section.model.status.installPreview)
    await section.model.install(preview)
    let installed = try requireInstalled(section.model)

    // An identical-looking link replaces the owned one: same name, same target, new inode. The
    // section still shows the installed link, so its Remove control is the thing under test.
    let link = section.sandbox.link(in: section.sandbox.firstBin)
    try FileManager.default.removeItem(at: link)
    try FileManager.default.createSymbolicLink(
        atPath: link.path,
        withDestinationPath: section.sandbox.cli.path
    )
    let replacementInode = try #require(status(link, follow: false)?.st_ino)

    await section.model.remove(installed.removal)

    // The section states the service's own refusal instead of prefixing a blanket denial.
    let message = try #require(section.model.message)
    #expect(!message.hasPrefix("The link was not removed"))
    #expect(!message.isEmpty)
    #expect(section.model.recoveryPaths.isEmpty)
    #expect(status(link, follow: false)?.st_ino == replacementInode)
    #expect(linkTarget(link) == section.sandbox.cli.path)

    await section.model.inspect()
    #expect(section.model.statusTitle == "Recorded link replaced")
    #expect(section.model.guidance.contains {
        $0.contains("Nothing was changed and nothing is removed automatically")
    })
    // The refusal names the exact link path instead of dropping it.
    #expect(section.model.statusDetail?.contains(installed.linkPath) == true)
    // No adoption and no repair: the replacement is not offered as something to remove.
    #expect(!section.model.canInstall)
    #expect(!section.model.canRemove)
    #expect(status(link, follow: false)?.st_ino == replacementInode)
}

@MainActor
@Test func unavailableInputsAreReportedWithoutCreatingAnything() async throws {
    let sandbox = try makeSandbox("unavailable", createSupportLeaf: false)
    let probe = EnvironmentProbe(makeEnvironment([sandbox.firstBin.path]))
    let provider = SessionEnvironmentProvider(source: probe.source)
    let before = snapshot(sandbox.root)

    let noSupport = CLILinkSettingsModel(
        environment: provider,
        applicationSupportDirectory: nil,
        bundledCLIURL: sandbox.cli
    )
    await noSupport.inspect()
    #expect(noSupport.statusTitle == "Unavailable")
    #expect(noSupport.statusDetail?.contains("Application Support") == true)
    #expect(noSupport.proofDirectoryIsNotCreated(sandbox))
    #expect(!noSupport.canInstall)

    let noExecutable = CLILinkSettingsModel(
        environment: provider,
        applicationSupportDirectory: sandbox.support,
        bundledCLIURL: nil
    )
    await noExecutable.inspect()
    #expect(noExecutable.statusTitle == "Unavailable")
    #expect(noExecutable.statusDetail?.contains("executable") == true)
    #expect(noExecutable.proofDirectoryIsNotCreated(sandbox))

    #expect(snapshot(sandbox.root) == before)
    #expect(probe.resolveCount == 0)
}

private extension CLILinkSettingsModel {
    /// The unavailable states must not reach a service or create the support tree.
    func proofDirectoryIsNotCreated(_ sandbox: Sandbox) -> Bool {
        !FileManager.default.fileExists(atPath: sandbox.support.appendingPathComponent("CLILink").path)
    }
}

// MARK: - Revision 1 corrections

/// The example command is only offered where it is true, and an installed link that fell off PATH
/// still explains itself and stays removable.
@MainActor
@Test func anInstalledLinkOffPathExplainsPathAndWithholdsTheExample() async throws {
    let section = try Section("off-path")
    await section.model.inspect()
    let preview = try #require(section.model.status.installPreview)
    await section.model.install(preview)
    let installed = try requireInstalled(section.model)
    // Installed, on PATH and with a live target: only then does the name resolve to the target shown.
    #expect(section.model.showsCommandExample)

    // PATH changed outside Agent Lens; Rescan recaptures it.
    section.probe.scheduleRescan(makeEnvironment([section.sandbox.secondBin.path]))
    _ = await section.provider.rescanEnvironment()
    await section.model.rescanDidSettle()

    let offPath = try requireInstalled(section.model)
    #expect(offPath.linkPath == installed.linkPath)
    #expect(!offPath.isOnPath)
    #expect(!offPath.isDangling)
    #expect(!section.model.showsCommandExample)
    #expect(section.model.notes.contains { $0.contains("not on the PATH Agent Lens captured") })
    #expect(section.model.notes.contains {
        $0.contains("Rescan captures PATH from your login shell again")
    })
    #expect(section.model.canRemove)
}

/// The shared busy admission is checked at action entry, not only by the disabled control.
@MainActor
@Test func sharedBusyAdmissionRefusesAtActionEntryAndAllowsOnceFree() async throws {
    let sandbox = try makeSandbox("busy-admission")
    let probe = EnvironmentProbe(makeEnvironment([sandbox.firstBin.path]))
    let provider = SessionEnvironmentProvider(source: probe.source)
    let gate = AdmissionGate(open: false)
    let model = CLILinkSettingsModel(
        environment: provider,
        service: CLILinkService(applicationSupportDirectory: sandbox.support),
        bundledCLIURL: sandbox.cli,
        admission: { gate.isOpen }
    )
    await model.inspect()
    let preview = try #require(model.status.installPreview)
    let before = snapshot(sandbox.root)

    await model.install(preview)

    #expect(model.message == CLILinkSettingsModel.busyMessage)
    #expect(!model.isWorking)
    #expect(model.status.installPreview == preview)
    #expect(snapshot(sandbox.root) == before)

    gate.setOpen(true)
    await model.install(preview)
    #expect(try requireInstalled(model).linkPath == preview.linkPath)
}

/// A refused install carries the service's own account with no blanket denial of creation in front
/// of it, because an ioFailure can describe a link that was published with its proof retained.
@MainActor
@Test func aRefusedInstallKeepsTheServiceAccountWithoutACategoricalPrefix() async throws {
    let section = try Section("refusal-account")
    let model = section.withHooks(
        CLILinkTestHooks(beforePublication: { destination in
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o555],
                ofItemAtPath: destination.path
            )
        })
    )
    defer {
        try? FileManager.default.setAttributes(
            [.posixPermissions: 0o755],
            ofItemAtPath: section.sandbox.firstBin.path
        )
    }
    await model.inspect()
    let preview = try #require(model.status.installPreview)

    await model.install(preview)

    let message = try #require(model.message)
    #expect(message.contains("no longer a private, user-owned and user-writable directory"))
    #expect(!message.hasPrefix("The link was not installed"))
    #expect(!message.contains("Nothing was created"))
    #expect(model.recoveryPaths.isEmpty)
    #expect(!exists(section.sandbox.link(in: section.sandbox.firstBin)))
}

/// A verified link that cannot be deleted from private storage is preserved, and the section states
/// that actual problem together with the recovery path instead of the unverifiable wording.
@MainActor
@Test func aPreservedRemovalShowsTheActualProblemAndRecoveryPath() async throws {
    let section = try Section("preserved")
    let quarantine = section.sandbox.proofDirectory
        .appendingPathComponent("quarantine", isDirectory: true)
    // Private storage becomes unwritable exactly after the public link was captured into it.
    let model = section.withHooks(
        CLILinkTestHooks(afterCapture: { _ in
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o500],
                ofItemAtPath: quarantine.path
            )
        })
    )
    await model.inspect()
    let preview = try #require(model.status.installPreview)
    await model.install(preview)
    let installed = try requireInstalled(model)

    await model.remove(installed.removal)
    try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: quarantine.path)

    let message = try #require(model.message)
    #expect(!message.hasPrefix("The link was not removed"))
    #expect(message.contains("could not be deleted from private storage"))
    let recovery = try #require(model.recoveryPaths.first)
    #expect(recovery.hasPrefix(quarantine.path))
    #expect(FileManager.default.fileExists(atPath: recovery))
    #expect(!exists(section.sandbox.link(in: section.sandbox.firstBin)))
    // The settled state still names the recorded link that is now missing.
    #expect(model.statusDetail?.contains(installed.linkPath) == true)
}

/// The install outcome's warning notes survive the follow-up read, which carries none of its own.
@Test func installWarningsSurviveTheFollowUpInspection() {
    let removal = CLILinkRemovalPreview(
        linkPath: "/Users/me/bin/agent-lens",
        destinationPath: "/Users/me/bin",
        destinationDevice: 1,
        destinationInode: 2,
        targetPath: "/Applications/Agent Lens.app/Contents/MacOS/agent-lens",
        witnessDevice: 3,
        witnessInode: 4
    )
    let warning = """
        The link at /Users/me/bin/agent-lens was created and recorded, but the destination directory \
        could not be flushed to disk.
        """
    func link(isOnPath: Bool = true, isDangling: Bool = false, notes: [String] = []) -> CLILinkInstalledLink {
        CLILinkInstalledLink(
            linkPath: removal.linkPath,
            targetPath: removal.targetPath,
            destinationPath: removal.destinationPath,
            isOnPath: isOnPath,
            isDangling: isDangling,
            removal: removal,
            notes: notes
        )
    }

    // The refreshed link has no notes of its own; the outcome's warning is still shown.
    #expect(CLILinkSettingsModel.noteLines(for: link(), actionNotes: [warning]) == [warning])
    // The same warning from both sides is printed once.
    #expect(
        CLILinkSettingsModel.noteLines(for: link(notes: [warning]), actionNotes: [warning]) == [warning]
    )
    // PATH and target facts stay ahead of the service's own notes.
    let offPath = CLILinkSettingsModel.noteLines(
        for: link(isOnPath: false, isDangling: true),
        actionNotes: [warning]
    )
    #expect(offPath.count == 3)
    #expect(offPath[0].contains("not on the PATH Agent Lens captured"))
    #expect(offPath[1].contains("Remove this link, then install a fresh one"))
    #expect(offPath[2] == warning)
}

// MARK: - Presentation

@Test func theSectionStatesItsPurposeAndASafeCommand() {
    #expect(CLILinkSettingsModel.sectionTitle == "Terminal")
    #expect(CLILinkSettingsModel.commandExample == "agent-lens scan --offline")
    #expect(CLILinkSettingsModel.purposeText.contains("Nothing is installed until you choose Install Command-Line Link."))
    #expect(CLILinkSettingsModel.commandExplanation.contains("without checking for updates"))
    // The example is conditional on the shell resolving the name to the shown link, and that check
    // is stated BEFORE the example rather than asserted after it.
    #expect(CLILinkSettingsModel.commandCheck.contains("command -v agent-lens"))
    #expect(CLILinkSettingsModel.commandCheck.contains("Only if it prints the Link path above"))
    #expect(CLILinkSettingsModel.commandCheck.contains("run the example below"))
    #expect(!CLILinkSettingsModel.commandExplanation.contains("because the link"))
    #expect(CLILinkSettingsModel.changedSinceShown.contains("changed while the button was on screen"))
    #expect(CLILinkSettingsModel.busyMessage.contains("Another Agent Lens action is running"))
    #expect(CLILinkSettingsModel.inFlightMessage.contains("A check or change is already running here"))
}

private extension CLILinkProblem {
    /// Only used to keep the degraded-environment assertion honest about its payload.
    var isDegraded: Bool {
        if case .degradedEnvironment = self { return true }
        return false
    }
}

// MARK: - Revision 2 corrections

/// A command on PATH is found from the first matching directory. The section therefore states the
/// check the user can run, and never offers the example for a degraded fallback capture.
@MainActor
@Test func aDegradedCaptureWithholdsTheExampleEvenWhenTheFallbackListsTheLink() async throws {
    let section = try Section("degraded-example")
    await section.model.inspect()
    let preview = try #require(section.model.status.installPreview)
    await section.model.install(preview)
    let installed = try requireInstalled(section.model)
    #expect(installed.isOnPath)
    #expect(section.model.showsCommandExample)

    // The next capture fails, so the session falls back to a PATH that still lists the link's
    // folder. The link is genuinely recorded and genuinely on that PATH...
    section.probe.scheduleRescan(
        makeEnvironment([section.sandbox.firstBin.path], degraded: true)
    )
    _ = await section.provider.rescanEnvironment()
    await section.model.rescanDidSettle()

    let degraded = try requireInstalled(section.model)
    #expect(degraded.isOnPath)
    #expect(!degraded.isDangling)
    // ...and yet no example is offered, because the authoritative PATH was never captured.
    #expect(!section.model.showsCommandExample)
    #expect(section.model.canRemove)

    // A captured session restores it.
    section.probe.scheduleRescan(makeEnvironment([section.sandbox.firstBin.path]))
    _ = await section.provider.rescanEnvironment()
    await section.model.rescanDidSettle()
    #expect(section.model.showsCommandExample)
}

/// The confirmation is bound to the state it described. A later Check Link Status that finds the
/// recorded link replaced must withdraw it instead of standing beside the refusal.
@MainActor
@Test func aLaterInspectionWithdrawsASuccessLineTheStateNoLongerSupports() async throws {
    let section = try Section("reconcile-later")
    await section.model.inspect()
    let preview = try #require(section.model.status.installPreview)
    await section.model.install(preview)
    _ = try requireInstalled(section.model)
    #expect(section.model.message?.hasPrefix("Link installed at ") == true)

    // An identical-looking link replaces the owned one: same name, same target, new inode.
    let link = section.sandbox.link(in: section.sandbox.firstBin)
    try FileManager.default.removeItem(at: link)
    try FileManager.default.createSymbolicLink(
        atPath: link.path,
        withDestinationPath: section.sandbox.cli.path
    )
    let replacementInode = try #require(status(link, follow: false)?.st_ino)

    // No action: just the read-only check the user presses.
    await section.model.inspect()

    #expect(section.model.statusTitle == "Recorded link replaced")
    let message = try #require(section.model.message)
    #expect(!message.hasPrefix("Link installed at "))
    #expect(message.contains(preview.linkPath))
    #expect(message.contains("replaced"))
    #expect(!section.model.canRemove)
    #expect(!section.model.canInstall)
    #expect(status(link, follow: false)?.st_ino == replacementInode)
    #expect(linkTarget(link) == section.sandbox.cli.path)
}

/// A scanner factory that only counts its invocations, so a refused scan is proven by a call count
/// that does not move.
private final class CountingScannerFactory: DiagnosticScannerFactory, @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    func makeScanner() -> @Sendable (ToolDetector, ShellEnvironment, String) -> ToolPathDiagnostic {
        { detector, environment, currentDirectory in
            self.lock.lock()
            self.count += 1
            self.lock.unlock()
            return PathDiagnosticsScanner.scan(
                detector: detector,
                environment: environment,
                currentDirectory: currentDirectory
            )
        }
    }

    var invocationCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }
}

/// The other direction of the shared admission: while the link section is publishing, the shared
/// model refuses a manual Rescan, Check or Refresh at entry — before any published evidence is
/// invalidated — and admits the same action again once the publication finishes.
@MainActor
@Test func aRescanAndCheckAreRefusedWhileTheLinkIsBeingPublished() async throws {
    let section = try Section("reverse-admission")
    let scanner = CountingScannerFactory()
    let viewModel = InventoryViewModel(
        service: makeService(
            registryData: registryJSON([
                RegistryRow(id: "alpha-id", displayName: "Alpha", executableName: "alpha"),
            ]),
            pathEntries: [section.sandbox.firstBin.path],
            cacheURL: section.sandbox.root.appendingPathComponent("absent/cache.json"),
            currentDirectory: section.sandbox.root.path,
            scanner: scanner
        )
    )
    await viewModel.launch()
    #expect(viewModel.phase == .ready)
    let scansAfterLaunch = scanner.invocationCount

    let (reached, reachedContinuation) = AsyncStream<Void>.makeStream()
    let release = DispatchSemaphore(value: 0)
    let link = viewModel.makeCLILinkSettings(
        service: CLILinkService(
            applicationSupportDirectory: section.sandbox.support,
            hooks: CLILinkTestHooks(beforePublication: { _ in
                reachedContinuation.yield()
                _ = release.wait(timeout: .now() + 30)
            })
        ),
        bundledCLIURL: section.sandbox.cli
    )
    await link.inspect()
    let preview = try #require(link.status.installPreview)

    let publishing = Task { await link.install(preview) }
    #expect(await signalled(reached))
    #expect(link.isWorking)
    #expect(viewModel.isCLILinkWorking)
    #expect(!viewModel.admitsInventoryAction)
    #expect(!viewModel.admitsCLILinkAction)

    // Manual Rescan, Check, Refresh and the automatic stale refresh all return without starting a
    // scan, without clearing the published observation and without touching the update probe.
    await viewModel.rescan()
    await viewModel.checkForUpdates()
    await viewModel.refreshUpdates()
    await viewModel.refreshLocalInventoryIfStale()
    #expect(viewModel.phase == .ready)
    #expect(!viewModel.isUpdateCheckInProgress)
    #expect(viewModel.lastUpdateCheckObservation == nil)
    #expect(viewModel.snapshot?.knownToolCount == 1)
    #expect(scanner.invocationCount == scansAfterLaunch)

    release.signal()
    await publishing.value

    #expect(!link.isWorking)
    #expect(!viewModel.isCLILinkWorking)
    #expect(viewModel.admitsInventoryAction)

    // The same Rescan now runs normally, so the refusal was a bound on the mutation, not a permanent
    // lock.
    await viewModel.rescan()
    #expect(viewModel.phase == .ready)
    #expect(scanner.invocationCount > scansAfterLaunch)
}
