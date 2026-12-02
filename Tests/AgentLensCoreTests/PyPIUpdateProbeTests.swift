// PyPIUpdateProbeTests — M14-C payload, candidate selection and transport vectors.

import Foundation
import Testing
@testable import AgentLensCore

private let mediaType = "application/vnd.pypi.simple.v1+json"

private func payload(
    name: String = "aider-chat",
    apiVersion: String? = "1.4",
    files: [[String: Any]]
) -> Data {
    var root: [String: Any] = ["name": name, "files": files]
    if let apiVersion {
        root["meta"] = ["api-version": apiVersion]
    }
    return try! JSONSerialization.data(withJSONObject: root)
}

private func file(
    _ filename: String,
    requires: Any? = nil,
    yanked: Any? = nil,
    includeRequires: Bool = false
) -> [String: Any] {
    var value: [String: Any] = ["filename": filename]
    if includeRequires, let requires { value["requires-python"] = requires }
    if let yanked { value["yanked"] = yanked }
    return value
}

private func facts(
    _ data: Data,
    project: String = "aider-chat"
) throws -> PyPIProjectFacts {
    switch PyPIUpdateProbe.parsePayload(data: data, requestedProject: project) {
    case .success(let value): return value
    case .failure(let failure):
        Issue.record("unexpected payload failure: \(failure)")
        throw failure
    }
}

private func trailer(_ body: Data, status: Int = 200, type: String = mediaType) -> Data {
    var data = body
    data.append(Data("\n\(status)\t\(type)\n".utf8))
    return data
}

private final class ScriptedCurlRunner: UpdateCommandRunner, @unchecked Sendable {
    let outcome: CommandOutcome
    private let queue = DispatchQueue(label: "agentlens.m14c.curl.runner")
    private var invocations: [(path: String, arguments: [String], environment: [String: String], timeout: TimeInterval)] = []

    init(_ outcome: CommandOutcome) { self.outcome = outcome }

    var calls: [(path: String, arguments: [String], environment: [String: String], timeout: TimeInterval)] {
        queue.sync { invocations }
    }

    func run(
        executablePath: String,
        arguments: [String],
        environment: [String: String],
        timeout: TimeInterval
    ) async -> CommandOutcome {
        queue.sync {
            invocations.append((executablePath, arguments, environment, timeout))
        }
        return outcome
    }
}

@Test func pypiParsesWheelsSdistsLegacyNamesBuildTagsAndIgnoresForeignRows() throws {
    let data = payload(files: [
        file("aider_chat-0.86.2-py3-none-any.whl", requires: ">=3.10", includeRequires: true),
        file("aider_chat-0.86.2.tar.gz", requires: ">=3.10", includeRequires: true),
        file("aider-chat-0.86.2-1.tar.gz", requires: ">=3.10", includeRequires: true),
        file("aider_chat-0.87.0-1-py3-none-any.whl", requires: ">=3.10", includeRequires: true),
        file("aider_chat-0.88.0.zip"),
        file("other_project-9.9.9-py3-none-any.whl"),
        file("other-project-9.9.9.tar.gz"),
    ])
    let parsed = try facts(data)
    #expect(parsed.project == "aider-chat")
    #expect(parsed.releases.map(\.version) == ["0.86.2", "0.86.2.post1", "0.87"])
    #expect(parsed.releases.first?.files.count == 2)
}

@Test func pypiGroupsEquivalentVersionsAndUsesCanonicalSpelling() throws {
    let data = payload(files: [
        file("aider_chat-1.0-py3-none-any.whl"),
        file("aider_chat-1.0.0-py3-none-any.whl"),
        file("aider_chat-1.0.0.0.tar.gz"),
    ])
    let parsed = try facts(data)
    #expect(parsed.releases.count == 1)
    #expect(parsed.releases.first?.version == "1")
    #expect(parsed.releases.first?.files.count == 3)
}

@Test func pypiSdistLegacyHyphenatedVersionIsParsedAsAFullSuffix() throws {
    let data = payload(files: [
        file("aider-chat-1.0-1.tar.gz"),
    ])
    let parsed = try facts(data)
    #expect(parsed.releases.map(\.version) == ["1.post1"])
}

