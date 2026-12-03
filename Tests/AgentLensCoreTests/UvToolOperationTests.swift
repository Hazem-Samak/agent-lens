// UvToolOperationTests — M14-D core uv Update/Uninstall contract.
//
// Every fixture is synthetic and test-owned: a scratch uv tool root, its managed shims, receipt,
// pyvenv, dist-info and base interpreter, plus scripted read-only and mutation runners. No real uv
// is invoked, no public network is used, and nothing outside the approved test scratch root is
// touched. The public-PyPI answer is produced by the same C probe parser the production path uses.

import CryptoKit
import Foundation
import Testing
@testable import AgentLensCore

// MARK: - Scratch fixtures

private func uvOpScratchRoot(_ label: String) throws -> URL {
    let environment = ProcessInfo.processInfo.environment
    guard let basePath = [environment["AGENT_LENS_TEST_SCRATCH"], environment["TMPDIR"]]
        .compactMap({ $0 })
        .first(where: { !$0.isEmpty })
    else {
        throw NSError(
            domain: "UvToolOperationTests", code: 1,
            userInfo: [NSLocalizedDescriptionKey: "no approved test scratch root"]
        )
    }
    let base = URL(fileURLWithPath: basePath, isDirectory: true).resolvingSymlinksInPath()
    let root = base.appendingPathComponent(
        "agentlens-m14d-uv-\(label)-\(UUID().uuidString)", isDirectory: true
    )
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    return root.resolvingSymlinksInPath()
}

private func uvOpWrite(_ url: URL, _ contents: String) throws {
    try FileManager.default.createDirectory(
        at: url.deletingLastPathComponent(), withIntermediateDirectories: true
    )
    try Data(contents.utf8).write(to: url)
}

private func uvOpWriteExecutable(_ url: URL, _ contents: String) throws {
    try uvOpWrite(url, contents)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
}

private func uvOpBase64URLSHA256(_ data: Data) -> String {
    Data(SHA256.hash(data: data))
        .base64EncodedString()
        .replacingOccurrences(of: "+", with: "-")
        .replacingOccurrences(of: "/", with: "_")
        .replacingOccurrences(of: "=", with: "")
}

private func uvOpRemoveIfPresent(_ url: URL) {
    var info = Darwin.stat()
    if url.path.withCString({ Darwin.lstat($0, &info) }) == 0 {
        try? FileManager.default.removeItem(at: url)
    }
}

private func uvOpReplaceLink(at link: URL, destination: String) throws {
    uvOpRemoveIfPresent(link)
    try FileManager.default.createDirectory(
        at: link.deletingLastPathComponent(), withIntermediateDirectories: true
    )
    try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: destination)
}

/// The same diagnostic with an incoherent selection: the rescan saw contradicting candidates
/// rather than a missing installation.
private func uvOpIncoherentDiagnostic(_ diagnostic: ToolPathDiagnostic) -> ToolPathDiagnostic {
    ToolPathDiagnostic(
        detectedTool: diagnostic.detectedTool,
        pathCandidates: diagnostic.pathCandidates,
        firstLiveCandidate: diagnostic.firstLiveCandidate,
        targetGroups: diagnostic.targetGroups,
        repeatedPathSlotCount: diagnostic.repeatedPathSlotCount,
        sameTargetAliasCount: diagnostic.sameTargetAliasCount,
        selection: .inconsistent("two candidates disagree"),
        shadowedInstallationCount: diagnostic.shadowedInstallationCount,
        installationVersions: diagnostic.installationVersions
    )
}

// MARK: - Mutable manager state

/// The scripted read-only answers. A test changes these where a real registry or manager would
/// have answered differently.
final class UvOpState: @unchecked Sendable {
    var releases: [(version: String, requiresPython: String?)] = [
        ("0.86.2", ">=3.10"),
        ("0.87.0", ">=3.10"),
    ]
    var pyPIFailure: CommandFailure?
    var pyPIStatus = 200
    var pyPIContentType = PyPIUpdateProbe.simpleMediaType
    var toolDirAnswer: String?
    var binDirAnswer: String?
    var rootQueryFailure: CommandFailure?
}

struct UvOpInvocation: Sendable {
    let executablePath: String
    let arguments: [String]
    let environment: [String: String]
    let currentDirectory: String?
    let timeout: TimeInterval
}

/// Deterministic read-only answers for `uv tool dir`, `uv tool dir --bin` and the C PyPI probe.
/// It never launches a real manager or a real network request.
final class UvOpQueryRunner: UpdateCommandRunner, @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [UvOpInvocation] = []
    private let toolDir: String
    private let binDir: String
    private let project: String
    private let state: UvOpState

    init(toolDir: String, binDir: String, project: String, state: UvOpState) {
        self.toolDir = toolDir
        self.binDir = binDir
        self.project = project
        self.state = state
    }

    var invocations: [UvOpInvocation] { lock.withLock { recorded } }
    var uvArguments: [[String]] {
        invocations.filter { $0.executablePath != "/usr/bin/curl" }.map(\.arguments)
    }
    var registryRequests: Int {
        invocations.filter { $0.executablePath == "/usr/bin/curl" }.count
    }

    func run(
        executablePath: String,
        arguments: [String],
        environment: [String: String],
        timeout: TimeInterval
    ) async -> CommandOutcome {
        lock.withLock {
            recorded.append(UvOpInvocation(
                executablePath: executablePath,
                arguments: arguments,
                environment: environment,
                currentDirectory: nil,
                timeout: timeout
            ))
        }
        if executablePath == "/usr/bin/curl" {
            if let failure = state.pyPIFailure { return .failure(failure) }
            return .success(Self.pyPIResponse(
                project: project,
                releases: state.releases,
                status: state.pyPIStatus,
                contentType: state.pyPIContentType
            ))
        }
        if let failure = state.rootQueryFailure { return .failure(failure) }
        if arguments == ["tool", "dir"] {
            return .success(Data(((state.toolDirAnswer ?? toolDir) + "\n").utf8))
        }
        if arguments == ["tool", "dir", "--bin"] {
            return .success(Data(((state.binDirAnswer ?? binDir) + "\n").utf8))
        }
        return .failure(.spawnFailure)
    }

    static func pyPIResponse(
        project: String,
        releases: [(version: String, requiresPython: String?)],
        status: Int = 200,
        contentType: String = PyPIUpdateProbe.simpleMediaType
    ) -> Data {
        let distribution = project.replacingOccurrences(of: "-", with: "_")
        var files: [[String: Any]] = []
        for release in releases {
            var file: [String: Any] = [
                "filename": "\(distribution)-\(release.version)-py3-none-any.whl",
                "yanked": false,
            ]
            if let requiresPython = release.requiresPython {
                file["requires-python"] = requiresPython
            }
            files.append(file)
        }
        let root: [String: Any] = [
            "meta": ["api-version": "1.0"],
            "name": project,
            "files": files,
        ]
        var data = (try? JSONSerialization.data(withJSONObject: root, options: [.sortedKeys]))
            ?? Data()
        data.append(Data("\n\(status)\t\(contentType)\n".utf8))
        return data
    }
}

/// A deterministic scripted mutation process. `onLaunch` applies the mutation's observable effect
/// at the exact point the process would have run it.
final class UvOpMutationRunner: OperationCommandRunner, @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [UvOpInvocation] = []
    let result: OperationCommandResult
    let onLaunch: @Sendable () -> Void

    init(
        result: OperationCommandResult = OperationCommandResult(
            stdout: Data(), stderr: Data(),
            stdoutTruncated: false, stderrTruncated: false,
            exitStatus: 0, processStarted: true,
            timedOut: false, cancelled: false, cleanupWarning: false
        ),
        onLaunch: @escaping @Sendable () -> Void = {}
    ) {
        self.result = result
        self.onLaunch = onLaunch
    }

    var invocations: [UvOpInvocation] { lock.withLock { recorded } }

    func run(
        executablePath: String,
        arguments: [String],
        environment: [String: String],
        currentDirectory: String,
        timeout: TimeInterval
    ) async -> OperationCommandResult {
        lock.withLock {
            recorded.append(UvOpInvocation(
                executablePath: executablePath,
                arguments: arguments,
                environment: environment,
                currentDirectory: currentDirectory,
                timeout: timeout
            ))
        }
        onLaunch()
        return result
    }
}

// MARK: - The disposable installation

enum UvOpIndexMode {
    case publicPyPI
    case customIndex
    case unknown
    case directSource
}

enum UvOpInterpreterMode {
    case linkedToBase
    case copiedInsideEnvironment
}

private let uvOpHelperScript = "aider-helper"

struct UvOpFixture: Sendable {
    let root: URL
    let toolDir: URL
    let binDir: URL
    let managerDir: URL
    let manager: URL
    let basePrefix: URL
    let baseBin: URL
    let baseInterpreter: URL
    let envRoot: URL
    let envBin: URL
    let sitePackages: URL
    let distInfo: URL
    let state: UvOpState

    let packageName = "aider-chat"
    let executableName = "aider"
    let project = "aider-chat"

    init(
        _ label: String,
        installedVersion: String = "0.86.2",
        requiresPython: String = ">=3.10",
        indexMode: UvOpIndexMode = .publicPyPI,
        primarySpecifier: String? = nil,
        additionalRequirements: [String] = [],
        managedScripts: [String] = ["aider", uvOpHelperScript],
        interpreterMode: UvOpInterpreterMode = .linkedToBase,
        pyvenvHomeOverride: String? = nil,
        environmentDirectoryName: String? = nil
    ) throws {
        root = try uvOpScratchRoot(label)
        toolDir = root.appendingPathComponent("tools", isDirectory: true)
        binDir = root.appendingPathComponent("bin", isDirectory: true)
        managerDir = root.appendingPathComponent("manager-bin", isDirectory: true)
        manager = managerDir.appendingPathComponent("uv", isDirectory: false)
        basePrefix = root.appendingPathComponent("python-base", isDirectory: true)
        baseBin = basePrefix.appendingPathComponent("bin", isDirectory: true)
        baseInterpreter = baseBin.appendingPathComponent("python3.15", isDirectory: false)
        envRoot = toolDir.appendingPathComponent(
            environmentDirectoryName ?? "aider-chat", isDirectory: true
        )
        envBin = envRoot.appendingPathComponent("bin", isDirectory: true)
        sitePackages = envRoot.appendingPathComponent("lib/python3.15/site-packages", isDirectory: true)
        distInfo = sitePackages.appendingPathComponent(
            "aider_chat-\(installedVersion).dist-info", isDirectory: true
        )
        state = UvOpState()

        try FileManager.default.createDirectory(at: binDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: managerDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: baseBin, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: envBin, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: distInfo, withIntermediateDirectories: true)

        try uvOpWriteExecutable(manager, "#!/bin/sh\nexit 0\n")
        try uvOpWriteExecutable(baseInterpreter, "#!/bin/sh\nexit 0\n")
        try uvOpWrite(basePrefix.appendingPathComponent("lib/README"), "base prefix\n")

        switch interpreterMode {
        case .linkedToBase:
            try uvOpReplaceLink(
                at: envBin.appendingPathComponent("python"),
                destination: baseInterpreter.path
            )
        case .copiedInsideEnvironment:
            try uvOpWriteExecutable(
                envBin.appendingPathComponent("python"), "#!/bin/sh\nexit 0\n"
            )
        }

        try uvOpWrite(envRoot.appendingPathComponent("pyvenv.cfg"), """
        home = \(pyvenvHomeOverride ?? baseBin.path)
        implementation = CPython
        uv = 0.13.10
        version_info = 3.15.2
        include-system-site-packages = false

        """)

        for name in managedScripts {
            try writeScript(name, version: installedVersion)
        }
        try writeReceipt(
            installedVersion: installedVersion,
            indexMode: indexMode,
            primarySpecifier: primarySpecifier,
            additionalRequirements: additionalRequirements,
            managedScripts: managedScripts
        )
        try writeMetadata(version: installedVersion, requiresPython: requiresPython)
        try writeEntryPoints(managedScripts)
        try writeRecord(managedScripts)
    }

    // MARK: Files

    /// Writes one environment console script with a fresh inode, its managed shim, and a private
    /// copy of the recorded script bytes used for the RECORD row.
    func writeScript(_ name: String, version: String) throws {
        let script = envBin.appendingPathComponent(name, isDirectory: false)
        try uvOpWriteExecutable(
            script,
            "#!/\(envBin.path)/python\nprint('\(name) \(version)')\n"
        )
        try uvOpReplaceLink(
            at: binDir.appendingPathComponent(name), destination: script.path
        )
    }

    func writeReceipt(
        installedVersion: String,
        indexMode: UvOpIndexMode,
        primarySpecifier: String?,
        additionalRequirements: [String],
        managedScripts: [String]
    ) throws {
        var requirementLines = [
            primarySpecifier.map {
                "{ name = \"\(packageName)\", specifier = \"\($0)\" }"
            } ?? "{ name = \"\(packageName)\" }"
        ]
        if indexMode == .directSource {
            requirementLines[0] = "{ name = \"\(packageName)\", path = \"\(root.path)/aider_chat-\(installedVersion)-py3-none-any.whl\" }"
        }
        requirementLines.append(contentsOf: additionalRequirements.map { "{ name = \"\($0)\" }" })
        let entrypointLines = managedScripts.map { name in
            "{ name = \"\(name)\", install-path = \"\(binDir.path)/\(name)\", from = \"\(packageName)\" }"
        }
        var text = """
        [tool]
        requirements = [\(requirementLines.joined(separator: ", "))]
        python = "\(envRoot.path)/bin/python"
        entrypoints = [
        \(entrypointLines.map { "    " + $0 + "," }.joined(separator: "\n"))
        ]

        """
        switch indexMode {
        case .publicPyPI:
            text += """

            [tool.options]
            index = [{ url = "https://pypi.org/simple", explicit = false, default = true, format = "simple", authenticate = "auto" }]

            """
        case .customIndex:
            text += """

            [tool.options]
            index = [{ url = "http://127.0.0.1:9/simple", explicit = false, default = true, format = "simple", authenticate = "auto" }]

            """
        case .unknown:
            break
        case .directSource:
            break
        }
        try uvOpWrite(envRoot.appendingPathComponent("uv-receipt.toml"), text)
    }

    func writeMetadata(version: String, requiresPython: String?) throws {
        var text = """
        Metadata-Version: 2.1
        Name: \(packageName)
        Version: \(version)

        """
        if let requiresPython {
            text = """
            Metadata-Version: 2.1
            Name: \(packageName)
            Version: \(version)
            Requires-Python: \(requiresPython)

            """
        }
        try uvOpWrite(distInfo.appendingPathComponent("METADATA"), text)
        try uvOpWrite(distInfo.appendingPathComponent("INSTALLER"), "uv\n")
    }

    func writeEntryPoints(_ managedScripts: [String]) throws {
        let rows = managedScripts.map { "\($0) = aider_chat.cli:main" }
        try uvOpWrite(
            distInfo.appendingPathComponent("entry_points.txt"),
            "[console_scripts]\n" + rows.joined(separator: "\n") + "\n\n"
        )
    }

    func writeRecord(_ managedScripts: [String]) throws {
        var rows: [String] = []
        for name in managedScripts {
            let data = try Data(contentsOf: envBin.appendingPathComponent(name))
            rows.append("../../../bin/\(name),sha256=\(uvOpBase64URLSHA256(data)),\(data.count)")
        }
        rows.append("aider_chat-0.86.2.dist-info/RECORD,,")
        try uvOpWrite(
            distInfo.appendingPathComponent("RECORD"), rows.joined(separator: "\n") + "\n"
        )
    }

    func writeDirectURL() throws {
        try uvOpWrite(
            distInfo.appendingPathComponent("direct_url.json"),
            "{\"url\": \"file://\(root.path)/aider_chat-0.86.2-py3-none-any.whl\", \"archive_info\": {}}\n"
        )
    }

    /// The observable effect of a successful `uv tool upgrade`: rebuilt scripts and shims, a new
    /// distribution version, unchanged receipt and pyvenv facts.
    func applyUpgrade(to version: String, managedScripts: [String] = ["aider", uvOpHelperScript]) throws {
        for name in managedScripts {
            try writeScript(name, version: version)
        }
        try writeRecord(managedScripts)
        try writeMetadata(version: version, requiresPython: ">=3.10")
    }

