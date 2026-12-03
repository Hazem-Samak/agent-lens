// PEP440Version — M14-C PEP 440 version parsing, normalization, ordering and specifiers.
//
// This is deliberately separate from `SemanticVersion` and Homebrew's stable policy: Python
// projects publish epochs, trailing-zero release segments, pre/post/dev releases and local labels
// that SemVer does not model. No fixed-width integer parsing is used anywhere, so arbitrary-size
// numeric segments compare correctly. Equality and hashing use the same normalized key; the raw
// spelling is retained only for `===` arbitrary equality.

import Foundation

public struct PEP440Version: Hashable, Comparable, Sendable, CustomStringConvertible {

    public struct PreRelease: Hashable, Sendable {
        public enum Label: String, Hashable, Sendable, CaseIterable {
            case a
            case b
            case rc
        }

        public let label: Label
        /// Canonical unsigned decimal text (arbitrary size, no leading zeros).
        public let number: String

        init(label: Label, number: String) {
            self.label = label
            self.number = number
        }
    }

    public enum LocalSegment: Hashable, Sendable {
        case numeric(String)
        case text(String)

        var normalizedText: String {
            switch self {
            case .numeric(let value): "n:\(value)"
            case .text(let value): "t:\(value)"
            }
        }
    }

    /// Canonical epoch (unsigned decimal text, no leading zeros).
    public let epoch: String
    /// Canonical release components in their original count (leading zeros removed). Trailing
    /// zeros are significant for a wildcard specifier's width even though equality ignores them.
    public let release: [String]
    public let pre: PreRelease?
    public let post: String?
    public let dev: String?
    public let local: [LocalSegment]?
    /// The trimmed input spelling. Used only for `===` arbitrary equality.
    public let originalText: String

    private let trimmedRelease: [String]
    private let canonicalText: String

