// PyPIUpdateProbe — M14-C read-only PyPI Simple Index JSON probe and PEP 440 candidate selection.
//
// The Simple JSON API is the only endpoint. One fixed GET is launched through the existing bounded
// `UpdateCommandRunner`; there is no fallback to project JSON, `info.version`, wheel downloads or
// a second endpoint. The probe returns typed facts or a typed failure, never response text.

import CoreFoundation
import Foundation

/// One eligible file's `Requires-Python` observation. `requirementInvalid` records a supplied but
/// unparseable requirement; it is metadata, not a reason to discard the whole response.
public struct PyPIReleaseFileFact: Codable, Equatable, Sendable {
    public let requiresPython: String?
    public let requirementInvalid: Bool

    public init(requiresPython: String?, requirementInvalid: Bool) {
        self.requiresPython = requiresPython
        self.requirementInvalid = requirementInvalid
    }

    var isValid: Bool {
        if requirementInvalid {
            // Keep the indeterminate marker without retaining malformed registry text.
            return requiresPython == nil
        }
        guard let requiresPython else { return true }
        guard !requiresPython.isEmpty else { return false }
        return (try? PEP440SpecifierSet(requiresPython)) != nil
    }
}

/// One stable release assembled from `files` (never from the independent `versions` list).
public struct PyPIReleaseFact: Codable, Equatable, Sendable {
    /// Canonical PEP 440 spelling chosen deterministically for equivalent release versions.
    public let version: String
    public let files: [PyPIReleaseFileFact]

    public init(version: String, files: [PyPIReleaseFileFact]) {
        self.version = version
        self.files = files
    }
}

/// The bounded candidate facts for one normalized project. No selected installation, final status,
/// URL, hash or response text is stored.
public struct PyPIProjectFacts: Codable, Equatable, Sendable {
    public let project: String
    public let releases: [PyPIReleaseFact]

    public init(project: String, releases: [PyPIReleaseFact]) {
        self.project = project
        self.releases = releases
    }

    var isValid: Bool {
        guard !project.isEmpty,
              PythonPackageIdentity.isValidDistributionName(project),
              project == PythonPackageIdentity.normalized(project)
        else { return false }
        var seen = Set<String>()
        for release in releases {
            guard let version = PEP440Version(release.version),
                  !version.isPrerelease,
                  !version.hasLocal,
                  version.normalizedText == release.version,
                  seen.insert(release.version).inserted,
                  !release.files.isEmpty,
                  release.files.allSatisfy(\.isValid)
            else { return false }
        }
        return true
    }
}

public enum PyPIProbeFailure: Error, Equatable, Sendable {
    case rateLimited
    case queryTimedOut
    case probeFailed
    case metadataInvalid
}

public enum PyPIProbeResult: Equatable, Sendable {
    case facts(PyPIProjectFacts)
    case failure(PyPIProbeFailure)
}

/// The deterministic result of comparing installed/interpreter facts against one candidate set.
public enum PyPISelectionOutcome: Equatable, Sendable {
    case updateAvailable(latest: String)
    case upToDate(latest: String)
    case newerThanKnownMetadata
    case pythonInterpreterIncompatible
    case metadataInvalid
}

public enum PyPIUpdateProbe {

    public static let requestTimeout: TimeInterval = 8
    public static let simpleMediaType = "application/vnd.pypi.simple.v1+json"
    public static let trailerTemplate = "\n%{http_code}\t%{content_type}\n"

    /// Returns a parsed interpreter version only when the B-observed spelling carries a usable,
    /// full patch-level release. Missing or short values are absent evidence, never padded.
    public static func interpreterVersion(_ raw: String?) -> PEP440Version? {
        guard let raw, !raw.isEmpty, let version = PEP440Version(raw),
              version.release.count >= 3
        else { return nil }
        return version
    }

    /// The exact raw spelling used as the cache key's interpreter component, or nil for explicit
    /// unknown. Never truncate to three integers or collapse equivalent spellings.
    public static func interpreterCacheKey(_ raw: String?) -> String? {
        guard let raw, interpreterVersion(raw) != nil else { return nil }
        return raw
    }

