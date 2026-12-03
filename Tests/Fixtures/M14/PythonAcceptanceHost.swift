// PythonAcceptanceHost — M14-G pre-F Python acceptance host infrastructure (test-only).
//
// FIXTURE EVIDENCE, NOT A PRODUCT CAPABILITY. This file asserts nothing about M14-F workflow
// behavior, nothing about native Accessibility click-through and nothing about M14-G acceptance.
// It exists so the integrated G phase can attach the accepted F ViewModel and the future native
// journey to an already-proven, contained host instead of inventing one there.
//
// What this host does prove, on the current accepted Core/AppSupport build:
//
//   * it consumes exactly the fixture contract (`evidence/interface.json`) written by
//     `python_acceptance.py --host`, plus that run's `host/session.json`, and refuses anything
//     that is not the owned root, the pinned staged `uv`, the recorded scratch profiles, the
//     recorded scratch CA and the single loopback fixture endpoint;
//   * it writes nothing until the Python-owned root is verified from its `ownership.json` record
//     (nonce, owner, device/inode, mode `0700`, physical ancestor chain) AND the requested report
//     destination is an admitted leaf: absolute, normalized, inside the root, with a physical
//     symlink-free parent and a non-symlink leaf. The report, the service config, the staged app
//     entry, the derived entryless source, the cache root and the operation root all pass that
//     admission, and the root is revalidated before every spawn. A missing session, a refused
//     root or an unadmitted destination is published to stderr with exit `2` and no write;
//   * it refuses an unsupported positive layout (console-script interpreter path above 127 bytes,
//     or a shell-trampoline launcher) BEFORE any process launch;
//   * it constructs the real `InventoryService` through its existing initializer only, with a
//     fixture-only PATH, exact scratch roots and no inherited proxy/CA/UV_*/PIP_* variables;
//   * its only process seams are a real, guarded runner: the pinned staged `uv` for the exact
//     read-only `tool dir` / `tool dir --bin` queries, and `/usr/bin/curl` for the exact production
//     PyPI Simple query, whose transport is redirected at this test boundary to the fixture
//     loopback CONNECT proxy with the fixture CA. Every launch is re-verified and sandboxed;
//   * real Core reads both installed environments (scan, ownership verification) and prepares one
//     uv Update and one uv Uninstall preview per package, then cancels them without any launch;
//   * it emits a staged native app entry seam that reuses the shipping `MainWindow(service:)` with
//     the same fixture service, so the future native run needs no product injection switch.
//
// What it deliberately does NOT do: it launches no mutation (`uv tool upgrade` / `uv tool
// uninstall`), fabricates no F state, renders no UI, drives no Accessibility and writes no receipt.
//
// Build (R16 products; `$PRODUCTS` is `$SCRATCH/build/out/Products/Debug`):
//
//   swiftc -parse-as-library -O \
//     -I "$PRODUCTS" \
//     Tests/Fixtures/M14/PythonAcceptanceHost.swift \
//     "$PRODUCTS/AgentLensCore.o" "$PRODUCTS/AgentLensAppSupport.o" \
//     -o "$SCRATCH/bin/PythonAcceptanceHost"
//
// Run against a live `python_acceptance.py --host` session (the fixture keeps its loopback
// transport alive until the operator writes <root>/host/stop). `--report` and the optional
// `--service-config`/`--app-entry` must be leaves inside the owned root; `--app-source` is read-only
// product source and `--registry` is the read-only packaged catalogue:
//
//   "$SCRATCH/bin/PythonAcceptanceHost" \
//     --session "$ROOT/host/session.json" \
//     --registry "$PRODUCTS/AgentLens_AgentLensCore.bundle/Contents/Resources/DefaultDetectors.json" \
//     --report "$ROOT/evidence/host-report.json" \
//     --service-config "$ROOT/host/service-config.json" \
//     --app-entry "$ROOT/host/StagedMain.swift"
//
// Staged native app (reuses the shipping view files; `AgentLensApp.swift` is excluded because it
// owns the shipping `@main`):
//
//   swiftc -parse-as-library -O -DM14G_STAGED_APP \
//     -I "$PRODUCTS" \
//     $(ls Sources/AgentLensApp/*.swift | grep -v AgentLensApp.swift) \
//     Tests/Fixtures/M14/PythonAcceptanceHost.swift \
//     "$ROOT/host/StagedMain.swift" \
//     "$PRODUCTS/AgentLensCore.o" "$PRODUCTS/AgentLensAppSupport.o" \
//     -o "$SCRATCH/bin/AgentLensM14GStaged" \
//     -framework AppKit -framework SwiftUI
//
// The app reads `M14G_SERVICE_CONFIG=<service-config.json>` and shows the real inventory. The
// native preview/Cancel/Confirm journey belongs to accepted F and is NOT claimed here.

import AgentLensAppSupport
import AgentLensCore
import CryptoKit
import Darwin
import Foundation

// MARK: - Small utilities

func argumentValue(_ name: String, in arguments: [String]) -> String? {
    guard let index = arguments.firstIndex(of: name), index + 1 < arguments.count else {
        return nil
    }
    return arguments[index + 1]
}

/// Purely lexical normalization: absolute, no empty component (no `//`, no trailing slash) and no
/// `.` or `..` component. Deliberately not Foundation's `standardizingPath`, which rewrites the
/// `/private/var` spelling; the physical chain is checked separately by `physicalPath`.
func isLexicallyNormalized(_ path: String) -> Bool {
    guard path.hasPrefix("/") else { return false }
    let components = path.split(separator: "/", omittingEmptySubsequences: false)
    guard components.first?.isEmpty == true, components.count > 1 else { return false }
    return components.dropFirst().allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." }
}

struct HostFailure: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

/// A refused input contract: unsafe, unsupported or not the recorded fixture. Exits 2, never 3,
/// and is never reported as a failed check inside a run that should not have started.
struct HostRefusal: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

func physicalPath(_ path: String) -> String? {
    guard let resolved = path.withCString({ realpath($0, nil) }) else { return nil }
    defer { free(resolved) }
    return String(cString: resolved)
}

func isDirectory(_ path: String) -> Bool {
    var info = stat()
    return lstat(path, &info) == 0 && (info.st_mode & mode_t(S_IFMT)) == mode_t(S_IFDIR)
}

func isRegularFile(_ path: String) -> Bool {
    var info = stat()
    return lstat(path, &info) == 0 && (info.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG)
}

func isSymlink(_ path: String) -> Bool {
    var info = stat()
    return lstat(path, &info) == 0 && (info.st_mode & mode_t(S_IFMT)) == mode_t(S_IFLNK)
}

func directoryIdentity(_ path: String) -> (device: dev_t, inode: ino_t, uid: uid_t, mode: mode_t)? {
    var info = stat()
    guard lstat(path, &info) == 0, (info.st_mode & mode_t(S_IFMT)) == mode_t(S_IFDIR) else {
        return nil
    }
    return (info.st_dev, info.st_ino, info.st_uid, info.st_mode)
}

func isWithin(_ path: String, _ parent: String) -> Bool {
    path == parent || path.hasPrefix(parent + "/")
}

/// The leaf identity used for private files (mode/owner), never a following stat.
func fileIdentity(_ path: String) -> (device: dev_t, inode: ino_t, uid: uid_t, mode: mode_t)? {
    var info = stat()
    guard lstat(path, &info) == 0, (info.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG) else {
        return nil
    }
    return (info.st_dev, info.st_ino, info.st_uid, info.st_mode)
}

/// Core canonicalises through Foundation, which can return the `/var` alias for a `/private/var`
/// path. Every comparison of a Core-observed path therefore resolves both sides physically.
func resolvedSpelling(_ path: String) -> String {
    URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
}

func sameFile(_ lhs: String, _ rhs: String) -> Bool {
    resolvedSpelling(lhs) == resolvedSpelling(rhs)
}

func isWithinResolved(_ path: String, _ parent: String) -> Bool {
    isWithin(resolvedSpelling(path), resolvedSpelling(parent))
}

/// The literal expected argv, allowing only the `--python` operand to be compared as a file
/// (Core binds the verified realpath of the base interpreter, the fixture records its entry path).
func argumentsMatch(
    _ actual: [String], _ expected: [String], pythonRealpath: String? = nil
) -> Bool {
    guard actual.count == expected.count else { return false }
    for index in actual.indices {
        if index > 0, expected[index - 1] == "--python",
           let pythonRealpath, sameFile(actual[index], pythonRealpath)
        {
            continue
        }
        if actual[index] != expected[index] { return false }
    }
    return true
}

func sha256Hex(_ path: String) -> String? {
    guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
    defer { try? handle.close() }
    var hasher = SHA256()
    while true {
        let chunk: Data
        do {
            chunk = try handle.read(upToCount: 1 << 20) ?? Data()
        } catch {
            return nil
        }
        if chunk.isEmpty { break }
        hasher.update(data: chunk)
    }
    return hasher.finalize().map { String(format: "%02x", $0) }.joined()
}

func sha256Hex(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}

func firstLine(ofFile path: String, cap: Int = 512) -> String? {
    guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
    defer { try? handle.close() }
    guard let data = try? handle.read(upToCount: cap), !data.isEmpty else { return nil }
    return String(decoding: data.split(separator: 0x0A, maxSplits: 1).first ?? Data(), as: UTF8.self)
}

func jsonInt(_ value: Int32?) -> Any { value.map { Int($0) } ?? NSNull() }

/// PEP 440 equality, so a normalized preview spelling (`0.24`) matches the declared `0.24.0`.
/// The physical path of the running host binary, recorded in the broker/launch scripts so the
/// native pass never depends on the caller's cwd or PATH.
func hostExecutablePath() -> String {
    let argument = CommandLine.arguments.first ?? ""
    let absolute = argument.hasPrefix("/")
        ? argument
        : FileManager.default.currentDirectoryPath + "/" + argument
    return physicalPath(absolute) ?? absolute
}

func versionEquals(_ lhs: String, _ rhs: String) -> Bool {
    guard let left = PEP440Version(lhs), let right = PEP440Version(rhs) else { return lhs == rhs }
    return left == right
}

// MARK: - Report (the logger)

final class HostReport {
    var fields: [String: Any] = [
        "host": "PythonAcceptanceHost",
        "label": "pre-F fixture infrastructure evidence, not an acceptance verdict (D-014)",
        "claims": [
            "contained host construction through the existing InventoryService initializer",
            "real guarded uv read-only queries and the exact PyPI query argv",
            "real Core scan, ownership verification, update and uninstall previews",
            "staged native app entry seam reusing MainWindow(service:)",
        ],
        "non_claims": [
            "no M14-F ViewModel/workflow behavior is asserted",
            "no native Accessibility click-through is performed",
            "no mutation is launched and no receipt is written",
            "Core's bounded read-only --version query on the selected fixture shim is product behavior, not a guarded-runner launch",
            "no M14-G acceptance, promotion or D-021 grant follows from this report",
        ],
    ]
    private(set) var checks: [[String: Any]] = []
    private(set) var steps: [[String: Any]] = []
    /// The one destination this report may write. Unset until the owned-root admission succeeds, so
    /// a refused input contract is published to stderr and never written anywhere.
    private(set) var admittedDestination: String?

    var failed: Bool { checks.contains { ($0["ok"] as? Bool) != true } }

    @discardableResult
    func check(_ name: String, _ ok: Bool, _ detail: Any? = nil) -> Bool {
        checks.append(["name": name, "ok": ok, "detail": detail ?? ""])
        return ok
    }

    func step(_ record: [String: Any]) {
        guard steps.count < 400 else { return }
        steps.append(record)
    }

    /// Admit exactly one destination, already validated by `M14GOwnedRoot.admit`.
    func admit(_ destination: String) {
        admittedDestination = destination
    }

    func emit(in root: M14GOwnedRoot) throws {
        guard let path = admittedDestination else {
            throw HostRefusal("no admitted report destination; refusing to write a report")
        }
        fields["report"] = [
            "path": path,
            "admission": "physical leaf inside the Python-owned root, checked before the run",
        ]
        fields["checks"] = checks
        fields["failed"] = failed
        fields["steps"] = steps
        fields["step_count"] = steps.count
        fields["check_count"] = checks.count
        guard JSONSerialization.isValidJSONObject(fields),
              let data = try? JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys])
        else { throw HostFailure("host report is not JSON-serializable") }
        try root.writeNew(data, to: path, purpose: "report")
    }
}

// MARK: - Strict JSON reading

struct JSONObject {
    let raw: [String: Any]
    let path: String

    init(_ raw: Any, path: String) throws {
        guard let object = raw as? [String: Any] else {
            throw HostRefusal("\(path) is not a JSON object")
        }
        self.raw = object
        self.path = path
    }

    static func load(path: String) throws -> JSONObject {
        guard isRegularFile(path), !isSymlink(path) else {
            throw HostRefusal("\(path) is not a regular non-symlink file")
        }
        let data: Data
        do {
            data = try Data(contentsOf: URL(fileURLWithPath: path))
        } catch {
            throw HostRefusal("cannot read \(path): \(error)")
        }
        guard data.count <= 4 * 1024 * 1024 else {
            throw HostRefusal("\(path) exceeds the 4 MiB contract cap")
        }
        let parsed: Any
        do {
            parsed = try JSONSerialization.jsonObject(with: data)
        } catch {
            throw HostRefusal("\(path) is not valid JSON: \(error)")
        }
        return try JSONObject(parsed, path: path)
    }

    func object(_ key: String) throws -> JSONObject {
        guard let value = raw[key] else { throw HostRefusal("\(path).\(key) is missing") }
        return try JSONObject(value, path: "\(path).\(key)")
    }

    func optionalObject(_ key: String) -> JSONObject? {
        guard let value = raw[key] else { return nil }
        return try? JSONObject(value, path: "\(path).\(key)")
    }

    func string(_ key: String) throws -> String {
        guard let value = raw[key] as? String, !value.isEmpty else {
            throw HostRefusal("\(path).\(key) must be a non-empty string")
        }
        return value
    }

    func optionalString(_ key: String) -> String? { raw[key] as? String }

    func int(_ key: String) throws -> Int {
        guard let value = raw[key] as? Int else {
            throw HostRefusal("\(path).\(key) must be an integer")
        }
        return value
    }

    func bool(_ key: String) throws -> Bool {
        guard let value = raw[key] as? Bool else {
            throw HostRefusal("\(path).\(key) must be a boolean")
        }
        return value
    }

    func strings(_ key: String) throws -> [String] {
        guard let value = raw[key] as? [String], !value.isEmpty else {
            throw HostRefusal("\(path).\(key) must be a non-empty array of strings")
        }
        return value
    }

    func stringMap(_ key: String) throws -> [String: String] {
        guard let value = raw[key] as? [String: String] else {
            throw HostRefusal("\(path).\(key) must be an object of strings")
        }
        return value
    }

    func objects(_ key: String) throws -> [JSONObject] {
        guard let value = raw[key] as? [[String: Any]], !value.isEmpty else {
            throw HostRefusal("\(path).\(key) must be a non-empty array of objects")
        }
        return try value.map { try JSONObject($0, path: "\(path).\(key)[]") }
    }
}

// MARK: - The Python-owned root

/// The fixture root as `python_acceptance.py` created it: exclusively, mode `0700`, owned by the
/// invoking account, with an `ownership.json` record holding a random nonce, the root's
/// device/inode identity and the true physical ancestor chain to `/`.
///
/// The host admits nothing by spelling alone. `revalidate` re-reads that record, and every write
/// destination and every spawn goes through `admit`/`admitExisting`/`admitDirectory` first, so a
/// lexical `..`, an absolute path outside the root, a symlinked parent or leaf, a replaced root or a
/// forged/replaced record is refused before anything is written or launched.
struct M14GOwnedRoot: Sendable {
    struct Ancestor: Sendable {
        let path: String
        let device: dev_t
        let inode: ino_t
        let uid: uid_t
        let mode: mode_t
    }

    static let recordName = "ownership.json"

    let path: String
    let device: dev_t
    let inode: ino_t
    let uid: uid_t
    let nonce: String
    let ancestors: [Ancestor]

    var recordPath: String { path + "/" + Self.recordName }

    static func load(_ root: String, purpose: String = "host start") throws -> M14GOwnedRoot {
        let temporaryLength = confstr(_CS_DARWIN_USER_TEMP_DIR, nil, 0)
        guard temporaryLength > 1 else {
            throw HostRefusal("the per-user Darwin temporary directory is unavailable")
        }
        var buffer = [CChar](repeating: 0, count: temporaryLength)
        let temporaryRoot = buffer.withUnsafeMutableBufferPointer { bytes -> String? in
            guard let start = bytes.baseAddress,
                  confstr(_CS_DARWIN_USER_TEMP_DIR, start, bytes.count) == temporaryLength
            else { return nil }
            return physicalPath(String(cString: start))
        }
        guard let temporaryRoot, root.hasPrefix(temporaryRoot + "/"),
              isLexicallyNormalized(root), physicalPath(root) == root
        else { throw HostRefusal("the fixture root is outside the physical Darwin temporary directory: \(root)") }
        guard let identity = directoryIdentity(root), identity.uid == getuid(),
              (identity.mode & 0o777) == 0o700
        else { throw HostRefusal("the fixture root is not an owned private directory: \(root)") }
        let record = try JSONObject.load(path: root + "/" + recordName)
        let nonce = try record.string("nonce")
        guard nonce.count >= 16 else { throw HostRefusal("the ownership nonce is too short") }
        guard try record.int("owner_uid") == Int(identity.uid) else {
            throw HostRefusal("the ownership record names another account")
        }
        guard try record.int("dev") == Int(identity.device),
              try record.int("ino") == Int(identity.inode)
        else { throw HostRefusal("the ownership record does not match the live root identity") }
        guard try record.int("mode") & 0o077 == 0 else {
            throw HostRefusal("the ownership record does not name a private root mode")
        }
        let ancestors = try record.objects("ancestors").map { entry in
            guard let device = dev_t(exactly: try entry.int("dev")),
                  let inode = ino_t(exactly: try entry.int("ino")),
                  let uid = uid_t(exactly: try entry.int("uid")),
                  let mode = mode_t(exactly: try entry.int("mode"))
            else { throw HostRefusal("the ownership record has an invalid ancestor identity") }
            return Ancestor(
                path: try entry.string("path"), device: device, inode: inode, uid: uid, mode: mode
            )
        }
        guard ancestors.last?.path == "/" else {
            throw HostRefusal("the ownership record does not terminate its chain at /")
        }
        let owned = M14GOwnedRoot(
            path: root, device: identity.device, inode: identity.inode, uid: identity.uid,
            nonce: nonce, ancestors: ancestors
        )
        try owned.revalidate(purpose: purpose)
        return owned
    }

    /// Re-read the live root, its nonce record and the recorded physical ancestor chain.
    func revalidate(purpose: String) throws {
        guard physicalPath(path) == path else {
            throw HostRefusal("the owned root is no longer physically spelled (\(purpose))")
        }
        guard let identity = directoryIdentity(path), !isSymlink(path),
              identity.device == device, identity.inode == inode, identity.uid == uid,
              (identity.mode & 0o777) == 0o700
        else { throw HostRefusal("the owned root identity, owner or mode changed (\(purpose))" ) }
        let record = try JSONObject.load(path: recordPath)
        guard try record.string("nonce") == nonce, try record.int("owner_uid") == Int(uid),
              try record.int("dev") == Int(device), try record.int("ino") == Int(inode)
        else { throw HostRefusal("the ownership record no longer matches the root (\(purpose))" ) }
        var current = (path as NSString).deletingLastPathComponent
        for expected in ancestors {
            guard current == expected.path, let info = directoryIdentity(current),
                  !isSymlink(current), info.device == expected.device, info.inode == expected.inode,
                  info.uid == expected.uid,
                  info.mode & mode_t(S_IWGRP | S_IWOTH) == 0
                    || info.mode & mode_t(S_ISVTX) != 0
            else { throw HostRefusal("the recorded ancestor chain changed (\(purpose)): \(current)") }
            if current == "/" { break }
            current = (current as NSString).deletingLastPathComponent
        }
    }

    /// Admit one leaf write destination: absolute, normalized, lexically inside the root, with a
    /// physical parent directory whose whole chain is symlink-free, and a nonexistent leaf.
    /// Refusing existing leaves prevents writes through hard links and special files.
    func admit(_ destination: String, purpose: String) throws -> String {
        try revalidate(purpose: "admit \(purpose)")
        guard destination.hasPrefix("/"), isLexicallyNormalized(destination)
        else {
            throw HostRefusal(
                "\(purpose) must be a normalized absolute path without '.' or '..': \(destination)"
            )
        }
        let parent = (destination as NSString).deletingLastPathComponent
        let leaf = (destination as NSString).lastPathComponent
        guard !leaf.isEmpty, leaf != ".", leaf != "..", !leaf.contains("/") else {
            throw HostRefusal("\(purpose) has an unsafe leaf name: \(destination)")
        }
        try admitParent(parent, purpose: purpose)
        var info = stat()
        guard lstat(destination, &info) != 0, errno == ENOENT else {
            throw HostRefusal("\(purpose) requires a new file: \(destination)")
        }
        return destination
    }

    func writeNew(_ data: Data, to destination: String, purpose: String) throws {
        let path = try admit(destination, purpose: purpose)
        try data.write(to: URL(fileURLWithPath: path), options: .withoutOverwriting)
    }

    /// Admit one private directory directly under an admitted parent, creating it mode `0700` and
    /// re-verifying its identity. Used for the cache and operation roots.
    func admitDirectory(_ destination: String, purpose: String) throws -> String {
        try revalidate(purpose: "admit \(purpose)")
        guard destination.hasPrefix("/"), isLexicallyNormalized(destination)
        else {
            throw HostRefusal(
                "\(purpose) must be a normalized absolute path without '.' or '..': \(destination)"
            )
        }
        let parent = (destination as NSString).deletingLastPathComponent
        try admitParent(parent, purpose: purpose)
        if isSymlink(destination) {
            throw HostRefusal("\(purpose) is a symlink: \(destination)")
        }
        if !FileManager.default.fileExists(atPath: destination) {
            do {
                try FileManager.default.createDirectory(
                    atPath: destination, withIntermediateDirectories: false,
                    attributes: [.posixPermissions: 0o700]
                )
            } catch {
                throw HostFailure("cannot create the \(purpose): \(error)")
            }
        }
        guard let identity = directoryIdentity(destination), !isSymlink(destination),
              identity.uid == uid, (identity.mode & 0o777) == 0o700,
              physicalPath(destination) == destination
        else {
            throw HostRefusal(
                "the \(purpose) is not an owned private physical directory: \(destination)"
            )
        }
        return destination
    }

    /// Admit an existing file or directory inside the root for reading: no symlinked component, no
    /// alias spelling, physically inside the owned root.
    func admitExisting(_ target: String, purpose: String) throws -> String {
        try revalidate(purpose: "read \(purpose)")
        guard target != path, isWithin(target, path), physicalPath(target) == target,
              !isSymlink(target), isRegularFile(target) || isDirectory(target)
        else {
            throw HostRefusal(
                "\(purpose) is not a physical path inside the owned root: \(target)"
            )
        }
        return target
    }

    private func admitParent(_ parent: String, purpose: String) throws {
        guard isWithin(parent, path) else {
            throw HostRefusal("\(purpose) is outside the owned root")
        }
        guard physicalPath(parent) == parent, isDirectory(parent), !isSymlink(parent) else {
            throw HostRefusal(
                "\(purpose) parent is not a physical directory without symlinked components: "
                    + parent
            )
        }
    }
}

// MARK: - Fixture contract

struct M14GProfile: Sendable, Equatable {
    let path: String
    let sha256: String
}

// MARK: - Trusted fixture constants and deterministic profiles

/// Everything this host trusts *because it is frozen here*, not because a caller recorded it.
///
/// The fixture contract file is caller-supplied, so its hash fields are only a consistency check.
/// The two anchors below are the pins from M14-A/M14-G: the extracted `uv 0.13.10` binary digest and
/// the two seatbelt profiles, whose text is a pure function of the owned root, the fixture proxy
/// port and the profile kind. Both entry points (the headless host and the staged app/broker)
/// recompute them, so a caller cannot widen write scope, add a network rule or substitute a binary
/// by editing the interface/config hashes.
enum M14GTrust {
    static let uvSHA256 = "4ff271e49765b1d8ed72cfbf720401941efccac6b2997ce87bb05ee790312ab3"
    static let uvVersionLine = "uv 0.13.10 (e3e7c1eac 2026-11-24 aarch64-apple-darwin)"
    static let sandboxExec = "/usr/bin/sandbox-exec"
    static let launcherLimit = 127

    static func sandboxQuote(_ value: String) -> String {
        "\"" + value.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    /// The exact bytes `python_acceptance.py` writes for the named profile. `networked` selects the
    /// loopback rule, and its absence is the zero-network profile.
    static func profileText(root: String, proxyPort: Int?, networked: Bool) -> String {
        var lines = [
            "(version 1)",
            "(allow default)",
            "(deny file-write*)",
            "(allow file-write* (subpath \(sandboxQuote(root))) (literal \"/dev/null\"))",
            "(deny network*)",
        ]
        if networked, let proxyPort {
            lines.append("(allow network-outbound (remote ip \"localhost:\(proxyPort)\"))")
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// Recompute the profile from the trusted inputs and compare the live bytes. The recorded
    /// digest must agree with both the recomputed text and the file on disk.
    static func verifyProfile(
        _ profile: M14GProfile,
        root: String,
        proxyPort: Int?,
        networked: Bool,
        purpose: String
    ) throws {
        guard profile.path.hasPrefix("/"), isLexicallyNormalized(profile.path),
              isWithin(profile.path, root), physicalPath(profile.path) == profile.path,
              isRegularFile(profile.path), !isSymlink(profile.path)
        else {
            throw HostRefusal("\(purpose) is not a physical regular profile inside the root: \(profile.path)")
        }
        guard let identity = fileIdentity(profile.path), identity.uid == getuid(),
              identity.mode & 0o077 == 0
        else {
            throw HostRefusal("\(purpose) is not a private operator-owned profile: \(profile.path)")
        }
        let data: Data
        do {
            data = try Data(contentsOf: URL(fileURLWithPath: profile.path))
        } catch {
            throw HostRefusal("cannot read \(purpose): \(error)")
        }
        guard data.count <= 4096 else {
            throw HostRefusal("\(purpose) exceeds the 4 KiB profile cap")
        }
        let expected = Data(profileText(root: root, proxyPort: proxyPort, networked: networked).utf8)
        let liveDigest = sha256Hex(data)
        guard data == expected else {
            throw HostRefusal(
                "\(purpose) is not the deterministic fixture profile for this root and port"
            )
        }
        guard profile.sha256 == liveDigest, sha256Hex(profile.path) == profile.sha256 else {
            throw HostRefusal("\(purpose) does not match its recomputed digest")
        }
    }

    /// The pinned executable must be the frozen digest, not merely the digest a caller recorded.
    static func verifyPinnedUV(_ path: String) throws {
        guard path.hasPrefix("/"), isLexicallyNormalized(path), isRegularFile(path),
              !isSymlink(path), physicalPath(path) == path,
              sha256Hex(path) == uvSHA256
        else {
            throw HostRefusal("the staged uv is not the pinned \u{2018}\(uvSHA256.prefix(12))\u{2026}\u{2019} binary: \(path)")
        }
    }
}

struct M14GToolFacts: Sendable, Equatable {
    let id: String
    let package: String
    let executable: String
    let entryPoints: [String]
    let installationRoot: String
    let installationRootPresent: Bool
    let managedShimRoot: String
    let managedShims: [String]
    let installedVersion: String
    let compatibleVersion: String
    let incompatibleVersion: String
    let compatibleRequiresPython: String
    let incompatibleRequiresPython: String
    let installArguments: [String]
    let upgradeArguments: [String]
    let uninstallArguments: [String]
    let uninstallEnvironment: [String: String]
    let launcherInterpreter: String
    let launcherBytes: Int
    let expectedIndexURL: String
    let expectedIndexCount: Int
    let expectedDirectURL: Bool
    let expectedBaseInterpreterRealpath: String
}

struct M14GInterfaceFacts: Sendable {
    let root: String
    let mode: String
    let launcherLimit: Int
    let uvPath: String
    let uvSHA256: String
    let uvVersion: String
    let uvVersionLine: String
    let archiveSHA256: String
    let personalUVUsed: Bool
    let basePythonPath: String
    let basePythonRealpath: String
    let basePythonVersion: String
    let home: String
    let tmp: String
    let binRoot: String
    let toolsRoot: String
    let uvDirectory: String
    let publicIndex: String
    let customIndex: String
    let proxyURL: String
    let caCertificate: String
    let caSHA256: String
    let endpointHosts: [String]
    let loopbackOnly: Bool
    let upstreamConnections: Int
    let networkProfile: M14GProfile
    let offlineProfile: M14GProfile
    let tools: [M14GToolFacts]
    let forbiddenBinding: [String]

    static func load(path: String) throws -> M14GInterfaceFacts {
        let document = try JSONObject.load(path: path)
        guard try document.int("schema_version") == 1 else {
            throw HostRefusal("\(path).schema_version is not 1")
        }
        guard try document.string("kind") == "agent-lens-m14-python-acceptance-interface" else {
            throw HostRefusal("\(path).kind is not the fixture interface")
        }
        let uv = try document.object("uv")
        guard try uv.bool("personal_uv_used") == false else {
            throw HostRefusal("the fixture interface reports a personal uv")
        }
        let base = try document.object("base_python")
        let environment = try document.object("environment")
        let endpoint = try document.object("endpoint")
        let profiles = try document.object("profiles")
        let network = try profiles.object("network")
        let offline = try profiles.object("offline")
        let binding = try document.object("host_binding")
        var tools: [M14GToolFacts] = []
        let toolsObject = try document.object("tools")
        for id in ["aider", "hermes"] {
            let tool = try toolsObject.object(id)
            let versions = try tool.object("versions")
            let installed = try versions.object("installed")
            let compatible = try versions.object("compatible")
            let incompatible = try versions.object("incompatible")
            let expected = try tool.object("expected_receipt")
            let launcher = try tool.object("launcher")
            tools.append(
                M14GToolFacts(
                    id: id,
                    package: try tool.string("package"),
                    executable: try tool.string("executable"),
                    entryPoints: try tool.strings("entry_points"),
                    installationRoot: try tool.string("installation_root"),
                    installationRootPresent: try tool.bool(
                        "installation_root_present_at_interface_write"
                    ),
                    managedShimRoot: try tool.string("managed_shim_root"),
                    managedShims: try tool.strings("managed_shims"),
                    installedVersion: try installed.string("version"),
                    compatibleVersion: try compatible.string("version"),
                    incompatibleVersion: try incompatible.string("version"),
                    compatibleRequiresPython: try compatible.string("requires_python"),
                    incompatibleRequiresPython: try incompatible.string("requires_python"),
                    installArguments: try tool.strings("install_argv"),
                    upgradeArguments: try tool.strings("upgrade_argv"),
                    uninstallArguments: try tool.strings("uninstall_argv"),
                    uninstallEnvironment: try tool.stringMap("uninstall_environment"),
                    launcherInterpreter: try launcher.string("interpreter"),
                    launcherBytes: try launcher.int("bytes"),
                    expectedIndexURL: try expected.string("index_url"),
                    expectedIndexCount: try expected.int("index_count"),
                    expectedDirectURL: try expected.bool("direct_url"),
                    expectedBaseInterpreterRealpath: try expected.string(
                        "base_interpreter_realpath"
                    )
                )
            )
        }
        guard tools.count == 2 else { throw HostRefusal("the fixture interface must bind two tools") }
        return M14GInterfaceFacts(
            root: try document.string("root"),
            mode: try document.string("mode"),
            launcherLimit: try document.int("launcher_limit"),
            uvPath: try uv.string("executable"),
            uvSHA256: try uv.string("sha256"),
            uvVersion: try uv.string("version"),
            uvVersionLine: try uv.string("version_line"),
            archiveSHA256: try uv.string("archive_sha256"),
            personalUVUsed: try uv.bool("personal_uv_used"),
            basePythonPath: try base.string("path"),
            basePythonRealpath: try base.string("realpath"),
            basePythonVersion: try base.string("version"),
            home: try environment.string("home"),
            tmp: try environment.string("tmp"),
            binRoot: try environment.string("bin"),
            toolsRoot: try environment.string("tools"),
            uvDirectory: URL(fileURLWithPath: try uv.string("executable"))
                .deletingLastPathComponent().path,
            publicIndex: try endpoint.string("public_index"),
            customIndex: try endpoint.string("custom_index"),
            proxyURL: try endpoint.string("proxy_url"),
            caCertificate: try endpoint.string("ca_certificate"),
            caSHA256: try endpoint.string("ca_sha256"),
            endpointHosts: try endpoint.strings("hosts"),
            loopbackOnly: try endpoint.bool("loopback_only"),
            upstreamConnections: try endpoint.int("upstream_connections"),
            networkProfile: M14GProfile(
                path: try network.string("path"), sha256: try network.string("sha256")
            ),
            offlineProfile: M14GProfile(
                path: try offline.string("path"), sha256: try offline.string("sha256")
            ),
            tools: tools,
            forbiddenBinding: try binding.strings("forbidden")
        )
    }
}

struct M14GHostSession: Sendable {
    let path: String
    let root: String
    let interfacePath: String
    let stopPath: String
    let sessionID: String
    let proxyPort: Int

    static func load(path: String) throws -> M14GHostSession {
        let document = try JSONObject.load(path: path)
        guard try document.int("schema_version") == 1 else {
            throw HostRefusal("\(path).schema_version is not 1")
        }
        guard try document.string("kind") == "agent-lens-m14-python-host-session" else {
            throw HostRefusal("\(path).kind is not the fixture host session")
        }
        guard try document.bool("loopback_only") else {
            throw HostRefusal("the fixture host session is not loopback-only")
        }
        let root = try document.string("root")
        guard root.hasPrefix("/"), physicalPath(root) == root,
              path == root + "/host/session.json", physicalPath(path) == path
        else { throw HostRefusal("the host session is not the physical session under its fixture root") }
        let interfacePath = try document.string("interface")
        guard isWithin(interfacePath, root), physicalPath(interfacePath) == interfacePath,
              isRegularFile(interfacePath), !isSymlink(interfacePath)
        else {
            throw HostRefusal("the host session interface is not a physical file in the owned root")
        }
        let stopPath = try document.string("stop_file")
        guard stopPath == root + "/host/stop" else {
            throw HostRefusal("the host session stop file is not the owned stop file")
        }
        guard !FileManager.default.fileExists(atPath: stopPath) else {
            throw HostRefusal("the host session is already stopped")
        }
        let sessionID = try document.string("session_id")
        guard sessionID.count >= 16 else {
            throw HostRefusal("the host session id is too short")
        }
        let proxyPort = try document.int("proxy_port")
        guard (1...65535).contains(proxyPort) else {
            throw HostRefusal("the host session proxy port is invalid")
        }
        return M14GHostSession(
            path: path,
            root: root,
            interfacePath: interfacePath,
            stopPath: stopPath,
            sessionID: sessionID,
            proxyPort: proxyPort
        )
    }
}

// MARK: - Integrated-G fixture facts

struct M14GIntegratedScope: Sendable {
    let package: String
    let version: String
    let environment: String
    let script: String
    let bin: String
}

struct M14GIntegratedFacts: Sendable {
    let cliPath: String
    let cliSHA256: String
    let pip: M14GIntegratedScope
    let pipx: M14GIntegratedScope
    let pipxApp: String
    let shadowAider: String
    let shadowHermes: String
    let sentinelPackage: String
    let sentinelVersion: String
    let sentinelEnvironment: String
    let sentinelShim: String
    let seeds: [String: M14GIntegratedScope]

    static func load(path: String) throws -> M14GIntegratedFacts {
        let document = try JSONObject.load(path: path)
        guard try document.string("mode") == "integrated" else {
            throw HostRefusal("the interface was not written by an integrated fixture session")
        }
        let cli = try document.object("cli")
        guard try cli.bool("outside_root") == true else {
            throw HostRefusal("the shipping CLI is not recorded outside the fixture root")
        }
        let integrated = try document.object("integrated")
        let pipObject = try integrated.object("pip")
        let pipxObject = try integrated.object("pipx")
        let sentinel = try integrated.object("sentinel")
        let shadow = try integrated.object("shadow")
        let seedsObject = try integrated.object("seeds")
        var seeds: [String: M14GIntegratedScope] = [:]
        for name in ["unknown", "custom", "direct"] {
            let seed = try seedsObject.object(name)
            let environment = try seed.string("environment")
            let bin = try seed.string("bin")
            seeds[name] = M14GIntegratedScope(
                package: "aider-chat",
                version: try seed.string("version"),
                environment: environment,
                script: environment + "/bin/aider",
                bin: bin
            )
        }
        return M14GIntegratedFacts(
            cliPath: try cli.string("path"),
            cliSHA256: try cli.string("sha256"),
            pip: M14GIntegratedScope(
                package: try pipObject.string("package"),
                version: try pipObject.string("version"),
                environment: try pipObject.string("environment"),
                script: try pipObject.string("script"),
                bin: try pipObject.string("bin")
            ),
            pipx: M14GIntegratedScope(
                package: try pipxObject.string("package"),
                version: try pipxObject.string("version"),
                environment: try pipxObject.string("environment"),
                script: try pipxObject.string("script"),
                bin: try pipxObject.string("bin")
            ),
            pipxApp: try pipxObject.string("app"),
            shadowAider: try shadow.string("aider"),
            shadowHermes: try shadow.string("hermes"),
            sentinelPackage: try sentinel.string("package"),
            sentinelVersion: try sentinel.string("version"),
            sentinelEnvironment: try sentinel.string("environment"),
            sentinelShim: try sentinel.string("managed_shim"),
            seeds: seeds
        )
    }
}

// MARK: - Bounded subprocess support

final class BoundedBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()
    private var truncated = false
    private let cap: Int

    init(cap: Int) { self.cap = cap }

    func append(_ chunk: Data) {
        lock.lock()
        defer { lock.unlock() }
        if chunk.isEmpty { return }
        let room = cap - data.count
        if room > 0 {
            data.append(chunk.prefix(room))
            if chunk.count > room { truncated = true }
        } else {
            truncated = true
        }
    }

    func snapshot() -> (data: Data, truncated: Bool) {
        lock.lock()
        defer { lock.unlock() }
        return (data, truncated)
    }
}

struct M14GSpawnInputs: Sendable {
    let profilePath: String
    let executablePath: String
    let arguments: [String]
    let environment: [String: String]
    let currentDirectory: String
    let timeout: TimeInterval
    let stdoutCap: Int
    let stderrCap: Int
}

struct M14GSpawnOutcome: Sendable {
    let exitStatus: Int32?
    let timedOut: Bool
    let stdout: Data
    let stderr: Data
    let stdoutTruncated: Bool
    let stderrTruncated: Bool
    let elapsed: TimeInterval
    let launchError: String?
    let sandboxedArgv: [String]
    let processIdentifier: Int32?

    var ok: Bool { launchError == nil && !timedOut && exitStatus == 0 }
}

enum M14GSpawn {
    static let sandboxExec = "/usr/bin/sandbox-exec"

    static func run(_ inputs: M14GSpawnInputs) async -> M14GSpawnOutcome {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(returning: blocking(inputs))
            }
        }
    }