    public init?(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let scalars = Array(trimmed.utf8)
        guard scalars.count <= 4_096 else { return nil }
        var index = 0

        func isDigit(_ byte: UInt8) -> Bool { byte >= 0x30 && byte <= 0x39 }
        func isAlpha(_ byte: UInt8) -> Bool {
            (byte >= 0x41 && byte <= 0x5A) || (byte >= 0x61 && byte <= 0x7A)
        }
        func isSeparator(_ byte: UInt8) -> Bool {
            byte == 0x2D || byte == 0x5F || byte == 0x2E // - _ .
        }
        func readDigits(_ cursor: inout Int) -> String? {
            let start = cursor
            while cursor < scalars.count, isDigit(scalars[cursor]) { cursor += 1 }
            guard cursor > start else { return nil }
            return PEP440Version.canonicalDigits(String(decoding: scalars[start..<cursor], as: UTF8.self))
        }
        // PEP 440 permits a leading `v` and surrounding whitespace. Internal whitespace is not
        // part of any grammar and is rejected by the trailing-input check below.
        if scalars[index] == 0x76 || scalars[index] == 0x56 { // v or V
            index += 1
            guard index < scalars.count, isDigit(scalars[index]) else { return nil }
        }

        var epoch = "0"
        let epochStart = index
        if let digits = readDigits(&index), index < scalars.count, scalars[index] == 0x21 { // !
            epoch = digits
            index += 1
        } else {
            index = epochStart
        }

        var release: [String] = []
        guard let first = readDigits(&index) else { return nil }
        release.append(first)
        while index < scalars.count, scalars[index] == 0x2E { // .
            let dot = index
            index += 1
            guard let component = readDigits(&index) else {
                index = dot
                break
            }
            release.append(component)
        }
        guard !release.isEmpty else { return nil }

        func parseLabel(_ allowed: [String: String], cursor: inout Int) -> String? {
            var probe = cursor
            if probe < scalars.count, isSeparator(scalars[probe]) { probe += 1 }
            let match = allowed.keys.filter { spelling in
                let labelBytes = scalars.dropFirst(probe).prefix(spelling.utf8.count)
                return labelBytes.map { byte in
                    (0x41...0x5A).contains(byte) ? byte + 0x20 : byte
                }.elementsEqual(spelling.utf8)
            }.max { $0.utf8.count < $1.utf8.count }
            guard let match, let canonical = allowed[match] else { return nil }
            probe += match.utf8.count
            if probe < scalars.count, isSeparator(scalars[probe]) { probe += 1 }
            cursor = probe
            return canonical
        }

        var pre: PreRelease?
        var probe = index
        if let labelText = parseLabel(
            ["alpha": "a", "a": "a", "beta": "b", "b": "b", "preview": "rc", "pre": "rc", "c": "rc", "rc": "rc"],
            cursor: &probe
        ) {
            let number = readDigits(&probe) ?? "0"
            guard let label = PreRelease.Label(rawValue: labelText) else { return nil }
            pre = PreRelease(label: label, number: number)
            index = probe
        }

        var post: String?
        probe = index
        // Legacy hyphenated post spelling (`1.0-1`) is a hyphen followed immediately by digits.
        if probe < scalars.count, scalars[probe] == 0x2D {
            var numericProbe = probe + 1
            if let number = readDigits(&numericProbe), numericProbe > probe + 1 {
                post = number
                index = numericProbe
            }
        }
        if post == nil {
            probe = index
            if let labelText = parseLabel(["post": "post", "rev": "post", "r": "post"], cursor: &probe),
               labelText == "post" {
                let number = readDigits(&probe) ?? "0"
                post = number
                index = probe
            }
        }

        var dev: String?
        probe = index
        if let labelText = parseLabel(["dev": "dev"], cursor: &probe), labelText == "dev" {
            dev = readDigits(&probe) ?? "0"
            index = probe
        }

        var local: [LocalSegment]?
        if index < scalars.count, scalars[index] == 0x2B { // +
            index += 1
            var segments: [LocalSegment] = []
            var segmentStart = index
            while index < scalars.count {
                let byte = scalars[index]
                if byte == 0x2D || byte == 0x5F || byte == 0x2E {
                    guard index > segmentStart else { return nil }
                    guard let segment = PEP440Version.parseLocalSegment(scalars[segmentStart..<index]) else { return nil }
                    segments.append(segment)
                    index += 1
                    segmentStart = index
                    continue
                }
                guard isAlpha(byte) || isDigit(byte) else { return nil }
                index += 1
            }
            guard index > segmentStart,
                  let segment = PEP440Version.parseLocalSegment(scalars[segmentStart..<index])
            else { return nil }
            segments.append(segment)
            local = segments
        }

        guard index == scalars.count else { return nil }

        self.epoch = epoch
        self.release = release
        self.pre = pre
        self.post = post
        self.dev = dev
        self.local = local
        originalText = trimmed
        trimmedRelease = PEP440Version.trimTrailingZeros(release)
        canonicalText = PEP440Version.makeCanonicalText(
            epoch: epoch,
            release: trimmedRelease,
            pre: pre,
            post: post,
            dev: dev,
            local: local
        )
    }

    public var description: String { canonicalText }

    /// The canonical normalized spelling, used for display and deterministic release grouping.
    public var normalizedText: String { canonicalText }

    public var isPrerelease: Bool { pre != nil || dev != nil }
    public var isPostrelease: Bool { post != nil }
    public var hasLocal: Bool { local != nil }

    public var releaseSegmentCount: Int { release.count }

    /// Epoch plus release, with every pre/post/dev/local component removed.
    var baseVersion: PEP440Version {
        PEP440Version(
            normalizedEpoch: epoch,
            release: release,
            pre: nil,
            post: nil,
            dev: nil,
            local: nil,
            originalText: originalText
        )
    }

    var withoutLocal: PEP440Version {
        guard local != nil else { return self }
        return PEP440Version(
            normalizedEpoch: epoch,
            release: release,
            pre: pre,
            post: post,
            dev: dev,
            local: nil,
            originalText: originalText
        )
    }

    /// `V` with its dev component replaced and every local label dropped. PyPA packaging derives
    /// its exclusive `>V.devN` and `<V` bounds from this shape.
    func withDev(_ number: String) -> PEP440Version {
        PEP440Version(
            normalizedEpoch: epoch,
            release: release,
            pre: pre,
            post: post,
            dev: number,
            local: nil,
            originalText: originalText
        )
    }