@Test func pypiRecognizedButMalformedFilenamesFailTheResponse() {
    for filename in [
        "aider_chat-0.86.2.whl",
        "aider_chat-0.86.2-py3-none.whl",
        "aider_chat-0.86.2-  -none-any.whl",
        "aider_chat-0.86.2-py2..py3-none-any.whl",
        "aider_chat-not-a-version-py3-none-any.whl",
        "aider-chat-.tar.gz",
        "aider-chat-0.86.2-extra-1.tar.gz",
    ] {
        let data = payload(files: [file(filename)])
        #expect(
            PyPIUpdateProbe.parsePayload(data: data, requestedProject: "aider-chat")
                == .failure(.metadataInvalid),
            "\(filename) must fail"
        )
    }
}

@Test func pypiYankedFlagsFollowTheSimpleContract() throws {
    let included = try facts(payload(files: [
        file("aider_chat-1.0-py3-none-any.whl"),
        file("aider_chat-1.1-py3-none-any.whl", yanked: false),
    ]))
    #expect(included.releases.map(\.version) == ["1", "1.1"])

    for yanked in [true, "", "reason"] as [Any] {
        let excluded = try facts(payload(files: [
            file("aider_chat-1.0-py3-none-any.whl"),
            file("aider_chat-1.1-py3-none-any.whl", yanked: yanked),
        ]))
        #expect(excluded.releases.map(\.version) == ["1"])
    }
    for wrongType in [0, 1, 7, NSNull()] as [Any] {
        #expect(
            PyPIUpdateProbe.parsePayload(
                data: payload(files: [file("aider_chat-1.0-py3-none-any.whl", yanked: wrongType)]),
                requestedProject: "aider-chat"
            ) == .failure(.metadataInvalid)
        )
    }
}

@Test func pypiRequiresPythonNullAbsentEmptyAndMalformedAreDistinctFacts() throws {
    let parsed = try facts(payload(files: [
        file("aider_chat-1.0-py3-none-any.whl"),
        file("aider_chat-1.1-py3-none-any.whl", requires: NSNull(), includeRequires: true),
        file("aider_chat-1.2-py3-none-any.whl", requires: "", includeRequires: true),
        file("aider_chat-1.3-py3-none-any.whl", requires: ">=3.10,", includeRequires: true),
        file("aider_chat-1.4-py3-none-any.whl", requires: ">=3.10", includeRequires: true),
    ]))
    #expect(parsed.releases[0].files[0].requiresPython == nil)
    #expect(parsed.releases[0].files[0].requirementInvalid == false)
    #expect(parsed.releases[1].files[0].requiresPython == nil)
    #expect(parsed.releases[2].files[0].requirementInvalid == true)
    #expect(parsed.releases[3].files[0].requirementInvalid == true)
    #expect(parsed.releases[4].files[0].requirementInvalid == false)

    let mixed = try facts(payload(files: [
        file("aider_chat-1.0-py3-none-any.whl", requires: 310, includeRequires: true),
        file("aider_chat-1.0.tar.gz", requires: ">=3.10", includeRequires: true),
        file("aider_chat-2.0.zip", requires: 310, yanked: 1, includeRequires: true),
    ]))
    #expect(mixed.releases.count == 1)
    #expect(mixed.releases[0].files[0].requirementInvalid)
    #expect(mixed.releases[0].files[0].requiresPython == nil)
    #expect(PyPIUpdateProbe.evaluate(
        installed: PEP440Version("0.9")!, interpreter: PEP440Version("3.12.1"), facts: mixed
    ) == .updateAvailable(latest: "1"))
}

@Test func pypiEnvelopeRequiresMatchingNameSupportedApiAndFiles() throws {
    let minimal = payload(files: [file("aider_chat-1.0-py3-none-any.whl")])
    #expect((try? facts(minimal)) != nil)
    let respelled = payload(
        name: "Aider_Chat", files: [file("aider_chat-1.0-py3-none-any.whl")]
    )
    #expect((try? facts(respelled)) != nil)

    #expect(
        PyPIUpdateProbe.parsePayload(
            data: payload(apiVersion: "2.0", files: [file("aider_chat-1.0-py3-none-any.whl")]),
            requestedProject: "aider-chat"
        ) == .failure(.metadataInvalid)
    )
    #expect(
        PyPIUpdateProbe.parsePayload(
            data: payload(apiVersion: "1.x", files: [file("aider_chat-1.0-py3-none-any.whl")]),
            requestedProject: "aider-chat"
        ) == .failure(.metadataInvalid)
    )
    #expect(
        PyPIUpdateProbe.parsePayload(
            data: payload(name: "other", files: [file("aider_chat-1.0-py3-none-any.whl")]),
            requestedProject: "aider-chat"
        ) == .failure(.metadataInvalid)
    )
}

