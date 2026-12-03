// PyPIUpdateMetadataCache — M14-C bounded PyPI candidate-fact cache.
//
// Schema 1 stores only normalized project + interpreter-keyed PEP 440 candidate facts and their
// observation time. It never stores a selected installation, authority token, final `VersionStatus`,
// receipt, URL, credential or response text. Reads are O_NOFOLLOW | O_NONBLOCK regular-file reads
// with a hard 1 MiB cap; writes use a temp file and rename in the same directory.

import Darwin
import Foundation

public struct PyPICachedFacts: Equatable, Sendable {
    public let project: String
    /// The exact validated B-observed interpreter spelling, or nil for explicit unknown.
    public let interpreter: String?
    public let observedAt: Date
    public let facts: PyPIProjectFacts

    public init(
        project: String,
        interpreter: String?,
        observedAt: Date,
        facts: PyPIProjectFacts
    ) {
        self.project = project
        self.interpreter = interpreter
        self.observedAt = observedAt
        self.facts = facts
    }
}

public struct PyPICacheClearReport: Equatable, Sendable {
    public let admitted: Bool
    public let cleared: Int
    public let alreadyClear: Int
    public let failed: Int

    public init(admitted: Bool, cleared: Int, alreadyClear: Int, failed: Int) {
        self.admitted = admitted
        self.cleared = cleared
        self.alreadyClear = alreadyClear
        self.failed = failed
    }

    public var isComplete: Bool { admitted && failed == 0 }
}

private struct PyPICacheEntry: Codable, Equatable {
    let project: String
    let interpreter: String?
    let observedAt: String
    let facts: PyPIProjectFacts

    var date: Date? {
        guard let interval = Double(observedAt), interval.isFinite else { return nil }
        return Date(timeIntervalSince1970: interval)
    }

    var isValid: Bool {
        guard project == PythonPackageIdentity.normalized(project),
              project == facts.project,
              facts.isValid,
              let date,
              date.timeIntervalSince1970.isFinite
        else { return false }
        if let interpreter {
            guard !interpreter.isEmpty,
                  PyPIUpdateProbe.interpreterCacheKey(interpreter) == interpreter
            else { return false }
        }
        return true
    }
}

private struct PyPICacheDocument: Codable, Equatable {
    static let currentSchemaVersion = 1

    let schemaVersion: Int
    let entries: [PyPICacheEntry]
}

public struct PyPIUpdateMetadataCache: Sendable {

    /// Exactly six hours; `0 <= age < ttl` is a hit.
    public static let ttl: TimeInterval = 21_600
    /// Maximum bytes read or written for the document.
    public static let maximumDocumentBytes = 1_048_576

    /// Guard in-process read/merge/write so two subjects in one stage cannot interleave a
    /// half-merged document.
    private static let documentLock = NSLock()

    static func locked<T>(_ operation: () -> T) -> T {
        documentLock.lock()
        defer { documentLock.unlock() }
        return operation()
    }

    public let fileURL: URL
    public let now: @Sendable () -> Date

    public init(updateCacheURL: URL, now: @escaping @Sendable () -> Date) {
        self.fileURL = updateCacheURL.deletingLastPathComponent()
            .appendingPathComponent("pypi-update-metadata-v1.json")
        self.now = now
    }

    public func lookup(project: String, interpreter: String?) -> PyPICachedFacts? {
        let normalized = PythonPackageIdentity.normalized(project)
        return PyPIUpdateMetadataCache.locked {
            guard let document = readDocument() else { return nil }
            let current = now()
            var matches: [PyPICacheEntry] = []
            for entry in document.entries
            where entry.project == normalized && entry.interpreter == interpreter {
                guard entry.isValid, entry.facts.project == normalized else { return nil }
                guard let date = entry.date else { return nil }
                let age = current.timeIntervalSince(date)
                guard age >= 0, age < Self.ttl else { continue }
                matches.append(entry)
            }
            guard matches.count == 1, let entry = matches.first, let date = entry.date else {
                return nil
            }
            return PyPICachedFacts(
                project: entry.project,
                interpreter: entry.interpreter,
                observedAt: date,
                facts: entry.facts
            )
        }
    }