    /// `V` with its post component replaced, an explicit dev component and no local label. PyPA
    /// packaging derives its exclusive `>V.postN` bound from this shape.
    func withPost(_ number: String, dev: String?) -> PEP440Version {
        PEP440Version(
            normalizedEpoch: epoch,
            release: release,
            pre: pre,
            post: number,
            dev: dev,
            local: nil,
            originalText: originalText
        )
    }

    /// The next value of an arbitrary-size decimal component (`9` → `10`, `999` → `1000`), used by
    /// the exclusive upper bounds above. Never fixed-width, so no overflow is possible.
    static func incremented(_ digits: String) -> String {
        var bytes = Array(digits.utf8)
        var index = bytes.count - 1
        while index >= 0 {
            if bytes[index] < 0x39 {
                bytes[index] += 1
                return String(decoding: bytes, as: UTF8.self)
            }
            bytes[index] = 0x30
            index -= 1
        }
        return "1" + String(decoding: bytes, as: UTF8.self)
    }

    private init(
        normalizedEpoch: String,
        release: [String],
        pre: PreRelease?,
        post: String?,
        dev: String?,
        local: [LocalSegment]?,
        originalText: String
    ) {
        epoch = normalizedEpoch
        self.release = release
        self.pre = pre
        self.post = post
        self.dev = dev
        self.local = local
        self.originalText = originalText
        trimmedRelease = PEP440Version.trimTrailingZeros(release)
        canonicalText = PEP440Version.makeCanonicalText(
            epoch: normalizedEpoch,
            release: trimmedRelease,
            pre: pre,
            post: post,
            dev: dev,
            local: local
        )
    }

    public static func == (lhs: PEP440Version, rhs: PEP440Version) -> Bool {
        lhs.epoch == rhs.epoch
            && lhs.trimmedRelease == rhs.trimmedRelease
            && lhs.pre == rhs.pre
            && lhs.post == rhs.post
            && lhs.dev == rhs.dev
            && lhs.local == rhs.local
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(epoch)
        hasher.combine(trimmedRelease)
        hasher.combine(pre)
        hasher.combine(post)
        hasher.combine(dev)
        hasher.combine(local)
    }

    /// PEP 440 ordering. Local segments sort after no local label; numeric local segments sort
    /// after alphabetic ones.
    public static func < (lhs: PEP440Version, rhs: PEP440Version) -> Bool {
        compare(lhs, rhs) == .older
    }

    static func compare(_ lhs: PEP440Version, _ rhs: PEP440Version) -> VersionOrdering {
        let epoch = compareNumeric(lhs.epoch, rhs.epoch)
        if epoch != .equal { return epoch }

        let release = compareRelease(lhs.trimmedRelease, rhs.trimmedRelease)
        if release != .equal { return release }

        let pre = comparePre(lhs, rhs)
        if pre != .equal { return pre }

        let post = comparePost(lhs.post, rhs.post)
        if post != .equal { return post }

        let dev = compareDev(lhs.dev, rhs.dev)
        if dev != .equal { return dev }

        return compareLocal(lhs.local, rhs.local)
    }

    // MARK: Parsing helpers

    private static func parseLocalSegment(_ bytes: ArraySlice<UInt8>) -> LocalSegment? {
        guard !bytes.isEmpty else { return nil }
        if bytes.allSatisfy({ $0 >= 0x30 && $0 <= 0x39 }) {
            return .numeric(canonicalDigits(String(decoding: bytes, as: UTF8.self)))
        }
        guard bytes.allSatisfy({
            ($0 >= 0x30 && $0 <= 0x39) || ($0 >= 0x41 && $0 <= 0x5A) || ($0 >= 0x61 && $0 <= 0x7A)
        }) else { return nil }
        return .text(String(decoding: bytes, as: UTF8.self).lowercased())
    }

    private static func canonicalDigits(_ text: String) -> String {
        let stripped = text.drop(while: { $0 == "0" })
        return stripped.isEmpty ? "0" : String(stripped)
    }

    private static func trimTrailingZeros(_ release: [String]) -> [String] {
        var result = release
        while result.count > 1, result.last == "0" { result.removeLast() }
        return result
    }