    /// The observable effect of a successful `uv tool uninstall`: the environment and every managed
    /// shim are gone.
    func applyUninstall(managedScripts: [String] = ["aider", uvOpHelperScript]) {
        try? FileManager.default.removeItem(at: envRoot)
        for name in managedScripts {
            uvOpRemoveIfPresent(binDir.appendingPathComponent(name))
        }
    }

    // MARK: Observations

    var environment: ShellEnvironment {
        let path = managerDir.path
        return ShellEnvironment(
            shellPath: "/bin/zsh",
            pathEntries: [path, binDir.path],
            pathJoined: [path, binDir.path].joined(separator: ":"),
            raw: ["PATH": [path, binDir.path].joined(separator: ":"), "HOME": root.path],
            isDegraded: false
        )
    }

    func queryRunner() -> UvOpQueryRunner {
        UvOpQueryRunner(
            toolDir: toolDir.path, binDir: binDir.path, project: project, state: state
        )
    }

    /// A live diagnostic for the current filesystem state, so confirmation and reconciliation see
    /// real facts instead of a captured snapshot.
    func diagnostic(entryPath: String? = nil) -> ToolPathDiagnostic {
        let entry = entryPath ?? binDir.appendingPathComponent(executableName).path
        guard let resolved = FileIdentityObserver.observeExecutable(entryPath: entry) else {
            return notInstalledDiagnostic()
        }
        let directory = URL(fileURLWithPath: entry).deletingLastPathComponent().path
        let candidate = PathCandidateObservation(
            origin: .path(slotIndex: 1, directoryText: directory),
            entryPath: entry,
            kind: .executableSymlink,
            canonicalTarget: resolved.canonicalTarget
        )
        let detected = DetectedTool(
            displayName: "Aider",
            executableName: executableName,
            state: .installedAndOnPath,
            entryPath: entry,
            resolvedPath: resolved.canonicalTarget,
            source: "standalone",
            version: nil
        )
        return ToolPathDiagnostic(
            detectedTool: detected,
            pathCandidates: [candidate],
            firstLiveCandidate: candidate,
            targetGroups: [PathTargetGroup(
                canonicalTarget: resolved.canonicalTarget, entryPaths: [entry], firstSlotIndex: 1
            )],
            repeatedPathSlotCount: 0,
            sameTargetAliasCount: 0,
            selection: .winner(candidate),
            shadowedInstallationCount: 0,
            installationVersions: []
        )
    }

    func notInstalledDiagnostic() -> ToolPathDiagnostic {
        let detected = DetectedTool(
            displayName: "Aider",
            executableName: executableName,
            state: .notInstalled,
            entryPath: nil,
            resolvedPath: nil,
            source: "–",
            version: nil
        )
        return ToolPathDiagnostic(
            detectedTool: detected,
            pathCandidates: [],
            firstLiveCandidate: nil,
            targetGroups: [],
            repeatedPathSlotCount: 0,
            sameTargetAliasCount: 0,
            selection: .notInstalled,
            shadowedInstallationCount: 0,
            installationVersions: []
        )
    }

    func definition(
        acceptedOperations: [AcceptedOperation],
        packageName declaredPackageName: String? = nil
    ) throws -> DetectorDefinition {
        try DetectorDefinition(
            id: "aider-id",
            displayName: "Aider",
            executableName: executableName,
            extraSearchRoots: [],
            fixture: nil,
            category: .aiCodingTool,
            packages: [try DeclaredPackage(manager: .uvTool, name: declaredPackageName ?? packageName)],
            informationURL: nil,
            uninstallInstructionsURL: nil,
            versionQuery: .standard,
            acceptedOperations: acceptedOperations
        )
    }

    var toolDirCanonical: String { toolDir.path }
    var binDirCanonical: String { binDir.path }
    var envRootCanonical: String { envRoot.path }
}

private func uvOpOperationBase(_ fixture: UvOpFixture) throws -> URL {
    let base = fixture.root.appendingPathComponent("operation-base", isDirectory: true)
    try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
    try FileManager.default.setAttributes(
        [.posixPermissions: 0o700], ofItemAtPath: base.path
    )
    return base
}

private func uvOpEmptyDirectory(_ url: URL) throws -> Bool {
    try FileManager.default.contentsOfDirectory(atPath: url.path).isEmpty
}

// MARK: - Update: prepare contract

@Test func uvUpdatePreparesLiteralSanitizedArgvAndBindsTheReceiptIndex() async throws {
    let fixture = try UvOpFixture("prepare")
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let base = try uvOpOperationBase(fixture)
    let queryRunner = fixture.queryRunner()

    let result = await UvToolUpdateOperation.prepare(
        definition: try fixture.definition(acceptedOperations: [.uvToolUpdate]),
        diagnostic: fixture.diagnostic(),
        environment: fixture.environment,
        currentDirectory: fixture.root.path,
        runner: queryRunner,
        gate: OperationExecutionGate(),
        operationRootBaseURL: base
    )
    let preparation = try #require({
        if case .ready(let value) = result { return value }
        return nil
    }())
    let preview = preparation.preview

    #expect(preview.packageName == "aider-chat")
    #expect(preview.installedVersion == "0.86.2")
    // The preview shows the canonical PEP 440 spelling of the candidate (`0.87.0` normalizes to
    // `0.87`; the two compare equal).
    #expect(preview.targetVersion == "0.87")
    #expect(preview.managedShimNames == ["aider", "aider-helper"])
    #expect(preview.interpreterVersion == "3.15.2")
    #expect(preview.baseInterpreterPath == fixture.baseInterpreter.path)
    #expect(preview.index == "https://pypi.org/simple")
    #expect(preview.executablePath == fixture.manager.path)
    #expect(preview.timeoutSeconds == 180)
    // The only dynamic argv elements are the verified base interpreter and the package name.
    #expect(preview.arguments == [
        "tool", "upgrade",
        "--no-config",
        "--no-progress",
        "--no-python-downloads",
        "--python", fixture.baseInterpreter.path,
        "aider-chat",
    ])
    #expect(!preview.arguments.contains("--default-index"))
    #expect(!preview.arguments.contains("--all"))
    #expect(!preview.arguments.contains("--reinstall"))
    #expect(preview.receiptConstraints == ["aider-chat"])

    // Preparation is read-only: the published ownership proof and the mutation proof each make
    // their two bounded root queries, plus one public-PyPI read. No mutation.
    #expect(queryRunner.uvArguments == [
        ["tool", "dir"], ["tool", "dir", "--bin"],
        ["tool", "dir"], ["tool", "dir", "--bin"],
    ])
    #expect(queryRunner.registryRequests == 1)
    #expect(try uvOpEmptyDirectory(base) == false)

    // Cancelling releases the owned root and does not authorize anything.
    #expect(UvToolUpdateOperation.cancel(preparation))
    #expect(try uvOpEmptyDirectory(base))
}

@Test func uvUpdateRefusesProvenanceItHasNotProvedWithoutAnyRegistryRead() async throws {
    for mode in [UvOpIndexMode.customIndex, .unknown, .directSource] {
        let fixture = try UvOpFixture("provenance-\(mode)", indexMode: mode)
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        if mode == .directSource { try fixture.writeDirectURL() }
        let base = try uvOpOperationBase(fixture)
        let queryRunner = fixture.queryRunner()

        let result = await UvToolUpdateOperation.prepare(
            definition: try fixture.definition(acceptedOperations: [.uvToolUpdate]),
            diagnostic: fixture.diagnostic(),
            environment: fixture.environment,
            currentDirectory: fixture.root.path,
            runner: queryRunner,
            gate: OperationExecutionGate(),
            operationRootBaseURL: base
        )
        guard case .unavailable(let reason) = result else {
            Issue.record("\(mode) provenance must refuse update preparation")
            continue
        }
        #expect(reason == .unsupportedProvenance)
        #expect(queryRunner.registryRequests == 0)
        #expect(try uvOpEmptyDirectory(base))
    }
}

@Test func uvUpdateRefusesExactPinsAndUnprovenRequirementShapes() async throws {
    // `==` without a wildcard and `===` are exact pins, including a parenthesized or spaced
    // spelling and a compound clause: Agent Lens never widens them, and the classification runs
    // before any PyPI lookup.
    for specifier in [
        "==0.86.2", "===0.86.2", ">=0.80,==0.86.2",
        "== 0.86.2", "(==0.86.2)", "( === 0.86.2 )", "(>=0.80,==0.86.2)",
    ] {
        let fixture = try UvOpFixture(
            "pin-\(specifier.replacingOccurrences(of: " ", with: "_"))",
            primarySpecifier: specifier
        )
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let base = try uvOpOperationBase(fixture)
        let queryRunner = fixture.queryRunner()
        let result = await UvToolUpdateOperation.prepare(
            definition: try fixture.definition(acceptedOperations: [.uvToolUpdate]),
            diagnostic: fixture.diagnostic(),
            environment: fixture.environment,
            currentDirectory: fixture.root.path,
            runner: queryRunner,
            gate: OperationExecutionGate(),
            operationRootBaseURL: base
        )
        guard case .unavailable(let reason) = result else {
            Issue.record("\(specifier) must refuse update preparation")
            continue
        }
        #expect(reason == .pinnedRequirement, "\(specifier) must be pinned")
        #expect(queryRunner.registryRequests == 0)
        #expect(try uvOpEmptyDirectory(base))
    }

    // A malformed or raw-unprovable requirement never reaches a manager or the network.
    for specifier in ["0.86.2", ">=0.80,", "~=1"] {
        let fixture = try UvOpFixture("malformed-\(specifier)", primarySpecifier: specifier)
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let base = try uvOpOperationBase(fixture)
        let queryRunner = fixture.queryRunner()
        let result = await UvToolUpdateOperation.prepare(
            definition: try fixture.definition(acceptedOperations: [.uvToolUpdate]),
            diagnostic: fixture.diagnostic(),
            environment: fixture.environment,
            currentDirectory: fixture.root.path,
            runner: queryRunner,
            gate: OperationExecutionGate(),
            operationRootBaseURL: base
        )
        guard case .unavailable(let reason) = result else {
            Issue.record("\(specifier) must refuse update preparation")
            continue
        }
        #expect(reason == .unsupportedRequirements)
        #expect(queryRunner.registryRequests == 0)
    }

    // `--with` extras stay outside the proven production scope.
    let extras = try UvOpFixture("extras", additionalRequirements: ["m14-sentinel"])
    defer { try? FileManager.default.removeItem(at: extras.root) }
    let extrasResult = await UvToolUpdateOperation.prepare(
        definition: try extras.definition(acceptedOperations: [.uvToolUpdate]),
        diagnostic: extras.diagnostic(),
        environment: extras.environment,
        currentDirectory: extras.root.path,
        runner: extras.queryRunner(),
        gate: OperationExecutionGate(),
        operationRootBaseURL: try uvOpOperationBase(extras)
    )
    guard case .unavailable(let extrasReason) = extrasResult else {
        Issue.record("a `--with` receipt must refuse update preparation")
        return
    }
    #expect(extrasReason == .unsupportedRequirements)
}

@Test func uvUpdateKeepsStandardizedNonExactBoundsAndFiltersCandidates() async throws {
    // `==0.86.*` is a standardized non-exact bound and stays supported.
    let wildcard = try UvOpFixture("wildcard", primarySpecifier: "==0.86.*")
    defer { try? FileManager.default.removeItem(at: wildcard.root) }
    wildcard.state.releases = [("0.86.2", ">=3.10"), ("0.86.9", ">=3.10"), ("0.87.0", ">=3.10")]
    let wildcardResult = await UvToolUpdateOperation.prepare(
        definition: try wildcard.definition(acceptedOperations: [.uvToolUpdate]),
        diagnostic: wildcard.diagnostic(),
        environment: wildcard.environment,
        currentDirectory: wildcard.root.path,
        runner: wildcard.queryRunner(),
        gate: OperationExecutionGate(),
        operationRootBaseURL: try uvOpOperationBase(wildcard)
    )
    guard case .ready(let wildcardPreparation) = wildcardResult else {
        Issue.record("a wildcard bound must be supported")
        return
    }
    #expect(wildcardPreparation.preview.targetVersion == "0.86.9")
    #expect(UvToolUpdateOperation.cancel(wildcardPreparation))

    // An upper bound that excludes every newer stable release prepares nothing.
    let bounded = try UvOpFixture("bounded", primarySpecifier: "<0.87")
    defer { try? FileManager.default.removeItem(at: bounded.root) }
    let boundedResult = await UvToolUpdateOperation.prepare(
        definition: try bounded.definition(acceptedOperations: [.uvToolUpdate]),
        diagnostic: bounded.diagnostic(),
        environment: bounded.environment,
        currentDirectory: bounded.root.path,
        runner: bounded.queryRunner(),
        gate: OperationExecutionGate(),
        operationRootBaseURL: try uvOpOperationBase(bounded)
    )
    guard case .unavailable(let boundedReason) = boundedResult else {
        Issue.record("a candidate outside the receipt bound must not be prepared")
        return
    }
    #expect(boundedReason == .notUpdateAvailable)
}

@Test func uvUpdateKeepsParenthesizedWildcardAndSpacedBoundsAndDisplaysThemSafely() async throws {
    // A parenthesized wildcard is still a standardized non-exact bound.
    let wildcard = try UvOpFixture("parenthesized-wildcard", primarySpecifier: "(==0.86.*)")
    defer { try? FileManager.default.removeItem(at: wildcard.root) }
    wildcard.state.releases = [("0.86.2", ">=3.10"), ("0.86.9", ">=3.10"), ("0.87.0", ">=3.10")]
    let wildcardResult = await UvToolUpdateOperation.prepare(
        definition: try wildcard.definition(acceptedOperations: [.uvToolUpdate]),
        diagnostic: wildcard.diagnostic(),
        environment: wildcard.environment,
        currentDirectory: wildcard.root.path,
        runner: wildcard.queryRunner(),
        gate: OperationExecutionGate(),
        operationRootBaseURL: try uvOpOperationBase(wildcard)
    )
    guard case .ready(let wildcardPreparation) = wildcardResult else {
        Issue.record("a parenthesized wildcard bound must be supported")
        return
    }
    #expect(wildcardPreparation.preview.targetVersion == "0.86.9")
    #expect(UvToolUpdateOperation.cancel(wildcardPreparation))

    // An accepted non-exact bound with accepted whitespace is shown safely and applied.
    let spaced = try UvOpFixture("spaced-bound", primarySpecifier: "(>= 0.80, < 0.88)")
    defer { try? FileManager.default.removeItem(at: spaced.root) }
    let queryRunner = spaced.queryRunner()
    let spacedResult = await UvToolUpdateOperation.prepare(
        definition: try spaced.definition(acceptedOperations: [.uvToolUpdate]),
        diagnostic: spaced.diagnostic(),
        environment: spaced.environment,
        currentDirectory: spaced.root.path,
        runner: queryRunner,
        gate: OperationExecutionGate(),
        operationRootBaseURL: try uvOpOperationBase(spaced)
    )
    guard case .ready(let spacedPreparation) = spacedResult else {
        Issue.record("a spaced non-exact bound must be supported")
        return
    }
    #expect(spacedPreparation.preview.targetVersion == "0.87")
    #expect(spacedPreparation.preview.receiptConstraints == ["aider-chat(>= 0.80, < 0.88)"])
    #expect(queryRunner.registryRequests == 1)
    #expect(UvToolUpdateOperation.cancel(spacedPreparation))
}