    @discardableResult
    public func save(_ values: [PyPICachedFacts]) -> Bool {
        save(values, whileCurrent: { true })
    }

    @discardableResult
    func save(_ values: [PyPICachedFacts], whileCurrent: () -> Bool) -> Bool {
        let incoming: [PyPICacheEntry] = values.compactMap { value in
            let entry = PyPICacheEntry(
                project: PythonPackageIdentity.normalized(value.project),
                interpreter: value.interpreter,
                observedAt: value.observedAt.timeIntervalSince1970.description,
                facts: value.facts
            )
            return entry.isValid ? entry : nil
        }
        guard incoming.count == values.count else { return false }

        return PyPIUpdateMetadataCache.locked {
            guard whileCurrent() else { return false }
            let existing = readDocument()?.entries ?? []
            let current = now()
            let incomingKeys = Set(incoming.map { "\($0.project)\u{0}\($0.interpreter ?? "\u{1}")" })
            let kept = existing.filter { entry in
                let key = "\(entry.project)\u{0}\(entry.interpreter ?? "\u{1}")"
                guard !incomingKeys.contains(key), entry.isValid, let date = entry.date else {
                    return false
                }
                let age = current.timeIntervalSince(date)
                return age >= 0 && age < Self.ttl
            }
            let entries = (kept + incoming).sorted {
                if $0.project != $1.project { return $0.project < $1.project }
                return ($0.interpreter ?? "") < ($1.interpreter ?? "")
            }

            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            func encoded(_ items: [PyPICacheEntry]) -> Data? {
                try? encoder.encode(
                    PyPICacheDocument(
                        schemaVersion: PyPICacheDocument.currentSchemaVersion,
                        entries: items
                    )
                )
            }
            guard let data = encoded(entries), data.count <= Self.maximumDocumentBytes,
                  whileCurrent()
            else { return false }
            return writeAtomically(data, whileCurrent: whileCurrent)
        }
    }

    /// Evict exactly one normalized project's candidate facts, under the same in-process lock,
    /// bounded document read and atomic replacement as every other write. Sibling projects and
    /// every other manager's cache document are preserved. A missing document has nothing to
    /// evict. An unreadable, invalid or symlinked document is not touched: eviction never rewrites
    /// a document it could not fully read, and never follows a link.
    @discardableResult
    public func evictProject(_ project: String) -> Bool {
        guard PythonPackageIdentity.isValidDistributionName(project) else { return false }
        let normalized = PythonPackageIdentity.normalized(project)
        return PyPIUpdateMetadataCache.locked {
            switch readDocumentState() {
            case .missing:
                return true
            case .unreadable:
                return false
            case .document(let document):
                let kept = document.entries.filter { $0.project != normalized }
                if kept.count == document.entries.count { return true }
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                guard let data = try? encoder.encode(
                    PyPICacheDocument(
                        schemaVersion: PyPICacheDocument.currentSchemaVersion,
                        entries: kept
                    )
                ), data.count <= Self.maximumDocumentBytes
                else { return false }
                return writeAtomically(data, whileCurrent: { true })
            }
        }
    }

