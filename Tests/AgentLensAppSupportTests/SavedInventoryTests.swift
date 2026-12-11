// SavedInventoryTests — M16-A bounded display-only cache contract.
//
// Every file is placed in an invocation-local test scratch root. No test reads or writes the
// user's Agent Lens cache.

import Darwin
import Foundation
import Testing
@testable import AgentLensCore
@testable import AgentLensAppSupport

private let savedInventoryReferenceTime = Date(timeIntervalSince1970: 1_800_000_000)
private let savedInventoryObservation = Date(timeIntervalSince1970: 1_799_000_000)

private struct SavedInventorySnapshotFixture {
    let root: URL
    let snapshot: InventorySnapshot
}

private func savedInventorySnapshotFixture(
    _ label: String,
    rows: [RegistryRow]? = nil,
    pathEntries: [String]? = nil,
    installedExecutables: [String] = [],
    degraded: Bool = false
) async throws -> SavedInventorySnapshotFixture {
    let root = try appSupportScratchRoot("saved-inventory-\(label)")
    let firstBin = root.appendingPathComponent("first-bin", isDirectory: true)
    let secondBin = root.appendingPathComponent("second-bin", isDirectory: true)
    let offPathRoot = root.appendingPathComponent("off-path", isDirectory: true)
    _ = try writeFixtureExecutable(firstBin.appendingPathComponent("alpha"))
    _ = try writeFixtureExecutable(secondBin.appendingPathComponent("alpha"))
    _ = try writeFixtureExecutable(offPathRoot.appendingPathComponent("beta"))
    for executable in installedExecutables {
        _ = try writeFixtureExecutable(firstBin.appendingPathComponent(executable))
    }

    let fixtureRows = rows ?? [
        RegistryRow(id: "alpha-tool", displayName: "Alpha Display Name", executableName: "alpha"),
        RegistryRow(
            id: "beta_tool",
            displayName: "Beta Display Name",
            executableName: "beta",
            extraSearchRoots: [offPathRoot.path]
        ),
        RegistryRow(id: "missing-tool", displayName: "Missing Display Name", executableName: "missing"),
    ]
    let paths = pathEntries ?? [firstBin.path, secondBin.path]
    let environment = ShellEnvironment(
        shellPath: "/bin/zsh",
        pathEntries: paths,
        pathJoined: paths.joined(separator: ":"),
        raw: ["PATH": paths.joined(separator: ":")],
        isDegraded: degraded
    )
    let service = makeService(
        registryData: registryJSON(fixtureRows),
        environment: environment,
        cacheURL: root.appendingPathComponent("unused-update-cache.json"),
        currentDirectory: root.path
    )
    return SavedInventorySnapshotFixture(root: root, snapshot: try await service.localSnapshot())
}

private func rawSavedInventoryDocument(
    _ replacements: [String: Any] = [:],
    adding extra: [String: Any] = [:]
) throws -> Data {
    var object: [String: Any] = [
        "schemaVersion": 1,
        "observedAt": 1_799_000_000_000.0,
        "knownToolCount": 1,
        "installedToolCount": 1,
        "offPathToolCount": 0,
        "conflictToolCount": 0,
        "isDegradedEnvironment": false,
        "installedRegistryIDs": ["alpha"],
    ]
    for (key, value) in replacements { object[key] = value }
    for (key, value) in extra { object[key] = value }
    return try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
}

private func savedInventoryStore(at url: URL) -> SavedInventoryStore {
    SavedInventoryStore(fileURL: url, referenceTime: { savedInventoryReferenceTime })
}

