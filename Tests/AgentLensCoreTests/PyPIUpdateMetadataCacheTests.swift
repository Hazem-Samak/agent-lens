// PyPIUpdateMetadataCacheTests — M14-C bounded reads, interpreter keys, TTL and exact clear.

import Foundation
import Testing
@testable import AgentLensCore

private func cacheScratchRoot(_ label: String) throws -> URL {
    let environment = ProcessInfo.processInfo.environment
    guard let basePath = [environment["AGENT_LENS_TEST_SCRATCH"], environment["TMPDIR"]]
        .compactMap({ $0 })
        .first(where: { !$0.isEmpty })
    else {
        throw NSError(
            domain: "AgentLensPyPICacheTests", code: 1,
            userInfo: [NSLocalizedDescriptionKey: "no approved test scratch root"]
        )
    }
    let base = URL(fileURLWithPath: basePath, isDirectory: true).resolvingSymlinksInPath()
    let root = base.appendingPathComponent(
        "agentlens-m14c-cache-\(label)-\(UUID().uuidString)", isDirectory: true
    )
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    return root
}

private func projectFacts(
    _ project: String = "aider-chat",
    versions: [String] = ["0.86.2"]
) -> PyPIProjectFacts {
    PyPIProjectFacts(
        project: project,
        releases: versions.compactMap { text in
            guard let version = PEP440Version(text) else { return nil }
            return PyPIReleaseFact(
                version: version.normalizedText,
                files: [PyPIReleaseFileFact(requiresPython: nil, requirementInvalid: false)]
            )
        }
    )
}

private func cached(
    project: String = "aider-chat",
    interpreter: String? = "3.15.2",
    observedAt: Date,
    versions: [String] = ["0.86.2"]
) -> PyPICachedFacts {
    PyPICachedFacts(
        project: project,
        interpreter: interpreter,
        observedAt: observedAt,
        facts: projectFacts(project, versions: versions)
    )
}

private final class CacheClock: @unchecked Sendable {
    var value: Date
    init(_ value: Date) { self.value = value }
}

@Test func pypiCacheKeysProjectAndExactInterpreterSpelling() throws {
    let root = try cacheScratchRoot("keys")
    defer { try? FileManager.default.removeItem(at: root) }
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let cacheURL = root.appendingPathComponent("update-metadata-v1.json")
    let cache = PyPIUpdateMetadataCache(updateCacheURL: cacheURL, now: { now })
    let values = [
        cached(interpreter: "3.15.2", observedAt: now),
        cached(interpreter: "3.15.2.0", observedAt: now),
        cached(interpreter: "3.15.2rc1", observedAt: now),
        cached(interpreter: nil, observedAt: now),
    ]
    #expect(cache.save(values))
    #expect(cache.lookup(project: "Aider_Chat", interpreter: "3.15.2")?.facts.project == "aider-chat")
    #expect(cache.lookup(project: "aider-chat", interpreter: "3.15.2.0") != nil)
    #expect(cache.lookup(project: "aider-chat", interpreter: "3.15.2rc1") != nil)
    #expect(cache.lookup(project: "aider-chat", interpreter: nil) != nil)
    #expect(cache.lookup(project: "aider-chat", interpreter: "3.15.3") == nil)
    #expect(cache.lookup(project: "other", interpreter: "3.15.2") == nil)
}

@Test func pypiCacheTTLIsSixHourHalfOpenAndFutureDatesMiss() throws {
    let root = try cacheScratchRoot("ttl")
    defer { try? FileManager.default.removeItem(at: root) }
    let observed = Date(timeIntervalSince1970: 1_800_000_000)
    let cacheURL = root.appendingPathComponent("update-metadata-v1.json")
    let clock = CacheClock(observed)
    let cache = PyPIUpdateMetadataCache(updateCacheURL: cacheURL, now: { clock.value })
    #expect(cache.save([cached(observedAt: observed)]))

    #expect(cache.lookup(project: "aider-chat", interpreter: "3.15.2") != nil)
    clock.value = observed.addingTimeInterval(PyPIUpdateMetadataCache.ttl - 0.001)
    #expect(cache.lookup(project: "aider-chat", interpreter: "3.15.2") != nil)
    clock.value = observed.addingTimeInterval(PyPIUpdateMetadataCache.ttl)
    #expect(cache.lookup(project: "aider-chat", interpreter: "3.15.2") == nil)
    clock.value = observed.addingTimeInterval(-0.001)
    #expect(cache.lookup(project: "aider-chat", interpreter: "3.15.2") == nil)
}