@Test func uvUpdateRequiresAStrictlyNewerStableCompatibleCandidate() async throws {
    // Equal release: nothing to do.
    let equal = try UvOpFixture("equal")
    defer { try? FileManager.default.removeItem(at: equal.root) }
    equal.state.releases = [("0.86.2", ">=3.10")]
    let equalResult = await UvToolUpdateOperation.prepare(
        definition: try equal.definition(acceptedOperations: [.uvToolUpdate]),
        diagnostic: equal.diagnostic(),
        environment: equal.environment,
        currentDirectory: equal.root.path,
        runner: equal.queryRunner(),
        gate: OperationExecutionGate(),
        operationRootBaseURL: try uvOpOperationBase(equal)
    )
    #expect(equalResult.unavailableReasonForTest == .notUpdateAvailable)

    // Only older releases: the installed version is newer than the metadata.
    let older = try UvOpFixture("older")
    defer { try? FileManager.default.removeItem(at: older.root) }
    older.state.releases = [("0.85.0", ">=3.10")]
    let olderResult = await UvToolUpdateOperation.prepare(
        definition: try older.definition(acceptedOperations: [.uvToolUpdate]),
        diagnostic: older.diagnostic(),
        environment: older.environment,
        currentDirectory: older.root.path,
        runner: older.queryRunner(),
        gate: OperationExecutionGate(),
        operationRootBaseURL: try uvOpOperationBase(older)
    )
    // Only older releases: the installed version is ahead of the metadata, never a downgrade.
    #expect(olderResult.unavailableReasonForTest == .newerThanMetadata)

    // A newer release that needs another interpreter is never recommended.
    let incompatible = try UvOpFixture("interpreter")
    defer { try? FileManager.default.removeItem(at: incompatible.root) }
    incompatible.state.releases = [("0.86.2", ">=3.10"), ("0.87.0", ">=3.99")]
    let incompatibleResult = await UvToolUpdateOperation.prepare(
        definition: try incompatible.definition(acceptedOperations: [.uvToolUpdate]),
        diagnostic: incompatible.diagnostic(),
        environment: incompatible.environment,
        currentDirectory: incompatible.root.path,
        runner: incompatible.queryRunner(),
        gate: OperationExecutionGate(),
        operationRootBaseURL: try uvOpOperationBase(incompatible)
    )
    #expect(incompatibleResult.unavailableReasonForTest == .pythonInterpreterIncompatible)

    // A pre-release installed version is an unsupported channel.
    let prerelease = try UvOpFixture("prerelease", installedVersion: "0.87.0rc1")
    defer { try? FileManager.default.removeItem(at: prerelease.root) }
    let prereleaseResult = await UvToolUpdateOperation.prepare(
        definition: try prerelease.definition(acceptedOperations: [.uvToolUpdate]),
        diagnostic: prerelease.diagnostic(),
        environment: prerelease.environment,
        currentDirectory: prerelease.root.path,
        runner: prerelease.queryRunner(),
        gate: OperationExecutionGate(),
        operationRootBaseURL: try uvOpOperationBase(prerelease)
    )
    #expect(prereleaseResult.unavailableReasonForTest == .unsupportedChannel)

    // A registry failure is typed and never treated as "up to date".
    let offline = try UvOpFixture("registry-failure")
    defer { try? FileManager.default.removeItem(at: offline.root) }
    offline.state.pyPIFailure = .spawnFailure
    let offlineResult = await UvToolUpdateOperation.prepare(
        definition: try offline.definition(acceptedOperations: [.uvToolUpdate]),
        diagnostic: offline.diagnostic(),
        environment: offline.environment,
        currentDirectory: offline.root.path,
        runner: offline.queryRunner(),
        gate: OperationExecutionGate(),
        operationRootBaseURL: try uvOpOperationBase(offline)
    )
    #expect(offlineResult.unavailableReasonForTest == .probeFailed)
}

@Test func uvUpdateTypesBlockedAndInvalidRegistryAnswers() async throws {
    // A rate-limited registry answer is its own reason, never "up to date".
    let limited = try UvOpFixture("registry-429")
    defer { try? FileManager.default.removeItem(at: limited.root) }
    limited.state.pyPIStatus = 429
    #expect(try await prepareUpdateReason(limited) == .rateLimited)

    // A server/transport failure is a probe failure.
    let blocked = try UvOpFixture("registry-500")
    defer { try? FileManager.default.removeItem(at: blocked.root) }
    blocked.state.pyPIStatus = 500
    #expect(try await prepareUpdateReason(blocked) == .probeFailed)

    // A 200 with an unsupported media type is invalid metadata, not a candidate set.
    let wrongType = try UvOpFixture("registry-media")
    defer { try? FileManager.default.removeItem(at: wrongType.root) }
    wrongType.state.pyPIContentType = "text/html"
    #expect(try await prepareUpdateReason(wrongType) == .metadataInvalid)

    // A response with no usable release files cannot justify a candidate.
    let empty = try UvOpFixture("registry-empty")
    defer { try? FileManager.default.removeItem(at: empty.root) }
    empty.state.releases = []
    #expect(try await prepareUpdateReason(empty) == .metadataInvalid)
}

@Test func uvPrepareRefusesWhenAlreadyCancelled() async throws {
    let fixture = try UvOpFixture("cancelled")
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let base = try uvOpOperationBase(fixture)
    let definition = try fixture.definition(acceptedOperations: [.uvToolUpdate, .uvToolUninstall])
    let queryRunner = fixture.queryRunner()

    let update = await Task { () -> UvToolUpdatePrepareResult in
        withUnsafeCurrentTask { $0?.cancel() }
        return await UvToolUpdateOperation.prepare(
            definition: definition,
            diagnostic: fixture.diagnostic(),
            environment: fixture.environment,
            currentDirectory: fixture.root.path,
            runner: queryRunner,
            gate: OperationExecutionGate(),
            operationRootBaseURL: base
        )
    }.value
    #expect(update.unavailableReasonForTest == .cancelled)

    let uninstall = await Task { () -> UvToolUninstallPrepareResult in
        withUnsafeCurrentTask { $0?.cancel() }
        return await UvToolUninstallOperation.prepare(
            definition: definition,
            diagnostic: fixture.diagnostic(),
            environment: fixture.environment,
            currentDirectory: fixture.root.path,
            runner: queryRunner,
            gate: OperationExecutionGate(),
            operationRootBaseURL: base
        )
    }.value
    #expect(uninstall.unavailableReasonForTest == .cancelled)

    #expect(queryRunner.invocations.isEmpty)
    #expect(try uvOpEmptyDirectory(base))
}

private func prepareUpdateReason(
    _ fixture: UvOpFixture
) async throws -> UvToolUpdateUnavailableReason? {
    let result = await UvToolUpdateOperation.prepare(
        definition: try fixture.definition(acceptedOperations: [.uvToolUpdate]),
        diagnostic: fixture.diagnostic(),
        environment: fixture.environment,
        currentDirectory: fixture.root.path,
        runner: fixture.queryRunner(),
        gate: OperationExecutionGate(),
        operationRootBaseURL: try uvOpOperationBase(fixture)
    )
    return result.unavailableReasonForTest
}

@Test func uvUpdateRefusesEveryIncompleteShimProof() async throws {
    // A missing managed shim refuses the whole operation.
    let missing = try UvOpFixture("shim-missing")
    defer { try? FileManager.default.removeItem(at: missing.root) }
    uvOpRemoveIfPresent(missing.binDir.appendingPathComponent(uvOpHelperScript))
    let missingResult = await UvToolUpdateOperation.prepare(
        definition: try missing.definition(acceptedOperations: [.uvToolUpdate]),
        diagnostic: missing.diagnostic(),
        environment: missing.environment,
        currentDirectory: missing.root.path,
        runner: missing.queryRunner(),
        gate: OperationExecutionGate(),
        operationRootBaseURL: try uvOpOperationBase(missing)
    )
    #expect(missingResult.unavailableReasonForTest == .managedShimUnproven)

    // A shim slot that resolves outside its own environment is not that environment's shim.
    let foreign = try UvOpFixture("shim-foreign")
    defer { try? FileManager.default.removeItem(at: foreign.root) }
    let foreignScript = foreign.root.appendingPathComponent("elsewhere/script")
    try uvOpWriteExecutable(foreignScript, "#!/bin/sh\nexit 0\n")
    try uvOpReplaceLink(
        at: foreign.binDir.appendingPathComponent(uvOpHelperScript),
        destination: foreignScript.path
    )
    let foreignResult = await UvToolUpdateOperation.prepare(
        definition: try foreign.definition(acceptedOperations: [.uvToolUpdate]),
        diagnostic: foreign.diagnostic(),
        environment: foreign.environment,
        currentDirectory: foreign.root.path,
        runner: foreign.queryRunner(),
        gate: OperationExecutionGate(),
        operationRootBaseURL: try uvOpOperationBase(foreign)
    )
    #expect(foreignResult.unavailableReasonForTest == .managedShimUnproven)

    // A regular-file copy in the shim slot is not a managed symlink, even when identical.
    let copied = try UvOpFixture("shim-copy")
    defer { try? FileManager.default.removeItem(at: copied.root) }
    let helperShim = copied.binDir.appendingPathComponent(uvOpHelperScript)
    let scriptBytes = try Data(contentsOf: copied.envBin.appendingPathComponent(uvOpHelperScript))
    uvOpRemoveIfPresent(helperShim)
    try scriptBytes.write(to: helperShim)
    try FileManager.default.setAttributes(
        [.posixPermissions: 0o755], ofItemAtPath: helperShim.path
    )
    let copiedResult = await UvToolUpdateOperation.prepare(
        definition: try copied.definition(acceptedOperations: [.uvToolUpdate]),
        diagnostic: copied.diagnostic(),
        environment: copied.environment,
        currentDirectory: copied.root.path,
        runner: copied.queryRunner(),
        gate: OperationExecutionGate(),
        operationRootBaseURL: try uvOpOperationBase(copied)
    )
    #expect(copiedResult.unavailableReasonForTest == .managedShimUnproven)

    // A receipt `from` naming another distribution is a foreign shim record.
    let mixed = try UvOpFixture("shim-foreign-from")
    defer { try? FileManager.default.removeItem(at: mixed.root) }
    let mixedReceipt = try String(
        contentsOf: mixed.envRoot.appendingPathComponent("uv-receipt.toml"), encoding: .utf8
    ).replacingOccurrences(
        of: "{ name = \"aider-helper\", install-path = \"\(mixed.binDir.path)/aider-helper\", from = \"aider-chat\" }",
        with: "{ name = \"aider-helper\", install-path = \"\(mixed.binDir.path)/aider-helper\", from = \"other-package\" }"
    )
    try uvOpWrite(mixed.envRoot.appendingPathComponent("uv-receipt.toml"), mixedReceipt)
    let mixedResult = await UvToolUpdateOperation.prepare(
        definition: try mixed.definition(acceptedOperations: [.uvToolUpdate]),
        diagnostic: mixed.diagnostic(),
        environment: mixed.environment,
        currentDirectory: mixed.root.path,
        runner: mixed.queryRunner(),
        gate: OperationExecutionGate(),
        operationRootBaseURL: try uvOpOperationBase(mixed)
    )
    #expect(mixedResult.unavailableReasonForTest == .managedShimUnproven)

    // A managed script with no RECORD row is not proved by the matching distribution.
    let unrecorded = try UvOpFixture("shim-unrecorded")
    defer { try? FileManager.default.removeItem(at: unrecorded.root) }
    try unrecorded.writeRecord(["aider"])
    let unrecordedResult = await UvToolUpdateOperation.prepare(
        definition: try unrecorded.definition(acceptedOperations: [.uvToolUpdate]),
        diagnostic: unrecorded.diagnostic(),
        environment: unrecorded.environment,
        currentDirectory: unrecorded.root.path,
        runner: unrecorded.queryRunner(),
        gate: OperationExecutionGate(),
        operationRootBaseURL: try uvOpOperationBase(unrecorded)
    )
    #expect(unrecordedResult.unavailableReasonForTest == .managedShimUnproven)

    // A duplicate managed name is ambiguous.
    let duplicate = try UvOpFixture("shim-duplicate")
    defer { try? FileManager.default.removeItem(at: duplicate.root) }
    let duplicateReceipt = try String(
        contentsOf: duplicate.envRoot.appendingPathComponent("uv-receipt.toml"), encoding: .utf8
    ).replacingOccurrences(
        of: "{ name = \"aider-helper\", install-path = \"\(duplicate.binDir.path)/aider-helper\", from = \"aider-chat\" },",
        with: """
        { name = "aider-helper", install-path = "\(duplicate.binDir.path)/aider-helper", from = "aider-chat" },
            { name = "aider-helper", install-path = "\(duplicate.binDir.path)/aider-helper", from = "aider-chat" },
        """
    )
    try uvOpWrite(duplicate.envRoot.appendingPathComponent("uv-receipt.toml"), duplicateReceipt)
    let duplicateResult = await UvToolUpdateOperation.prepare(
        definition: try duplicate.definition(acceptedOperations: [.uvToolUpdate]),
        diagnostic: duplicate.diagnostic(),
        environment: duplicate.environment,
        currentDirectory: duplicate.root.path,
        runner: duplicate.queryRunner(),
        gate: OperationExecutionGate(),
        operationRootBaseURL: try uvOpOperationBase(duplicate)
    )
    #expect(duplicateResult.unavailableReasonForTest == .managedShimUnproven)
}

@Test func uvUpdateRefusesAmbiguousEnvironmentAndUnprovedInterpreter() async throws {
    // A sibling spelling of the same package name makes the deletion/upgrade target ambiguous.
    let ambiguous = try UvOpFixture("ambiguous")
    defer { try? FileManager.default.removeItem(at: ambiguous.root) }
    try FileManager.default.createDirectory(
        at: ambiguous.toolDir.appendingPathComponent("Aider_Chat", isDirectory: true),
        withIntermediateDirectories: true
    )
    let ambiguousResult = await UvToolUpdateOperation.prepare(
        definition: try ambiguous.definition(acceptedOperations: [.uvToolUpdate]),
        diagnostic: ambiguous.diagnostic(),
        environment: ambiguous.environment,
        currentDirectory: ambiguous.root.path,
        runner: ambiguous.queryRunner(),
        gate: OperationExecutionGate(),
        operationRootBaseURL: try uvOpOperationBase(ambiguous)
    )
    #expect(ambiguousResult.unavailableReasonForTest == .ambiguousEnvironment)

    // A venv interpreter copied inside the environment is not a base interpreter to bind.
    let copied = try UvOpFixture("copied-interpreter", interpreterMode: .copiedInsideEnvironment)
    defer { try? FileManager.default.removeItem(at: copied.root) }
    let copiedResult = await UvToolUpdateOperation.prepare(
        definition: try copied.definition(acceptedOperations: [.uvToolUpdate]),
        diagnostic: copied.diagnostic(),
        environment: copied.environment,
        currentDirectory: copied.root.path,
        runner: copied.queryRunner(),
        gate: OperationExecutionGate(),
        operationRootBaseURL: try uvOpOperationBase(copied)
    )
    #expect(copiedResult.unavailableReasonForTest == .interpreterUnverified)

    // A pyvenv home that is not a live directory cannot bind a base interpreter.
    let bogusHome = try UvOpFixture(
        "bogus-home", pyvenvHomeOverride: "/nonexistent/m14-base/bin"
    )
    defer { try? FileManager.default.removeItem(at: bogusHome.root) }
    let bogusResult = await UvToolUpdateOperation.prepare(
        definition: try bogusHome.definition(acceptedOperations: [.uvToolUpdate]),
        diagnostic: bogusHome.diagnostic(),
        environment: bogusHome.environment,
        currentDirectory: bogusHome.root.path,
        runner: bogusHome.queryRunner(),
        gate: OperationExecutionGate(),
        operationRootBaseURL: try uvOpOperationBase(bogusHome)
    )
    #expect(bogusResult.unavailableReasonForTest == .interpreterUnverified)

    // A base interpreter outside the pyvenv prefix is refused even when it is a live executable.
    let divergentBase = try UvOpFixture("divergent-base")
    defer { try? FileManager.default.removeItem(at: divergentBase.root) }
    let outside = divergentBase.root.appendingPathComponent("outside/bin/python3.15")
    try uvOpWriteExecutable(outside, "#!/bin/sh\nexit 0\n")
    try uvOpReplaceLink(
        at: divergentBase.envBin.appendingPathComponent("python"), destination: outside.path
    )
    let divergentResult = await UvToolUpdateOperation.prepare(
        definition: try divergentBase.definition(acceptedOperations: [.uvToolUpdate]),
        diagnostic: divergentBase.diagnostic(),
        environment: divergentBase.environment,
        currentDirectory: divergentBase.root.path,
        runner: divergentBase.queryRunner(),
        gate: OperationExecutionGate(),
        operationRootBaseURL: try uvOpOperationBase(divergentBase)
    )
    #expect(divergentResult.unavailableReasonForTest == .interpreterUnverified)
}

