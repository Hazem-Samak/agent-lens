// PEP440VersionTests — M14-C PEP 440 ordering, normalization and specifier vectors.

import Foundation
import Testing
@testable import AgentLensCore

private func v(_ text: String) -> PEP440Version {
    guard let value = PEP440Version(text) else {
        Issue.record("expected a valid PEP 440 version: \(text)")
        fatalError("invalid test vector")
    }
    return value
}

private func expectOrder(_ older: String, _ newer: String) {
    #expect(v(older) < v(newer), "\(older) must sort before \(newer)")
    #expect(v(older) != v(newer))
}

@Test func pep440EpochsAliasesWhitespaceAndTrailingZeros() {
    #expect(v("1!0.1") > v("9.9.9"))
    #expect(v("1.2") == v("1.2.0"))
    #expect(v("1.2").hashValue == v("1.2.0.0").hashValue)
    #expect(v("1.2").normalizedText == "1.2")
    #expect(v("1.0.0.0").normalizedText == "1")
    #expect(v(" v1.2.3 ").normalizedText == "1.2.3")
    #expect(v("1.0-1") == v("1.0.post1"))
    #expect(v("1.0-1").normalizedText == "1.post1")
    #expect(v("1.0c1") == v("1.0rc1"))
    #expect(v("1.0RC1").normalizedText == "1rc1")
    #expect(v("1.0alpha") == v("1.0a0"))
    #expect(v("1.0beta2") == v("1.0b2"))
    #expect(v("1.0preview3") == v("1.0rc3"))
    #expect(v("1.0rev2") == v("1.0.post2"))
    #expect(v("1.0.dev") == v("1.0.dev0"))
    #expect(v("1.0rc").normalizedText == "1rc0")
}

@Test func pep440PrePostDevOrdering() {
    expectOrder("0.86.2.dev1", "0.86.2a1")
    expectOrder("0.86.2a1", "0.86.2b1")
    expectOrder("0.86.2b1", "0.86.2rc1")
    expectOrder("0.86.2rc1", "0.86.2")
    expectOrder("0.86.2", "0.86.2.post1.dev1")
    expectOrder("0.86.2.post1.dev1", "0.86.2.post1")
    expectOrder("0.86.2.post1", "0.86.2.post2")
    expectOrder("1.0", "1.0.post1")
}

@Test func pep440LocalAndArbitrarySizeOrdering() {
    expectOrder("1.0", "1.0+abc")
    expectOrder("1.0+abc", "1.0+abc.1")
    expectOrder("1.0+abc", "1.0+1")
    expectOrder("1.0+1", "1.0+2")
    expectOrder("1.0+1", "1.0+1.0")
    #expect(v("1.0+ABC") == v("1.0+abc"))
    #expect(v("1.0+01") == v("1.0+1"))
    let huge = String(repeating: "9", count: 80)
    let bigger = String(repeating: "9", count: 81)
    expectOrder("1.0.\(huge)", "1.0.\(bigger)")
    expectOrder("1!\(huge).0", "1!\(bigger).0")
    expectOrder("1.0.post\(huge)", "1.0.post\(bigger)")
    expectOrder("1.0.dev\(huge)", "1.0.dev\(bigger)")
    expectOrder("1.0+\(huge)", "1.0+\(bigger)")
}

@Test func pep440RejectsMalformedVersions() {
    for text in [
        "", " ", "1.", ".1", "1..0", "1.0-", "1.0+", "1.0+abc.",
        "1.0foo", "1.0rc1x", "1.0 post1", "1.0+abc/def",
    ] {
        #expect(PEP440Version(text) == nil, "\(text) must be invalid")
    }
    #expect(PEP440Version("1") != nil)
    #expect(PEP440Version("1!1.0") != nil)
    #expect(v("1.0apost") == v("1.0a0.post0"))
    #expect(v("1.0postdev") == v("1.0.post0.dev0"))
    #expect(v("1.0RCdev") == v("1.0rc0.dev0"))
}

@Test func pep440VersionComparisonSchemeUsesTheEngine() {
    #expect(VersionComparison.ordering("0.86.2a1", "0.86.2", scheme: .pep440) == .older)
    #expect(VersionComparison.ordering("1.0", "1.0.0", scheme: .pep440) == .equal)
    #expect(VersionComparison.ordering("1!0.1", "9.9.9", scheme: .pep440) == .newer)
    #expect(VersionComparison.ordering("not a version", "1.0", scheme: .pep440) == nil)
    #expect(VersionStatus.evaluate(
        installed: Version("0.85.0"), latest: Version("0.86.2"), scheme: .pep440
    ) == .updateAvailable(installed: Version("0.85.0"), latest: Version("0.86.2")))
}