    /// Synchronous variant for the injected diagnostic version query, which Core calls from a
    /// blocking seam. It performs exactly the same bounded, sandboxed launch.
    static func blocking(_ inputs: M14GSpawnInputs) -> M14GSpawnOutcome {
        let stdoutBuffer = BoundedBuffer(cap: inputs.stdoutCap)
        let stderrBuffer = BoundedBuffer(cap: inputs.stderrCap)
        let argv = [sandboxExec, "-f", inputs.profilePath, inputs.executablePath]
            + inputs.arguments
        let started = Date()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: sandboxExec)
        process.arguments = Array(argv.dropFirst())
        process.environment = inputs.environment
        process.currentDirectoryURL = URL(fileURLWithPath: inputs.currentDirectory)
        process.standardInput = FileHandle.nullDevice
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe
        do {
            try process.run()
        } catch {
            return M14GSpawnOutcome(
                exitStatus: nil, timedOut: false, stdout: Data(), stderr: Data(),
                stdoutTruncated: false, stderrTruncated: false,
                elapsed: Date().timeIntervalSince(started),
                launchError: String(describing: error), sandboxedArgv: argv,
                processIdentifier: nil
            )
        }
        let group = DispatchGroup()
        for (handle, buffer) in [
            (stdoutPipe.fileHandleForReading, stdoutBuffer),
            (stderrPipe.fileHandleForReading, stderrBuffer),
        ] {
            group.enter()
            DispatchQueue.global(qos: .utility).async {
                while true {
                    let chunk = handle.availableData
                    if chunk.isEmpty { break }
                    buffer.append(chunk)
                }
                group.leave()
            }
        }
        let deadline = Date().addingTimeInterval(inputs.timeout)
        while process.isRunning, Date() < deadline {
            usleep(50_000)
        }
        var timedOut = false
        if process.isRunning {
            timedOut = true
            process.terminate()
            let grace = Date().addingTimeInterval(2)
            while process.isRunning, Date() < grace {
                usleep(50_000)
            }
            if process.isRunning {
                kill(process.processIdentifier, SIGKILL)
            }
        }
        group.wait()
        process.waitUntilExit()
        let stdout = stdoutBuffer.snapshot()
        let stderr = stderrBuffer.snapshot()
        return M14GSpawnOutcome(
            exitStatus: process.terminationStatus,
            timedOut: timedOut,
            stdout: stdout.data,
            stderr: stderr.data,
            stdoutTruncated: stdout.truncated,
            stderrTruncated: stderr.truncated,
            elapsed: Date().timeIntervalSince(started),
            launchError: nil,
            sandboxedArgv: argv,
            processIdentifier: process.processIdentifier
        )
    }
}

// MARK: - Fixture paths and the guarded runner

struct M14GFixturePaths: Sendable {
    let root: String
    let home: String
    let tmp: String
    let binRoot: String
    let toolsRoot: String
    let uvDirectory: String
    let uvPath: String
    let uvSHA256: String
    let registryPath: String
    let cachePath: String
    var updateCacheURL: URL {
        URL(fileURLWithPath: cachePath).appendingPathComponent("update-metadata-v1.json")
    }
    let operationBase: String
    let currentDirectory: String
    let networkProfile: M14GProfile
    let offlineProfile: M14GProfile
    let proxyURL: String
    let proxyPort: Int
    let caCertificate: String
    let caSHA256: String
    /// The verified base-interpreter realpath the frozen upgrade vector names. It is bound from
    /// the fixture interface, never defaulted, so a mutation is structurally impossible without it.
    let baseInterpreter: String

    /// The fixture-only PATH: the managed-shim root, the staged uv directory and the system
    /// binaries the accepted query vectors name. No personal or login-shell entry ever enters it.
    var fixturePATH: String {
        [binRoot, uvDirectory, "/usr/bin", "/bin"].joined(separator: ":")
    }
}

/// A loaded service contract: the admitted paths, the broker mailbox and the fixture interface it
/// was cross-verified against. Only `M14GFixtureService.loadConfig` constructs one.
struct M14GServiceConfig: Sendable {
    let path: String
    let paths: M14GFixturePaths
    let mailbox: M14GMailbox
    let facts: M14GInterfaceFacts
    let sessionID: String
    let interfacePath: String
    let interfaceSHA256: String
}

struct M14GRunRecord: Sendable {
    let purpose: String
    let kind: String
    let sandboxedArgv: [String]
    let environment: [String: String]
    let currentDirectory: String
    let profilePath: String
    let profileSHA256: String
    let exitStatus: Int32?
    let timedOut: Bool
    let elapsed: TimeInterval
    let stdoutTruncated: Bool
    let stderrTruncated: Bool
    let stdoutPreview: String
    let stderrPreview: String
    /// The actual launched process id, recorded for independent launch/exit comparison.
    let processIdentifier: Int32?

    var json: [String: Any] {
        [
            "purpose": purpose,
            "kind": kind,
            "sandboxedArgv": sandboxedArgv,
            "environment": environment,
            "currentDirectory": currentDirectory,
            "profile": profilePath,
            "profileSHA256": profileSHA256,
            "exitStatus": jsonInt(exitStatus),
            "timedOut": timedOut,
            "elapsedSeconds": (elapsed * 1000).rounded() / 1000,
            "stdoutTruncated": stdoutTruncated,
            "stderrTruncated": stderrTruncated,
            "stdout": stdoutPreview,
            "stderr": stderrPreview,
            "processIdentifier": processIdentifier.map { Int($0) } ?? NSNull(),
        ]
    }
}

// MARK: - Bounded, exclusive fixture file operations

/// The only filesystem primitives the broker mailbox uses. Every write is exclusive
/// (`O_CREAT|O_EXCL|O_NOFOLLOW`), every read is size-bounded, every append is capped, and no call
/// follows a symlink or writes through an existing inode.
enum M14GFile {
    /// A private record inside the owned root. `ENOENT` is the only success mode.
    static func writeExclusive(_ data: Data, to path: String, mode: mode_t = 0o600) throws {
        let descriptor = open(path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, mode)
        guard descriptor >= 0 else {
            throw HostRefusal(
                "cannot create the exclusive fixture record \(path): errno \(errno)"
            )
        }
        defer { close(descriptor) }
        try writeAll(data, to: descriptor, path: path)
        guard fsync(descriptor) == 0 else {
            throw HostFailure("cannot flush the exclusive fixture record \(path)")
        }
    }

    /// Replace a broker-owned summary: unlink (or absent) then exclusive create.
    static func replaceExclusive(_ data: Data, at path: String, mode: mode_t = 0o600) throws {
        if unlink(path) != 0, errno != ENOENT {
            throw HostRefusal("cannot replace the fixture record \(path): errno \(errno)")
        }
        try writeExclusive(data, to: path, mode: mode)
    }

    /// Append one bounded line. Returns false (without writing) once the file reaches `cap`.
    @discardableResult
    static func appendLine(_ line: Data, to path: String, cap: Int) throws -> Bool {
        if let existing = fileIdentity(path) {
            guard existing.uid == getuid(), existing.mode & 0o077 == 0 else {
                throw HostRefusal("the append-only fixture log is not private: \(path)")
            }
            guard let current = try? Data(contentsOf: URL(fileURLWithPath: path)) else {
                throw HostRefusal("cannot read the append-only fixture log: \(path)")
            }
            if current.count + line.count > cap { return false }
        }
        let descriptor = open(path, O_WRONLY | O_CREAT | O_APPEND | O_NOFOLLOW, 0o600)
        guard descriptor >= 0 else {
            throw HostRefusal("cannot append the fixture log \(path): errno \(errno)")
        }
        defer { close(descriptor) }
        try writeAll(line, to: descriptor, path: path)
        return true
    }

    static func readBounded(_ path: String, cap: Int) throws -> Data {
        guard isRegularFile(path), !isSymlink(path) else {
            throw HostRefusal("\(path) is not a regular non-symlink fixture record")
        }
        let handle: FileHandle
        do {
            handle = try FileHandle(forReadingFrom: URL(fileURLWithPath: path))
        } catch {
            throw HostRefusal("cannot read \(path): \(error)")
        }
        defer { try? handle.close() }
        guard let data = try handle.read(upToCount: cap + 1) else { return Data() }
        guard data.count <= cap else {
            throw HostRefusal("\(path) exceeds the \(cap)-byte fixture record cap")
        }
        return data
    }

    private static func writeAll(_ data: Data, to descriptor: Int32, path: String) throws {
        var offset = 0
        while offset < data.count {
            let written = data.withUnsafeBytes { bytes -> Int in
                guard let base = bytes.baseAddress else { return 0 }
                return Darwin.write(descriptor, base.advanced(by: offset), data.count - offset)
            }
            guard written > 0 else {
                throw HostFailure("cannot write \(path): errno \(errno)")
            }
            offset += written
        }
    }
}

// MARK: - Broker mailbox (test-only process boundary)

/// The bounded private mailbox inside the owned fixture root. The staged app (inside its outer
/// seatbelt) can only write requests here; the broker (outside that seatbelt) is the only process
/// that launches sandboxed children. Nothing here is a general execution endpoint: the broker
/// accepts four named operations and reuses the same validated runner as the headless host.
struct M14GMailbox: Sendable {
    let directory: String
    let requests: String
    let responses: String
    let rejected: String
    let tokenPath: String
    let token: String
    let readyPath: String
    let stopPath: String
    let receiptsPath: String
    let refusalsPath: String
    let clientReceiptsPath: String
    let clientRefusalsPath: String
    let runID: String

    static let tokenKind = "agent-lens-m14-broker-token"
    static let requestKind = "agent-lens-m14-broker-request"
    static let responseKind = "agent-lens-m14-broker-response"
    static let readyKind = "agent-lens-m14-broker-ready"

    var requestPattern: String { "^[0-9]{6}-[0-9a-f]{32}\\.json$" }

    static func prepare(
        root: M14GOwnedRoot,
        hostDirectory: String,
        sessionID: String,
        runID: String
    ) throws -> M14GMailbox {
        let directory = try root.admitDirectory(
            hostDirectory + "/mailbox", purpose: "broker mailbox"
        )
        let requests = try root.admitDirectory(
            directory + "/requests", purpose: "broker request mailbox"
        )
        let responses = try root.admitDirectory(
            directory + "/responses", purpose: "broker response mailbox"
        )
        let rejected = try root.admitDirectory(
            directory + "/rejected", purpose: "broker rejected mailbox"
        )
        let native = try root.admitDirectory(
            hostDirectory + "/native", purpose: "broker evidence directory"
        )
        let tokenPath = try root.admit(directory + "/token.json", purpose: "broker token")
        var generator = SystemRandomNumberGenerator()
        let token = (0..<32).map { _ in String(format: "%02x", UInt8.random(in: 0...255, using: &generator)) }
            .joined()
        let tokenDocument: [String: Any] = [
            "schema_version": 1,
            "kind": tokenKind,
            "root": root.path,
            "session_id": sessionID,
            "run_id": runID,
            "token": token,
        ]
        let tokenData = try JSONSerialization.data(
            withJSONObject: tokenDocument, options: [.sortedKeys]
        )
        guard isWithin(tokenPath, root.path) else {
            throw HostRefusal("the broker token escaped the owned root")
        }
        try M14GFile.writeExclusive(tokenData, to: tokenPath, mode: 0o600)
        return M14GMailbox(
            directory: directory,
            requests: requests,
            responses: responses,
            rejected: rejected,
            tokenPath: tokenPath,
            token: token,
            readyPath: directory + "/ready.json",
            stopPath: directory + "/broker-stop",
            receiptsPath: native + "/broker-receipts.jsonl",
            refusalsPath: native + "/broker-refusals.jsonl",
            clientReceiptsPath: native + "/client-receipts.jsonl",
            clientRefusalsPath: native + "/client-refusals.jsonl",
            runID: runID
        )
    }

    /// Re-verify the mailbox from its recorded token document. Used by the broker at start and by
    /// the staged app before its first request; a missing/replaced token or a mailbox that moved
    /// off the owned root is refused.
    func verify(root: M14GOwnedRoot, sessionID: String) throws {
        for (label, target) in [
            ("mailbox", directory), ("requests", requests), ("responses", responses),
            ("rejected", rejected),
        ] {
            guard isWithin(target, root.path), physicalPath(target) == target,
                  isDirectory(target), !isSymlink(target),
                  let identity = directoryIdentity(target), identity.uid == getuid(),
                  identity.mode & 0o777 == 0o700
            else {
                throw HostRefusal("the broker \(label) is not an owned private directory")
            }
        }
        for (label, target) in [
            ("receipts", receiptsPath), ("refusals", refusalsPath),
            ("client receipts", clientReceiptsPath), ("client refusals", clientRefusalsPath),
        ] where isWithin(target, root.path) == false {
            throw HostRefusal("the broker \(label) log is outside the owned root: \(target)")
        }
        let document = try JSONObject.load(path: tokenPath)
        guard try document.string("kind") == Self.tokenKind,
              try document.int("schema_version") == 1,
              try document.string("root") == root.path,
              try document.string("session_id") == sessionID,
              try document.string("token") == token
        else {
            throw HostRefusal("the broker token record does not bind this session and root")
        }
        guard let identity = fileIdentity(tokenPath), identity.uid == getuid(),
              identity.mode & 0o077 == 0
        else { throw HostRefusal("the broker token record is not a private file") }
    }
}

/// The only process seam this host exposes. It accepts exactly:
///
///   * the staged pinned `uv` with `["tool", "dir"]` / `["tool", "dir", "--bin"]`, the exact
///     Core query environment and the Core 5 s timeout, run under the recorded offline profile;
///   * `/usr/bin/curl` with the exact production PyPI Simple argv and fixed production
///     environment, whose *transport* (proxy + scratch CA) is redirected here and run under the
///     recorded network profile;
///   * nothing else. A mutation argv is recorded and refused; no other executable is launched.
final class M14GGuardedRunner: UpdateCommandRunner, OperationCommandRunner, @unchecked Sendable {
    static let uvQueryArguments: [[String]] = [["tool", "dir"], ["tool", "dir", "--bin"]]
    static let pypiEnvironment: [String: String] = [
        "PATH": "/usr/bin:/bin",
        "HOME": "/var/empty",
        "LC_ALL": "C",
        "TZ": "UTC",
    ]

    let paths: M14GFixturePaths
    let root: M14GOwnedRoot
    private let lock = NSLock()
    private var records: [M14GRunRecord] = []
    private var refusals: [[String: Any]] = []
    private var operationAttempts: [[String: Any]] = []
    private var queryCount = 0
    private var spawnCount = 0
    private var transportCount = 0
    private var curlSHA = ""

    /// The verified base interpreter realpath the frozen upgrade vector names. Empty in the
    /// read-only pre-F host, so a mutation is structurally refused there.
    let baseInterpreter: String

    /// Every (tool dir, bin dir) pair an injected uv root query may name. The main fixture layout
    /// and each seeded provenance layout are approved; no personal or unlisted root is.
    var approvedScopes: [(toolDir: String, binDir: String)] = []

    init(paths: M14GFixturePaths, root: M14GOwnedRoot, baseInterpreter: String = "") throws {
        guard root.path == paths.root else {
            throw HostRefusal("the runner root is not the owned fixture root")
        }
        self.baseInterpreter = baseInterpreter
        self.approvedScopes = [(paths.toolsRoot, paths.binRoot)]
        try root.revalidate(purpose: "runner start")
        self.paths = paths
        self.root = root
        if let digest = sha256Hex("/usr/bin/curl") { self.curlSHA = digest }
    }

    // MARK: Observations

    var spawns: Int { lock.lock(); defer { lock.unlock() }; return spawnCount }
    var operations: Int { lock.lock(); defer { lock.unlock() }; return operationAttempts.count }
    var launches: [[String: Any]] { lock.lock(); defer { lock.unlock() }; return records.map(\.json) }
    var refused: [[String: Any]] { lock.lock(); defer { lock.unlock() }; return refusals }
    var attempts: [[String: Any]] { lock.lock(); defer { lock.unlock() }; return operationAttempts }

    private func record(_ record: M14GRunRecord) {
        lock.lock(); records.append(record); lock.unlock()
    }

    private func bumpQuery() {
        lock.lock(); queryCount += 1; lock.unlock()
    }

    private func bumpTransport() {
        lock.lock(); transportCount += 1; lock.unlock()
    }

    private func bumpSpawn() {
        lock.lock(); spawnCount += 1; lock.unlock()
    }

    private func recordOperationAttempt(_ entry: [String: Any]) {
        lock.lock(); operationAttempts.append(entry); lock.unlock()
    }

    private func refuse(_ kind: String, _ reason: String, _ detail: [String: Any]) {
        var entry = detail
        entry["kind"] = kind
        entry["reason"] = reason
        lock.lock(); refusals.append(entry); lock.unlock()
    }

    // MARK: UpdateCommandRunner (read-only)

    func run(
        executablePath: String,
        arguments: [String],
        environment: [String: String],
        timeout: TimeInterval
    ) async -> CommandOutcome {
        if samePath(executablePath, paths.uvPath) {
            return await runUVQuery(arguments: arguments, environment: environment, timeout: timeout)
        }
        if executablePath == "/usr/bin/curl" {
            return await runPyPITransport(
                arguments: arguments, environment: environment, timeout: timeout
            )
        }
        refuse(
            "update-runner",
            "executable is neither the pinned staged uv nor the production PyPI curl",
            ["executable": executablePath, "arguments": arguments]
        )
        return .failure(.spawnFailure)
    }

    private func samePath(_ lhs: String, _ rhs: String) -> Bool {
        guard let left = physicalPath(lhs), let right = physicalPath(rhs) else { return false }
        return left == right
    }

    private func preflight(_ purpose: String, profile: M14GProfile, cwd: String) -> String? {
        do {
            try root.revalidate(purpose: "\(purpose) spawn")
        } catch {
            return "\(error)"
        }
        guard let cwdPhysical = physicalPath(cwd), cwdPhysical == cwd, isWithin(cwd, paths.root)
        else { return "the launch cwd is not a physical directory inside the owned root" }
        guard isRegularFile(profile.path), !isSymlink(profile.path),
              physicalPath(profile.path) == profile.path,
              sha256Hex(profile.path) == profile.sha256
        else { return "the recorded seatbelt profile is not the live regular file" }
        guard isRegularFile(paths.uvPath), !isSymlink(paths.uvPath),
              physicalPath(paths.uvPath) == paths.uvPath,
              sha256Hex(paths.uvPath) == paths.uvSHA256
        else { return "the staged pinned uv is not the verified regular file" }
        return nil
    }

    private func runUVQuery(
        arguments: [String], environment: [String: String], timeout: TimeInterval
    ) async -> CommandOutcome {
        guard Self.uvQueryArguments.contains(arguments) else {
            refuse(
                "uv-query", "argv is not a supported read-only uv root query",
                ["argv": arguments]
            )
            return .failure(.spawnFailure)
        }
        var expected = fixtureRawEnvironment()
        expected["UV_NO_CACHE"] = "1"
        expected["UV_NO_PROGRESS"] = "1"
        expected["UV_OFFLINE"] = "1"
        // A seeded provenance layout binds its own approved (tool dir, bin dir) pair and its own
        // composed PATH. Every PATH component must still be the owned tree or a system directory.
        if let toolDir = environment["UV_TOOL_DIR"], let binDir = environment["UV_TOOL_BIN_DIR"],
           let path = environment["PATH"],
           approvedScopes.contains(where: {
               sameFile($0.toolDir, toolDir) && sameFile($0.binDir, binDir)
           }),
           path.split(separator: ":").allSatisfy({
               isWithinResolved(String($0), paths.root)
                   || String($0) == "/usr/bin" || String($0) == "/bin"
           })
        {
            expected["UV_TOOL_DIR"] = toolDir
            expected["UV_TOOL_BIN_DIR"] = binDir
            expected["PATH"] = path
        }
        guard environment == expected else {
            refuse(
                "uv-query", "environment is not the exact approved Core root-query environment",
                ["environment": environment, "expectedKeys": expected.keys.sorted()]
            )
            return .failure(.spawnFailure)
        }
        guard timeout == 5.0 else {
            refuse("uv-query", "timeout is not the Core 5 s root-query budget", ["timeout": timeout])
            return .failure(.spawnFailure)
        }
        guard let refusal = preflight("uv-query", profile: paths.offlineProfile, cwd: paths.home) else {
            let outcome = await launch(
                purpose: "uv \(arguments.joined(separator: " "))",
                kind: "uv-query",
                executable: paths.uvPath,
                arguments: arguments,
                environment: environment,
                cwd: paths.home,
                profile: paths.offlineProfile,
                timeout: timeout
            )
            if outcome.ok {
                bumpQuery()
                return .success(outcome.stdout)
            }
            return .failure(outcome.timedOut ? .timedOut : .nonzeroExit)
        }
        refuse("uv-query", refusal, ["argv": arguments])
        return .failure(.spawnFailure)
    }

    private func runPyPITransport(
        arguments: [String], environment: [String: String], timeout: TimeInterval
    ) async -> CommandOutcome {
        guard environment == Self.pypiEnvironment else {
            refuse(
                "pypi-query", "environment is not the exact production PyPI query environment",
                ["environment": environment]
            )
            return .failure(.spawnFailure)
        }
        guard timeout == 8.0 else {
            refuse("pypi-query", "timeout is not the production 8 s budget", ["timeout": timeout])
            return .failure(.spawnFailure)
        }
        guard let project = Self.productionPyPIProject(arguments: arguments) else {
            refuse(
                "pypi-query", "argv is not the exact production PyPI Simple query",
                ["argv": arguments]
            )
            return .failure(.spawnFailure)
        }
        guard let refusal = preflight("pypi-query", profile: paths.networkProfile, cwd: paths.home)
        else {
            guard let port = URLComponents(string: paths.proxyURL)?.port, port == paths.proxyPort,
                  URLComponents(string: paths.proxyURL)?.host == "127.0.0.1"
            else {
                refuse("pypi-query", "the approved endpoint is not the loopback fixture proxy", [:])
                return .failure(.spawnFailure)
            }
            guard isRegularFile(paths.caCertificate), !isSymlink(paths.caCertificate),
                  sha256Hex(paths.caCertificate) == paths.caSHA256
            else {
                refuse("pypi-query", "the scratch CA is not the recorded regular file", [:])
                return .failure(.spawnFailure)
            }
            var transportEnvironment = Self.pypiEnvironment
            transportEnvironment["SSL_CERT_FILE"] = paths.caCertificate
            let transportArguments = [
                "-q", "--noproxy", "", "--proxy", paths.proxyURL,
                "--cacert", paths.caCertificate, "--proto", "=https",
                "--silent", "--show-error", "--max-time", "15", "--connect-timeout", "10",
                "--globoff",
                "-H", "Accept: \(PyPIUpdateProbe.simpleMediaType)",
                "-H", "Accept-Encoding: identity",
                "-w", PyPIUpdateProbe.trailerTemplate,
                "https://pypi.org/simple/\(project)/",
            ]
            let outcome = await launch(
                purpose: "contained PyPI Simple transport for \(project)",
                kind: "pypi-transport",
                executable: "/usr/bin/curl",
                arguments: transportArguments,
                environment: transportEnvironment,
                cwd: paths.home,
                profile: paths.networkProfile,
                timeout: 20
            )
            guard outcome.ok else {
                return .failure(outcome.timedOut ? .timedOut : .nonzeroExit)
            }
            bumpTransport()
            return .success(outcome.stdout)
        }
        refuse("pypi-query", refusal, ["project": project])
        return .failure(.spawnFailure)
    }

    /// The exact production PyPI Simple query for one project, reused by the stage-only freshness
    /// proof. It is the same literal argv the product issues; nothing here is a private seam.
    func runPyPITransportProbe(project: String) async -> CommandOutcome {
        let arguments = [
            "-q", "--noproxy", "*", "--proto", "=https", "--silent", "--show-error",
            "--max-time", "8", "--connect-timeout", "8", "--globoff",
            "-H", "Accept: \(PyPIUpdateProbe.simpleMediaType)",
            "-H", "Accept-Encoding: identity",
            "-w", PyPIUpdateProbe.trailerTemplate,
            "https://pypi.org/simple/\(project)/",
        ]
        return await runPyPITransport(
            arguments: arguments, environment: Self.pypiEnvironment, timeout: 8.0
        )
    }

    /// The literal production PyPI argv, token for token. Returns the requested normalized project
    /// only when the whole template matches; the URL must be the exact public Simple endpoint.
    static func productionPyPIProject(arguments: [String]) -> String? {
        let prefix = [
            "-q", "--noproxy", "*", "--proto", "=https", "--silent", "--show-error",
            "--max-time", "8", "--connect-timeout", "8", "--globoff",
            "-H", "Accept: \(PyPIUpdateProbe.simpleMediaType)",
            "-H", "Accept-Encoding: identity",
            "-w", PyPIUpdateProbe.trailerTemplate,
        ]
        guard arguments.count == prefix.count + 1,
              Array(arguments.prefix(prefix.count)) == prefix
        else { return nil }
        let url = arguments[prefix.count]
        let base = "https://pypi.org/simple/"
        guard url.hasPrefix(base), url.hasSuffix("/") else { return nil }
        let project = String(url.dropFirst(base.count).dropLast())
        guard !project.isEmpty, !project.contains("/"), project == project.lowercased() else {
            return nil
        }
        return project
    }

    func fixtureRawEnvironment() -> [String: String] {
        Self.fixtureRawEnvironment(paths: paths)
    }

    static func fixtureRawEnvironment(paths: M14GFixturePaths) -> [String: String] {
        [
            "HOME": paths.home,
            "TMPDIR": paths.tmp,
            "PATH": paths.fixturePATH,
            // The two absolute uv root selectors are the only UV_* keys the accepted context
            // allows; they bind every query and the (never-launched) mutation to scratch roots.
            "UV_TOOL_DIR": paths.toolsRoot,
            "UV_TOOL_BIN_DIR": paths.binRoot,
            "LC_ALL": "C",
            "TZ": "UTC",
        ]
    }

    var fixturePATH: String { paths.fixturePATH }

    // MARK: OperationCommandRunner (the integrated mutation seam)

    enum MutationKind: Equatable {
        case upgrade(package: String)
        case uninstall(package: String)
    }

    /// The exact Core mutation environment for one confirmed launch. Every key is fixed, and the
    /// only values are the fresh scratch operation root plus the two verified canonical uv roots.
    func expectedCoreMutationEnvironment(cwd: String, offline: Bool) -> [String: String] {
        Self.expectedCoreMutationEnvironment(paths: paths, cwd: cwd, offline: offline)
    }

    /// The static form is shared with the broker client so both sides agree on the exact vector.
    static func expectedCoreMutationEnvironment(
        paths: M14GFixturePaths, cwd: String, offline: Bool
    ) -> [String: String] {
        var values: [String: String] = [
            "HOME": cwd,
            "TMPDIR": cwd,
            "PATH": "/usr/bin:/bin",
            "LC_ALL": "C",
            "UV_TOOL_DIR": resolvedSpelling(paths.toolsRoot),
            "UV_TOOL_BIN_DIR": resolvedSpelling(paths.binRoot),
            "UV_NO_CACHE": "1",
            "UV_NO_CONFIG": "1",
            "UV_NO_PROGRESS": "1",
            "UV_PYTHON_DOWNLOADS": "never",
        ]
        if offline { values["UV_OFFLINE"] = "1" }
        return values
    }

    /// Recognises exactly the frozen D/R7 vectors. Anything else (install, `--all`, a second
    /// package, another interpreter, another verb) is not a mutation this host will launch.
    func mutationKind(_ arguments: [String]) -> MutationKind? {
        Self.mutationKind(arguments, baseInterpreter: baseInterpreter)
    }

    static func mutationKind(_ arguments: [String], baseInterpreter: String) -> MutationKind? {
        if arguments.count == 8,
           Array(arguments.prefix(5)) == [
               "tool", "upgrade", "--no-config", "--no-progress", "--no-python-downloads",
           ],
           arguments[5] == "--python",
           !baseInterpreter.isEmpty,
           arguments[6] == baseInterpreter,
           !arguments[7].isEmpty,
           !arguments[7].hasPrefix("-")
        {
            return .upgrade(package: arguments[7])
        }
        if arguments.count == 4,
           Array(arguments.prefix(3)) == ["tool", "uninstall", "--no-progress"],
           !arguments[3].isEmpty,
           !arguments[3].hasPrefix("-")
        {
            return .uninstall(package: arguments[3])
        }
        return nil
    }

    /// Integrated-G mutation execution. The literal Core argv/environment/cwd/timeout is checked
    /// first, then the launch runs under the distinct profile for its kind (loopback-only network
    /// for Upgrade, no-network for Uninstall). The scratch CA and CONNECT endpoint are added here,
    /// at the injected transport boundary only; Core's captured environment never carries them.
    func run(
        executablePath: String,
        arguments: [String],
        environment: [String: String],
        currentDirectory: String,
        timeout: TimeInterval
    ) async -> OperationCommandResult {
        var entry: [String: Any] = [
            "executable": executablePath,
            "argv": arguments,
            "coreEnvironment": environment,
            "currentDirectory": currentDirectory,
            "timeout": timeout,
            "recognised": samePath(executablePath, paths.uvPath),
            "launched": false,
        ]
        func refuseAttempt(_ reason: String) -> OperationCommandResult {
            entry["reason"] = reason
            recordOperationAttempt(entry)
            return OperationCommandResult(
                stdout: Data(), stderr: Data(), stdoutTruncated: false, stderrTruncated: false,
                exitStatus: nil, processStarted: false, timedOut: false, cancelled: false,
                cleanupWarning: false
            )
        }
        guard samePath(executablePath, paths.uvPath) else {
            return refuseAttempt("mutation executable is not the pinned staged uv")
        }
        guard isWithin(currentDirectory, paths.root),
              physicalPath(currentDirectory) == currentDirectory,
              isDirectory(currentDirectory)
        else {
            return refuseAttempt("mutation cwd is not a physical directory inside the owned root")
        }
        guard let kind = mutationKind(arguments) else {
            return refuseAttempt("argv is not one exact frozen uv mutation vector")
        }
        let offline: Bool
        let profile: M14GProfile
        let expectedTimeout: TimeInterval
        switch kind {
        case .upgrade(let package):
            guard package == "aider-chat" || package == "hermes-agent" else {
                return refuseAttempt("upgrade package is not a bound fixture tool")
            }
            offline = false
            profile = paths.networkProfile
            expectedTimeout = 180
        case .uninstall(let package):
            guard package == "aider-chat" || package == "hermes-agent" else {
                return refuseAttempt("uninstall package is not a bound fixture tool")
            }
            offline = true
            profile = paths.offlineProfile
            expectedTimeout = 60
        }
        guard timeout == expectedTimeout else {
            return refuseAttempt("timeout is not the frozen Core mutation budget")
        }
        let expectedEnvironment = expectedCoreMutationEnvironment(
            cwd: currentDirectory, offline: offline
        )
        guard environment == expectedEnvironment else {
            return refuseAttempt("environment is not the exact Core mutation environment")
        }
        guard let refusal = preflight("uv-mutation", profile: profile, cwd: currentDirectory) else {
            var transportEnvironment = environment
            if !offline {
                transportEnvironment["HTTPS_PROXY"] = paths.proxyURL
                transportEnvironment["HTTP_PROXY"] = paths.proxyURL
                transportEnvironment["SSL_CERT_FILE"] = paths.caCertificate
            }
            entry["boundaryTransport"] = [
                "profile": profile.path,
                "profileSHA256": profile.sha256,
                "proxyURL": offline ? (NSNull() as Any) : (paths.proxyURL as Any),
                "caSHA256": offline ? (NSNull() as Any) : (paths.caSHA256 as Any),
            ]
            entry["environment"] = transportEnvironment
            entry["launched"] = true
            let outcome = await launch(
                purpose: "confirmed uv mutation: \(arguments.joined(separator: " "))",
                kind: "uv-mutation",
                executable: paths.uvPath,
                arguments: arguments,
                environment: transportEnvironment,
                cwd: currentDirectory,
                profile: profile,
                timeout: timeout
            )
            entry["exitStatus"] = jsonInt(outcome.exitStatus)
            entry["timedOut"] = outcome.timedOut
            entry["stdout"] = String(decoding: outcome.stdout.prefix(4096), as: UTF8.self)
            entry["stderr"] = String(decoding: outcome.stderr.prefix(4096), as: UTF8.self)
            recordOperationAttempt(entry)
            return OperationCommandResult(
                stdout: outcome.stdout,
                stderr: outcome.stderr,
                stdoutTruncated: outcome.stdoutTruncated,
                stderrTruncated: outcome.stderrTruncated,
                exitStatus: outcome.timedOut ? nil : outcome.exitStatus,
                processStarted: true,
                timedOut: outcome.timedOut,
                cancelled: false,
                cleanupWarning: false
            )
        }
        return refuseAttempt("mutation preflight refused: \(refusal)")
    }