@Test func uvUpdateRefusesBeforeObservationWithoutTheGrant() async throws {
    let fixture = try UvOpFixture("no-grant")
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let base = try uvOpOperationBase(fixture)
    let queryRunner = fixture.queryRunner()

    let result = await UvToolUpdateOperation.prepare(
        definition: try fixture.definition(acceptedOperations: []),
        diagnostic: fixture.diagnostic(),
        environment: fixture.environment,
        currentDirectory: fixture.root.path,
        runner: queryRunner,
        gate: OperationExecutionGate(),
        operationRootBaseURL: base
    )
    guard case .unavailable(let reason) = result else {
        Issue.record("an unaccepted update must refuse preparation")
        return
    }
    #expect(reason == .operationNotAccepted)
    #expect(reason.message.hasPrefix("Update is not yet accepted for this uv tool."))
    #expect(queryRunner.invocations.isEmpty)
    #expect(try uvOpEmptyDirectory(base))
}

// MARK: - Update: execute contract

@Test func uvUpdateLaunchesOneLiteralArgvInAFixedEnvironmentAndReconciles() async throws {
    let fixture = try UvOpFixture("execute")
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let base = try uvOpOperationBase(fixture)
    let queryRunner = fixture.queryRunner()
    let definition = try fixture.definition(acceptedOperations: [.uvToolUpdate])

    let result = await UvToolUpdateOperation.prepare(
        definition: definition,
        diagnostic: fixture.diagnostic(),
        environment: fixture.environment,
        currentDirectory: fixture.root.path,
        runner: queryRunner,
        gate: OperationExecutionGate(),
        operationRootBaseURL: base
    )
    guard case .ready(let preparation) = result else {
        Issue.record("the fixture must prepare")
        return
    }

    let mutationRunner = UvOpMutationRunner(onLaunch: {
        try? fixture.applyUpgrade(to: "0.87.0")
    })
    let outcome = await UvToolUpdateOperation.execute(
        confirmed: preparation,
        environment: fixture.environment,
        scan: { _, _, _ in fixture.diagnostic() },
        reconcileAfterLaunch: { _ in (fixture.diagnostic(), fixture.environment) },
        updateRunner: fixture.queryRunner(),
        operationRunner: mutationRunner,
        gate: OperationExecutionGate()
    )

    #expect(outcome.state == .succeeded)
    #expect(outcome.processStarted)
    #expect(outcome.exitStatus == 0)
    let delta = try #require(outcome.reconciliation)
    #expect(delta.beforeVersion == "0.86.2")
    #expect(delta.afterVersion == "0.87.0")
    #expect(delta.advance == .newer)
    #expect(delta.targetReached)
    #expect(delta.proofIntact)
    #expect(!delta.observationFailed)
    #expect(delta.afterEntryPath == fixture.binDir.appendingPathComponent("aider").path)

    let invocation = try #require(mutationRunner.invocations.first)
    #expect(mutationRunner.invocations.count == 1)
    #expect(invocation.executablePath == fixture.manager.path)
    #expect(invocation.arguments == preparation.preview.arguments)
    #expect(invocation.timeout == 180)
    #expect(invocation.currentDirectory == outcome.preview.workingDirectory)

    // The environment is exactly the allowlist: nothing captured leaks through.
    let environment = invocation.environment
    #expect(Set(environment.keys) == [
        "HOME", "TMPDIR", "PATH", "LC_ALL",
        "UV_TOOL_DIR", "UV_TOOL_BIN_DIR",
        "UV_NO_CACHE", "UV_NO_CONFIG", "UV_NO_PROGRESS", "UV_PYTHON_DOWNLOADS",
    ])
    #expect(environment["UV_TOOL_DIR"] == fixture.toolDirCanonical)
    #expect(environment["UV_TOOL_BIN_DIR"] == fixture.binDirCanonical)
    #expect(environment["HOME"] == invocation.currentDirectory)
    #expect(environment["TMPDIR"] == invocation.currentDirectory)
    #expect(environment["UV_NO_CACHE"] == "1")
    #expect(environment["UV_NO_CONFIG"] == "1")
    #expect(environment["UV_PYTHON_DOWNLOADS"] == "never")
    #expect(environment["UV_PYTHON"] == nil)
    #expect(environment["UV_INDEX_URL"] == nil)
    #expect(environment["UV_CONFIG_FILE"] == nil)
    #expect(environment["UV_OFFLINE"] == nil)

    // The owned root is released after the launch and nothing else was mutated.
    #expect(try uvOpEmptyDirectory(base))
}

@Test func uvUpdateConfirmationRefusesEnvironmentRootReceiptAndRegistryDrift() async throws {
    // A captured environment change refuses before any observation or process.
    let environmentDrift = try UvOpFixture("drift-environment")
    defer { try? FileManager.default.removeItem(at: environmentDrift.root) }
    let environmentBase = try uvOpOperationBase(environmentDrift)
    let environmentPrepare = await UvToolUpdateOperation.prepare(
        definition: try environmentDrift.definition(acceptedOperations: [.uvToolUpdate]),
        diagnostic: environmentDrift.diagnostic(),
        environment: environmentDrift.environment,
        currentDirectory: environmentDrift.root.path,
        runner: environmentDrift.queryRunner(),
        gate: OperationExecutionGate(),
        operationRootBaseURL: environmentBase
    )
    guard case .ready(let environmentPreparation) = environmentPrepare else {
        Issue.record("the fixture must prepare")
        return
    }
    var changedRaw = environmentDrift.environment.raw
    changedRaw["UV_INDEX_URL"] = "http://127.0.0.1:9/simple"
    let changedEnvironment = ShellEnvironment(
        shellPath: environmentDrift.environment.shellPath,
        pathEntries: environmentDrift.environment.pathEntries,
        pathJoined: environmentDrift.environment.pathJoined,
        raw: changedRaw,
        isDegraded: false
    )
    let environmentRunner = UvOpMutationRunner()
    let environmentOutcome = await UvToolUpdateOperation.execute(
        confirmed: environmentPreparation,
        environment: changedEnvironment,
        scan: { _, _, _ in environmentDrift.diagnostic() },
        reconcileAfterLaunch: { _ in (environmentDrift.diagnostic(), changedEnvironment) },
        updateRunner: environmentDrift.queryRunner(),
        operationRunner: environmentRunner,
        gate: OperationExecutionGate()
    )
    #expect(environmentOutcome.state == .failed)
    #expect(!environmentOutcome.processStarted)
    #expect(environmentRunner.invocations.isEmpty)
    #expect(try uvOpEmptyDirectory(environmentBase))

    // A receipt rewritten between preview and confirmation changes a bound constraint.
    let receiptDrift = try UvOpFixture("drift-receipt")
    defer { try? FileManager.default.removeItem(at: receiptDrift.root) }
    let receiptBase = try uvOpOperationBase(receiptDrift)
    let receiptPrepare = await UvToolUpdateOperation.prepare(
        definition: try receiptDrift.definition(acceptedOperations: [.uvToolUpdate]),
        diagnostic: receiptDrift.diagnostic(),
        environment: receiptDrift.environment,
        currentDirectory: receiptDrift.root.path,
        runner: receiptDrift.queryRunner(),
        gate: OperationExecutionGate(),
        operationRootBaseURL: receiptBase
    )
    guard case .ready(let receiptPreparation) = receiptPrepare else {
        Issue.record("the fixture must prepare")
        return
    }
    try receiptDrift.writeReceipt(
        installedVersion: "0.86.2",
        indexMode: .publicPyPI,
        primarySpecifier: ">=0.86.2,<0.90",
        additionalRequirements: [],
        managedScripts: ["aider", uvOpHelperScript]
    )
    let receiptRunner = UvOpMutationRunner()
    let receiptOutcome = await UvToolUpdateOperation.execute(
        confirmed: receiptPreparation,
        environment: receiptDrift.environment,
        scan: { _, _, _ in receiptDrift.diagnostic() },
        reconcileAfterLaunch: { _ in (receiptDrift.diagnostic(), receiptDrift.environment) },
        updateRunner: receiptDrift.queryRunner(),
        operationRunner: receiptRunner,
        gate: OperationExecutionGate()
    )
    #expect(receiptOutcome.state == .failed)
    #expect(!receiptOutcome.processStarted)
    #expect(receiptRunner.invocations.isEmpty)

    // A managed shim retargeted between preview and confirmation refuses the launch.
    let shimDrift = try UvOpFixture("drift-shim")
    defer { try? FileManager.default.removeItem(at: shimDrift.root) }
    let shimBase = try uvOpOperationBase(shimDrift)
    let shimPrepare = await UvToolUpdateOperation.prepare(
        definition: try shimDrift.definition(acceptedOperations: [.uvToolUpdate]),
        diagnostic: shimDrift.diagnostic(),
        environment: shimDrift.environment,
        currentDirectory: shimDrift.root.path,
        runner: shimDrift.queryRunner(),
        gate: OperationExecutionGate(),
        operationRootBaseURL: shimBase
    )
    guard case .ready(let shimPreparation) = shimPrepare else {
        Issue.record("the fixture must prepare")
        return
    }
    try uvOpReplaceLink(
        at: shimDrift.binDir.appendingPathComponent(uvOpHelperScript),
        destination: shimDrift.envBin.appendingPathComponent("aider").path
    )
    let shimRunner = UvOpMutationRunner()
    let shimOutcome = await UvToolUpdateOperation.execute(
        confirmed: shimPreparation,
        environment: shimDrift.environment,
        scan: { _, _, _ in shimDrift.diagnostic() },
        reconcileAfterLaunch: { _ in (shimDrift.diagnostic(), shimDrift.environment) },
        updateRunner: shimDrift.queryRunner(),
        operationRunner: shimRunner,
        gate: OperationExecutionGate()
    )
    #expect(shimOutcome.state == .failed)
    #expect(!shimOutcome.processStarted)
    #expect(shimRunner.invocations.isEmpty)

    // A vanished tool root invalidates the preview too.
    let rootDrift = try UvOpFixture("drift-root")
    defer { try? FileManager.default.removeItem(at: rootDrift.root) }
    let rootBase = try uvOpOperationBase(rootDrift)
    let rootPrepare = await UvToolUpdateOperation.prepare(
        definition: try rootDrift.definition(acceptedOperations: [.uvToolUpdate]),
        diagnostic: rootDrift.diagnostic(),
        environment: rootDrift.environment,
        currentDirectory: rootDrift.root.path,
        runner: rootDrift.queryRunner(),
        gate: OperationExecutionGate(),
        operationRootBaseURL: rootBase
    )
    guard case .ready(let rootPreparation) = rootPrepare else {
        Issue.record("the fixture must prepare")
        return
    }
    let replacementToolDir = rootDrift.root.appendingPathComponent("tools-moved")
    try FileManager.default.moveItem(at: rootDrift.toolDir, to: replacementToolDir)
    try FileManager.default.createDirectory(at: rootDrift.toolDir, withIntermediateDirectories: true)
    let rootRunner = UvOpMutationRunner()
    let rootOutcome = await UvToolUpdateOperation.execute(
        confirmed: rootPreparation,
        environment: rootDrift.environment,
        scan: { _, _, _ in rootDrift.diagnostic() },
        reconcileAfterLaunch: { _ in (rootDrift.diagnostic(), rootDrift.environment) },
        updateRunner: rootDrift.queryRunner(),
        operationRunner: rootRunner,
        gate: OperationExecutionGate()
    )
    #expect(rootOutcome.state == .failed)
    #expect(!rootOutcome.processStarted)
    #expect(rootRunner.invocations.isEmpty)
}

@Test func uvUpdateClaimsOnceAndRespectsTheSharedGate() async throws {
    let fixture = try UvOpFixture("claim")
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let definition = try fixture.definition(acceptedOperations: [.uvToolUpdate])
    let base = try uvOpOperationBase(fixture)

    let prepareResult = await UvToolUpdateOperation.prepare(
        definition: definition,
        diagnostic: fixture.diagnostic(),
        environment: fixture.environment,
        currentDirectory: fixture.root.path,
        runner: fixture.queryRunner(),
        gate: OperationExecutionGate(),
        operationRootBaseURL: base
    )
    guard case .ready(let preparation) = prepareResult else {
        Issue.record("the fixture must prepare")
        return
    }
    let held = OperationExecutionGate()
    #expect(await held.acquire())
    let blockedRunner = UvOpMutationRunner()
    let blocked = await UvToolUpdateOperation.execute(
        confirmed: preparation,
        environment: fixture.environment,
        scan: { _, _, _ in fixture.diagnostic() },
        reconcileAfterLaunch: { _ in (fixture.diagnostic(), fixture.environment) },
        updateRunner: fixture.queryRunner(),
        operationRunner: blockedRunner,
        gate: held
    )
    #expect(blocked.state == .cancelled)
    #expect(!blocked.processStarted)
    #expect(blockedRunner.invocations.isEmpty)
    #expect(try uvOpEmptyDirectory(base))
    await held.release()

    // A released preparation cannot be executed afterwards.
    let replayRunner = UvOpMutationRunner()
    let replay = await UvToolUpdateOperation.execute(
        confirmed: preparation,
        environment: fixture.environment,
        scan: { _, _, _ in fixture.diagnostic() },
        reconcileAfterLaunch: { _ in (fixture.diagnostic(), fixture.environment) },
        updateRunner: fixture.queryRunner(),
        operationRunner: replayRunner,
        gate: OperationExecutionGate()
    )
    #expect(replay.state == .failed)
    #expect(!replay.processStarted)
    #expect(replayRunner.invocations.isEmpty)
}

@Test func uvUpdateReconcilesUnchangedDowngradeAndChangedOnError() async throws {
    // Exit zero with an unchanged version is not success.
    let unchanged = try UvOpFixture("unchanged")
    defer { try? FileManager.default.removeItem(at: unchanged.root) }
    let unchangedOutcome = try await runUpdate(
        fixture: unchanged,
        onLaunch: { try? unchanged.applyUpgrade(to: "0.86.2") }
    )
    #expect(unchangedOutcome.state == .uncertain)
    #expect(unchangedOutcome.processStarted)
    #expect(unchangedOutcome.reconciliation?.advance == .unchanged)
    #expect(unchangedOutcome.message != nil)

    // Exit zero with a downgrade is reported as a downgrade, never success.
    let downgrade = try UvOpFixture("downgrade")
    defer { try? FileManager.default.removeItem(at: downgrade.root) }
    let downgradeOutcome = try await runUpdate(
        fixture: downgrade,
        onLaunch: { try? downgrade.applyUpgrade(to: "0.85.0") }
    )
    #expect(downgradeOutcome.state == .uncertain)
    #expect(downgradeOutcome.reconciliation?.advance == .downgrade)

    // A nonzero exit that did change state reports both facts and stays failed.
    let changedOnError = try UvOpFixture("changed-on-error")
    defer { try? FileManager.default.removeItem(at: changedOnError.root) }
    let changedOutcome = try await runUpdate(
        fixture: changedOnError,
        result: OperationCommandResult(
            stdout: Data(), stderr: Data("error: resolver failed\n".utf8),
            stdoutTruncated: false, stderrTruncated: false,
            exitStatus: 2, processStarted: true,
            timedOut: false, cancelled: false, cleanupWarning: false
        ),
        onLaunch: { try? changedOnError.applyUpgrade(to: "0.87.0") }
    )
    #expect(changedOutcome.state == .failed)
    #expect(changedOutcome.processStarted)
    #expect(changedOutcome.exitStatus == 2)
    #expect(changedOutcome.reconciliation?.advance == .newer)

    // A timeout after launch is interrupted, and its post-state is still measured.
    let timedOut = try UvOpFixture("timed-out")
    defer { try? FileManager.default.removeItem(at: timedOut.root) }
    let timedOutOutcome = try await runUpdate(
        fixture: timedOut,
        result: OperationCommandResult(
            stdout: Data(), stderr: Data(),
            stdoutTruncated: false, stderrTruncated: false,
            exitStatus: nil, processStarted: true,
            timedOut: true, cancelled: false, cleanupWarning: false
        ),
        onLaunch: { try? timedOut.applyUpgrade(to: "0.87.0") }
    )
    #expect(timedOutOutcome.state == .interrupted)
    #expect(timedOutOutcome.processStarted)
    #expect(timedOutOutcome.reconciliation?.advance == .newer)

    // A lost mutation-scope proof (a duplicated receipt index) blocks success.
    let proofLoss = try UvOpFixture("proof-loss")
    defer { try? FileManager.default.removeItem(at: proofLoss.root) }
    let proofLossOutcome = try await runUpdate(
        fixture: proofLoss,
        onLaunch: {
            try? proofLoss.applyUpgrade(to: "0.87.0")
            let receipt = proofLoss.envRoot.appendingPathComponent("uv-receipt.toml")
            let original = (try? String(contentsOf: receipt, encoding: .utf8)) ?? ""
            let duplicated = original.replacingOccurrences(
                of: "index = [{ url = \"https://pypi.org/simple\", explicit = false, default = true, format = \"simple\", authenticate = \"auto\" }]",
                with: "index = [{ url = \"https://pypi.org/simple\", explicit = false, default = true, format = \"simple\", authenticate = \"auto\" }, { url = \"https://pypi.org/simple\", explicit = false, default = true, format = \"simple\", authenticate = \"auto\" }]"
            )
            try? uvOpWrite(receipt, duplicated)
        }
    )
    #expect(proofLossOutcome.state == .uncertain)
    #expect(proofLossOutcome.reconciliation?.proofIntact == false)
}