@Test func pypiCacheRejectsMalformedOversizedNonRegularAndSymlinkedDocuments() throws {
    let root = try cacheScratchRoot("invalid")
    defer { try? FileManager.default.removeItem(at: root) }
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let cacheURL = root.appendingPathComponent("update-metadata-v1.json")
    let cache = PyPIUpdateMetadataCache(updateCacheURL: cacheURL, now: { now })
    try FileManager.default.createDirectory(
        at: cacheURL.deletingLastPathComponent(), withIntermediateDirectories: true
    )

    try Data("{".utf8).write(to: cacheURL)
    #expect(cache.lookup(project: "aider-chat", interpreter: "3.15.2") == nil)

    try Data(count: PyPIUpdateMetadataCache.maximumDocumentBytes + 1).write(to: cacheURL)
    #expect(cache.lookup(project: "aider-chat", interpreter: "3.15.2") == nil)

    try FileManager.default.removeItem(at: cacheURL)
    try FileManager.default.createDirectory(at: cacheURL, withIntermediateDirectories: true)
    #expect(cache.lookup(project: "aider-chat", interpreter: "3.15.2") == nil)
    try FileManager.default.removeItem(at: cacheURL)

    let target = root.appendingPathComponent("target.json")
    try Data("{}".utf8).write(to: target)
    try FileManager.default.createSymbolicLink(
        atPath: cacheURL.path, withDestinationPath: target.path
    )
    #expect(cache.lookup(project: "aider-chat", interpreter: "3.15.2") == nil)

    // A valid new save replaces the leaf symlink rather than writing through it.
    #expect(cache.save([cached(observedAt: now)]))
    #expect(try Data(contentsOf: target) == Data("{}".utf8))
    #expect(cache.lookup(project: "aider-chat", interpreter: "3.15.2") != nil)
}

@Test func pypiCacheMergePreservesOtherProjectsAndReplacesSameKey() throws {
    let root = try cacheScratchRoot("merge")
    defer { try? FileManager.default.removeItem(at: root) }
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let cacheURL = root.appendingPathComponent("update-metadata-v1.json")
    let cache = PyPIUpdateMetadataCache(updateCacheURL: cacheURL, now: { now })

    #expect(cache.save([cached(project: "aider-chat", observedAt: now, versions: ["0.86.2"])]))
    #expect(cache.save([cached(project: "hermes-agent", observedAt: now, versions: ["0.9.0"])]))
    #expect(cache.lookup(project: "aider-chat", interpreter: "3.15.2") != nil)
    #expect(cache.lookup(project: "hermes-agent", interpreter: "3.15.2") != nil)

    let later = now.addingTimeInterval(60)
    let laterCache = PyPIUpdateMetadataCache(updateCacheURL: cacheURL, now: { later })
    #expect(laterCache.save([
        cached(project: "aider-chat", observedAt: later, versions: ["0.87.0"])
    ]))
    #expect(
        laterCache.lookup(project: "aider-chat", interpreter: "3.15.2")?.facts.releases.first?.version
            == "0.87"
    )
    #expect(laterCache.lookup(project: "hermes-agent", interpreter: "3.15.2") != nil)
}

@Test func pypiCacheClearRemovesExactlyFourDocumentsAndLeavesSentinel() throws {
    let root = try cacheScratchRoot("clear")
    defer { try? FileManager.default.removeItem(at: root) }
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let formulaURL = root.appendingPathComponent("update-metadata-v1.json")
    let npmURL = NpmUpdateMetadataCache(updateCacheURL: formulaURL, now: { now }).fileURL
    let caskURL = CaskUpdateMetadataCache(updateCacheURL: formulaURL, now: { now }).fileURL
    let pypiURL = PyPIUpdateMetadataCache(updateCacheURL: formulaURL, now: { now }).fileURL
    let sentinel = root.appendingPathComponent("keep-me.json")
    for url in [formulaURL, npmURL, caskURL, pypiURL, sentinel] {
        try Data("{}".utf8).write(to: url)
    }

    let report = PyPIUpdateMetadataCache.clearOwnedDocuments(
        cacheURL: formulaURL, now: { now }
    )
    #expect(report.admitted)
    #expect(report.cleared == 4)
    #expect(report.alreadyClear == 0)
    #expect(report.failed == 0)
    #expect(report.isComplete)
    for url in [formulaURL, npmURL, caskURL, pypiURL] {
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }
    #expect(FileManager.default.fileExists(atPath: sentinel.path))

    let second = PyPIUpdateMetadataCache.clearOwnedDocuments(
        cacheURL: formulaURL, now: { now }
    )
    #expect(second.cleared == 0)
    #expect(second.alreadyClear == 4)
    #expect(second.failed == 0)
}

@Test func pypiCacheClearUnlinksLeafSymlinkWithoutRemovingItsTarget() throws {
    let root = try cacheScratchRoot("clear-symlink")
    defer { try? FileManager.default.removeItem(at: root) }
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let formulaURL = root.appendingPathComponent("update-metadata-v1.json")
    let pypiURL = PyPIUpdateMetadataCache(updateCacheURL: formulaURL, now: { now }).fileURL
    let target = root.appendingPathComponent("target.json")
    try Data("sentinel".utf8).write(to: target)
    try FileManager.default.createSymbolicLink(
        atPath: pypiURL.path, withDestinationPath: target.path
    )

    let report = PyPIUpdateMetadataCache.clearOwnedDocuments(
        cacheURL: formulaURL, now: { now }
    )
    #expect(report.cleared == 1)
    #expect(report.alreadyClear == 3)
    #expect(report.failed == 0)
    #expect(!FileManager.default.fileExists(atPath: pypiURL.path))
    #expect(try Data(contentsOf: target) == Data("sentinel".utf8))
}