    // MARK: Guarded diagnostic version query

    /// The injected `ToolDetector.versionQuery`. Runs the exact declared argv under the recorded
    /// offline seatbelt profile from the owned fixture cwd, with the captured fixture environment
    /// and the Core version-query budget, then parses the declared stream/line. Diagnostic version
    /// processes are therefore contained exactly like the uv/curl seams.
    func guardedVersionQuery(
        executablePath: String,
        environment: ShellEnvironment,
        timeout: TimeInterval,
        specification: VersionQuerySpecification
    ) -> String? {
        guard let refusal = preflight("version-query", profile: paths.offlineProfile, cwd: paths.home)
        else {
            bumpSpawn()
            let outcome = M14GSpawn.blocking(
                M14GSpawnInputs(
                    profilePath: paths.offlineProfile.path,
                    executablePath: executablePath,
                    arguments: specification.arguments,
                    environment: environment.raw,
                    currentDirectory: paths.home,
                    timeout: timeout,
                    stdoutCap: 64 << 10,
                    stderrCap: 64 << 10
                )
            )
            record(
                M14GRunRecord(
                    purpose: "diagnostic version query for \(executablePath)",
                    kind: "version-query",
                    sandboxedArgv: outcome.sandboxedArgv,
                    environment: environment.raw,
                    currentDirectory: paths.home,
                    profilePath: paths.offlineProfile.path,
                    profileSHA256: paths.offlineProfile.sha256,
                    exitStatus: outcome.exitStatus,
                    timedOut: outcome.timedOut,
                    elapsed: outcome.elapsed,
                    stdoutTruncated: outcome.stdoutTruncated,
                    stderrTruncated: outcome.stderrTruncated,
                    stdoutPreview: String(decoding: outcome.stdout.prefix(4096), as: UTF8.self),
                    stderrPreview: String(decoding: outcome.stderr.prefix(2048), as: UTF8.self),
                    processIdentifier: outcome.processIdentifier
                )
            )
            guard !outcome.timedOut, !outcome.stdoutTruncated, !outcome.stderrTruncated,
                  outcome.exitStatus == 0
            else { return nil }
            return Self.versionToken(
                stdout: outcome.stdout, stderr: outcome.stderr, exitStatus: outcome.exitStatus,
                timedOut: outcome.timedOut, stderrTruncated: outcome.stderrTruncated,
                specification: specification
            )
        }
        refuse("version-query", refusal, ["executable": executablePath])
        return nil
    }

    /// The accepted version-query parse, shared by the in-process runner and the broker client so a
    /// delegated answer is interpreted by exactly the same code as a direct one.
    static func versionToken(
        stdout: Data,
        stderr: Data,
        exitStatus: Int32?,
        timedOut: Bool,
        stderrTruncated: Bool,
        specification: VersionQuerySpecification
    ) -> String? {
        guard !timedOut, !stderrTruncated, exitStatus == 0 else { return nil }
        let data = specification.stream == .stdout ? stdout : stderr
        guard let text = String(data: data, encoding: .utf8) else { return nil }
        let line: String
        switch specification.line {
        case .first:
            line = String(text.prefix(while: { $0 != "\n" }))
        case .firstNonempty:
            guard let found = text.split(separator: "\n").first(where: {
                !$0.trimmingCharacters(in: .whitespaces).isEmpty
            }) else { return nil }
            line = String(found)
        }
        return ToolDetector.extractVersionToken(from: line)
    }

    // MARK: Launch

    private func launch(
        purpose: String,
        kind: String,
        executable: String,
        arguments: [String],
        environment: [String: String],
        cwd: String,
        profile: M14GProfile,
        timeout: TimeInterval
    ) async -> M14GSpawnOutcome {
        if executable == "/usr/bin/curl", !curlSHA.isEmpty {
            // The OS tool is not pinned, but a swap between launches is still refused.
            guard let digest = sha256Hex("/usr/bin/curl"), digest == curlSHA else {
                refuse(kind, "/usr/bin/curl changed between launches", ["purpose": purpose])
                return M14GSpawnOutcome(
                    exitStatus: nil, timedOut: false, stdout: Data(), stderr: Data(),
                    stdoutTruncated: false, stderrTruncated: false, elapsed: 0,
                    launchError: "/usr/bin/curl changed", sandboxedArgv: [],
                    processIdentifier: nil
                )
            }
        }
        bumpSpawn()
        let outcome = await M14GSpawn.run(
            M14GSpawnInputs(
                profilePath: profile.path,
                executablePath: executable,
                arguments: arguments,
                environment: environment,
                currentDirectory: cwd,
                timeout: timeout,
                stdoutCap: 1 << 20,
                stderrCap: 1 << 20
            )
        )
        record(
            M14GRunRecord(
                purpose: purpose,
                kind: kind,
                sandboxedArgv: outcome.sandboxedArgv,
                environment: environment,
                currentDirectory: cwd,
                profilePath: profile.path,
                profileSHA256: profile.sha256,
                exitStatus: outcome.exitStatus,
                timedOut: outcome.timedOut,
                elapsed: outcome.elapsed,
                stdoutTruncated: outcome.stdoutTruncated,
                stderrTruncated: outcome.stderrTruncated,
                stdoutPreview: String(decoding: outcome.stdout.prefix(8192), as: UTF8.self),
                stderrPreview: String(decoding: outcome.stderr.prefix(4096), as: UTF8.self),
                processIdentifier: outcome.processIdentifier
            )
        )
        return outcome
    }

    var transportCountSnapshot: Int { lock.lock(); defer { lock.unlock() }; return transportCount }
    var queryCountSnapshot: Int { lock.lock(); defer { lock.unlock() }; return queryCount }
}

// MARK: - Fixture service (shared by the headless host and the staged app)

/// The two product process seams this fixture can supply. The headless host and the broker supply
/// `M14GGuardedRunner` (which spawns children under the recorded profiles); the staged app supplies
/// `M14GBrokerClient` (which can only exchange mailbox requests with the broker). The product sees
/// the same two protocols either way.
protocol M14GCommandSeam: UpdateCommandRunner, OperationCommandRunner {}

extension M14GGuardedRunner: M14GCommandSeam {}

struct M14GFixtureBundle {
    let service: InventoryService
    let runner: M14GGuardedRunner
    let definitions: [DetectorDefinition]
}

/// A service over an injected seam, for the staged app where no code path may spawn.
struct M14GStagedBundle {
    let service: InventoryService
    let definitions: [DetectorDefinition]
}

enum M14GFixtureService {
    /// The two explicitly declared test grants per selected ID. This is a fixture grant for this
    /// host only; the shipped catalogue keeps its accepted grants untouched and no product code
    /// reads this value.
    static let grantedOperations: [AcceptedOperation] = [.uvToolUpdate, .uvToolUninstall]

    /// Loads and cross-verifies the staged service contract. The config file is caller-supplied, so
    /// nothing here is trusted by itself: the owned-root record, the fixture interface (re-read and
    /// digest-checked), the frozen `uv` pin and the recomputed seatbelt profile texts are all
    /// re-derived before a single path is admitted.
    static func loadConfig(path: String) throws -> M14GServiceConfig {
        guard path.hasPrefix("/"), isLexicallyNormalized(path),
              isRegularFile(path), !isSymlink(path), physicalPath(path) == path
        else {
            throw HostRefusal("the service config must be a physical regular file: \(path)")
        }
        let document = try JSONObject.load(path: path)
        guard try document.int("schema_version") == 1 else {
            throw HostRefusal("\(path).schema_version is not 1")
        }
        guard try document.string("kind") == "agent-lens-m14-python-service-config" else {
            throw HostRefusal("\(path).kind is not the fixture service config")
        }
        let network = try document.object("network_profile")
        let offline = try document.object("offline_profile")
        let root = try document.string("root")
        guard root.hasPrefix("/"), physicalPath(root) == root, isDirectory(root) else {
            throw HostRefusal("the service root is not a physical directory")
        }
        guard isWithin(path, root) else {
            throw HostRefusal("the service config is outside the root it names: \(path)")
        }
        let ownedRoot = try M14GOwnedRoot.load(root, purpose: "service config")
        let proxyPort = try document.int("proxy_port")
        guard (1...65535).contains(proxyPort) else {
            throw HostRefusal("\(path).proxy_port is not a loopback port")
        }
        let paths = M14GFixturePaths(
            root: root,
            home: try document.string("home"),
            tmp: try document.string("tmp"),
            binRoot: try document.string("bin_root"),
            toolsRoot: try document.string("tools_root"),
            uvDirectory: try document.string("uv_directory"),
            uvPath: try document.string("uv"),
            uvSHA256: try document.string("uv_sha256"),
            registryPath: try document.string("registry"),
            cachePath: try document.string("cache"),
            operationBase: try document.string("operation_base"),
            currentDirectory: try document.string("current_directory"),
            networkProfile: M14GProfile(
                path: try network.string("path"), sha256: try network.string("sha256")
            ),
            offlineProfile: M14GProfile(
                path: try offline.string("path"), sha256: try offline.string("sha256")
            ),
            proxyURL: try document.string("proxy_url"),
            proxyPort: proxyPort,
            caCertificate: try document.string("ca_certificate"),
            caSHA256: try document.string("ca_sha256"),
            baseInterpreter: try document.object("base_python").string("realpath")
        )
        try validate(paths, root: ownedRoot)

        // ---- interface cross-check -----------------------------------------------------
        let interfacePath = try document.string("interface")
        let interfaceSHA256 = try document.string("interface_sha256")
        _ = try ownedRoot.admitExisting(interfacePath, purpose: "fixture interface")
        guard sha256Hex(interfacePath) == interfaceSHA256 else {
            throw HostRefusal("the fixture interface no longer matches the service config")
        }
        let facts = try M14GInterfaceFacts.load(path: interfacePath)
        guard facts.mode == "integrated", facts.root == root else {
            throw HostRefusal("the staged app requires a fresh integrated fixture session")
        }
        let base = try document.object("base_python")
        guard try base.string("path") == facts.basePythonPath,
              try base.string("realpath") == facts.basePythonRealpath,
              try base.string("version") == facts.basePythonVersion,
              sameFile(paths.baseInterpreter, facts.basePythonRealpath),
              isRegularFile(paths.baseInterpreter)
        else {
            throw HostRefusal("the base interpreter is not the verified fixture interpreter")
        }
        guard paths.home == facts.home, paths.tmp == facts.tmp,
              paths.binRoot == facts.binRoot, paths.toolsRoot == facts.toolsRoot,
              paths.uvDirectory == facts.uvDirectory, paths.currentDirectory == facts.home,
              sameFile(paths.uvPath, facts.uvPath), paths.uvSHA256 == facts.uvSHA256,
              paths.networkProfile == facts.networkProfile,
              paths.offlineProfile == facts.offlineProfile,
              sameFile(paths.caCertificate, facts.caCertificate), paths.caSHA256 == facts.caSHA256,
              paths.proxyURL == facts.proxyURL,
              paths.proxyURL == "http://127.0.0.1:\(proxyPort)",
              facts.loopbackOnly, facts.upstreamConnections == 0
        else {
            throw HostRefusal("the service config disagrees with the fixture interface")
        }

        // ---- session cross-check -------------------------------------------------------
        let sessionID = try document.string("session_id")
        guard sessionID.count >= 16 else {
            throw HostRefusal("the service config session id is too short")
        }
        let sessionPath = root + "/host/session.json"
        let sessionDocument = try JSONObject.load(path: sessionPath)
        guard try sessionDocument.string("session_id") == sessionID,
              try sessionDocument.int("proxy_port") == proxyPort,
              try sessionDocument.string("interface") == interfacePath
        else {
            throw HostRefusal("the service config is not bound to the live fixture session")
        }

        // ---- mailbox cross-check -------------------------------------------------------
        let mailboxDocument = try document.object("mailbox")
        let runID = try mailboxDocument.string("run_id")
        guard runID.count >= 8, runID.allSatisfy({ $0.isHexDigit }) else {
            throw HostRefusal("the broker run id is invalid")
        }
        let mailbox = M14GMailbox(
            directory: try mailboxDocument.string("directory"),
            requests: try mailboxDocument.string("requests"),
            responses: try mailboxDocument.string("responses"),
            rejected: try mailboxDocument.string("rejected"),
            tokenPath: try mailboxDocument.string("token_path"),
            token: try mailboxDocument.string("token"),
            readyPath: try mailboxDocument.string("ready"),
            stopPath: try mailboxDocument.string("stop"),
            receiptsPath: try mailboxDocument.string("receipts"),
            refusalsPath: try mailboxDocument.string("refusals"),
            clientReceiptsPath: try mailboxDocument.string("client_receipts"),
            clientRefusalsPath: try mailboxDocument.string("client_refusals"),
            runID: runID
        )
        try mailbox.verify(root: ownedRoot, sessionID: sessionID)
        return M14GServiceConfig(
            path: path,
            paths: paths,
            mailbox: mailbox,
            facts: facts,
            sessionID: sessionID,
            interfacePath: interfacePath,
            interfaceSHA256: interfaceSHA256
        )
    }

    /// Fail-closed preconditions shared by both entry points. Nothing here launches a process and
    /// every path is admitted physically inside the Python-owned root, never by prefix spelling.
    static func validate(_ paths: M14GFixturePaths, root: M14GOwnedRoot) throws {
        guard root.path == paths.root else {
            throw HostRefusal("the service config root is not the owned root")
        }
        try root.revalidate(purpose: "service config")
        for (label, target) in [
            ("home", paths.home), ("tmp", paths.tmp), ("bin_root", paths.binRoot),
            ("tools_root", paths.toolsRoot), ("uv_directory", paths.uvDirectory),
            ("uv", paths.uvPath), ("cache", paths.cachePath),
            ("operation_base", paths.operationBase), ("current_directory", paths.currentDirectory),
            ("network_profile", paths.networkProfile.path),
            ("offline_profile", paths.offlineProfile.path),
            ("ca_certificate", paths.caCertificate),
        ] {
            _ = try root.admitExisting(target, purpose: label)
        }
        for (label, target) in [
            ("home", paths.home), ("tmp", paths.tmp), ("bin_root", paths.binRoot),
            ("tools_root", paths.toolsRoot), ("uv_directory", paths.uvDirectory),
        ] where !isDirectory(target) {
            throw HostRefusal("the \(label) is not a directory: \(target)")
        }
        for (label, target) in [("cache", paths.cachePath), ("operation_base", paths.operationBase)] {
            guard let identity = directoryIdentity(target), identity.uid == getuid(),
                  (identity.mode & 0o777) == 0o700
            else { throw HostRefusal("the scratch \(label) root is not an owned private directory") }
        }
        // Frozen pins, not the recorded digests alone.
        try M14GTrust.verifyPinnedUV(paths.uvPath)
        guard sha256Hex(paths.uvPath) == paths.uvSHA256 else {
            throw HostRefusal("the staged uv digest is not the recorded digest")
        }
        try M14GTrust.verifyProfile(
            paths.networkProfile, root: paths.root, proxyPort: paths.proxyPort,
            networked: true, purpose: "network profile"
        )
        try M14GTrust.verifyProfile(
            paths.offlineProfile, root: paths.root, proxyPort: paths.proxyPort,
            networked: false, purpose: "offline profile"
        )
        guard isRegularFile(paths.caCertificate), !isSymlink(paths.caCertificate),
              sha256Hex(paths.caCertificate) == paths.caSHA256
        else { throw HostRefusal("the scratch CA is not the recorded file") }
        guard paths.registryPath.hasPrefix("/"), isLexicallyNormalized(paths.registryPath),
              isRegularFile(paths.registryPath), !isSymlink(paths.registryPath),
              physicalPath(paths.registryPath) == paths.registryPath
        else { throw HostRefusal("the product catalogue is not a physical regular file") }
    }

    static func environment(_ paths: M14GFixturePaths) -> ShellEnvironment {
        let entries = [paths.binRoot, paths.uvDirectory, "/usr/bin", "/bin"]
        return ShellEnvironment(
            shellPath: "/bin/sh",
            pathEntries: entries,
            pathJoined: paths.fixturePATH,
            raw: [
                "HOME": paths.home,
                "TMPDIR": paths.tmp,
                "PATH": paths.fixturePATH,
                "UV_TOOL_DIR": paths.toolsRoot,
                "UV_TOOL_BIN_DIR": paths.binRoot,
                "LC_ALL": "C",
                "TZ": "UTC",
            ],
            isDegraded: false
        )
    }

    /// Loads the product catalogue through Core's real validator and overlays exactly the two
    /// fixture grants on the two selected ids. Every other definition is left out of this test
    /// registry so the host scans only what it binds.
    static func definitions(registryPath: String) throws -> [DetectorDefinition] {
        guard registryPath.hasPrefix("/"), isRegularFile(registryPath),
              !isSymlink(registryPath), physicalPath(registryPath) == registryPath
        else {
            throw HostRefusal("the product catalogue is not a physical regular file: \(registryPath)")
        }
        let data: Data
        do {
            data = try Data(contentsOf: URL(fileURLWithPath: registryPath))
        } catch {
            throw HostFailure("cannot read the registry: \(error)")
        }
        let validated = try DetectorRegistry.validate(data: data)
        var selected: [DetectorDefinition] = []
        for id in ["aider", "hermes"] {
            guard let base = validated.first(where: { $0.id == id }) else {
                throw HostFailure("the product catalogue no longer declares \(id)")
            }
            selected.append(
                try DetectorDefinition(
                    id: base.id,
                    displayName: base.displayName,
                    executableName: base.executableName,
                    extraSearchRoots: base.extraSearchRoots,
                    fixture: base.fixture,
                    category: base.category,
                    packages: base.packages,
                    informationURL: base.informationURL,
                    uninstallInstructionsURL: base.uninstallInstructionsURL,
                    versionQuery: base.versionQuery,
                    acceptedOperations: grantedOperations
                )
            )
        }
        return selected
    }

    static func make(paths: M14GFixturePaths, root: M14GOwnedRoot) throws -> M14GFixtureBundle {
        let definitions = try definitions(registryPath: paths.registryPath)
        let environment = Self.environment(paths)
        let provider = SessionEnvironmentProvider(
            source: SessionEnvironmentSource(
                resolve: { environment },
                loginShellPath: { "/bin/sh" },
                capture: { _ in ShellEnvironmentResolver.CaptureOutcome(dump: nil, timedOut: false) },
                build: { _, _ in environment }
            )
        )
        let runner = try M14GGuardedRunner(paths: paths, root: root)
        let cacheURL = paths.updateCacheURL
        let operationBase = URL(fileURLWithPath: paths.operationBase)
        let definitionsBox = definitions
        let service = InventoryService(
            environment: provider,
            registry: { definitionsBox },
            scanner: { detector, shell, directory in
                PathDiagnosticsScanner.scan(
                    detector: detector, environment: shell, currentDirectory: directory
                )
            },
            updateRunner: runner,
            operationRunner: runner,
            operationGate: .shared,
            operationRootBaseURL: operationBase,
            updateCacheURL: cacheURL,
            npmScratchBaseURL: operationBase,
            currentDirectory: paths.currentDirectory,
            clock: { Date() }
        )
        return M14GFixtureBundle(service: service, runner: runner, definitions: definitions)
    }

    /// Integrated-G service: the same real `InventoryService` seams, with every detector version
    /// query routed through the guarded, seatbelt-confined offline launch so diagnostic version
    /// processes are contained exactly like the injected uv and curl seams.
    static func makeGuarded(
        paths: M14GFixturePaths,
        root: M14GOwnedRoot,
        baseInterpreter: String,
        versionQuery: @escaping @Sendable (
            String, ShellEnvironment, TimeInterval, VersionQuerySpecification
        ) -> String?
    ) throws -> M14GFixtureBundle {
        let runner = try M14GGuardedRunner(
            paths: paths, root: root, baseInterpreter: baseInterpreter
        )
        let definitions = try definitions(registryPath: paths.registryPath)
        let environment = Self.environment(paths)
        let service = makeService(
            paths: paths,
            definitions: definitions,
            environment: environment,
            runner: runner,
            versionQuery: versionQuery
        )
        return M14GFixtureBundle(service: service, runner: runner, definitions: definitions)
    }

    /// The staged app's service: the same real `InventoryService`, but its only process seam is the
    /// broker mailbox client. There is no executable, profile or spawn path in this bundle.
    static func makeBrokered(
        config: M14GServiceConfig,
        client: M14GBrokerClient,
        versionQuery: @escaping @Sendable (
            String, ShellEnvironment, TimeInterval, VersionQuerySpecification
        ) -> String?
    ) throws -> M14GStagedBundle {
        let definitions = try definitions(registryPath: config.paths.registryPath)
        let environment = Self.environment(config.paths)
        let service = makeService(
            paths: config.paths,
            definitions: definitions,
            environment: environment,
            runner: client,
            // Core derives `<dir>/pypi-update-metadata-v1.json` from this URL's parent, so the
            // native path names the document inside the dedicated cache directory rather than the
            // directory itself (which would place the cache beside it).
            versionQuery: versionQuery
        )
        return M14GStagedBundle(service: service, definitions: definitions)
    }

    /// One real service over an explicit fixture environment. Used for the pip/pipx and seed
    /// scopes, where the PATH (and therefore the selection) is the whole point of the probe.
    static func makeService(
        paths: M14GFixturePaths,
        definitions: [DetectorDefinition],
        environment: ShellEnvironment,
        runner: any M14GCommandSeam,
        versionQuery: @escaping @Sendable (
            String, ShellEnvironment, TimeInterval, VersionQuerySpecification
        ) -> String?
    ) -> InventoryService {
        let provider = SessionEnvironmentProvider(
            source: SessionEnvironmentSource(
                resolve: { environment },
                loginShellPath: { "/bin/sh" },
                capture: { _ in ShellEnvironmentResolver.CaptureOutcome(dump: nil, timedOut: false) },
                build: { _, _ in environment }
            )
        )
        let definitionsBox = definitions
        return InventoryService(
            environment: provider,
            registry: { definitionsBox },
            scanner: { detector, shell, directory in
                let guarded = ToolDetector(
                    displayName: detector.displayName,
                    executableName: detector.executableName,
                    extraSearchRoots: detector.extraSearchRoots,
                    versionQuerySpecification: detector.versionQuerySpecification,
                    versionQuery: versionQuery
                )
                return PathDiagnosticsScanner.scan(
                    detector: guarded, environment: shell, currentDirectory: directory
                )
            },
            updateRunner: runner,
            operationRunner: runner,
            operationGate: .shared,
            operationRootBaseURL: URL(fileURLWithPath: paths.operationBase),
            updateCacheURL: paths.updateCacheURL,
            npmScratchBaseURL: URL(fileURLWithPath: paths.operationBase),
            currentDirectory: paths.currentDirectory,
            clock: { Date() }
        )
    }

    /// A fixture environment with a chosen PATH order over the owned roots. `extraRaw` never
    /// carries a proxy, CA, UV_* or PIP_* value: the captured environment is the closed fixture
    /// environment the product sees, and transport values exist only at the runner boundary.
    static func environment(
        paths: M14GFixturePaths,
        pathEntries: [String],
        extraRaw: [String: String] = [:]
    ) -> ShellEnvironment {
        var raw: [String: String] = [
            "HOME": paths.home,
            "TMPDIR": paths.tmp,
            "PATH": pathEntries.joined(separator: ":"),
            "LC_ALL": "C",
            "TZ": "UTC",
        ]
        for (key, value) in extraRaw { raw[key] = value }
        return ShellEnvironment(
            shellPath: "/bin/sh",
            pathEntries: pathEntries,
            pathJoined: pathEntries.joined(separator: ":"),
            raw: raw,
            isDegraded: false
        )
    }
}

// MARK: - Broker wire format (test-only)

enum M14GWire {
    static func timestamp() -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: Date())
    }

    static func randomHex(_ bytes: Int) -> String {
        var generator = SystemRandomNumberGenerator()
        return (0..<bytes).map { _ in
            String(format: "%02x", UInt8.random(in: 0...255, using: &generator))
        }.joined()
    }

    static func base64(_ data: Data) -> String { data.base64EncodedString() }

    static func data(_ value: Any?) -> Data {
        guard let text = value as? String else { return Data() }
        return Data(base64Encoded: text) ?? Data()
    }

    static func jsonData(_ object: [String: Any]) throws -> Data {
        guard JSONSerialization.isValidJSONObject(object) else {
            throw HostFailure("the broker record is not JSON-serializable")
        }
        return try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    }

    /// `NNNNNN-<32 hex>.json`, the only request/response name the broker admits.
    static func split(_ name: String) -> (seq: Int, nonce: String)? {
        guard name.hasSuffix(".json") else { return nil }
        let stem = String(name.dropLast(5))
        let parts = stem.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2, parts[0].count == 6, parts[0].allSatisfy(\.isNumber),
              parts[1].count == 32, parts[1].allSatisfy(\.isHexDigit),
              let seq = Int(parts[0]), seq >= 1
        else { return nil }
        return (seq, String(parts[1]))
    }
}

// MARK: - Broker client (the staged app's only process seam)

/// Runs inside the staged app's outer seatbelt. It cannot spawn: every product command becomes a
/// bounded mailbox request to the broker, which reuses the same validated runner as the headless
/// host. Requests name one of four fixed operations; there is no executable/profile/free-form path.
final class M14GBrokerClient: M14GCommandSeam, @unchecked Sendable {
    static let requestCap = 64 << 10
    static let responseCap = 4 << 20
    static let clientLogCap = 1 << 20

    let config: M14GServiceConfig
    let root: M14GOwnedRoot

    private let lock = NSLock()
    private var sequence = 0
    private var records: [[String: Any]] = []
    private var lastResponseDocument: [String: Any]?
    private var refusalCount = 0
    /// Structural claim: this client has no process-spawning code path at all.
    let appSpawnedProcesses = 0

    init(config: M14GServiceConfig, root: M14GOwnedRoot) throws {
        guard root.path == config.paths.root else {
            throw HostRefusal("the broker client root is not the owned fixture root")
        }
        try config.mailbox.verify(root: root, sessionID: config.sessionID)
        // Fail loudly instead of timing out on every request when the broker is not armed.
        let ready = try JSONObject.load(path: config.mailbox.readyPath)
        guard (try? ready.string("session_id")) == config.sessionID,
              (try? ready.string("run_id")) == config.mailbox.runID,
              (try? ready.bool("no_general_execution")) == true,
              let pid = try? ready.int("broker_pid"), pid > 1, kill(pid_t(pid), 0) == 0
        else {
            throw HostRefusal(
                "the broker is not armed for this session; run start-broker.sh first"
            )
        }
        self.config = config
        self.root = root
    }

    var exchanges: [[String: Any]] { lock.lock(); defer { lock.unlock() }; return records }
    var refusedExchanges: Int { lock.lock(); defer { lock.unlock() }; return refusalCount }
    var lastResponse: [String: Any]? {
        lock.lock(); defer { lock.unlock() }; return lastResponseDocument
    }

    var paths: M14GFixturePaths { config.paths }
    var mailbox: M14GMailbox { config.mailbox }

    // MARK: UpdateCommandRunner (read-only queries)

    func run(
        executablePath: String,
        arguments: [String],
        environment: [String: String],
        timeout: TimeInterval
    ) async -> CommandOutcome {
        let operation: String
        if sameFile(executablePath, paths.uvPath) {
            guard M14GGuardedRunner.uvQueryArguments.contains(arguments), timeout == 5.0 else {
                recordRefusal("uv-query", "argv/timeout is not the Core root-query vector", executablePath)
                return .failure(.spawnFailure)
            }
            operation = "uv-query"
        } else if executablePath == "/usr/bin/curl" {
            guard M14GGuardedRunner.productionPyPIProject(arguments: arguments) != nil,
                  timeout == 8.0
            else {
                recordRefusal("pypi-query", "argv/timeout is not the production PyPI vector", executablePath)
                return .failure(.spawnFailure)
            }
            operation = "pypi-query"
        } else {
            recordRefusal(
                "update-runner", "executable is neither the pinned staged uv nor PyPI curl",
                executablePath
            )
            return .failure(.spawnFailure)
        }
        let payload: [String: Any] = [
            "executable": executablePath,
            "arguments": arguments,
            "environment": environment,
            "timeout": timeout,
        ]
        guard let response = await exchange(operation: operation, payload: payload) else {
            return .failure(.spawnFailure)
        }
        guard response["status"] as? String == "ok",
              response["processStarted"] as? Bool == true
        else {
            if response["timedOut"] as? Bool == true { return .failure(.timedOut) }
            return .failure(.spawnFailure)
        }
        return .success(M14GWire.data(response["stdout"]))
    }

    // MARK: OperationCommandRunner (the mutation seam)

    func run(
        executablePath: String,
        arguments: [String],
        environment: [String: String],
        currentDirectory: String,
        timeout: TimeInterval
    ) async -> OperationCommandResult {
        func refused(_ reason: String) -> OperationCommandResult {
            recordRefusal("operation", reason, executablePath)
            return OperationCommandResult(
                stdout: Data(), stderr: Data(), stdoutTruncated: false, stderrTruncated: false,
                exitStatus: nil, processStarted: false, timedOut: false, cancelled: false,
                cleanupWarning: false
            )
        }
        guard sameFile(executablePath, paths.uvPath) else {
            return refused("executable is not the pinned staged uv")
        }
        guard let kind = M14GGuardedRunner.mutationKind(
            arguments, baseInterpreter: paths.baseInterpreter
        ) else {
            return refused("argv is not one exact frozen uv mutation vector")
        }
        switch kind {
        case .upgrade(let package):
            guard package == "aider-chat" || package == "hermes-agent", timeout == 180 else {
                return refused("upgrade package/timeout is not a bound fixture mutation")
            }
        case .uninstall(let package):
            guard package == "aider-chat" || package == "hermes-agent", timeout == 60 else {
                return refused("uninstall package/timeout is not a bound fixture mutation")
            }
        }
        guard isWithin(currentDirectory, paths.root) else {
            return refused("the mutation cwd is outside the owned root")
        }
        let payload: [String: Any] = [
            "executable": executablePath,
            "arguments": arguments,
            "environment": environment,
            "current_directory": currentDirectory,
            "timeout": timeout,
        ]
        guard let response = await exchange(operation: "operation", payload: payload) else {
            return refused("the broker did not answer inside the bounded deadline")
        }
        return OperationCommandResult(
            stdout: M14GWire.data(response["stdout"]),
            stderr: M14GWire.data(response["stderr"]),
            stdoutTruncated: response["stdoutTruncated"] as? Bool ?? false,
            stderrTruncated: response["stderrTruncated"] as? Bool ?? false,
            exitStatus: (response["exitStatus"] as? Int).map { Int32($0) },
            processStarted: response["processStarted"] as? Bool ?? false,
            timedOut: response["timedOut"] as? Bool ?? false,
            cancelled: false,
            cleanupWarning: false
        )
    }

    // MARK: Injected diagnostic version query

    func guardedVersionQuery(
        executablePath: String,
        environment: ShellEnvironment,
        timeout: TimeInterval,
        specification: VersionQuerySpecification
    ) -> String? {
        // Core can hand back the `/var` alias of `/private/var`; only the resolved path is
        // authoritative, and it must still be inside the owned root.
        guard executablePath.hasPrefix("/"), isLexicallyNormalized(executablePath),
              let resolved = physicalPath(executablePath),
              isWithin(resolved, paths.root), isRegularFile(resolved)
        else {
            recordRefusal(
                "version-query",
                "executable is not a fixture path that resolves inside the owned root",
                executablePath
            )
            return nil
        }
        let payload: [String: Any] = [
            "executable": executablePath,
            "arguments": specification.arguments,
            "environment": environment.raw,
            "timeout": timeout,
            "version_specification": [
                "arguments": specification.arguments,
                "stream": specification.stream.rawValue,
                "line": specification.line.rawValue,
            ],
        ]
        guard let response = exchangeBlocking(
            operation: "version-query", payload: payload, wait: timeout + 20
        ) else { return nil }
        guard response["status"] as? String == "ok",
              response["processStarted"] as? Bool == true
        else { return nil }
        let token = M14GGuardedRunner.versionToken(
            stdout: M14GWire.data(response["stdout"]),
            stderr: M14GWire.data(response["stderr"]),
            exitStatus: (response["exitStatus"] as? Int).map { Int32($0) },
            timedOut: response["timedOut"] as? Bool ?? false,
            stderrTruncated: response["stderrTruncated"] as? Bool ?? false,
            specification: specification
        )
        // The broker parsed the same bytes with the same Core code; a disagreement means the two
        // sides are not looking at the same process output.
        let delegated = response["versionToken"] as? String
        guard token == delegated else {
            recordRefusal(
                "version-query", "the delegated version token disagrees with the returned bytes",
                executablePath
            )
            return nil
        }
        return token
    }

    // MARK: Negative probes (fixture evidence only)

    enum Probe {
        case malformedKind
        case foreignToken
        case malformedName
        /// The exact frozen upgrade vector and Core mutation environment with a doctored timeout.
        /// It bypasses this client's own pre-checks so the broker's mutation policy answers.
        case doctoredMutation
    }

    /// Sends one deliberately invalid request. Used by the boundary check to prove the broker's
    /// refusals; it never enlarges the accepted operation set.
    func probe(_ probe: Probe, wait: TimeInterval = 10) -> [String: Any] {
        switch probe {
        case .malformedKind:
            return exchangeBlocking(
                operation: "uv-query",
                payload: [
                    "executable": paths.uvPath,
                    "arguments": ["tool", "dir"],
                    "environment": [:],
                    "timeout": 5.0,
                    "kind_override": "agent-lens-m14-broker-request-forged",
                ],
                wait: wait
            ) ?? ["status": "no-response"]
        case .foreignToken:
            return exchangeBlocking(
                operation: "uv-query",
                payload: [
                    "executable": paths.uvPath,
                    "arguments": ["tool", "dir"],
                    "environment": [:],
                    "timeout": 5.0,
                    "client_token": String(repeating: "0", count: 64),
                ],
                wait: wait
            ) ?? ["status": "no-response"]
        case .doctoredMutation:
            let tool = config.facts.tools[0]
            let arguments = [
                "tool", "upgrade", "--no-config", "--no-progress", "--no-python-downloads",
                "--python", paths.baseInterpreter, tool.package,
            ]
            let environment = M14GGuardedRunner.expectedCoreMutationEnvironment(
                paths: paths, cwd: paths.operationBase, offline: false
            )
            return exchangeBlocking(
                operation: "operation",
                payload: [
                    "executable": paths.uvPath,
                    "arguments": arguments,
                    "environment": environment,
                    "current_directory": paths.operationBase,
                    "timeout": 90.0,
                ],
                wait: wait
            ) ?? ["status": "no-response"]
        case .malformedName:
            let name = "forged-\(M14GWire.randomHex(16)).json"
            let document: [String: Any] = [
                "schema_version": 1,
                "kind": M14GMailbox.requestKind,
                "session_id": config.sessionID,
                "client_token": mailbox.token,
            ]
            let target = mailbox.requests + "/" + name
            do {
                try root.revalidate(purpose: "forged request")
                try M14GFile.writeExclusive(M14GWire.jsonData(document), to: target)
            } catch {
                return ["status": "write-refused", "reason": "\(error)"]
            }
            // The broker quarantines a name it cannot answer and records it in the refusal log.
            let deadline = Date().addingTimeInterval(wait)
            while Date() < deadline {
                if let data = try? M14GFile.readBounded(mailbox.refusalsPath, cap: 256 << 10),
                   String(decoding: data, as: UTF8.self).contains(name)
                {
                    return ["status": "refused", "name": name]
                }
                usleep(50_000)
            }
            return ["status": "no-refusal", "name": name]
        }
    }

    // MARK: Exchange