    /// Remove exactly the four owned documents derived from the injected formula cache path.
    /// Missing files count as already clear; directories are never deleted and leaf symlinks are
    /// unlinked rather than followed.
    public static func clearOwnedDocuments(
        cacheURL: URL,
        now: @escaping @Sendable () -> Date
    ) -> PyPICacheClearReport {
        locked {
            let paths = [
                cacheURL.path,
                NpmUpdateMetadataCache(updateCacheURL: cacheURL, now: now).fileURL.path,
                CaskUpdateMetadataCache(updateCacheURL: cacheURL, now: now).fileURL.path,
                PyPIUpdateMetadataCache(updateCacheURL: cacheURL, now: now).fileURL.path,
            ]
            var cleared = 0
            var alreadyClear = 0
            var failed = 0
            for path in paths {
                var info = stat()
                let status = path.withCString { lstat($0, &info) }
                if status != 0 {
                    if errno == ENOENT || errno == ENOTDIR {
                        alreadyClear += 1
                    } else {
                        failed += 1
                    }
                    continue
                }
                if path.withCString({ unlink($0) }) == 0 {
                    cleared += 1
                } else if errno == ENOENT {
                    alreadyClear += 1
                } else {
                    failed += 1
                }
            }
            return PyPICacheClearReport(
                admitted: true, cleared: cleared, alreadyClear: alreadyClear, failed: failed
            )
        }
    }

    private enum DocumentState {
        case missing
        case unreadable
        case document(PyPICacheDocument)
    }

    private func readDocument() -> PyPICacheDocument? {
        guard case .document(let document) = readDocumentState() else { return nil }
        return document
    }

    private func readDocumentState() -> DocumentState {
        let descriptor = fileURL.path.withCString {
            open($0, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        }
        guard descriptor >= 0 else {
            return errno == ENOENT || errno == ENOTDIR ? .missing : .unreadable
        }
        defer { _ = close(descriptor) }

        var before = stat()
        guard fstat(descriptor, &before) == 0,
              (before.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG),
              before.st_size >= 0,
              UInt64(before.st_size) <= UInt64(Self.maximumDocumentBytes)
        else { return .unreadable }

        var data = Data()
        data.reserveCapacity(Int(before.st_size))
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let count = buffer.withUnsafeMutableBytes { bytes -> Int in
                guard let base = bytes.baseAddress else { return 0 }
                return Darwin.read(descriptor, base, bytes.count)
            }
            if count < 0 {
                if errno == EINTR { continue }
                return .unreadable
            }
            if count == 0 { break }
            if data.count + count > Self.maximumDocumentBytes { return .unreadable }
            data.append(contentsOf: buffer[0..<count])
        }

        var after = stat()
        guard fstat(descriptor, &after) == 0,
              FileIdentityObserver.fingerprint(after)
                == FileIdentityObserver.fingerprint(before)
        else { return .unreadable }

        guard let document = try? JSONDecoder().decode(PyPICacheDocument.self, from: data),
              document.schemaVersion == PyPICacheDocument.currentSchemaVersion,
              document.entries.allSatisfy(\.isValid)
        else { return .unreadable }
        return .document(document)
    }

    private func writeAtomically(_ data: Data, whileCurrent: () -> Bool) -> Bool {
        let directory = fileURL.deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(
                at: directory, withIntermediateDirectories: true
            )
        } catch {
            return false
        }
        let temporary = directory.appendingPathComponent(
            ".\(fileURL.lastPathComponent).\(UUID().uuidString).tmp"
        )
        let descriptor = temporary.path.withCString {
            open($0, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        }
        guard descriptor >= 0 else { return false }
        var written = 0
        let success: Bool = data.withUnsafeBytes { bytes -> Bool in
            guard let base = bytes.baseAddress else { return data.isEmpty }
            while written < bytes.count {
                let count = Darwin.write(descriptor, base.advanced(by: written), bytes.count - written)
                if count < 0 {
                    if errno == EINTR { continue }
                    return false
                }
                if count == 0 { return false }
                written += count
            }
            return true
        }
        if success { _ = fsync(descriptor) }
        _ = close(descriptor)
        guard success, whileCurrent() else {
            _ = temporary.path.withCString { unlink($0) }
            return false
        }
        let renamed = temporary.path.withCString { temporaryPath in
            fileURL.path.withCString { finalPath in
                rename(temporaryPath, finalPath)
            }
        }
        if renamed != 0 {
            _ = temporary.path.withCString { unlink($0) }
            return false
        }
        return true
    }
}