@Test func uvUpdateAcceptsANewReleaseWithItsOwnRequiresPython() async throws {
    // The new release's own `Requires-Python` is not a receipt constraint: C already filtered the
    // candidate against this environment's interpreter, so the upgrade still succeeds.
    let fixture = try UvOpFixture("new-requires-python")
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let outcome = try await runUpdate(
        fixture: fixture,
        onLaunch: {
            try? fixture.applyUpgrade(to: "0.87.0")
            try? fixture.writeMetadata(version: "0.87.0", requiresPython: ">=3.11")
        }
    )
    #expect(outcome.state == .succeeded)
    #expect(outcome.reconciliation?.afterVersion == "0.87.0")
    #expect(outcome.reconciliation?.proofIntact == true)
}

private func runUpdate(
    fixture: UvOpFixture,
    result: OperationCommandResult = OperationCommandResult(
        stdout: Data(), stderr: Data(),
        stdoutTruncated: false, stderrTruncated: false,
        exitStatus: 0, processStarted: true,
        timedOut: false, cancelled: false, cleanupWarning: false
    ),
    queryRunner: UvOpQueryRunner? = nil,
    onLaunch: @escaping @Sendable () -> Void
) async throws -> UvToolUpdateOutcome {
    let definition = try fixture.definition(acceptedOperations: [.uvToolUpdate])
    let base = try uvOpOperationBase(fixture)
    let readRunner = queryRunner ?? fixture.queryRunner()
    let prepareResult = await UvToolUpdateOperation.prepare(
        definition: definition,
        diagnostic: fixture.diagnostic(),
        environment: fixture.environment,
        currentDirectory: fixture.root.path,
        runner: readRunner,
        gate: OperationExecutionGate(),
        operationRootBaseURL: base
    )
    guard case .ready(let preparation) = prepareResult else {
        Issue.record("the fixture must prepare")
        return UvToolUpdateOutcome(
            preview: UvToolUpdatePreview(
                registryID: "aider-id", displayName: "Aider", packageName: "aider-chat",
                selectedEntryPath: "", selectedTarget: "", installedVersion: "",
                targetVersion: "", interpreterVersion: "", baseInterpreterPath: "",
                managedShimNames: [], receiptConstraints: [], extras: [],
                index: "", managerPath: "", toolDir: "", binDir: "",
                installationRoot: "", workingDirectory: "", executablePath: "",
                arguments: [], timeoutSeconds: 0, effect: ""
            ),
            state: .failed, stdout: Data(), stderr: Data(),
            stdoutTruncated: false, stderrTruncated: false, exitStatus: nil,
            processStarted: false, reconciliation: nil, cleanupWarnings: [], message: nil
        )
    }
    return await UvToolUpdateOperation.execute(
        confirmed: preparation,
        environment: fixture.environment,
        scan: { _, _, _ in fixture.diagnostic() },
        reconcileAfterLaunch: { _ in (fixture.diagnostic(), fixture.environment) },
        updateRunner: readRunner,
        operationRunner: UvOpMutationRunner(result: result, onLaunch: onLaunch),
        gate: OperationExecutionGate()
    )
}

// MARK: - Uninstall

@Test func uvUninstallPreparesAnOfflineLiteralArgv() async throws {
    let fixture = try UvOpFixture("uninstall-prepare")
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let base = try uvOpOperationBase(fixture)
    let queryRunner = fixture.queryRunner()

    let result = await UvToolUninstallOperation.prepare(
        definition: try fixture.definition(acceptedOperations: [.uvToolUninstall]),
        diagnostic: fixture.diagnostic(),
        environment: fixture.environment,
        currentDirectory: fixture.root.path,
        runner: queryRunner,
        gate: OperationExecutionGate(),
        operationRootBaseURL: base
    )
    guard case .ready(let preparation) = result else {
        Issue.record("the fixture must prepare an uninstall")
        return
    }
    #expect(preparation.preview.packageName == "aider-chat")
    #expect(preparation.preview.managedShimNames == ["aider", "aider-helper"])
    #expect(preparation.preview.timeoutSeconds == 60)
    #expect(preparation.preview.executablePath == fixture.manager.path)
    #expect(preparation.preview.arguments == ["tool", "uninstall", "--no-progress", "aider-chat"])
    // Preparation performs no registry or cache request at all.
    #expect(queryRunner.registryRequests == 0)
    #expect(queryRunner.uvArguments == [
        ["tool", "dir"], ["tool", "dir", "--bin"],
        ["tool", "dir"], ["tool", "dir", "--bin"],
    ])
    #expect(UvToolUninstallOperation.cancel(preparation))
    #expect(try uvOpEmptyDirectory(base))
}

@Test func uvUninstallRefusesUnprovenShimsAndAmbiguousTargets() async throws {
    let missing = try UvOpFixture("uninstall-shim")
    defer { try? FileManager.default.removeItem(at: missing.root) }
    uvOpRemoveIfPresent(missing.binDir.appendingPathComponent(uvOpHelperScript))
    let missingResult = await UvToolUninstallOperation.prepare(
        definition: try missing.definition(acceptedOperations: [.uvToolUninstall]),
        diagnostic: missing.diagnostic(),
        environment: missing.environment,
        currentDirectory: missing.root.path,
        runner: missing.queryRunner(),
        gate: OperationExecutionGate(),
        operationRootBaseURL: try uvOpOperationBase(missing)
    )
    #expect(missingResult.unavailableReasonForTest == .managedShimUnproven)

    let ambiguous = try UvOpFixture("uninstall-ambiguous")
    defer { try? FileManager.default.removeItem(at: ambiguous.root) }
    try FileManager.default.createDirectory(
        at: ambiguous.toolDir.appendingPathComponent("aider_chat", isDirectory: true),
        withIntermediateDirectories: true
    )
    let ambiguousResult = await UvToolUninstallOperation.prepare(
        definition: try ambiguous.definition(acceptedOperations: [.uvToolUninstall]),
        diagnostic: ambiguous.diagnostic(),
        environment: ambiguous.environment,
        currentDirectory: ambiguous.root.path,
        runner: ambiguous.queryRunner(),
        gate: OperationExecutionGate(),
        operationRootBaseURL: try uvOpOperationBase(ambiguous)
    )
    #expect(ambiguousResult.unavailableReasonForTest == .ambiguousEnvironment)

    // A pinned, direct-source receipt still uninstalls: no registry read, no unpin.
    let pinned = try UvOpFixture(
        "uninstall-pinned", indexMode: .directSource, primarySpecifier: "==0.86.2"
    )
    defer { try? FileManager.default.removeItem(at: pinned.root) }
    let pinnedQuery = pinned.queryRunner()
    let pinnedResult = await UvToolUninstallOperation.prepare(
        definition: try pinned.definition(acceptedOperations: [.uvToolUninstall]),
        diagnostic: pinned.diagnostic(),
        environment: pinned.environment,
        currentDirectory: pinned.root.path,
        runner: pinnedQuery,
        gate: OperationExecutionGate(),
        operationRootBaseURL: try uvOpOperationBase(pinned)
    )
    guard case .ready(let pinnedPreparation) = pinnedResult else {
        Issue.record("a pinned/direct receipt must still be uninstallable")
        return
    }
    #expect(pinnedQuery.registryRequests == 0)
    #expect(UvToolUninstallOperation.cancel(pinnedPreparation))
}

@Test func uvPrepareRequiresExactLexicalShimPathsForEveryShim() async throws {
    func rewriteReceipt(_ fixture: UvOpFixture, replacing from: String, with to: String) throws {
        let url = fixture.envRoot.appendingPathComponent("uv-receipt.toml")
        let text = try String(contentsOf: url, encoding: .utf8)
        #expect(text.contains(from))
        try uvOpWrite(url, text.replacingOccurrences(of: from, with: to))
    }

    // The diagnostic's selected entry must be the exact lexical direct child of the proved shim
    // root. A spelling that only standardizes to the same node is not the receipt's child.
    let selected = try UvOpFixture("exact-selected")
    defer { try? FileManager.default.removeItem(at: selected.root) }
    for entry in [selected.binDir.path + "/./aider", selected.binDir.path + "//aider"] {
        let queryRunner = selected.queryRunner()
        let update = await UvToolUpdateOperation.prepare(
            definition: try selected.definition(acceptedOperations: [.uvToolUpdate]),
            diagnostic: selected.diagnostic(entryPath: entry),
            environment: selected.environment,
            currentDirectory: selected.root.path,
            runner: queryRunner,
            gate: OperationExecutionGate(),
            operationRootBaseURL: try uvOpOperationBase(selected)
        )
        #expect(update.unavailableReasonForTest == .managedShimUnproven, "\(entry)")
        #expect(queryRunner.registryRequests == 0)
        let uninstall = await UvToolUninstallOperation.prepare(
            definition: try selected.definition(acceptedOperations: [.uvToolUninstall]),
            diagnostic: selected.diagnostic(entryPath: entry),
            environment: selected.environment,
            currentDirectory: selected.root.path,
            runner: selected.queryRunner(),
            gate: OperationExecutionGate(),
            operationRootBaseURL: try uvOpOperationBase(selected)
        )
        #expect(uninstall.unavailableReasonForTest == .managedShimUnproven, "\(entry)")
    }

    // A secondary receipt shim spelled with `/./` is refused on both operations.
    let secondary = try UvOpFixture("exact-secondary")
    defer { try? FileManager.default.removeItem(at: secondary.root) }
    try rewriteReceipt(
        secondary,
        replacing: secondary.binDir.path + "/aider-helper",
        with: secondary.binDir.path + "/./aider-helper"
    )
    let secondaryQuery = secondary.queryRunner()
    let secondaryUpdate = await UvToolUpdateOperation.prepare(
        definition: try secondary.definition(acceptedOperations: [.uvToolUpdate]),
        diagnostic: secondary.diagnostic(),
        environment: secondary.environment,
        currentDirectory: secondary.root.path,
        runner: secondaryQuery,
        gate: OperationExecutionGate(),
        operationRootBaseURL: try uvOpOperationBase(secondary)
    )
    #expect(secondaryUpdate.unavailableReasonForTest == .managedShimUnproven)
    #expect(secondaryQuery.registryRequests == 0)
    let secondaryUninstall = await UvToolUninstallOperation.prepare(
        definition: try secondary.definition(acceptedOperations: [.uvToolUninstall]),
        diagnostic: secondary.diagnostic(),
        environment: secondary.environment,
        currentDirectory: secondary.root.path,
        runner: secondary.queryRunner(),
        gate: OperationExecutionGate(),
        operationRootBaseURL: try uvOpOperationBase(secondary)
    )
    #expect(secondaryUninstall.unavailableReasonForTest == .managedShimUnproven)

    // The selected receipt entry is bound the same exact way, so `..` is refused as well.
    let receiptSelected = try UvOpFixture("exact-receipt-selected")
    defer { try? FileManager.default.removeItem(at: receiptSelected.root) }
    try rewriteReceipt(
        receiptSelected,
        replacing: receiptSelected.binDir.path + "/aider\"",
        with: receiptSelected.binDir.path + "/../bin/aider\""
    )
    let receiptQuery = receiptSelected.queryRunner()
    let receiptUpdate = await UvToolUpdateOperation.prepare(
        definition: try receiptSelected.definition(acceptedOperations: [.uvToolUpdate]),
        diagnostic: receiptSelected.diagnostic(),
        environment: receiptSelected.environment,
        currentDirectory: receiptSelected.root.path,
        runner: receiptQuery,
        gate: OperationExecutionGate(),
        operationRootBaseURL: try uvOpOperationBase(receiptSelected)
    )
    #expect(receiptUpdate.unavailableReasonForTest == .managedShimUnproven)
    #expect(receiptQuery.registryRequests == 0)
    let receiptUninstall = await UvToolUninstallOperation.prepare(
        definition: try receiptSelected.definition(acceptedOperations: [.uvToolUninstall]),
        diagnostic: receiptSelected.diagnostic(),
        environment: receiptSelected.environment,
        currentDirectory: receiptSelected.root.path,
        runner: receiptSelected.queryRunner(),
        gate: OperationExecutionGate(),
        operationRootBaseURL: try uvOpOperationBase(receiptSelected)
    )
    #expect(receiptUninstall.unavailableReasonForTest == .managedShimUnproven)
}

@Test func uvPrepareRefusesAMalformedReceiptBeforeAnyRegistryRead() async throws {
    let fixture = try UvOpFixture("malformed-receipt")
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    // A truncated array is not a proof input; both operations refuse before any network read.
    try uvOpWrite(
        fixture.envRoot.appendingPathComponent("uv-receipt.toml"),
        "[tool]\nrequirements = [{ name = \"aider-chat\" }\n"
    )
    let queryRunner = fixture.queryRunner()
    let update = await UvToolUpdateOperation.prepare(
        definition: try fixture.definition(acceptedOperations: [.uvToolUpdate]),
        diagnostic: fixture.diagnostic(),
        environment: fixture.environment,
        currentDirectory: fixture.root.path,
        runner: queryRunner,
        gate: OperationExecutionGate(),
        operationRootBaseURL: try uvOpOperationBase(fixture)
    )
    #expect(update.unavailableReasonForTest == .identityUnverified)
    #expect(queryRunner.registryRequests == 0)
    let uninstall = await UvToolUninstallOperation.prepare(
        definition: try fixture.definition(acceptedOperations: [.uvToolUninstall]),
        diagnostic: fixture.diagnostic(),
        environment: fixture.environment,
        currentDirectory: fixture.root.path,
        runner: fixture.queryRunner(),
        gate: OperationExecutionGate(),
        operationRootBaseURL: try uvOpOperationBase(fixture)
    )
    #expect(uninstall.unavailableReasonForTest == .identityUnverified)
}

@Test func uvUninstallLaunchesOfflineAndClassifiesThePostState() async throws {
    let fixture = try UvOpFixture("uninstall-execute")
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let definition = try fixture.definition(acceptedOperations: [.uvToolUninstall])
    let base = try uvOpOperationBase(fixture)

    let prepareResult = await UvToolUninstallOperation.prepare(
        definition: definition,
        diagnostic: fixture.diagnostic(),
        environment: fixture.environment,
        currentDirectory: fixture.root.path,
        runner: fixture.queryRunner(),
        gate: OperationExecutionGate(),
        operationRootBaseURL: base
    )
    guard case .ready(let preparation) = prepareResult else {
        Issue.record("the fixture must prepare an uninstall")
        return
    }
    let mutationRunner = UvOpMutationRunner(onLaunch: { fixture.applyUninstall() })
    let outcome = await UvToolUninstallOperation.execute(
        confirmed: preparation,
        environment: fixture.environment,
        scan: { _, _, _ in fixture.diagnostic() },
        reconcileAfterLaunch: { _ in (fixture.diagnostic(), fixture.environment) },
        updateRunner: fixture.queryRunner(),
        operationRunner: mutationRunner,
        gate: OperationExecutionGate()
    )

    #expect(outcome.state == .succeeded)
    #expect(outcome.processStarted)
    #expect(outcome.exitStatus == 0)
    let delta = try #require(outcome.reconciliation)
    #expect(delta.environmentAbsent)
    #expect(!delta.environmentReplaced)
    #expect(delta.remainingShims.isEmpty)
    #expect(delta.replacedShims.isEmpty)
    #expect(delta.rootsUnchanged)
    #expect(!delta.observationFailed)
    #expect(delta.removalState == .uninstalled)
    #expect(delta.remainingExecutablePath == nil)
    #expect(delta.afterInstallState == .notInstalled)

    let invocation = try #require(mutationRunner.invocations.first)
    #expect(mutationRunner.invocations.count == 1)
    #expect(invocation.arguments == ["tool", "uninstall", "--no-progress", "aider-chat"])
    #expect(invocation.timeout == 60)
    #expect(invocation.environment["UV_OFFLINE"] == "1")
    #expect(invocation.environment["UV_NO_CONFIG"] == "1")
    #expect(invocation.environment["UV_NO_CACHE"] == "1")
    #expect(invocation.environment["UV_TOOL_DIR"] == fixture.toolDirCanonical)
    #expect(invocation.environment["UV_TOOL_BIN_DIR"] == fixture.binDirCanonical)
    #expect(invocation.environment["UV_PYTHON"] == nil)
    #expect(try uvOpEmptyDirectory(base))
}