@Test func pypiSelectsUpdateUpToDateInstalledAheadAndIndeterminate() throws {
    let data = payload(files: [
        file("aider_chat-0.86.2-py3-none-any.whl", requires: ">=3.10", includeRequires: true),
        file("aider_chat-0.87.0-py3-none-any.whl", requires: ">=3.99", includeRequires: true),
    ])
    let parsed = try facts(data)
    let interpreter = PyPIUpdateProbe.interpreterVersion("3.15.2")
    #expect(
        PyPIUpdateProbe.evaluate(
            installed: PEP440Version("0.85.0")!, interpreter: interpreter, facts: parsed
        ) == .updateAvailable(latest: "0.86.2")
    )
    #expect(
        PyPIUpdateProbe.evaluate(
            installed: PEP440Version("0.86.2")!, interpreter: interpreter, facts: parsed
        ) == .pythonInterpreterIncompatible
    )

    let same = try facts(payload(files: [
        file("aider_chat-0.86.2-py3-none-any.whl", requires: ">=3.10", includeRequires: true),
    ]))
    #expect(
        PyPIUpdateProbe.evaluate(
            installed: PEP440Version("0.86.2")!, interpreter: interpreter, facts: same
        ) == .upToDate(latest: "0.86.2")
    )
    #expect(
        PyPIUpdateProbe.evaluate(
            installed: PEP440Version("0.87.0")!, interpreter: interpreter, facts: same
        ) == .newerThanKnownMetadata
    )

    let malformed = try facts(payload(files: [
        file("aider_chat-0.86.2-py3-none-any.whl", requires: ">=3.10", includeRequires: true),
        file("aider_chat-0.87.0-py3-none-any.whl", requires: ">=3.10,", includeRequires: true),
    ]))
    #expect(
        PyPIUpdateProbe.evaluate(
            installed: PEP440Version("0.85.0")!, interpreter: interpreter, facts: malformed
        ) == .metadataInvalid
    )
}

@Test func pypiSameReleaseMultiFileAndMissingInterpreterRules() throws {
    let data = payload(files: [
        file("aider_chat-0.86.2-py3-none-any.whl", requires: ">=3.99", includeRequires: true),
        file("aider_chat-0.86.2.tar.gz"),
    ])
    let parsed = try facts(data)
    #expect(
        PyPIUpdateProbe.evaluate(
            installed: PEP440Version("0.85.0")!,
            interpreter: PyPIUpdateProbe.interpreterVersion("3.15.2"),
            facts: parsed
        ) == .updateAvailable(latest: "0.86.2")
    )
    #expect(
        PyPIUpdateProbe.evaluate(
            installed: PEP440Version("0.85.0")!, interpreter: nil, facts: parsed
        ) == .updateAvailable(latest: "0.86.2")
    )

    let constrained = try facts(payload(files: [
        file("aider_chat-0.86.2-py3-none-any.whl", requires: ">=3.10", includeRequires: true),
    ]))
    #expect(
        PyPIUpdateProbe.evaluate(
            installed: PEP440Version("0.85.0")!, interpreter: nil, facts: constrained
        ) == .pythonInterpreterIncompatible
    )
    #expect(
        PyPIUpdateProbe.evaluate(
            installed: PEP440Version("0.86.2")!, interpreter: nil, facts: constrained
        ) == .metadataInvalid
    )
}

@Test func pypiMalformedOlderReleaseDoesNotVetoANewerProvenRelease() throws {
    let data = payload(files: [
        file("aider_chat-0.86.2-py3-none-any.whl", requires: "", includeRequires: true),
        file("aider_chat-0.87.0-py3-none-any.whl", requires: ">=3.10", includeRequires: true),
    ])
    let parsed = try facts(data)
    let outcome = PyPIUpdateProbe.evaluate(
        installed: PEP440Version("0.85.0")!,
        interpreter: PyPIUpdateProbe.interpreterVersion("3.15.2"),
        facts: parsed
    )
    #expect(outcome == .updateAvailable(latest: "0.87"), "outcome=\(outcome) facts=\(parsed)")
}