    /// One fixed GET. Returns facts or a typed failure; callers never receive headers or body text.
    public static func fetch(
        project: String,
        runner: UpdateCommandRunner
    ) async -> PyPIProbeResult {
        guard PythonPackageIdentity.isValidDistributionName(project) else {
            return .failure(.metadataInvalid)
        }
        let normalized = PythonPackageIdentity.normalized(project)
        let url = "https://pypi.org/simple/\(normalized)/"
        let environment = [
            "PATH": "/usr/bin:/bin",
            "HOME": "/var/empty",
            "LC_ALL": "C",
            "TZ": "UTC",
        ]
        let arguments = [
            "-q",
            "--noproxy", "*",
            "--proto", "=https",
            "--silent",
            "--show-error",
            "--max-time", "8",
            "--connect-timeout", "8",
            "--globoff",
            "-H", "Accept: \(simpleMediaType)",
            "-H", "Accept-Encoding: identity",
            "-w", trailerTemplate,
            url,
        ]
        let outcome = await runner.run(
            executablePath: "/usr/bin/curl",
            arguments: arguments,
            environment: environment,
            timeout: requestTimeout
        )
        switch outcome {
        case .failure(let failure):
            switch failure {
            case .timedOut: return .failure(.queryTimedOut)
            case .rateLimited: return .failure(.rateLimited)
            case .outputLimitExceeded: return .failure(.metadataInvalid)
            default: return .failure(.probeFailed)
            }
        case .success(let data):
            return parseResponse(data: data, requestedProject: normalized)
        }
    }

    static func parseResponse(data: Data, requestedProject: String) -> PyPIProbeResult {
        guard let parsed = splitTrailer(data) else {
            return .failure(.metadataInvalid)
        }
        switch parsed.status {
        case 200:
            guard parsed.isSupportedMediaType else {
                return .failure(.metadataInvalid)
            }
            switch parsePayload(data: parsed.body, requestedProject: requestedProject) {
            case .success(let facts): return .facts(facts)
            case .failure(let failure): return .failure(failure)
            }
        case 429:
            return .failure(.rateLimited)
        default:
            return .failure(.probeFailed)
        }
    }

    private struct Trailer {
        let body: Data
        let status: Int
        let contentType: String

        var isSupportedMediaType: Bool {
            let mediaType = contentType
                .split(separator: ";", maxSplits: 1, omittingEmptySubsequences: true)
                .first?
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            return mediaType == simpleMediaType
        }
    }

    private static func splitTrailer(_ data: Data) -> Trailer? {
        // The fixed stdout suffix is `\n%{http_code}\t%{content_type}\n`. Reject anything that does
        // not end in that exact shape. A runner failure never reaches this parser.
        guard data.last == 0x0A else { return nil }
        let withoutFinal = data.dropLast()
        guard let separator = withoutFinal.lastIndex(of: 0x0A) else { return nil }
        let trailer = withoutFinal[withoutFinal.index(after: separator)...]
        let body = withoutFinal[..<separator]
        guard let tab = trailer.firstIndex(of: 0x09) else { return nil }
        let statusText = String(decoding: trailer[..<tab], as: UTF8.self)
        let contentType = String(
            decoding: trailer[trailer.index(after: tab)...], as: UTF8.self
        )
        guard statusText.count == 3,
              statusText.allSatisfy({ $0.isASCII && $0.isNumber }),
              let status = Int(statusText),
              (100...599).contains(status),
              !contentType.contains("\n"),
              !contentType.contains("\r")
        else { return nil }
        return Trailer(body: Data(body), status: status, contentType: contentType)
    }

    // MARK: Payload