@Test func uvUninstallDisclosesRemainingAndReplacedEntries() async throws {
    // A shadowed copy on a different path is disclosed, not folded into a plain uninstall.
    let shadowed = try UvOpFixture("uninstall-shadowed")
    defer { try? FileManager.default.removeItem(at: shadowed.root) }
    let shadowPrepare = await UvToolUninstallOperation.prepare(
        definition: try shadowed.definition(acceptedOperations: [.uvToolUninstall]),
        diagnostic: shadowed.diagnostic(),
        environment: shadowed.environment,
        currentDirectory: shadowed.root.path,
        runner: shadowed.queryRunner(),
        gate: OperationExecutionGate(),
        operationRootBaseURL: try uvOpOperationBase(shadowed)
    )
    guard case .ready(let shadowPreparation) = shadowPrepare else {
        Issue.record("the fixture must prepare")
        return
    }
    let remaining = shadowed.root.appendingPathComponent("other-bin/aider")
    try uvOpWriteExecutable(remaining, "#!/bin/sh\necho shadow\n")
    let shadowOutcome = await UvToolUninstallOperation.execute(
        confirmed: shadowPreparation,
        environment: shadowed.environment,
        scan: { _, _, _ in shadowed.diagnostic() },
        reconcileAfterLaunch: { _ in
            (shadowed.diagnostic(entryPath: remaining.path), shadowed.environment)
        },
        updateRunner: shadowed.queryRunner(),
        operationRunner: UvOpMutationRunner(onLaunch: { shadowed.applyUninstall() }),
        gate: OperationExecutionGate()
    )
    #expect(shadowOutcome.state == .succeeded)
    #expect(shadowOutcome.reconciliation?.removalState
        == .uninstalledWithRemainingExecutable(remainingPath: remaining.path))

    // Shims left in place are partial, and never reported as removed.
    let partial = try UvOpFixture("uninstall-partial")
    defer { try? FileManager.default.removeItem(at: partial.root) }
    let partialPrepare = await UvToolUninstallOperation.prepare(
        definition: try partial.definition(acceptedOperations: [.uvToolUninstall]),
        diagnostic: partial.diagnostic(),
        environment: partial.environment,
        currentDirectory: partial.root.path,
        runner: partial.queryRunner(),
        gate: OperationExecutionGate(),
        operationRootBaseURL: try uvOpOperationBase(partial)
    )
    guard case .ready(let partialPreparation) = partialPrepare else {
        Issue.record("the fixture must prepare")
        return
    }
    let partialOutcome = await UvToolUninstallOperation.execute(
        confirmed: partialPreparation,
        environment: partial.environment,
        scan: { _, _, _ in partial.diagnostic() },
        reconcileAfterLaunch: { _ in (partial.diagnostic(), partial.environment) },
        updateRunner: partial.queryRunner(),
        operationRunner: UvOpMutationRunner(onLaunch: {
            try? FileManager.default.removeItem(at: partial.envRoot)
            uvOpRemoveIfPresent(partial.binDir.appendingPathComponent("aider"))
        }),
        gate: OperationExecutionGate()
    )
    #expect(partialOutcome.state == .uncertain)
    #expect(partialOutcome.reconciliation?.remainingShims == ["aider-helper"])
    #expect(partialOutcome.reconciliation?.removedCleanly == false)
    #expect(partialOutcome.message
        == "The recorded environment is gone. Shims still pointing to the recorded installation: aider-helper.")

    // A shim replaced by another manager is disclosed and never removed.
    let replaced = try UvOpFixture("uninstall-replaced")
    defer { try? FileManager.default.removeItem(at: replaced.root) }
    let replacedPrepare = await UvToolUninstallOperation.prepare(
        definition: try replaced.definition(acceptedOperations: [.uvToolUninstall]),
        diagnostic: replaced.diagnostic(),
        environment: replaced.environment,
        currentDirectory: replaced.root.path,
        runner: replaced.queryRunner(),
        gate: OperationExecutionGate(),
        operationRootBaseURL: try uvOpOperationBase(replaced)
    )
    guard case .ready(let replacedPreparation) = replacedPrepare else {
        Issue.record("the fixture must prepare")
        return
    }
    let replacement = replaced.root.appendingPathComponent("replacement/aider")
    try uvOpWriteExecutable(replacement, "#!/bin/sh\necho replacement\n")
    let replacementOutcome = await UvToolUninstallOperation.execute(
        confirmed: replacedPreparation,
        environment: replaced.environment,
        scan: { _, _, _ in replaced.diagnostic() },
        reconcileAfterLaunch: { _ in
            (replaced.diagnostic(entryPath: replacement.path), replaced.environment)
        },
        updateRunner: replaced.queryRunner(),
        operationRunner: UvOpMutationRunner(onLaunch: {
            try? replaced.applyUninstallFilesKeepingShimSlot(replacement: replacement.path)
        }),
        gate: OperationExecutionGate()
    )
    #expect(replacementOutcome.state == .uncertain)
    #expect(replacementOutcome.reconciliation?.replacedShims == ["aider"])
    #expect(replacementOutcome.reconciliation?.removalState == .replaced(remainingShims: ["aider"]))
    #expect(replacementOutcome.message
        == "The recorded environment is gone. Replaced shims: aider.")
    // The replacement entry itself is untouched.
    #expect(FileManager.default.fileExists(atPath: replacement.path))

    // An environment that is still present is partial even with a zero exit.
    let present = try UvOpFixture("uninstall-present")
    defer { try? FileManager.default.removeItem(at: present.root) }
    let presentPrepare = await UvToolUninstallOperation.prepare(
        definition: try present.definition(acceptedOperations: [.uvToolUninstall]),
        diagnostic: present.diagnostic(),
        environment: present.environment,
        currentDirectory: present.root.path,
        runner: present.queryRunner(),
        gate: OperationExecutionGate(),
        operationRootBaseURL: try uvOpOperationBase(present)
    )
    guard case .ready(let presentPreparation) = presentPrepare else {
        Issue.record("the fixture must prepare")
        return
    }
    let presentOutcome = await UvToolUninstallOperation.execute(
        confirmed: presentPreparation,
        environment: present.environment,
        scan: { _, _, _ in present.diagnostic() },
        reconcileAfterLaunch: { _ in (present.diagnostic(), present.environment) },
        updateRunner: present.queryRunner(),
        operationRunner: UvOpMutationRunner(),
        gate: OperationExecutionGate()
    )
    #expect(presentOutcome.state == .uncertain)
    #expect(presentOutcome.reconciliation?.removalState
        == .partial(remainingShims: ["aider", "aider-helper"], environmentRemains: true))
    #expect(presentOutcome.message
        == "The recorded environment is still present. Shims still pointing to the recorded installation: aider, aider-helper.")

    // A vanished bin root cannot be observed, so nothing is called removed.
    let unobservable = try UvOpFixture("uninstall-unobservable")
    defer { try? FileManager.default.removeItem(at: unobservable.root) }
    let unobservablePrepare = await UvToolUninstallOperation.prepare(
        definition: try unobservable.definition(acceptedOperations: [.uvToolUninstall]),
        diagnostic: unobservable.diagnostic(),
        environment: unobservable.environment,
        currentDirectory: unobservable.root.path,
        runner: unobservable.queryRunner(),
        gate: OperationExecutionGate(),
        operationRootBaseURL: try uvOpOperationBase(unobservable)
    )
    guard case .ready(let unobservablePreparation) = unobservablePrepare else {
        Issue.record("the fixture must prepare")
        return
    }
    let unobservableOutcome = await UvToolUninstallOperation.execute(
        confirmed: unobservablePreparation,
        environment: unobservable.environment,
        scan: { _, _, _ in unobservable.diagnostic() },
        reconcileAfterLaunch: { _ in (unobservable.diagnostic(), unobservable.environment) },
        updateRunner: unobservable.queryRunner(),
        operationRunner: UvOpMutationRunner(onLaunch: {
            try? FileManager.default.removeItem(at: unobservable.binDir)
        }),
        gate: OperationExecutionGate()
    )
    #expect(unobservableOutcome.state == .uncertain)
    #expect(unobservableOutcome.reconciliation?.removalState == .unresolved)
}

@Test func uvUninstallReconcileKeepsInconsistentSelectionUnresolvedAndAbsenceClean() async throws {
    // An incoherent rescan is a contradiction, never an absence: it stays unresolved with the
    // .inconsistentSelection reason even when the environment and every shim are gone.
    let inconsistent = try UvOpFixture("uninstall-inconsistent")
    defer { try? FileManager.default.removeItem(at: inconsistent.root) }
    let inconsistentPrepare = await UvToolUninstallOperation.prepare(
        definition: try inconsistent.definition(acceptedOperations: [.uvToolUninstall]),
        diagnostic: inconsistent.diagnostic(),
        environment: inconsistent.environment,
        currentDirectory: inconsistent.root.path,
        runner: inconsistent.queryRunner(),
        gate: OperationExecutionGate(),
        operationRootBaseURL: try uvOpOperationBase(inconsistent)
    )
    guard case .ready(let inconsistentPreparation) = inconsistentPrepare else {
        Issue.record("the fixture must prepare")
        return
    }
    let incoherent = uvOpIncoherentDiagnostic(inconsistent.diagnostic())
    let inconsistentOutcome = await UvToolUninstallOperation.execute(
        confirmed: inconsistentPreparation,
        environment: inconsistent.environment,
        scan: { _, _, _ in inconsistent.diagnostic() },
        reconcileAfterLaunch: { _ in (incoherent, inconsistent.environment) },
        updateRunner: inconsistent.queryRunner(),
        operationRunner: UvOpMutationRunner(onLaunch: { inconsistent.applyUninstall() }),
        gate: OperationExecutionGate()
    )
    #expect(inconsistentOutcome.state == .uncertain)
    let inconsistentDelta = try #require(inconsistentOutcome.reconciliation)
    #expect(inconsistentDelta.environmentAbsent)
    #expect(inconsistentDelta.remainingShims.isEmpty)
    #expect(inconsistentDelta.replacedShims.isEmpty)
    #expect(inconsistentDelta.rootsUnchanged)
    #expect(inconsistentDelta.observationFailed)
    #expect(inconsistentDelta.removalState == .unresolved)
    #expect(!inconsistentDelta.removedCleanly)
    #expect(inconsistentDelta.ownership?.unknownReasonForTest == .inconsistentSelection)
    #expect(inconsistentOutcome.message
        == "uv exited, but the post-state could not be observed completely.")

    // A genuinely absent installation stays a clean, .notInstalled success.
    let absent = try UvOpFixture("uninstall-absent")
    defer { try? FileManager.default.removeItem(at: absent.root) }
    let absentPrepare = await UvToolUninstallOperation.prepare(
        definition: try absent.definition(acceptedOperations: [.uvToolUninstall]),
        diagnostic: absent.diagnostic(),
        environment: absent.environment,
        currentDirectory: absent.root.path,
        runner: absent.queryRunner(),
        gate: OperationExecutionGate(),
        operationRootBaseURL: try uvOpOperationBase(absent)
    )
    guard case .ready(let absentPreparation) = absentPrepare else {
        Issue.record("the fixture must prepare")
        return
    }
    let absentOutcome = await UvToolUninstallOperation.execute(
        confirmed: absentPreparation,
        environment: absent.environment,
        scan: { _, _, _ in absent.diagnostic() },
        reconcileAfterLaunch: { _ in (absent.notInstalledDiagnostic(), absent.environment) },
        updateRunner: absent.queryRunner(),
        operationRunner: UvOpMutationRunner(onLaunch: { absent.applyUninstall() }),
        gate: OperationExecutionGate()
    )
    #expect(absentOutcome.state == .succeeded)
    let absentDelta = try #require(absentOutcome.reconciliation)
    #expect(absentDelta.environmentAbsent)
    #expect(!absentDelta.observationFailed)
    #expect(absentDelta.removalState == .uninstalled)
    #expect(absentDelta.removedCleanly)
    #expect(absentDelta.ownership?.unknownReasonForTest == .notInstalled)
    #expect(absentOutcome.message == nil)
}

@Test func uvUninstallReplacedEnvironmentAloneNamesNoShimSlot() async throws {
    // Only the recorded environment path is replaced; every shim slot is gone. The result must not
    // invent an empty shim name or claim that nothing was removed.
    let fixture = try UvOpFixture("uninstall-env-replaced")
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let prepareResult = await UvToolUninstallOperation.prepare(
        definition: try fixture.definition(acceptedOperations: [.uvToolUninstall]),
        diagnostic: fixture.diagnostic(),
        environment: fixture.environment,
        currentDirectory: fixture.root.path,
        runner: fixture.queryRunner(),
        gate: OperationExecutionGate(),
        operationRootBaseURL: try uvOpOperationBase(fixture)
    )
    guard case .ready(let preparation) = prepareResult else {
        Issue.record("the fixture must prepare")
        return
    }
    let outcome = await UvToolUninstallOperation.execute(
        confirmed: preparation,
        environment: fixture.environment,
        scan: { _, _, _ in fixture.diagnostic() },
        reconcileAfterLaunch: { _ in (fixture.notInstalledDiagnostic(), fixture.environment) },
        updateRunner: fixture.queryRunner(),
        operationRunner: UvOpMutationRunner(onLaunch: {
            try? FileManager.default.removeItem(at: fixture.envRoot)
            for name in ["aider", uvOpHelperScript] {
                uvOpRemoveIfPresent(fixture.binDir.appendingPathComponent(name))
            }
            try? FileManager.default.createDirectory(
                at: fixture.envRoot, withIntermediateDirectories: true
            )
        }),
        gate: OperationExecutionGate()
    )
    #expect(outcome.state == .uncertain)
    let delta = try #require(outcome.reconciliation)
    #expect(delta.environmentReplaced)
    #expect(!delta.environmentAbsent)
    #expect(delta.replacedShims.isEmpty)
    #expect(delta.remainingShims.isEmpty)
    #expect(delta.removalState == .replaced(remainingShims: []))
    #expect(!delta.removedCleanly)
    #expect(outcome.message
        == "A different directory now occupies the recorded environment path. All recorded shims are gone.")
}

@Test func uvUninstallRefusesBeforeObservationWithoutTheGrant() async throws {
    let fixture = try UvOpFixture("uninstall-no-grant")
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let base = try uvOpOperationBase(fixture)
    let queryRunner = fixture.queryRunner()

    let result = await UvToolUninstallOperation.prepare(
        definition: try fixture.definition(acceptedOperations: []),
        diagnostic: fixture.diagnostic(),
        environment: fixture.environment,
        currentDirectory: fixture.root.path,
        runner: queryRunner,
        gate: OperationExecutionGate(),
        operationRootBaseURL: base
    )
    guard case .unavailable(let reason) = result else {
        Issue.record("an unaccepted uninstall must refuse preparation")
        return
    }
    #expect(reason == .operationNotAccepted)
    #expect(queryRunner.invocations.isEmpty)
    #expect(try uvOpEmptyDirectory(base))
}

// MARK: - Execute-entry gate and isolation