    private static func makeCanonicalText(
        epoch: String,
        release: [String],
        pre: PreRelease?,
        post: String?,
        dev: String?,
        local: [LocalSegment]?
    ) -> String {
        var result = ""
        if epoch != "0" { result += "\(epoch)!" }
        result += release.joined(separator: ".")
        if let pre { result += "\(pre.label.rawValue)\(pre.number)" }
        if let post { result += ".post\(post)" }
        if let dev { result += ".dev\(dev)" }
        if let local {
            result += "+" + local.map { segment in
                switch segment {
                case .numeric(let value): value
                case .text(let value): value
                }
            }.joined(separator: ".")
        }
        return result
    }

    // MARK: Ordering helpers

    private static func compareNumeric(_ lhs: String, _ rhs: String) -> VersionOrdering {
        if lhs.count != rhs.count { return lhs.count < rhs.count ? .older : .newer }
        if lhs == rhs { return .equal }
        return lhs < rhs ? .older : .newer
    }

    private static func compareRelease(_ lhs: [String], _ rhs: [String]) -> VersionOrdering {
        let count = max(lhs.count, rhs.count)
        for index in 0..<count {
            let left = index < lhs.count ? lhs[index] : "0"
            let right = index < rhs.count ? rhs[index] : "0"
            let result = compareNumeric(left, right)
            if result != .equal { return result }
        }
        return .equal
    }

    private static func comparePre(_ lhs: PEP440Version, _ rhs: PEP440Version) -> VersionOrdering {
        enum Key {
            case negativeInfinity
            case label(PreRelease)
            case positiveInfinity
        }
        func key(_ version: PEP440Version) -> Key {
            if let pre = version.pre { return .label(pre) }
            if version.post == nil, version.dev != nil { return .negativeInfinity }
            return .positiveInfinity
        }
        switch (key(lhs), key(rhs)) {
        case (.negativeInfinity, .negativeInfinity), (.positiveInfinity, .positiveInfinity):
            return .equal
        case (.negativeInfinity, _): return .older
        case (_, .negativeInfinity): return .newer
        case (.positiveInfinity, _): return .newer
        case (_, .positiveInfinity): return .older
        case (.label(let left), .label(let right)):
            let leftRank = PreRelease.Label.allCases.firstIndex(of: left.label)!
            let rightRank = PreRelease.Label.allCases.firstIndex(of: right.label)!
            if leftRank != rightRank { return leftRank < rightRank ? .older : .newer }
            return compareNumeric(left.number, right.number)
        }
    }

    private static func comparePost(_ lhs: String?, _ rhs: String?) -> VersionOrdering {
        switch (lhs, rhs) {
        case (nil, nil): return .equal
        case (nil, _): return .older
        case (_, nil): return .newer
        case (let left?, let right?): return compareNumeric(left, right)
        }
    }

    private static func compareDev(_ lhs: String?, _ rhs: String?) -> VersionOrdering {
        switch (lhs, rhs) {
        case (nil, nil): return .equal
        case (_, nil): return .older
        case (nil, _): return .newer
        case (let left?, let right?): return compareNumeric(left, right)
        }
    }

    private static func compareLocal(_ lhs: [LocalSegment]?, _ rhs: [LocalSegment]?) -> VersionOrdering {
        switch (lhs, rhs) {
        case (nil, nil): return .equal
        case (nil, _): return .older
        case (_, nil): return .newer
        case (let left?, let right?):
            let count = max(left.count, right.count)
            for index in 0..<count {
                if index >= left.count { return .older }
                if index >= right.count { return .newer }
                let result = compareLocalSegment(left[index], right[index])
                if result != .equal { return result }
            }
            return .equal
        }
    }

    private static func compareLocalSegment(_ lhs: LocalSegment, _ rhs: LocalSegment) -> VersionOrdering {
        switch (lhs, rhs) {
        case (.numeric(let left), .numeric(let right)):
            return compareNumeric(left, right)
        case (.text(let left), .text(let right)):
            if left == right { return .equal }
            return left < right ? .older : .newer
        case (.numeric, .text):
            // PEP 440: a numeric segment sorts after an alphabetic segment.
            return .newer
        case (.text, .numeric):
            return .older
        }
    }
}