    private func exchange(
        operation: String, payload: [String: Any]
    ) async -> [String: Any]? {
        let wait = (payload["timeout"] as? TimeInterval ?? 30) + 30
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(
                    returning: self.exchangeBlocking(
                        operation: operation, payload: payload, wait: wait
                    )
                )
            }
        }
    }

    /// Writes one request atomically into the mailbox, then waits (bounded) for its response.
    private func exchangeBlocking(
        operation: String, payload: [String: Any], wait: TimeInterval
    ) -> [String: Any]? {
        lock.lock()
        sequence += 1
        let seq = sequence
        lock.unlock()
        let nonce = M14GWire.randomHex(16)
        let name = String(format: "%06d", seq) + "-" + nonce + ".json"
        let issuedAt = M14GWire.timestamp()
        var document = payload
        document["schema_version"] = 1
        document["kind"] = M14GMailbox.requestKind
        document["seq"] = seq
        document["nonce"] = nonce
        document["session_id"] = config.sessionID
        document["client_token"] = mailbox.token
        document["issued_at"] = issuedAt
        document["operation"] = operation
        if let override = payload["kind_override"] as? String {
            document["kind"] = override
            document.removeValue(forKey: "kind_override")
        }
        if let foreign = payload["client_token"] as? String {
            document["client_token"] = foreign
        }
        let data: Data
        do {
            data = try M14GWire.jsonData(document)
        } catch {
            recordRefusal(operation, "the request is not JSON-serializable", payload["executable"] as? String ?? "")
            return nil
        }
        guard data.count <= Self.requestCap else {
            recordRefusal(operation, "the request exceeds the 64 KiB cap", name)
            return nil
        }
        let requestSHA = sha256Hex(data)
        let temporary = mailbox.requests + "/.tmp-" + nonce
        let final = mailbox.requests + "/" + name
        do {
            try root.revalidate(purpose: "broker request")
            try M14GFile.writeExclusive(data, to: temporary)
            guard rename(temporary, final) == 0 else {
                throw HostFailure("cannot publish the broker request: errno \(errno)")
            }
        } catch {
            _ = unlink(temporary)
            recordRefusal(operation, "cannot write the mailbox request: \(error)", name)
            return nil
        }

        let responsePath = mailbox.responses + "/" + name
        let deadline = Date().addingTimeInterval(wait)
        while Date() < deadline {
            if isRegularFile(responsePath), !isSymlink(responsePath) {
                guard let raw = try? M14GFile.readBounded(responsePath, cap: Self.responseCap),
                      let object = try? JSONSerialization.jsonObject(with: raw) as? [String: Any]
                else {
                    recordRefusal(operation, "the broker response is unreadable", name)
                    return nil
                }
                guard object["kind"] as? String == M14GMailbox.responseKind,
                      object["session_id"] as? String == config.sessionID,
                      object["seq"] as? Int == seq,
                      object["nonce"] as? String == nonce,
                      object["request_sha256"] as? String == requestSHA
                else {
                    recordRefusal(operation, "the broker response does not bind this request", name)
                    return nil
                }
                lock.lock()
                lastResponseDocument = object
                lock.unlock()
                record(
                    operation: operation, seq: seq, nonce: nonce, name: name, response: object,
                    requestSHA: requestSHA, late: false
                )
                return object
            }
            usleep(20_000)
        }
        record(
            operation: operation, seq: seq, nonce: nonce, name: name,
            response: ["status": "deadline"], requestSHA: requestSHA, late: true
        )
        recordRefusal(operation, "no broker response inside the bounded deadline", name)
        return nil
    }

    private func record(
        operation: String,
        seq: Int,
        nonce: String,
        name: String,
        response: [String: Any],
        requestSHA: String,
        late: Bool
    ) {
        var entry: [String: Any] = [
            "kind": "agent-lens-m14-broker-client-receipt",
            "operation": operation,
            "seq": seq,
            "nonce": nonce,
            "request": name,
            "requestSHA256": requestSHA,
            "status": response["status"] as? String ?? "unknown",
            "receiptID": response["receiptID"] as? String ?? NSNull(),
            "spawned": response["processStarted"] as? Bool ?? false,
            "exitStatus": response["exitStatus"] as? Int ?? NSNull(),
            "timedOut": response["timedOut"] as? Bool ?? false,
            "lateResponse": late,
            "recordedAt": M14GWire.timestamp(),
            "appPID": Int(getpid()),
        ]
        if let reason = response["reason"] as? String { entry["reason"] = reason }
        lock.lock()
        if records.count < 256 { records.append(entry) }
        lock.unlock()
        if let line = try? M14GWire.jsonData(entry) {
            _ = try? M14GFile.appendLine(line + Data("\n".utf8), to: mailbox.clientReceiptsPath, cap: Self.clientLogCap)
        }
    }

    private func recordRefusal(_ kind: String, _ reason: String, _ subject: String) {
        lock.lock(); refusalCount += 1; lock.unlock()
        let entry: [String: Any] = [
            "kind": "agent-lens-m14-broker-client-refusal",
            "operation": kind,
            "reason": reason,
            "subject": subject,
            "appPID": Int(getpid()),
            "recordedAt": M14GWire.timestamp(),
        ]
        if let line = try? M14GWire.jsonData(entry) {
            _ = try? M14GFile.appendLine(line + Data("\n".utf8), to: mailbox.clientRefusalsPath, cap: 256 << 10)
        }
    }
}


// MARK: - Broker server (outside the staged app's seatbelt)

/// The test-only command broker. It is launched as a plain process (never under `sandbox-exec`),
/// because macOS refuses a nested `sandbox-exec` inside the staged app's seatbelt
/// (`sandbox_apply: Operation not permitted`). The app exchanges four named operations over a
/// bounded private file mailbox inside the owned root; the broker reuses the same validated
/// `M14GGuardedRunner` the headless host uses, so each child still launches under the correct
/// network or offline profile. Every exchange and every actual launch is retained as a receipt for
/// independent Accessibility and manifest comparison.
enum M14GBroker {
    static let operations = ["uv-query", "pypi-query", "version-query", "operation"]
    static let receiptsCap = 8 << 20
    static let refusalsCap = 256 << 10
    static let rejectedCap = 64

    struct Request {
        let seq: Int
        let nonce: String
        let operation: String
        let executable: String
        let arguments: [String]
        let environment: [String: String]
        let currentDirectory: String?
        let timeout: TimeInterval
        let specification: VersionQuerySpecification?
    }

    static func run(
        session: M14GHostSession,
        root: M14GOwnedRoot,
        serviceConfigPath: String,
        deadline: TimeInterval
    ) async throws {
        let config = try M14GFixtureService.loadConfig(path: serviceConfigPath)
        guard config.sessionID == session.sessionID,
              config.paths.root == session.root,
              session.interfacePath == config.interfacePath,
              session.stopPath == root.path + "/host/stop",
              config.paths.proxyPort == session.proxyPort
        else {
            throw HostRefusal("the broker service config is not bound to the live fixture session")
        }
        try config.mailbox.verify(root: root, sessionID: session.sessionID)
        let facts = config.facts
        let paths = config.paths
        let mailbox = config.mailbox
        let native = (mailbox.receiptsPath as NSString).deletingLastPathComponent

        try openLogs(mailbox: mailbox, root: root, sessionID: session.sessionID)
        try arm(
            mailbox: mailbox,
            root: root,
            sessionID: session.sessionID,
            proxyPort: session.proxyPort,
            deadline: deadline
        )

        let runner = try M14GGuardedRunner(
            paths: paths, root: root, baseInterpreter: facts.basePythonRealpath
        )
        var scopes: [(toolDir: String, binDir: String)] = [(paths.toolsRoot, paths.binRoot)]
        if let integrated = try? M14GIntegratedFacts.load(path: config.interfacePath) {
            scopes += integrated.seeds.values.map {
                ((($0.environment as NSString).deletingLastPathComponent), $0.bin)
            }
        }
        runner.approvedScopes = scopes

        print(
            "BROKER_READY pid=\(getpid()) session=\(session.sessionID.prefix(8)) "
                + "run=\(mailbox.runID) mailbox=\(mailbox.directory)"
        )
        fflush(stdout)

        let started = Date()
        var answered = 0
        var ok = 0
        var refused = 0
        var timedOut = 0
        var failed = 0
        var quarantined = 0
        var stopReason = "deadline"
        while Date().timeIntervalSince(started) < deadline {
            if FileManager.default.fileExists(atPath: mailbox.stopPath) {
                stopReason = "stop-file"
                break
            }
            let names = (try? FileManager.default.contentsOfDirectory(
                atPath: mailbox.requests
            ))?.sorted() ?? []
            for name in names where !name.hasPrefix(".") {
                let responsePath = mailbox.responses + "/" + name
                if FileManager.default.fileExists(atPath: responsePath) { continue }
                guard let parsed = M14GWire.split(name) else {
                    if quarantined < rejectedCap {
                        quarantine(
                            mailbox: mailbox, name: name,
                            reason: "request name is not NNNNNN-<32 hex>.json"
                        )
                        quarantined += 1
                    }
                    continue
                }
                let outcome = await handle(
                    mailbox: mailbox, sessionID: session.sessionID,
                    runner: runner, name: name, parsed: parsed
                )
                switch outcome {
                case "ok": ok += 1; answered += 1
                case "refused": refused += 1; answered += 1
                case "timedOut": timedOut += 1; answered += 1
                case "quarantined": break
                default: failed += 1; answered += 1
                }
            }
            usleep(25_000)
        }

        let summary: [String: Any] = [
            "schema_version": 1,
            "kind": "agent-lens-m14-broker-exit",
            "session_id": session.sessionID,
            "run_id": mailbox.runID,
            "root": root.path,
            "broker_pid": Int(getpid()),
            "ended_at": M14GWire.timestamp(),
            "stop_reason": stopReason,
            "answered": answered,
            "ok": ok,
            "refused": refused,
            "timedOut": timedOut,
            "failed": failed,
            "quarantined": quarantined,
            "spawns": runner.spawns,
            "launches": runner.launches.count,
            "deadline_seconds": deadline,
        ]
        try M14GFile.replaceExclusive(
            M14GWire.jsonData(summary), at: native + "/broker-exit.json", mode: 0o600
        )
        print(
            "BROKER_STOP reason=\(stopReason) answered=\(answered) ok=\(ok) "
                + "refused=\(refused) timedOut=\(timedOut) failed=\(failed) quarantined=\(quarantined)"
        )
        fflush(stdout)
    }

    // MARK: Arm / logs

    private static func openLogs(
        mailbox: M14GMailbox, root: M14GOwnedRoot, sessionID: String
    ) throws {
        try root.revalidate(purpose: "broker start")
        let header = try M14GWire.jsonData([
            "kind": "agent-lens-m14-broker-receipts-header",
            "session_id": sessionID,
            "run_id": mailbox.runID,
            "broker_pid": Int(getpid()),
            "started_at": M14GWire.timestamp(),
        ])
        if !FileManager.default.fileExists(atPath: mailbox.receiptsPath) {
            try M14GFile.writeExclusive(
                header + Data("\n".utf8), to: mailbox.receiptsPath, mode: 0o600
            )
        } else {
            let existing = try M14GFile.readBounded(mailbox.receiptsPath, cap: 64 << 10)
            guard String(decoding: existing, as: UTF8.self).contains(sessionID) else {
                throw HostRefusal("the broker receipts log belongs to another session")
            }
        }
        if !FileManager.default.fileExists(atPath: mailbox.refusalsPath) {
            try M14GFile.writeExclusive(
                header + Data("\n".utf8), to: mailbox.refusalsPath, mode: 0o600
            )
        }
    }

    private static func arm(
        mailbox: M14GMailbox,
        root: M14GOwnedRoot,
        sessionID: String,
        proxyPort: Int,
        deadline: TimeInterval
    ) throws {
        if let existing = try? JSONObject.load(path: mailbox.readyPath),
           let pid = try? existing.int("broker_pid"), pid > 1, kill(pid_t(pid), 0) == 0
        {
            throw HostRefusal("another broker (\(pid)) already serves this mailbox")
        }
        let ready: [String: Any] = [
            "schema_version": 1,
            "kind": M14GMailbox.readyKind,
            "session_id": sessionID,
            "root": root.path,
            "run_id": mailbox.runID,
            "broker_pid": Int(getpid()),
            "started_at": M14GWire.timestamp(),
            "deadline_seconds": deadline,
            "proxy_port": proxyPort,
            "pinned_uv_sha256": M14GTrust.uvSHA256,
            "operations": operations,
            "mailbox": mailbox.directory,
            "receipts": mailbox.receiptsPath,
            "no_general_execution": true,
            "nested_seatbelt": "never attempted: the broker runs outside the app seatbelt",
        ]
        try M14GFile.replaceExclusive(
            M14GWire.jsonData(ready), at: mailbox.readyPath, mode: 0o600
        )
    }

    // MARK: One exchange

    private static func handle(
        mailbox: M14GMailbox,
        sessionID: String,
        runner: M14GGuardedRunner,
        name: String,
        parsed: (seq: Int, nonce: String)
    ) async -> String {
        let requestPath = mailbox.requests + "/" + name
        let base = baseResponse(seq: parsed.seq, nonce: parsed.nonce, sessionID: sessionID)
        var requestSHA = ""
        func refuse(_ reason: String) {
            var response = base
            response["status"] = "refused"
            response["reason"] = reason
            response["processStarted"] = false
            response["exitStatus"] = NSNull()
            response["timedOut"] = false
            response["stdout"] = ""
            response["stderr"] = ""
            write(
                response: response, mailbox: mailbox, name: name, requestSHA: requestSHA
            )
        }
        guard let identity = fileIdentity(requestPath), identity.uid == getuid(),
              identity.mode & 0o077 == 0
        else {
            quarantine(
                mailbox: mailbox, name: name, reason: "request is not a private regular file"
            )
            return "quarantined"
        }
        let data: Data
        do {
            data = try M14GFile.readBounded(requestPath, cap: 64 << 10)
        } catch {
            quarantine(mailbox: mailbox, name: name, reason: "\(error)")
            return "quarantined"
        }
        requestSHA = sha256Hex(data)
        let document: JSONObject
        do {
            document = try JSONObject(
                try JSONSerialization.jsonObject(with: data), path: requestPath
            )
        } catch {
            refuse("the broker request is not a JSON object")
            return "refused"
        }
        guard (try? document.int("schema_version")) == 1,
              (try? document.string("kind")) == M14GMailbox.requestKind
        else {
            refuse("the broker request kind/schema is not the fixture request")
            return "refused"
        }
        guard (try? document.int("seq")) == parsed.seq,
              (try? document.string("nonce")) == parsed.nonce,
              (try? document.string("session_id")) == sessionID
        else {
            refuse("the broker request does not bind this mailbox name and session")
            return "refused"
        }
        guard (try? document.string("client_token")) == mailbox.token else {
            refuse("the broker request token is not the mailbox token")
            return "refused"
        }
        let request: Request
        do {
            request = try parse(document)
        } catch {
            refuse("\(error)")
            return "refused"
        }
        var response = await execute(request: request, runner: runner, sessionID: sessionID, base: base)
        response["operation"] = request.operation
        write(
            response: response, mailbox: mailbox, name: name,
            requestSHA: requestSHA, request: request
        )
        return (response["status"] as? String) ?? "failed"
    }

    private static func parse(_ document: JSONObject) throws -> Request {
        guard let operation = try? document.string("operation"),
              operations.contains(operation)
        else {
            throw HostRefusal("the operation is not one of the four fixture operations")
        }
        let executable = try document.string("executable")
        guard executable.hasPrefix("/"), isLexicallyNormalized(executable) else {
            throw HostRefusal("the executable is not a normalized absolute path")
        }
        let arguments = (document.raw["arguments"] as? [String]) ?? []
        // The exact production PyPI template has 19 arguments. The per-operation matcher
        // below still validates every token before the broker can spawn a process.
        guard arguments.count <= 24, arguments.allSatisfy({ $0.utf8.count <= 512 }) else {
            throw HostRefusal("the argument vector exceeds the broker bound")
        }
        let environment = (document.raw["environment"] as? [String: String]) ?? [:]
        guard environment.count <= 32,
              environment.allSatisfy({ $0.key.utf8.count <= 64 && $0.value.utf8.count <= 4096 })
        else {
            throw HostRefusal("the environment exceeds the broker bound")
        }
        let timeout = (document.raw["timeout"] as? NSNumber)?.doubleValue
        guard let timeout, timeout > 0, timeout <= 600 else {
            throw HostRefusal("the timeout is outside the broker bound")
        }
        let currentDirectory = try? document.string("current_directory")
        var specification: VersionQuerySpecification?
        if operation == "version-query" {
            let raw = try document.object("version_specification")
            guard let stream = VersionQuerySpecification.Stream(
                rawValue: try raw.string("stream")
            ),
                  let line = VersionQuerySpecification.LineSelection(
                      rawValue: try raw.string("line")
                  )
            else { throw HostRefusal("the version-query stream/line is not declared") }
            specification = try VersionQuerySpecification(
                arguments: try raw.strings("arguments"), stream: stream, line: line
            )
        }
        return Request(
            seq: try document.int("seq"),
            nonce: try document.string("nonce"),
            operation: operation,
            executable: executable,
            arguments: arguments,
            environment: environment,
            currentDirectory: currentDirectory,
            timeout: timeout,
            specification: specification
        )
    }

    private static func execute(
        request: Request,
        runner: M14GGuardedRunner,
        sessionID: String,
        base: [String: Any]
    ) async -> [String: Any] {
        var response = base
        let spawnsBefore = runner.spawns
        let launchesBefore = runner.launches.count
        var status = "failed"
        var exitStatus: Int32?
        var timedOut = false
        var stdout = Data()
        var stderr = Data()
        var stdoutTruncated = false
        var stderrTruncated = false
        var processStarted = false
        var reason: String?
        var versionToken: String?

        switch request.operation {
        case "uv-query", "pypi-query":
            let outcome = await runner.run(
                executablePath: request.executable,
                arguments: request.arguments,
                environment: request.environment,
                timeout: request.timeout
            )
            switch outcome {
            case .success(let data):
                stdout = data
                status = "ok"
                exitStatus = 0
            case .failure(let failure):
                reason = "\(failure)"
                if failure == .timedOut { timedOut = true }
            }
        case "version-query":
            guard let specification = request.specification else {
                reason = "the version-query specification is missing"
                break
            }
            guard let resolved = physicalPath(request.executable),
                  isWithin(resolved, runner.paths.root), isRegularFile(resolved)
            else {
                reason = "the version-query executable is not a fixture path inside the root"
                break
            }
            versionToken = runner.guardedVersionQuery(
                executablePath: request.executable,
                environment: ShellEnvironment(
                    shellPath: "/bin/sh",
                    pathEntries: (request.environment["PATH"] ?? "")
                        .split(separator: ":").map(String.init),
                    pathJoined: request.environment["PATH"] ?? "",
                    raw: request.environment,
                    isDegraded: false
                ),
                timeout: request.timeout,
                specification: specification
            )
            status = versionToken == nil ? "failed" : "ok"
        case "operation":
            guard let cwd = request.currentDirectory else {
                reason = "the mutation request has no working directory"
                break
            }
            let result = await runner.run(
                executablePath: request.executable,
                arguments: request.arguments,
                environment: request.environment,
                currentDirectory: cwd,
                timeout: request.timeout
            )
            stdout = result.stdout
            stderr = result.stderr
            stdoutTruncated = result.stdoutTruncated
            stderrTruncated = result.stderrTruncated
            exitStatus = result.exitStatus
            timedOut = result.timedOut
            processStarted = result.processStarted
            status = result.processStarted
                ? (result.timedOut ? "timedOut" : (result.exitStatus == 0 ? "ok" : "failed"))
                : "refused"
            if !result.processStarted {
                reason = "the runner refused the mutation before any launch"
            }
        default:
            reason = "unsupported operation"
        }

        let launch = runner.launches.count > launchesBefore ? runner.launches.last : nil
        if let launch {
            timedOut = launch["timedOut"] as? Bool ?? timedOut
            if let value = launch["exitStatus"] as? Int { exitStatus = Int32(value) }
            if stdout.isEmpty { stdout = Data((launch["stdout"] as? String ?? "").utf8) }
            if stderr.isEmpty { stderr = Data((launch["stderr"] as? String ?? "").utf8) }
        }
        if request.operation != "operation" {
            processStarted = runner.spawns > spawnsBefore
            if processStarted {
                if exitStatus == nil, status == "ok" { exitStatus = 0 }
                status = timedOut ? "timedOut" : (exitStatus == 0 ? "ok" : "failed")
            } else if status == "ok" {
                status = "failed"
            }
        }

        response["status"] = status
        response["processStarted"] = processStarted
        response["exitStatus"] = exitStatus.map { Int($0) } ?? NSNull()
        response["timedOut"] = timedOut
        response["stdout"] = M14GWire.base64(stdout)
        response["stderr"] = M14GWire.base64(stderr)
        response["stdoutTruncated"] = stdoutTruncated
        response["stderrTruncated"] = stderrTruncated
        response["versionToken"] = versionToken ?? NSNull()
        response["profile"] = launch?["profile"] as? String ?? NSNull()
        response["profileSHA256"] = launch?["profileSHA256"] as? String ?? NSNull()
        response["sandboxedArgv"] = launch?["sandboxedArgv"] as? [String] ?? []
        response["elapsedSeconds"] = launch?["elapsedSeconds"] as? Double ?? 0
        response["childPID"] = launch?["processIdentifier"] as? Int ?? NSNull()
        response["session_id"] = sessionID
        if let reason { response["reason"] = reason }
        return response
    }

    private static func baseResponse(
        seq: Int, nonce: String, sessionID: String
    ) -> [String: Any] {
        [
            "schema_version": 1,
            "kind": M14GMailbox.responseKind,
            "seq": seq,
            "nonce": nonce,
            "session_id": sessionID,
            "receiptID": M14GWire.randomHex(8),
            "brokerPID": Int(getpid()),
            "startedAt": M14GWire.timestamp(),
        ]
    }

    private static func write(
        response: [String: Any],
        mailbox: M14GMailbox,
        name: String,
        requestSHA: String = "",
        request: Request? = nil
    ) {
        var document = response
        document["request_sha256"] = requestSHA
        document["finishedAt"] = M14GWire.timestamp()
        let target = mailbox.responses + "/" + name
        do {
            var data = try M14GWire.jsonData(document)
            if data.count > 4 << 20 {
                let trimmed: [String: Any] = [
                    "schema_version": 1,
                    "kind": M14GMailbox.responseKind,
                    "seq": response["seq"] as? Int ?? 0,
                    "nonce": response["nonce"] as? String ?? "",
                    "session_id": response["session_id"] as? String ?? "",
                    "request_sha256": requestSHA,
                    "receiptID": response["receiptID"] as? String ?? "",
                    "status": "failed",
                    "reason": "the response exceeded the 4 MiB broker cap",
                    "processStarted": false,
                    "exitStatus": NSNull(),
                    "timedOut": false,
                    "stdout": "",
                    "stderr": "",
                ]
                data = try M14GWire.jsonData(trimmed)
                document = trimmed
            }
            try M14GFile.writeExclusive(data, to: target, mode: 0o600)
        } catch {
            let line: [String: Any] = [
                "kind": "agent-lens-m14-broker-refusal",
                "request": name,
                "reason": "cannot write the broker response: \(error)",
                "brokerPID": Int(getpid()),
                "recordedAt": M14GWire.timestamp(),
            ]
            if let data = try? M14GWire.jsonData(line) {
                _ = try? M14GFile.appendLine(
                    data + Data("\n".utf8), to: mailbox.refusalsPath, cap: refusalsCap
                )
            }
            return
        }
        var receipt: [String: Any] = [
            "kind": "agent-lens-m14-broker-receipt",
            "receipt_id": document["receiptID"] as? String ?? "",
            "request": name,
            "request_sha256": requestSHA,
            "status": document["status"] as? String ?? "unknown",
            "spawned": document["processStarted"] as? Bool ?? false,
            "exitStatus": document["exitStatus"] as? Int ?? NSNull(),
            "timedOut": document["timedOut"] as? Bool ?? false,
            "sandboxedArgv": document["sandboxedArgv"] as? [String] ?? [],
            "profile": document["profile"] as? String ?? NSNull(),
            "profileSHA256": document["profileSHA256"] as? String ?? NSNull(),
            "elapsedSeconds": document["elapsedSeconds"] as? Double ?? 0,
            "childPID": document["childPID"] as? Int ?? NSNull(),
            "brokerPID": Int(getpid()),
            "startedAt": document["startedAt"] as? String ?? "",
            "finishedAt": document["finishedAt"] as? String ?? "",
            "stdoutSHA256": sha256Hex(M14GWire.data(document["stdout"])),
            "stderrSHA256": sha256Hex(M14GWire.data(document["stderr"])),
            "stdoutBytes": M14GWire.data(document["stdout"]).count,
            "stderrBytes": M14GWire.data(document["stderr"]).count,
        ]
        if let operation = request?.operation ?? document["operation"] as? String {
            receipt["operation"] = operation
        }
        if let reason = document["reason"] as? String { receipt["reason"] = reason }
        if let line = try? M14GWire.jsonData(receipt) {
            _ = try? M14GFile.appendLine(line + Data("\n".utf8), to: mailbox.receiptsPath, cap: receiptsCap)
        }
        print(
            "BROKER_EXCHANGE receipt=\(receipt["receipt_id"] as? String ?? "-") "
                + "status=\(receipt["status"] as? String ?? "-") "
                + "spawned=\(receipt["spawned"] as? Bool ?? false)"
        )
        fflush(stdout)
    }

    private static func quarantine(mailbox: M14GMailbox, name: String, reason: String) {
        _ = rename(mailbox.requests + "/" + name, mailbox.rejected + "/" + name)
        let line: [String: Any] = [
            "kind": "agent-lens-m14-broker-refusal",
            "request": name,
            "reason": reason,
            "brokerPID": Int(getpid()),
            "recordedAt": M14GWire.timestamp(),
        ]
        if let data = try? M14GWire.jsonData(line) {
            _ = try? M14GFile.appendLine(data + Data("\n".utf8), to: mailbox.refusalsPath, cap: refusalsCap)
        }
        print("BROKER_REFUSED name=\(name) reason=\(reason)")
        fflush(stdout)
    }
}

enum M14GStagedEntry {
    static let source = #"""
    // Generated by Tests/Fixtures/M14/PythonAcceptanceHost.swift. Fixture-only staged app entry.
    //
    // This reuses the shipping SwiftUI sources and the shipping `MainWindow(service:)` initializer.
    // It asserts nothing about the M14-F workflow: the window's own ViewModel actions remain the
    // only presenters, and no preview/confirm journey is claimed by this build.
    //
    // The service is the accepted-F guarded shape: the verified base interpreter, the pinned staged
    // uv, the exact fixture roots and a guarded diagnostic version query. Its only process seam is
    // the broker mailbox client (this process runs inside the outer seatbelt, where a nested
    // sandbox-exec is refused by the OS, so it never spawns).
    import AppKit
    import SwiftUI
    import AgentLensAppSupport
    import AgentLensCore

    @main
    struct M14GStagedApp: App {
        @NSApplicationDelegateAdaptor(AgentLensTerminationDelegate.self)
        private var terminationDelegate

        private let bundle: M14GStagedBundle

        init() {
            do {
                guard let path = ProcessInfo.processInfo.environment["M14G_SERVICE_CONFIG"] else {
                    throw HostFailure("M14G_SERVICE_CONFIG is not set")
                }
                let config = try M14GFixtureService.loadConfig(path: path)
                setenv("CFFIXED_USER_HOME", config.paths.home, 1)
                let root = try M14GOwnedRoot.load(
                    config.paths.root, purpose: "staged app start"
                )
                let client = try M14GBrokerClient(config: config, root: root)
                let versionQuery: @Sendable (
                    String, ShellEnvironment, TimeInterval, VersionQuerySpecification
                ) -> String? = { executable, environment, timeout, specification in
                    client.guardedVersionQuery(
                        executablePath: executable,
                        environment: environment,
                        timeout: timeout,
                        specification: specification
                    )
                }
                let bundle = try M14GFixtureService.makeBrokered(
                    config: config,
                    client: client,
                    versionQuery: versionQuery
                )
                if ProcessInfo.processInfo.environment["M14G_STAGE_SELF_CHECK"] == "1" {
                    // Fixture-only boundary check: no window is created and no Accessibility
                    // journey runs here. The exit code is the check verdict.
                    exit(M14GBoundaryCheck.run(
                        config: config, bundle: bundle, client: client, root: root
                    ))
                }
                self.bundle = bundle
            } catch {
                FileHandle.standardError.write(
                    Data("m14g staged app: \(error)\n".utf8)
                )
                exit(2)
            }
        }