    static func parsePayload(
        data: Data,
        requestedProject: String
    ) -> Result<PyPIProjectFacts, PyPIProbeFailure> {
        let object: Any
        do {
            object = try JSONSerialization.jsonObject(with: data, options: [])
        } catch {
            return .failure(.metadataInvalid)
        }
        guard let root = object as? [String: Any] else {
            return .failure(.metadataInvalid)
        }
        let requested = PythonPackageIdentity.normalized(requestedProject)

        if let metaValue = root["meta"] {
            guard let meta = metaValue as? [String: Any] else {
                return .failure(.metadataInvalid)
            }
            if let apiValue = meta["api-version"] {
                guard let api = apiValue as? String,
                      api.range(of: #"^[0-9]+\.[0-9]+$"#, options: .regularExpression) != nil
                else { return .failure(.metadataInvalid) }
                guard api.split(separator: ".").first == "1" else {
                    return .failure(.metadataInvalid)
                }
            }
        }
        guard let name = root["name"] as? String,
              PythonPackageIdentity.isValidDistributionName(name),
              PythonPackageIdentity.normalized(name) == requested
        else { return .failure(.metadataInvalid) }
        guard let files = root["files"] as? [Any] else {
            return .failure(.metadataInvalid)
        }

        struct Group {
            var version: PEP440Version
            var files: [PyPIReleaseFileFact]
        }
        var groups: [String: Group] = [:]

        for rawFile in files {
            guard let file = rawFile as? [String: Any],
                  let filename = file["filename"] as? String
            else { return .failure(.metadataInvalid) }
            let lower = filename.lowercased()
            guard lower.hasSuffix(".whl") || lower.hasSuffix(".tar.gz") else { continue }
            guard isSimpleFilename(filename) else { return .failure(.metadataInvalid) }

            let yanked: Bool
            if let value = file["yanked"] {
                if let flag = value as? NSNumber, CFGetTypeID(flag) == CFBooleanGetTypeID() {
                    yanked = flag.boolValue
                } else if value is String {
                    yanked = true
                } else {
                    return .failure(.metadataInvalid)
                }
            } else {
                yanked = false
            }
            if yanked { continue }

            let parsed: (distribution: String, version: PEP440Version)?
            if lower.hasSuffix(".whl") {
                parsed = parseWheelFilename(filename)
            } else {
                parsed = parseSdistFilename(filename, requested: requested)
                if parsed == nil {
                    if sdistLooksForeign(filename, requested: requested) { continue }
                    return .failure(.metadataInvalid)
                }
            }
            guard let parsed else {
                // A recognized artifact whose name cannot be decoded cannot be safely excluded.
                return .failure(.metadataInvalid)
            }
            guard PythonPackageIdentity.normalized(parsed.distribution) == requested else {
                // A validly decoded foreign row is unrelated and is skipped.
                continue
            }
            let version = parsed.version
            if version.isPrerelease || version.hasLocal { continue }
            let fact: PyPIReleaseFileFact
            if let requirement = file["requires-python"], !(requirement is NSNull) {
                if let text = requirement as? String, (try? PEP440SpecifierSet(text)) != nil {
                    fact = PyPIReleaseFileFact(requiresPython: text, requirementInvalid: false)
                } else {
                    fact = PyPIReleaseFileFact(requiresPython: nil, requirementInvalid: true)
                }
            } else {
                fact = PyPIReleaseFileFact(requiresPython: nil, requirementInvalid: false)
            }
            let key = version.normalizedText
            if var group = groups[key] {
                group.files.append(fact)
                groups[key] = group
            } else {
                groups[key] = Group(version: version, files: [fact])
            }
        }

        let releases = groups.values
            .sorted { PEP440Version.compare($0.version, $1.version) == .older }
            .map { PyPIReleaseFact(version: $0.version.normalizedText, files: $0.files) }
        return .success(PyPIProjectFacts(project: requested, releases: releases))
    }

    private static func isSimpleFilename(_ name: String) -> Bool {
        !name.isEmpty
            && name != "."
            && name != ".."
            && !name.contains("/")
            && !name.utf8.contains(0)
    }

    /// PEP 427 wheel filename: distribution-version(-build)?-python-abi-platform.whl.
    static func parseWheelFilename(_ filename: String) -> (distribution: String, version: PEP440Version)? {
        guard filename.lowercased().hasSuffix(".whl") else { return nil }
        let base = String(filename.dropLast(4))
        let parts = base.split(separator: "-", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 5 || parts.count == 6 else { return nil }
        let distribution = parts[0]
        let versionText = parts[1]
        guard PythonPackageIdentity.isValidDistributionName(distribution),
              let version = PEP440Version(versionText)
        else { return nil }
        let tagStart = parts.count == 6 ? 3 : 2
        if parts.count == 6 {
            let build = parts[2]
            guard !build.isEmpty,
                  build.first?.isNumber == true,
                  build.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") })
            else { return nil }
        }
        for tag in parts[tagStart...] {
            let identifiers = tag.split(separator: ".", omittingEmptySubsequences: false)
            guard !identifiers.isEmpty, identifiers.allSatisfy({ identifier in
                !identifier.isEmpty && identifier.allSatisfy {
                    $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_")
                }
            }) else { return nil }
        }
        return (distribution, version)
    }

    /// Standard and legacy sdist names. The separator is the hyphen immediately after a prefix that
    /// normalizes to the requested project; the full remaining suffix is the version, which may
    /// itself contain a hyphen (for example a legacy `1.0-1` post spelling).
    static func parseSdistFilename(
        _ filename: String,
        requested: String
    ) -> (distribution: String, version: PEP440Version)? {
        guard filename.lowercased().hasSuffix(".tar.gz") else { return nil }
        let base = String(filename.dropLast(".tar.gz".count))
        var searchStart = base.startIndex
        while let hyphen = base[searchStart...].firstIndex(of: "-") {
            let prefix = String(base[..<hyphen])
            let suffix = String(base[base.index(after: hyphen)...])
            if !prefix.isEmpty,
               PythonPackageIdentity.isValidDistributionName(prefix),
               PythonPackageIdentity.normalized(prefix) == requested,
               let version = PEP440Version(suffix) {
                return (prefix, version)
            }
            searchStart = base.index(after: hyphen)
            if searchStart >= base.endIndex { break }
        }
        return nil
    }

    /// True only when a `.tar.gz` name has no prefix normalizing to the requested project but can
    /// be decoded as some other valid distribution/version pair. That row is safely foreign and is
    /// skipped rather than failing the whole response.
    private static func sdistLooksForeign(_ filename: String, requested: String) -> Bool {
        guard filename.lowercased().hasSuffix(".tar.gz") else { return false }
        let base = String(filename.dropLast(".tar.gz".count))
        var requestedPrefixExists = false
        var foreignSplitExists = false
        var searchStart = base.startIndex
        while let hyphen = base[searchStart...].firstIndex(of: "-") {
            let prefix = String(base[..<hyphen])
            let suffix = String(base[base.index(after: hyphen)...])
            if !prefix.isEmpty, PythonPackageIdentity.isValidDistributionName(prefix) {
                if PythonPackageIdentity.normalized(prefix) == requested {
                    requestedPrefixExists = true
                } else if PEP440Version(suffix) != nil {
                    foreignSplitExists = true
                }
            }
            searchStart = base.index(after: hyphen)
            if searchStart >= base.endIndex { break }
        }
        return !requestedPrefixExists && foreignSplitExists
    }

    // MARK: Selection

    public static func evaluate(
        installed: PEP440Version,
        interpreter: PEP440Version?,
        facts: PyPIProjectFacts
    ) -> PyPISelectionOutcome {
        guard facts.isValid else { return .metadataInvalid }

        enum Classification {
            case proven(PEP440Version)
            case indeterminate(PEP440Version)
            case incompatibleOrUnverified(PEP440Version)
        }

        var classifications: [Classification] = []
        for release in facts.releases {
            guard let version = PEP440Version(release.version) else { return .metadataInvalid }
            var proven = false
            var malformed = false
            for file in release.files {
                if file.requirementInvalid {
                    malformed = true
                    continue
                }
                guard let raw = file.requiresPython else {
                    proven = true
                    continue
                }
                guard let specifier = try? PEP440SpecifierSet(raw) else {
                    malformed = true
                    continue
                }
                guard let interpreter else { continue }
                if specifier.contains(interpreter) { proven = true }
            }
            if proven {
                classifications.append(.proven(version))
            } else if malformed {
                classifications.append(.indeterminate(version))
            } else {
                classifications.append(.incompatibleOrUnverified(version))
            }
        }

        guard !classifications.isEmpty else { return .metadataInvalid }
        let proven = classifications.compactMap { classification -> PEP440Version? in
            if case .proven(let version) = classification { return version }
            return nil
        }.sorted { PEP440Version.compare($0, $1) == .older }
        let highestProven = proven.last

        for case .indeterminate(let version) in classifications {
            if highestProven == nil || PEP440Version.compare(version, highestProven!) == .newer {
                return .metadataInvalid
            }
        }

        if let highestProven, PEP440Version.compare(highestProven, installed) == .newer {
            return .updateAvailable(latest: highestProven.normalizedText)
        }

        let newer: [Classification] = classifications.filter { classification in
            let version: PEP440Version
            switch classification {
            case .proven(let value), .indeterminate(let value), .incompatibleOrUnverified(let value):
                version = value
            }
            return PEP440Version.compare(version, installed) == .newer
        }
        if !newer.isEmpty, newer.allSatisfy({ classification in
            if case .incompatibleOrUnverified = classification { return true }
            return false
        }) {
            return .pythonInterpreterIncompatible
        }

        if newer.isEmpty {
            if let highestProven {
                switch PEP440Version.compare(highestProven, installed) {
                case .equal: return .upToDate(latest: highestProven.normalizedText)
                case .older: return .newerThanKnownMetadata
                case .newer: break
                }
            }
            return .metadataInvalid
        }
        return .metadataInvalid
    }
}