public enum PEP440SpecifierError: Error, Equatable, Sendable {
    case syntax
    case invalidOperand
    case wildcardNotAllowed
    case compatibleReleaseRequiresTwoSegments
}

/// A comma-AND set of PEP 440 version specifiers, including `Requires-Python`'s optional outer
/// parentheses. An empty requirement is invalid; absence is handled by the caller as unconstrained.
public struct PEP440SpecifierSet: Equatable, Sendable, CustomStringConvertible {

    private enum Operator: String, Equatable, Sendable {
        case arbitraryEqual = "==="
        case compatible = "~="
        case equal = "=="
        case notEqual = "!="
        case lessOrEqual = "<="
        case greaterOrEqual = ">="
        case less = "<"
        case greater = ">"
    }

    private struct Clause: Equatable, Sendable {
        let op: Operator
        let version: PEP440Version?
        let arbitraryText: String?
        let wildcardBase: PEP440Version?

        var description: String {
            switch op {
            case .arbitraryEqual: "===\(arbitraryText ?? "")"
            case .compatible, .equal, .notEqual, .lessOrEqual, .greaterOrEqual, .less, .greater:
                op.rawValue + (version?.originalText ?? "")
            }
        }

        func contains(_ candidate: PEP440Version) -> Bool {
            switch op {
            case .arbitraryEqual:
                return candidate.originalText.lowercased() == (arbitraryText ?? "").lowercased()
            case .equal:
                return Self.equalMatch(candidate, version: version, wildcardBase: wildcardBase)
            case .notEqual:
                return !Self.equalMatch(candidate, version: version, wildcardBase: wildcardBase)
            case .compatible:
                guard let base = version else { return false }
                var prefix = base.release
                if prefix.count > 1 { prefix.removeLast() }
                let wildcard = Self.prefixMatch(
                    candidate,
                    epoch: base.epoch,
                    release: prefix
                )
                return wildcard && PEP440Version.compare(candidate, base) != .older
            case .lessOrEqual:
                guard let base = version else { return false }
                return PEP440Version.compare(candidate.withoutLocal, base) != .newer
            case .greaterOrEqual:
                guard let base = version else { return false }
                return PEP440Version.compare(candidate.withoutLocal, base) != .older
            case .less:
                guard let base = version else { return false }
                // PyPA packaging: `<V` is `<V` when V is a pre-release, and `<V.dev0` otherwise, so
                // no dev, pre, post or local release of V itself can satisfy `<V`.
                let bound = base.isPrerelease ? base : base.withDev("0")
                return PEP440Version.compare(candidate, bound) == .older
            case .greater:
                guard let base = version else { return false }
                // PyPA packaging: the exclusive lower bound is the next comparable point after V.
                // `>V.devN` starts at `V.dev(N+1)`; `>V.postN` starts at `V.post(N+1).dev0`; for a
                // final or pre-release V every post-release of V and V's own local labels stay
                // excluded. `>0.86.2rc1` therefore still accepts `0.86.2.post1`, while `>0.86.2`
                // rejects `0.86.2.post1`.
                if let dev = base.dev {
                    return PEP440Version.compare(
                        candidate, base.withDev(PEP440Version.incremented(dev))
                    ) != .older
                }
                if let post = base.post {
                    return PEP440Version.compare(
                        candidate,
                        base.withPost(PEP440Version.incremented(post), dev: "0")
                    ) != .older
                }
                guard PEP440Version.compare(candidate, base) == .newer else { return false }
                // Same epoch, release family and pre-release label as V, and either no dev release
                // or a post-release: the post-release/local family of V itself.
                if candidate.baseVersion == base.baseVersion,
                   candidate.pre == base.pre,
                   candidate.dev == nil || candidate.post != nil {
                    return false
                }
                return true
            }
        }

        private static func equalMatch(
            _ candidate: PEP440Version,
            version: PEP440Version?,
            wildcardBase: PEP440Version?
        ) -> Bool {
            if let wildcardBase {
                return prefixMatch(
                    candidate,
                    epoch: wildcardBase.epoch,
                    release: wildcardBase.release
                )
            }
            guard let version else { return false }
            if version.hasLocal {
                return candidate == version
            }
            return candidate.withoutLocal == version
        }