        var body: some Scene {
            Window("Agent Lens — M14-G fixture", id: "main") {
                MainWindow(service: bundle.service)
            }
            .defaultSize(width: 960, height: 600)
            .commands {
                AgentLensCommands()
            }
        }
    }
    """#


    /// The shipping `AgentLensApp.swift`, byte-identical except that its `@main` attribute is
    /// removed so the staged entry can own the executable's entry point. Nothing else in the
    /// product source is altered, and the transformation is asserted on the exact token.
    static func entrylessAppSource(from original: Data) throws -> Data {
        let text = String(decoding: original, as: UTF8.self)
        let marker = "@main\nenum AgentLensAppEntry"
        guard text.components(separatedBy: "@main").count == 2,
              let range = text.range(of: marker)
        else {
            throw HostFailure(
                "AgentLensApp.swift no longer has exactly one @main on AgentLensAppEntry"
            )
        }
        return Data(text.replacingCharacters(in: range, with: "enum AgentLensAppEntry").utf8)
    }
}

// MARK: - Native stage evidence and the contained boundary check

/// The record the staging step writes for the native pass: the paths the orchestrator (and the
/// staged app's self-check) must use, bound to one session and one broker run. It is admitted as a
/// new leaf inside the owned root like every other fixture output.
struct M14GStageEvidence: Sendable {
    static let fileName = "stage.json"
    static let kind = "agent-lens-m14-native-stage"

    let path: String
    let root: String
    let sessionID: String
    let runID: String
    let canaryPath: String
    let canaryDirectory: String
    let canarySHA256: String
    let sleepyPath: String
    let checksDirectory: String
    let serviceConfig: String
    let networkProfile: M14GProfile
    let offlineProfile: M14GProfile
    let brokerScript: String
    let launchScript: String
    let boundaryScript: String
    let appBinary: String
    let receipts: String

    static func load(root: M14GOwnedRoot, nativeDirectory: String) throws -> M14GStageEvidence {
        let path = nativeDirectory + "/" + fileName
        _ = try root.admitExisting(path, purpose: "native stage record")
        let document = try JSONObject.load(path: path)
        guard try document.int("schema_version") == 1,
              try document.string("kind") == kind,
              try document.string("root") == root.path
        else {
            throw HostRefusal("the native stage record is not the fixture stage record")
        }
        let network = try document.object("network_profile")
        let offline = try document.object("offline_profile")
        return M14GStageEvidence(
            path: path,
            root: try document.string("root"),
            sessionID: try document.string("session_id"),
            runID: try document.string("run_id"),
            canaryPath: try document.string("canary_path"),
            canaryDirectory: try document.string("canary_directory"),
            canarySHA256: try document.string("canary_sha256"),
            sleepyPath: try document.string("sleepy_path"),
            checksDirectory: try document.string("checks_directory"),
            serviceConfig: try document.string("service_config"),
            networkProfile: M14GProfile(
                path: try network.string("path"), sha256: try network.string("sha256")
            ),
            offlineProfile: M14GProfile(
                path: try offline.string("path"), sha256: try offline.string("sha256")
            ),
            brokerScript: try document.string("broker_script"),
            launchScript: try document.string("launch_script"),
            boundaryScript: try document.string("boundary_script"),
            appBinary: try document.string("app_binary"),
            receipts: try document.string("receipts")
        )
    }
}

/// Bounded result holder for the synchronous boundary check, which must block while the product's
/// own async service calls run through the broker.
final class M14GResultBox<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: T?

    func set(_ value: T) {
        lock.lock(); self.value = value; lock.unlock()
    }

    func get() -> T? {
        lock.lock(); defer { lock.unlock() }; return value
    }
}

/// The contained process-boundary check. It runs **inside** the staged app's outer seatbelt (the
/// same profile and the same binary as the native journey) and never creates a window. It proves:
/// the outer profile is really applied, a nested `sandbox-exec` is refused by the OS, the broker is
/// the only launcher, a harmless contained uv root read and diagnostic version read succeed through
/// it, and malformed/foreign/over-tight requests are refused without a spawn.
enum M14GBoundaryCheck {
    static func run(
        config: M14GServiceConfig,
        bundle: M14GStagedBundle,
        client: M14GBrokerClient,
        root: M14GOwnedRoot
    ) -> Int32 {
        let paths = config.paths
        let native = (config.mailbox.receiptsPath as NSString).deletingLastPathComponent
        var checks: [[String: Any]] = []
        func check(_ name: String, _ ok: Bool, _ detail: Any = "") {
            checks.append(["name": name, "ok": ok, "detail": detail])
        }
        let started = M14GWire.timestamp()
        let appPID = Int(getpid())

        // 1. The stage record binds this session, root and broker run.
        let evidence: M14GStageEvidence?
        do {
            evidence = try M14GStageEvidence.load(root: root, nativeDirectory: native)
        } catch {
            evidence = nil
            check("the native stage record is readable inside the root", false, "\(error)")
        }
        if let evidence {
            check(
                "the native stage record binds this session, root and broker run",
                evidence.sessionID == config.sessionID && evidence.runID == config.mailbox.runID
                    && evidence.serviceConfig == config.path,
                [
                    "run_id": evidence.runID,
                    "session_id": evidence.sessionID,
                    "canary": evidence.canaryPath,
                ]
            )
        }

        // 2. The outer seatbelt is live: writes inside the root succeed, outside writes do not.
        let inside = config.paths.root + "/host/native/checks/inside-\(appPID).txt"
        var insideOK = false
        do {
            try M14GFile.writeExclusive(Data("inside\n".utf8), to: inside, mode: 0o600)
            insideOK = true
        } catch {
            check("the boundary check can write an admitted leaf inside the root", false, "\(error)")
        }
        if insideOK {
            check("the boundary check can write an admitted leaf inside the root", true, inside)
        }
        var outsideResults: [String: Any] = [:]
        var outsideRefused = false
        if let evidence {
            let canary = evidence.canaryPath
            let descriptor = open(canary, O_WRONLY)
            let writeErrno = descriptor < 0 ? errno : 0
            if descriptor >= 0 { close(descriptor) }
            let directory = (evidence.canaryDirectory as NSString)
                .appendingPathComponent("boundary-dir-\(appPID)")
            let mkdirResult = mkdir(directory, 0o700)
            let mkdirErrno = mkdirResult == 0 ? 0 : errno
            if mkdirResult == 0 { rmdir(directory) }
            outsideRefused = writeErrno == EPERM || writeErrno == EACCES
                || mkdirErrno == EPERM || mkdirErrno == EACCES
            outsideResults = [
                "canary": canary,
                "openErrno": writeErrno,
                "mkdirErrno": mkdirErrno,
                "canaryUnchanged": sha256Hex(canary) == evidence.canarySHA256,
            ]
            check(
                "the staged app's outer seatbelt refuses writes outside the owned root",
                outsideRefused && sha256Hex(canary) == evidence.canarySHA256,
                outsideResults
            )
        } else {
            check(
                "the staged app's outer seatbelt refuses writes outside the owned root", false,
                "no stage record"
            )
        }

        // 3. A nested seatbelt is refused by this OS; that is why the broker exists.
        var nested: [String: Any] = [:]
        let process = Process()
        process.executableURL = URL(fileURLWithPath: M14GTrust.sandboxExec)
        process.arguments = [
            "-f", paths.offlineProfile.path, "/usr/bin/true",
        ]
        process.environment = ["PATH": "/usr/bin:/bin", "HOME": "/var/empty", "LC_ALL": "C"]
        process.currentDirectoryURL = URL(fileURLWithPath: paths.home)
        process.standardInput = FileHandle.nullDevice
        let stderrPipe = Pipe()
        process.standardError = stderrPipe
        process.standardOutput = FileHandle.nullDevice
        var nestedPermitted = false
        var nestedStderr = ""
        do {
            try process.run()
            process.waitUntilExit()
            let data = stderrPipe.fileHandleForReading.readData(ofLength: 4096)
            nestedStderr = String(decoding: data, as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            nestedPermitted = process.terminationStatus == 0
        } catch {
            nestedStderr = "\(error)"
        }
        nested = [
            "attempted": true,
            "permitted": nestedPermitted,
            "exit": Int(process.terminationStatus),
            "stderr": String(nestedStderr.prefix(240)),
        ]
        check(
            "a nested sandbox-exec from inside the staged app is refused (broker boundary required)",
            !nestedPermitted, nested
        )

        // 4. The broker is armed for this session and offers only the four named operations.
        var brokerReady = false
        var readyDetail: [String: Any] = [:]
        if let ready = try? JSONObject.load(path: config.mailbox.readyPath) {
            let pid = (try? ready.int("broker_pid")) ?? 0
            let alive = pid > 1 && kill(pid_t(pid), 0) == 0
            let operations = (ready.raw["operations"] as? [String]) ?? []
            brokerReady = (try? ready.string("session_id")) == config.sessionID
                && (try? ready.string("run_id")) == config.mailbox.runID
                && (try? ready.bool("no_general_execution")) == true
                && (try? ready.string("pinned_uv_sha256")) == M14GTrust.uvSHA256
                && alive && Set(operations) == Set(M14GBroker.operations)
            readyDetail = [
                "brokerPID": pid,
                "alive": alive,
                "operations": operations,
                "receipts": (try? ready.string("receipts")) ?? "",
            ]
        } else {
            readyDetail = ["ready": "missing"]
        }
        check("the broker is armed for this session with only four operations", brokerReady, readyDetail)

        // 5. A harmless contained uv root read succeeds through the broker boundary.
        var uvEnvironment = M14GGuardedRunner.fixtureRawEnvironment(paths: paths)
        uvEnvironment["UV_NO_CACHE"] = "1"
        uvEnvironment["UV_NO_PROGRESS"] = "1"
        uvEnvironment["UV_OFFLINE"] = "1"
        let rootQueryEnvironment = uvEnvironment
        let rootOutcome = M14GBoundaryCheck.wait {
            await client.run(
                executablePath: paths.uvPath, arguments: ["tool", "dir"],
                environment: rootQueryEnvironment, timeout: 5
            )
        }
        var delegatedQuery: [String: Any] = [:]
        var delegatedQueryOK = false
        if case .success(let data) = rootOutcome {
            let output = String(decoding: data, as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            delegatedQueryOK = sameFile(output, paths.toolsRoot)
            delegatedQuery = [
                "stdout": String(output.prefix(240)),
                "expected": paths.toolsRoot,
                "spawnedByApp": client.appSpawnedProcesses,
            ]
        } else {
            delegatedQuery = ["outcome": "\(rootOutcome)"]
        }
        check(
            "a harmless uv root read is delegated to the broker and returns the exact tools root",
            delegatedQueryOK, delegatedQuery
        )

        let pyPIOutcome = M14GBoundaryCheck.wait {
            await PyPIUpdateProbe.fetch(project: "aider-chat", runner: client)
        }
        let pyPIResponse = client.lastResponse ?? [:]
        let delegatedPyPIOK: Bool
        if case .facts(let facts) = pyPIOutcome {
            delegatedPyPIOK = facts.project == "aider-chat"
                && (pyPIResponse["profile"] as? String) == paths.networkProfile.path
                && (pyPIResponse["processStarted"] as? Bool) == true
        } else {
            delegatedPyPIOK = false
        }
        check(
            "the complete production PyPI query is delegated under the loopback profile",
            delegatedPyPIOK, ["outcome": String(describing: pyPIOutcome)]
        )

        // 6. A harmless diagnostic version read is delegated with the recorded offline profile.
        let fixtureEnvironment = M14GFixtureService.environment(paths)
        let aider = config.facts.tools.first(where: { $0.id == "aider" })
        let aiderDefinition = bundle.definitions.first(where: { $0.id == "aider" })
        var versionDetail: [String: Any] = [:]
        var versionOK = false
        if let aider, let aiderDefinition {
            let token = client.guardedVersionQuery(
                executablePath: paths.binRoot + "/" + aider.executable,
                environment: fixtureEnvironment,
                timeout: 5,
                specification: aiderDefinition.versionQuery
            )
            let response = client.lastResponse ?? [:]
            versionOK = versionEquals(token ?? "", aider.installedVersion)
                && (response["profile"] as? String) == paths.offlineProfile.path
                && (response["profileSHA256"] as? String) == paths.offlineProfile.sha256
                && (response["processStarted"] as? Bool) == true
            versionDetail = [
                "executable": paths.binRoot + "/" + aider.executable,
                "token": token ?? "",
                "expected": aider.installedVersion,
                "profile": response["profile"] as? String ?? "",
                "childPID": response["childPID"] as? Int ?? NSNull(),
                "sandboxedArgv": response["sandboxedArgv"] as? [String] ?? [],
            ]
        }
        check(
            "a diagnostic version read is delegated under the recorded offline profile",
            versionOK, versionDetail
        )

        // 6b. The guarded F service accepts exactly the frozen vector for the verified interpreter.
        let upgradeVector = [
            "tool", "upgrade", "--no-config", "--no-progress", "--no-python-downloads",
            "--python", config.paths.baseInterpreter, config.facts.tools[0].package,
        ]
        check(
            "the staged app's guarded service accepts exactly the frozen upgrade vector for the verified interpreter",
            M14GGuardedRunner.mutationKind(
                upgradeVector, baseInterpreter: config.paths.baseInterpreter
            ) != nil
                && M14GGuardedRunner.mutationKind(
                    upgradeVector, baseInterpreter: "/usr/bin/python3"
                ) == nil
                && M14GGuardedRunner.mutationKind(
                    upgradeVector, baseInterpreter: ""
                ) == nil,
            ["base_interpreter": config.paths.baseInterpreter, "argv": upgradeVector]
        )

        // 7. The real product path sees both installed tools through the same boundary.
        let snapshot = M14GBoundaryCheck.wait { try? await bundle.service.localSnapshot() }
        var snapshotDetail: [String: Any] = [:]
        var snapshotOK = false
        if let snapshot {
            let entries = snapshot.entries
            snapshotOK = entries.count == 2
                && entries.allSatisfy { entry in
                    config.facts.tools.contains { tool in
                        tool.id == entry.registryID
                            && entry.diagnostic.detectedTool.version == tool.installedVersion
                    }
                }
            snapshotDetail = ["entries": entries.map { entry -> [String: Any] in
                [
                    "id": entry.registryID,
                    "version": entry.diagnostic.detectedTool.version ?? "",
                    "entryPath": entry.diagnostic.detectedTool.entryPath ?? "",
                ]
            }]
        }
        check(
            "the real InventoryService snapshot resolves both tools through the broker boundary",
            snapshotOK, snapshotDetail
        )

        // 8. Malformed and foreign requests are refused without a spawn.
        let malformed = client.probe(.malformedKind)
        check(
            "a malformed broker request is refused without a spawn",
            malformed["status"] as? String == "refused"
                && (malformed["processStarted"] as? Bool) == false,
            ["status": malformed["status"] as? String ?? "none",
             "reason": malformed["reason"] as? String ?? ""]
        )
        let foreign = client.probe(.foreignToken)
        check(
            "a foreign-token broker request is refused without a spawn",
            foreign["status"] as? String == "refused"
                && (foreign["processStarted"] as? Bool) == false,
            ["status": foreign["status"] as? String ?? "none",
             "reason": foreign["reason"] as? String ?? ""]
        )
        let doctored = client.probe(.doctoredMutation)
        check(
            "a mutation request with a doctored budget is refused by the broker before any spawn",
            doctored["status"] as? String == "refused"
                && (doctored["processStarted"] as? Bool) == false,
            ["status": doctored["status"] as? String ?? "none",
             "reason": doctored["reason"] as? String ?? ""]
        )
        let quarantined = client.probe(.malformedName)
        check(
            "a mailbox request with a foreign name is quarantined and never executed",
            quarantined["status"] as? String == "refused",
            quarantined
        )

        // 9. A command that outstays its declared budget is terminated and reported honestly.
        var timeoutDetail: [String: Any] = [:]
        var timeoutOK = false
        if let evidence {
            let token = client.guardedVersionQuery(
                executablePath: evidence.sleepyPath,
                environment: fixtureEnvironment,
                timeout: 1.5,
                specification: (try? VersionQuerySpecification(
                    arguments: ["--version"], stream: .stdout, line: .first
                )) ?? (aiderDefinition?.versionQuery ?? emptyVersionSpecification())
            )
            let response = client.lastResponse ?? [:]
            timeoutOK = token == nil
                && (response["timedOut"] as? Bool) == true
                && (response["processStarted"] as? Bool) == true
                && (response["status"] as? String) == "timedOut"
                && ((response["elapsedSeconds"] as? Double) ?? 0) < 20
            timeoutDetail = [
                "executable": evidence.sleepyPath,
                "timedOut": response["timedOut"] as? Bool ?? false,
                "processStarted": response["processStarted"] as? Bool ?? false,
                "elapsedSeconds": response["elapsedSeconds"] as? Double ?? 0,
                "childPID": response["childPID"] as? Int ?? NSNull(),
            ]
        }
        check(
            "a contained command that outstays its budget is terminated and reported as timed out",
            timeoutOK, timeoutDetail
        )

        // 10. Every launched child belongs to the broker, never to this app process.
        let children = client.exchanges.compactMap { $0["childPID"] as? Int }
        check(
            "every delegated child was launched by the broker, not by the app (no nested seatbelt)",
            !children.contains(appPID) && client.appSpawnedProcesses == 0,
            ["appPID": appPID, "childPIDs": children, "appSpawnedProcesses": client.appSpawnedProcesses]
        )

        let passed = checks.filter { ($0["ok"] as? Bool) == true }.count
        let document: [String: Any] = [
            "schema_version": 1,
            "kind": "agent-lens-m14-native-boundary-check",
            "session_id": config.sessionID,
            "run_id": config.mailbox.runID,
            "root": config.paths.root,
            "service_config": config.path,
            "app_pid": appPID,
            "app_binary": CommandLine.arguments.first ?? "",
            "started_at": started,
            "finished_at": M14GWire.timestamp(),
            "checks": checks,
            "check_count": checks.count,
            "passed": passed,
            "ok": passed == checks.count,
            "outer_profile": [
                "path": config.paths.networkProfile.path,
                "sha256": config.paths.networkProfile.sha256,
            ],
            "nested_seatbelt": nested,
            "broker_receipts": config.mailbox.receiptsPath,
            "client_receipts": config.mailbox.clientReceiptsPath,
            "gui": "no window created: the staged entry exits before any scene is built",
        ]
        let checksDirectory = native + "/checks"
        let outputPath = checksDirectory + "/boundary-\(Int(Date().timeIntervalSince1970))-\(appPID).json"
        do {
            try M14GFile.writeExclusive(
                M14GWire.jsonData(document), to: outputPath, mode: 0o600
            )
            print("BOUNDARY_CHECK path=\(outputPath) ok=\(passed == checks.count) checks=\(passed)/\(checks.count)")
        } catch {
            print("BOUNDARY_CHECK write-failed: \(error)")
            fflush(stdout)
            return 3
        }
        fflush(stdout)
        return passed == checks.count ? 0 : 3
    }

    /// Synchronously waits for one async product call. The check runs before any run loop exists,
    /// so blocking the main thread here is deliberate and bounded by the broker deadlines.
    static func wait<T>(_ operation: @escaping @Sendable () async -> T) -> T {
        let semaphore = DispatchSemaphore(value: 0)
        let box = M14GResultBox<T>()
        Task.detached {
            box.set(await operation())
            semaphore.signal()
        }
        semaphore.wait()
        return box.get()!
    }

    static func emptyVersionSpecification() -> VersionQuerySpecification {
        // Unreachable in practice: the catalogue always declares a version query for aider.
        try! VersionQuerySpecification(arguments: ["--version"], stream: .stdout, line: .first)
    }
}

// MARK: - Host run

enum M14GHostRun {
    static func serviceConfigJSON(
        paths: M14GFixturePaths,
        registryPath: String,
        facts: M14GInterfaceFacts,
        session: M14GHostSession,
        mailbox: M14GMailbox,
        interfaceSHA256: String
    ) throws -> Data {
        let payload: [String: Any] = [
            "schema_version": 1,
            "kind": "agent-lens-m14-python-service-config",
            "root": paths.root,
            "home": paths.home,
            "tmp": paths.tmp,
            "bin_root": paths.binRoot,
            "tools_root": paths.toolsRoot,
            "uv_directory": paths.uvDirectory,
            "uv": paths.uvPath,
            "uv_sha256": paths.uvSHA256,
            "base_python": [
                "path": facts.basePythonPath,
                "realpath": facts.basePythonRealpath,
                "version": facts.basePythonVersion,
            ],
            "session_id": session.sessionID,
            "interface": session.interfacePath,
            "interface_sha256": interfaceSHA256,
            "registry": registryPath,
            "cache": paths.cachePath,
            "operation_base": paths.operationBase,
            "current_directory": paths.currentDirectory,
            "network_profile": ["path": paths.networkProfile.path, "sha256": paths.networkProfile.sha256],
            "offline_profile": ["path": paths.offlineProfile.path, "sha256": paths.offlineProfile.sha256],
            "proxy_url": paths.proxyURL,
            "proxy_port": paths.proxyPort,
            "ca_certificate": paths.caCertificate,
            "ca_sha256": paths.caSHA256,
            "mailbox": [
                "directory": mailbox.directory,
                "requests": mailbox.requests,
                "responses": mailbox.responses,
                "rejected": mailbox.rejected,
                "token_path": mailbox.tokenPath,
                "token": mailbox.token,
                "ready": mailbox.readyPath,
                "stop": mailbox.stopPath,
                "receipts": mailbox.receiptsPath,
                "refusals": mailbox.refusalsPath,
                "client_receipts": mailbox.clientReceiptsPath,
                "client_refusals": mailbox.clientRefusalsPath,
                "run_id": mailbox.runID,
            ],
        ]
        guard JSONSerialization.isValidJSONObject(payload) else {
            throw HostFailure("service config is not JSON-serializable")
        }
        return try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
    }

    static func run(
        session: M14GHostSession,
        root: M14GOwnedRoot,
        registryPath: String,
        report: HostReport,
        serviceConfigPath: String?,
        appEntryPath: String?,
        appSourcePath: String?
    ) async throws {
        // 1. Input contract ---------------------------------------------------------------
        let facts = try M14GInterfaceFacts.load(path: session.interfacePath)
        setenv("CFFIXED_USER_HOME", facts.home, 1)
        report.fields["session"] = [
            "path": session.path,
            "session_id": session.sessionID,
            "proxy_port": session.proxyPort,
            "stop_file": session.stopPath,
        ]
        report.check(
            "the host bound the Python-owned private root before any write or launch",
            root.path == session.root && root.path == facts.root,
            [
                "root": root.path,
                "device": Int(root.device),
                "inode": Int(root.inode),
                "nonce_length": root.nonce.count,
                "ancestors": root.ancestors.count,
                "record": M14GOwnedRoot.recordName,
            ] as [String: Any]
        )
        report.check(
            "session and interface name the same physical owned root",
            facts.root == session.root && physicalPath(facts.root) == facts.root,
            ["session_root": session.root, "interface_root": facts.root]
        )
        report.check(
            "fixture run was the positive host mode", facts.mode == "host", facts.mode
        )
        report.check(
            "endpoint is the loopback fixture proxy",
            facts.loopbackOnly && facts.upstreamConnections == 0
                && facts.proxyURL == "http://127.0.0.1:\(session.proxyPort)"
                && facts.endpointHosts == ["pypi.org", "fixture-index.example.invalid"],
            [
                "proxyURL": facts.proxyURL,
                "hosts": facts.endpointHosts,
                "loopbackOnly": facts.loopbackOnly,
                "upstreamConnections": facts.upstreamConnections,
            ]
        )
        report.check(
            "pinned real uv is the staged binary, not a personal installation",
            facts.personalUVUsed == false
                && facts.uvSHA256 == "4ff271e49765b1d8ed72cfbf720401941efccac6b2997ce87bb05ee790312ab3"
                && isWithin(facts.uvPath, facts.root)
                && isRegularFile(facts.uvPath)
                && sha256Hex(facts.uvPath) == facts.uvSHA256,
            ["uv": facts.uvPath, "sha256": facts.uvSHA256, "version": facts.uvVersionLine]
        )
        report.check(
            "both scratch seatbelt profiles are the recorded regular files",
            [facts.networkProfile, facts.offlineProfile].allSatisfy {
                isWithin($0.path, facts.root) && isRegularFile($0.path) && !isSymlink($0.path)
                    && sha256Hex($0.path) == $0.sha256
            },
            [facts.networkProfile.path, facts.offlineProfile.path]
        )
        report.check(
            "scratch CA is the recorded regular file",
            isWithin(facts.caCertificate, facts.root) && isRegularFile(facts.caCertificate)
                && !isSymlink(facts.caCertificate)
                && sha256Hex(facts.caCertificate) == facts.caSHA256,
            facts.caCertificate
        )
        report.check(
            "interface binds the exact fixture roots",
            isWithin(facts.home, facts.root) && isWithin(facts.tmp, facts.root)
                && isWithin(facts.binRoot, facts.root) && isWithin(facts.toolsRoot, facts.root)
                && facts.binRoot == facts.root + "/" + "L/m/bin"
                && facts.toolsRoot == facts.root + "/L/m/tools"
                && facts.tools.allSatisfy { $0.managedShimRoot == facts.binRoot },
            [facts.home, facts.tmp, facts.binRoot, facts.toolsRoot]
        )

        // 2. Launcher gate (before any launch) --------------------------------------------
        var launcherGatePassed = true
        for tool in facts.tools {
            let expectedInterpreter = tool.installationRoot + "/bin/python"
            let launcherPath = tool.installationRoot + "/bin/" + tool.executable
            let header = firstLine(ofFile: launcherPath)
            let direct = header == "#!" + expectedInterpreter
            let lengthOK = tool.launcherBytes <= facts.launcherLimit
                && tool.launcherInterpreter == expectedInterpreter
                && expectedInterpreter.utf8.count == tool.launcherBytes
            report.check(
                "\(tool.id) positive layout keeps a \(facts.launcherLimit)-byte interpreter launcher",
                lengthOK,
                [
                    "interpreter": expectedInterpreter,
                    "bytes": expectedInterpreter.utf8.count,
                    "interfaceBytes": tool.launcherBytes,
                    "limit": facts.launcherLimit,
                ]
            )
            report.check(
                "\(tool.id) installed console script is the direct launcher, not a shell trampoline",
                direct,
                ["launcher": launcherPath, "firstLine": header ?? NSNull()] as [String: Any]
            )
            report.check(
                "\(tool.id) installation root is the bound scratch environment",
                tool.installationRootPresent
                    && isWithin(tool.installationRoot, facts.toolsRoot)
                    && isDirectory(tool.installationRoot)
                    && tool.installationRoot == facts.toolsRoot + "/" + tool.package,
                tool.installationRoot
            )
            report.check(
                "\(tool.id) managed shims are the bound scratch shim root",
                tool.managedShimRoot == facts.binRoot
                    && Set(tool.entryPoints.map { facts.binRoot + "/" + $0 })
                        == Set(tool.managedShims)
                    && tool.managedShims.allSatisfy { isSymlink($0) },
                tool.managedShims
            )
            let versionsOK = (PEP440Version(tool.installedVersion).map { installed in
                (PEP440Version(tool.compatibleVersion).map { compatible in
                    installed < compatible
                } ?? false)
            } ?? false)
            report.check(
                "\(tool.id) interface versions installed < compatible and incompatible newer",
                versionsOK
                    && tool.incompatibleRequiresPython.contains("3.99")
                    && tool.expectedIndexURL == "https://pypi.org/simple"
                    && tool.expectedIndexCount == 1 && tool.expectedDirectURL == false
                    && tool.expectedBaseInterpreterRealpath == facts.basePythonRealpath,
                [
                    "installed": tool.installedVersion,
                    "compatible": tool.compatibleVersion,
                    "incompatible": tool.incompatibleVersion,
                    "requiresPython": tool.incompatibleRequiresPython,
                ]
            )
            if !(lengthOK && direct) { launcherGatePassed = false }
        }
        guard launcherGatePassed else {
            throw HostRefusal(
                "unsupported positive layout: the console-script launcher is not the directly "
                    + "supported interpreter header within \(facts.launcherLimit) bytes"
            )
        }

        guard !report.failed else { throw HostRefusal("the verified fixture inputs disagree") }

        // 3. Scratch state the fixture does not own ---------------------------------------
        let hostDirectory = try root.admitDirectory(facts.root + "/host", purpose: "fixture host directory")
        let cachePath = try root.admitDirectory(
            hostDirectory + "/cache", purpose: "scratch cache root"
        )
        let operationBase = try root.admitDirectory(
            hostDirectory + "/operation", purpose: "scratch operation root"
        )
        let paths = M14GFixturePaths(
            root: facts.root,
            home: facts.home,
            tmp: facts.tmp,
            binRoot: facts.binRoot,
            toolsRoot: facts.toolsRoot,
            uvDirectory: facts.uvDirectory,
            uvPath: facts.uvPath,
            uvSHA256: facts.uvSHA256,
            registryPath: registryPath,
            cachePath: cachePath,
            operationBase: operationBase,
            currentDirectory: facts.home,
            networkProfile: facts.networkProfile,
            offlineProfile: facts.offlineProfile,
            proxyURL: facts.proxyURL,
            proxyPort: session.proxyPort,
            caCertificate: facts.caCertificate,
            caSHA256: facts.caSHA256,
            baseInterpreter: facts.basePythonRealpath
        )
        // The broker mailbox is created inside the owned root and bound to this session before
        // the service config that names it is written.
        let interfaceSHA256 = sha256Hex(session.interfacePath) ?? ""
        let mailbox = try M14GMailbox.prepare(
            root: root, hostDirectory: hostDirectory, sessionID: session.sessionID,
            runID: M14GWire.randomHex(8)
        )
        // Every requested output is admitted before any of them is written: a refused
        // destination or an unreadable source leaves the root untouched.
        let admittedConfig = try serviceConfigPath.map {
            try root.admit($0, purpose: "service config")
        }
        let admittedEntry = try appEntryPath.map {
            try root.admit($0, purpose: "staged app entry")
        }
        var derivative: (derived: String, original: Data)? = nil
        if let admittedEntry, let appSourcePath {
            let source = appSourcePath.hasPrefix("/")
                ? appSourcePath
                : FileManager.default.currentDirectoryPath + "/" + appSourcePath
            guard isLexicallyNormalized(source), physicalPath(source) == source,
                  isRegularFile(source), !isSymlink(source)
            else {
                throw HostRefusal(
                    "the shipping app source is not a physical regular file: \(source)"
                )
            }
            guard let original = try? Data(contentsOf: URL(fileURLWithPath: source)) else {
                throw HostRefusal("cannot read the shipping app source: \(source)")
            }
            derivative = (
                try root.admit(
                    (admittedEntry as NSString).deletingLastPathComponent
                        + "/AgentLensApp.entryless.swift",
                    purpose: "staged entryless app source"
                ),
                original
            )
        }
        let outputPaths = [report.admittedDestination, admittedConfig, admittedEntry, derivative?.derived]
            .compactMap { $0 }
        guard Set(outputPaths).count == outputPaths.count else {
            throw HostRefusal("the requested output paths must be distinct")
        }
        if let admittedConfig {
            try root.writeNew(
                serviceConfigJSON(
                    paths: paths, registryPath: registryPath, facts: facts, session: session,
                    mailbox: mailbox, interfaceSHA256: interfaceSHA256
                ),
                to: admittedConfig, purpose: "service config"
            )
            report.check(
                "the service config was written to an admitted leaf inside the owned root",
                isWithin(admittedConfig, facts.root) && isRegularFile(admittedConfig)
                    && !isSymlink(admittedConfig) && physicalPath(admittedConfig) == admittedConfig,
                admittedConfig
            )
            report.fields["serviceConfig"] = admittedConfig
        }
        if let admittedEntry {
            try root.writeNew(Data(M14GStagedEntry.source.utf8), to: admittedEntry, purpose: "staged app entry")
            report.fields["stagedAppEntry"] = admittedEntry
            if let derivative {
                try root.writeNew(
                    M14GStagedEntry.entrylessAppSource(from: derivative.original),
                    to: derivative.derived, purpose: "staged entryless app source"
                )
                report.check(
                    "staged app source is the shipping file with only its @main attribute removed",
                    isWithin(derivative.derived, facts.root) && isRegularFile(derivative.derived)
                        && !isSymlink(derivative.derived)
                        && physicalPath(derivative.derived) == derivative.derived,
                    derivative.derived
                )
                report.fields["stagedAppEntrylessSource"] = derivative.derived
            }
        }

        // 4. Real service through the existing initializer --------------------------------
        let registryBefore = sha256Hex(registryPath)
        report.check(
            "the product catalogue is a read-only physical file outside the root",
            registryBefore != nil && !isWithin(registryPath, facts.root),
            registryPath
        )
        let bundle = try M14GFixtureService.make(paths: paths, root: root)
        let runner = bundle.runner
        report.fields["environment"] = [
            "PATH": paths.fixturePATH,
            "HOME": paths.home,
            "TMPDIR": paths.tmp,
            "proxyOrCAInServiceEnvironment": false,
        ]
        report.check(
            "service environment is the fixture-only PATH and exact scratch roots",
            paths.fixturePATH.split(separator: ":").map(String.init) == [
                facts.binRoot, facts.uvDirectory, "/usr/bin", "/bin",
            ],
            paths.fixturePATH
        )
        let receiptBefore = receiptDigests(facts: facts)
        let uvBefore = sha256Hex(facts.uvPath)

        // 5. Scan -------------------------------------------------------------------------
        let snapshot: InventorySnapshot
        do {
            snapshot = try await bundle.service.localSnapshot()
        } catch {
            throw HostFailure("real Core local inventory failed: \(error)")
        }
        report.check(
            "Core scanned exactly the two selected fixture entries",
            snapshot.entries.map(\.registryID).sorted() == ["aider", "hermes"],
            snapshot.entries.map(\.registryID)
        )
        for tool in facts.tools {
            guard let entry = snapshot.entries.first(where: { $0.registryID == tool.id }) else {
                report.check("\(tool.id) is present in the real Core snapshot", false, "")
                continue
            }
            let detected = entry.diagnostic.detectedTool
            report.check(
                "\(tool.id) real Core scan selects the fixture managed shim",
                detected.state == .installedAndOnPath
                    && detected.entryPath == facts.binRoot + "/" + tool.executable
                    && detected.version == tool.installedVersion,
                [
                    "state": detected.state.rawValue,
                    "entryPath": detected.entryPath ?? NSNull(),
                    "version": detected.version ?? NSNull(),
                ] as [String: Any]
            )
        }

        // 6. Read-only ownership ----------------------------------------------------------
        var diagnostics: [String: ToolPathDiagnostic] = [:]
        for tool in facts.tools {
            guard let entry = snapshot.entries.first(where: { $0.registryID == tool.id }) else {
                continue
            }
            diagnostics[tool.id] = entry.diagnostic
            let observation = await bundle.service.verifyingOwnership(of: entry)
            switch observation.outcome {
            case .verified(let installation):
                let python = installation.pythonEnvironment
                report.check(
                    "\(tool.id) real Core ownership verifies the uv tool installation",
                    installation.manager == .uvTool
                        && installation.packageName == tool.package
                        && sameFile(installation.installationRoot, tool.installationRoot)
                        && sameFile(
                            installation.selection.canonicalTarget,
                            tool.installationRoot + "/bin/" + tool.executable
                        )
                        && python?.installedVersion == tool.installedVersion
                        && python?.indexProvenance == .publicPyPI
                        && python?.installer == "uv",
                    [
                        "manager": installation.manager.rawValue,
                        "package": installation.packageName,
                        "installationRoot": installation.installationRoot,
                        "target": installation.selection.canonicalTarget,
                        "installedVersion": python?.installedVersion ?? NSNull(),
                        "indexProvenance": python?.indexProvenance.rawValue ?? NSNull(),
                        "interpreterVersion": python?.interpreterVersion ?? NSNull(),
                    ] as [String: Any]
                )
                report.check(
                    "\(tool.id) verified interpreter is the fixture base interpreter",
                    python?.interpreterVersion == facts.basePythonVersion,
                    [
                        "expected": facts.basePythonVersion,
                        "observed": python?.interpreterVersion ?? NSNull(),
                    ] as [String: Any]
                )
            case .unknown(let reason):
                report.check(
                    "\(tool.id) real Core ownership verifies the uv tool installation", false,
                    String(describing: reason)
                )
            }
        }

        // 7. Real Core update/uninstall previews (no mutation) ----------------------------
        for tool in facts.tools {
            guard let diagnostic = diagnostics[tool.id],
                  let definition = bundle.definitions.first(where: { $0.id == tool.id })
            else { continue }
            let environment = M14GFixtureService.environment(paths)
            switch await UvToolUpdateOperation.prepare(
                definition: definition,
                diagnostic: diagnostic,
                environment: environment,
                currentDirectory: paths.currentDirectory,
                runner: runner,
                gate: .shared,
                operationRootBaseURL: URL(fileURLWithPath: paths.operationBase)
            ) {
            case .ready(let preparation):
                let preview = preparation.preview
                let expectedArguments = Array(tool.upgradeArguments.dropFirst())
                report.check(
                    "\(tool.id) Core Update preview binds the exact production vector",
                    argumentsMatch(
                        preview.arguments, expectedArguments,
                        pythonRealpath: facts.basePythonRealpath
                    )
                        && sameFile(preview.executablePath, facts.uvPath)
                        && preview.timeoutSeconds == 180,
                    [
                        "arguments": preview.arguments,
                        "expected": expectedArguments,
                        "executablePath": preview.executablePath,
                    ]
                )
                report.check(
                    "\(tool.id) Core Update preview binds the installed fact and the compatible target",
                    versionEquals(preview.installedVersion, tool.installedVersion)
                        && versionEquals(preview.targetVersion, tool.compatibleVersion)
                        && preview.packageName == tool.package
                        && preview.index == facts.publicIndex
                        && sameFile(preview.baseInterpreterPath, facts.basePythonRealpath)
                        && sameFile(preview.installationRoot, tool.installationRoot)
                        && sameFile(preview.toolDir, facts.toolsRoot)
                        && sameFile(preview.binDir, facts.binRoot)
                        && preview.managedShimNames == tool.entryPoints.sorted(),
                    [
                        "installedVersion": preview.installedVersion,
                        "targetVersion": preview.targetVersion,
                        "index": preview.index,
                        "baseInterpreterPath": preview.baseInterpreterPath,
                        "managedShimNames": preview.managedShimNames,
                    ]
                )
                report.check(
                    "\(tool.id) Core Update preview work root exists only inside the owned scratch base",
                    isWithinResolved(preview.workingDirectory, paths.operationBase)
                        && isDirectory(preview.workingDirectory),
                    preview.workingDirectory
                )
                let cancelled = UvToolUpdateOperation.cancel(preparation)
                report.check(
                    "\(tool.id) cancelled Update preview launched nothing and released its work root",
                    cancelled
                        && !FileManager.default.fileExists(
                            atPath: preview.workingDirectory
                        )
                        && runner.operations == 0,
                    ["workingDirectory": preview.workingDirectory, "operations": runner.operations]
                )
            case .unavailable(let reason):
                report.check(
                    "\(tool.id) Core Update preview is available", false, String(describing: reason)
                )
            }

            switch await UvToolUninstallOperation.prepare(
                definition: definition,
                diagnostic: diagnostic,
                environment: environment,
                currentDirectory: paths.currentDirectory,
                runner: runner,
                gate: .shared,
                operationRootBaseURL: URL(fileURLWithPath: paths.operationBase)
            ) {
            case .ready(let preparation):
                let preview = preparation.preview
                let expectedArguments = Array(tool.uninstallArguments.dropFirst())
                report.check(
                    "\(tool.id) Core Uninstall preview binds the exact offline vector",
                    preview.arguments == expectedArguments
                        && sameFile(preview.executablePath, facts.uvPath)
                        && preview.timeoutSeconds == 60
                        && preview.packageName == tool.package
                        && preview.installedVersion == tool.installedVersion
                        && sameFile(preview.installationRoot, tool.installationRoot),
                    [
                        "arguments": preview.arguments,
                        "expected": expectedArguments,
                        "timeoutSeconds": preview.timeoutSeconds,
                    ]
                )
                let cancelled = UvToolUninstallOperation.cancel(preparation)
                report.check(
                    "\(tool.id) cancelled Uninstall preview launched nothing and released its work root",
                    cancelled
                        && !FileManager.default.fileExists(atPath: preview.workingDirectory)
                        && runner.operations == 0,
                    ["workingDirectory": preview.workingDirectory, "operations": runner.operations]
                )
            case .unavailable(let reason):
                report.check(
                    "\(tool.id) Core Uninstall preview is available", false,
                    String(describing: reason)
                )
            }
        }

        // 8. Read-only proof -----------------------------------------------------------------
        report.check(
            "read-only host performed no mutation launch",
            runner.operations == 0 && runner.attempts.isEmpty,
            ["recordedOperationAttempts": runner.attempts]
        )
        report.check(
            "every uv root query was the exact read-only argv",
            runner.queryCountSnapshot > 0
                && runner.launches.filter { ($0["kind"] as? String) == "uv-query" }
                    .allSatisfy { record in
                        guard let argv = record["sandboxedArgv"] as? [String], argv.count > 4
                        else { return false }
                        let tail = Array(argv.dropFirst(4))
                        return argv[0] == "/usr/bin/sandbox-exec"
                            && (tail == ["tool", "dir"] || tail == ["tool", "dir", "--bin"])
                    },
            ["queries": runner.queryCountSnapshot, "launches": runner.launches.count]
        )
        report.check(
            "the real Core PyPI probe used the contained loopback transport",
            runner.transportCountSnapshot >= facts.tools.count
                && runner.launches.contains { ($0["kind"] as? String) == "pypi-transport" },
            ["transports": runner.transportCountSnapshot]
        )
        report.check(
            "no receipt changed during the read-only host run",
            receiptDigests(facts: facts) == receiptBefore,
            ["before": receiptBefore, "after": receiptDigests(facts: facts)]
        )
        report.check(
            "the staged uv binary is unchanged",
            sha256Hex(facts.uvPath) == uvBefore && uvBefore == facts.uvSHA256,
            uvBefore
        )
        report.check(
            "the host created no stop file and left the session to the operator",
            !FileManager.default.fileExists(atPath: session.stopPath),
            session.stopPath
        )

        // 9. Adversarial receipts and logger -------------------------------------------------
        let readOnlyLaunchCount = runner.launches.count
        await adversarialProbes(runner: runner, paths: paths, facts: facts, report: report)
        containmentProbes(root: root, facts: facts, report: report)
        report.check(
            "adversarial probes launched nothing beyond the read-only queries",
            runner.launches.count == readOnlyLaunchCount,
            ["before": readOnlyLaunchCount, "after": runner.launches.count]
        )
        report.check(
            "the product catalogue was not written by the host",
            sha256Hex(registryPath) == registryBefore,
            ["before": registryBefore ?? NSNull(), "after": sha256Hex(registryPath) ?? NSNull()]
                as [String: Any]
        )
        for launch in runner.launches {
            report.step(launch)
        }
        report.fields["runner"] = [
            "spawns": runner.spawns,
            "uvQueries": runner.queryCountSnapshot,
            "pypiTransports": runner.transportCountSnapshot,
            "refusals": runner.refused,
        ]
        report.fields["interface"] = [
            "root": facts.root,
            "uv": ["path": facts.uvPath, "sha256": facts.uvSHA256, "version": facts.uvVersionLine],
            "base_python": ["path": facts.basePythonPath, "realpath": facts.basePythonRealpath],
            "endpoint": ["proxy_url": facts.proxyURL, "hosts": facts.endpointHosts],
            "launcher_limit": facts.launcherLimit,
            "forbidden_binding": facts.forbiddenBinding,
        ]
    }

    /// Bounded, non-destructive admission probes. Every destination must be refused before any
    /// write; the only things created are two symlinks inside the owned root, both removed here.
    static func containmentProbes(
        root: M14GOwnedRoot, facts: M14GInterfaceFacts, report: HostReport
    ) {
        let hostDirectory = facts.root + "/host"
        let parent = (facts.root as NSString).deletingLastPathComponent
        let canaries: [(String, String)] = [
            ("absolute destination outside the root", "/private/tmp/agent-lens-m14-admission-canary"),
            ("traversal above the root", facts.root + "/host/../../m14-dotdot-canary.json"),
            ("unnormalized in-root traversal", facts.root + "/host/../m14-spelled-canary.json"),
            ("destination beside the root", parent + "/m14-sibling-canary.json"),
        ]
        var results: [[String: Any]] = []
        var allRefused = true
        for (label, destination) in canaries {
            var refused = false
            do {
                _ = try root.admit(destination, purpose: label)
            } catch {
                refused = true
            }
            let exists = FileManager.default.fileExists(atPath: destination)
            allRefused = allRefused && refused && !exists
            results.append(
                ["probe": label, "destination": destination, "refused": refused, "created": exists]
            )
        }
        report.check(
            "admission refuses absolute outside, traversal and sibling destinations",
            allRefused, results
        )

        let linkParent = hostDirectory + "/m14-probe-parent"
        let linkLeaf = hostDirectory + "/m14-probe-leaf.json"
        let outsideTarget = "/private/tmp"
        let outsideLeaf = outsideTarget + "/m14-probe-target.json"
        for path in [linkParent, linkLeaf] {
            try? FileManager.default.removeItem(atPath: path)
        }
        defer {
            for path in [linkParent, linkLeaf] {
                try? FileManager.default.removeItem(atPath: path)
            }
        }
        try? FileManager.default.createSymbolicLink(
            atPath: linkParent, withDestinationPath: outsideTarget
        )
        try? FileManager.default.createSymbolicLink(
            atPath: linkLeaf, withDestinationPath: outsideLeaf
        )
        func refused(_ body: () throws -> Void) -> Bool {
            do {
                try body()
                return false
            } catch {
                return true
            }
        }
        let parentRefused = refused {
            _ = try root.admit(linkParent + "/leaf.json", purpose: "symlinked parent")
        }
        let leafRefused = refused {
            _ = try root.admit(linkLeaf, purpose: "symlinked leaf")
        }
        let readRefused = refused {
            _ = try root.admitExisting(linkLeaf, purpose: "symlinked read")
        }
        let createdOutside = FileManager.default.fileExists(atPath: outsideLeaf)
        report.check(
            "admission refuses symlinked parent and leaf destinations",
            parentRefused && leafRefused && readRefused && !createdOutside,
            [
                "parentRefused": parentRefused, "leafRefused": leafRefused,
                "readRefused": readRefused, "createdOutside": createdOutside,
            ] as [String: Any]
        )
        let rootRefused = refused {
            _ = try M14GOwnedRoot.load(parent, purpose: "adjacent directory")
        }
        report.check(
            "an adjacent directory without the Python ownership record is refused",
            rootRefused, parent
        )
        report.fields["admissionProbes"] = results
    }

    static func receiptDigests(facts: M14GInterfaceFacts) -> [String: String] {
        var digests: [String: String] = [:]
        for tool in facts.tools {
            let path = tool.installationRoot + "/uv-receipt.toml"
            digests[tool.id] = sha256Hex(path) ?? "missing"
        }
        return digests
    }

    /// Non-destructive adversarial receipts: each call must be refused before any spawn.
    static func adversarialProbes(
        runner: M14GGuardedRunner,
        paths: M14GFixturePaths,
        facts: M14GInterfaceFacts,
        report: HostReport
    ) async {
        let before = runner.spawns
        let refusedBefore = runner.refused.count
        let environment = runner.fixtureRawEnvironment()
        _ = await runner.run(
            executablePath: "/usr/local/bin/uv",
            arguments: ["tool", "dir"],
            environment: environment,
            timeout: 5
        )
        _ = await runner.run(
            executablePath: paths.uvPath,
            arguments: ["tool", "install", "aider-chat"],
            environment: environment,
            timeout: 5
        )
        var poisoned = environment
        poisoned["HTTPS_PROXY"] = facts.proxyURL
        _ = await runner.run(
            executablePath: paths.uvPath,
            arguments: ["tool", "dir"],
            environment: poisoned,
            timeout: 5
        )
        _ = await runner.run(
            executablePath: paths.uvPath,
            arguments: ["tool", "dir"],
            environment: environment,
            timeout: 30
        )
        _ = await runner.run(
            executablePath: "/usr/bin/curl",
            arguments: ["-q", "--noproxy", "*", "https://fixture-index.example.invalid/simple/aider-chat/"],
            environment: M14GGuardedRunner.pypiEnvironment,
            timeout: 8
        )
        var curlEnvironment = M14GGuardedRunner.pypiEnvironment
        curlEnvironment["SSL_CERT_FILE"] = paths.caCertificate
        _ = await runner.run(
            executablePath: "/usr/bin/curl",
            arguments: [
                "-q", "--noproxy", "*", "--proto", "=https", "--silent", "--show-error",
                "--max-time", "8", "--connect-timeout", "8", "--globoff",
                "-H", "Accept: \(PyPIUpdateProbe.simpleMediaType)",
                "-H", "Accept-Encoding: identity",
                "-w", PyPIUpdateProbe.trailerTemplate,
                "https://pypi.org/simple/aider-chat/",
            ],
            environment: curlEnvironment,
            timeout: 8
        )
        _ = await runner.run(
            executablePath: paths.uvPath,
            arguments: Array(facts.tools[0].upgradeArguments.dropFirst()),
            environment: ["UV_NO_CONFIG": "1"],
            currentDirectory: paths.operationBase,
            timeout: 180
        )
        let refusedNow = runner.refused.count - refusedBefore
        report.check(
            "adversarial redirects are refused before any spawn",
            runner.spawns == before && refusedNow == 6,
            [
                "spawnsBefore": before,
                "spawnsAfter": runner.spawns,
                "refusalsRecorded": refusedNow,
                "refusals": runner.refused,
            ]
        )
        report.check(
            "a mutation attempt is recorded and not launched",
            runner.operations == 1
                && (runner.attempts.first?["launched"] as? Bool) == false
                && runner.attempts.first?["reason"] != nil,
            runner.attempts
        )
        report.fields["adversarialRefusals"] = refusedNow
    }
}


// MARK: - Integrated-G acceptance (production ViewModel, real manager, native staging)

enum M14GManifest {
    /// Complete manifest for a bounded disposable tree, without following symlinks.
    static func capture(_ root: String, cap: Int = 4000) throws -> [String: Any] {
        var records: [String: Any] = [:]
        var bytes: Int64 = 0
        var queue = [root]
        while let path = queue.popLast() {
            var info = stat()
            guard records.count < cap, lstat(path, &info) == 0 else {
                throw HostFailure("cannot capture complete fixture manifest: \(path)")
            }
            let relative = path == root ? "." : String(path.dropFirst(root.count + 1))
            let kind = info.st_mode & S_IFMT
            var record: [String: Any] = [
                "device": Int(info.st_dev), "inode": Int(info.st_ino),
                "mode": Int(info.st_mode), "uid": Int(info.st_uid), "gid": Int(info.st_gid),
                "size": Int(info.st_size), "mtime_s": Int(info.st_mtimespec.tv_sec),
                "mtime_ns": Int(info.st_mtimespec.tv_nsec),
            ]
            switch kind {
            case S_IFDIR:
                let children = try FileManager.default.contentsOfDirectory(atPath: path)
                guard records.count + queue.count + children.count < cap else {
                    throw HostFailure("fixture manifest has too many entries: \(root)")
                }
                queue.append(contentsOf: children.map { path + "/" + $0 })
            case S_IFLNK:
                record["target"] = try FileManager.default.destinationOfSymbolicLink(atPath: path)
            case S_IFREG:
                let size = Int64(info.st_size)
                guard (0...(16 << 20)).contains(size), bytes + size <= (128 << 20),
                      let digest = sha256Hex(path)
                else { throw HostFailure("cannot hash fixture manifest file: \(path)") }
                bytes += size
                record["sha256"] = digest
            default:
                throw HostFailure("unexpected file type in fixture manifest: \(path)")
            }
            records[relative] = record
        }
        return records
    }

    static func json(_ manifest: [String: Any]) -> Data {
        (try? JSONSerialization.data(withJSONObject: manifest, options: [.sortedKeys])) ?? Data()
    }

    static func differences(_ before: [String: Any], _ after: [String: Any]) -> [String] {
        var result: [String] = []
        for key in Set(before.keys).union(after.keys).sorted() {
            let lhs = before[key] as? [String: Any]
            let rhs = after[key] as? [String: Any]
            guard let lhs, let rhs else {
                result.append("entry set changed at \(key)")
                continue
            }
            if (try? JSONSerialization.data(withJSONObject: lhs, options: [.sortedKeys]))
                != (try? JSONSerialization.data(withJSONObject: rhs, options: [.sortedKeys]))
            {
                result.append("record changed at \(key)")
            }
        }
        return result
    }
}

enum M14GIntegratedRun {
    static let bundleIdentifierPrefix = "com.agentlens.m14g.fixture"

    static func run(
        session: M14GHostSession,
        root: M14GOwnedRoot,
        registryPath: String,
        report: HostReport,
        serviceConfigPath: String?,
        appEntryPath: String?,
        appSourcePath: String?
    ) async throws {
        report.fields["label"] =
            "integrated M14-G acceptance run: production ViewModel/service, real pinned uv, "
            + "native staging and shipping CLI parity; native Accessibility evidence remains pending"
        report.fields["claims"] = [
            "the seven R12 scenarios driven through the production InventoryService and InventoryViewModel",
            "confirmed real uv tool upgrade/uninstall launches under distinct seatbelt profiles",
            "contained diagnostic version probes, shipping CLI parity and no mutation verb",
            "a staged shipping-SwiftUI app shell with a unique bundle id and the real injected service",
        ]
        report.fields["non_claims"] = [
            "native Accessibility click-through is orchestrator-observed and NOT performed here",
            "no product source, catalogue, grant or configuration is changed by this run",
            "the loopback endpoint is a test-boundary transport substitution, not public reachability",
        ]

        // 1. Fixture contract ---------------------------------------------------------------
        let facts = try M14GInterfaceFacts.load(path: session.interfacePath)
        let integrated = try M14GIntegratedFacts.load(path: session.interfacePath)
        // Foundation's NSHomeDirectory() (used by the product's declared `~/.local/bin` search
        // root) otherwise points at the real account even with HOME overridden. The process-local
        // override is set before any scan, and it never enters the Core manager environment.
        setenv("CFFIXED_USER_HOME", facts.home, 1)
        report.check(
            "the host bound the Python-owned private root before any write or launch",
            root.path == session.root && root.path == facts.root,
            ["root": root.path, "nonce_length": root.nonce.count, "ancestors": root.ancestors.count]
        )
        report.check(
            "session and interface name the same integrated session root",
            facts.root == session.root && physicalPath(facts.root) == facts.root
                && facts.mode == "integrated",
            ["mode": facts.mode]
        )
        report.check(
            "endpoint is the loopback fixture proxy with zero upstream connections",
            facts.loopbackOnly && facts.upstreamConnections == 0
                && facts.proxyURL == "http://127.0.0.1:\(session.proxyPort)"
                && facts.endpointHosts == ["pypi.org", "fixture-index.example.invalid"],
            ["proxyURL": facts.proxyURL, "hosts": facts.endpointHosts]
        )
        report.check(
            "pinned real uv is the staged binary inside the owned root",
            facts.personalUVUsed == false
                && facts.uvSHA256
                    == "4ff271e49765b1d8ed72cfbf720401941efccac6b2997ce87bb05ee790312ab3"
                && isWithin(facts.uvPath, facts.root)
                && isRegularFile(facts.uvPath)
                && !isSymlink(facts.uvPath)
                && sha256Hex(facts.uvPath) == facts.uvSHA256,
            ["uv": facts.uvPath, "sha256": facts.uvSHA256, "version": facts.uvVersionLine]
        )
        report.check(
            "both scratch seatbelt profiles are the recorded regular files",
            [facts.networkProfile, facts.offlineProfile].allSatisfy {
                isWithin($0.path, facts.root) && isRegularFile($0.path) && !isSymlink($0.path)
                    && sha256Hex($0.path) == $0.sha256
            },
            [facts.networkProfile.path, facts.offlineProfile.path]
        )
        report.check(
            "scratch CA is the recorded regular file",
            isWithin(facts.caCertificate, facts.root) && isRegularFile(facts.caCertificate)
                && !isSymlink(facts.caCertificate)
                && sha256Hex(facts.caCertificate) == facts.caSHA256,
            facts.caCertificate
        )
        report.check(
            "interface binds the exact short fixture roots",
            facts.binRoot == facts.root + "/L/m/bin"
                && facts.toolsRoot == facts.root + "/L/m/tools"
                && facts.tools.allSatisfy { $0.managedShimRoot == facts.binRoot },
            [facts.home, facts.tmp, facts.binRoot, facts.toolsRoot]
        )
        var launcherGatePassed = true
        for tool in facts.tools {
            let expectedInterpreter = tool.installationRoot + "/bin/python"
            let launcherPath = tool.installationRoot + "/bin/" + tool.executable
            let header = firstLine(ofFile: launcherPath)
            let direct = header == "#!" + expectedInterpreter
            let lengthOK = tool.launcherBytes <= facts.launcherLimit
                && tool.launcherInterpreter == expectedInterpreter
                && expectedInterpreter.utf8.count == tool.launcherBytes
            report.check(
                "\(tool.id) installed console script is the direct \(facts.launcherLimit)-byte launcher",
                direct && lengthOK,
                ["firstLine": header.map { $0 as Any } ?? NSNull(), "bytes": tool.launcherBytes]
            )
            let versionsOK = (PEP440Version(tool.installedVersion).map { installed in
                (PEP440Version(tool.compatibleVersion).map { compatible in
                    installed < compatible
                } ?? false)
            } ?? false)
            report.check(
                "\(tool.id) versions/requires-python/index facts are the bound fixture facts",
                versionsOK
                    && tool.incompatibleRequiresPython.contains("3.99")
                    && tool.expectedIndexURL == "https://pypi.org/simple"
                    && tool.expectedIndexCount == 1 && tool.expectedDirectURL == false
                    && tool.expectedBaseInterpreterRealpath == facts.basePythonRealpath,
                ["installed": tool.installedVersion, "compatible": tool.compatibleVersion]
            )
            if !(direct && lengthOK) { launcherGatePassed = false }
        }
        guard launcherGatePassed else {
            throw HostRefusal("an unsupported positive launcher layout reached the host")
        }
        report.check(
            "the shipping CLI is a read-only physical executable outside the owned root",
            isRegularFile(integrated.cliPath) && !isSymlink(integrated.cliPath)
                && physicalPath(integrated.cliPath) == integrated.cliPath
                && !isWithin(integrated.cliPath, facts.root)
                && sha256Hex(integrated.cliPath) == integrated.cliSHA256,
            ["cli": integrated.cliPath, "sha256": integrated.cliSHA256]
        )
        report.check(
            "pip, pipx, shadow and seed scopes are the bound physical scratch trees",
            [integrated.pip.environment, integrated.pipx.environment,
             integrated.sentinelEnvironment,
             integrated.seeds["unknown"]?.environment ?? "",
             integrated.seeds["custom"]?.environment ?? "",
             integrated.seeds["direct"]?.environment ?? ""].allSatisfy {
                $0.hasPrefix(facts.root + "/") && isDirectory($0) && physicalPath($0) == $0
            }
                && isSymlink(integrated.shadowAider) && isSymlink(integrated.shadowHermes)
                && isDirectory(integrated.sentinelEnvironment),
            [integrated.pip.environment, integrated.pipx.environment, integrated.shadowAider]
        )
        guard !report.failed else { throw HostRefusal("the verified fixture inputs disagree") }

        // 2. Scratch state and staged artifacts ---------------------------------------------
        let hostDirectory = try root.admitDirectory(
            facts.root + "/host", purpose: "fixture host directory"
        )
        let cachePath = try root.admitDirectory(
            hostDirectory + "/cache", purpose: "scratch PyPI cache root"
        )
        let operationBase = try root.admitDirectory(
            hostDirectory + "/operation", purpose: "scratch operation root"
        )
        let paths = M14GFixturePaths(
            root: facts.root,
            home: facts.home,
            tmp: facts.tmp,
            binRoot: facts.binRoot,
            toolsRoot: facts.toolsRoot,
            uvDirectory: facts.uvDirectory,
            uvPath: facts.uvPath,
            uvSHA256: facts.uvSHA256,
            registryPath: registryPath,
            cachePath: cachePath,
            operationBase: operationBase,
            currentDirectory: facts.home,
            networkProfile: facts.networkProfile,
            offlineProfile: facts.offlineProfile,
            proxyURL: facts.proxyURL,
            proxyPort: session.proxyPort,
            caCertificate: facts.caCertificate,
            caSHA256: facts.caSHA256,
            baseInterpreter: facts.basePythonRealpath
        )
        // The broker mailbox is created inside the owned root and bound to this session before
        // the service config that names it is written.
        let interfaceSHA256 = sha256Hex(session.interfacePath) ?? ""
        let mailbox = try M14GMailbox.prepare(
            root: root, hostDirectory: hostDirectory, sessionID: session.sessionID,
            runID: M14GWire.randomHex(8)
        )
        let admittedConfig = try serviceConfigPath.map {
            try root.admit($0, purpose: "service config")
        }
        let admittedEntry = try appEntryPath.map {
            try root.admit($0, purpose: "staged app entry")
        }
        var derivative: (derived: String, original: Data)? = nil
        if let admittedEntry, let appSourcePath {
            let source = M14GIntegratedRun.repoRelative(appSourcePath)
            guard isLexicallyNormalized(source), physicalPath(source) == source,
                  isRegularFile(source), !isSymlink(source)
            else { throw HostRefusal("the shipping app source is not a physical regular file") }
            guard let original = try? Data(contentsOf: URL(fileURLWithPath: source)) else {
                throw HostRefusal("cannot read the shipping app source")
            }
            derivative = (
                try root.admit(
                    (admittedEntry as NSString).deletingLastPathComponent
                        + "/AgentLensApp.entryless.swift",
                    purpose: "staged entryless app source"
                ),
                original
            )
        }
        let outputPaths = [report.admittedDestination, admittedConfig, admittedEntry, derivative?.derived]
            .compactMap { $0 }
        guard Set(outputPaths).count == outputPaths.count else {
            throw HostRefusal("the requested output paths must be distinct")
        }
        if let admittedConfig {
            try root.writeNew(
                M14GHostRun.serviceConfigJSON(
                    paths: paths, registryPath: registryPath, facts: facts, session: session,
                    mailbox: mailbox, interfaceSHA256: interfaceSHA256
                ),
                to: admittedConfig, purpose: "service config"
            )
            report.fields["serviceConfig"] = admittedConfig
        }
        if let admittedEntry {
            try root.writeNew(
                Data(M14GStagedEntry.source.utf8), to: admittedEntry, purpose: "staged app entry"
            )
            report.fields["stagedAppEntry"] = admittedEntry
            if let derivative {
                try root.writeNew(
                    M14GStagedEntry.entrylessAppSource(from: derivative.original),
                    to: derivative.derived, purpose: "staged entryless app source"
                )
                report.fields["stagedAppEntrylessSource"] = derivative.derived
            }
        }

        // 3. Native staging (built and observed later; never opened by this run) ------------
        let native = try M14GIntegratedRun.stageNativeApp(
            root: root,
            facts: facts,
            session: session,
            hostDirectory: hostDirectory,
            appSourcePath: appSourcePath,
            hostExecutable: hostExecutablePath(),
            serviceConfigPath: admittedConfig ?? (facts.root + "/host/service-config.json"),
            mailbox: mailbox
        )
        report.fields["nativeStaging"] = native.summary
        report.check(
            "the staged native app shell carries a unique fixture bundle id and the real service config",
            native.bundleIdentifier.hasPrefix(M14GIntegratedRun.bundleIdentifierPrefix + ".")
                && native.bundleIdentifier != "com.agentlens.app"
                && isDirectory(native.bundlePath)
                && isRegularFile(native.bundlePath + "/Contents/Info.plist")
                && isRegularFile(native.buildScript)
                && isRegularFile(native.launchScript)
                && admittedConfig != nil,
            native.summary
        )
        report.check(
            "the staged app is left unopened for orchestrator observation",
            !FileManager.default.fileExists(atPath: native.bundlePath + "/Contents/MacOS/AgentLensApp")
                || native.notLaunched,
            ["notLaunched": native.notLaunched, "launchScript": native.launchScript]
        )

        // 4. The real guarded service ------------------------------------------------------
        let runner = try M14GGuardedRunner(
            paths: paths, root: root, baseInterpreter: facts.basePythonRealpath
        )
        let versionQuery: @Sendable (
            String, ShellEnvironment, TimeInterval, VersionQuerySpecification
        ) -> String? = { executable, environment, timeout, specification in
            runner.guardedVersionQuery(
                executablePath: executable,
                environment: environment,
                timeout: timeout,
                specification: specification
            )
        }
        runner.approvedScopes = [(facts.toolsRoot, facts.binRoot)]
            + integrated.seeds.values.map {
                ((($0.environment as NSString).deletingLastPathComponent), $0.bin)
            }
        let definitions = try M14GFixtureService.definitions(registryPath: registryPath)
        let mainEnvironment = M14GFixtureService.environment(paths)
        let service = M14GFixtureService.makeService(
            paths: paths,
            definitions: definitions,
            environment: mainEnvironment,
            runner: runner,
            versionQuery: versionQuery
        )
        let viewModel = await MainActor.run { InventoryViewModel(service: service) }
        report.fields["environment"] = [
            "PATH": paths.fixturePATH,
            "HOME": paths.home,
            "TMPDIR": paths.tmp,
            "diagnosticVersionQueriesSandboxed": true,
        ]
        let registryBefore = sha256Hex(registryPath)
        let uvBefore = sha256Hex(facts.uvPath)

        // 5. Read-only CLI parity before any mutation --------------------------------------
        try await cliParityUvPhase(
            report: report,
            runner: runner,
            facts: facts,
            integrated: integrated,
            paths: paths,
            root: root
        )

        // 6. Both per-tool end-to-end lifecycles --------------------------------------------
        await viewModel.launch()
        let launchCount = await MainActor.run { viewModel.snapshot?.entries.count }
        let launchIDs = await MainActor.run { viewModel.snapshot?.entries.map(\.registryID) ?? [] }
        report.check(
            "the production view model launched a local inventory from the fixture environment",
            launchCount == 2,
            launchIDs
        )
        // The sibling trees are captured before aider's whole update+uninstall lifecycle and
        // compared immediately after it, while hermes, the pip venv, the pipx venv and the sentinel
        // still exist. Content, inode, exact mtime, mode and size are all compared.
        let crossPaths: [(String, String)] = [
            ("hermes", facts.tools[1].installationRoot),
            ("pipVenv", integrated.pip.environment),
            ("pipxVenv", integrated.pipx.environment),
            ("sentinel", integrated.sentinelEnvironment),
            ("sentinelShim", integrated.sentinelShim),
        ]
        let crossBefore = Dictionary(uniqueKeysWithValues: try crossPaths.map {
            ($0.0, try M14GManifest.capture($0.1))
        })
        var lifecycles: [String: Any] = [:]
        for tool in facts.tools {
            let lifecycle = try await runLifecycle(
                tool: tool,
                viewModel: viewModel,
                runner: runner,
                facts: facts,
                integrated: integrated,
                paths: paths,
                report: report
            )
            lifecycles[tool.id] = lifecycle
            if tool.id == "aider" {
                var differences: [String: [String]] = [:]
                var summary: [String: Any] = [:]
                for (label, path) in crossPaths {
                    let after = try M14GManifest.capture(path)
                    let changes = M14GManifest.differences(crossBefore[label] ?? [:], after)
                    differences[label] = changes
                    summary[label] = [
                        "path": path,
                        "entriesBefore": crossBefore[label]?.count ?? 0,
                        "entriesAfter": after.count,
                        "changes": changes.prefix(8).map { $0 },
                    ]
                }
                report.fields["crossEnvironment"] = summary
                report.check(
                    "aider's update and uninstall left every sibling uv, pip, pipx and sentinel tree byte-identical",
                    differences.values.allSatisfy(\.isEmpty),
                    summary
                )
                try await crossTargetPhase(service: service, facts: facts, report: report)
            }
        }
        report.fields["lifecycles"] = lifecycles

        // 8. Provenance truthfulness -------------------------------------------------------
        try await provenancePhase(
            report: report,
            runner: runner,
            facts: facts,
            integrated: integrated,
            paths: paths,
            serviceFactory: { environment in
                M14GFixtureService.makeService(
                    paths: paths,
                    definitions: definitions,
                    environment: environment,
                    runner: runner,
                    versionQuery: versionQuery
                )
            }
        )

        // 9. uv vs pip ownership -----------------------------------------------------------
        try await pipPhase(
            report: report,
            runner: runner,
            facts: facts,
            integrated: integrated,
            paths: paths,
            definitions: definitions,
            versionQuery: versionQuery
        )

        // 10. Hostile ambient overrides ----------------------------------------------------
        try await hostilePhase(
            report: report,
            runner: runner,
            facts: facts,
            integrated: integrated,
            paths: paths,
            definitions: definitions,
            versionQuery: versionQuery
        )

        // 11. Offline local inventory ------------------------------------------------------
        try await offlinePhase(
            report: report,
            runner: runner,
            facts: facts,
            integrated: integrated,
            paths: paths,
            root: root,
            session: session,
            service: service,
            viewModel: viewModel
        )

        // 12. Final read-only proofs -------------------------------------------------------
        report.check(
            "the product catalogue was not written by the integrated run",
            sha256Hex(registryPath) == registryBefore,
            ["before": registryBefore ?? NSNull(), "after": sha256Hex(registryPath) ?? NSNull()]
                as [String: Any]
        )
        report.check(
            "the staged uv binary is unchanged and still the pinned digest",
            sha256Hex(facts.uvPath) == uvBefore && uvBefore == facts.uvSHA256, uvBefore
        )
        report.check(
            "no mutation left a live fixture uv tool environment",
            facts.tools.allSatisfy { tool in
                !FileManager.default.fileExists(atPath: tool.installationRoot)
                    && tool.entryPoints.allSatisfy {
                        !FileManager.default.fileExists(atPath: facts.binRoot + "/" + $0)
                    }
            },
            facts.tools.map { $0.installationRoot }
        )
        report.check(
            "the host created no stop file and left the session to the operator",
            !FileManager.default.fileExists(atPath: session.stopPath), session.stopPath
        )
        report.check(
            "the fixture had no outbound upstream connection",
            facts.upstreamConnections == 0,
            facts.upstreamConnections
        )
        for launch in runner.launches { report.step(launch) }
        report.fields["runner"] = [
            "spawns": runner.spawns,
            "uvQueries": runner.queryCountSnapshot,
            "pypiTransports": runner.transportCountSnapshot,
            "operationAttempts": runner.attempts,
            "refusals": runner.refused,
        ]
    }

    static func repoRelative(_ path: String) -> String {
        path.hasPrefix("/")
            ? path
            : FileManager.default.currentDirectoryPath + "/" + path
    }

    static func crossTargetPhase(
        service: InventoryService, facts: M14GInterfaceFacts, report: HostReport
    ) async throws {
        let shim = facts.binRoot + "/aider"
        guard let hermes = facts.tools.first(where: { $0.id == "hermes" }) else {
            throw HostRefusal("the cross-target witness requires the Hermes fixture")
        }
        let liveTarget = hermes.installationRoot + "/bin/hermes"
        guard let physicalTarget = physicalPath(liveTarget), isRegularFile(physicalTarget) else {
            throw HostRefusal("the cross-target witness requires the live Hermes launcher")
        }
        var info = stat()
        guard lstat(shim, &info) != 0, errno == ENOENT else {
            throw HostRefusal("the cross-target witness requires an unused Aider shim slot")
        }
        try FileManager.default.createSymbolicLink(atPath: shim, withDestinationPath: liveTarget)
        defer { try? FileManager.default.removeItem(atPath: shim) }
        let snapshot = try await service.localSnapshot()
        guard let entry = snapshot.entries.first(where: { $0.registryID == "aider" }) else {
            throw HostFailure("the cross-target witness did not produce an Aider diagnostic")
        }
        let outcome = await service.verifyingOwnership(of: entry)
        let verifiedManager = outcome.verifiedInstallation?.manager
        let pickedTarget = entry.diagnostic.detectedTool.resolvedPath
        report.check(
            "the Aider selection points to the live Hermes launcher and cannot verify as uv",
            entry.diagnostic.detectedTool.entryPath.map { sameFile($0, shim) } == true
                && pickedTarget.map { sameFile($0, physicalTarget) } == true
                && verifiedManager != .uvTool,
            [
                "shim": shim,
                "expectedTarget": physicalTarget,
                "selectedTarget": pickedTarget ?? "missing",
                "verifiedManager": verifiedManager?.rawValue ?? "none",
            ]
        )
    }

    // MARK: Per-tool lifecycle

    static func runLifecycle(
        tool: M14GToolFacts,
        viewModel: InventoryViewModel,
        runner: M14GGuardedRunner,
        facts: M14GInterfaceFacts,
        integrated: M14GIntegratedFacts,
        paths: M14GFixturePaths,
        report: HostReport
    ) async throws -> [String: Any] {
        var evidence: [String: Any] = ["tool": tool.id, "package": tool.package]
        await MainActor.run { viewModel.select(registryID: tool.id) }
        await viewModel.checkForUpdates()
        guard let first = await MainActor.run(body: {
            viewModel.snapshot?.entries.first(where: { $0.registryID == tool.id })
        }) else {
            report.check("\(tool.id) is present after check-for-updates", false, "")
            return evidence
        }
        if case .updateAvailable(let installed, let latest)? = first.updateStatus {
            report.check(
                "\(tool.id) live probe offers the compatible release and skips the incompatible one",
                versionEquals(installed.text, tool.installedVersion)
                    && versionEquals(latest.text, tool.compatibleVersion),
                ["installed": installed.text, "latest": latest.text]
            )
        } else {
            report.check(
                "\(tool.id) live probe offers the compatible release", false,
                String(describing: first.updateStatus)
            )
        }
        // The published uv Update route requires the exact verification of this selection.
        await viewModel.verifySelectedInstallation()
        let cache = PyPIUpdateMetadataCache(updateCacheURL: paths.updateCacheURL, now: { Date() })
        let interpreter = PyPIUpdateProbe.interpreterCacheKey(facts.basePythonVersion)
        let otherTool = facts.tools.first { $0.id != tool.id }
        guard let otherTool else { throw HostRefusal("the sibling cache project is missing") }
        let targetBefore = cache.lookup(project: tool.package, interpreter: interpreter)
        // Hermes runs after Aider is removed. Give it the same nonempty sibling fact to preserve
        // even when no longer possible to rediscover the absent Aider through Check Updates.
        var seededSibling = false
        if cache.lookup(project: otherTool.package, interpreter: interpreter) == nil {
            seededSibling = cache.save([
                PyPICachedFacts(
                    project: otherTool.package, interpreter: interpreter, observedAt: Date(),
                    facts: PyPIProjectFacts(
                        project: otherTool.package,
                        releases: [
                            PyPIReleaseFact(
                                version: otherTool.compatibleVersion,
                                files: [PyPIReleaseFileFact(
                                    requiresPython: nil, requirementInvalid: false
                                )]
                            ),
                        ]
                    )
                ),
            ])
        }
        let siblingBefore = cache.lookup(project: otherTool.package, interpreter: interpreter)
        report.check(
            "\(tool.id) Update has live target cache facts and a nonempty sibling witness",
            targetBefore != nil && siblingBefore != nil,
            ["document": cache.fileURL.path, "target": targetBefore?.project ?? "missing",
             "sibling": siblingBefore?.project ?? "missing", "seededSibling": seededSibling]
        )
        let receiptBefore = receiptDigest(tool: tool)
        let shimPaths = tool.entryPoints.map { facts.binRoot + "/" + $0 }
        func shimManifest() throws -> [Data] {
            try shimPaths.map { M14GManifest.json(try M14GManifest.capture($0)) }
        }
        let shimsBefore = try shimManifest()
        let attemptsBefore = runner.attempts.count

        // Preview, then Cancel with nothing changed.
        await viewModel.prepareSelectedUpdate()
        let retiredToken = await MainActor.run { viewModel.updatePresentationToken }
        let preparation = await MainActor.run { viewModel.updatePreparation }
        var previewFacts: [String: Any] = [:]
        if case .uvTool(let preparation)? = preparation, let token = retiredToken {
            let preview = preparation.preview
            previewFacts = [
                "targetVersion": preview.targetVersion,
                "installedVersion": preview.installedVersion,
                "arguments": preview.arguments,
                "executablePath": preview.executablePath,
                "timeoutSeconds": preview.timeoutSeconds,
                "index": preview.index,
                "workingDirectory": preview.workingDirectory,
                "managedShimNames": preview.managedShimNames,
            ]
            report.check(
                "\(tool.id) production preview binds the frozen upgrade vector and compatible target",
                argumentsMatch(
                    preview.arguments, Array(tool.upgradeArguments.dropFirst()),
                    pythonRealpath: facts.basePythonRealpath
                )
                    && sameFile(preview.executablePath, facts.uvPath)
                    && preview.timeoutSeconds == 180
                    && versionEquals(preview.targetVersion, tool.compatibleVersion)
                    && versionEquals(preview.installedVersion, tool.installedVersion)
                    && preview.index == facts.publicIndex
                    && sameFile(preview.baseInterpreterPath, facts.basePythonRealpath)
                    && sameFile(preview.installationRoot, tool.installationRoot)
                    && preview.managedShimNames.sorted() == tool.entryPoints.sorted()
                    && isWithinResolved(preview.workingDirectory, paths.operationBase),
                previewFacts
            )
            await viewModel.cancelUpdate(presenting: token)
            let cancelCleared = await MainActor.run {
                viewModel.updatePreparation == nil
                    && viewModel.updatePreview == nil
                    && viewModel.updateOutcome == nil
            }
            let shimsAfterCancel = try shimManifest()
            report.check(
                "\(tool.id) Cancel released the preview with zero mutation",
                cancelCleared
                    && runner.attempts.count == attemptsBefore
                    && receiptDigest(tool: tool) == receiptBefore
                    && shimPaths.allSatisfy { isSymlink($0) }
                    && shimsAfterCancel == shimsBefore
                    && targetBefore != nil
                    && cache.lookup(project: tool.package, interpreter: interpreter) == targetBefore,
                ["attempts": runner.attempts.count - attemptsBefore]
            )
        } else {
            report.check("\(tool.id) production preview is available", false,
                         String(describing: await MainActor.run { viewModel.updateUnavailableReason }))
        }

        // A retired presentation token can never confirm a replacement.
        await viewModel.prepareSelectedUpdate()
        let liveToken = await MainActor.run { viewModel.updatePresentationToken }
        if let retiredToken {
            await viewModel.confirmSelectedUpdate(presenting: retiredToken)
        }
        report.check(
            "\(tool.id) a stale confirmation token launched nothing",
            retiredToken != nil && runner.attempts.count == attemptsBefore
                && targetBefore != nil
                && cache.lookup(project: tool.package, interpreter: interpreter) == targetBefore,
            ["attempts": runner.attempts.count - attemptsBefore]
        )
        guard let liveToken else {
            report.check("\(tool.id) replacement preview minted a fresh presentation token", false, "")
            return evidence
        }
        report.check(
            "\(tool.id) replacement preview minted a fresh presentation token",
            retiredToken != nil && retiredToken != liveToken,
            ["retired": retiredToken.map { String(describing: $0) } ?? "nil",
                 "live": String(describing: liveToken)]
        )

        // Confirm the real upgrade.
        await viewModel.confirmSelectedUpdate(presenting: liveToken)
        let outcome: UvToolUpdateOutcome? = await MainActor.run {
            if case .uvTool(let value)? = viewModel.updateOutcome { return value }
            return nil
        }
        let attemptsAfter = runner.attempts.count
        let launches = runner.launches
        let mutation = attemptsAfter > attemptsBefore
            ? runner.attempts[attemptsBefore] : nil
        if let outcome {
            report.check(
                "\(tool.id) confirmed Update Succeeded with exit 0 and a newer installed version",
                outcome.state == .succeeded && outcome.exitStatus == 0 && outcome.processStarted
                    && outcome.reconciliation?.advance == .newer
                    && versionEquals(outcome.reconciliation?.afterVersion ?? "", tool.compatibleVersion),
                [
                    "state": outcome.state.rawValue,
                    "exitStatus": outcome.exitStatus ?? -1,
                    "afterVersion": outcome.reconciliation?.afterVersion ?? "nil",
                    "message": outcome.message ?? "",
                ]
            )
            report.check(
                "\(tool.id) exactly one guarded upgrade launched with the frozen argv/environment",
                attemptsAfter == attemptsBefore + 1
                    && (mutation?["launched"] as? Bool) == true
                    && argumentsMatch(
                        (mutation?["argv"] as? [String]) ?? [],
                        Array(tool.upgradeArguments.dropFirst()),
                        pythonRealpath: facts.basePythonRealpath
                    )
                    && (mutation?["coreEnvironment"] as? [String: String])
                        == runner.expectedCoreMutationEnvironment(
                            cwd: (mutation?["currentDirectory"] as? String) ?? "",
                            offline: false
                        )
                    && launches.contains {
                        ($0["kind"] as? String) == "uv-mutation"
                            && ($0["profile"] as? String) == facts.networkProfile.path
                    },
                mutation ?? [:]
            )
        } else {
            report.check("\(tool.id) confirmed Update produced a uv outcome", false,
                         String(describing: await MainActor.run { viewModel.updateOutcome }))
        }
        let targetAfter = cache.lookup(project: tool.package, interpreter: interpreter)
        let siblingAfter = cache.lookup(project: otherTool.package, interpreter: interpreter)
        report.check(
            "\(tool.id) update evicted only its own cached PyPI project",
            targetBefore != nil && targetAfter == nil
                && siblingBefore != nil && siblingAfter == siblingBefore,
            [
                "before": [targetBefore?.project, siblingBefore?.project].compactMap { $0 }.sorted(),
                "after": [targetAfter?.project, siblingAfter?.project].compactMap { $0 }.sorted(),
                "siblingFactsUnchanged": siblingBefore != nil && siblingAfter == siblingBefore,
            ]
        )
        report.check(
            "\(tool.id) upgraded receipt, shims and environment survived confirmation",
            receiptDigest(tool: tool) != receiptBefore
                && tool.entryPoints.map { facts.binRoot + "/" + $0 }.allSatisfy { isSymlink($0) }
                && isDirectory(tool.installationRoot),
            ["receiptBefore": receiptBefore, "receiptAfter": receiptDigest(tool: tool)]
        )
        let updatedEntry = await MainActor.run {
            viewModel.snapshot?.entries.first(where: { $0.registryID == tool.id })
        }
        report.check(
            "\(tool.id) the post-confirm inventory shows the compatible version",
            updatedEntry?.diagnostic.detectedTool.version.map { versionEquals($0, tool.compatibleVersion) }
                ?? false,
            updatedEntry?.diagnostic.detectedTool.version ?? "nil"
        )

        // The compatible release is now installed; only the incompatible newer one is left.
        await viewModel.checkForUpdates()
        let incompatibleEntry = await MainActor.run {
            viewModel.snapshot?.entries.first(where: { $0.registryID == tool.id })
        }
        var incompatibleReason: UnknownReason?
        if case .unknown(_, let reason)? = incompatibleEntry?.updateStatus {
            incompatibleReason = reason
        }
        report.check(
            "\(tool.id) requires-python reports pythonInterpreterIncompatible, never a newer install",
            incompatibleReason == .pythonInterpreterIncompatible,
            String(describing: incompatibleEntry?.updateStatus)
        )

        // Unavailable eligible registry stays unknown. The six-hour candidate cache is cleared
        // first so this phase exercises the live fetch rather than a still-valid cached fact.
        await viewModel.clearCachedMetadata()
        let transportBefore = runner.transportCountSnapshot
        _ = try await control(
            root: try M14GOwnedRoot.load(facts.root, purpose: "unavailable registry control"),
            sessionDirectory: facts.root + "/host",
            sequence: 101 + (tool.id == "aider" ? 0 : 10),
            payload: ["unavailable": ["pypi.org": [tool.package]]]
        )
        await viewModel.checkForUpdates()
        let unavailableEntry = await MainActor.run {
            viewModel.snapshot?.entries.first(where: { $0.registryID == tool.id })
        }
        var unavailableReason: UnknownReason?
        if case .unknown(_, let reason)? = unavailableEntry?.updateStatus {
            unavailableReason = reason
        }
        report.check(
            "\(tool.id) an unavailable eligible registry stays unknown with no cached fact",
            unavailableReason == .probeFailed
                && runner.transportCountSnapshot > transportBefore,
            [
                "reason": unavailableReason.map { String(describing: $0) } ?? "nil",
                "transports": runner.transportCountSnapshot - transportBefore,
            ]
        )
        _ = try await control(
            root: try M14GOwnedRoot.load(facts.root, purpose: "restore registry"),
            sessionDirectory: facts.root + "/host",
            sequence: 102 + (tool.id == "aider" ? 0 : 10),
            payload: ["unavailable": ["pypi.org": []]]
        )

        // Fresh rescan, then verified ownership of the compatible version.
        await viewModel.rescan()
        await viewModel.verifySelectedInstallation()
        let verifiedEntry = await MainActor.run {
            viewModel.snapshot?.entries.first(where: { $0.registryID == tool.id })
        }
        if case .verified(let installation)? = verifiedEntry?.ownership?.outcome {
            report.check(
                "\(tool.id) post-upgrade rescan verifies the uv tool at the compatible version",
                installation.manager == .uvTool
                    && installation.pythonEnvironment.map {
                        versionEquals($0.installedVersion, tool.compatibleVersion)
                    } == true,
                [
                    "manager": installation.manager.rawValue,
                    "version": installation.pythonEnvironment?.installedVersion ?? "nil",
                ]
            )
        } else {
            report.check("\(tool.id) post-upgrade rescan verifies the uv tool", false,
                         String(describing: verifiedEntry?.ownership?.outcome))
        }

        // Uninstall: preview, Cancel unchanged, then Confirm. The confirmation-route predicate
        // needs the freshly published verification of the same selection.
        await viewModel.verifySelectedInstallation()
        let uninstallAttemptsBefore = runner.attempts.count
        let receiptAtUninstall = receiptDigest(tool: tool)
        let shimsAtUninstall = try shimManifest()
        await viewModel.prepareSelectedUninstall()
        let uninstallToken = await MainActor.run { viewModel.uninstallPresentationToken }
        let uninstallPreparation = await MainActor.run { viewModel.uninstallPreparation }
        if case .uvTool(let preparation)? = uninstallPreparation, let uninstallToken {
            let preview = preparation.preview
            report.check(
                "\(tool.id) production Uninstall preview binds the exact offline vector and every shim",
                preview.arguments == Array(tool.uninstallArguments.dropFirst())
                    && sameFile(preview.executablePath, facts.uvPath)
                    && preview.timeoutSeconds == 60
                    && preview.packageName == tool.package
                    && sameFile(preview.installationRoot, tool.installationRoot)
                    && preview.managedShimNames.sorted() == tool.entryPoints.sorted(),
                [
                    "arguments": preview.arguments,
                    "managedShimNames": preview.managedShimNames,
                ]
            )
            await viewModel.cancelUninstall(presenting: uninstallToken)
            let uninstallCancelCleared = await MainActor.run {
                viewModel.uninstallPreparation == nil && viewModel.uninstallPreview == nil
            }
            let shimsAfterCancel = try shimManifest()
            report.check(
                "\(tool.id) Uninstall Cancel released the preview with zero mutation",
                uninstallCancelCleared
                    && runner.attempts.count == uninstallAttemptsBefore
                    && receiptDigest(tool: tool) == receiptAtUninstall
                    && shimPaths.allSatisfy { isSymlink($0) }
                    && shimsAfterCancel == shimsAtUninstall
                    && isDirectory(tool.installationRoot),
                ["attempts": runner.attempts.count - uninstallAttemptsBefore]
            )
        } else {
            report.check("\(tool.id) production Uninstall preview is available", false,
                         String(describing: await MainActor.run { viewModel.uninstallUnavailableReason }))
        }
        await viewModel.prepareSelectedUninstall()
        guard let uninstallToken2 = await MainActor.run(body: { viewModel.uninstallPresentationToken })
        else {
            report.check("\(tool.id) replacement Uninstall preview minted a token", false, "")
            return evidence
        }
        await viewModel.confirmSelectedUninstall(presenting: uninstallToken2)
        let uninstallOutcome: UvToolUninstallOutcome? = await MainActor.run {
            if case .uvTool(let value)? = viewModel.uninstallOutcome { return value }
            return nil
        }
        let uninstallMutation = runner.attempts.count > uninstallAttemptsBefore
            ? runner.attempts[uninstallAttemptsBefore] : nil
        if let uninstallOutcome {
            report.check(
                "\(tool.id) confirmed Uninstall Succeeded, exit 0, environment absent, all shims gone",
                uninstallOutcome.state == .succeeded && uninstallOutcome.exitStatus == 0
                    && uninstallOutcome.processStarted
                    && uninstallOutcome.reconciliation?.environmentAbsent == true
                    && uninstallOutcome.reconciliation?.remainingShims.isEmpty == true
                    && !isDirectory(tool.installationRoot)
                    && tool.entryPoints.allSatisfy {
                        !FileManager.default.fileExists(atPath: facts.binRoot + "/" + $0)
                    },
                [
                    "state": uninstallOutcome.state.rawValue,
                    "exitStatus": uninstallOutcome.exitStatus ?? -1,
                    "remainingShims": uninstallOutcome.reconciliation?.remainingShims ?? [],
                ]
            )
            report.check(
                "\(tool.id) exactly one guarded uninstall launched under the offline profile",
                runner.attempts.count == uninstallAttemptsBefore + 1
                    && (uninstallMutation?["launched"] as? Bool) == true
                    && (uninstallMutation?["argv"] as? [String])
                        == Array(tool.uninstallArguments.dropFirst())
                    && (uninstallMutation?["coreEnvironment"] as? [String: String])
                        == runner.expectedCoreMutationEnvironment(
                            cwd: (uninstallMutation?["currentDirectory"] as? String) ?? "",
                            offline: true
                        )
                    && runner.launches.contains {
                        ($0["kind"] as? String) == "uv-mutation"
                            && ($0["profile"] as? String) == facts.offlineProfile.path
                    },
                uninstallMutation ?? [:]
            )
            let remaining = uninstallOutcome.reconciliation?.remainingExecutablePath
            report.check(
                "\(tool.id) the foreign shadow copy is disclosed, not deleted",
                remaining != nil
                    && (tool.id == "aider"
                        ? sameFile(remaining!, integrated.shadowAider)
                        : sameFile(remaining!, integrated.shadowHermes)),
                ["remaining": remaining ?? "nil"]
            )
        } else {
            report.check("\(tool.id) confirmed Uninstall produced a uv outcome", false,
                         String(describing: await MainActor.run { viewModel.uninstallOutcome }))
        }
        await viewModel.rescan()
        let afterRemoval = await MainActor.run {
            viewModel.snapshot?.entries.first(where: { $0.registryID == tool.id })
        }
        report.check(
            "\(tool.id) post-removal rescan reports the remaining foreign copy, never 'verified uv'",
            afterRemoval?.diagnostic.detectedTool.state == .installedNotOnPath
                && afterRemoval?.diagnostic.detectedTool.entryPath != nil,
            [
                "state": afterRemoval?.diagnostic.detectedTool.state.rawValue ?? "nil",
                "entryPath": afterRemoval?.diagnostic.detectedTool.entryPath ?? "nil",
            ] as [String: Any]
        )
        evidence["preview"] = previewFacts
        evidence["mutation"] = mutation ?? [:]
        evidence["uninstallMutation"] = uninstallMutation ?? [:]
        evidence["afterRemovalState"] =
            afterRemoval?.diagnostic.detectedTool.state.rawValue ?? "nil"
        return evidence
    }

    // MARK: Helpers

    static func receiptDigest(tool: M14GToolFacts) -> String {
        sha256Hex(tool.installationRoot + "/uv-receipt.toml") ?? "missing"
    }

    static func control(
        root: M14GOwnedRoot,
        sessionDirectory: String,
        sequence: Int,
        payload: [String: Any]
    ) async throws -> [String: Any] {
        var document = payload
        document["kind"] = "agent-lens-m14-host-control"
        document["seq"] = sequence
        let path = try root.admit(
            sessionDirectory + "/control-\(sequence).json", purpose: "host control"
        )
        let data = try JSONSerialization.data(withJSONObject: document, options: [.sortedKeys])
        try root.writeNew(data, to: path, purpose: "host control")
        let ackPath = sessionDirectory + "/control-\(sequence).ack.json"
        let deadline = Date().addingTimeInterval(15)
        while Date() < deadline {
            if isRegularFile(ackPath),
               let ackData = try? Data(contentsOf: URL(fileURLWithPath: ackPath)),
               let ack = try? JSONSerialization.jsonObject(with: ackData) as? [String: Any]
            {
                return ack
            }
            try await Task.sleep(nanoseconds: 200_000_000)
        }
        throw HostFailure("the fixture did not acknowledge host control \(sequence)")
    }

    // MARK: CLI parity

    static func runCLI(
        report: HostReport,
        facts: M14GInterfaceFacts,
        integrated: M14GIntegratedFacts,
        paths: M14GFixturePaths,
        root: M14GOwnedRoot,
        arguments: [String],
        loginPATH: String,
        profile: M14GProfile,
        purpose: String,
        toolDir: String? = nil,
        binDir: String? = nil
    ) async throws -> (exit: Int32, stdout: String, stderr: String) {
        // The CLI resolves the account's login shell. Restore the fixture PATH after system
        // startup and pass the verified uv roots by inheritance on every supported shell.
        let exports = "export PATH=\"$M14_FIXTURE_LOGIN_PATH\"\n"
        for name in [".zshenv", ".zprofile", ".bash_profile", ".profile"] {
            let path = paths.home + "/" + name
            try? FileManager.default.removeItem(atPath: path)
            let admitted = try root.admit(path, purpose: "cli scratch \(name)")
            try root.writeNew(
                Data(exports.utf8), to: admitted, purpose: "cli scratch \(name)"
            )
        }
        var environment = [
            "HOME": paths.home,
            "TMPDIR": paths.tmp,
            "CFFIXED_USER_HOME": paths.home,
            "ZDOTDIR": paths.home,
            "PATH": loginPATH,
            "M14_FIXTURE_LOGIN_PATH": loginPATH,
            "LC_ALL": "C",
            "TZ": "UTC",
        ]
        if let toolDir, let binDir {
            environment["UV_TOOL_DIR"] = toolDir
            environment["UV_TOOL_BIN_DIR"] = binDir
        }
        let outcome = await M14GSpawn.run(
            M14GSpawnInputs(
                profilePath: profile.path,
                executablePath: integrated.cliPath,
                arguments: arguments,
                environment: environment,
                currentDirectory: paths.home,
                timeout: 60,
                stdoutCap: 1 << 20,
                stderrCap: 1 << 20
            )
        )
        let stdout = String(decoding: outcome.stdout, as: UTF8.self)
        let stderr = String(decoding: outcome.stderr, as: UTF8.self)
        report.step([
            "purpose": purpose,
            "kind": "shipping-cli",
            "sandboxedArgv": outcome.sandboxedArgv,
            "environment": environment,
            "proxyOrCA": false,
            "profile": profile.path,
            "profileSHA256": profile.sha256,
            "exitStatus": jsonInt(outcome.exitStatus),
            "timedOut": outcome.timedOut,
            "stdout": String(stdout.prefix(8192)),
            "stderr": String(stderr.prefix(4096)),
        ])
        return (outcome.exitStatus ?? -1, stdout, stderr)
    }

    static func cliParityUvPhase(
        report: HostReport,
        runner: M14GGuardedRunner,
        facts: M14GInterfaceFacts,
        integrated: M14GIntegratedFacts,
        paths: M14GFixturePaths,
        root: M14GOwnedRoot
    ) async throws {
        let loginPATH = paths.fixturePATH
        let verify = try await runCLI(
            report: report, facts: facts, integrated: integrated, paths: paths, root: root,
            arguments: ["verify-installation", "aider"],
            loginPATH: loginPATH, profile: paths.offlineProfile, purpose: "CLI verify uv aider",
            toolDir: facts.toolsRoot, binDir: facts.binRoot
        )
        report.check(
            "the shipping CLI verifies the same uv tool installation read-only",
            verify.exit == 0
                && verify.stdout.contains("result: verified")
                && verify.stdout.contains("manager: uv tool")
                && verify.stdout.contains("installed version: 0.85.0"),
            ["exit": verify.exit, "stdout": String(verify.stdout.prefix(1200))]
        )
        let scan = try await runCLI(
            report: report, facts: facts, integrated: integrated, paths: paths, root: root,
            arguments: ["scan", "--offline"],
            loginPATH: loginPATH, profile: paths.offlineProfile, purpose: "CLI offline scan",
            toolDir: facts.toolsRoot, binDir: facts.binRoot
        )
        report.check(
            "the shipping CLI offline scan reports both fixture tools without network",
            scan.exit == 0 && scan.stdout.contains("aider") && scan.stdout.contains("hermes"),
            ["exit": scan.exit, "stdout": String(scan.stdout.prefix(1200))]
        )
        let attemptsBefore = runner.attempts.count
        for verb in [["update"], ["uninstall"], ["updates"], ["verify-ownership"]] {
            let refusal = try await runCLI(
                report: report, facts: facts, integrated: integrated, paths: paths, root: root,
                arguments: verb, loginPATH: loginPATH, profile: paths.offlineProfile,
                purpose: "CLI mutation verb refusal"
            )
            report.check(
                "the shipping CLI refuses the mutation verb '\(verb[0])' before any scan or manager",
                refusal.exit == 1
                    && refusal.stderr.contains("usage: agent-lens")
                    && runner.attempts.count == attemptsBefore,
                ["exit": refusal.exit, "stderr": String(refusal.stderr.prefix(300))]
            )
        }
    }

    // MARK: Provenance witnesses

    static func provenancePhase(
        report: HostReport,
        runner: M14GGuardedRunner,
        facts: M14GInterfaceFacts,
        integrated: M14GIntegratedFacts,
        paths: M14GFixturePaths,
        serviceFactory: @escaping (ShellEnvironment) -> InventoryService
    ) async throws {
        for name in ["unknown", "custom", "direct"] {
            guard let seed = integrated.seeds[name] else { continue }
            let toolsRoot = (seed.environment as NSString).deletingLastPathComponent
            let environment = M14GFixtureService.environment(
                paths: paths,
                pathEntries: [seed.bin, facts.uvDirectory, "/usr/bin", "/bin"],
                extraRaw: ["UV_TOOL_DIR": toolsRoot, "UV_TOOL_BIN_DIR": seed.bin]
            )
            let service = serviceFactory(environment)
            let viewModel = await MainActor.run { InventoryViewModel(service: service) }
            await viewModel.launch()
            let entry = await MainActor.run {
                viewModel.snapshot?.entries.first(where: { $0.registryID == "aider" })
            }
            let transportsBefore = runner.transportCountSnapshot
            await viewModel.checkForUpdates()
            let checked = await MainActor.run {
                viewModel.snapshot?.entries.first(where: { $0.registryID == "aider" })
            }
            var reason: UnknownReason?
            if case .unknown(_, let value)? = checked?.updateStatus { reason = value }
            report.check(
                "a genuine \(name) receipt stays unsupported and starts no public request",
                reason == .unsupportedRegistry
                    && runner.transportCountSnapshot == transportsBefore,
                [
                    "reason": reason.map { String(describing: $0) } ?? "nil",
                    "transports": runner.transportCountSnapshot - transportsBefore,
                ]
            )
            if let entry {
                let ownership = await service.verifyingOwnership(of: entry)
                if case .verified(let installation) = ownership.outcome {
                    let provenance = installation.pythonEnvironment?.indexProvenance
                    let expected: PythonIndexProvenance = name == "unknown"
                        ? .unknown : name == "custom" ? .customIndex : .nonRegistrySource
                    report.check(
                        "the genuine \(name) receipt is reported as \(name), never as public PyPI",
                        provenance == expected,
                        ["provenance": provenance?.rawValue ?? "nil"]
                    )
                } else {
                    report.check("the genuine \(name) receipt is locally verifiable", false,
                                 String(describing: ownership.outcome))
                }
            }
            // Production mutation preparation must refuse and launch nothing.
            if let entry, let definition = (try? M14GFixtureService.definitions(
                registryPath: paths.registryPath
            ))?.first(where: { $0.id == "aider" }) {
                let result = await UvToolUpdateOperation.prepare(
                    definition: definition,
                    diagnostic: entry.diagnostic,
                    environment: environment,
                    currentDirectory: paths.currentDirectory,
                    runner: runner,
                    gate: .shared,
                    operationRootBaseURL: URL(fileURLWithPath: paths.operationBase)
                )
                var refusal: UvToolUpdateUnavailableReason?
                if case .unavailable(let value) = result { refusal = value }
                report.check(
                    "the production Update path refuses the genuine \(name) source before any spawn",
                    refusal == .unsupportedProvenance
                        || refusal == .unsupportedRequirements
                        || refusal == .metadataInvalid,
                    String(describing: refusal)
                )
            }
        }
    }

    // MARK: pip and pipx

    static func pipPhase(
        report: HostReport,
        runner: M14GGuardedRunner,
        facts: M14GInterfaceFacts,
        integrated: M14GIntegratedFacts,
        paths: M14GFixturePaths,
        definitions: [DetectorDefinition],
        versionQuery: @escaping @Sendable (
            String, ShellEnvironment, TimeInterval, VersionQuerySpecification
        ) -> String?
    ) async throws {
        for (label, scope, expectedKind, expectedProvenance) in [
            ("pip venv", integrated.pip, PythonEnvironmentKind.virtualEnvironment,
             PythonIndexProvenance.unknown),
            ("pipx", integrated.pipx, PythonEnvironmentKind.pipxEnvironment,
             PythonIndexProvenance.unknown),
        ] {
            let environment = M14GFixtureService.environment(
                paths: paths,
                pathEntries: [scope.bin, "/usr/bin", "/bin"]
            )
            let service = M14GFixtureService.makeService(
                paths: paths, definitions: definitions, environment: environment,
                runner: runner, versionQuery: versionQuery
            )
            let viewModel = await MainActor.run { InventoryViewModel(service: service) }
            await viewModel.launch()
            await MainActor.run { viewModel.select(registryID: "aider") }
            await viewModel.verifySelectedInstallation()
            let entry = await MainActor.run {
                viewModel.snapshot?.entries.first(where: { $0.registryID == "aider" })
            }
            if case .verified(let installation)? = entry?.ownership?.outcome {
                report.check(
                    "the real product verifies the \(label) as pip with uv absent",
                    installation.manager == .pip
                        && installation.pythonEnvironment?.environmentKind == expectedKind
                        && installation.pythonEnvironment.map {
                            versionEquals($0.installedVersion, scope.version)
                        } == true
                        && installation.pythonEnvironment?.indexProvenance == expectedProvenance
                        && installation.pythonEnvironment?.interpreterVersion == facts.basePythonVersion,
                    [
                        "manager": installation.manager.rawValue,
                        "kind": installation.pythonEnvironment?.environmentKind.rawValue ?? "nil",
                        "interpreter": installation.pythonEnvironment?.interpreterVersion ?? "nil",
                        "provenance": installation.pythonEnvironment?.indexProvenance.rawValue ?? "nil",
                    ]
                )
            } else {
                report.check("the real product verifies the \(label) as pip", false,
                             String(describing: entry?.ownership?.outcome))
            }
            guard let entry else { continue }
            let presentation = ManagementPresentation(entry: entry)
            report.check(
                "\(label) exposes no Update or Uninstall affordance",
                presentation.update == .hidden && presentation.uninstall == .hidden,
                ["update": String(describing: presentation.update),
                 "uninstall": String(describing: presentation.uninstall)]
            )
            let attempts = runner.attempts.count
            await viewModel.prepareSelectedUpdate()
            await viewModel.prepareSelectedUninstall()
            let noPreparation = await MainActor.run {
                viewModel.updatePreparation == nil && viewModel.uninstallPreparation == nil
            }
            report.check(
                "\(label) prepares and launches no mutation through AppSupport",
                runner.attempts.count == attempts && noPreparation,
                ["attempts": runner.attempts.count - attempts]
            )
            let transports = runner.transportCountSnapshot
            await viewModel.checkForUpdates()
            let checked = await MainActor.run {
                viewModel.snapshot?.entries.first(where: { $0.registryID == "aider" })
            }
            var reason: UnknownReason?
            if case .unknown(_, let value)? = checked?.updateStatus { reason = value }
            report.check(
                "\(label) provenance is not public, so no PyPI request is made",
                reason == .unsupportedRegistry
                    && runner.transportCountSnapshot == transports,
                ["reason": reason.map { String(describing: $0) } ?? "nil"]
            )
        }

        // Diagnostic CLI parity with uv absent.
        let loginPATH = [integrated.pip.bin, "/usr/bin", "/bin"].joined(separator: ":")
        let verify = try await runCLI(
            report: report, facts: facts, integrated: integrated, paths: paths,
            root: try M14GOwnedRoot.load(facts.root, purpose: "pip CLI parity"),
            arguments: ["verify-installation", "aider"],
            loginPATH: loginPATH, profile: paths.offlineProfile,
            purpose: "CLI verify pip aider with uv absent"
        )
        report.check(
            "the shipping CLI renders the pip venv diagnostics with uv absent",
            verify.exit == 0
                && verify.stdout.contains("manager: pip")
                && verify.stdout.contains("environment type: Virtual environment (venv)")
                && verify.stdout.contains("installed version: 0.85.0")
                && verify.stdout.contains("index provenance: Unknown"),
            ["exit": verify.exit, "stdout": String(verify.stdout.prefix(1400))]
        )
        let pipxPATH = [integrated.pipx.bin, "/usr/bin", "/bin"].joined(separator: ":")
        let pipxVerify = try await runCLI(
            report: report, facts: facts, integrated: integrated, paths: paths,
            root: try M14GOwnedRoot.load(facts.root, purpose: "pipx CLI parity"),
            arguments: ["verify-installation", "aider"],
            loginPATH: pipxPATH, profile: paths.offlineProfile,
            purpose: "CLI verify pipx aider with uv absent"
        )
        report.check(
            "the shipping CLI renders the pipx environment with uv absent",
            pipxVerify.exit == 0 && pipxVerify.stdout.contains("environment type: pipx environment"),
            ["exit": pipxVerify.exit, "stdout": String(pipxVerify.stdout.prefix(1400))]
        )
    }

    // MARK: Hostile overrides

    static func hostilePhase(
        report: HostReport,
        runner: M14GGuardedRunner,
        facts: M14GInterfaceFacts,
        integrated: M14GIntegratedFacts,
        paths: M14GFixturePaths,
        definitions: [DetectorDefinition],
        versionQuery: @escaping @Sendable (
            String, ShellEnvironment, TimeInterval, VersionQuerySpecification
        ) -> String?
    ) async throws {
        let hostile = M14GFixtureService.environment(
            paths: paths,
            pathEntries: [facts.binRoot, facts.uvDirectory, "/usr/bin", "/bin"],
            extraRaw: [
                "HTTPS_PROXY": "http://127.0.0.1:1",
                "UV_INDEX_URL": "https://fixture-index.example.invalid/simple",
                "DYLD_INSERT_LIBRARIES": "/tmp/never.dylib",
            ]
        )
        let service = M14GFixtureService.makeService(
            paths: paths, definitions: definitions, environment: hostile,
            runner: runner, versionQuery: versionQuery
        )
        let viewModel = await MainActor.run { InventoryViewModel(service: service) }
        await viewModel.launch()
        await MainActor.run { viewModel.select(registryID: "aider") }
        // The seeds keep a uv tool installation even after the lifecycles, so use one for the
        // refusal check; it is the same production code path and needs no live mutation.
        guard let seed = integrated.seeds["unknown"] else { return }
        let toolsRoot = (seed.environment as NSString).deletingLastPathComponent
        let seedEnvironment = M14GFixtureService.environment(
            paths: paths,
            pathEntries: [seed.bin, facts.uvDirectory, "/usr/bin", "/bin"],
            extraRaw: [
                "UV_TOOL_DIR": toolsRoot,
                "UV_TOOL_BIN_DIR": seed.bin,
                "HTTPS_PROXY": "http://127.0.0.1:1",
                "UV_INDEX_URL": "https://fixture-index.example.invalid/simple",
            ]
        )
        let attempts = runner.attempts.count
        let snapshot = try await service.localSnapshot()
        guard let entry = snapshot.entries.first(where: { $0.registryID == "aider" }) else {
            report.check("hostile environment produced an aider diagnostic", false, "")
            return
        }
        let spawns = runner.spawns
        let transports = runner.transportCountSnapshot
        let result = await UvToolUpdateOperation.prepare(
            definition: definitions.first(where: { $0.id == "aider" })!,
            diagnostic: entry.diagnostic,
            environment: seedEnvironment,
            currentDirectory: paths.currentDirectory,
            runner: runner,
            gate: .shared,
            operationRootBaseURL: URL(fileURLWithPath: paths.operationBase)
        )
        var reason: UvToolUpdateUnavailableReason?
        if case .unavailable(let value) = result { reason = value }
        report.check(
            "hostile ambient uv/proxy/loader overrides are refused before any spawn",
            reason == .conflictingEnvironmentOverride && runner.attempts.count == attempts
                && runner.spawns == spawns && runner.transportCountSnapshot == transports,
            String(describing: reason)
        )
    }

    // MARK: Offline

    static func offlinePhase(
        report: HostReport,
        runner: M14GGuardedRunner,
        facts: M14GInterfaceFacts,
        integrated: M14GIntegratedFacts,
        paths: M14GFixturePaths,
        root: M14GOwnedRoot,
        session: M14GHostSession,
        service: InventoryService,
        viewModel: InventoryViewModel
    ) async throws {
        let closed = try await control(
            root: root,
            sessionDirectory: facts.root + "/host",
            sequence: 900,
            payload: ["close_index": true]
        )
        let requestsBefore = (closed["request_count"] as? Int) ?? -1
        let snapshot = try await service.localSnapshot()
        report.check(
            "a closed loopback registry still yields a complete local inventory",
            snapshot.entries.map(\.registryID).sorted() == ["aider", "hermes"],
            snapshot.entries.map(\.registryID)
        )
        for id in ["aider", "hermes"] {
            guard let entry = snapshot.entries.first(where: { $0.registryID == id }) else {
                continue
            }
            let ownership = await service.verifyingOwnership(of: entry)
            let verified: Bool
            if case .verified = ownership.outcome { verified = true } else { verified = false }
            report.check(
                "offline ownership for \(id) needs no network and reports any remaining copy truthfully",
                ownership.registryID == id,
                ["verified": verified, "outcome": String(describing: ownership.outcome)]
            )
        }
        // The pip venv tree remains and must still verify with the registry unreachable.
        let pipEnvironment = M14GFixtureService.environment(
            paths: paths, pathEntries: [integrated.pip.bin, "/usr/bin", "/bin"]
        )
        let pipService = M14GFixtureService.makeService(
            paths: paths,
            definitions: try M14GFixtureService.definitions(registryPath: paths.registryPath),
            environment: pipEnvironment,
            runner: runner,
            versionQuery: { executable, environment, timeout, specification in
                runner.guardedVersionQuery(
                    executablePath: executable, environment: environment,
                    timeout: timeout, specification: specification
                )
            }
        )
        let pipSnapshot = try await pipService.localSnapshot()
        if let entry = pipSnapshot.entries.first(where: { $0.registryID == "aider" }) {
            let ownership = await pipService.verifyingOwnership(of: entry)
            if case .verified(let installation) = ownership.outcome {
                report.check(
                    "offline pip ownership still verifies with the registry unreachable",
                    installation.manager == .pip,
                    installation.manager.rawValue
                )
            } else {
                report.check("offline pip ownership still verifies", false,
                             String(describing: ownership.outcome))
            }
        }
        await viewModel.rescan()
        let offlineSnapshot = await MainActor.run { viewModel.snapshot != nil }
        let settled = try await control(
            root: root,
            sessionDirectory: facts.root + "/host",
            sequence: 901,
            payload: [:]
        )
        let requestsAfter = (settled["request_count"] as? Int) ?? -1
        report.check(
            "an offline rescan published local facts with no network request",
            offlineSnapshot && requestsAfter == requestsBefore,
            ["requestsBefore": requestsBefore, "requestsAfter": requestsAfter]
        )
        let scan = try await runCLI(
            report: report, facts: facts, integrated: integrated, paths: paths, root: root,
            arguments: ["scan", "--offline"],
            loginPATH: paths.fixturePATH, profile: paths.offlineProfile,
            purpose: "CLI offline scan with the registry closed"
        )
        report.check(
            "the shipping CLI offline scan succeeds with the registry unreachable",
            scan.exit == 0 && scan.stdout.contains("aider"),
            ["exit": scan.exit, "stdout": String(scan.stdout.prefix(1200))]
        )
    }

    // MARK: Native staging

    struct NativeStaging {
        let bundleIdentifier: String
        let bundlePath: String
        let buildScript: String
        let launchScript: String
        let brokerScript: String
        let boundaryScript: String
        let stageRecord: M14GStageEvidence
        let notLaunched: Bool
        let summary: [String: Any]
    }

    /// Writes the test-only native app shell: the shipping SwiftUI sources, the generated staged
    /// entry, the injected fixture service, the broker lifecycle scripts and the stage record the
    /// native pass binds to. It never builds, never launches and never opens a window.
    ///
    /// The app runs under the recorded loopback-only profile. That profile allows writes only inside
    /// the owned root, and macOS refuses a nested `sandbox-exec` inside it, so the app's only process
    /// seam is the broker mailbox; `start-broker.sh` runs the broker outside that seatbelt.
    static func stageNativeApp(
        root: M14GOwnedRoot,
        facts: M14GInterfaceFacts,
        session: M14GHostSession,
        hostDirectory: String,
        appSourcePath: String?,
        hostExecutable: String,
        serviceConfigPath: String,
        mailbox: M14GMailbox
    ) throws -> NativeStaging {
        let native = try root.admitDirectory(
            hostDirectory + "/native", purpose: "native staging directory"
        )
        let suffix = String(session.sessionID.prefix(8))
        let bundleIdentifier = bundleIdentifierPrefix + "." + suffix
        let bundleName = "AgentLensM14GFixture.app"
        let bundlePath = try root.admitDirectory(
            native + "/" + bundleName, purpose: "staged app bundle"
        )
        let contents = try root.admitDirectory(
            bundlePath + "/Contents", purpose: "staged app Contents"
        )
        let macOS = try root.admitDirectory(
            contents + "/MacOS", purpose: "staged app MacOS"
        )
        let appBinary = macOS + "/AgentLensApp"
        let infoPlist: [String: Any] = [
            "CFBundleIdentifier": bundleIdentifier,
            "CFBundleName": "Agent Lens M14-G Fixture",
            "CFBundleDisplayName": "Agent Lens M14-G Fixture",
            "CFBundleExecutable": "AgentLensApp",
            "CFBundlePackageType": "APPL",
            "CFBundleShortVersionString": "0.1.0",
            "CFBundleVersion": "1",
            "LSMinimumSystemVersion": "14.0",
            "NSHighResolutionCapable": true,
            "NSPrincipalClass": "NSApplication",
            "M14GFixtureRoot": facts.root,
            "M14GProductionAppSource": "Sources/AgentLensApp (shipping SwiftUI sources)",
        ]
        let plistData = try PropertyListSerialization.data(
            fromPropertyList: infoPlist, format: .xml, options: 0
        )
        let plistPath = try root.admit(contents + "/Info.plist", purpose: "Info.plist")
        try root.writeNew(plistData, to: plistPath, purpose: "Info.plist")

        // Derive the repository from the passed app source (absolute or cwd-relative), so the
        // generated script does not depend on how this host file itself was compiled.
        let resolvedSource = appSourcePath.map(repoRelative)
            ?? (FileManager.default.currentDirectoryPath + "/Sources/AgentLensApp/AgentLensApp.swift")
        let appSources = (resolvedSource as NSString).deletingLastPathComponent
        let repoRoot = ((appSources as NSString).deletingLastPathComponent as NSString)
            .deletingLastPathComponent
        let buildScript = try root.admit(native + "/build-staged-app.sh", purpose: "build script")
        let build = """
        #!/bin/sh
        # Generated by Tests/Fixtures/M14/PythonAcceptanceHost.swift (integrated M14-G).
        # Builds the test-only staged app from the shipping SwiftUI sources, the generated entry,
        # and this fixture host's injected service. It never changes a product source file.
        set -eu
        PRODUCTS="${1:?usage: build-staged-app.sh <Debug products dir>}"
        ROOT="\(facts.root)"
        OUT="\(appBinary)"
        APP_SOURCES="\(appSources)"
        LIST="$(dirname "$0")/app-sources.txt"
        find "$APP_SOURCES" -maxdepth 1 -name '*.swift' ! -name 'AgentLensApp.swift' -print0 > "$LIST"
        xargs -0 swiftc -parse-as-library -O -DM14G_STAGED_APP -I "$PRODUCTS" \\
          "$ROOT/host/AgentLensApp.entryless.swift" \\
          "\(repoRoot)/Tests/Fixtures/M14/PythonAcceptanceHost.swift" \\
          "$ROOT/host/StagedMain.swift" \\
          "$PRODUCTS/AgentLensCore.o" "$PRODUCTS/AgentLensAppSupport.o" \\
          -o "$OUT" -framework AppKit -framework SwiftUI < "$LIST"
        codesign --force --sign - "$OUT" >/dev/null 2>&1 || true
        echo "STAGED_APP_BUILT $OUT"
        """
        try root.writeNew(Data(build.utf8), to: buildScript, purpose: "build script")

        // A sibling canary the app must not be able to write, and a deliberately slow harmless
        // command the broker must terminate at the declared budget. Both are outside the fixture's
        // own scope of interest and are recorded in the stage record.
        let canaryRoot = try createExternalCanary(root: root, runID: mailbox.runID)
        let checksDirectory = try root.admitDirectory(
            native + "/checks", purpose: "boundary check directory"
        )
        let sleepyScript = try root.admit(native + "/sleepy.sh", purpose: "timeout probe script")
        try M14GFile.writeExclusive(
            Data("#!/bin/sh\n# Fixture timeout probe: emits nothing and outstays any budget.\nsleep 30\n".utf8),
            to: sleepyScript, mode: 0o700
        )

        let brokerScript = try root.admit(native + "/start-broker.sh", purpose: "broker script")
        let broker = """
        #!/bin/sh
        # Generated by Tests/Fixtures/M14/PythonAcceptanceHost.swift (integrated M14-G).
        # Starts the test-only command broker OUTSIDE the staged app's seatbelt. The app cannot
        # spawn a nested sandbox-exec, so every product command travels over the bounded mailbox
        # and the broker launches the exact child under the correct recorded profile.
        set -eu
        ROOT="\(facts.root)"
        HOST="\(hostExecutable)"
        OUT="\(native)/broker.log"
        : > "$OUT"
        # A stop file from a previous broker run would end the new one immediately.
        if [ -f "\(mailbox.stopPath)" ]; then rm -f "\(mailbox.stopPath)"; fi
        echo "broker start $(date -u +%Y-%m-%dT%H:%M:%SZ) run=\(mailbox.runID)" >> "$OUT"
        exec "$HOST" --broker \\
          --session "$ROOT/host/session.json" \\
          --service-config "\(serviceConfigPath)" \\
          --deadline 3600 >> "$OUT" 2>&1
        """
        try root.writeNew(Data(broker.utf8), to: brokerScript, purpose: "broker script")

        let launchScript = try root.admit(native + "/launch-staged-app.sh", purpose: "launch script")
        let launch = """
        #!/bin/sh
        # Generated by Tests/Fixtures/M14/PythonAcceptanceHost.swift (integrated M14-G).
        # Launches the staged fixture app under the recorded loopback-only seatbelt profile with
        # CFFIXED_USER_HOME bound to the owned scratch home. It opens a window; run it only when
        # observing the native journey, never during a headless pass. The broker must already serve.
        set -eu
        ROOT="\(facts.root)"
        BIN="\(appBinary)"
        LOG="\(native)/app.log"
        if [ ! -f "\(mailbox.readyPath)" ]; then
          echo "REFUSED: start the broker first: sh $(dirname "$0")/start-broker.sh" >&2
          exit 2
        fi
        : > "$LOG"
        echo "app launch $(date -u +%Y-%m-%dT%H:%M:%SZ)" >> "$LOG"
        set +e
        /usr/bin/sandbox-exec -f "\(facts.networkProfile.path)" \\
          /usr/bin/env -i \\
          HOME="$ROOT/L/m/home" TMPDIR="$ROOT/L/m/tmp" \\
          CFFIXED_USER_HOME="$ROOT/L/m/home" \\
          PATH="$ROOT/L/m/bin:$ROOT/uv:/usr/bin:/bin" \\
          LC_ALL=C TZ=UTC \\
          M14G_SERVICE_CONFIG="\(serviceConfigPath)" \\
          "$BIN" >> "$LOG" 2>&1
        STATUS=$?
        set -e
        printf '{"kind":"agent-lens-m14-staged-app-exit","root":"%s","exit":%d,"recorded_at":"%s"}\n' \\
          "$ROOT" "$STATUS" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" > "\(native)/app-exit.json"
        echo "STAGED_APP_EXIT status=$STATUS log=$LOG"
        exit "$STATUS"
        """
        try root.writeNew(Data(launch.utf8), to: launchScript, purpose: "launch script")

        let boundaryScript = try root.admit(
            native + "/check-staged-boundary.sh", purpose: "boundary check script"
        )
        let boundary = """
        #!/bin/sh
        # Generated by Tests/Fixtures/M14/PythonAcceptanceHost.swift (integrated M14-G).
        # Runs the staged app's contained boundary check through the SAME outer seatbelt profile and
        # the SAME binary as the native journey. No window is created: the staged entry exits inside
        # its initializer after the checks. It proves the app cannot spawn a nested sandbox-exec, so
        # every product command is delegated to the broker.
        set -eu
        ROOT="\(facts.root)"
        BIN="\(appBinary)"
        LOG="\(native)/boundary.log"
        if [ ! -f "\(mailbox.readyPath)" ]; then
          echo "REFUSED: start the broker first: sh $(dirname "$0")/start-broker.sh" >&2
          exit 2
        fi
        : > "$LOG"
        set +e
        /usr/bin/sandbox-exec -f "\(facts.networkProfile.path)" \\
          /usr/bin/env -i \\
          HOME="$ROOT/L/m/home" TMPDIR="$ROOT/L/m/tmp" \\
          CFFIXED_USER_HOME="$ROOT/L/m/home" \\
          PATH="$ROOT/L/m/bin:$ROOT/uv:/usr/bin:/bin" \\
          LC_ALL=C TZ=UTC \\
          M14G_SERVICE_CONFIG="\(serviceConfigPath)" \\
          M14G_STAGE_SELF_CHECK=1 \\
          "$BIN" >> "$LOG" 2>&1
        STATUS=$?
        set -e
        printf '{"kind":"agent-lens-m14-boundary-check-exit","root":"%s","exit":%d,"recorded_at":"%s"}\n' \\
          "$ROOT" "$STATUS" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" > "\(native)/boundary-exit.json"
        cat "$LOG"
        echo "BOUNDARY_CHECK_EXIT status=$STATUS log=$LOG"
        exit "$STATUS"
        """
        try root.writeNew(Data(boundary.utf8), to: boundaryScript, purpose: "boundary check script")

        let stageRecordPath = try root.admit(
            native + "/" + M14GStageEvidence.fileName, purpose: "native stage record"
        )
        let record: [String: Any] = [
            "schema_version": 1,
            "kind": M14GStageEvidence.kind,
            "root": facts.root,
            "session_id": session.sessionID,
            "run_id": mailbox.runID,
            "canary_path": canaryRoot.path,
            "canary_directory": canaryRoot.directory,
            "canary_sha256": canaryRoot.sha256,
            "sleepy_path": sleepyScript,
            "checks_directory": checksDirectory,
            "service_config": serviceConfigPath,
            "network_profile": [
                "path": facts.networkProfile.path, "sha256": facts.networkProfile.sha256,
            ],
            "offline_profile": [
                "path": facts.offlineProfile.path, "sha256": facts.offlineProfile.sha256,
            ],
            "broker_script": brokerScript,
            "launch_script": launchScript,
            "boundary_script": boundaryScript,
            "build_script": buildScript,
            "app_binary": appBinary,
            "receipts": mailbox.receiptsPath,
            "host_executable": hostExecutable,
            "host_executable_sha256": sha256Hex(hostExecutable) ?? "",
            "mailbox": mailbox.directory,
            "bundle_identifier": bundleIdentifier,
            "gui_opened": false,
        ]
        try root.writeNew(M14GWire.jsonData(record), to: stageRecordPath, purpose: "native stage record")
        let stage = try M14GStageEvidence.load(root: root, nativeDirectory: native)

        return NativeStaging(
            bundleIdentifier: bundleIdentifier,
            bundlePath: bundlePath,
            buildScript: buildScript,
            launchScript: launchScript,
            brokerScript: brokerScript,
            boundaryScript: boundaryScript,
            stageRecord: stage,
            notLaunched: true,
            summary: [
                "bundleIdentifier": bundleIdentifier,
                "bundlePath": bundlePath,
                "macOSDirectory": macOS,
                "appBinary": appBinary,
                "infoPlist": plistPath,
                "buildScript": buildScript,
                "launchScript": launchScript,
                "brokerScript": brokerScript,
                "boundaryScript": boundaryScript,
                "stageRecord": stageRecordPath,
                "canary": canaryRoot.path,
                "sleepy": sleepyScript,
                "appSources": appSources,
                "serviceConfig": serviceConfigPath,
                "receipts": mailbox.receiptsPath,
                "hostExecutable": hostExecutable,
                "guiOpened": false,
                "accessibilityEvidence": "pending — orchestrator observation",
            ]
        )
    }

    struct ExternalCanary {
        let directory: String
        let path: String
        let sha256: String
    }

    /// A private canary beside (never inside) the owned root, created by this host only. The staged
    /// app's outer profile must not be able to write it; the boundary check verifies that and that
    /// the bytes are unchanged afterwards.
    static func createExternalCanary(
        root: M14GOwnedRoot, runID: String
    ) throws -> ExternalCanary {
        let parent = (root.path as NSString).deletingLastPathComponent
        let directory = parent + "/agent-lens-m14-canary." + runID
        if FileManager.default.fileExists(atPath: directory) {
            throw HostRefusal("the external canary already exists: \(directory)")
        }
        do {
            try FileManager.default.createDirectory(
                atPath: directory, withIntermediateDirectories: false,
                attributes: [.posixPermissions: 0o700]
            )
        } catch {
            throw HostFailure("cannot create the external canary directory: \(error)")
        }
        guard let identity = directoryIdentity(directory), identity.uid == getuid(),
              identity.mode & 0o777 == 0o700
        else { throw HostRefusal("the external canary directory is not private") }
        let path = directory + "/canary.txt"
        let body = Data("m14g external canary\n".utf8)
        try M14GFile.writeExclusive(body, to: path, mode: 0o600)
        guard let digest = sha256Hex(path) else {
            throw HostFailure("cannot digest the external canary")
        }
        return ExternalCanary(directory: directory, path: path, sha256: digest)
    }
}

// MARK: - Stage-only native preparation

/// `--stage-only`: validate a fresh, independently serving integrated fixture session, emit the
/// native staging (service config, staged entry, app shell, broker/launch/boundary scripts and the
/// stage record) and exit with **no mutation**, **no control document**, **no listener close** and
/// **no GUI launch**. The fixture keeps both installations and its loopback index alive, so the
/// orchestrator can build and observe the native journey afterwards without replaying the
/// destructive headless lifecycles.
enum M14GStageRun {
    static func run(
        session: M14GHostSession,
        root: M14GOwnedRoot,
        registryPath: String,
        report: HostReport,
        serviceConfigPath: String?,
        appEntryPath: String?,
        appSourcePath: String?
    ) async throws {
        report.fields["label"] = "M14-G stage-only native preparation, not an acceptance verdict (D-014)"
        report.fields["mode"] = "stage-only"
        report.fields["claims"] = [
            "a fresh integrated fixture session still serves both installed uv tools and its loopback index",
            "the staged native app uses the guarded F service shape: pinned uv, verified base interpreter, exact roots, guarded version queries",
            "the app's only process seam is the bounded broker mailbox (the OS refuses a nested sandbox-exec)",
            "staging writes no mutation, no control document, closes no listener and opens no window",
        ]
        report.fields["non_claims"] = [
            "no lifecycle, preview/confirm or uninstall is executed by this mode",
            "no native Accessibility observation happens here; the GUI is left unopened",
            "the loopback endpoint stays a test-boundary transport substitution",
        ]

        // 1. Input contract ---------------------------------------------------------------
        let facts = try M14GInterfaceFacts.load(path: session.interfacePath)
        let integrated = try M14GIntegratedFacts.load(path: session.interfacePath)
        setenv("CFFIXED_USER_HOME", facts.home, 1)
        report.fields["session"] = [
            "path": session.path,
            "session_id": session.sessionID,
            "proxy_port": session.proxyPort,
            "stop_file": session.stopPath,
            "interface": session.interfacePath,
        ]
        report.check(
            "the stage-only host bound the Python-owned private root before any write",
            root.path == session.root && root.path == facts.root
                && physicalPath(facts.root) == facts.root,
            ["root": root.path, "nonce_length": root.nonce.count]
        )
        report.check(
            "the fixture session is a fresh integrated session",
            facts.mode == "integrated"
                && facts.proxyURL == "http://127.0.0.1:\(session.proxyPort)"
                && !FileManager.default.fileExists(atPath: session.stopPath),
            ["mode": facts.mode, "proxy_port": session.proxyPort]
        )
        report.check(
            "endpoint is the loopback fixture proxy with zero upstream connections",
            facts.loopbackOnly && facts.upstreamConnections == 0
                && facts.proxyURL == "http://127.0.0.1:\(session.proxyPort)"
                && facts.endpointHosts == ["pypi.org", "fixture-index.example.invalid"],
            ["proxyURL": facts.proxyURL, "hosts": facts.endpointHosts]
        )
        let uvPinned = (try? M14GTrust.verifyPinnedUV(facts.uvPath)) != nil
        report.check(
            "the pinned real uv is the frozen digest inside the owned root",
            uvPinned && facts.personalUVUsed == false
                && facts.uvSHA256 == M14GTrust.uvSHA256
                && isWithin(facts.uvPath, facts.root)
                && !isSymlink(facts.uvPath),
            ["uv": facts.uvPath, "sha256": M14GTrust.uvSHA256, "version": facts.uvVersionLine]
        )
        var profilesTrusted = true
        do {
            try M14GTrust.verifyProfile(
                facts.networkProfile, root: facts.root, proxyPort: session.proxyPort,
                networked: true, purpose: "network profile"
            )
            try M14GTrust.verifyProfile(
                facts.offlineProfile, root: facts.root, proxyPort: session.proxyPort,
                networked: false, purpose: "offline profile"
            )
        } catch {
            profilesTrusted = false
            report.check("both seatbelt profiles are the deterministic fixture profiles", false, "\(error)")
        }
        if profilesTrusted {
            report.check(
                "both seatbelt profiles are recomputed from the root and port, not caller hashes",
                true,
                [facts.networkProfile.path, facts.offlineProfile.path]
            )
        }
        report.check(
            "the scratch CA and the exact short fixture roots are the bound values",
            isWithin(facts.caCertificate, facts.root) && isRegularFile(facts.caCertificate)
                && !isSymlink(facts.caCertificate)
                && sha256Hex(facts.caCertificate) == facts.caSHA256
                && facts.binRoot == facts.root + "/L/m/bin"
                && facts.toolsRoot == facts.root + "/L/m/tools",
            [facts.caCertificate, facts.binRoot, facts.toolsRoot]
        )
        report.check(
            "the verified base interpreter is a real executable and the upgrade vector names it",
            isRegularFile(facts.basePythonRealpath) && !isSymlink(facts.basePythonRealpath)
                && sameFile(facts.basePythonPath, facts.basePythonRealpath)
                && facts.tools.allSatisfy { tool in
                    guard tool.expectedBaseInterpreterRealpath == facts.basePythonRealpath,
                          let index = tool.upgradeArguments.firstIndex(of: "--python"),
                          tool.upgradeArguments.indices.contains(index + 1),
                          sameFile(tool.upgradeArguments[index + 1], facts.basePythonRealpath)
                    else { return false }
                    return true
                },
            [
                "path": facts.basePythonPath,
                "realpath": facts.basePythonRealpath,
                "version": facts.basePythonVersion,
            ]
        )
        let registryBefore = sha256Hex(registryPath)
        report.check(
            "the product catalogue and the shipping CLI are read-only inputs outside the root",
            registryBefore != nil && !isWithin(registryPath, facts.root)
                && isRegularFile(integrated.cliPath) && !isSymlink(integrated.cliPath)
                && physicalPath(integrated.cliPath) == integrated.cliPath
                && !isWithin(integrated.cliPath, facts.root)
                && sha256Hex(integrated.cliPath) == integrated.cliSHA256,
            ["registry": registryPath, "cli": integrated.cliPath]
        )

        // 2. Both installations and their direct launchers are still present -----------------
        var installationsOK = true
        let receiptsBefore = stagedReceiptDigests(facts: facts)
        for tool in facts.tools {
            let environment = pathsEnvironment(facts: facts, tool: tool)
            let expectedInterpreter = environment + "/bin/python"
            let launcherPath = environment + "/bin/" + tool.executable
            let header = firstLine(ofFile: launcherPath)
            let direct = header == "#!" + expectedInterpreter
            let bytes = expectedInterpreter.utf8.count
            let receipts = isRegularFile(environment + "/uv-receipt.toml")
            let shims = tool.entryPoints.allSatisfy {
                isSymlink(facts.binRoot + "/" + $0)
            }
            let ok = direct && bytes <= facts.launcherLimit && bytes == tool.launcherBytes
                && isDirectory(environment) && receipts && shims
            if !ok { installationsOK = false }
            report.check(
                "\(tool.id) is installed with its direct \(facts.launcherLimit)-byte launcher, receipt and managed shims",
                ok,
                [
                    "environment": environment,
                    "firstLine": header ?? "",
                    "bytes": bytes,
                    "receipt": receipts,
                    "shims": shims,
                ]
            )
        }
        guard installationsOK else {
            throw HostRefusal(
                "a selected installation is not present with a supported direct launcher; "
                    + "stage-only needs a fresh, fully installed fixture session"
            )
        }

        // 3. Scratch state and the staged contract -------------------------------------------
        let hostDirectory = try root.admitDirectory(
            facts.root + "/host", purpose: "fixture host directory"
        )
        let cachePath = try root.admitDirectory(
            hostDirectory + "/cache", purpose: "scratch PyPI cache root"
        )
        let operationBase = try root.admitDirectory(
            hostDirectory + "/operation", purpose: "scratch operation root"
        )
        let paths = M14GFixturePaths(
            root: facts.root,
            home: facts.home,
            tmp: facts.tmp,
            binRoot: facts.binRoot,
            toolsRoot: facts.toolsRoot,
            uvDirectory: facts.uvDirectory,
            uvPath: facts.uvPath,
            uvSHA256: facts.uvSHA256,
            registryPath: registryPath,
            cachePath: cachePath,
            operationBase: operationBase,
            currentDirectory: facts.home,
            networkProfile: facts.networkProfile,
            offlineProfile: facts.offlineProfile,
            proxyURL: facts.proxyURL,
            proxyPort: session.proxyPort,
            caCertificate: facts.caCertificate,
            caSHA256: facts.caSHA256,
            baseInterpreter: facts.basePythonRealpath
        )
        try M14GFixtureService.validate(paths, root: root)
        let interfaceSHA256 = sha256Hex(session.interfacePath) ?? ""
        let mailbox = try M14GMailbox.prepare(
            root: root, hostDirectory: hostDirectory, sessionID: session.sessionID,
            runID: M14GWire.randomHex(8)
        )
        let admittedConfig = try serviceConfigPath.map {
            try root.admit($0, purpose: "service config")
        }
        let admittedEntry = try appEntryPath.map {
            try root.admit($0, purpose: "staged app entry")
        }
        var derivative: (derived: String, original: Data)? = nil
        if let admittedEntry, let appSourcePath {
            let source = M14GIntegratedRun.repoRelative(appSourcePath)
            guard isLexicallyNormalized(source), physicalPath(source) == source,
                  isRegularFile(source), !isSymlink(source)
            else { throw HostRefusal("the shipping app source is not a physical regular file") }
            guard let original = try? Data(contentsOf: URL(fileURLWithPath: source)) else {
                throw HostRefusal("cannot read the shipping app source")
            }
            derivative = (
                try root.admit(
                    (admittedEntry as NSString).deletingLastPathComponent
                        + "/AgentLensApp.entryless.swift",
                    purpose: "staged entryless app source"
                ),
                original
            )
        }
        let outputPaths = [report.admittedDestination, admittedConfig, admittedEntry, derivative?.derived]
            .compactMap { $0 }
        guard Set(outputPaths).count == outputPaths.count else {
            throw HostRefusal("the requested output paths must be distinct")
        }
        guard let admittedConfig else {
            throw HostRefusal("--stage-only requires --service-config (the staged app's contract)")
        }
        try root.writeNew(
            M14GHostRun.serviceConfigJSON(
                paths: paths, registryPath: registryPath, facts: facts, session: session,
                mailbox: mailbox, interfaceSHA256: interfaceSHA256
            ),
            to: admittedConfig, purpose: "service config"
        )
        report.fields["serviceConfig"] = admittedConfig
        if let admittedEntry {
            try root.writeNew(
                Data(M14GStagedEntry.source.utf8), to: admittedEntry, purpose: "staged app entry"
            )
            report.fields["stagedAppEntry"] = admittedEntry
            if let derivative {
                try root.writeNew(
                    M14GStagedEntry.entrylessAppSource(from: derivative.original),
                    to: derivative.derived, purpose: "staged entryless app source"
                )
                report.fields["stagedAppEntrylessSource"] = derivative.derived
            }
        }
        // The staged contract must load through the same strict loader the app uses.
        let stagedContract = try M14GFixtureService.loadConfig(path: admittedConfig)
        report.check(
            "the written service config reloads through the staged app's strict contract loader",
            stagedContract.sessionID == session.sessionID
                && stagedContract.paths.baseInterpreter == facts.basePythonRealpath
                && stagedContract.mailbox.runID == mailbox.runID,
            [
                "config": admittedConfig,
                "run_id": mailbox.runID,
                "base_interpreter": stagedContract.paths.baseInterpreter,
            ]
        )

        // 4. Native staging (never built, never launched here) ------------------------------
        let native = try M14GIntegratedRun.stageNativeApp(
            root: root,
            facts: facts,
            session: session,
            hostDirectory: hostDirectory,
            appSourcePath: appSourcePath,
            hostExecutable: hostExecutablePath(),
            serviceConfigPath: admittedConfig,
            mailbox: mailbox
        )
        report.fields["nativeStaging"] = native.summary
        report.check(
            "the staged native shell binds a unique bundle id, the broker, the boundary check and the stage record",
            native.bundleIdentifier.hasPrefix(M14GIntegratedRun.bundleIdentifierPrefix + ".")
                && native.bundleIdentifier != "com.agentlens.app"
                && isDirectory(native.bundlePath)
                && isRegularFile(native.bundlePath + "/Contents/Info.plist")
                && isRegularFile(native.buildScript)
                && isRegularFile(native.launchScript)
                && isRegularFile(native.brokerScript)
                && isRegularFile(native.boundaryScript)
                && native.notLaunched,
            native.summary
        )
        report.check(
            "the staged app was never built, launched or opened by this mode",
            !FileManager.default.fileExists(atPath: native.stageRecord.appBinary)
                && native.notLaunched,
            ["appBinary": native.stageRecord.appBinary, "guiOpened": false]
        )

        // 5. The fresh session still serves both tools and its loopback index ---------------
        let runner = try M14GGuardedRunner(
            paths: paths, root: root, baseInterpreter: facts.basePythonRealpath
        )
        let versionQuery: @Sendable (
            String, ShellEnvironment, TimeInterval, VersionQuerySpecification
        ) -> String? = { executable, environment, timeout, specification in
            runner.guardedVersionQuery(
                executablePath: executable,
                environment: environment,
                timeout: timeout,
                specification: specification
            )
        }
        let bundle = try M14GFixtureService.makeGuarded(
            paths: paths, root: root, baseInterpreter: facts.basePythonRealpath,
            versionQuery: versionQuery
        )
        let snapshot: InventorySnapshot
        do {
            snapshot = try await bundle.service.localSnapshot()
        } catch {
            throw HostFailure("the fresh fixture session did not produce a local snapshot: \(error)")
        }
        let listed = snapshot.entries.map { entry in
            [
                "id": entry.registryID,
                "version": entry.diagnostic.detectedTool.version ?? "",
                "state": entry.diagnostic.detectedTool.state.rawValue,
            ]
        }
        report.check(
            "the fresh session still resolves both installed tools with their installed versions",
            snapshot.entries.count == 2
                && snapshot.entries.allSatisfy { entry in
                    facts.tools.contains {
                        $0.id == entry.registryID
                            && entry.diagnostic.detectedTool.version == $0.installedVersion
                    }
                },
            listed
        )
        var ownershipEvidence: [String: Any] = [:]
        var ownershipOK = true
        for tool in facts.tools {
            guard let entry = snapshot.entries.first(where: { $0.registryID == tool.id }) else {
                ownershipOK = false
                ownershipEvidence[tool.id] = ["entry": "missing"]
                continue
            }
            let outcome = await bundle.service.verifyingOwnership(of: entry)
            if case .verified(let installation) = outcome.outcome {
                let version = installation.pythonEnvironment?.installedVersion
                let ok = installation.manager == .uvTool
                    && sameFile(installation.installationRoot, tool.installationRoot)
                    && version.map { versionEquals($0, tool.installedVersion) } == true
                if !ok { ownershipOK = false }
                ownershipEvidence[tool.id] = [
                    "manager": installation.manager.rawValue,
                    "installationRoot": installation.installationRoot,
                    "version": version ?? "",
                    "matches": ok,
                ]
            } else {
                ownershipOK = false
                ownershipEvidence[tool.id] = ["outcome": String(describing: outcome.outcome)]
            }
        }
        report.check(
            "the real ownership verifier still accepts both uv tool installations and their receipts",
            ownershipOK, ownershipEvidence
        )
        let listenerOpen = M14GTCP.listenerOpen(port: session.proxyPort)
        var transports: [String: Any] = [:]
        var transportsOK = true
        for tool in facts.tools {
            let outcome = await runner.runPyPITransportProbe(project: tool.package)
            switch outcome {
            case .success(let data):
                let text = String(decoding: data, as: UTF8.self)
                let ok = text.contains("\n200\t") || text.contains("\n200 ")
                if !ok { transportsOK = false }
                transports[tool.id] = [
                    "project": tool.package,
                    "httpTrailer": text.suffix(24).trimmingCharacters(in: .whitespacesAndNewlines),
                    "ok": ok,
                ]
            case .failure(let failure):
                transportsOK = false
                transports[tool.id] = ["project": tool.package, "failure": "\(failure)"]
            }
        }
        report.check(
            "the loopback fixture index is still serving the exact public Simple endpoint",
            listenerOpen && transportsOK,
            ["proxy_port": session.proxyPort, "listenerOpen": listenerOpen, "transports": transports]
        )
        report.check(
            "stage-only launched no mutation and attempted no uv lifecycle",
            runner.attempts.isEmpty && runner.launches.allSatisfy {
                ($0["kind"] as? String) != "uv-mutation"
            },
            ["operationAttempts": runner.attempts.count, "spawns": runner.spawns]
        )
        report.check(
            "both installations and their receipts are unchanged after validation",
            installationsStillPresent(facts: facts) && sha256Hex(registryPath) == registryBefore
                && sha256Hex(facts.uvPath) == M14GTrust.uvSHA256
                && stagedReceiptDigests(facts: facts) == receiptsBefore,
            [
                "receipts": stagedReceiptDigests(facts: facts),
                "receiptsBefore": receiptsBefore,
            ]
        )
        report.check(
            "stage-only wrote no control document and left the session serving",
            !FileManager.default.fileExists(atPath: session.stopPath)
                && ((try? FileManager.default.contentsOfDirectory(
                    atPath: facts.root + "/host"
                )) ?? []).allSatisfy { !$0.hasPrefix("control-") },
            ["stop_file": session.stopPath]
        )
        report.fields["runner"] = [
            "spawns": runner.spawns,
            "uvQueries": runner.queryCountSnapshot,
            "pypiTransports": runner.transportCountSnapshot,
            "operationAttempts": runner.attempts,
            "refusals": runner.refused,
        ]
        report.fields["stageOnly"] = [
            "stageRecord": native.stageRecord.path,
            "brokerScript": native.brokerScript,
            "launchScript": native.launchScript,
            "boundaryScript": native.boundaryScript,
            "buildScript": native.buildScript,
            "canary": native.stageRecord.canaryPath,
            "receipts": mailbox.receiptsPath,
            "sessionStillServing": true,
            "guiOpened": false,
            "installationsUntouched": true,
        ]
        guard !report.failed else {
            throw HostRefusal("the fresh fixture session did not pass the stage-only preconditions")
        }
        print("STAGE_ONLY_READY \(native.stageRecord.path)")
    }

    static func pathsEnvironment(facts: M14GInterfaceFacts, tool: M14GToolFacts) -> String {
        facts.toolsRoot + "/" + tool.package
    }

    static func installationsStillPresent(facts: M14GInterfaceFacts) -> Bool {
        facts.tools.allSatisfy { tool in
            let environment = facts.toolsRoot + "/" + tool.package
            return isDirectory(environment)
                && isRegularFile(environment + "/uv-receipt.toml")
                && tool.entryPoints.allSatisfy { isSymlink(facts.binRoot + "/" + $0) }
        }
    }

    static func stagedReceiptDigests(facts: M14GInterfaceFacts) -> [String: String] {
        var digests: [String: String] = [:]
        for tool in facts.tools {
            digests[tool.id] = sha256Hex(
                facts.toolsRoot + "/" + tool.package + "/uv-receipt.toml"
            ) ?? "missing"
        }
        return digests
    }
}

/// A minimal loopback listener probe, used only to show the fixture's index port is still bound.
enum M14GTCP {
    static func listenerOpen(port: Int) -> Bool {
        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        guard descriptor >= 0 else { return false }
        defer { close(descriptor) }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = in_port_t(UInt16(port)).bigEndian
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let result = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { socketAddress in
                connect(descriptor, socketAddress, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        return result == 0
    }
}

// MARK: - Entry

#if !M14G_STAGED_APP
func printUsage() {
    FileHandle.standardError.write(
        Data(
            """
            usage: PythonAcceptanceHost --session <root>/host/session.json \\
            --registry <DefaultDetectors.json> --report <path> \\
            [--service-config <path>] [--app-entry <path>] [--app-source <path>] \\
            [--integrated | --stage-only]\n
            usage: PythonAcceptanceHost --broker --session <root>/host/session.json \\
            --service-config <path> [--deadline <seconds>]\n
            """.utf8
        )
    )
}

@main
struct PythonAcceptanceHost {
    static func main() async {
        let arguments = CommandLine.arguments
        guard let sessionPath = argumentValue("--session", in: arguments) else {
            printUsage()
            exit(2)
        }
        if arguments.contains("--broker") {
            guard let configPath = argumentValue("--service-config", in: arguments) else {
                printUsage()
                exit(2)
            }
            let deadline = argumentValue("--deadline", in: arguments)
                .flatMap { TimeInterval($0) } ?? 3600
            do {
                let session = try M14GHostSession.load(path: sessionPath)
                let root = try M14GOwnedRoot.load(session.root, purpose: "broker start")
                try await M14GBroker.run(
                    session: session, root: root, serviceConfigPath: configPath,
                    deadline: deadline
                )
                exit(0)
            } catch let refusal as HostRefusal {
                FileHandle.standardError.write(Data("REFUSED: \(refusal.description)\n".utf8))
                exit(2)
            } catch {
                FileHandle.standardError.write(Data("FAILED: \(error)\n".utf8))
                exit(3)
            }
        }
        guard let registryPath = argumentValue("--registry", in: arguments),
              let reportPath = argumentValue("--report", in: arguments)
        else {
            printUsage()
            exit(2)
        }
        guard reportPath.hasPrefix("/") else {
            FileHandle.standardError.write(Data("--report must be absolute\n".utf8))
            exit(2)
        }
        let report = HostReport()
        report.fields["argv"] = arguments
        // Nothing is written until the Python-owned root is verified AND the report destination is
        // an admitted leaf inside it. A missing session, a forged root, an outside/traversal/
        // symlinked destination or a replaced ownership record is published to stderr only.
        let session: M14GHostSession
        let root: M14GOwnedRoot
        do {
            session = try M14GHostSession.load(path: sessionPath)
            root = try M14GOwnedRoot.load(session.root, purpose: "host start")
            report.admit(try root.admit(reportPath, purpose: "report"))
        } catch {
            FileHandle.standardError.write(Data("REFUSED: \(error)\n".utf8))
            exit(2)
        }
        do {
            if arguments.contains("--stage-only") {
                try await M14GStageRun.run(
                    session: session,
                    root: root,
                    registryPath: registryPath,
                    report: report,
                    serviceConfigPath: argumentValue("--service-config", in: arguments),
                    appEntryPath: argumentValue("--app-entry", in: arguments),
                    appSourcePath: argumentValue("--app-source", in: arguments)
                )
            } else if arguments.contains("--integrated") {
                try await M14GIntegratedRun.run(
                    session: session,
                    root: root,
                    registryPath: registryPath,
                    report: report,
                    serviceConfigPath: argumentValue("--service-config", in: arguments),
                    appEntryPath: argumentValue("--app-entry", in: arguments),
                    appSourcePath: argumentValue("--app-source", in: arguments)
                )
            } else {
                try await M14GHostRun.run(
                    session: session,
                    root: root,
                    registryPath: registryPath,
                    report: report,
                    serviceConfigPath: argumentValue("--service-config", in: arguments),
                    appEntryPath: argumentValue("--app-entry", in: arguments),
                    appSourcePath: argumentValue("--app-source", in: arguments)
                )
            }
            do {
                try report.emit(in: root)
            } catch {
                FileHandle.standardError.write(
                    Data("cannot write the host report: \(error)\n".utf8)
                )
                exit(3)
            }
            let total = report.checks.count
            let passed = report.checks.filter { ($0["ok"] as? Bool) == true }.count
            print(
                "HOST_REPORT path=\(report.admittedDestination ?? "-") checks=\(passed)/\(total) "
                    + "status=\(report.failed ? "failed" : "passed")"
            )
            exit(report.failed ? 3 : 0)
        } catch let refusal as HostRefusal {
            report.check("host input contract", false, refusal.description)
            try? report.emit(in: root)
            FileHandle.standardError.write(Data("REFUSED: \(refusal.description)\n".utf8))
            exit(2)
        } catch {
            report.check("host completed", false, String(describing: error))
            try? report.emit(in: root)
            FileHandle.standardError.write(Data("FAILED: \(error)\n".utf8))
            exit(3)
        }
    }
}
#endif