@Test func pep440CompatibleAndWildcardSpecifiers() throws {
    let compatible = try PEP440SpecifierSet("~=2.2")
    #expect(compatible.contains(v("2.2")))
    #expect(compatible.contains(v("2.9.9")))
    #expect(!compatible.contains(v("2.1.9")))
    #expect(!compatible.contains(v("3.0")))

    let patchCompatible = try PEP440SpecifierSet("~=1.4.5")
    #expect(patchCompatible.contains(v("1.4.5")))
    #expect(patchCompatible.contains(v("1.4.9")))
    #expect(!patchCompatible.contains(v("1.5.0")))
    #expect(!patchCompatible.contains(v("1.4.4")))

    let wildcard = try PEP440SpecifierSet("==1.2.*")
    #expect(wildcard.contains(v("1.2")))
    #expect(wildcard.contains(v("1.2.3")))
    #expect(wildcard.contains(v("1.2.3.4")))
    #expect(wildcard.contains(v("1.2a1")))
    #expect(!wildcard.contains(v("1.3")))
    #expect(!wildcard.contains(v("1.10")))

    let notWildcard = try PEP440SpecifierSet("!=1.2.*")
    #expect(!notWildcard.contains(v("1.2.3")))
    #expect(notWildcard.contains(v("1.3")))

    #expect(try PEP440SpecifierSet("==1.0.*").contains(v("1")))
    #expect(try PEP440SpecifierSet("==1.0.*").contains(v("1.0.0")))
}

@Test func pep440ExactAndOrderedSpecifierRules() throws {
    let equal = try PEP440SpecifierSet("==1.0")
    #expect(equal.contains(v("1.0.0")))
    #expect(equal.contains(v("1.0+local")))
    #expect(!equal.contains(v("1.0.1")))
    #expect(try PEP440SpecifierSet("==1.0+local").contains(v("1.0+local")))
    #expect(!(try PEP440SpecifierSet("==1.0+local").contains(v("1.0"))))

    let atMost = try PEP440SpecifierSet("<=1.0")
    #expect(atMost.contains(v("1.0")))
    #expect(atMost.contains(v("1.0+local")))
    #expect(atMost.contains(v("1.0a1")))
    #expect(!atMost.contains(v("1.0.1")))

    let atLeast = try PEP440SpecifierSet(">=1.0")
    #expect(atLeast.contains(v("1.0")))
    #expect(atLeast.contains(v("1.0+local")))
    #expect(atLeast.contains(v("1.0.1")))
    #expect(!atLeast.contains(v("1.0a1")))

    let less = try PEP440SpecifierSet("<1.0")
    #expect(less.contains(v("0.9")))
    #expect(!less.contains(v("1.0a1")))
    #expect(!less.contains(v("1.0.dev1")))
    #expect(try PEP440SpecifierSet("<1.0a2").contains(v("1.0a1")))

    let greater = try PEP440SpecifierSet(">1.0")
    #expect(greater.contains(v("1.0.1")))
    #expect(!greater.contains(v("1.0.post1")))
    #expect(!greater.contains(v("1.0+local")))
    #expect(try PEP440SpecifierSet(">1.0.post1").contains(v("1.0.post2")))
}

@Test func pep440ArbitraryEqualityAndCompoundParentheses() throws {
    let arbitrary = try PEP440SpecifierSet("===1.0.0")
    #expect(arbitrary.contains(v("1.0.0")))
    #expect(!arbitrary.contains(v("1.0")))
    #expect(!arbitrary.contains(v("1.0.0.0")))
    #expect(try PEP440SpecifierSet("===ABC-1").contains(v("1.0")) == false)
    #expect(!(try PEP440SpecifierSet("===1.0").contains(v("1.0.0"))))
    #expect(try PEP440SpecifierSet("===V1.0").contains(v("v1.0")))

    let compound = try PEP440SpecifierSet("(>=3.10,<4)")
    #expect(compound.contains(v("3.12.0")))
    #expect(compound.contains(v("3.15.2")))
    #expect(!compound.contains(v("3.9.18")))
    #expect(!compound.contains(v("4.0")))

    let spaced = try PEP440SpecifierSet(" >= 3.10 , != 3.11.* ")
    #expect(spaced.contains(v("3.12.0")))
    #expect(!spaced.contains(v("3.11.9")))
}

@Test func pep440InvalidSpecifierOperandsAreRejected() {
    for text in [
        "", " ", "foo", "== ", "==1.0,", "~=1", "~=1.*", "~=1.2.*",
        "==1.2.*.3", ">=1.2.*", "=== ", "!=1.*.*", "~=1.2+local",
        ">=(>=1.0)", "==1.0,,<2.0",
    ] {
        #expect((try? PEP440SpecifierSet(text)) == nil, "\(text) must be invalid")
    }
    for relation in ["<", ">", "<=", ">="] {
        #expect((try? PEP440SpecifierSet("\(relation)3.12.1+vendor")) == nil)
    }
    #expect((try? PEP440SpecifierSet(">=1.0")) != nil)
    #expect((try? PEP440SpecifierSet("===anything-goes")) != nil)
}

