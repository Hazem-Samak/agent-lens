// SavedInventory — the bounded, display-only M16-A inventory cache.
//
// This value intentionally cannot carry live entries, paths, versions, update evidence, ownership,
// selections, or operation inputs. Disk IDs use a cache-only grammar: 1–128 ASCII bytes, lowercase
// letters and digits, with single internal `-` or `_` separators. The bundled registry IDs satisfy
// this grammar; a valid live registry ID outside it simply makes that snapshot ineligible to save.

import Darwin
import Dispatch
import Foundation

/// The bounded display facts that may be restored before a fresh local scan.
public struct SavedInventory: Equatable, Sendable {
    public static let currentSchemaVersion = 1

    public let schemaVersion: Int
    public let observedAt: Date
    public let knownToolCount: Int
    public let installedToolCount: Int
    public let offPathToolCount: Int
    public let conflictToolCount: Int
    public let isDegradedEnvironment: Bool
    /// Installed stable IDs in registry order. They are resolved against the current registry for
    /// display; they do not recreate `InventoryEntry` values or authorize an operation.
    public let installedRegistryIDs: [String]

    /// Projects only summary facts and installed registry IDs from the supplied live snapshot.
    /// Returns nil for inconsistent snapshot counts or an ID outside the cache-only grammar.
    public init?(snapshot: InventorySnapshot, observedAt: Date) {
        let installedIDs = snapshot.entries
            .filter { $0.installState != .notInstalled }
            .map(\.registryID)
        let value = SavedInventory(
            schemaVersion: Self.currentSchemaVersion,
            observedAt: observedAt,
            knownToolCount: snapshot.knownToolCount,
            installedToolCount: snapshot.installedToolCount,
            offPathToolCount: snapshot.offPathToolCount,
            conflictToolCount: snapshot.conflictToolCount,
            isDegradedEnvironment: snapshot.isDegradedEnvironment,
            installedRegistryIDs: installedIDs
        )
        guard value.isValid(referenceTime: .distantFuture) else { return nil }
        self = value
    }

    init(
        schemaVersion: Int,
        observedAt: Date,
        knownToolCount: Int,
        installedToolCount: Int,
        offPathToolCount: Int,
        conflictToolCount: Int,
        isDegradedEnvironment: Bool,
        installedRegistryIDs: [String]
    ) {
        self.schemaVersion = schemaVersion
        self.observedAt = observedAt
        self.knownToolCount = knownToolCount
        self.installedToolCount = installedToolCount
        self.offPathToolCount = offPathToolCount
        self.conflictToolCount = conflictToolCount
        self.isDegradedEnvironment = isDegradedEnvironment
        self.installedRegistryIDs = installedRegistryIDs
    }

    func isValid(referenceTime: Date) -> Bool {
        guard schemaVersion == Self.currentSchemaVersion,
              knownToolCount >= 0,
              installedToolCount >= 0,
              installedToolCount <= knownToolCount,
              offPathToolCount >= 0,
              offPathToolCount <= installedToolCount,
              conflictToolCount >= 0,
              conflictToolCount <= knownToolCount,
              offPathToolCount <= conflictToolCount,
              installedRegistryIDs.count == installedToolCount,
              Set(installedRegistryIDs).count == installedRegistryIDs.count,
              installedRegistryIDs.allSatisfy(Self.isCacheSafeRegistryID),
              Self.isPlausible(observedAt, relativeTo: referenceTime)
        else {
            return false
        }
        return true
    }

    /// IDs are deliberately narrower here than `DetectorDefinition`'s live-registry contract.
    /// Pattern: `[a-z0-9]+(?:[-_][a-z0-9]+)*`, at most 128 UTF-8 bytes.
    static func isCacheSafeRegistryID(_ id: String) -> Bool {
        let bytes = Array(id.utf8)
        guard !bytes.isEmpty, bytes.count <= 128 else { return false }
        var expectingAlphanumeric = true
        for byte in bytes {
            let isLowercase = (0x61...0x7a).contains(byte)
            let isDigit = (0x30...0x39).contains(byte)
            if isLowercase || isDigit {
                expectingAlphanumeric = false
            } else if byte == 0x2d || byte == 0x5f {
                guard !expectingAlphanumeric else { return false }
                expectingAlphanumeric = true
            } else {
                return false
            }
        }
        return !expectingAlphanumeric
    }

