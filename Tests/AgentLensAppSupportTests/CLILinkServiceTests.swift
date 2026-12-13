// CLILinkServiceTests — M17 §B revision 4. Disposable fixture roots only; no real PATH, no real
// destination, no shell, no installation, and no captured environment is ever persisted.
//
// Every assertion is about real filesystem calls: links are inspected with `lstat`, published
// targets with `readlink`, proof bytes with a strict key set, and refusals by comparing a full
// snapshot of inodes, link counts and content digests before and after — so a same-size byte change
// cannot pass unnoticed.

import AgentLensCore
import Darwin
import Foundation
import Testing
@testable import AgentLensAppSupport

// MARK: - Fixtures

private struct Sandbox {
    let root: URL
    /// The app-private Application Support location handed to the service.
    let support: URL
    /// A bundled CLI inside an `.app`, so the packaged-layout rule is exercised.
    let cli: URL
    let firstBin: URL
    let secondBin: URL

    var appBundle: URL { root.appendingPathComponent("Agent Lens.app", isDirectory: true) }
    var proofDirectory: URL { support.appendingPathComponent("CLILink", isDirectory: true) }
    var witnessDirectory: URL { proofDirectory.appendingPathComponent("witness", isDirectory: true) }
    var witness: URL { witnessDirectory.appendingPathComponent("agent-lens") }
    var receipt: URL { proofDirectory.appendingPathComponent("receipt-v1.json") }
    var lock: URL { proofDirectory.appendingPathComponent("lock") }
    var quarantine: URL { proofDirectory.appendingPathComponent("quarantine", isDirectory: true) }
    func link(in directory: URL) -> URL { directory.appendingPathComponent("agent-lens") }
}

private struct InstalledFixture {
    let sandbox: Sandbox
    let service: CLILinkService
    let preview: CLILinkInstallPreview
    let installed: CLILinkInstalledLink
}

/// Carries a value out of a test hook closure.
private final class Box: @unchecked Sendable {
    var value: UInt64?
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

@discardableResult
private func makeSymlink(_ url: URL, to target: String) throws -> URL {
    try FileManager.default.createDirectory(
        at: url.deletingLastPathComponent(),
        withIntermediateDirectories: true
    )
    try FileManager.default.createSymbolicLink(atPath: url.path, withDestinationPath: target)
    return url
}

private func setMode(_ url: URL, _ mode: Int) {
    try? FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: url.path)
}

/// The kernel's physical path for a fixture location, so an expectation never depends on how the
/// run's temporary directory happens to be spelled (`/tmp` and `/private/tmp` are the same place).
private func physicalURL(_ url: URL) -> URL {
    var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
    let resolved = url.path.withCString { realpath($0, &buffer) }
    guard resolved != nil else { return url }
    let length = buffer.firstIndex(of: 0) ?? buffer.count
    let path = String(decoding: buffer[..<length].map { UInt8(bitPattern: $0) }, as: UTF8.self)
    return URL(fileURLWithPath: path, isDirectory: true)
}

/// The disposable temporary directory this run was given. `FileManager.temporaryDirectory` ignores
/// `TMPDIR` on macOS (it resolves the per-user Darwin temp directory), so an explicit `TMPDIR`
/// override wins: fixtures then stay inside the one private root the run was confined to.
private func fixtureRootDirectory() -> URL {
    let base: URL
    if let override = ProcessInfo.processInfo.environment["TMPDIR"],
       override.hasPrefix("/"),
       override.count > 1
    {
        base = URL(fileURLWithPath: override, isDirectory: true)
    } else {
        base = FileManager.default.temporaryDirectory
    }
    return physicalURL(base)
}

/// A fresh, self-contained fixture tree. Nothing here touches a personal path: the root lives under
/// the disposable temporary directory the run was given, spelled physically.
private func makeSandbox(_ label: String, createSupportLeaf: Bool = true) throws -> Sandbox {
    let root = fixtureRootDirectory()
        .appendingPathComponent("CLILinkServiceTests", isDirectory: true)
        .appendingPathComponent("\(label)-\(UUID().uuidString)", isDirectory: true)
    try makeDirectory(root)
    let sandbox = Sandbox(
        root: root,
        support: root.appendingPathComponent("Application Support/Agent Lens", isDirectory: true),
        cli: root.appendingPathComponent("Agent Lens.app/Contents/MacOS/agent-lens", isDirectory: false),
        firstBin: root.appendingPathComponent("first bin", isDirectory: true),
        secondBin: root.appendingPathComponent("second bin", isDirectory: true)
    )
    // The per-user Application Support parent always exists; the app-specific leaf only sometimes.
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

private func installPreview(_ inspection: CLILinkInspection) -> CLILinkInstallPreview? {
    if case .installable(let preview) = inspection { return preview }
    return nil
}

private func installedLink(_ inspection: CLILinkInspection) -> CLILinkInstalledLink? {
    if case .installed(let link) = inspection { return link }
    return nil
}

private func installedLink(_ outcome: CLILinkInstallOutcome) -> CLILinkInstalledLink? {
    if case .installed(let link) = outcome { return link }
    return nil
}

private func blockedProblem(_ inspection: CLILinkInspection) -> CLILinkProblem? {
    if case .blocked(let problem) = inspection { return problem }
    return nil
}

private func refusal(_ outcome: CLILinkInstallOutcome) -> CLILinkInstallRefusal? {
    if case .refused(let refusal) = outcome { return refusal }
    return nil
}

private func refusedProblem(_ outcome: CLILinkInstallOutcome) -> CLILinkProblem? {
    refusal(outcome)?.problem
}

private func refusedProblem(_ outcome: CLILinkRemovalOutcome) -> CLILinkProblem? {
    if case .refused(let problem) = outcome { return problem }
    return nil
}

private func preservedOutcome(_ outcome: CLILinkRemovalOutcome) -> CLILinkPreserved? {
    if case .preserved(let preserved) = outcome { return preserved }
    return nil
}

private func removedReport(_ outcome: CLILinkRemovalOutcome) -> CLILinkRemovalReport? {
    if case .removed(let report) = outcome { return report }
    return nil
}

private struct RemovalDidNotSucceed: Error {}

/// Fails with the exact outcome, so a refusal or a preserved object is never reported vaguely.
private func requireReport(_ outcome: CLILinkRemovalOutcome) throws -> CLILinkRemovalReport {
    guard let report = removedReport(outcome) else {
        Issue.record("removal did not succeed: \(String(describing: outcome))")
        throw RemovalDidNotSucceed()
    }
    return report
}

// MARK: - Filesystem assertions

private func status(_ url: URL, follow: Bool) -> stat? {
    var information = stat()
    let result = url.path.withCString {
        fstatat(AT_FDCWD, $0, &information, follow ? 0 : AT_SYMLINK_NOFOLLOW)
    }
    return result == 0 ? information : nil
}

private func inode(_ url: URL) -> UInt64? {
    status(url, follow: false)?.st_ino
}

private func linkCount(_ url: URL) -> UInt64? {
    status(url, follow: false).map { UInt64($0.st_nlink) }
}

private func mode(_ url: URL) -> Int? {
    status(url, follow: false).map { Int($0.st_mode & 0o777) }
}

private func exists(_ url: URL) -> Bool {
    status(url, follow: false) != nil
}

private func linkTarget(_ url: URL) -> String? {
    try? FileManager.default.destinationOfSymbolicLink(atPath: url.path)
}

private func bytes(_ url: URL) -> String? {
    try? String(contentsOf: url, encoding: .utf8)
}

/// FNV-1a over the file's bytes: a same-size edit changes the snapshot, so a refusal cannot hide a
/// silent repair.
private func contentDigest(_ url: URL) -> String {
    guard let data = try? Data(contentsOf: url) else { return "unreadable" }
    var hash: UInt64 = 0xcbf2_9ce4_8422_2325
    for byte in data {
        hash ^= UInt64(byte)
        hash = hash &* 0x0000_0100_0000_01b3
    }
    return String(hash, radix: 16)
}

/// Every entry under `root` with its kind, identity, link count and content. Any write — a created
/// file, a new inode at an existing path, or changed bytes of the same size — changes this value.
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

private func directoryEntries(_ url: URL) -> [String] {
    guard exists(url) else { return [] }
    return (try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []
}

/// A successful install for tests that start from a proven, owned link.
private func installFixture(
    _ label: String,
    hooks: CLILinkTestHooks = .none
) async throws -> InstalledFixture {
    let sandbox = try makeSandbox(label)
    let service = CLILinkService(applicationSupportDirectory: sandbox.support, hooks: hooks)
    let environment = makeEnvironment([sandbox.firstBin.path])
    let preview = try #require(installPreview(
        await service.inspect(environment: environment, bundledCLIURL: sandbox.cli)
    ))
    let installed = try #require(installedLink(
        await service.install(preview, environment: environment, bundledCLIURL: sandbox.cli)
    ))
    return InstalledFixture(
        sandbox: sandbox,
        service: service,
        preview: preview,
        installed: installed
    )
}

// MARK: - Tests

@Suite struct CLILinkServiceTests {

    // MARK: Inspection is read-only

    @Test func inspectionCreatesNothing() async throws {
        let sandbox = try makeSandbox("inspect-readonly")
        let service = CLILinkService(applicationSupportDirectory: sandbox.support)
        let before = snapshot(sandbox.root)

        let inspection = await service.inspect(
            environment: makeEnvironment([sandbox.firstBin.path]),
            bundledCLIURL: sandbox.cli
        )

        #expect(installPreview(inspection) != nil)
        #expect(snapshot(sandbox.root) == before)
        #expect(!exists(sandbox.proofDirectory))
        #expect(!exists(sandbox.link(in: sandbox.firstBin)))
    }

    @Test func inspectionDoesNotCreateTheAppSupportLeaf() async throws {
        let sandbox = try makeSandbox("inspect-absent-leaf", createSupportLeaf: false)
        let service = CLILinkService(applicationSupportDirectory: sandbox.support)
        let before = snapshot(sandbox.root)

        let inspection = await service.inspect(
            environment: makeEnvironment([sandbox.firstBin.path]),
            bundledCLIURL: sandbox.cli
        )

        // A first install is still offerable, and ordinary inspection creates nothing at all.
        let preview = try #require(installPreview(inspection))
        #expect(preview.destinationPath == sandbox.firstBin.path)
        #expect(snapshot(sandbox.root) == before)
        #expect(!exists(sandbox.support))
    }