@Test func projectionUsesSnapshotCountsAndRegistryOrderAndSerializesOnlyTheAllowList() async throws {
    let fixture = try await savedInventorySnapshotFixture("projection")
    defer { try? FileManager.default.removeItem(at: fixture.root) }

    let snapshot = fixture.snapshot
    #expect(snapshot.knownToolCount == 3)
    #expect(snapshot.installedToolCount == 2)
    #expect(snapshot.offPathToolCount == 1)
    #expect(snapshot.conflictToolCount == 2)
    #expect(snapshot.entries.map(\.registryID) == ["alpha-tool", "beta_tool", "missing-tool"])

    let fileURL = fixture.root.appendingPathComponent("inventory-display-v1.json")
    let store = savedInventoryStore(at: fileURL)
    #expect(await store.write(snapshot: snapshot, observedAt: savedInventoryObservation))
    let saved = try #require(await store.read())
    #expect(saved.schemaVersion == SavedInventory.currentSchemaVersion)
    #expect(saved.observedAt == savedInventoryObservation)
    #expect(saved.knownToolCount == 3)
    #expect(saved.installedToolCount == 2)
    #expect(saved.offPathToolCount == 1)
    #expect(saved.conflictToolCount == 2)
    #expect(saved.installedRegistryIDs == ["alpha-tool", "beta_tool"])

    let bytes = try Data(contentsOf: fileURL)
    let serialized = String(decoding: bytes, as: UTF8.self)
    let object = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
    #expect(Set(object.keys) == [
        "schemaVersion", "observedAt", "knownToolCount", "installedToolCount",
        "offPathToolCount", "conflictToolCount", "isDegradedEnvironment", "installedRegistryIDs",
    ])
    #expect(!serialized.contains(fixture.root.path))
    #expect(!serialized.contains("Alpha Display Name"))
    #expect(!serialized.contains("Beta Display Name"))
    #expect(!serialized.contains("/first-bin/"))
}

@Test func emptyAndAllMissingCataloguesHaveDistinctValidSavedValues() async throws {
    let empty = InventorySnapshot(entries: [], isDegradedEnvironment: false)
    let emptyProjection = try #require(SavedInventory(snapshot: empty, observedAt: savedInventoryObservation))
    #expect(emptyProjection.knownToolCount == 0)
    #expect(emptyProjection.installedToolCount == 0)
    #expect(emptyProjection.installedRegistryIDs.isEmpty)

    let fixture = try await savedInventorySnapshotFixture(
        "all-missing",
        rows: [
            RegistryRow(id: "alpha", displayName: "Alpha", executableName: "alpha"),
            RegistryRow(id: "beta", displayName: "Beta", executableName: "beta"),
        ],
        pathEntries: []
    )
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let missingProjection = try #require(
        SavedInventory(snapshot: fixture.snapshot, observedAt: savedInventoryObservation)
    )
    #expect(missingProjection.knownToolCount == 2)
    #expect(missingProjection.installedToolCount == 0)
    #expect(missingProjection.installedRegistryIDs.isEmpty)
    #expect(emptyProjection != missingProjection)
}

@Test func cacheOnlyIDGrammarSkipsPersistenceWithoutChangingLiveSnapshot() async throws {
    let fixture = try await savedInventorySnapshotFixture(
        "unsafe-live-id",
        rows: [RegistryRow(id: "../tool", displayName: "Tool", executableName: "tool")],
        installedExecutables: ["tool"]
    )
    defer { try? FileManager.default.removeItem(at: fixture.root) }

    #expect(fixture.snapshot.entries.map(\.registryID) == ["../tool"])
    #expect(fixture.snapshot.entries.first?.installState == .installedAndOnPath)
    #expect(SavedInventory(snapshot: fixture.snapshot, observedAt: savedInventoryObservation) == nil)
    let fileURL = fixture.root.appendingPathComponent("inventory-display-v1.json")
    #expect(!(await savedInventoryStore(at: fileURL).write(
        snapshot: fixture.snapshot,
        observedAt: savedInventoryObservation
    )))
    #expect(!FileManager.default.fileExists(atPath: fileURL.path))
}