    private static func isPlausible(_ date: Date, relativeTo referenceTime: Date) -> Bool {
        let seconds = date.timeIntervalSince1970
        let referenceSeconds = referenceTime.timeIntervalSince1970
        // Dates before 2001 or more than five minutes ahead of the injected/current clock are
        // treated as corrupt. Old but otherwise valid cache entries remain readable.
        return seconds.isFinite && referenceSeconds.isFinite
            && seconds >= 978_307_200
            && seconds <= referenceSeconds + 300
    }
}

private struct SavedInventoryWireDocument: Codable {
    let schemaVersion: Int
    let observedAt: Date
    let knownToolCount: Int
    let installedToolCount: Int
    let offPathToolCount: Int
    let conflictToolCount: Int
    let isDegradedEnvironment: Bool
    let installedRegistryIDs: [String]

    enum CodingKeys: String, CodingKey {
        case schemaVersion
        case observedAt
        case knownToolCount
        case installedToolCount
        case offPathToolCount
        case conflictToolCount
        case isDegradedEnvironment
        case installedRegistryIDs
    }

    init(_ value: SavedInventory) {
        schemaVersion = value.schemaVersion
        observedAt = value.observedAt
        knownToolCount = value.knownToolCount
        installedToolCount = value.installedToolCount
        offPathToolCount = value.offPathToolCount
        conflictToolCount = value.conflictToolCount
        isDegradedEnvironment = value.isDegradedEnvironment
        installedRegistryIDs = value.installedRegistryIDs
    }

    var value: SavedInventory {
        SavedInventory(
            schemaVersion: schemaVersion,
            observedAt: observedAt,
            knownToolCount: knownToolCount,
            installedToolCount: installedToolCount,
            offPathToolCount: offPathToolCount,
            conflictToolCount: conflictToolCount,
            isDegradedEnvironment: isDegradedEnvironment,
            installedRegistryIDs: installedRegistryIDs
        )
    }
}

/// Serializes bounded disk access for one saved inventory location.
///
/// The default file is `AgentLens/inventory-display-v1.json` under the user's caches directory.
/// Reads use `O_NOFOLLOW | O_NONBLOCK`, require a regular file, and consume at most 32 KiB plus
/// one byte. A read miss never changes suspect input. Writes run on a private utility serial queue,
/// compare the observation date with the last valid cache, and replace through a same-directory
/// temporary file and atomic rename. A failed temporary write or rename leaves the previous cache
/// in place. Calls are asynchronous and do not perform disk I/O on the caller or main actor.
public final class SavedInventoryStore: Sendable {
    static let maximumDocumentBytes = 32 * 1024
    static let filename = "inventory-display-v1.json"
    private static let allowedKeys: Set<String> = [
        "schemaVersion",
        "observedAt",
        "knownToolCount",
        "installedToolCount",
        "offPathToolCount",
        "conflictToolCount",
        "isDegradedEnvironment",
        "installedRegistryIDs",
    ]

    typealias AtomicWriter = @Sendable (Data, URL) -> Bool

    private let fileURL: URL?
    private let referenceTime: @Sendable () -> Date
    private let atomicWriter: AtomicWriter
    private let ioQueue = DispatchQueue(label: "AgentLens.saved-inventory", qos: .utility)

    /// Pass a file URL to isolate tests from the personal cache. The default resolves to the
    /// dedicated file below the Agent Lens user cache directory; inability to resolve it is a miss.
    public convenience init(
        fileURL: URL? = nil,
        referenceTime: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.init(fileURL: fileURL ?? Self.defaultFileURL(), referenceTime: referenceTime,
                  atomicWriter: Self.atomicReplace)
    }