@Test func pypiYankedPrereleaseAndLocalFilesNeverBecomeCandidates() throws {
    let data = payload(files: [
        file("aider_chat-0.86.2-py3-none-any.whl"),
        file("aider_chat-0.87.0-py3-none-any.whl", yanked: true),
        file("aider_chat-0.88.0rc1-py3-none-any.whl"),
        file("aider_chat-0.89.0+local-py3-none-any.whl"),
    ])
    let parsed = try facts(data)
    #expect(parsed.releases.map(\.version) == ["0.86.2"])
    #expect(
        PyPIUpdateProbe.evaluate(
            installed: PEP440Version("0.86.2")!, interpreter: nil, facts: parsed
        ) == .upToDate(latest: "0.86.2")
    )
}

@Test func pypiArbitraryRequirementUsesRawInterpreterSpelling() throws {
    let data = payload(files: [
        file("aider_chat-0.86.2-py3-none-any.whl", requires: "===3.15.2", includeRequires: true),
    ])
    let parsed = try facts(data)
    #expect(
        PyPIUpdateProbe.evaluate(
            installed: PEP440Version("0.85.0")!,
            interpreter: PEP440Version("3.15.2"),
            facts: parsed
        ) == .updateAvailable(latest: "0.86.2")
    )
    #expect(
        PyPIUpdateProbe.evaluate(
            installed: PEP440Version("0.85.0")!,
            interpreter: PEP440Version("3.15.2.0"),
            facts: parsed
        ) == .pythonInterpreterIncompatible
    )
}

@Test func pypiTransportUsesOneFixedCurlGetAndMinimalEnvironment() async throws {
    let body = payload(files: [file("aider_chat-0.86.2-py3-none-any.whl")])
    let runner = ScriptedCurlRunner(.success(trailer(body)))
    let result = await PyPIUpdateProbe.fetch(project: "aider_chat", runner: runner)
    guard case .facts(let parsed) = result else {
        Issue.record("expected facts")
        return
    }
    #expect(parsed.project == "aider-chat")
    #expect(runner.calls.count == 1)
    let call = try #require(runner.calls.first)
    #expect(call.path == "/usr/bin/curl")
    #expect(call.arguments.first == "-q")
    #expect(call.arguments.contains("--noproxy"))
    #expect(call.arguments.contains("*"))
    #expect(call.arguments.contains("--proto"))
    #expect(call.arguments.contains("=https"))
    #expect(call.arguments.contains("Accept: \(mediaType)"))
    #expect(!call.arguments.contains("-L"))
    #expect(!call.arguments.contains("--location"))
    #expect(!call.arguments.contains("-f"))
    #expect(!call.arguments.contains("--fail"))
    #expect(call.arguments.last == "https://pypi.org/simple/aider-chat/")
    #expect(call.timeout == 8)
    #expect(call.environment == [
        "PATH": "/usr/bin:/bin",
        "HOME": "/var/empty",
        "LC_ALL": "C",
        "TZ": "UTC",
    ])
}

@Test func pypiTransportMapsStatusMediaTrailerAndRunnerFailuresWithoutRetry() async {
    let body = payload(files: [file("aider_chat-0.86.2-py3-none-any.whl")])
    let cases: [(Data, PyPIProbeResult)] = [
        (trailer(body, status: 429), .failure(.rateLimited)),
        (trailer(body, status: 500), .failure(.probeFailed)),
        (trailer(body, status: 301), .failure(.probeFailed)),
        (trailer(body, type: "application/json"), .failure(.metadataInvalid)),
        (Data(body), .failure(.metadataInvalid)),
        (Data("{}\n200\n".utf8), .failure(.metadataInvalid)),
    ]
    for (data, expected) in cases {
        let runner = ScriptedCurlRunner(.success(data))
        #expect(await PyPIUpdateProbe.fetch(project: "aider-chat", runner: runner) == expected)
        #expect(runner.calls.count == 1)
    }

    let failures: [(CommandFailure, PyPIProbeFailure)] = [
        (.timedOut, .queryTimedOut),
        (.spawnFailure, .probeFailed),
        (.nonzeroExit, .probeFailed),
        (.outputLimitExceeded, .metadataInvalid),
    ]
    for (failure, expected) in failures {
        let runner = ScriptedCurlRunner(.failure(failure))
        #expect(
            await PyPIUpdateProbe.fetch(project: "aider-chat", runner: runner)
                == .failure(expected)
        )
        #expect(runner.calls.count == 1)
    }
}