@Test func rejectsMalformedUnknownDuplicateInvalidCountAndImplausibleDocumentsWithoutChangingThem() async throws {
    let root = try appSupportScratchRoot("saved-inventory-invalid")
    defer { try? FileManager.default.removeItem(at: root) }
    let fileURL = root.appendingPathComponent("inventory-display-v1.json")
    let store = savedInventoryStore(at: fileURL)

    let invalidDocuments: [Data] = [
        Data("{not-json".utf8),
        try rawSavedInventoryDocument(["schemaVersion": 2]),
        try rawSavedInventoryDocument(adding: ["unexpected": "field"]),
        try rawSavedInventoryDocument(["installedRegistryIDs": ["alpha", "alpha"],
                                       "knownToolCount": 2, "installedToolCount": 2]),
        try rawSavedInventoryDocument(["installedRegistryIDs": ["../secret"]]),
        try rawSavedInventoryDocument(["installedRegistryIDs": ["UPPER"]]),
        try rawSavedInventoryDocument(["installedRegistryIDs": [String(repeating: "a", count: 129)]]),
        try rawSavedInventoryDocument(["knownToolCount": 0]),
        try rawSavedInventoryDocument(["installedToolCount": 2, "knownToolCount": 2]),
        try rawSavedInventoryDocument(["offPathToolCount": 2]),
        try rawSavedInventoryDocument(["offPathToolCount": 1]),
        try rawSavedInventoryDocument(["conflictToolCount": -1]),
        try rawSavedInventoryDocument(["observedAt": 0.0]),
        try rawSavedInventoryDocument(["observedAt": 1_900_000_000_000.0]),
        try rawSavedInventoryDocument(["observedAt": "yesterday"]),
    ]

    for bytes in invalidDocuments {
        try bytes.write(to: fileURL)
        #expect(await store.read() == nil)
        #expect(try Data(contentsOf: fileURL) == bytes)
    }
}

@Test func rejectsOversizedSymlinkDirectoryAndFIFODestinations() async throws {
    let root = try appSupportScratchRoot("saved-inventory-special-files")
    defer { try? FileManager.default.removeItem(at: root) }
    let fileURL = root.appendingPathComponent("inventory-display-v1.json")
    let store = savedInventoryStore(at: fileURL)
    let oversized = Data(repeating: 0x20, count: 32 * 1024 + 1)
    try oversized.write(to: fileURL)
    #expect(await store.read() == nil)
    #expect(try Data(contentsOf: fileURL) == oversized)

    try FileManager.default.removeItem(at: fileURL)
    let target = root.appendingPathComponent("valid-target.json")
    try rawSavedInventoryDocument().write(to: target)
    try FileManager.default.createSymbolicLink(at: fileURL, withDestinationURL: target)
    #expect(await store.read() == nil)
    #expect(try Data(contentsOf: target) == rawSavedInventoryDocument())

    try FileManager.default.removeItem(at: fileURL)
    try FileManager.default.createDirectory(at: fileURL, withIntermediateDirectories: false)
    #expect(await store.read() == nil)
    try FileManager.default.removeItem(at: fileURL)

    #expect(Darwin.mkfifo(fileURL.path, mode_t(0o600)) == 0)
    #expect(await store.read() == nil)
}

@Test func symlinkedImmediateCacheDirectoryCannotReadOrReplaceOutsideSentinel() async throws {
    let root = try appSupportScratchRoot("saved-inventory-symlinked-directory")
    defer { try? FileManager.default.removeItem(at: root) }
    let outsideDirectory = root.appendingPathComponent("outside-cache", isDirectory: true)
    try FileManager.default.createDirectory(at: outsideDirectory, withIntermediateDirectories: false)
    let outsideFile = outsideDirectory.appendingPathComponent("inventory-display-v1.json")
    let sentinel = Data("outside sentinel remains untouched".utf8)
    try sentinel.write(to: outsideFile)

    let ownedDirectoryAlias = root.appendingPathComponent("AgentLens", isDirectory: true)
    try FileManager.default.createSymbolicLink(
        at: ownedDirectoryAlias,
        withDestinationURL: outsideDirectory
    )
    let store = savedInventoryStore(
        at: ownedDirectoryAlias.appendingPathComponent("inventory-display-v1.json")
    )
    #expect(await store.read() == nil)

    let fixture = try await savedInventorySnapshotFixture("symlinked-directory-write")
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    #expect(!(await store.write(
        snapshot: fixture.snapshot,
        observedAt: savedInventoryObservation
    )))
    #expect(try Data(contentsOf: outsideFile) == sentinel)
    #expect(try FileManager.default.destinationOfSymbolicLink(atPath: ownedDirectoryAlias.path) == outsideDirectory.path)
}