    init(
        fileURL: URL?,
        referenceTime: @escaping @Sendable () -> Date,
        atomicWriter: @escaping AtomicWriter
    ) {
        self.fileURL = fileURL
        self.referenceTime = referenceTime
        self.atomicWriter = atomicWriter
    }

    /// Returns nil for missing, unavailable, oversized, special-file, malformed, or invalid data.
    public func read() async -> SavedInventory? {
        await withCheckedContinuation { continuation in
            ioQueue.async {
                guard let fileURL = self.fileURL else {
                    continuation.resume(returning: nil)
                    return
                }
                let value = Self.readDocument(at: fileURL, referenceTime: self.referenceTime())
                continuation.resume(returning: value)
            }
        }
    }

    /// Saves a display projection if it is valid and no newer valid observation is already saved.
    /// Returns false for invalid projections, unavailable locations, stale observations, or I/O
    /// failures. A failed replacement leaves the last valid cache visible to later reads.
    @discardableResult
    public func write(snapshot: InventorySnapshot, observedAt: Date) async -> Bool {
        guard let projection = SavedInventory(snapshot: snapshot, observedAt: observedAt) else {
            return false
        }
        return await withCheckedContinuation { continuation in
            ioQueue.async {
                guard let fileURL = self.fileURL else {
                    continuation.resume(returning: false)
                    return
                }
                let now = self.referenceTime()
                guard projection.isValid(referenceTime: now) else {
                    continuation.resume(returning: false)
                    return
                }
                if let current = Self.readDocument(at: fileURL, referenceTime: now),
                   current.observedAt > projection.observedAt {
                    continuation.resume(returning: false)
                    return
                }
                let encoder = JSONEncoder()
                encoder.dateEncodingStrategy = .millisecondsSince1970
                encoder.outputFormatting = [.sortedKeys]
                guard let data = try? encoder.encode(SavedInventoryWireDocument(projection)),
                      data.count <= Self.maximumDocumentBytes
                else {
                    continuation.resume(returning: false)
                    return
                }
                continuation.resume(returning: self.atomicWriter(data, fileURL))
            }
        }
    }