@Test func uvExecuteRefusesBeforeIOWithoutTheGrant() async throws {
    // A forged preparation whose definition carries no grant must be refused by `execute` itself,
    // before the gate, any observation or any process, and its owned root must be released.
    let fixture = try UvOpFixture("execute-gate")
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let base = try uvOpOperationBase(fixture)
    let definition = try fixture.definition(acceptedOperations: [])
    let evidence = try makeDummyEvidence(fixture: fixture)
    let preview = makeDummyPreview(
        arguments: ["tool", "upgrade", "aider-chat"],
        executablePath: fixture.manager.path,
        workingDirectory: ""
    )
    let root = try #require(claimOperationRoot(base))
    let plan = UvToolUpdatePlan(
        definition: definition,
        diagnostic: fixture.notInstalledDiagnostic(),
        evidence: evidence,
        installedVersion: try #require(PEP440Version("0.86.2")),
        primarySpecifier: nil,
        targetVersion: try #require(PEP440Version("0.87.0")),
        environment: fixture.environment,
        environmentFingerprint: UvToolOperationEnvironment.contextFingerprint(
            environment: fixture.environment, currentDirectory: fixture.root.path
        ),
        currentDirectory: fixture.root.path,
        updateRunner: fixture.queryRunner(),
        root: root,
        arguments: ["tool", "upgrade", "aider-chat"],
        preview: preview
    )
    let preparation = UvToolUpdatePreparation(preview: preview, plan: plan)
    let runner = UvOpMutationRunner()
    let gate = OperationExecutionGate()
    let outcome = await UvToolUpdateOperation.execute(
        confirmed: preparation,
        environment: fixture.environment,
        scan: { _, _, _ in
            Issue.record("an unaccepted execute must not scan")
            return nil
        },
        reconcileAfterLaunch: { _ in
            Issue.record("an unaccepted execute must not reconcile")
            return nil
        },
        updateRunner: fixture.queryRunner(),
        operationRunner: runner,
        gate: gate
    )
    #expect(outcome.state == .failed)
    #expect(!outcome.processStarted)
    #expect(outcome.message?.hasPrefix("Update is not yet accepted for this uv tool.") == true)
    #expect(runner.invocations.isEmpty)
    #expect(try uvOpEmptyDirectory(base))
    // The gate was never acquired by the refused call.
    #expect(await gate.acquire())
    await gate.release()
}

@Test func uvUpdateLeavesASiblingEnvironmentByteIdentical() async throws {
    let fixture = try UvOpFixture("sibling")
    defer { try? FileManager.default.removeItem(at: fixture.root) }

    // A second uv tool environment in the same tool root, with its own shim.
    let siblingRoot = fixture.toolDir.appendingPathComponent("hermes-agent", isDirectory: true)
    let siblingScript = siblingRoot.appendingPathComponent("bin/hermes")
    try uvOpWriteExecutable(siblingScript, "#!/bin/sh\nexit 0\n")
    let siblingShim = fixture.binDir.appendingPathComponent("hermes")
    try uvOpReplaceLink(at: siblingShim, destination: siblingScript.path)
    let siblingReceipt = siblingRoot.appendingPathComponent("uv-receipt.toml")
    try uvOpWrite(siblingReceipt, "[tool]\nrequirements = [{ name = \"hermes-agent\" }]\n")
    func manifest() throws -> [String] {
        var values: [String] = []
        for url in [siblingRoot, siblingReceipt, siblingScript, siblingShim] {
            var info = Darwin.stat()
            guard url.path.withCString({ Darwin.lstat($0, &info) }) == 0 else {
                values.append("absent \(url.path)")
                continue
            }
            values.append("\(url.path) \(info.st_dev) \(info.st_ino) \(info.st_size) \(info.st_mtimespec.tv_sec).\(info.st_mtimespec.tv_nsec)")
        }
        return values
    }
    let before = try manifest()

    let outcome = try await runUpdate(
        fixture: fixture,
        onLaunch: { try? fixture.applyUpgrade(to: "0.87.0") }
    )
    #expect(outcome.state == .succeeded)
    #expect(try manifest() == before)
}

// MARK: - Forged evidence helpers for the execute-entry gate proof

private func makeDummyDirectoryIdentity(_ path: String) -> DirectoryIdentity {
    DirectoryIdentity(
        canonicalPath: path, device: 1, inode: 2, mode: 0o040700, physicalPath: path
    )
}

private func makeDummyFileIdentity(_ path: String) -> FileIdentity {
    FileIdentity(
        canonicalPath: path,
        fingerprint: ExecutableFingerprint(
            device: 1, inode: 3, mode: 0o100644, size: 1,
            modifiedSeconds: 1, modifiedNanoseconds: 0,
            changedSeconds: 1, changedNanoseconds: 0
        )
    )
}

private func makeDummyEvidence(fixture: UvOpFixture) throws -> UvToolMutationEvidence {
    let installation = VerifiedInstallation(
        manager: .uvTool,
        packageName: "aider-chat",
        managerEntryPath: fixture.manager.path,
        managerTarget: fixture.manager.path,
        managerFingerprint: ExecutableFingerprint(
            device: 1, inode: 2, mode: 0o100755, size: 1,
            modifiedSeconds: 1, modifiedNanoseconds: 0,
            changedSeconds: 1, changedNanoseconds: 0
        ),
        managerRoot: fixture.toolDir.path,
        installationRoot: fixture.envRoot.path,
        selection: InstallationSelectionIdentity(
            entryPath: fixture.binDir.appendingPathComponent("aider").path,
            canonicalTarget: fixture.envBin.appendingPathComponent("aider").path,
            fingerprint: ExecutableFingerprint(
                device: 1, inode: 2, mode: 0o100755, size: 1,
                modifiedSeconds: 1, modifiedNanoseconds: 0,
                changedSeconds: 1, changedNanoseconds: 0
            )
        ),
        pythonEnvironment: PythonEnvironmentMetadata(
            installedVersion: "0.86.2",
            interpreterVersion: "3.15.2",
            requiresPython: ">=3.10",
            environmentKind: .uvTool,
            installer: "uv",
            indexProvenance: .publicPyPI,
            receiptConstraints: ["aider-chat"],
            extras: []
        )
    )
    return UvToolMutationEvidence(
        packageName: "aider-chat",
        normalizedPackageName: "aider-chat",
        installation: installation,
        manager: ObservedExecutable(
            entryPath: fixture.manager.path,
            canonicalTarget: fixture.manager.path,
            fingerprint: installation.managerFingerprint
        ),
        selection: ObservedExecutable(
            entryPath: installation.selection.entryPath,
            canonicalTarget: installation.selection.canonicalTarget,
            fingerprint: installation.selection.fingerprint
        ),
        toolDirPath: fixture.toolDir.path,
        toolDir: makeDummyDirectoryIdentity(fixture.toolDir.path),
        binDirPath: fixture.binDir.path,
        binDir: makeDummyDirectoryIdentity(fixture.binDir.path),
        installationRoot: makeDummyDirectoryIdentity(fixture.envRoot.path),
        envBin: makeDummyDirectoryIdentity(fixture.envBin.path),
        packageDirectoryName: "aider-chat",
        proofIdentities: UvToolProofIdentities(
            receipt: makeDummyFileIdentity(fixture.envRoot.appendingPathComponent("uv-receipt.toml").path),
            pyvenv: makeDummyFileIdentity(fixture.envRoot.appendingPathComponent("pyvenv.cfg").path),
            metadata: makeDummyFileIdentity(fixture.distInfo.appendingPathComponent("METADATA").path),
            record: makeDummyFileIdentity(fixture.distInfo.appendingPathComponent("RECORD").path)
        ),
        baseInterpreter: nil,
        baseHome: nil,
        basePrefix: nil,
        interpreterVersion: "3.15.2",
        managedShims: [],
        requirements: [UvToolRequirement(
            name: "aider-chat", specifier: nil, isPrimary: true
        )],
        indexProvenance: .publicPyPI,
        installedVersion: "0.86.2",
        requiresPython: ">=3.10",
        revalidateEvidence: { .proofChanged }
    )
}

private func makeDummyPreview(
    arguments: [String],
    executablePath: String,
    workingDirectory: String
) -> UvToolUpdatePreview {
    UvToolUpdatePreview(
        registryID: "aider-id",
        displayName: "Aider",
        packageName: "aider-chat",
        selectedEntryPath: "",
        selectedTarget: "",
        installedVersion: "0.86.2",
        targetVersion: "0.87.0",
        interpreterVersion: "3.15.2",
        baseInterpreterPath: "",
        managedShimNames: [],
        receiptConstraints: [],
        extras: [],
        index: "https://pypi.org/simple",
        managerPath: executablePath,
        toolDir: "",
        binDir: "",
        installationRoot: "",
        workingDirectory: workingDirectory,
        executablePath: executablePath,
        arguments: arguments,
        timeoutSeconds: 180,
        effect: ""
    )
}

// MARK: - Small conveniences

private extension UvToolUpdatePrepareResult {
    var unavailableReasonForTest: UvToolUpdateUnavailableReason? {
        if case .unavailable(let reason) = self { return reason }
        return nil
    }
}

private extension UvToolUninstallPrepareResult {
    var unavailableReasonForTest: UvToolUninstallUnavailableReason? {
        if case .unavailable(let reason) = self { return reason }
        return nil
    }
}

private extension UvOpFixture {
    /// Removes the environment and every managed shim, then restores one shim slot pointing at a
    /// replacement installed by someone else.
    func applyUninstallFilesKeepingShimSlot(replacement: String) throws {
        let shims = ["aider", uvOpHelperScript]
        try FileManager.default.removeItem(at: envRoot)
        for name in shims {
            uvOpRemoveIfPresent(binDir.appendingPathComponent(name))
        }
        try uvOpReplaceLink(at: binDir.appendingPathComponent("aider"), destination: replacement)
    }
}

// MARK: - R4.2 prepare gate, canonical argv and late proof drift

/// One-shot async signal, so a test can observe a launched mutation without blocking a
/// cooperative thread.
private actor UvOpAsyncSignal {
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var signaled = false

    func signal() {
        signaled = true
        let pending = waiters
        waiters.removeAll()
        for waiter in pending { waiter.resume() }
    }

    func wait() async {
        if signaled { return }
        await withCheckedContinuation { waiters.append($0) }
    }
}

/// An owned mutation that holds the shared gate until the test says it may finish.
private final class UvOpGateHoldingRunner: OperationCommandRunner, @unchecked Sendable {
    let started = UvOpAsyncSignal()
    private let proceed = UvOpAsyncSignal()
    private let onLaunch: @Sendable () -> Void

    init(onLaunch: @escaping @Sendable () -> Void) {
        self.onLaunch = onLaunch
    }

    func release() async { await proceed.signal() }

    func run(
        executablePath: String,
        arguments: [String],
        environment: [String: String],
        currentDirectory: String,
        timeout: TimeInterval
    ) async -> OperationCommandResult {
        await started.signal()
        await proceed.wait()
        onLaunch()
        return OperationCommandResult(
            stdout: Data(), stderr: Data(),
            stdoutTruncated: false, stderrTruncated: false,
            exitStatus: 0, processStarted: true,
            timedOut: false, cancelled: false, cleanupWarning: false
        )
    }
}

/// A read-only runner that performs one late filesystem change at the confirmation PyPI read, after
/// the last full mutation proof and just before the final revalidation.
private final class UvOpLateChangeRunner: UpdateCommandRunner, @unchecked Sendable {
    private let delegate: UpdateCommandRunner
    private let change: @Sendable () -> Void
    private let lock = NSLock()
    private var changed = false

    init(delegate: UpdateCommandRunner, change: @escaping @Sendable () -> Void) {
        self.delegate = delegate
        self.change = change
    }

    func run(
        executablePath: String,
        arguments: [String],
        environment: [String: String],
        timeout: TimeInterval
    ) async -> CommandOutcome {
        let shouldChange = lock.withLock {
            guard executablePath == "/usr/bin/curl", !changed else { return false }
            changed = true
            return true
        }
        if shouldChange { change() }
        return await delegate.run(
            executablePath: executablePath,
            arguments: arguments,
            environment: environment,
            timeout: timeout
        )
    }
}

private extension InstallationOwnershipOutcome {
    var verifiedInstallationForTest: VerifiedInstallation? {
        if case .verified(let installation) = self { return installation }
        return nil
    }

    var unknownReasonForTest: InstallationOwnershipReason? {
        if case .unknown(let reason) = self { return reason }
        return nil
    }
}

@Test func uvUpdatePrepareRefusesWhileAMutationOwnsTheGate() async throws {
    let fixture = try UvOpFixture("prepare-gate-update")
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let base = try uvOpOperationBase(fixture)
    let gate = OperationExecutionGate()
    let prepared = await UvToolUpdateOperation.prepare(
        definition: try fixture.definition(acceptedOperations: [.uvToolUpdate]),
        diagnostic: fixture.diagnostic(),
        environment: fixture.environment,
        currentDirectory: fixture.root.path,
        runner: fixture.queryRunner(),
        gate: gate,
        operationRootBaseURL: base
    )
    guard case .ready(let preparation) = prepared else {
        Issue.record("the fixture must prepare")
        return
    }

    let mutation = UvOpGateHoldingRunner(onLaunch: { try? fixture.applyUpgrade(to: "0.87.0") })
    let executing = Task {
        await UvToolUpdateOperation.execute(
            confirmed: preparation,
            environment: fixture.environment,
            scan: { _, _, _ in fixture.diagnostic() },
            reconcileAfterLaunch: { _ in (fixture.diagnostic(), fixture.environment) },
            updateRunner: fixture.queryRunner(),
            operationRunner: mutation,
            gate: gate
        )
    }
    await mutation.started.wait()

    let refusedRunner = fixture.queryRunner()
    let refused = await UvToolUpdateOperation.prepare(
        definition: try fixture.definition(acceptedOperations: [.uvToolUpdate]),
        diagnostic: fixture.diagnostic(),
        environment: fixture.environment,
        currentDirectory: fixture.root.path,
        runner: refusedRunner,
        gate: gate,
        operationRootBaseURL: base
    )
    #expect(refused.unavailableReasonForTest == .operationBusy)
    #expect(refusedRunner.invocations.isEmpty)

    await mutation.release()
    let outcome = await executing.value
    #expect(outcome.state == .succeeded)
    #expect(try uvOpEmptyDirectory(base))
}

@Test func uvUninstallPrepareRefusesWhileAMutationOwnsTheGate() async throws {
    let fixture = try UvOpFixture("prepare-gate-uninstall")
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let base = try uvOpOperationBase(fixture)
    let gate = OperationExecutionGate()
    let prepared = await UvToolUninstallOperation.prepare(
        definition: try fixture.definition(acceptedOperations: [.uvToolUninstall]),
        diagnostic: fixture.diagnostic(),
        environment: fixture.environment,
        currentDirectory: fixture.root.path,
        runner: fixture.queryRunner(),
        gate: gate,
        operationRootBaseURL: base
    )
    guard case .ready(let preparation) = prepared else {
        Issue.record("the fixture must prepare")
        return
    }

    let mutation = UvOpGateHoldingRunner(onLaunch: { fixture.applyUninstall() })
    let executing = Task {
        await UvToolUninstallOperation.execute(
            confirmed: preparation,
            environment: fixture.environment,
            scan: { _, _, _ in fixture.diagnostic() },
            reconcileAfterLaunch: { _ in (fixture.diagnostic(), fixture.environment) },
            updateRunner: fixture.queryRunner(),
            operationRunner: mutation,
            gate: gate
        )
    }
    await mutation.started.wait()

    let refusedRunner = fixture.queryRunner()
    let refused = await UvToolUninstallOperation.prepare(
        definition: try fixture.definition(acceptedOperations: [.uvToolUninstall]),
        diagnostic: fixture.diagnostic(),
        environment: fixture.environment,
        currentDirectory: fixture.root.path,
        runner: refusedRunner,
        gate: gate,
        operationRootBaseURL: base
    )
    #expect(refused.unavailableReasonForTest == .operationBusy)
    #expect(refusedRunner.invocations.isEmpty)

    await mutation.release()
    let outcome = await executing.value
    #expect(outcome.state == .succeeded)
    #expect(try uvOpEmptyDirectory(base))
}