@Test func missingAndUnavailableLocationsAreCacheMisses() async throws {
    let root = try appSupportScratchRoot("saved-inventory-unavailable")
    defer { try? FileManager.default.removeItem(at: root) }
    let missingURL = root.appendingPathComponent("missing/cache.json")
    let missingStore = savedInventoryStore(at: missingURL)
    #expect(await missingStore.read() == nil)

    let blocker = root.appendingPathComponent("file-parent")
    try Data("not a directory".utf8).write(to: blocker)
    let unavailableURL = blocker.appendingPathComponent("cache.json")
    let unavailableStore = savedInventoryStore(at: unavailableURL)
    #expect(await unavailableStore.read() == nil)
    let fixture = try await savedInventorySnapshotFixture("unavailable-write")
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    #expect(!(await unavailableStore.write(
        snapshot: fixture.snapshot,
        observedAt: savedInventoryObservation
    )))
}

@Test func olderObservationsAndFailedReplacementKeepTheLastValidCache() async throws {
    let fixture = try await savedInventorySnapshotFixture("replacement")
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let fileURL = fixture.root.appendingPathComponent("inventory-display-v1.json")
    let store = savedInventoryStore(at: fileURL)
    let newer = Date(timeIntervalSince1970: 1_799_000_100)
    let older = Date(timeIntervalSince1970: 1_799_000_050)
    #expect(await store.write(snapshot: fixture.snapshot, observedAt: newer))
    #expect(!(await store.write(snapshot: fixture.snapshot, observedAt: older)))
    let savedNewer = try #require(await store.read())
    #expect(savedNewer.observedAt == newer)

    let failingStore = SavedInventoryStore(
        fileURL: fileURL,
        referenceTime: { savedInventoryReferenceTime },
        atomicWriter: { _, _ in false }
    )
    let replacement = Date(timeIntervalSince1970: 1_799_000_200)
    #expect(!(await failingStore.write(snapshot: fixture.snapshot, observedAt: replacement)))
    #expect(await store.read() == savedNewer)
}

@Test func concurrentOperationsOnlyReturnCompleteSavedDocuments() async throws {
    let first = try await savedInventorySnapshotFixture("concurrent-first")
    defer { try? FileManager.default.removeItem(at: first.root) }
    let second = try await savedInventorySnapshotFixture(
        "concurrent-second",
        rows: [
            RegistryRow(id: "gamma", displayName: "Gamma", executableName: "gamma"),
            RegistryRow(id: "delta", displayName: "Delta", executableName: "delta"),
        ],
        pathEntries: []
    )
    defer { try? FileManager.default.removeItem(at: second.root) }
    let fileURL = first.root.appendingPathComponent("inventory-display-v1.json")
    let store = savedInventoryStore(at: fileURL)
    let firstDate = Date(timeIntervalSince1970: 1_799_000_000)
    let secondDate = Date(timeIntervalSince1970: 1_799_000_001)

    let observations = await withTaskGroup(of: SavedInventory?.self) { group in
        for index in 0..<30 {
            group.addTask {
                if index.isMultiple(of: 3) {
                    if index.isMultiple(of: 2) {
                        _ = await store.write(snapshot: first.snapshot, observedAt: firstDate)
                    } else {
                        _ = await store.write(snapshot: second.snapshot, observedAt: secondDate)
                    }
                }
                return await store.read()
            }
        }
        var values: [SavedInventory?] = []
        for await value in group { values.append(value) }
        return values
    }

    for value in observations.compactMap({ $0 }) {
        let isFirst = value.knownToolCount == 3
            && value.installedRegistryIDs == ["alpha-tool", "beta_tool"]
        let isSecond = value.knownToolCount == 2 && value.installedRegistryIDs.isEmpty
        #expect(isFirst || isSecond)
        #expect(value.installedToolCount == value.installedRegistryIDs.count)
    }
}