    private static func defaultFileURL() -> URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("AgentLens", isDirectory: true)
            .appendingPathComponent(filename, isDirectory: false)
    }

    private static func readDocument(at url: URL, referenceTime: Date) -> SavedInventory? {
        guard let data = readBoundedRegularFile(at: url),
              let object = try? JSONSerialization.jsonObject(with: data),
              let dictionary = object as? [String: Any],
              Set(dictionary.keys) == allowedKeys
        else {
            return nil
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        guard let wire = try? decoder.decode(SavedInventoryWireDocument.self, from: data) else {
            return nil
        }
        let value = wire.value
        return value.isValid(referenceTime: referenceTime) ? value : nil
    }

    private static func readBoundedRegularFile(at url: URL) -> Data? {
        guard let leafName = safeLeafName(for: url),
              let directoryDescriptor = openImmediateDirectory(for: url, createIfMissing: false)
        else {
            return nil
        }
        defer { _ = Darwin.close(directoryDescriptor) }

        let descriptor = Darwin.openat(
            directoryDescriptor,
            leafName,
            O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK
        )
        guard descriptor >= 0 else { return nil }
        defer { _ = Darwin.close(descriptor) }

        var information = stat()
        guard Darwin.fstat(descriptor, &information) == 0,
              (information.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG),
              information.st_size >= 0,
              information.st_size <= off_t(maximumDocumentBytes)
        else {
            return nil
        }

        var data = Data()
        data.reserveCapacity(min(Int(information.st_size), maximumDocumentBytes))
        while data.count <= maximumDocumentBytes {
            let capacity = min(4 * 1024, maximumDocumentBytes + 1 - data.count)
            var buffer = [UInt8](repeating: 0, count: capacity)
            let amount = buffer.withUnsafeMutableBytes { bytes in
                Darwin.read(descriptor, bytes.baseAddress, bytes.count)
            }
            if amount < 0 {
                if errno == EINTR { continue }
                return nil
            }
            if amount == 0 { break }
            data.append(contentsOf: buffer.prefix(amount))
        }
        return data.count <= maximumDocumentBytes ? data : nil
    }

    private static func atomicReplace(_ data: Data, at url: URL) -> Bool {
        guard let leafName = safeLeafName(for: url),
              let directoryDescriptor = openImmediateDirectory(for: url, createIfMissing: true)
        else {
            return false
        }
        defer { _ = Darwin.close(directoryDescriptor) }

        let temporaryName = ".\(leafName).\(UUID().uuidString).tmp"
        let descriptor = Darwin.openat(
            directoryDescriptor,
            temporaryName,
            O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW,
            mode_t(0o600)
        )
        guard descriptor >= 0 else { return false }

        let didWrite = writeAll(data, to: descriptor) && Darwin.fsync(descriptor) == 0
        let didClose = Darwin.close(descriptor) == 0
        guard didWrite, didClose else {
            _ = Darwin.unlinkat(directoryDescriptor, temporaryName, 0)
            return false
        }
        guard Darwin.renameat(directoryDescriptor, temporaryName, directoryDescriptor, leafName) == 0 else {
            _ = Darwin.unlinkat(directoryDescriptor, temporaryName, 0)
            return false
        }
        return true
    }

    private static func safeLeafName(for url: URL) -> String? {
        guard url.isFileURL else { return nil }
        let name = url.lastPathComponent
        guard !name.isEmpty, name != ".", name != "..",
              !name.contains("/"), !name.contains("\0")
        else {
            return nil
        }
        return name
    }

    /// Resolves ancestors normally so a symlinked home or temporary root remains usable, then
    /// opens or creates exactly the final parent directory without following a symlink at it.
    /// All document operations use the returned descriptor and *at APIs, so replacing that
    /// directory's pathname after verification cannot redirect a read or rename elsewhere.
    private static func openImmediateDirectory(for fileURL: URL, createIfMissing: Bool) -> Int32? {
        let directoryURL = fileURL.deletingLastPathComponent().standardizedFileURL
        let parentName = directoryURL.lastPathComponent
        guard !parentName.isEmpty, parentName != ".", parentName != "..",
              !parentName.contains("/"), !parentName.contains("\0")
        else {
            return nil
        }

        let ancestorURL = directoryURL.deletingLastPathComponent()
        let ancestorDescriptor = Darwin.open(
            ancestorURL.path,
            O_RDONLY | O_CLOEXEC | O_DIRECTORY
        )
        guard ancestorDescriptor >= 0 else { return nil }
        defer { _ = Darwin.close(ancestorDescriptor) }

        let flags = O_RDONLY | O_CLOEXEC | O_DIRECTORY | O_NOFOLLOW
        var directoryDescriptor = Darwin.openat(ancestorDescriptor, parentName, flags)
        if directoryDescriptor < 0, createIfMissing, errno == ENOENT {
            if Darwin.mkdirat(ancestorDescriptor, parentName, mode_t(0o700)) != 0,
               errno != EEXIST
            {
                return nil
            }
            directoryDescriptor = Darwin.openat(ancestorDescriptor, parentName, flags)
        }
        guard directoryDescriptor >= 0 else { return nil }

        var information = stat()
        guard Darwin.fstat(directoryDescriptor, &information) == 0,
              (information.st_mode & mode_t(S_IFMT)) == mode_t(S_IFDIR)
        else {
            _ = Darwin.close(directoryDescriptor)
            return nil
        }
        return directoryDescriptor
    }

    private static func writeAll(_ data: Data, to descriptor: Int32) -> Bool {
        data.withUnsafeBytes { bytes in
            guard let baseAddress = bytes.baseAddress else { return data.isEmpty }
            var written = 0
            while written < bytes.count {
                let amount = Darwin.write(
                    descriptor,
                    baseAddress.advanced(by: written),
                    bytes.count - written
                )
                if amount < 0 {
                    if errno == EINTR { continue }
                    return false
                }
                guard amount > 0 else { return false }
                written += amount
            }
            return true
        }
    }
}