    @Test func blockedInspectionCreatesNothing() async throws {
        let sandbox = try makeSandbox("inspect-blocked")
        let service = CLILinkService(applicationSupportDirectory: sandbox.support)
        let before = snapshot(sandbox.root)

        let inspection = await service.inspect(
            environment: makeEnvironment([]),
            bundledCLIURL: sandbox.cli
        )

        guard case .noSafeDirectory = try #require(blockedProblem(inspection)) else {
            Issue.record("expected a no-safe-directory refusal")
            return
        }
        #expect(snapshot(sandbox.root) == before)
    }

    @Test func degradedEnvironmentIsRefusedWithoutWritingAnything() async throws {
        let sandbox = try makeSandbox("degraded")
        let service = CLILinkService(applicationSupportDirectory: sandbox.support)
        let before = snapshot(sandbox.root)

        let inspection = await service.inspect(
            environment: makeEnvironment([sandbox.firstBin.path], degraded: true),
            bundledCLIURL: sandbox.cli
        )

        guard case .degradedEnvironment = try #require(blockedProblem(inspection)) else {
            Issue.record("expected a degraded-environment refusal")
            return
        }
        #expect(snapshot(sandbox.root) == before)
        #expect(!exists(sandbox.proofDirectory))
        #expect(!exists(sandbox.link(in: sandbox.firstBin)))
    }

    @Test func repeatedInspectionOfAnInstalledLinkIsReadOnly() async throws {
        let fixture = try await installFixture("inspect-installed")
        let sandbox = fixture.sandbox
        let before = snapshot(sandbox.root)

        let inspection = await fixture.service.inspect(
            environment: makeEnvironment([sandbox.firstBin.path]),
            bundledCLIURL: sandbox.cli
        )

        #expect(installedLink(inspection) == fixture.installed)
        #expect(snapshot(sandbox.root) == before)
    }

    // MARK: Installation

    @Test func installsInAPathWithSpacesAndKeepsTheTargetUnchanged() async throws {
        let sandbox = try makeSandbox("spaces")
        let targetBytes = try #require(bytes(sandbox.cli))
        let targetInode = try #require(inode(sandbox.cli))
        let service = CLILinkService(applicationSupportDirectory: sandbox.support)
        let environment = makeEnvironment([sandbox.firstBin.path])

        let preview = try #require(installPreview(
            await service.inspect(environment: environment, bundledCLIURL: sandbox.cli)
        ))
        // The destination is the exact directory that was shown, with spaces in both components.
        #expect(preview.destinationPath == sandbox.firstBin.path)
        #expect(preview.linkPath == sandbox.link(in: sandbox.firstBin).path)
        #expect(preview.targetPath == sandbox.cli.path)
        #expect(preview.targetDevice != 0)
        #expect(preview.destinationInode == inode(sandbox.firstBin))

        let installed = try #require(installedLink(
            await service.install(preview, environment: environment, bundledCLIURL: sandbox.cli)
        ))

        #expect(installed.linkPath == preview.linkPath)
        #expect(installed.notes.isEmpty)
        #expect(linkTarget(sandbox.link(in: sandbox.firstBin)) == sandbox.cli.path)
        #expect(bytes(sandbox.cli) == targetBytes)
        #expect(inode(sandbox.cli) == targetInode)

        // Ownership proof: private directory, symlink witness sharing the published inode, receipt.
        #expect(mode(sandbox.proofDirectory) == 0o700)
        #expect(mode(sandbox.witnessDirectory) == 0o700)
        #expect(linkTarget(sandbox.witness) == sandbox.cli.path)
        #expect(inode(sandbox.witness) == inode(sandbox.link(in: sandbox.firstBin)))
        #expect(linkCount(sandbox.witness) == 2)
        #expect(mode(sandbox.receipt) == 0o600)
        #expect(linkCount(sandbox.receipt) == 1)

        let receipt = try #require(bytes(sandbox.receipt))
        let object = try #require(
            try JSONSerialization.jsonObject(with: Data(receipt.utf8)) as? [String: Any]
        )
        // Nothing but the proof metadata is ever persisted: no environment, no display facts.
        #expect(object.keys.sorted() == [
            "destinationDevice", "destinationInode", "destinationPath",
            "linkPath", "targetPath", "version", "witnessDevice", "witnessInode",
        ])
    }

    @Test func installCreatesOnlyTheAppSupportLeafAndNeverAPathEntry() async throws {
        let sandbox = try makeSandbox("absent-leaf-install", createSupportLeaf: false)
        let service = CLILinkService(applicationSupportDirectory: sandbox.support)
        let environment = makeEnvironment([sandbox.firstBin.path])
        let preview = try #require(installPreview(
            await service.inspect(environment: environment, bundledCLIURL: sandbox.cli)
        ))

        let installed = try #require(installedLink(
            await service.install(preview, environment: environment, bundledCLIURL: sandbox.cli)
        ))

        #expect(installed.linkPath == preview.linkPath)
        // The app-specific leaf is created privately, only by this explicit install.
        #expect(mode(sandbox.support) == 0o700)
        #expect(mode(sandbox.proofDirectory) == 0o700)
        #expect(linkTarget(sandbox.link(in: sandbox.firstBin)) == sandbox.cli.path)
    }

    @Test func selectsTheFirstEligibleDirectoryInPathOrder() async throws {
        let sandbox = try makeSandbox("order")
        let groupWritable = try makeDirectory(
            sandbox.root.appendingPathComponent("group writable"),
            mode: 0o775
        )
        let missing = sandbox.root.appendingPathComponent("does not exist")
        let service = CLILinkService(applicationSupportDirectory: sandbox.support)
        let environment = makeEnvironment([
            groupWritable.path,
            missing.path,
            sandbox.secondBin.path,
            sandbox.firstBin.path,
        ])

        let preview = try #require(installPreview(
            await service.inspect(environment: environment, bundledCLIURL: sandbox.cli)
        ))

        #expect(preview.destinationPath == sandbox.secondBin.path)
        #expect(!exists(sandbox.link(in: sandbox.firstBin)))
        // No PATH directory is ever created by the service.
        #expect(!exists(missing))
        #expect(!exists(sandbox.support.appendingPathComponent("CLILink/witness")))
        let repeated = await service.inspect(environment: environment, bundledCLIURL: sandbox.cli)
        #expect(installPreview(repeated) == preview)
    }

    @Test func installReportsAnIdenticalRecordWithoutTouchingAnything() async throws {
        let fixture = try await installFixture("idempotent")
        let sandbox = fixture.sandbox
        let before = snapshot(sandbox.root)

        let outcome = await fixture.service.install(
            fixture.preview,
            environment: makeEnvironment([sandbox.firstBin.path]),
            bundledCLIURL: sandbox.cli
        )

        #expect(installedLink(outcome) == fixture.installed)
        #expect(snapshot(sandbox.root) == before)
    }

    @Test func installRefusesAnOccupiedDestinationWithoutTouchingTheOccupant() async throws {
        let sandbox = try makeSandbox("occupied")
        let service = CLILinkService(applicationSupportDirectory: sandbox.support)
        let environment = makeEnvironment([sandbox.firstBin.path])
        let preview = try #require(installPreview(
            await service.inspect(environment: environment, bundledCLIURL: sandbox.cli)
        ))
        let occupant = try makeFile(
            sandbox.link(in: sandbox.firstBin),
            bytes: "occupant-bytes\n",
            mode: 0o755
        )
        let occupantInode = try #require(inode(occupant))
        let before = snapshot(sandbox.root)

        let outcome = await service.install(preview, environment: environment, bundledCLIURL: sandbox.cli)

        #expect(refusedProblem(outcome) == .collision([occupant.path]))
        #expect(refusal(outcome)?.residualProofPaths == [])
        #expect(inode(occupant) == occupantInode)
        #expect(bytes(occupant) == "occupant-bytes\n")
        #expect(snapshot(sandbox.root) == before)
    }

    // MARK: The packaged executable

    @Test func missingBundledCLIIsRefused() async throws {
        let sandbox = try makeSandbox("missing-cli")
        try FileManager.default.removeItem(at: sandbox.cli)
        let service = CLILinkService(applicationSupportDirectory: sandbox.support)

        let inspection = await service.inspect(
            environment: makeEnvironment([sandbox.firstBin.path]),
            bundledCLIURL: sandbox.cli
        )

        guard case .missingBundledCLI(let message) = try #require(blockedProblem(inspection)) else {
            Issue.record("expected a missing-CLI refusal")
            return
        }
        #expect(message.contains(sandbox.cli.path))
        #expect(!exists(sandbox.proofDirectory))
    }

    @Test func invalidBundledTargetsAreRefused() async throws {
        for kind in [
            "symlink",
            "not executable",
            "directory",
            "wrong name",
            "outside the app",
            "redirected MacOS",
        ] {
            let label = "target-" + kind.replacingOccurrences(of: " ", with: "-")
            let sandbox = try makeSandbox(label)
            let foreign = try makeDirectory(sandbox.root.appendingPathComponent("foreign"))
            var inspected = sandbox.cli
            switch kind {
            case "symlink":
                let real = try makeFile(sandbox.root.appendingPathComponent("real-cli"), mode: 0o755)
                try FileManager.default.removeItem(at: sandbox.cli)
                try makeSymlink(sandbox.cli, to: real.path)
            case "not executable":
                try makeFile(sandbox.cli, bytes: "#!/bin/sh\nexit 0\n", mode: 0o644)
            case "directory":
                try FileManager.default.removeItem(at: sandbox.cli)
                try makeDirectory(sandbox.cli)
            case "wrong name":
                let other = sandbox.cli.deletingLastPathComponent().appendingPathComponent("other")
                try makeFile(other, bytes: "#!/bin/sh\nexit 0\n", mode: 0o755)
                inspected = other
            case "outside the app":
                let standalone = try makeFile(
                    sandbox.root.appendingPathComponent("standalone/agent-lens"),
                    bytes: "#!/bin/sh\nexit 0\n",
                    mode: 0o755
                )
                inspected = standalone
            default:
                // The real product is reached through a redirected MacOS directory.
                try FileManager.default.moveItem(
                    at: sandbox.cli.deletingLastPathComponent(),
                    to: foreign.appendingPathComponent("MacOS")
                )
                try makeSymlink(sandbox.cli.deletingLastPathComponent(), to: foreign.path)
            }
            let service = CLILinkService(applicationSupportDirectory: sandbox.support)
            let before = snapshot(sandbox.root)

            let inspection = await service.inspect(
                environment: makeEnvironment([sandbox.firstBin.path]),
                bundledCLIURL: inspected
            )

            guard case .unsafeTarget = try #require(blockedProblem(inspection)) else {
                Issue.record("expected an unsafe target refusal for \(kind)")
                continue
            }
            #expect(snapshot(sandbox.root) == before, "kind: \(kind)")
            #expect(!exists(sandbox.proofDirectory), "kind: \(kind)")
        }
    }

    @Test func theRecordedTargetIsThePhysicalPackagedExecutable() async throws {
        let sandbox = try makeSandbox("physical-target")
        // An ancestor alias of the app bundle: the packaged layout is inside the real bundle, and
        // the recorded target must be the kernel's physical path.
        let alias = try makeSymlink(
            sandbox.root.appendingPathComponent("alias"),
            to: sandbox.root.path
        )
        let aliasedCLI = alias.appendingPathComponent("Agent Lens.app/Contents/MacOS/agent-lens")
        let service = CLILinkService(applicationSupportDirectory: sandbox.support)
        let environment = makeEnvironment([sandbox.firstBin.path])

        let preview = try #require(installPreview(
            await service.inspect(environment: environment, bundledCLIURL: aliasedCLI)
        ))

        #expect(preview.targetPath == sandbox.cli.path)
        let installed = try #require(installedLink(
            await service.install(preview, environment: environment, bundledCLIURL: aliasedCLI)
        ))
        #expect(installed.targetPath == sandbox.cli.path)
        #expect(linkTarget(sandbox.link(in: sandbox.firstBin)) == sandbox.cli.path)
    }

    // MARK: Collisions

    @Test func everyCollisionKindIsRefusedAtInspectionAndAtInstall() async throws {
        let kinds = ["regular file", "directory", "dangling link", "identical link", "non-executable file"]
        for kind in kinds {
            let label = "collision-" + kind.replacingOccurrences(of: " ", with: "-")
            let sandbox = try makeSandbox(label)
            let service = CLILinkService(applicationSupportDirectory: sandbox.support)
            let environment = makeEnvironment([sandbox.firstBin.path])
            let preview = try #require(installPreview(
                await service.inspect(environment: environment, bundledCLIURL: sandbox.cli)
            ))
            let occupant = sandbox.link(in: sandbox.firstBin)
            switch kind {
            case "regular file":
                try makeFile(occupant, bytes: "sentinel\n", mode: 0o755)
            case "non-executable file":
                try makeFile(occupant, bytes: "sentinel\n", mode: 0o644)
            case "directory":
                try makeDirectory(occupant)
            case "dangling link":
                try makeSymlink(occupant, to: sandbox.root.appendingPathComponent("nowhere").path)
            default:
                try makeSymlink(occupant, to: sandbox.cli.path)
            }
            let occupantInode = try #require(inode(occupant))
            let before = snapshot(sandbox.root)

            let inspection = await service.inspect(environment: environment, bundledCLIURL: sandbox.cli)
            #expect(blockedProblem(inspection) == .collision([occupant.path]), "kind: \(kind)")

            let outcome = await service.install(preview, environment: environment, bundledCLIURL: sandbox.cli)
            #expect(refusedProblem(outcome) == .collision([occupant.path]), "kind: \(kind)")

            // A collision never causes a fallback install and never touches the occupant.
            #expect(inode(occupant) == occupantInode, "kind: \(kind)")
            #expect(!exists(sandbox.link(in: sandbox.secondBin)), "kind: \(kind)")
            #expect(!exists(sandbox.proofDirectory), "kind: \(kind)")
            #expect(snapshot(sandbox.root) == before, "kind: \(kind)")
        }
    }

    @Test func earlierAndLaterPathConflictsAreBothRefused() async throws {
        let sandbox = try makeSandbox("path-conflicts")
        let service = CLILinkService(applicationSupportDirectory: sandbox.support)
        let conflictInSecond = sandbox.link(in: sandbox.secondBin)
        try makeFile(conflictInSecond, bytes: "sentinel\n", mode: 0o755)
        let before = snapshot(sandbox.root)

        // Conflict later on PATH than the otherwise preferred first directory.
        let later = await service.inspect(
            environment: makeEnvironment([sandbox.firstBin.path, sandbox.secondBin.path]),
            bundledCLIURL: sandbox.cli
        )
        #expect(blockedProblem(later) == .collision([conflictInSecond.path]))

        // Conflict earlier on PATH than the otherwise preferred first directory.
        let earlier = await service.inspect(
            environment: makeEnvironment([sandbox.secondBin.path, sandbox.firstBin.path]),
            bundledCLIURL: sandbox.cli
        )
        #expect(blockedProblem(earlier) == .collision([conflictInSecond.path]))

        #expect(!exists(sandbox.link(in: sandbox.firstBin)))
        #expect(snapshot(sandbox.root) == before)
    }

    @Test func everySearchEntrySpellingIsScannedForTheCommand() async throws {
        let spellings: [(String, (URL, URL) -> String)] = [
            ("trailing slash", { bin, _ in bin.path + "/" }),
            ("double slash", { bin, _ in bin.deletingLastPathComponent().path + "//" + bin.lastPathComponent }),
            ("dot component", { bin, _ in bin.deletingLastPathComponent().path + "/./" + bin.lastPathComponent }),
            ("parent component", { bin, _ in bin.path + "/../" + bin.lastPathComponent }),
            ("symlinked parent", { _, root in root.appendingPathComponent("alias").path + "/second bin" }),
        ]
        for (label, spell) in spellings {
            let sandbox = try makeSandbox("spelling-" + label.replacingOccurrences(of: " ", with: "-"))
            if label == "symlinked parent" {
                try makeSymlink(
                    sandbox.root.appendingPathComponent("alias"),
                    to: sandbox.root.path
                )
            }
            // The command exists only in a LATER PATH entry, spelled oddly.
            let occupant = sandbox.link(in: sandbox.secondBin)
            try makeFile(occupant, bytes: "#!/bin/sh\nexit 0\n", mode: 0o755)
            let occupantInode = try #require(inode(occupant))
            let service = CLILinkService(applicationSupportDirectory: sandbox.support)
            let environment = makeEnvironment([
                sandbox.firstBin.path,
                spell(sandbox.secondBin, sandbox.root),
            ])
            let before = snapshot(sandbox.root)

            let inspection = await service.inspect(environment: environment, bundledCLIURL: sandbox.cli)
            guard case .collision(let paths) = try #require(blockedProblem(inspection)) else {
                Issue.record("expected a collision for \(label); the entry was not scanned")
                continue
            }
            #expect(paths == [occupant.path], "spelling: \(label)")

            // No fallback into the earlier, otherwise preferred directory.
            #expect(!exists(sandbox.link(in: sandbox.firstBin)), "spelling: \(label)")
            #expect(!exists(sandbox.proofDirectory), "spelling: \(label)")
            #expect(inode(occupant) == occupantInode, "spelling: \(label)")
            #expect(snapshot(sandbox.root) == before, "spelling: \(label)")
        }
    }

    @Test func relativeAndEmptyPathEntriesRefuseInstallation() async throws {
        for entry in ["relative/bin", "", "./bin"] {
            let label = "relative-" + (entry.isEmpty ? "empty" : String(entry.map { $0.isLetter ? $0 : "-" }))
            let sandbox = try makeSandbox(label)
            let service = CLILinkService(applicationSupportDirectory: sandbox.support)
            let environment = makeEnvironment([entry, sandbox.firstBin.path])
            let before = snapshot(sandbox.root)

            let inspection = await service.inspect(environment: environment, bundledCLIURL: sandbox.cli)
            guard case .relativePathEntry(let message) = try #require(blockedProblem(inspection)) else {
                Issue.record("expected a relative-entry refusal for \"\(entry)\"")
                continue
            }
            #expect(!entry.isEmpty ? message.contains(entry) : message.contains("empty"))
            #expect(message.contains("working directory"))

            // The mixed entry list is refused outright: nothing is guessed and nothing is created.
            #expect(!exists(sandbox.link(in: sandbox.firstBin)), "entry: \(entry)")
            #expect(!exists(sandbox.proofDirectory), "entry: \(entry)")
            #expect(snapshot(sandbox.root) == before, "entry: \(entry)")
        }
    }

    @Test func unreadableAndLoopingPathEntriesFailClosed() async throws {
        // An inaccessible entry: the absence of the command there cannot be proven.
        let denied = try makeSandbox("unreadable-denied")
        let deniedBin = try makeDirectory(denied.root.appendingPathComponent("denied bin"))
        setMode(deniedBin, 0o000)
        defer { setMode(deniedBin, 0o755) }
        let deniedService = CLILinkService(applicationSupportDirectory: denied.support)
        let deniedInspection = await deniedService.inspect(
            environment: makeEnvironment([deniedBin.path, denied.firstBin.path]),
            bundledCLIURL: denied.cli
        )
        guard case .unreadablePathEntry(let deniedMessage) = try #require(blockedProblem(deniedInspection))
        else {
            Issue.record("expected an unreadable-entry refusal")
            return
        }
        #expect(deniedMessage.contains(deniedBin.path))
        #expect(!exists(denied.link(in: denied.firstBin)))

        // A looping entry: ambiguous, so it fails closed as well.
        let looped = try makeSandbox("unreadable-loop")
        try makeSymlink(looped.root.appendingPathComponent("loop"), to: "loop")
        let loopedService = CLILinkService(applicationSupportDirectory: looped.support)
        let loopedInspection = await loopedService.inspect(
            environment: makeEnvironment([looped.root.appendingPathComponent("loop").path]),
            bundledCLIURL: looped.cli
        )
        guard case .unreadablePathEntry = try #require(blockedProblem(loopedInspection)) else {
            Issue.record("expected an unreadable-entry refusal for a loop")
            return
        }
        #expect(!exists(looped.link(in: looped.firstBin)))
        #expect(!exists(looped.proofDirectory))
    }

    @Test func unsafePathEntriesAreIneligibleAndNeverCreated() async throws {
        let sandbox = try makeSandbox("unsafe-entries")
        let service = CLILinkService(applicationSupportDirectory: sandbox.support)
        let missing = sandbox.root.appendingPathComponent("never created")
        let environment = makeEnvironment([
            sandbox.root.appendingPathComponent("first bin/../..").path,
            sandbox.root.appendingPathComponent("control\u{7}char").path,
            missing.path,
        ])
        let before = snapshot(sandbox.root)

        let inspection = await service.inspect(environment: environment, bundledCLIURL: sandbox.cli)

        guard case .noSafeDirectory = try #require(blockedProblem(inspection)) else {
            Issue.record("expected a no-safe-directory refusal")
            return
        }
        #expect(!exists(missing))
        #expect(snapshot(sandbox.root) == before)
    }

    @Test func symlinkGroupWritableAndAppInternalDirectoriesAreIneligible() async throws {
        let sandbox = try makeSandbox("ineligible")
        let service = CLILinkService(applicationSupportDirectory: sandbox.support)
        let realDirectory = try makeDirectory(sandbox.root.appendingPathComponent("real target"))
        let symlinked = try makeSymlink(
            sandbox.root.appendingPathComponent("linked bin"),
            to: realDirectory.path
        )
        let groupWritable = try makeDirectory(
            sandbox.root.appendingPathComponent("shared bin"),
            mode: 0o775
        )
        let appInternal = try makeDirectory(
            sandbox.appBundle.appendingPathComponent("Contents/Resources"),
            mode: 0o755
        )

        let inspection = await service.inspect(
            environment: makeEnvironment([
                symlinked.path,
                groupWritable.path,
                appInternal.path,
                sandbox.secondBin.path,
            ]),
            bundledCLIURL: sandbox.cli
        )

        // Only the last entry is eligible; app internals are never a destination.
        let preview = try #require(installPreview(inspection))
        #expect(preview.destinationPath == sandbox.secondBin.path)
        #expect(!exists(sandbox.link(in: realDirectory)))
        #expect(!exists(sandbox.link(in: groupWritable)))
        #expect(!exists(sandbox.link(in: appInternal)))

        // The bundle's own MacOS directory holds the bundled CLI, so it is a shadowing conflict
        // rather than merely an ineligible directory: a collision never falls back elsewhere.
        let shadowing = await service.inspect(
            environment: makeEnvironment([
                sandbox.cli.deletingLastPathComponent().path,
                sandbox.secondBin.path,
            ]),
            bundledCLIURL: sandbox.cli
        )
        #expect(blockedProblem(shadowing) == .collision([sandbox.cli.path]))
        #expect(!exists(sandbox.link(in: sandbox.secondBin)))
    }

    @Test func appInternalsAreRefusedThroughAliasesAndCaseSpellings() async throws {
        let sandbox = try makeSandbox("app-alias")
        let service = CLILinkService(applicationSupportDirectory: sandbox.support)
        let resources = try makeDirectory(
            sandbox.appBundle.appendingPathComponent("Contents/Resources"),
            mode: 0o755
        )
        // An ancestor symlink that points straight at the app's Contents, exactly as reported.
        let alias = try makeSymlink(
            sandbox.root.appendingPathComponent("contents alias"),
            to: sandbox.appBundle.appendingPathComponent("Contents").path
        )
        let aliased = await service.inspect(
            environment: makeEnvironment([
                alias.path.appending("/Resources"),
                sandbox.secondBin.path,
            ]),
            bundledCLIURL: sandbox.cli
        )
        let preview = try #require(installPreview(aliased))
        #expect(preview.destinationPath == sandbox.secondBin.path)
        #expect(!exists(sandbox.link(in: resources)))

        // The alias alone leaves nothing safe, so installation is refused outright.
        let onlyAlias = await service.inspect(
            environment: makeEnvironment([alias.path.appending("/Resources")]),
            bundledCLIURL: sandbox.cli
        )
        guard case .noSafeDirectory = try #require(blockedProblem(onlyAlias)) else {
            Issue.record("expected a no-safe-directory refusal for the app alias")
            return
        }

        // A case spelling of the same directory inside the app is refused too: whether the volume
        // resolves it or not, it is never a destination.
        let upper = sandbox.appBundle.path + "/CONTENTS/Resources"
        let caseSpelling = await service.inspect(
            environment: makeEnvironment([upper]),
            bundledCLIURL: sandbox.cli
        )
        guard case .noSafeDirectory = try #require(blockedProblem(caseSpelling)) else {
            Issue.record("expected a no-safe-directory refusal for a case alias")
            return
        }
        #expect(!exists(sandbox.link(in: resources)))
        #expect(!exists(sandbox.proofDirectory))
    }

    // MARK: Confirmation binding

    @Test func replacedDestinationDirectoryInvalidatesThePreview() async throws {
        let sandbox = try makeSandbox("stale-directory")
        let service = CLILinkService(applicationSupportDirectory: sandbox.support)
        let environment = makeEnvironment([sandbox.firstBin.path])
        let preview = try #require(installPreview(
            await service.inspect(environment: environment, bundledCLIURL: sandbox.cli)
        ))
        try FileManager.default.moveItem(
            at: sandbox.firstBin,
            to: sandbox.root.appendingPathComponent("first bin moved")
        )
        try makeDirectory(sandbox.firstBin)
        let before = snapshot(sandbox.root)

        let outcome = await service.install(preview, environment: environment, bundledCLIURL: sandbox.cli)

        guard case .stalePreview = try #require(refusedProblem(outcome)) else {
            Issue.record("expected a stale preview refusal")
            return
        }
        #expect(!exists(sandbox.link(in: sandbox.firstBin)))
        #expect(!exists(sandbox.proofDirectory))
        #expect(snapshot(sandbox.root) == before)
    }

    @Test func symlinkedDestinationSubstitutionInvalidatesThePreview() async throws {
        let sandbox = try makeSandbox("substituted-directory")
        let service = CLILinkService(applicationSupportDirectory: sandbox.support)
        let environment = makeEnvironment([sandbox.firstBin.path, sandbox.secondBin.path])
        let preview = try #require(installPreview(
            await service.inspect(environment: environment, bundledCLIURL: sandbox.cli)
        ))
        let elsewhere = try makeDirectory(sandbox.root.appendingPathComponent("elsewhere"))
        try FileManager.default.moveItem(
            at: sandbox.firstBin,
            to: sandbox.root.appendingPathComponent("first bin moved")
        )
        try makeSymlink(sandbox.firstBin, to: elsewhere.path)

        let outcome = await service.install(preview, environment: environment, bundledCLIURL: sandbox.cli)

        guard case .stalePreview = try #require(refusedProblem(outcome)) else {
            Issue.record("expected a stale preview refusal, got \(String(describing: outcome))")
            return
        }
        #expect(!exists(sandbox.link(in: elsewhere)))
        #expect(!exists(sandbox.link(in: sandbox.secondBin)))
        #expect(!exists(sandbox.proofDirectory))
    }

    @Test func replacedTargetInvalidatesThePreview() async throws {
        let sandbox = try makeSandbox("stale-target")
        let service = CLILinkService(applicationSupportDirectory: sandbox.support)
        let environment = makeEnvironment([sandbox.firstBin.path])
        let preview = try #require(installPreview(
            await service.inspect(environment: environment, bundledCLIURL: sandbox.cli)
        ))
        // Same bytes, same mode, new inode: the shown executable is not the one there now.
        try FileManager.default.removeItem(at: sandbox.cli)
        try makeFile(sandbox.cli, bytes: "#!/bin/sh\nexit 0\n", mode: 0o755)

        let outcome = await service.install(preview, environment: environment, bundledCLIURL: sandbox.cli)

        guard case .stalePreview = try #require(refusedProblem(outcome)) else {
            Issue.record("expected a stale preview refusal")
            return
        }
        #expect(!exists(sandbox.proofDirectory))
    }

    // MARK: Removal

    @Test func removalWorksOffPathAndAfterTheAppMoved() async throws {
        let fixture = try await installFixture("moved-app")
        let sandbox = fixture.sandbox
        let movedBundle = sandbox.root.appendingPathComponent("Agent Lens Moved.app")
        try FileManager.default.moveItem(at: sandbox.appBundle, to: movedBundle)
        let movedTarget = movedBundle.appendingPathComponent("Contents/MacOS/agent-lens")
        let targetBytes = try #require(bytes(movedTarget))

        // The recorded target no longer exists, and the destination is no longer on PATH.
        let inspection = await fixture.service.inspect(
            environment: makeEnvironment([sandbox.secondBin.path]),
            bundledCLIURL: movedTarget
        )
        let link = try #require(installedLink(inspection))
        #expect(link.isDangling)
        #expect(!link.isOnPath)
        #expect(link.linkPath == fixture.installed.linkPath)
        // No automatic retarget or repair: the recorded target is still exactly what it was.
        #expect(linkTarget(sandbox.link(in: sandbox.firstBin)) == fixture.installed.targetPath)

        let report = try requireReport(await fixture.service.remove(link.removal))

        #expect(report.linkPath == fixture.installed.linkPath)
        #expect(report.targetPath == fixture.installed.targetPath)
        #expect(report.residualProofPath == nil)
        #expect(!exists(sandbox.link(in: sandbox.firstBin)))
        #expect(!exists(sandbox.witness))
        #expect(!exists(sandbox.receipt))
        #expect(bytes(movedTarget) == targetBytes)
        // A second removal has nothing recorded to act on.
        #expect(refusedProblem(await fixture.service.remove(link.removal)) != nil)
    }

    @Test func removalNeverTouchesTheTargetAndExplainsWhatChanged() async throws {
        let fixture = try await installFixture("guidance")
        let sandbox = fixture.sandbox
        let targetBytes = try #require(bytes(sandbox.cli))
        let targetInode = try #require(inode(sandbox.cli))

        let report = try requireReport(await fixture.service.remove(fixture.installed.removal))

        #expect(report.guidance.contains(fixture.installed.linkPath))
        #expect(report.guidance.contains("unchanged"))
        #expect(bytes(sandbox.cli) == targetBytes)
        #expect(inode(sandbox.cli) == targetInode)
        #expect(!exists(sandbox.link(in: sandbox.firstBin)))
    }

    @Test func removalRefusesAReplacedLinkEvenWhenItIsIdentical() async throws {
        for kind in ["identical link", "different link", "regular file", "directory"] {
            let label = "replace-" + kind.replacingOccurrences(of: " ", with: "-")
            let fixture = try await installFixture(label)
            let sandbox = fixture.sandbox
            let entry = sandbox.link(in: sandbox.firstBin)
            try FileManager.default.removeItem(at: entry)
            switch kind {
            case "identical link":
                try makeSymlink(entry, to: fixture.installed.targetPath)
            case "different link":
                try makeSymlink(entry, to: sandbox.root.appendingPathComponent("elsewhere").path)
            case "regular file":
                try makeFile(entry, bytes: "replacement\n", mode: 0o755)
            default:
                try makeDirectory(entry)
            }
            let replacementInode = try #require(inode(entry))
            let targetBytes = try #require(bytes(sandbox.cli))
            let before = snapshot(sandbox.root)

            let inspection = await fixture.service.inspect(
                environment: makeEnvironment([sandbox.firstBin.path]),
                bundledCLIURL: sandbox.cli
            )
            guard case .replacedLink = try #require(blockedProblem(inspection)) else {
                Issue.record("expected a replaced-link inspection refusal for \(kind)")
                continue
            }
            let outcome = await fixture.service.remove(fixture.installed.removal)
            guard case .replacedLink = try #require(refusedProblem(outcome)) else {
                Issue.record("expected a replaced-link removal refusal for \(kind)")
                continue
            }
            #expect(inode(entry) == replacementInode, "kind: \(kind)")
            #expect(bytes(sandbox.cli) == targetBytes, "kind: \(kind)")
            #expect(snapshot(sandbox.root) == before, "kind: \(kind)")
        }
    }

    @Test func removalRefusesAReplacedDestinationDirectory() async throws {
        let fixture = try await installFixture("replace-directory")
        let sandbox = fixture.sandbox
        let moved = sandbox.root.appendingPathComponent("first bin moved")
        try FileManager.default.moveItem(at: sandbox.firstBin, to: moved)
        try makeDirectory(sandbox.firstBin)
        let before = snapshot(sandbox.root)

        let outcome = await fixture.service.remove(fixture.installed.removal)

        guard case .replacedLink = try #require(refusedProblem(outcome)) else {
            Issue.record("expected a replaced-directory refusal")
            return
        }
        #expect(snapshot(sandbox.root) == before)
        #expect(linkTarget(sandbox.link(in: moved)) == fixture.installed.targetPath)
    }

    @Test func tamperedOrMissingProofIsRefusedAndPreserved() async throws {
        let kinds = [
            "garbage receipt",
            "oversized receipt",
            "missing witness",
            "symlinked receipt",
            "unknown key",
            "same-size edit",
        ]
        for kind in kinds {
            let label = "proof-" + kind.replacingOccurrences(of: " ", with: "-")
            let fixture = try await installFixture(label)
            let sandbox = fixture.sandbox
            let original = try #require(try? Data(contentsOf: sandbox.receipt))
            switch kind {
            case "garbage receipt":
                try Data("{\"version\":1".utf8).write(to: sandbox.receipt)
            case "oversized receipt":
                try FileManager.default.removeItem(at: sandbox.receipt)
                try makeFile(sandbox.receipt, bytes: String(repeating: "x", count: 8 * 1024))
            case "missing witness":
                try FileManager.default.removeItem(at: sandbox.witness)
            case "symlinked receipt":
                let innocent = try makeFile(sandbox.root.appendingPathComponent("innocent.json"))
                try FileManager.default.removeItem(at: sandbox.receipt)
                try makeSymlink(sandbox.receipt, to: innocent.path)
            case "unknown key":
                var object = try #require(
                    try JSONSerialization.jsonObject(with: original) as? [String: Any]
                )
                object["PATH"] = "/tmp"
                try JSONSerialization.data(withJSONObject: object).write(to: sandbox.receipt)
            default:
                // A same-size byte change: one digit of one number is different, nothing else.
                let text = try #require(String(data: original, encoding: .utf8))
                let marker = "\"witnessInode\":"
                let start = try #require(text.range(of: marker)?.upperBound)
                let digits = text[start...].prefix { $0.isNumber }
                let first = try #require(digits.first)
                let replacement = first == "1" ? "2" : "1"
                var edited = text
                edited.replaceSubrange(start..<text.index(after: start), with: replacement)
                let editedData = Data(edited.utf8)
                #expect(editedData.count == original.count)
                #expect(editedData != original)
                try editedData.write(to: sandbox.receipt)
            }
            let before = snapshot(sandbox.root)

            let inspection = await fixture.service.inspect(
                environment: makeEnvironment([sandbox.firstBin.path]),
                bundledCLIURL: sandbox.cli
            )
            guard case .invalidProof = try #require(blockedProblem(inspection)) else {
                Issue.record("expected invalid proof at inspection for \(kind)")
                continue
            }
            let outcome = await fixture.service.remove(fixture.installed.removal)
            guard case .invalidProof = try #require(refusedProblem(outcome)) else {
                Issue.record("expected invalid proof at removal for \(kind)")
                continue
            }
            #expect(snapshot(sandbox.root) == before, "kind: \(kind)")
            #expect(
                linkTarget(sandbox.link(in: sandbox.firstBin)) == fixture.installed.targetPath,
                "kind: \(kind)"
            )
        }
    }

    @Test func proofThatRedirectsOwnershipIntoPrivateStorageIsRefused() async throws {
        let fixture = try await installFixture("proof-redirected")
        let sandbox = fixture.sandbox
        let original = try #require(
            try? JSONSerialization.jsonObject(with: Data(contentsOf: sandbox.receipt)) as? [String: Any]
        )
        // A receipt that names the private witness directory as the public destination, with the
        // matching device and inode, must still be refused.
        let witnessInformation = try #require(status(sandbox.witnessDirectory, follow: true))
        var forged = original
        forged["destinationPath"] = sandbox.witnessDirectory.path
        forged["destinationDevice"] = UInt64(UInt32(bitPattern: witnessInformation.st_dev))
        forged["destinationInode"] = UInt64(witnessInformation.st_ino)
        forged["linkPath"] = sandbox.witnessDirectory.path + "/agent-lens"
        try JSONSerialization.data(withJSONObject: forged).write(to: sandbox.receipt)
        let before = snapshot(sandbox.root)

        let inspection = await fixture.service.inspect(
            environment: makeEnvironment([sandbox.firstBin.path]),
            bundledCLIURL: sandbox.cli
        )
        guard case .invalidProof = try #require(blockedProblem(inspection)) else {
            Issue.record("expected invalid proof for a receipt naming the witness directory")
            return
        }
        #expect(refusedProblem(await fixture.service.remove(fixture.installed.removal)) != nil)
        #expect(snapshot(sandbox.root) == before)
        #expect(exists(sandbox.witness))
        #expect(exists(sandbox.link(in: sandbox.firstBin)))

        // A receipt that other users could write is not proof either.
        let writable = try await installFixture("proof-writable-receipt")
        setMode(writable.sandbox.receipt, 0o666)
        defer { setMode(writable.sandbox.receipt, 0o600) }
        let writableBefore = snapshot(writable.sandbox.root)
        let writableInspection = await writable.service.inspect(
            environment: makeEnvironment([writable.sandbox.firstBin.path]),
            bundledCLIURL: writable.sandbox.cli
        )
        guard case .invalidProof = try #require(blockedProblem(writableInspection)) else {
            Issue.record("expected invalid proof for a writable receipt")
            return
        }
        #expect(writableBefore == snapshot(writable.sandbox.root))

        // An insecure witness directory is refused as well.
        let insecure = try await installFixture("proof-insecure-witness")
        setMode(insecure.sandbox.witnessDirectory, 0o755)
        defer { setMode(insecure.sandbox.witnessDirectory, 0o700) }
        let insecureBefore = snapshot(insecure.sandbox.root)
        let insecureInspection = await insecure.service.inspect(
            environment: makeEnvironment([insecure.sandbox.firstBin.path]),
            bundledCLIURL: insecure.sandbox.cli
        )
        guard case .invalidProof = try #require(blockedProblem(insecureInspection)) else {
            Issue.record("expected invalid proof for an insecure witness directory")
            return
        }
        #expect(insecureBefore == snapshot(insecure.sandbox.root))

        // An extra name for the witness inode means the recorded link count no longer adds up.
        let extended = try await installFixture("proof-extra-name")
        try makeDirectory(extended.sandbox.quarantine, mode: 0o700)
        let extra = extended.sandbox.quarantine.appendingPathComponent("extra-witness")
        let linked = extended.sandbox.witness.path.withCString { from in
            extra.path.withCString { to in linkat(AT_FDCWD, from, AT_FDCWD, to, 0) }
        }
        #expect(linked == 0)
        #expect(linkCount(extended.sandbox.witness) == 3)
        let extendedBefore = snapshot(extended.sandbox.root)
        let extendedInspection = await extended.service.inspect(
            environment: makeEnvironment([extended.sandbox.firstBin.path]),
            bundledCLIURL: extended.sandbox.cli
        )
        guard case .invalidProof = try #require(blockedProblem(extendedInspection)) else {
            Issue.record("expected invalid proof for an extra witness name")
            return
        }
        #expect(refusedProblem(await extended.service.remove(extended.installed.removal)) != nil)
        #expect(extendedBefore == snapshot(extended.sandbox.root))
    }

    @Test func aRenamedAndRelinkedSupportDirectoryIsRefused() async throws {
        let fixture = try await installFixture("support-redirect")
        let sandbox = fixture.sandbox
        let moved = sandbox.root.appendingPathComponent("Agent Lens moved")
        try FileManager.default.moveItem(at: sandbox.support, to: moved)
        try makeSymlink(sandbox.support, to: moved.path)
        let before = snapshot(sandbox.root)

        let inspection = await fixture.service.inspect(
            environment: makeEnvironment([sandbox.firstBin.path]),
            bundledCLIURL: sandbox.cli
        )
        guard case .invalidProof = try #require(blockedProblem(inspection)) else {
            Issue.record("expected an invalid-proof refusal for a redirected support directory")
            return
        }
        let outcome = await fixture.service.remove(fixture.installed.removal)
        #expect(refusedProblem(outcome) != nil)
        // Nothing was removed through the redirect: the link and its proof are untouched.
        #expect(snapshot(sandbox.root) == before)
        #expect(
            linkTarget(sandbox.link(in: sandbox.firstBin)) == fixture.installed.targetPath
        )
    }

    @Test func mutationBoundarySafeguardsRefuseUnsafeProofLocations() async throws {
        // A witness directory that is a symlink must never be followed, even when it looks right.
        let sandbox = try makeSandbox("boundary-witness")
        let service = CLILinkService(applicationSupportDirectory: sandbox.support)
        let environment = makeEnvironment([sandbox.firstBin.path])
        let preview = try #require(installPreview(
            await service.inspect(environment: environment, bundledCLIURL: sandbox.cli)
        ))
        let elsewhere = try makeDirectory(sandbox.root.appendingPathComponent("elsewhere"))
        try makeDirectory(sandbox.proofDirectory, mode: 0o700)
        try makeSymlink(sandbox.proofDirectory.appendingPathComponent("witness"), to: elsewhere.path)

        let outcome = await service.install(preview, environment: environment, bundledCLIURL: sandbox.cli)

        #expect(refusedProblem(outcome) != nil)
        #expect(!exists(sandbox.link(in: sandbox.firstBin)))
        #expect(!exists(elsewhere.appendingPathComponent("agent-lens")))

        // A proof directory that is a symlink cannot be published through either.
        let other = try makeSandbox("boundary-root")
        let otherService = CLILinkService(applicationSupportDirectory: other.support)
        let otherEnvironment = makeEnvironment([other.firstBin.path])
        let otherPreview = try #require(installPreview(
            await otherService.inspect(environment: otherEnvironment, bundledCLIURL: other.cli)
        ))
        let redirected = try makeDirectory(other.root.appendingPathComponent("redirected"), mode: 0o700)
        try makeSymlink(other.proofDirectory, to: redirected.path)

        let redirectedOutcome = await otherService.install(
            otherPreview,
            environment: otherEnvironment,
            bundledCLIURL: other.cli
        )

        #expect(refusedProblem(redirectedOutcome) != nil)
        #expect(!exists(other.link(in: other.firstBin)))
        #expect(!exists(redirected.appendingPathComponent("receipt-v1.json")))

        // A proof directory with group/other access is not private, so no link can be trusted.
        let insecure = try await installFixture("boundary-insecure")
        setMode(insecure.sandbox.proofDirectory, 0o755)
        defer { setMode(insecure.sandbox.proofDirectory, 0o700) }
        let insecureInspection = await insecure.service.inspect(
            environment: makeEnvironment([insecure.sandbox.firstBin.path]),
            bundledCLIURL: insecure.sandbox.cli
        )
        guard case .invalidProof = try #require(blockedProblem(insecureInspection)) else {
            Issue.record("expected invalid proof for an insecure private directory")
            return
        }
        #expect(refusedProblem(await insecure.service.remove(insecure.installed.removal)) != nil)
        #expect(
            linkTarget(insecure.sandbox.link(in: insecure.sandbox.firstBin))
                == insecure.installed.targetPath
        )
    }

    @Test func selectableDestinationsRejectTraversalControlCharactersAndHiddenLinks() async throws {
        let sandbox = try makeSandbox("destination-spellings")
        let service = CLILinkService(applicationSupportDirectory: sandbox.support)
        let real = try makeDirectory(sandbox.root.appendingPathComponent("real bin"))
        let linked = try makeSymlink(sandbox.root.appendingPathComponent("linked bin"), to: real.path)
        let spellings = [
            // A symbolic link whose last component is hidden behind a `/.`.
            linked.path + "/.",
            // Traversal, which can step over an alias.
            real.path + "/../real bin",
            // A control character.
            real.path + "\u{7}bin",
        ]
        let before = snapshot(sandbox.root)

        for spelling in spellings {
            let inspection = await service.inspect(
                environment: makeEnvironment([spelling]),
                bundledCLIURL: sandbox.cli
            )
            guard case .noSafeDirectory = try #require(blockedProblem(inspection)) else {
                Issue.record("expected an ineligible destination for \(spelling)")
                continue
            }
        }
        #expect(!exists(sandbox.link(in: real)))
        #expect(!exists(sandbox.proofDirectory))
        #expect(snapshot(sandbox.root) == before)

        // With a valid entry after them, the clean directory wins and nothing is written elsewhere.
        let mixed = await service.inspect(
            environment: makeEnvironment(spellings + [sandbox.firstBin.path]),
            bundledCLIURL: sandbox.cli
        )
        let preview = try #require(installPreview(mixed))
        #expect(preview.destinationPath == sandbox.firstBin.path)
        _ = await service.install(preview, environment: makeEnvironment([
            sandbox.firstBin.path,
        ]), bundledCLIURL: sandbox.cli)
        #expect(!exists(sandbox.link(in: real)))
        #expect(linkTarget(sandbox.link(in: sandbox.firstBin)) == sandbox.cli.path)
    }

    @Test func aUserSymbolicLinkAboveTheDestinationIsNeverADestination() async throws {
        let sandbox = try makeSandbox("destination-ancestor-link")
        let service = CLILinkService(applicationSupportDirectory: sandbox.support)
        // A user-created link to the fixture root is not an OS alias: however the kernel spells what a
        // shell would search, a redirect above the bin is never accepted as a destination.
        let alias = try makeSymlink(
            sandbox.root.appendingPathComponent("root alias"),
            to: sandbox.root.path
        )
        let before = snapshot(sandbox.root)

        let alone = await service.inspect(
            environment: makeEnvironment([alias.path + "/first bin"]),
            bundledCLIURL: sandbox.cli
        )
        guard case .noSafeDirectory = try #require(blockedProblem(alone)) else {
            Issue.record("expected a no-safe-directory refusal below a user-created link")
            return
        }
        #expect(!exists(sandbox.link(in: sandbox.firstBin)))
        #expect(snapshot(sandbox.root) == before)

        // With a clean entry after it, the clean directory wins and the aliased one gets nothing.
        let environment = makeEnvironment([
            alias.path + "/first bin",
            sandbox.secondBin.path,
        ])
        let mixed = await service.inspect(environment: environment, bundledCLIURL: sandbox.cli)
        let preview = try #require(installPreview(mixed))
        #expect(preview.destinationPath == sandbox.secondBin.path)

        let installed = try #require(installedLink(
            await service.install(preview, environment: environment, bundledCLIURL: sandbox.cli)
        ))
        #expect(installed.linkPath == sandbox.link(in: sandbox.secondBin).path)
        #expect(!exists(sandbox.link(in: sandbox.firstBin)))
        // One published name only: the aliased spelling did not create a second directory or link.
        #expect(directoryEntries(alias).sorted() == directoryEntries(sandbox.root).sorted())
    }

    @Test func aVerifiedSystemAliasAboveTheDestinationStillWorks() async throws {
        let sandbox = try makeSandbox("destination-system-alias")
        let service = CLILinkService(applicationSupportDirectory: sandbox.support)
        // Every macOS temporary root lives below `/private/tmp` or `/private/var`, so the fixture is
        // reachable through a genuine system alias. Those two are the only links the walk crosses.
        let aliases = [("/private/tmp/", "/tmp/"), ("/private/var/", "/var/")]
        guard let (physical, alias) = aliases.first(where: { sandbox.firstBin.path.hasPrefix($0.0) }) else {
            Issue.record("the fixture root is not below a verified system alias, so the alias rule cannot be exercised")
            return
        }
        let aliased = alias + sandbox.firstBin.path.dropFirst(physical.count)
        let environment = makeEnvironment([aliased + "/"])

        let preview = try #require(installPreview(
            await service.inspect(environment: environment, bundledCLIURL: sandbox.cli)
        ))
        // The recorded destination is the kernel's physical path, not the alias spelling.
        #expect(preview.destinationPath == sandbox.firstBin.path)

        let installed = try #require(installedLink(
            await service.install(preview, environment: environment, bundledCLIURL: sandbox.cli)
        ))
        #expect(installed.isOnPath)
        #expect(linkTarget(sandbox.link(in: sandbox.firstBin)) == sandbox.cli.path)
    }

    @Test func anInstalledDestinationOnPathIsRecognisedThroughEquivalentSpellings() async throws {
        let fixture = try await installFixture("onpath-spellings")
        let sandbox = fixture.sandbox
        let alias = try makeSymlink(
            sandbox.root.appendingPathComponent("first bin alias"),
            to: sandbox.firstBin.path
        )
        var entries = [
            sandbox.firstBin.path + "/",
            sandbox.firstBin.path + "/.",
            sandbox.root.path + "//first bin",
            alias.path,
            sandbox.secondBin.path,
        ]
        // A case variant of the same directory, where this volume resolves one.
        let upperCase = sandbox.root.appendingPathComponent("FIRST BIN")
        if exists(upperCase) { entries.append(upperCase.path) }

        let inspection = await fixture.service.inspect(
            environment: makeEnvironment(entries),
            bundledCLIURL: sandbox.cli
        )
        let link = try #require(installedLink(inspection))
        // A trailing slash, a trailing dot, a repeated separator, a final alias and a case variant
        // all name the directory a shell would search, so the opened identity matches.
        #expect(link.isOnPath)
        #expect(!link.isDangling)

        // A different directory on PATH is not the recorded one, however it is spelled.
        let offPath = await fixture.service.inspect(
            environment: makeEnvironment([sandbox.secondBin.path, sandbox.secondBin.path + "/."]),
            bundledCLIURL: sandbox.cli
        )
        #expect(installedLink(offPath)?.isOnPath == false)
    }

    @Test func aCaseVariantPathEntryUsesTheKernelPhysicalDestination() async throws {
        let sandbox = try makeSandbox("case-variant")
        let service = CLILinkService(applicationSupportDirectory: sandbox.support)
        let upperCase = sandbox.root.appendingPathComponent("FIRST BIN", isDirectory: true)
        // The same directory, in a case the volume may or may not distinguish.
        let environment = makeEnvironment([upperCase.path, sandbox.secondBin.path])
        let before = snapshot(sandbox.root)

        let inspection = await service.inspect(environment: environment, bundledCLIURL: sandbox.cli)

        guard exists(upperCase) else {
            // A case-sensitive volume: the variant is an ordinary absent entry. It is never created
            // and never a destination, and the next real directory is offered.
            let preview = try #require(installPreview(inspection))
            #expect(preview.destinationPath == sandbox.secondBin.path)
            #expect(!exists(sandbox.link(in: sandbox.firstBin)))
            #expect(snapshot(sandbox.root) == before)
            return
        }

        // A case-insensitive volume resolves the variant, so the first entry is the destination and
        // the kernel's own spelling is what is previewed, installed, inspected and removed.
        let preview = try #require(installPreview(inspection))
        #expect(preview.destinationPath == sandbox.firstBin.path)
        #expect(preview.linkPath == sandbox.link(in: sandbox.firstBin).path)
        #expect(snapshot(sandbox.root) == before)

        let installed = try #require(installedLink(
            await service.install(preview, environment: environment, bundledCLIURL: sandbox.cli)
        ))
        #expect(installed.destinationPath == sandbox.firstBin.path)
        #expect(installed.linkPath == sandbox.link(in: sandbox.firstBin).path)
        #expect(linkTarget(sandbox.link(in: sandbox.firstBin)) == sandbox.cli.path)
        #expect(installed.isOnPath)
        #expect(!installed.isDangling)

        // Inspecting through the same variant is read-only and finds exactly the recorded link.
        let revalidated = try #require(installedLink(
            await service.inspect(environment: environment, bundledCLIURL: sandbox.cli)
        ))
        #expect(revalidated == installed)

        let report = try requireReport(await service.remove(revalidated.removal))
        #expect(report.linkPath == installed.linkPath)
        #expect(!exists(sandbox.link(in: sandbox.firstBin)))
        #expect(!exists(sandbox.witness))
        #expect(!exists(sandbox.receipt))
    }

    @Test func aPathEntryInsideThePrivateStorageTreeIsRefusedForEverySpelling() async throws {
        let spellings: [(String, (Sandbox) throws -> String)] = [
            ("existing empty witness", { sandbox in
                try makeDirectory(sandbox.proofDirectory, mode: 0o700)
                try makeDirectory(sandbox.witnessDirectory, mode: 0o700)
                return sandbox.witnessDirectory.path
            }),
            ("existing alias of the witness", { sandbox in
                try makeDirectory(sandbox.proofDirectory, mode: 0o700)
                try makeDirectory(sandbox.witnessDirectory, mode: 0o700)
                return try makeSymlink(
                    sandbox.root.appendingPathComponent("witness alias"),
                    to: sandbox.witnessDirectory.path
                ).path
            }),
            ("dangling alias to the future witness", { sandbox in
                try makeSymlink(
                    sandbox.root.appendingPathComponent("future alias"),
                    to: sandbox.witness.path
                ).path
            }),
            ("trailing dot on the witness", { sandbox in
                try makeDirectory(sandbox.proofDirectory, mode: 0o700)
                try makeDirectory(sandbox.witnessDirectory, mode: 0o700)
                return sandbox.witnessDirectory.path + "/."
            }),
            ("traversal to the future witness", { sandbox in
                sandbox.root
                    .appendingPathComponent(
                        "first bin/../Application Support/Agent Lens/CLILink/witness"
                    )
                    .path
            }),
        ]
        for (label, makeEntry) in spellings {
            let sandbox = try makeSandbox(
                "private-overlap-" + label.replacingOccurrences(of: " ", with: "-")
            )
            let service = CLILinkService(applicationSupportDirectory: sandbox.support)
            let entry = try makeEntry(sandbox)
            let environment = makeEnvironment([entry, sandbox.firstBin.path])
            let before = snapshot(sandbox.root)

            let inspection = await service.inspect(environment: environment, bundledCLIURL: sandbox.cli)
            guard case .privatePathEntry(let message) = try #require(blockedProblem(inspection)) else {
                Issue.record("expected a private-PATH-entry refusal for \(label)")
                continue
            }
            #expect(message.contains(entry), "label: \(label)")

            // A preview obtained from a clean PATH cannot be mutated into a second visible command.
            if let preview = installPreview(
                await service.inspect(
                    environment: makeEnvironment([sandbox.firstBin.path]),
                    bundledCLIURL: sandbox.cli
                )
            ) {
                let outcome = await service.install(
                    preview,
                    environment: environment,
                    bundledCLIURL: sandbox.cli
                )
                guard case .privatePathEntry = try #require(refusedProblem(outcome)) else {
                    Issue.record("expected the install to refuse the overlapping PATH for \(label)")
                    continue
                }
                #expect(refusal(outcome)?.residualProofPaths == [], "label: \(label)")
            } else {
                Issue.record("the clean PATH was not installable for \(label)")
            }

            // Neither the link nor any missing directory of the overlap appeared.
            #expect(!exists(sandbox.link(in: sandbox.firstBin)), "label: \(label)")
            #expect(!exists(sandbox.witness), "label: \(label)")
            #expect(!exists(sandbox.receipt), "label: \(label)")
            #expect(snapshot(sandbox.root) == before, "label: \(label)")
        }
    }

    @Test func aControlCharacterEntryIsScannedButNeverADestination() async throws {
        let sandbox = try makeSandbox("control-entry")
        let odd = try makeDirectory(sandbox.root.appendingPathComponent("odd\u{7}bin"))
        let service = CLILinkService(applicationSupportDirectory: sandbox.support)
        let environment = makeEnvironment([odd.path, sandbox.firstBin.path])
        let before = snapshot(sandbox.root)

        let preview = try #require(installPreview(
            await service.inspect(environment: environment, bundledCLIURL: sandbox.cli)
        ))

        // Eligibility stays strict: such a spelling is never chosen, and the next entry is.
        #expect(preview.destinationPath == sandbox.firstBin.path)
        #expect(!exists(sandbox.link(in: odd)))
        #expect(snapshot(sandbox.root) == before)
    }

    @Test func aDanglingAliasWithAControlCharacterIsStillAStorageOverlap() async throws {
        let sandbox = try makeSandbox("control-alias")
        let service = CLILinkService(applicationSupportDirectory: sandbox.support)
        // A link whose own name ends in a control character, pointing exactly where the witness is
        // about to be created: resolving that spelling is the only way to see the overlap.
        let alias = try makeSymlink(
            sandbox.root.appendingPathComponent("control\u{7}"),
            to: sandbox.witness.path
        )
        let environment = makeEnvironment([alias.path, sandbox.firstBin.path])
        let before = snapshot(sandbox.root)

        let inspection = await service.inspect(environment: environment, bundledCLIURL: sandbox.cli)

        guard case .privatePathEntry(let message) = try #require(blockedProblem(inspection)) else {
            Issue.record("expected a private-PATH-entry refusal for a control-character alias")
            return
        }
        #expect(message.contains(alias.path))
        // Neither the PATH entry nor the private tree behind it appeared.
        #expect(!exists(sandbox.witness))
        #expect(!exists(sandbox.proofDirectory))
        #expect(!exists(sandbox.link(in: sandbox.firstBin)))
        #expect(snapshot(sandbox.root) == before)

        // A preview taken from a clean PATH cannot publish once the environment holds the alias.
        let preview = try #require(installPreview(
            await service.inspect(
                environment: makeEnvironment([sandbox.firstBin.path]),
                bundledCLIURL: sandbox.cli
            )
        ))
        let outcome = await service.install(
            preview,
            environment: environment,
            bundledCLIURL: sandbox.cli
        )
        guard case .privatePathEntry = try #require(refusedProblem(outcome)) else {
            Issue.record("expected the install to refuse the control-character alias")
            return
        }
        #expect(refusal(outcome)?.residualProofPaths == [])
        #expect(!exists(sandbox.witness))
        #expect(!exists(sandbox.proofDirectory))
        #expect(!exists(sandbox.link(in: sandbox.firstBin)))
        #expect(snapshot(sandbox.root) == before)
    }

    @Test func aUserSymbolicLinkAboveTheSupportLeafIsRefused() async throws {
        // The per-user Application Support parent is reached through a user-created link: that is a
        // redirect, not an OS alias, so nothing is created and nothing is removed through it.
        let sandbox = try makeSandbox("support-ancestor-link", createSupportLeaf: false)
        let parent = sandbox.root.appendingPathComponent("Application Support")
        let realParent = sandbox.root.appendingPathComponent("real support")
        try FileManager.default.moveItem(at: parent, to: realParent)
        try makeSymlink(parent, to: realParent.path)
        let service = CLILinkService(applicationSupportDirectory: sandbox.support)
        let before = snapshot(sandbox.root)

        let inspection = await service.inspect(
            environment: makeEnvironment([sandbox.firstBin.path]),
            bundledCLIURL: sandbox.cli
        )

        guard case .invalidProof(let message) = try #require(blockedProblem(inspection)) else {
            Issue.record("expected a redirect refusal above the support leaf")
            return
        }
        #expect(message.contains("symbolic link"))
        #expect(!exists(sandbox.link(in: sandbox.firstBin)))
        #expect(!exists(realParent.appendingPathComponent("Agent Lens")))
        #expect(snapshot(sandbox.root) == before)

        // The same link introduced after a real install blocks removal and leaves the public link and
        // its proof exactly as they were.
        let fixture = try await installFixture("support-ancestor-link-removal")
        let installedSandbox = fixture.sandbox
        let installedParent = installedSandbox.root.appendingPathComponent("Application Support")
        let movedParent = installedSandbox.root.appendingPathComponent("support parent moved")
        try FileManager.default.moveItem(at: installedParent, to: movedParent)
        try makeSymlink(installedParent, to: movedParent.path)
        let afterInstall = snapshot(installedSandbox.root)

        let outcome = await fixture.service.remove(fixture.installed.removal)

        guard case .invalidProof = try #require(refusedProblem(outcome)) else {
            Issue.record("expected a redirect refusal for removal above the support leaf")
            return
        }
        #expect(snapshot(installedSandbox.root) == afterInstall)
        #expect(
            linkTarget(installedSandbox.link(in: installedSandbox.firstBin))
                == fixture.installed.targetPath
        )
    }

    @Test func aDeeplyNestedPathEntryInsideTheAppIsNeverADestination() async throws {
        let sandbox = try makeSandbox("deep-app-internal")
        let service = CLILinkService(applicationSupportDirectory: sandbox.support)
        var deep = try makeDirectory(
            sandbox.appBundle.appendingPathComponent("Contents/Resources")
        )
        // Deeper than any fixed ancestry bound: the check must still reach the bundle.
        for index in 0..<70 {
            deep = try makeDirectory(deep.appendingPathComponent("level\(index)"))
        }
        let before = snapshot(sandbox.root)

        let alone = await service.inspect(
            environment: makeEnvironment([deep.path]),
            bundledCLIURL: sandbox.cli
        )
        guard case .noSafeDirectory = try #require(blockedProblem(alone)) else {
            Issue.record("expected a no-safe-directory refusal inside the app bundle")
            return
        }
        #expect(!exists(sandbox.link(in: deep)))
        #expect(snapshot(sandbox.root) == before)

        let mixed = await service.inspect(
            environment: makeEnvironment([deep.path, sandbox.firstBin.path]),
            bundledCLIURL: sandbox.cli
        )
        let preview = try #require(installPreview(mixed))
        #expect(preview.destinationPath == sandbox.firstBin.path)
        #expect(!exists(sandbox.link(in: deep)))
    }

    @Test func anOwnerModeWithoutExecuteIsRefusedDespiteGroupExecute() async throws {
        guard geteuid() != 0 else { return }
        let sandbox = try makeSandbox("owner-mode-no-execute")
        // 0655: group and other may execute it, this user may not.
        setMode(sandbox.cli, 0o655)
        defer { setMode(sandbox.cli, 0o755) }
        let service = CLILinkService(applicationSupportDirectory: sandbox.support)
        let before = snapshot(sandbox.root)

        let inspection = await service.inspect(
            environment: makeEnvironment([sandbox.firstBin.path]),
            bundledCLIURL: sandbox.cli
        )

        guard case .unsafeTarget(let message) = try #require(blockedProblem(inspection)) else {
            Issue.record("expected an unsafe-target refusal for a file this user cannot execute")
            return
        }
        #expect(message.contains(sandbox.cli.path))
        #expect(!exists(sandbox.proofDirectory))
        #expect(snapshot(sandbox.root) == before)
    }

    // MARK: The private storage tree is never on PATH
    @Test func aPathEntryInsideThePrivateStorageTreeCreatesNothing() async throws {
        let sandbox = try makeSandbox("path-overlap", createSupportLeaf: false)
        let service = CLILinkService(applicationSupportDirectory: sandbox.support)
        let absent = sandbox.witness
        let environment = makeEnvironment([absent.path, sandbox.firstBin.path])
        let before = snapshot(sandbox.root)

        let inspection = await service.inspect(environment: environment, bundledCLIURL: sandbox.cli)

        guard case .privatePathEntry(let message) = try #require(blockedProblem(inspection)) else {
            Issue.record("expected a private-PATH-entry refusal for an absent witness directory")
            return
        }
        #expect(message.contains(absent.path))
        // Neither the PATH entry nor the app support leaf it would need was created.
        #expect(!exists(absent))
        #expect(!exists(sandbox.proofDirectory))
        #expect(!exists(sandbox.support))
        #expect(!exists(sandbox.link(in: sandbox.firstBin)))
        #expect(snapshot(sandbox.root) == before)

        // The same overlap reached through an ancestor alias is refused too, and an install that
        // was previewed from a clean PATH cannot become a mutation once the environment says so.
        let alias = try makeSymlink(
            sandbox.root.appendingPathComponent("root alias"),
            to: sandbox.root.path
        )
        let aliased = alias.path
            + "/Application Support/Agent Lens/CLILink/witness"
        let aliasedEnvironment = makeEnvironment([aliased, sandbox.firstBin.path])
        guard case .privatePathEntry = try #require(blockedProblem(
            await service.inspect(environment: aliasedEnvironment, bundledCLIURL: sandbox.cli)
        )) else {
            Issue.record("expected a private-PATH-entry refusal through an ancestor alias")
            return
        }

        let cleanEnvironment = makeEnvironment([
            sandbox.root.appendingPathComponent("Application Support").path,
            sandbox.secondBin.path,
        ])
        let preview = try #require(installPreview(
            await service.inspect(environment: cleanEnvironment, bundledCLIURL: sandbox.cli)
        ))
        // An ancestor of the private tree is never a destination either, even while the leaf is absent.
        #expect(preview.destinationPath == sandbox.secondBin.path)
        let outcome = await service.install(
            preview,
            environment: aliasedEnvironment,
            bundledCLIURL: sandbox.cli
        )
        guard case .privatePathEntry = try #require(refusedProblem(outcome)) else {
            Issue.record("expected the install to refuse the overlapping PATH")
            return
        }
        #expect(refusal(outcome)?.residualProofPaths == [])
        #expect(!exists(absent))
        #expect(!exists(sandbox.support))
        #expect(!exists(sandbox.link(in: sandbox.secondBin)))
    }

    @Test func anAppSupportLeafWritableByOthersIsRefusedWithoutWriting() async throws {
        let sandbox = try makeSandbox("insecure-leaf")
        setMode(sandbox.support, 0o777)
        defer { setMode(sandbox.support, 0o700) }
        let service = CLILinkService(applicationSupportDirectory: sandbox.support)
        let before = snapshot(sandbox.root)

        let inspection = await service.inspect(
            environment: makeEnvironment([sandbox.firstBin.path]),
            bundledCLIURL: sandbox.cli
        )

        guard case .invalidProof(let message) = try #require(blockedProblem(inspection)) else {
            Issue.record("expected an invalid-proof refusal for a shared app support leaf")
            return
        }
        #expect(message.contains("Application Support"))
        #expect(!exists(sandbox.proofDirectory))
        #expect(!exists(sandbox.link(in: sandbox.firstBin)))
        #expect(snapshot(sandbox.root) == before)
    }

    // MARK: Publication boundaries

    @Test func publicationFailureLeavesNoPublicLinkAndNoProof() async throws {
        let sandbox = try makeSandbox("publication-denied")
        var hooks = CLILinkTestHooks.none
        // The last public commit step is denied deterministically: the destination stops being
        // writable immediately before `linkat`.
        hooks.beforePublication = { destination in
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o555],
                ofItemAtPath: destination.path
            )
        }
        defer { setMode(sandbox.firstBin, 0o755) }
        let service = CLILinkService(applicationSupportDirectory: sandbox.support, hooks: hooks)
        let environment = makeEnvironment([sandbox.firstBin.path])
        let preview = try #require(installPreview(
            await service.inspect(environment: environment, bundledCLIURL: sandbox.cli)
        ))
        let targetBytes = try #require(bytes(sandbox.cli))

        let outcome = await service.install(preview, environment: environment, bundledCLIURL: sandbox.cli)

        let refusal = try #require(refusal(outcome))
        guard case .ioFailure(let message) = refusal.problem else {
            Issue.record("expected an I/O failure refusal, got \(refusal.problem)")
            return
        }
        #expect(message.contains(sandbox.firstBin.path))
        // Nothing became public, and this attempt's private artifacts were removed again.
        #expect(refusal.residualProofPaths == [])
        #expect(!exists(sandbox.link(in: sandbox.firstBin)))
        #expect(!exists(sandbox.witness))
        #expect(!exists(sandbox.receipt))
        #expect(bytes(sandbox.cli) == targetBytes)
    }

    @Test func publicationFailureReportsResidualProofItCouldNotRemove() async throws {
        let sandbox = try makeSandbox("publication-residual")
        var hooks = CLILinkTestHooks.none
        hooks.beforePublication = { destination in
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o555],
                ofItemAtPath: destination.path
            )
            // The private record cannot be cleaned up either.
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o555],
                ofItemAtPath: sandbox.proofDirectory.path
            )
        }
        defer {
            setMode(sandbox.firstBin, 0o755)
            setMode(sandbox.proofDirectory, 0o700)
        }
        let service = CLILinkService(applicationSupportDirectory: sandbox.support, hooks: hooks)
        let environment = makeEnvironment([sandbox.firstBin.path])
        let preview = try #require(installPreview(
            await service.inspect(environment: environment, bundledCLIURL: sandbox.cli)
        ))
        let outcome = await service.install(preview, environment: environment, bundledCLIURL: sandbox.cli)

        let refusal = try #require(refusal(outcome))
        guard case .ioFailure = refusal.problem else {
            Issue.record("expected an I/O failure refusal")
            return
        }
        // The public name never appeared, the witness was removed, and the receipt that could not be
        // removed is reported by its own path — never as "nothing happened".
        #expect(!exists(sandbox.link(in: sandbox.firstBin)))
        #expect(!exists(sandbox.witness))
        #expect(refusal.residualProofPaths == [sandbox.receipt.path])
        #expect(exists(sandbox.receipt))
    }

    @Test func aCapturedLinkThatWasReplacedIsRestoredWithoutBeingDeleted() async throws {
        let fixture = try await installFixture("capture-replaced")
        let sandbox = fixture.sandbox
        let replacement = sandbox.root.appendingPathComponent("replacement-target")
        let replacementInode = Box()
        // Between capturing the public name and rechecking the inode, the captured object is
        // replaced: the service must notice and put it back rather than delete it.
        let service = CLILinkService(
            applicationSupportDirectory: sandbox.support,
            hooks: CLILinkTestHooks(afterCapture: { stagedName in
                let staged = sandbox.quarantine.appendingPathComponent(stagedName)
                try? FileManager.default.removeItem(at: staged)
                try? FileManager.default.createSymbolicLink(
                    atPath: staged.path,
                    withDestinationPath: replacement.path
                )
                replacementInode.value = inode(staged)
            })
        )
        let witnessInode = try #require(inode(sandbox.witness))
        let receiptBytes = try #require(try? Data(contentsOf: sandbox.receipt))

        let outcome = await service.remove(fixture.installed.removal)
        let expectedReplacement = try #require(
            replacementInode.value,
            "the capture hook did not replace anything; outcome: \(String(describing: outcome))"
        )

        guard case .replacedLink = try #require(refusedProblem(outcome)) else {
            Issue.record("expected a replaced-link refusal, got \(String(describing: outcome))")
            return
        }
        // The replacement is restored to the public name, unchanged: nothing was deleted.
        let entry = sandbox.link(in: sandbox.firstBin)
        #expect(inode(entry) == expectedReplacement)
        #expect(linkTarget(entry) == replacement.path)
        #expect(directoryEntries(sandbox.quarantine).isEmpty)
        // The proof is untouched, so the recorded object could still be reviewed.
        #expect(inode(sandbox.witness) == witnessInode)
        #expect((try? Data(contentsOf: sandbox.receipt)) == receiptBytes)
    }

    // MARK: Concurrency and persistence

    @Test func publicationIsAbandonedWhenTheDestinationMovesBeforeTheLinkIsCreated() async throws {
        let sandbox = try makeSandbox("hook-destination-moved")
        let moved = sandbox.root.appendingPathComponent("first bin moved")
        var hooks = CLILinkTestHooks.none
        hooks.beforePublication = { _ in
            try? FileManager.default.moveItem(at: sandbox.firstBin, to: moved)
            _ = try? makeDirectory(sandbox.firstBin)
        }
        let service = CLILinkService(applicationSupportDirectory: sandbox.support, hooks: hooks)
        let environment = makeEnvironment([sandbox.firstBin.path])
        let preview = try #require(installPreview(
            await service.inspect(environment: environment, bundledCLIURL: sandbox.cli)
        ))
        let targetBytes = try #require(bytes(sandbox.cli))

        let outcome = await service.install(preview, environment: environment, bundledCLIURL: sandbox.cli)

        let refused = try #require(refusal(outcome))
        guard case .stalePreview = refused.problem else {
            Issue.record("expected a stale-preview refusal, got \(refused.problem)")
            return
        }
        // Nothing was published into either directory, and the private attempt was cleaned up.
        #expect(refused.residualProofPaths == [])
        #expect(!exists(sandbox.link(in: sandbox.firstBin)))
        #expect(!exists(moved.appendingPathComponent("agent-lens")))
        #expect(!exists(sandbox.witness))
        #expect(!exists(sandbox.receipt))
        #expect(bytes(sandbox.cli) == targetBytes)
    }

    @Test func publicationIsAbandonedWhenTheTargetMovesBeforeTheLinkIsCreated() async throws {
        let sandbox = try makeSandbox("hook-target-moved")
        let moved = sandbox.root.appendingPathComponent("moved-cli")
        var hooks = CLILinkTestHooks.none
        hooks.beforePublication = { _ in
            try? FileManager.default.moveItem(at: sandbox.cli, to: moved)
        }
        let service = CLILinkService(applicationSupportDirectory: sandbox.support, hooks: hooks)
        let environment = makeEnvironment([sandbox.firstBin.path])
        let preview = try #require(installPreview(
            await service.inspect(environment: environment, bundledCLIURL: sandbox.cli)
        ))
        let targetBytes = try #require(bytes(sandbox.cli))

        let outcome = await service.install(preview, environment: environment, bundledCLIURL: sandbox.cli)

        let refused = try #require(refusal(outcome))
        guard case .stalePreview = refused.problem else {
            Issue.record("expected a stale-preview refusal, got \(refused.problem)")
            return
        }
        // A dangling link is never published over a target that moved away.
        #expect(refused.residualProofPaths == [])
        #expect(!exists(sandbox.link(in: sandbox.firstBin)))
        #expect(!exists(sandbox.witness))
        #expect(!exists(sandbox.receipt))
        #expect(bytes(moved) == targetBytes)
    }

    @Test func publicationIsAbandonedWhenThePrivateChainIsRenamedBeforeTheLinkIsCreated() async throws {
        let sandbox = try makeSandbox("hook-chain-renamed")
        let renamed = sandbox.support.appendingPathComponent("CLILink.old")
        var hooks = CLILinkTestHooks.none
        hooks.beforePublication = { _ in
            try? FileManager.default.moveItem(at: sandbox.proofDirectory, to: renamed)
        }
        let service = CLILinkService(applicationSupportDirectory: sandbox.support, hooks: hooks)
        let environment = makeEnvironment([sandbox.firstBin.path])
        let preview = try #require(installPreview(
            await service.inspect(environment: environment, bundledCLIURL: sandbox.cli)
        ))
        let targetBytes = try #require(bytes(sandbox.cli))

        let outcome = await service.install(preview, environment: environment, bundledCLIURL: sandbox.cli)

        let refused = try #require(refusal(outcome))
        guard case .ioFailure = refused.problem else {
            Issue.record("expected an I/O failure refusal, got \(refused.problem)")
            return
        }
        // Nothing became public, and no ownership record exists at the expected location. This
        // attempt's own witness and receipt were removed by identity; the empty private directories
        // and the lock file are the honest remains of the abandoned attempt.
        #expect(!exists(sandbox.link(in: sandbox.firstBin)))
        #expect(!exists(sandbox.witness))
        #expect(!exists(sandbox.receipt))
        #expect(!exists(renamed.appendingPathComponent("witness/agent-lens")))
        #expect(!exists(renamed.appendingPathComponent("receipt-v1.json")))
        #expect(directoryEntries(renamed).sorted() == ["lock", "witness"])
        #expect(bytes(sandbox.cli) == targetBytes)
    }

    @Test func publicationIsAbandonedWhenTheChosenDirectoryBecomesSharedBeforeTheLinkIsCreated() async throws {
        let sandbox = try makeSandbox("hook-destination-shared")
        var hooks = CLILinkTestHooks.none
        hooks.beforePublication = { destination in
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o777],
                ofItemAtPath: destination.path
            )
        }
        defer { setMode(sandbox.firstBin, 0o755) }
        let service = CLILinkService(applicationSupportDirectory: sandbox.support, hooks: hooks)
        let environment = makeEnvironment([sandbox.firstBin.path])
        let preview = try #require(installPreview(
            await service.inspect(environment: environment, bundledCLIURL: sandbox.cli)
        ))

        let outcome = await service.install(preview, environment: environment, bundledCLIURL: sandbox.cli)

        let refused = try #require(refusal(outcome))
        guard case .ioFailure(let message) = refused.problem else {
            Issue.record("expected an I/O failure refusal for a shared destination, got \(refused.problem)")
            return
        }
        #expect(message.contains(sandbox.firstBin.path))
        // A directory anybody could write to is never published into, and the attempt is cleaned up.
        #expect(refused.residualProofPaths == [])
        #expect(!exists(sandbox.link(in: sandbox.firstBin)))
        #expect(!exists(sandbox.witness))
        #expect(!exists(sandbox.receipt))
        #expect(mode(sandbox.firstBin) == 0o777)
    }

    @Test func aReceiptReplacedDuringCaptureIsPreservedAndReported() async throws {
        let fixture = try await installFixture("capture-receipt-replaced")
        let sandbox = fixture.sandbox
        let originalBytes = try #require(try? Data(contentsOf: sandbox.receipt))
        let aside = sandbox.proofDirectory.appendingPathComponent("receipt-original.json")
        // Between capturing the public name and rechecking the proof, the receipt is moved aside and
        // a different regular file takes its name. Only the record this app verified may be deleted.
        let service = CLILinkService(
            applicationSupportDirectory: sandbox.support,
            hooks: CLILinkTestHooks(afterCapture: { _ in
                try? FileManager.default.moveItem(at: sandbox.receipt, to: aside)
                _ = try? makeFile(sandbox.receipt, bytes: "not-the-receipt\n", mode: 0o644)
            })
        )
        let sentinelInode = Box()
        let occupyingBytes = "not-the-receipt\n"

        let report = try requireReport(await service.remove(fixture.installed.removal))
        sentinelInode.value = inode(sandbox.receipt)

        let occupant = try #require(sentinelInode.value)
        #expect(report.residualProofPath == sandbox.receipt.path)
        #expect(report.guidance.contains(sandbox.receipt.path))
        #expect(report.guidance.contains("different file"))
        // The replacement is untouched, and the moved-away original is untouched as well.
        #expect(inode(sandbox.receipt) == occupant)
        #expect(bytes(sandbox.receipt) == occupyingBytes)
        #expect((try? Data(contentsOf: aside)) == originalBytes)
        // The link and its witness are gone: the removal itself still happened.
        #expect(!exists(sandbox.link(in: sandbox.firstBin)))
        #expect(!exists(sandbox.witness))
    }

    @Test func concurrentInstallsSerializeToOnePublishedLink() async throws {
        let sandbox = try makeSandbox("concurrent")
        let service = CLILinkService(applicationSupportDirectory: sandbox.support)
        let environment = makeEnvironment([sandbox.firstBin.path])
        let preview = try #require(installPreview(
            await service.inspect(environment: environment, bundledCLIURL: sandbox.cli)
        ))

        let outcomes = await withTaskGroup(of: CLILinkInstallOutcome.self) { group in
            for _ in 0..<4 {
                group.addTask {
                    await service.install(preview, environment: environment, bundledCLIURL: sandbox.cli)
                }
            }
            var results: [CLILinkInstallOutcome] = []
            for await outcome in group { results.append(outcome) }
            return results
        }

        let installed = outcomes.compactMap(installedLink)
        #expect(installed.count == outcomes.count)
        #expect(Set(installed.map(\.linkPath)) == [preview.linkPath])
        #expect(Set(installed.map(\.targetPath)) == [preview.targetPath])

        // Exactly one published name plus the private witness: no second link, no leftover staging.
        #expect(linkCount(sandbox.witness) == 2)
        #expect(linkTarget(sandbox.link(in: sandbox.firstBin)) == sandbox.cli.path)
        #expect(inode(sandbox.witness) == inode(sandbox.link(in: sandbox.firstBin)))
        #expect(directoryEntries(sandbox.quarantine).isEmpty)
        #expect(!exists(sandbox.link(in: sandbox.secondBin)))
    }

    @Test func twoServiceInstancesSerializeThroughTheSameLock() async throws {
        let sandbox = try makeSandbox("cross-instance")
        let first = CLILinkService(applicationSupportDirectory: sandbox.support)
        let second = CLILinkService(applicationSupportDirectory: sandbox.support)
        let environment = makeEnvironment([sandbox.firstBin.path])
        let preview = try #require(installPreview(
            await first.inspect(environment: environment, bundledCLIURL: sandbox.cli)
        ))

        async let one = first.install(preview, environment: environment, bundledCLIURL: sandbox.cli)
        async let two = second.install(preview, environment: environment, bundledCLIURL: sandbox.cli)
        let outcomes = await [one, two]

        let installed = outcomes.compactMap(installedLink)
        #expect(installed.count == outcomes.count, "both instances must admit one publication: \(outcomes)")
        #expect(Set(installed.map(\.linkPath)) == [preview.linkPath])
        #expect(linkCount(sandbox.witness) == 2)
        #expect(inode(sandbox.witness) == inode(sandbox.link(in: sandbox.firstBin)))
        #expect(directoryEntries(sandbox.quarantine).isEmpty)
    }

    @Test func aHeldLockRefusesAfterTheBoundedWindow() async throws {
        let sandbox = try makeSandbox("lock-held")
        try makeDirectory(sandbox.proofDirectory, mode: 0o700)
        let held = sandbox.lock.path.withCString {
            Darwin.open($0, O_RDWR | O_CREAT | O_CLOEXEC, mode_t(0o600))
        }
        #expect(held >= 0)
        defer { _ = Darwin.close(held) }
        #expect(flock(held, LOCK_EX | LOCK_NB) == 0)

        let service = CLILinkService(applicationSupportDirectory: sandbox.support)
        let environment = makeEnvironment([sandbox.firstBin.path])
        let preview = try #require(installPreview(
            await service.inspect(environment: environment, bundledCLIURL: sandbox.cli)
        ))

        let outcome = await service.install(preview, environment: environment, bundledCLIURL: sandbox.cli)

        guard case .ioFailure(let message) = try #require(refusedProblem(outcome)) else {
            Issue.record("expected an admission refusal while another instance holds the lock")
            return
        }
        #expect(message.contains("in progress"))
        #expect(!exists(sandbox.link(in: sandbox.firstBin)))
        #expect(!exists(sandbox.witness))
        #expect(!exists(sandbox.receipt))
        _ = flock(held, LOCK_UN)
    }

    @Test func proofPersistsIntoANewServiceInstance() async throws {
        let fixture = try await installFixture("persistence")
        let sandbox = fixture.sandbox
        let restarted = CLILinkService(applicationSupportDirectory: sandbox.support)

        let inspection = await restarted.inspect(
            environment: makeEnvironment([sandbox.firstBin.path]),
            bundledCLIURL: sandbox.cli
        )
        #expect(installedLink(inspection) == fixture.installed)

        let report = try requireReport(await restarted.remove(fixture.installed.removal))
        #expect(report.residualProofPath == nil)
        #expect(!exists(sandbox.link(in: sandbox.firstBin)))
    }

    // MARK: Failures stay honest

    @Test func ioFailureDuringRemovalLeavesTheLinkInPlace() async throws {
        guard geteuid() != 0 else { return }
        let fixture = try await installFixture("io-failure")
        let sandbox = fixture.sandbox
        setMode(sandbox.firstBin, 0o555)
        defer { setMode(sandbox.firstBin, 0o755) }
        let linkBefore = try #require(inode(sandbox.link(in: sandbox.firstBin)))
        let receiptBefore = try #require(try? Data(contentsOf: sandbox.receipt))
        let witnessBefore = try #require(inode(sandbox.witness))

        let outcome = await fixture.service.remove(fixture.installed.removal)

        guard case .ioFailure = try #require(refusedProblem(outcome)) else {
            Issue.record("expected an I/O failure refusal")
            return
        }
        // A removal attempt may create the empty private quarantine directory; the link, the
        // witness and the receipt are all untouched.
        #expect(inode(sandbox.link(in: sandbox.firstBin)) == linkBefore)
        #expect(linkTarget(sandbox.link(in: sandbox.firstBin)) == fixture.installed.targetPath)
        #expect(inode(sandbox.witness) == witnessBefore)
        #expect((try? Data(contentsOf: sandbox.receipt)) == receiptBefore)
        #expect(directoryEntries(sandbox.quarantine).isEmpty)
    }

    @Test func aDifferentVolumeIsRefusedWithApplicationSupportGuidance() async throws {
        let sandbox = try makeSandbox("volume")
        let deviceRoot = URL(fileURLWithPath: "/dev", isDirectory: true)
        guard let other = status(deviceRoot, follow: true),
              let local = status(sandbox.support, follow: true),
              other.st_dev != local.st_dev
        else {
            Issue.record("/dev is not a separate volume on this machine, so the same-volume rule cannot be exercised.")
            return
        }
        // Read-only inspection only: the fixture stays untouched and the /dev path is never created.
        let neverCreated = deviceRoot.appendingPathComponent("CLILinkServiceTests-\(UUID().uuidString)")
        let service = CLILinkService(applicationSupportDirectory: neverCreated)
        let before = snapshot(sandbox.root)

        let inspection = await service.inspect(
            environment: makeEnvironment([sandbox.firstBin.path]),
            bundledCLIURL: sandbox.cli
        )

        guard case .sameVolumeRequired(let message) = try #require(blockedProblem(inspection)) else {
            Issue.record("expected a same-volume refusal")
            return
        }
        #expect(message.contains("Application Support"))
        #expect(snapshot(sandbox.root) == before)
        #expect(!exists(neverCreated))
    }
}