@Test func pep440ExactPinClassificationUsesParsedClauses() throws {
    // Any parsed exact (`==V`) or arbitrary-equality (`===V`) clause is a pin, however the
    // spelling is parenthesized, spaced or compounded. `==V.*` stays a non-exact wildcard bound.
    for text in [
        "==1.0", "===1.0", " == 1.0 ", "(==1.0)", "( === ABC-1 )",
        "(>=0.80,==0.86.2)", ">=0.80,===0.86.2", "== 0.86.2",
    ] {
        #expect(try PEP440SpecifierSet(text).containsExactPin, "\(text) must be an exact pin")
    }
    for text in [
        "==1.0.*", "(==1.0.*)", ">=1.0", "(>=0.80,<0.87)", "!=1.0", "~=1.4",
    ] {
        #expect(try PEP440SpecifierSet(text).containsExactPin == false, "\(text) must not be an exact pin")
    }
}

@Test func pep440ExclusiveComparisonMatchesPyPAPackaging() throws {
    // >0.86.2rc1 admits 0.86.2's final, post and local releases; >0.86.2 excludes its post and
    // local family. The bound is the next comparable point after the specifier, not a plain
    // ordering test.
    let releaseCandidate = try PEP440SpecifierSet(">0.86.2rc1")
    #expect(releaseCandidate.contains(v("0.86.2")))
    #expect(releaseCandidate.contains(v("0.86.2rc2")))
    #expect(releaseCandidate.contains(v("0.86.2.post1")))
    #expect(releaseCandidate.contains(v("0.86.2+local")))
    #expect(!releaseCandidate.contains(v("0.86.2rc1")))
    #expect(!releaseCandidate.contains(v("0.86.2rc1.post1")))
    #expect(!releaseCandidate.contains(v("0.86.2rc1+local")))
    #expect(!releaseCandidate.contains(v("0.86.2.dev1")))
    #expect(!releaseCandidate.contains(v("0.86.1")))

    let finalCandidate = try PEP440SpecifierSet(">0.86.2")
    #expect(finalCandidate.contains(v("0.86.3")))
    #expect(finalCandidate.contains(v("0.86.3.dev0")))
    #expect(!finalCandidate.contains(v("0.86.2")))
    #expect(!finalCandidate.contains(v("0.86.2.post1")))
    #expect(!finalCandidate.contains(v("0.86.2+local")))
    #expect(!finalCandidate.contains(v("0.86.2.dev1")))
    #expect(!finalCandidate.contains(v("0.86.2rc1")))

    // Adjacent dev, pre, post and local boundaries.
    #expect(!(try PEP440SpecifierSet(">1.0.dev1").contains(v("1.0.dev1"))))
    #expect(try PEP440SpecifierSet(">1.0.dev1").contains(v("1.0.dev2")))
    #expect(try PEP440SpecifierSet(">1.0.dev9").contains(v("1.0.dev10")))
    #expect(try PEP440SpecifierSet(">1.0.dev1").contains(v("1.0a1")))
    #expect(!(try PEP440SpecifierSet(">1.0").contains(v("1.0a2"))))
    #expect(try PEP440SpecifierSet(">1.0").contains(v("1.0.1.dev0")))
    #expect(!(try PEP440SpecifierSet(">1.0.post1").contains(v("1.0.post1"))))
    #expect(!(try PEP440SpecifierSet(">1.0.post1").contains(v("1.0.post1.dev1"))))
    #expect(try PEP440SpecifierSet(">1.0.post1").contains(v("1.0.post2")))
    #expect(try PEP440SpecifierSet(">1.0.post1").contains(v("1.0.post2.dev0")))

    // `<V` excludes every dev/pre/post/local release of V when V is not a pre-release, and uses V
    // itself when it is.
    let belowFinal = try PEP440SpecifierSet("<0.86.2")
    #expect(belowFinal.contains(v("0.86.1")))
    #expect(!belowFinal.contains(v("0.86.2")))
    #expect(!belowFinal.contains(v("0.86.2.dev1")))
    #expect(!belowFinal.contains(v("0.86.2rc1")))
    #expect(!belowFinal.contains(v("0.86.2.post1")))
    #expect(!belowFinal.contains(v("0.86.2+local")))

    let belowPre = try PEP440SpecifierSet("<0.86.2rc1")
    #expect(belowPre.contains(v("0.86.2.dev1")))
    #expect(belowPre.contains(v("0.86.2a1")))
    #expect(belowPre.contains(v("0.86.2rc1.dev1")))
    #expect(!belowPre.contains(v("0.86.2rc1")))
    #expect(!belowPre.contains(v("0.86.2")))

    let belowPost = try PEP440SpecifierSet("<0.86.2.post1")
    #expect(!belowPost.contains(v("0.86.2.post1.dev0")))
    #expect(!belowPost.contains(v("0.86.2.post1.dev1")))
    #expect(!belowPost.contains(v("0.86.2.post1")))
    #expect(!belowPost.contains(v("0.86.2.post2")))
}