        private static func prefixMatch(
            _ candidate: PEP440Version,
            epoch: String,
            release: [String]
        ) -> Bool {
            guard candidate.epoch == epoch else { return false }
            for index in 0..<release.count {
                let value = index < candidate.release.count ? candidate.release[index] : "0"
                if value != release[index] { return false }
            }
            return true
        }
    }

    private let clauses: [Clause]
    public let description: String

    public init(_ text: String) throws {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw PEP440SpecifierError.syntax }

        var expression = trimmed
        if expression.hasPrefix("("), expression.hasSuffix(")") {
            let inner = String(expression.dropFirst().dropLast())
            if Self.parenthesesBalanced(inner) {
                expression = inner.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        guard !expression.isEmpty else { throw PEP440SpecifierError.syntax }

        let parts = expression.split(separator: ",", omittingEmptySubsequences: false)
        guard !parts.isEmpty else { throw PEP440SpecifierError.syntax }
        var clauses: [Clause] = []
        for rawPart in parts {
            let part = rawPart.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !part.isEmpty else { throw PEP440SpecifierError.syntax }
            clauses.append(try Self.parseClause(part))
        }
        self.clauses = clauses
        description = clauses.map(\.description).joined(separator: ",")
    }

    public func contains(_ version: PEP440Version) -> Bool {
        clauses.allSatisfy { $0.contains(version) }
    }

    /// True when any parsed clause pins one exact version: `==V` without a wildcard, or `===V`.
    /// Policy callers test this parsed form rather than raw text, so a parenthesized or spaced
    /// spelling cannot hide a pin. `==V.*` matches a release prefix and is deliberately not a pin.
    var containsExactPin: Bool {
        clauses.contains { clause in
            switch clause.op {
            case .arbitraryEqual: return true
            case .equal: return clause.wildcardBase == nil
            default: return false
            }
        }
    }

    private static func parenthesesBalanced(_ text: String) -> Bool {
        var depth = 0
        for character in text {
            if character == "(" { depth += 1 }
            if character == ")" {
                depth -= 1
                if depth < 0 { return false }
            }
        }
        return depth == 0
    }

    private static func parseClause(_ text: String) throws -> Clause {
        let operators: [Operator] = [
            .arbitraryEqual, .compatible, .equal, .notEqual,
            .lessOrEqual, .greaterOrEqual, .less, .greater,
        ]
        guard let op = operators.first(where: { text.hasPrefix($0.rawValue) }) else {
            throw PEP440SpecifierError.syntax
        }
        var operand = String(text.dropFirst(op.rawValue.count))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !operand.isEmpty else { throw PEP440SpecifierError.invalidOperand }

        if op == .arbitraryEqual {
            guard !operand.contains(where: { $0.isWhitespace }) else {
                throw PEP440SpecifierError.invalidOperand
            }
            return Clause(op: op, version: nil, arbitraryText: operand, wildcardBase: nil)
        }

        if operand.hasSuffix(".*") {
            guard op == .equal || op == .notEqual else {
                throw PEP440SpecifierError.wildcardNotAllowed
            }
            operand = String(operand.dropLast(2))
            guard !operand.isEmpty, !operand.contains("*"),
                  let base = PEP440Version(operand),
                  base.pre == nil, base.post == nil, base.dev == nil, base.local == nil
            else { throw PEP440SpecifierError.invalidOperand }
            return Clause(op: op, version: nil, arbitraryText: nil, wildcardBase: base)
        }
        guard !operand.contains("*") else { throw PEP440SpecifierError.wildcardNotAllowed }
        guard let version = PEP440Version(operand) else {
            throw PEP440SpecifierError.invalidOperand
        }
        if version.hasLocal, op != .equal, op != .notEqual {
            throw PEP440SpecifierError.invalidOperand
        }
        if op == .compatible, version.release.count < 2 {
            throw PEP440SpecifierError.compatibleReleaseRequiresTwoSegments
        }
        return Clause(op: op, version: version, arbitraryText: nil, wildcardBase: nil)
    }
}