@Test func uvArgvTargetsTheExactCanonicalNormalizedPackageDirectory() async throws {
    // The canonical uv environment directory is the normalized spelling (`aider-chat`) even when the
    // declaration uses another normalized-equivalent spelling (`Aider_Chat`). The exact directory
    // name, never the declaration, is the bare argv target.
    let fixture = try UvOpFixture("canonical-argv")
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let base = try uvOpOperationBase(fixture)
    var raw = fixture.environment.raw
    raw["UV_TOOL_DIR"] = fixture.toolDir.path
    raw["UV_TOOL_BIN_DIR"] = fixture.binDir.path
    raw["UV_NO_CONFIG"] = "1"
    raw["UV_NO_CACHE"] = "true"
    raw["UV_NO_PROGRESS"] = "1"
    raw["UV_PYTHON_DOWNLOADS"] = "never"
    let environment = ShellEnvironment(
        shellPath: fixture.environment.shellPath,
        pathEntries: fixture.environment.pathEntries,
        pathJoined: fixture.environment.pathJoined,
        raw: raw,
        isDegraded: false
    )
    let result = await UvToolUpdateOperation.prepare(
        definition: try fixture.definition(
            acceptedOperations: [.uvToolUpdate], packageName: "Aider_Chat"
        ),
        diagnostic: fixture.diagnostic(),
        environment: environment,
        currentDirectory: fixture.root.path,
        runner: fixture.queryRunner(),
        gate: OperationExecutionGate(),
        operationRootBaseURL: base
    )
    guard case .ready(let preparation) = result else {
        Issue.record("a canonical environment directory must prepare")
        return
    }
    #expect(preparation.preview.packageName == "Aider_Chat")
    #expect(preparation.preview.arguments.last == "aider-chat")
    #expect(UvToolUpdateOperation.cancel(preparation))

    let uninstall = await UvToolUninstallOperation.prepare(
        definition: try fixture.definition(
            acceptedOperations: [.uvToolUninstall], packageName: "Aider_Chat"
        ),
        diagnostic: fixture.diagnostic(),
        environment: environment,
        currentDirectory: fixture.root.path,
        runner: fixture.queryRunner(),
        gate: OperationExecutionGate(),
        operationRootBaseURL: base
    )
    guard case .ready(let uninstallPreparation) = uninstall else {
        Issue.record("a canonical environment directory must prepare an uninstall")
        return
    }
    #expect(uninstallPreparation.preview.arguments.last == "aider-chat")
    #expect(UvToolUninstallOperation.cancel(uninstallPreparation))
}

@Test func uvRefusesANoncanonicalEnvironmentDirectory() async throws {
    // `aider_chat` normalizes to the package, but uv's canonical environment directory is
    // `aider-chat`; a bare package argument must not be allowed to choose between spellings.
    let fixture = try UvOpFixture("noncanonical", environmentDirectoryName: "aider_chat")
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let base = try uvOpOperationBase(fixture)
    let queryRunner = fixture.queryRunner()
    let update = await UvToolUpdateOperation.prepare(
        definition: try fixture.definition(acceptedOperations: [.uvToolUpdate]),
        diagnostic: fixture.diagnostic(),
        environment: fixture.environment,
        currentDirectory: fixture.root.path,
        runner: queryRunner,
        gate: OperationExecutionGate(),
        operationRootBaseURL: base
    )
    #expect(update.unavailableReasonForTest == .noncanonicalEnvironment)
    #expect(queryRunner.registryRequests == 0)

    let uninstall = await UvToolUninstallOperation.prepare(
        definition: try fixture.definition(acceptedOperations: [.uvToolUninstall]),
        diagnostic: fixture.diagnostic(),
        environment: fixture.environment,
        currentDirectory: fixture.root.path,
        runner: queryRunner,
        gate: OperationExecutionGate(),
        operationRootBaseURL: base
    )
    #expect(uninstall.unavailableReasonForTest == .noncanonicalEnvironment)
    #expect(try uvOpEmptyDirectory(base))
}

@Test func uvUpdateConfirmationRefusesALateNormalizedSibling() async throws {
    let fixture = try UvOpFixture("late-sibling")
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let base = try uvOpOperationBase(fixture)
    let prepared = await UvToolUpdateOperation.prepare(
        definition: try fixture.definition(acceptedOperations: [.uvToolUpdate]),
        diagnostic: fixture.diagnostic(),
        environment: fixture.environment,
        currentDirectory: fixture.root.path,
        runner: fixture.queryRunner(),
        gate: OperationExecutionGate(),
        operationRootBaseURL: base
    )
    guard case .ready(let preparation) = prepared else {
        Issue.record("the fixture must prepare")
        return
    }

    // The sibling appears after the last full mutation proof, at the confirmation registry read.
    let lateRunner = UvOpLateChangeRunner(delegate: fixture.queryRunner()) {
        try? FileManager.default.createDirectory(
            at: fixture.toolDir.appendingPathComponent("Aider_Chat", isDirectory: true),
            withIntermediateDirectories: true
        )
    }
    let mutation = UvOpMutationRunner()
    let outcome = await UvToolUpdateOperation.execute(
        confirmed: preparation,
        environment: fixture.environment,
        scan: { _, _, _ in fixture.diagnostic() },
        reconcileAfterLaunch: { _ in
            Issue.record("a late sibling must refuse before any launch")
            return nil
        },
        updateRunner: lateRunner,
        operationRunner: mutation,
        gate: OperationExecutionGate()
    )
    #expect(outcome.state == .failed)
    #expect(!outcome.processStarted)
    #expect(mutation.invocations.isEmpty)
    #expect(FileManager.default.fileExists(
        atPath: fixture.toolDir.appendingPathComponent("Aider_Chat").path
    ))
    #expect(try uvOpEmptyDirectory(base))
}

@Test func uvUpdateConfirmationRefusesAReplacedBaseInterpreter() async throws {
    let fixture = try UvOpFixture("base-replaced")
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let base = try uvOpOperationBase(fixture)
    let prepared = await UvToolUpdateOperation.prepare(
        definition: try fixture.definition(acceptedOperations: [.uvToolUpdate]),
        diagnostic: fixture.diagnostic(),
        environment: fixture.environment,
        currentDirectory: fixture.root.path,
        runner: fixture.queryRunner(),
        gate: OperationExecutionGate(),
        operationRootBaseURL: base
    )
    guard case .ready(let preparation) = prepared else {
        Issue.record("the fixture must prepare")
        return
    }
    uvOpRemoveIfPresent(fixture.baseInterpreter)
    try uvOpWriteExecutable(fixture.baseInterpreter, "#!/bin/sh\nexit 1\n")

    let mutation = UvOpMutationRunner()
    let outcome = await UvToolUpdateOperation.execute(
        confirmed: preparation,
        environment: fixture.environment,
        scan: { _, _, _ in fixture.diagnostic() },
        reconcileAfterLaunch: { _ in
            Issue.record("a replaced interpreter must refuse before any launch")
            return nil
        },
        updateRunner: fixture.queryRunner(),
        operationRunner: mutation,
        gate: OperationExecutionGate()
    )
    #expect(outcome.state == .failed)
    #expect(!outcome.processStarted)
    #expect(mutation.invocations.isEmpty)
    #expect(try uvOpEmptyDirectory(base))
}

@Test func uvUpdateRefusesConflictingAmbientOverridesBeforeAnyIO() async throws {
    let fixture = try UvOpFixture("ambient")
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let base = try uvOpOperationBase(fixture)
    for key in [
        "UV_INDEX_URL", "UV_DEFAULT_INDEX", "UV_EXTRA_INDEX_URL", "UV_NO_INDEX",
        "UV_PYTHON", "UV_PYTHON_PREFERENCE", "UV_PYTHON_DOWNLOADS", "UV_CONFIG_FILE",
        "UV_OFFLINE", "UV_TOOL_DIR", "UV_TOOL_BIN_DIR", "PIP_INDEX_URL", "PYTHONPATH",
        "HTTPS_PROXY",
    ] {
        var raw = fixture.environment.raw
        raw[key] = "http://127.0.0.1:9/simple"
        let environment = ShellEnvironment(
            shellPath: fixture.environment.shellPath,
            pathEntries: fixture.environment.pathEntries,
            pathJoined: fixture.environment.pathJoined,
            raw: raw,
            isDegraded: false
        )
        let runner = fixture.queryRunner()
        let result = await UvToolUpdateOperation.prepare(
            definition: try fixture.definition(acceptedOperations: [.uvToolUpdate]),
            diagnostic: fixture.diagnostic(),
            environment: environment,
            currentDirectory: fixture.root.path,
            runner: runner,
            gate: OperationExecutionGate(),
            operationRootBaseURL: base
        )
        #expect(result.unavailableReasonForTest == .conflictingEnvironmentOverride)
        #expect(runner.invocations.isEmpty)
    }
    #expect(try uvOpEmptyDirectory(base))

    // Uninstall stays offline and its process environment is a fixed allowlist, so an ambient
    // registry override does not authorize anything and does not block the removal proof.
    var raw = fixture.environment.raw
    raw["UV_INDEX_URL"] = "http://127.0.0.1:9/simple"
    let environment = ShellEnvironment(
        shellPath: fixture.environment.shellPath,
        pathEntries: fixture.environment.pathEntries,
        pathJoined: fixture.environment.pathJoined,
        raw: raw,
        isDegraded: false
    )
    let uninstall = await UvToolUninstallOperation.prepare(
        definition: try fixture.definition(acceptedOperations: [.uvToolUninstall]),
        diagnostic: fixture.diagnostic(),
        environment: environment,
        currentDirectory: fixture.root.path,
        runner: fixture.queryRunner(),
        gate: OperationExecutionGate(),
        operationRootBaseURL: base
    )
    guard case .ready(let uninstallPreparation) = uninstall else {
        Issue.record("an offline uninstall must not depend on ambient registry settings")
        return
    }
    #expect(UvToolUninstallOperation.cancel(uninstallPreparation))
}

@Test func uvUpdateReconcileEnforcesTheBoundSpecifierAndManagerIdentity() async throws {
    // The observed post-upgrade version is strictly newer, but outside the receipt's primary bound:
    // not success.
    let bounded = try UvOpFixture("reconcile-bound", primarySpecifier: ">=0.86.2,<0.88")
    defer { try? FileManager.default.removeItem(at: bounded.root) }
    let boundedOutcome = try await runUpdate(fixture: bounded, onLaunch: {
        try? bounded.applyUpgrade(to: "0.88.0")
    })
    #expect(boundedOutcome.reconciliation?.advance == .newer)
    #expect(boundedOutcome.reconciliation?.proofIntact == true)
    #expect(boundedOutcome.state == .uncertain)

    // A replaced manager binary is a changed manager identity: the proof is no longer intact even
    // though read-only ownership still verifies and the version advanced.
    let manager = try UvOpFixture("reconcile-manager")
    defer { try? FileManager.default.removeItem(at: manager.root) }
    let managerOutcome = try await runUpdate(fixture: manager, onLaunch: {
        try? manager.applyUpgrade(to: "0.87.0")
        uvOpRemoveIfPresent(manager.manager)
        try? uvOpWriteExecutable(manager.manager, "#!/bin/sh\nexit 0 # replaced\n")
    })
    #expect(managerOutcome.reconciliation?.proofIntact == false)
    #expect(managerOutcome.reconciliation?.ownership?.verifiedInstallationForTest != nil)
    #expect(managerOutcome.reconciliation?.observationFailed == false)
    #expect(managerOutcome.state == .uncertain)
}

@Test func uvUpdateReconcilePublishesReadOnlyOwnershipOnStrictProofLoss() async throws {
    // A rebuilt environment that no longer proves every managed shim loses the strict mutation
    // proof, but the read-only ownership answer is still published and the outcome is not called an
    // observation failure.
    let fixture = try UvOpFixture("strict-loss")
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let outcome = try await runUpdate(fixture: fixture, onLaunch: {
        try? fixture.applyUpgrade(to: "0.87.0")
        uvOpRemoveIfPresent(fixture.binDir.appendingPathComponent(uvOpHelperScript))
    })
    #expect(outcome.reconciliation?.proofIntact == false)
    #expect(outcome.reconciliation?.ownership?.verifiedInstallationForTest != nil)
    #expect(outcome.reconciliation?.observationFailed == false)
    #expect(outcome.state == .uncertain)
}

@Test func uvUpdateReconcileDistinguishesMissingFromInconsistentSelection() async throws {
    // A genuinely missing installation is .notInstalled and is not an observation failure.
    let missing = try UvOpFixture("reconcile-missing")
    defer { try? FileManager.default.removeItem(at: missing.root) }
    let missingOutcome = try await runUpdate(
        fixture: missing,
        onLaunch: { missing.applyUninstall() }
    )
    #expect(missingOutcome.reconciliation?.ownership?.unknownReasonForTest == .notInstalled)
    #expect(missingOutcome.reconciliation?.observationFailed == false)
    #expect(missingOutcome.reconciliation?.advance == .unobserved)
    #expect(missingOutcome.state == .uncertain)

    // An incoherent selection is a distinct, failed observation.
    let inconsistent = try UvOpFixture("reconcile-inconsistent")
    defer { try? FileManager.default.removeItem(at: inconsistent.root) }
    let diagnostic = inconsistent.diagnostic()
    let incoherent = ToolPathDiagnostic(
        detectedTool: diagnostic.detectedTool,
        pathCandidates: diagnostic.pathCandidates,
        firstLiveCandidate: diagnostic.firstLiveCandidate,
        targetGroups: diagnostic.targetGroups,
        repeatedPathSlotCount: diagnostic.repeatedPathSlotCount,
        sameTargetAliasCount: diagnostic.sameTargetAliasCount,
        selection: .inconsistent("two candidates disagree"),
        shadowedInstallationCount: diagnostic.shadowedInstallationCount,
        installationVersions: diagnostic.installationVersions
    )
    let definition = try inconsistent.definition(acceptedOperations: [.uvToolUpdate])
    let base = try uvOpOperationBase(inconsistent)
    let prepared = await UvToolUpdateOperation.prepare(
        definition: definition,
        diagnostic: inconsistent.diagnostic(),
        environment: inconsistent.environment,
        currentDirectory: inconsistent.root.path,
        runner: inconsistent.queryRunner(),
        gate: OperationExecutionGate(),
        operationRootBaseURL: base
    )
    guard case .ready(let preparation) = prepared else {
        Issue.record("the fixture must prepare")
        return
    }
    let outcome = await UvToolUpdateOperation.execute(
        confirmed: preparation,
        environment: inconsistent.environment,
        scan: { _, _, _ in inconsistent.diagnostic() },
        reconcileAfterLaunch: { _ in (incoherent, inconsistent.environment) },
        updateRunner: inconsistent.queryRunner(),
        operationRunner: UvOpMutationRunner(onLaunch: {
            try? inconsistent.applyUpgrade(to: "0.87.0")
        }),
        gate: OperationExecutionGate()
    )
    #expect(outcome.reconciliation?.ownership?.unknownReasonForTest == .inconsistentSelection)
    #expect(outcome.reconciliation?.observationFailed == true)
    #expect(outcome.state == .uncertain)
}

@Test func uvUpdateDoesNotRequestTheRegistryAfterLaunch() async throws {
    let fixture = try UvOpFixture("no-post-launch-pypi")
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let queryRunner = fixture.queryRunner()
    let outcome = try await runUpdate(
        fixture: fixture,
        queryRunner: queryRunner,
        onLaunch: { try? fixture.applyUpgrade(to: "0.87.0") }
    )
    #expect(outcome.state == .succeeded)
    // One read at preparation and one at confirmation. Reconciliation is local-only.
    #expect(queryRunner.registryRequests == 2)
}

@Test func uvUpdateConfirmationBindsReceiptAndProofFileIdentities() async throws {
    // Same bytes, same receipt semantics, but a different node (new inode and timestamps) between
    // preparation and confirmation: the frozen identity binding refuses the launch.
    let fixture = try UvOpFixture("proof-identity")
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let base = try uvOpOperationBase(fixture)
    let prepared = await UvToolUpdateOperation.prepare(
        definition: try fixture.definition(acceptedOperations: [.uvToolUpdate]),
        diagnostic: fixture.diagnostic(),
        environment: fixture.environment,
        currentDirectory: fixture.root.path,
        runner: fixture.queryRunner(),
        gate: OperationExecutionGate(),
        operationRootBaseURL: base
    )
    guard case .ready(let preparation) = prepared else {
        Issue.record("the fixture must prepare")
        return
    }
    let receipt = fixture.envRoot.appendingPathComponent("uv-receipt.toml")
    let bytes = try Data(contentsOf: receipt)
    uvOpRemoveIfPresent(receipt)
    try bytes.write(to: receipt)

    let mutation = UvOpMutationRunner()
    let outcome = await UvToolUpdateOperation.execute(
        confirmed: preparation,
        environment: fixture.environment,
        scan: { _, _, _ in fixture.diagnostic() },
        reconcileAfterLaunch: { _ in
            Issue.record("a replaced receipt node must refuse before any launch")
            return nil
        },
        updateRunner: fixture.queryRunner(),
        operationRunner: mutation,
        gate: OperationExecutionGate()
    )
    #expect(outcome.state == .failed)
    #expect(!outcome.processStarted)
    #expect(mutation.invocations.isEmpty)
    #expect(try uvOpEmptyDirectory(base))
}