// MARK: - M14-F project eviction

@Test func pypiCacheEvictionRemovesOnlyTheAffectedProjectAndKeepsOtherFacts() throws {
    let root = try cacheScratchRoot("evict")
    defer { try? FileManager.default.removeItem(at: root) }
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let cacheURL = root.appendingPathComponent("update-metadata-v1.json")
    let cache = PyPIUpdateMetadataCache(updateCacheURL: cacheURL, now: { now })
    #expect(cache.save([
        cached(project: "aider-chat", interpreter: "3.15.2", observedAt: now),
        cached(project: "aider-chat", interpreter: "3.12.4", observedAt: now),
        cached(project: "hermes-agent", interpreter: "3.15.2", observedAt: now),
    ]))
    // Another manager's document is not the target and is preserved byte for byte.
    let npmURL = NpmUpdateMetadataCache(updateCacheURL: cacheURL, now: { now }).fileURL
    try Data("npm-sentinel".utf8).write(to: npmURL)

    #expect(cache.evictProject("Aider_Chat"))
    #expect(cache.lookup(project: "aider-chat", interpreter: "3.15.2") == nil)
    #expect(cache.lookup(project: "aider-chat", interpreter: "3.12.4") == nil)
    #expect(cache.lookup(project: "hermes-agent", interpreter: "3.15.2") != nil)
    #expect(try Data(contentsOf: npmURL) == Data("npm-sentinel".utf8))

    // Evicting a project with no cached facts is a successful no-op.
    #expect(cache.evictProject("third-project"))
    #expect(cache.lookup(project: "hermes-agent", interpreter: "3.15.2") != nil)

    // A missing document has nothing to evict.
    let absentRoot = try cacheScratchRoot("evict-absent")
    defer { try? FileManager.default.removeItem(at: absentRoot) }
    let absentURL = absentRoot.appendingPathComponent("update-metadata-v1.json")
    let absent = PyPIUpdateMetadataCache(updateCacheURL: absentURL, now: { now })
    #expect(absent.evictProject("aider-chat"))
}

@Test func pypiCacheEvictionNeverFollowsALeafSymlinkAndLeavesAnInvalidDocumentAlone() throws {
    let root = try cacheScratchRoot("evict-symlink")
    defer { try? FileManager.default.removeItem(at: root) }
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let cacheURL = root.appendingPathComponent("update-metadata-v1.json")
    let symlinked = PyPIUpdateMetadataCache(updateCacheURL: cacheURL, now: { now })
    let symlinkedDocument = symlinked.fileURL
    let target = root.appendingPathComponent("elsewhere.json")
    try Data("sentinel".utf8).write(to: target)
    try FileManager.default.createSymbolicLink(
        atPath: symlinkedDocument.path, withDestinationPath: target.path
    )
    #expect(symlinked.lookup(project: "aider-chat", interpreter: "3.15.2") == nil)
    // A symlinked document is not read; eviction cannot prove what it holds, so it reports failure
    // and writes nothing through the link.
    #expect(!symlinked.evictProject("aider-chat"))
    #expect(try Data(contentsOf: target) == Data("sentinel".utf8))

    // A real document replaced by a leaf symlink is likewise never written through.
    let realRoot = try cacheScratchRoot("evict-symlink-real")
    defer { try? FileManager.default.removeItem(at: realRoot) }
    let realURL = realRoot.appendingPathComponent("update-metadata-v1.json")
    let cache = PyPIUpdateMetadataCache(updateCacheURL: realURL, now: { now })
    #expect(cache.save([cached(observedAt: now)]))
    let documentURL = cache.fileURL
    let redirect = realRoot.appendingPathComponent("redirect.json")
    try Data("redirect-sentinel".utf8).write(to: redirect)
    try FileManager.default.removeItem(at: documentURL)
    try FileManager.default.createSymbolicLink(
        atPath: documentURL.path, withDestinationPath: redirect.path
    )
    #expect(!cache.evictProject("aider-chat"))
    #expect(try Data(contentsOf: redirect) == Data("redirect-sentinel".utf8))

    // An invalid document is left untouched rather than rewritten from a guess.
    let invalidRoot = try cacheScratchRoot("evict-invalid")
    defer { try? FileManager.default.removeItem(at: invalidRoot) }
    let invalidURL = invalidRoot.appendingPathComponent("update-metadata-v1.json")
    let invalid = PyPIUpdateMetadataCache(updateCacheURL: invalidURL, now: { now })
    let invalidDocument = invalid.fileURL
    try Data("{".utf8).write(to: invalidDocument)
    #expect(!invalid.evictProject("aider-chat"))
    #expect(try Data(contentsOf: invalidDocument) == Data("{".utf8))
}
