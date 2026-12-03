// CapabilityMatrixTests — M11-F: the published capability matrix is enforced against the registry,
// and a new tool can be contributed as data only. M13-F extends the mutation grammar to exact
// Homebrew formula/cask cells and a deterministic multi-manager order. M14-E extends the declared
// package and latest-check grammar to the read-only `uvTool` and `pip` Python candidates. M14-H
// adds the exact `uvTool` mutation segment for the two owner-authorized, independently accepted
// grants, and still rejects every `pip` mutation claim (there is no `pip` AcceptedOperation).
//
// Two independent properties:
//
// 1. MATRIX TRUTH. `docs/capability-matrix.md` is parsed deterministically (fixed header, nine
//    cells, no escaping) and checked against `DetectorRegistry.loadDefault()`. Identity cells must
//    match exactly; capability cells obey the M11-F/M13-F/M14-E rules: Update/Uninstall `yes` only
//    for an accepted operation of the matching kind plus a declared candidate of that same
//    manager, latest-check `yes` only for a declared npm, formula, (M13-B) cask, or (M14-E)
//    Python candidate whose segment states the affirmative verified public-PyPI condition, and
//    every row carries limits. Multiple accepted, proved managers in one mutation cell are emitted
//    in the fixed order npm, homebrewFormula, homebrewCask, uvTool joined by `; `. A `pip` mutation
//    claim is never accepted: it has no AcceptedOperation case at all. A seeded corruption must
//    fail the same agreement function, so a green run cannot be vacuous.
//
// 2. DATA-ONLY CONTRIBUTION. The current bundled detectors plus one extra definition are loaded
//    through the production JSON validator and detector builder, and the extra tool is detected in
//    a synthetic tree. The production registry's id list is asserted unchanged in the same test.

import Testing
import Foundation
@testable import AgentLensCore

// MARK: - Matrix model and parser

private let capabilityMatrixHeader =
    "| id | display name | category | tested fixture | declared packages | latest-check | Update | Uninstall | known limits |"

private let capabilityMatrixColumns = [
    "id", "display name", "category", "tested fixture", "declared packages",
    "latest-check", "Update", "Uninstall", "known limits",
]

private struct CapabilityMatrixRow: Equatable {
    let id: String
    let displayName: String
    let category: String
    let testedFixture: String
    let declaredPackages: String
    let latestCheck: String
    let update: String
    let uninstall: String
    let knownLimits: String
}

private enum CapabilityMatrixParseError: Error, CustomStringConvertible {
    case missingHeader
    case missingSeparator
    case malformedRow(line: Int, reason: String)
    case emptyTable

    var description: String {
        switch self {
        case .missingHeader:
            return "missing exact capability-matrix header line"
        case .missingSeparator:
            return "missing markdown separator line after the header"
        case .malformedRow(let line, let reason):
            return "malformed matrix row on line \(line): \(reason)"
        case .emptyTable:
            return "capability matrix contains no data rows"
        }
    }
}

/// The cells between the outer pipes. Returns nil when the line is not a pipe-delimited row.
private func matrixCells(of line: String) -> [String]? {
    guard line.hasPrefix("|") else { return nil }
    let components = line.split(separator: "|", omittingEmptySubsequences: false)
    guard components.count >= 3, components.first?.isEmpty == true, components.last?.isEmpty == true
    else { return nil }
    return components.dropFirst().dropLast().map {
        $0.trimmingCharacters(in: .whitespaces)
    }
}

private func matrixRowID(of line: String) -> String? {
    guard let cells = matrixCells(of: line), let first = cells.first else { return nil }
    return first
}

private func isMatrixSeparator(_ line: String) -> Bool {
    guard let cells = matrixCells(of: line), cells.count == capabilityMatrixColumns.count else {
        return false
    }
    return cells.allSatisfy {
        $0.range(of: #"^:?-{3,}:?$"#, options: .regularExpression) != nil
    }
}

private func parseCapabilityMatrix(_ markdown: String) throws -> [CapabilityMatrixRow] {
    let lines = markdown.components(separatedBy: .newlines)
    guard let headerIndex = lines.firstIndex(of: capabilityMatrixHeader) else {
        throw CapabilityMatrixParseError.missingHeader
    }
    let separatorIndex = headerIndex + 1
    guard separatorIndex < lines.count, isMatrixSeparator(lines[separatorIndex]) else {
        throw CapabilityMatrixParseError.missingSeparator
    }

    var rows: [CapabilityMatrixRow] = []
    var index = separatorIndex + 1
    while index < lines.count, lines[index].hasPrefix("|") {
        let line = lines[index]
        guard let cells = matrixCells(of: line) else {
            throw CapabilityMatrixParseError.malformedRow(
                line: index + 1, reason: "not a pipe-delimited row"
            )
        }
        guard cells.count == capabilityMatrixColumns.count else {
            throw CapabilityMatrixParseError.malformedRow(
                line: index + 1,
                reason: "expected \(capabilityMatrixColumns.count) cells, found \(cells.count)"
            )
        }
        guard let id = cells.first, !id.isEmpty else {
            throw CapabilityMatrixParseError.malformedRow(line: index + 1, reason: "empty id")
        }
        for (column, cell) in zip(capabilityMatrixColumns, cells) where cell.isEmpty {
            throw CapabilityMatrixParseError.malformedRow(
                line: index + 1, reason: "empty '\(column)' cell"
            )
        }
        rows.append(
            CapabilityMatrixRow(
                id: cells[0],
                displayName: cells[1],
                category: cells[2],
                testedFixture: cells[3],
                declaredPackages: cells[4],
                latestCheck: cells[5],
                update: cells[6],
                uninstall: cells[7],
                knownLimits: cells[8]
            )
        )
        index += 1
    }

    guard !rows.isEmpty else { throw CapabilityMatrixParseError.emptyTable }
    return rows
}

// MARK: - Agreement rules

private let exactNpmMutationYes = "yes: npm (verified npm-global copies only)"
private let exactFormulaMutationYes =
    "yes: homebrewFormula (verified Homebrew formula copies only)"
private let exactCaskMutationYes =
    "yes: homebrewCask (verified Homebrew cask copies only)"
/// M14-H: the only positive Python mutation segment. It is emitted only for a definition whose
/// `acceptedOperations` contains the matching uv operation AND that declares a `.uvTool` candidate,
/// so it can never be inferred from a declaration or from a verified copy alone.
private let exactUvToolMutationYes =
    "yes: uvTool (verified uv tool copies only)"

/// M14-E: exact Python latest-check segments. Each states the affirmative verified public-PyPI
/// condition instead of an unconditional capability, and the conditional `pip` segment records the
/// current supported-layout reality: no affirmative pip provenance, so no PyPI request.
private let exactUvToolLatestYes =
    "yes: uvTool (affirmative verified public-PyPI provenance only)"
private let exactPipLatestYes =
    "yes: pip (conditional affirmative verified public-PyPI provenance only, current supported pip/pipx layouts report unknown)"

/// `AcceptedOperation` still has no `pip` case in M14-H, so any cell that starts this segment is
/// rejected regardless of the rest of the cell. The positive `uvTool` segment is not listed here;
/// it is a real capability checked by the exact agreement rules below.
private let pythonMutationClaimPrefixes = ["yes: pip"]

/// A cell of the form `<prefix> <non-empty reason>`.
private func reasonCell(_ cell: String, prefix: String) -> String? {
    guard cell.hasPrefix(prefix) else { return nil }
    let reason = cell.dropFirst(prefix.count).trimmingCharacters(in: .whitespaces)
    return reason.isEmpty ? nil : reason
}

private func isReasonCell(_ cell: String, prefix: String) -> Bool {
    reasonCell(cell, prefix: prefix) != nil
}

/// Distinctive carry-forward substrings that bind the limits to the right row.
private let requiredLimitMarkers: [String: [String]] = [
    "opencode": ["opencode2"],
    "gemini": ["2026-12-18", "antigravity-cli"],
    "cline": ["2027-05-18"],
    "aider": ["3747", "index provenance is unknown", "read-only diagnostics"],
    "goose": ["pressly", "block-goose-cli"],
    "agy": ["~/.gemini/bin"],
    "dsh": ["Dancer"],
    "hermes": ["standalone wrapper", "index provenance is unknown", "read-only diagnostics"],
]

/// The cross-row classification note must be present and substantive.
private let requiredDocumentSubstrings = [
    "/lib/node_modules/",
    "/Cellar/",
    "standalone classification",
    "verified cask copy is Homebrew-owned",
    "not formula proof",
    "synthetic <layout>",
    // M14-E/Python latest-check grammar, its conditional provenance wording, and (M14-H) the single
    // positive uvTool mutation segment are pinned so the cross-row note cannot silently lose them.
    // The longer order pin subsumes the npm/formula/cask prefix, so no separate short pin is kept.
    "fixed order `npm`, `homebrewFormula`, `homebrewCask`, `uvTool`, `pip`",
    "affirmative verified public-PyPI provenance",
    "current supported pip/pipx layouts report unknown",
    "There is exactly one positive Python mutation segment",
    "`AcceptedOperation` has no `pip` case",
    "fixed order `npm`, `homebrewFormula`, `homebrewCask`, `uvTool`",
    // M13 replaced the old "not yet an app button" prohibition with the affirmative native-app
    // claim. The replacement is pinned here so the cross-row note cannot silently lose either
    // the Homebrew Update/Uninstall offer or the R7 cask support-class boundary.
    "The native app offers Homebrew Update",
    "app artifacts or uninstall stanzas cannot be modified",
]

private enum MutationCapability {
    case update
    case uninstall
}

/// Exact affirmative segments, in the one documented order npm, homebrewFormula, homebrewCask,
/// uvTool. A segment is emitted only when BOTH the matching kind-specific operation is accepted AND
/// the detector declares a candidate of that same manager kind. An accepted grant with no matching
/// declaration is never advertised, and a declaration with no grant never produces a `yes`.
private func mutationYesSegments(
    capability: MutationCapability,
    definition: DetectorDefinition
) -> [String] {
    let declaresNPM = definition.packages.contains { $0.manager == .npm }
    let declaresFormula = definition.packages.contains { $0.manager == .homebrewFormula }
    let declaresCask = definition.packages.contains { $0.manager == .homebrewCask }
    let declaresUvTool = definition.packages.contains { $0.manager == .uvTool }
    var segments: [String] = []
    switch capability {
    case .update:
        if declaresNPM && definition.acceptedOperations.contains(.npmUpdate) {
            segments.append(exactNpmMutationYes)
        }
        if declaresFormula && definition.acceptedOperations.contains(.homebrewFormulaUpdate) {
            segments.append(exactFormulaMutationYes)
        }
        if declaresCask && definition.acceptedOperations.contains(.homebrewCaskUpdate) {
            segments.append(exactCaskMutationYes)
        }
        if declaresUvTool && definition.acceptedOperations.contains(.uvToolUpdate) {
            segments.append(exactUvToolMutationYes)
        }
    case .uninstall:
        if declaresNPM && definition.acceptedOperations.contains(.npmUninstall) {
            segments.append(exactNpmMutationYes)
        }
        if declaresFormula && definition.acceptedOperations.contains(.homebrewFormulaUninstall) {
            segments.append(exactFormulaMutationYes)
        }
        if declaresCask && definition.acceptedOperations.contains(.homebrewCaskUninstall) {
            segments.append(exactCaskMutationYes)
        }
        if declaresUvTool && definition.acceptedOperations.contains(.uvToolUninstall) {
            segments.append(exactUvToolMutationYes)
        }
    }
    return segments
}

private func mutationCellProblems(
    _ cell: String,
    label: String,
    capability: MutationCapability,
    definition: DetectorDefinition
) -> [String] {
    var problems: [String] = []
    // M14-H: a `pip` mutation claim is never valid because `AcceptedOperation` has no `pip` case.
    // It is rejected here regardless of what else the cell says, so it cannot hide beside a valid
    // Homebrew or uvTool segment.
    for prefix in pythonMutationClaimPrefixes where cell.contains(prefix) {
        problems.append(
            "\(definition.id) \(label) claims '\(cell)' but there is no pip accepted operation; a pip operation claim can never be accepted"
        )
    }
    let expected = mutationYesSegments(capability: capability, definition: definition)
    if expected.isEmpty {
        if cell.hasPrefix("yes:") {
            problems.append(
                "\(definition.id) \(label) claims '\(cell)' without a matching accepted \(label.lowercased()) operation and declared manager candidate"
            )
            return problems
        }
        guard isReasonCell(cell, prefix: "informational: ")
            || isReasonCell(cell, prefix: "disabled: ")
        else {
            problems.append(
                "\(definition.id) \(label) must be an exact 'yes: <manager> (<proof scope>)' only for a matching accepted operation and matching declared manager, otherwise 'informational: <reason>' or 'disabled: <reason>'"
            )
            return problems
        }
        return problems
    }
    let expectedCell = expected.joined(separator: "; ")
    guard cell == expectedCell else {
        problems.append(
            "\(definition.id) \(label) must be exactly '\(expectedCell)' for its accepted operations and declared manager kinds, found '\(cell)'"
        )
        return problems
    }
    return problems
}

/// M14-E: the fixed latest-check order and the exact Python segments. A Python segment is emitted
/// only for a declared candidate of that same manager; each one states the affirmative verified
/// public-PyPI condition instead of promising an unconditional query.
private func latestCheckProblems(
    _ cell: String,
    definition: DetectorDefinition
) -> [String] {
    var problems: [String] = []
    let hasNPM = definition.packages.contains { $0.manager == .npm }
    let hasFormula = definition.packages.contains { $0.manager == .homebrewFormula }
    let hasCask = definition.packages.contains { $0.manager == .homebrewCask }
    let hasUvTool = definition.packages.contains { $0.manager == .uvTool }
    let hasPip = definition.packages.contains { $0.manager == .pip }

    if hasNPM || hasFormula || hasCask || hasUvTool || hasPip {
        var expected: [String] = []
        if hasNPM { expected.append("yes: npm") }
        if hasFormula { expected.append("yes: homebrewFormula") }
        // M13-B ships the read-only cask latest-check; a declared cask now lists the capability
        // beside any npm/formula probe. The cell still never implies a cask mutation.
        if hasCask { expected.append("yes: homebrewCask") }
        // M14-E appends the Python managers after the existing order. The segments are
        // conditional vocabulary: admission still requires affirmative public-PyPI provenance.
        if hasUvTool { expected.append(exactUvToolLatestYes) }
        if hasPip { expected.append(exactPipLatestYes) }
        let expectedCell = expected.joined(separator: "; ")
        if cell != expectedCell {
            problems.append(
                "\(definition.id) latest-check must be '\(expectedCell)' for its declared npm/formula/cask/uvTool/pip candidates in that fixed order, found '\(cell)'"
            )
        }
    } else if !isReasonCell(cell, prefix: "disabled: ") {
        problems.append(
            "\(definition.id) latest-check must be 'disabled: <reason>' when no npm, formula, cask, uvTool, or pip candidate is declared, found '\(cell)'"
        )
    }
    // A false cask capability claim is rejected even though the cask probe now ships.
    if cell.contains("yes: homebrewCask") && !hasCask {
        problems.append(
            "\(definition.id) latest-check claims 'yes: homebrewCask' without a declared cask"
        )
    }
    // M14-E: neither Python segment may be claimed without the matching declaration, and neither
    // may claim a package identity or an unconditional query.
    if cell.contains("yes: uvTool") && !hasUvTool {
        problems.append(
            "\(definition.id) latest-check claims 'yes: uvTool' without a declared uvTool candidate"
        )
    }
    if cell.contains("yes: pip") && !hasPip {
        problems.append(
            "\(definition.id) latest-check claims 'yes: pip' without a declared pip candidate"
        )
    }
    if cell.contains("uvTool:") || cell.contains("pip:") {
        problems.append(
            "\(definition.id) latest-check must name managers and their proof condition, never a package identity"
        )
    }
    return problems
}

private func matrixProblems(
    markdown: String,
    definitions: [DetectorDefinition]
) -> [String] {
    let rows: [CapabilityMatrixRow]
    do {
        rows = try parseCapabilityMatrix(markdown)
    } catch {
        return ["matrix parse failed: \(error)"]
    }

    var problems: [String] = []
    let registryIDs = definitions.map(\.id)
    let rowIDs = rows.map(\.id)
    if rowIDs != registryIDs {
        problems.append(
            "matrix ids \(rowIDs) do not equal registry ids \(registryIDs) in registry order"
        )
    }
    let duplicateIDs = Dictionary(grouping: rowIDs, by: { $0 })
        .filter { $0.value.count > 1 }
        .keys
        .sorted()
    if !duplicateIDs.isEmpty {
        problems.append("duplicate matrix ids: \(duplicateIDs)")
    }
    let unknownIDs = Set(rowIDs).subtracting(registryIDs).sorted()
    if !unknownIDs.isEmpty {
        problems.append("matrix rows not present in the registry: \(unknownIDs)")
    }

    let rowsByID = Dictionary(rows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    for definition in definitions {
        guard let row = rowsByID[definition.id] else {
            problems.append("missing matrix row for \(definition.id)")
            continue
        }
        if row.displayName != definition.displayName {
            problems.append(
                "\(definition.id) display name '\(row.displayName)' != '\(definition.displayName)'"
            )
        }
        if row.category != definition.category.rawValue {
            problems.append(
                "\(definition.id) category '\(row.category)' != '\(definition.category.rawValue)'"
            )
        }
        let layout = definition.fixture?.layout ?? "(no fixture)"
        let expectedFixture = "synthetic \(layout)"
        if row.testedFixture != expectedFixture {
            problems.append(
                "\(definition.id) tested fixture '\(row.testedFixture)' != '\(expectedFixture)'"
            )
        }
        let expectedPackages = definition.packages.isEmpty
            ? "none"
            : definition.packages.map { "\($0.manager.rawValue):\($0.name)" }
                .joined(separator: "; ")
        if row.declaredPackages != expectedPackages {
            problems.append(
                "\(definition.id) declared packages '\(row.declaredPackages)' != '\(expectedPackages)'"
            )
        }

        problems += latestCheckProblems(row.latestCheck, definition: definition)
        problems += mutationCellProblems(
            row.update, label: "Update", capability: .update, definition: definition
        )
        problems += mutationCellProblems(
            row.uninstall, label: "Uninstall", capability: .uninstall, definition: definition
        )

        if row.knownLimits.trimmingCharacters(in: .whitespaces).isEmpty {
            problems.append("\(definition.id) known limits cell is empty")
        }
        for marker in requiredLimitMarkers[definition.id] ?? [] where !row.knownLimits.contains(marker) {
            problems.append("\(definition.id) known limits are missing required '\(marker)'")
        }
    }

    for required in requiredDocumentSubstrings where !markdown.contains(required) {
        problems.append("capability matrix is missing the cross-row note substring '\(required)'")
    }
    return problems
}

// MARK: - Matrix file location

private var capabilityMatrixFileURL: URL {
    URL(fileURLWithPath: #filePath) // Tests/AgentLensCoreTests/CapabilityMatrixTests.swift
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .appendingPathComponent("docs/capability-matrix.md")
}

// MARK: - Seeded corruption helpers (work on a copy; the real doc is never written)

private func replacingMatrixCell(
    in markdown: String,
    rowID: String,
    columnIndex: Int,
    with value: String
) -> String? {
    var lines = markdown.components(separatedBy: .newlines)
    guard let lineIndex = lines.firstIndex(where: { matrixRowID(of: $0) == rowID }),
          var cells = matrixCells(of: lines[lineIndex]),
          cells.count == capabilityMatrixColumns.count,
          (0..<capabilityMatrixColumns.count).contains(columnIndex)
    else {
        return nil
    }
    cells[columnIndex] = value
    lines[lineIndex] = "| " + cells.joined(separator: " | ") + " |"
    return lines.joined(separator: "\n")
}

private func droppingMatrixRow(in markdown: String, rowID: String) -> String? {
    var lines = markdown.components(separatedBy: .newlines)
    let originalCount = lines.count
    lines.removeAll { matrixRowID(of: $0) == rowID }
    guard lines.count < originalCount else { return nil }
    return lines.joined(separator: "\n")
}

// MARK: - In-memory promotion proofs (never written to the bundled registry)

private func derivedDefinition(
    _ definition: DetectorDefinition,
    acceptedOperations: [AcceptedOperation],
    packages: [DeclaredPackage]? = nil
) throws -> DetectorDefinition {
    try DetectorDefinition(
        id: definition.id,
        displayName: definition.displayName,
        executableName: definition.executableName,
        extraSearchRoots: definition.extraSearchRoots,
        fixture: definition.fixture,
        category: definition.category,
        packages: packages ?? definition.packages,
        informationURL: definition.informationURL,
        uninstallInstructionsURL: definition.uninstallInstructionsURL,
        versionQuery: definition.versionQuery,
        acceptedOperations: acceptedOperations
    )
}

private func definitionsReplacing(
    _ definitions: [DetectorDefinition],
    id: String,
    with replacement: DetectorDefinition
) -> [DetectorDefinition] {
    definitions.map { $0.id == id ? replacement : $0 }
}

// MARK: - Fixtures

@discardableResult
private func makeContributionExecutable(script: String, at fileURL: URL) throws -> String {
    try Data("#!/bin/sh\n\(script)\n".utf8).write(to: fileURL)
    try FileManager.default.setAttributes(
        [.posixPermissions: 0o755], ofItemAtPath: fileURL.path
    )
    return fileURL.path
}

private func contributionTempRoot(_ label: String) throws -> URL {
    let environment = ProcessInfo.processInfo.environment
    guard let basePath = [environment["AGENT_LENS_TEST_SCRATCH"], environment["TMPDIR"]]
        .compactMap({ $0 })
        .first(where: { !$0.isEmpty })
    else {
        throw NSError(
            domain: "AgentLensTests", code: 1,
            userInfo: [NSLocalizedDescriptionKey: "no approved test scratch root is available"]
        )
    }
    let base = URL(fileURLWithPath: basePath, isDirectory: true).resolvingSymlinksInPath()
    let dir = base.appendingPathComponent(
        "agentlens-m11f-\(label)-\(UUID().uuidString)", isDirectory: true
    )
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir.resolvingSymlinksInPath()
}

private func contributionEnvironment(pathEntries: [URL]) -> ShellEnvironment {
    let joined = pathEntries.map(\.path).joined(separator: ":")
    return ShellEnvironment(
        shellPath: "/bin/zsh",
        pathEntries: pathEntries.map(\.path),
        pathJoined: joined,
        raw: ["PATH": joined],
        isDegraded: false
    )
}

// MARK: - Agreement tests

@Test func capabilityMatrixMatchesTheBundledRegistry() throws {
    let definitions = try DetectorRegistry.loadDefault()
    let markdown = try String(contentsOf: capabilityMatrixFileURL, encoding: .utf8)
    let problems = matrixProblems(markdown: markdown, definitions: definitions)
    #expect(
        problems.isEmpty,
        "capability matrix disagreements: \(problems.joined(separator: "; "))"
    )
}

@Test func capabilityMatrixAgreementRejectsSeededCorruption() throws {
    let definitions = try DetectorRegistry.loadDefault()
    let markdown = try String(contentsOf: capabilityMatrixFileURL, encoding: .utf8)
    #expect(matrixProblems(markdown: markdown, definitions: definitions).isEmpty)

    // A false Update claim: opencode has no accepted operations, so the exact `yes` cell must fail.
    let falseYes = try #require(
        replacingMatrixCell(
            in: markdown, rowID: "opencode", columnIndex: 6, with: exactNpmMutationYes
        ),
        "the seeded Update-cell mutation must apply to the real matrix"
    )
    let falseYesProblems = matrixProblems(markdown: falseYes, definitions: definitions)
    #expect(!falseYesProblems.isEmpty)
    #expect(
        falseYesProblems.contains { $0.contains("opencode") && $0.contains("Update") },
        "the seeded false Update claim must be named: \(falseYesProblems)"
    )

    // A false cask latest-check claim: grok declares no package at all, so the shipped cask probe
    // can never serve it. The blanket prohibition is gone, but the new rule still rejects this.
    let falseCaskYes = try #require(
        replacingMatrixCell(
            in: markdown, rowID: "grok", columnIndex: 5, with: "yes: homebrewCask"
        ),
        "the seeded cask latest-check mutation must apply to the real matrix"
    )
    let falseCaskProblems = matrixProblems(markdown: falseCaskYes, definitions: definitions)
    #expect(!falseCaskProblems.isEmpty)
    #expect(
        falseCaskProblems.contains { $0.contains("grok") && $0.contains("homebrewCask") },
        "the seeded false cask latest-check claim must be named: \(falseCaskProblems)"
    )

    // A dropped row: the id set/order must no longer agree with the registry.
    let droppedRow = try #require(
        droppingMatrixRow(in: markdown, rowID: "opencode"),
        "the seeded row drop must apply to the real matrix"
    )
    let droppedRowProblems = matrixProblems(markdown: droppedRow, definitions: definitions)
    #expect(!droppedRowProblems.isEmpty)
    #expect(
        droppedRowProblems.contains { $0.contains("opencode") },
        "the dropped row must be named: \(droppedRowProblems)"
    )
}

@Test func capabilityMatrixAgreementAcceptsExactHomebrewMutationGrammar() throws {
    let definitions = try DetectorRegistry.loadDefault()
    let markdown = try String(contentsOf: capabilityMatrixFileURL, encoding: .utf8)

    let hermes = try derivedDefinition(
        try #require(definitions.first { $0.id == "hermes" }),
        acceptedOperations: [.homebrewFormulaUpdate, .homebrewFormulaUninstall]
    )
    let kiro = try derivedDefinition(
        try #require(definitions.first { $0.id == "kiro-cli" }),
        acceptedOperations: [.homebrewCaskUpdate, .homebrewCaskUninstall]
    )
    let claude = try derivedDefinition(
        try #require(definitions.first { $0.id == "claude" }),
        acceptedOperations: [
            .npmUpdate, .npmUninstall, .homebrewCaskUpdate, .homebrewCaskUninstall,
        ]
    )

    var seededDefinitions = definitions
    seededDefinitions = definitionsReplacing(seededDefinitions, id: "hermes", with: hermes)
    seededDefinitions = definitionsReplacing(seededDefinitions, id: "kiro-cli", with: kiro)
    seededDefinitions = definitionsReplacing(seededDefinitions, id: "claude", with: claude)

    var seeded = markdown
    seeded = try #require(replacingMatrixCell(
        in: seeded, rowID: "hermes", columnIndex: 6, with: exactFormulaMutationYes
    ))
    seeded = try #require(replacingMatrixCell(
        in: seeded, rowID: "hermes", columnIndex: 7, with: exactFormulaMutationYes
    ))
    seeded = try #require(replacingMatrixCell(
        in: seeded, rowID: "kiro-cli", columnIndex: 6, with: exactCaskMutationYes
    ))
    seeded = try #require(replacingMatrixCell(
        in: seeded, rowID: "kiro-cli", columnIndex: 7, with: exactCaskMutationYes
    ))
    let mixedNpmAndCask = "\(exactNpmMutationYes); \(exactCaskMutationYes)"
    seeded = try #require(replacingMatrixCell(
        in: seeded, rowID: "claude", columnIndex: 6, with: mixedNpmAndCask
    ))
    seeded = try #require(replacingMatrixCell(
        in: seeded, rowID: "claude", columnIndex: 7, with: mixedNpmAndCask
    ))

    let problems = matrixProblems(markdown: seeded, definitions: seededDefinitions)
    #expect(
        problems.isEmpty,
        "exact in-memory Homebrew grants must agree in deterministic order: \(problems.joined(separator: "; "))"
    )
    // The positive proof above is in-memory only and never a temporary shipping grant; the real
    // document still has to agree with whatever accepted operations the bundled registry declares.
    #expect(matrixProblems(markdown: markdown, definitions: definitions).isEmpty)
}

@Test func mutationGrammarUsesDeterministicManagerOrder() throws {
    let definition = try DetectorDefinition(
        id: "order-proof",
        displayName: "Order Proof",
        executableName: "order-proof",
        extraSearchRoots: [],
        fixture: nil,
        category: .aiHarness,
        packages: [
            try DeclaredPackage(manager: .npm, name: "@example/order-proof"),
            try DeclaredPackage(manager: .homebrewFormula, name: "order-proof"),
            try DeclaredPackage(manager: .homebrewCask, name: "order-proof"),
            try DeclaredPackage(manager: .uvTool, name: "order-proof"),
        ],
        informationURL: nil,
        uninstallInstructionsURL: nil,
        versionQuery: .standard,
        acceptedOperations: [
            .npmUpdate, .homebrewFormulaUpdate, .homebrewCaskUpdate, .uvToolUpdate,
        ]
    )
    let ordered = [
        exactNpmMutationYes, exactFormulaMutationYes, exactCaskMutationYes,
        exactUvToolMutationYes,
    ].joined(separator: "; ")
    #expect(
        mutationCellProblems(
            ordered, label: "Update", capability: .update, definition: definition
        ).isEmpty
    )
    let reversed = [
        exactUvToolMutationYes, exactCaskMutationYes, exactFormulaMutationYes,
        exactNpmMutationYes,
    ].joined(separator: "; ")
    #expect(
        !mutationCellProblems(
            reversed, label: "Update", capability: .update, definition: definition
        ).isEmpty
    )
    let missingOneManager = [exactNpmMutationYes, exactCaskMutationYes, exactUvToolMutationYes]
        .joined(separator: "; ")
    #expect(
        !mutationCellProblems(
            missingOneManager, label: "Update", capability: .update, definition: definition
        ).isEmpty
    )
    // uvTool is emitted last: a cask segment after it is out of order.
    let uvBeforeCask = [
        exactNpmMutationYes, exactFormulaMutationYes, exactUvToolMutationYes,
        exactCaskMutationYes,
    ].joined(separator: "; ")
    #expect(
        !mutationCellProblems(
            uvBeforeCask, label: "Update", capability: .update, definition: definition
        ).isEmpty
    )
}

@Test func capabilityMatrixAgreementRejectsSeededHomebrewCorruption() throws {
    let definitions = try DetectorRegistry.loadDefault()
    let markdown = try String(contentsOf: capabilityMatrixFileURL, encoding: .utf8)
    #expect(matrixProblems(markdown: markdown, definitions: definitions).isEmpty)

    // Missing formula grant: `opencode` declares formula candidates but is deliberately outside
    // the conditional promotion set, so it remains a no-grant case before and after that lands.
    let missingFormula = try #require(replacingMatrixCell(
        in: markdown, rowID: "opencode", columnIndex: 6, with: exactFormulaMutationYes
    ))
    let missingFormulaProblems = matrixProblems(
        markdown: missingFormula, definitions: definitions
    )
    #expect(
        missingFormulaProblems.count == 1
            && missingFormulaProblems[0].contains("opencode")
            && missingFormulaProblems[0].contains("Update"),
        "a missing formula grant must fail only its own cell: \(missingFormulaProblems)"
    )

    // Missing cask grant: `agy` declares the cask but has no accepted cask operation and is not
    // conditionally approved.
    let missingCask = try #require(replacingMatrixCell(
        in: markdown, rowID: "agy", columnIndex: 6, with: exactCaskMutationYes
    ))
    let missingCaskProblems = matrixProblems(markdown: missingCask, definitions: definitions)
    #expect(
        missingCaskProblems.count == 1
            && missingCaskProblems[0].contains("agy")
            && missingCaskProblems[0].contains("Update"),
        "a missing cask grant must fail only its own cell: \(missingCaskProblems)"
    )

    // Mismatched manager: an in-memory formula grant on a row that declares no package at all.
    // Its real Uninstall cell remains the valid `disabled:` negative, so only Update fails.
    let grok = try derivedDefinition(
        try #require(definitions.first { $0.id == "grok" }),
        acceptedOperations: [.homebrewFormulaUpdate, .homebrewFormulaUninstall]
    )
    let mismatchedDefinitions = definitionsReplacing(
        definitions, id: "grok", with: grok
    )
    let mismatched = try #require(replacingMatrixCell(
        in: markdown, rowID: "grok", columnIndex: 6, with: exactFormulaMutationYes
    ))
    let mismatchedProblems = matrixProblems(
        markdown: mismatched, definitions: mismatchedDefinitions
    )
    #expect(
        mismatchedProblems.count == 1
            && mismatchedProblems[0].contains("grok")
            && mismatchedProblems[0].contains("Update"),
        "an accepted formula grant without a formula declaration must fail only Update: \(mismatchedProblems)"
    )

    // Wrong operation: an Uninstall-only grant cannot advertise Update. Seed the companion
    // Uninstall cell to this derived definition's correct exact answer so only Update fails.
    let hermesUninstallOnly = try derivedDefinition(
        try #require(definitions.first { $0.id == "hermes" }),
        acceptedOperations: [.homebrewFormulaUninstall]
    )
    let wrongUpdateDefinitions = definitionsReplacing(
        definitions, id: "hermes", with: hermesUninstallOnly
    )
    var wrongUpdate = markdown
    wrongUpdate = try #require(replacingMatrixCell(
        in: wrongUpdate, rowID: "hermes", columnIndex: 7, with: exactFormulaMutationYes
    ))
    wrongUpdate = try #require(replacingMatrixCell(
        in: wrongUpdate, rowID: "hermes", columnIndex: 6, with: exactFormulaMutationYes
    ))
    let wrongUpdateProblems = matrixProblems(
        markdown: wrongUpdate, definitions: wrongUpdateDefinitions
    )
    #expect(
        wrongUpdateProblems.count == 1
            && wrongUpdateProblems[0].contains("hermes")
            && wrongUpdateProblems[0].contains("Update"),
        "an Uninstall-only grant must fail only Update: \(wrongUpdateProblems)"
    )

    // The converse: an Update-only grant cannot advertise Uninstall.
    let hermesUpdateOnly = try derivedDefinition(
        try #require(definitions.first { $0.id == "hermes" }),
        acceptedOperations: [.homebrewFormulaUpdate]
    )
    let wrongUninstallDefinitions = definitionsReplacing(
        definitions, id: "hermes", with: hermesUpdateOnly
    )
    var wrongUninstall = markdown
    wrongUninstall = try #require(replacingMatrixCell(
        in: wrongUninstall, rowID: "hermes", columnIndex: 6, with: exactFormulaMutationYes
    ))
    wrongUninstall = try #require(replacingMatrixCell(
        in: wrongUninstall, rowID: "hermes", columnIndex: 7, with: exactFormulaMutationYes
    ))
    let wrongUninstallProblems = matrixProblems(
        markdown: wrongUninstall, definitions: wrongUninstallDefinitions
    )
    #expect(
        wrongUninstallProblems.count == 1
            && wrongUninstallProblems[0].contains("hermes")
            && wrongUninstallProblems[0].contains("Uninstall"),
        "an Update-only grant must fail only Uninstall: \(wrongUninstallProblems)"
    )

    // Imprecise affirmative strings: the full exact scope text is required. The companion
    // Uninstall cell is the derived definition's correct answer.
    let hermesFullGrant = try derivedDefinition(
        try #require(definitions.first { $0.id == "hermes" }),
        acceptedOperations: [.homebrewFormulaUpdate, .homebrewFormulaUninstall]
    )
    let fullGrantDefinitions = definitionsReplacing(
        definitions, id: "hermes", with: hermesFullGrant
    )
    var imprecise = markdown
    imprecise = try #require(replacingMatrixCell(
        in: imprecise, rowID: "hermes", columnIndex: 7, with: exactFormulaMutationYes
    ))
    imprecise = try #require(replacingMatrixCell(
        in: imprecise, rowID: "hermes", columnIndex: 6, with: "yes: homebrewFormula"
    ))
    let impreciseProblems = matrixProblems(
        markdown: imprecise, definitions: fullGrantDefinitions
    )
    #expect(
        impreciseProblems.count == 1
            && impreciseProblems[0].contains("hermes")
            && impreciseProblems[0].contains("Update"),
        "an imprecise formula yes must fail only Update: \(impreciseProblems)"
    )

    // One manager's exact `yes` cannot stand in for another manager's grant.
    var wrongManagerYes = markdown
    wrongManagerYes = try #require(replacingMatrixCell(
        in: wrongManagerYes, rowID: "hermes", columnIndex: 7, with: exactFormulaMutationYes
    ))
    wrongManagerYes = try #require(replacingMatrixCell(
        in: wrongManagerYes, rowID: "hermes", columnIndex: 6, with: exactNpmMutationYes
    ))
    let wrongManagerYesProblems = matrixProblems(
        markdown: wrongManagerYes, definitions: fullGrantDefinitions
    )
    #expect(
        wrongManagerYesProblems.count == 1
            && wrongManagerYesProblems[0].contains("hermes")
            && wrongManagerYesProblems[0].contains("Update"),
        "an npm yes cannot advertise a formula-only grant: \(wrongManagerYesProblems)"
    )

    // Empty negative reasons are not accepted, whether an affirmative grant exists or not.
    var emptyInformational = markdown
    emptyInformational = try #require(replacingMatrixCell(
        in: emptyInformational, rowID: "hermes", columnIndex: 7, with: exactFormulaMutationYes
    ))
    emptyInformational = try #require(replacingMatrixCell(
        in: emptyInformational, rowID: "hermes", columnIndex: 6, with: "informational:"
    ))
    let emptyInformationalProblems = matrixProblems(
        markdown: emptyInformational, definitions: fullGrantDefinitions
    )
    #expect(
        emptyInformationalProblems.count == 1
            && emptyInformationalProblems[0].contains("hermes")
            && emptyInformationalProblems[0].contains("Update"),
        "an empty informational reason must fail only Update: \(emptyInformationalProblems)"
    )

    let emptyDisabled = try #require(replacingMatrixCell(
        in: markdown, rowID: "opencode", columnIndex: 7, with: "disabled:"
    ))
    let emptyDisabledProblems = matrixProblems(
        markdown: emptyDisabled, definitions: definitions
    )
    #expect(
        emptyDisabledProblems.count == 1
            && emptyDisabledProblems[0].contains("opencode")
            && emptyDisabledProblems[0].contains("Uninstall"),
        "an empty disabled reason must fail only Uninstall: \(emptyDisabledProblems)"
    )
}

@Test func capabilityMatrixRejectsSeededPythonLatestCheckCorruption() throws {
    let definitions = try DetectorRegistry.loadDefault()
    let markdown = try String(contentsOf: capabilityMatrixFileURL, encoding: .utf8)
    #expect(matrixProblems(markdown: markdown, definitions: definitions).isEmpty)
    #expect(
        definitions.first { $0.id == "aider" }?.packages.contains { $0.manager == .uvTool } == true
            && definitions.first { $0.id == "hermes" }?.packages.contains { $0.manager == .pip } == true,
        "the bundled catalogue must declare the Python candidates this test seeds against"
    )

    // Malformed: a bare uvTool segment drops the required provenance condition.
    let malformed = try #require(replacingMatrixCell(
        in: markdown, rowID: "aider", columnIndex: 5,
        with: "yes: homebrewFormula; yes: uvTool"
    ))
    let malformedProblems = matrixProblems(markdown: malformed, definitions: definitions)
    #expect(
        malformedProblems.count == 1
            && malformedProblems[0].contains("aider")
            && malformedProblems[0].contains("latest-check"),
        "a malformed Python latest-check segment must fail only its own cell: \(malformedProblems)"
    )

    // Missing: a Python-declared row cannot omit the appended segments.
    let missing = try #require(replacingMatrixCell(
        in: markdown, rowID: "hermes", columnIndex: 5, with: "yes: homebrewFormula"
    ))
    let missingProblems = matrixProblems(markdown: missing, definitions: definitions)
    #expect(
        missingProblems.count == 1
            && missingProblems[0].contains("hermes")
            && missingProblems[0].contains("uvTool"),
        "a missing Python latest-check segment must fail only its own cell: \(missingProblems)"
    )

    // Out of order: pip before uvTool is not the fixed order.
    let outOfOrder = try #require(replacingMatrixCell(
        in: markdown, rowID: "aider", columnIndex: 5,
        with: "yes: homebrewFormula; \(exactPipLatestYes); \(exactUvToolLatestYes)"
    ))
    let outOfOrderProblems = matrixProblems(markdown: outOfOrder, definitions: definitions)
    #expect(
        outOfOrderProblems.count == 1
            && outOfOrderProblems[0].contains("aider")
            && outOfOrderProblems[0].contains("latest-check"),
        "an out-of-order Python latest-check must fail only its own cell: \(outOfOrderProblems)"
    )

    // Undeclared: goose declares only a formula, so no Python segment is permitted.
    let undeclared = try #require(replacingMatrixCell(
        in: markdown, rowID: "goose", columnIndex: 5,
        with: "yes: homebrewFormula; \(exactUvToolLatestYes)"
    ))
    let undeclaredProblems = matrixProblems(markdown: undeclared, definitions: definitions)
    #expect(
        undeclaredProblems.contains {
            $0.contains("goose") && $0.contains("yes: uvTool") && $0.contains("without a declared uvTool candidate")
        },
        "an undeclared uvTool latest-check claim must be named: \(undeclaredProblems)"
    )

    // No package identity in a capability cell, even for a declared candidate.
    let identityCell = try #require(replacingMatrixCell(
        in: markdown, rowID: "aider", columnIndex: 5,
        with: "yes: homebrewFormula; yes: uvTool:aider-chat"
    ))
    let identityProblems = matrixProblems(markdown: identityCell, definitions: definitions)
    #expect(
        identityProblems.contains { $0.contains("aider") && $0.contains("never a package identity") },
        "a package identity in a capability cell must be named: \(identityProblems)"
    )
}

@Test func capabilityMatrixRejectsPipMutationClaims() throws {
    let definitions = try DetectorRegistry.loadDefault()
    let markdown = try String(contentsOf: capabilityMatrixFileURL, encoding: .utf8)
    #expect(matrixProblems(markdown: markdown, definitions: definitions).isEmpty)

    // aider declares uvTool/pip candidates and (M14-H) carries both Homebrew and uv grants, so a
    // pip claim cannot be explained away as a missing declaration or a missing uv grant: it must
    // fail because `AcceptedOperation` has no pip case at all.
    for claim in ["yes: pip (read-only diagnosis only)", "yes: pip"] {
        let seeded = try #require(replacingMatrixCell(
            in: markdown, rowID: "aider", columnIndex: 6,
            with: "\(exactFormulaMutationYes); \(exactUvToolMutationYes); \(claim)"
        ))
        let problems = matrixProblems(markdown: seeded, definitions: definitions)
        #expect(
            problems.contains { $0.contains("aider") && $0.contains("no pip accepted operation") },
            "a pip Update claim '\(claim)' must be rejected: \(problems)"
        )
        let uninstallSeeded = try #require(replacingMatrixCell(
            in: markdown, rowID: "aider", columnIndex: 7,
            with: "\(exactFormulaMutationYes); \(exactUvToolMutationYes); \(claim)"
        ))
        let uninstallProblems = matrixProblems(
            markdown: uninstallSeeded, definitions: definitions
        )
        #expect(
            uninstallProblems.contains {
                $0.contains("aider") && $0.contains("no pip accepted operation")
            },
            "a pip Uninstall claim '\(claim)' must be rejected: \(uninstallProblems)"
        )
    }

    // The pip declaration is never a `yes` mutation even when the row is otherwise correct.
    var pipOnly = markdown
    pipOnly = try #require(replacingMatrixCell(
        in: pipOnly, rowID: "hermes", columnIndex: 7,
        with: "\(exactFormulaMutationYes); \(exactUvToolMutationYes)"
    ))
    pipOnly = try #require(replacingMatrixCell(
        in: pipOnly, rowID: "hermes", columnIndex: 6, with: exactPipLatestYes
    ))
    let pipOnlyProblems = matrixProblems(markdown: pipOnly, definitions: definitions)
    #expect(
        pipOnlyProblems.contains { $0.contains("hermes") && $0.contains("Update") },
        "a pip latest-check segment must never satisfy an Update cell: \(pipOnlyProblems)"
    )
}

@Test func capabilityMatrixRequiresAGrantNotJustADeclarationForUvMutation() throws {
    let definitions = try DetectorRegistry.loadDefault()
    let markdown = try String(contentsOf: capabilityMatrixFileURL, encoding: .utf8)
    #expect(matrixProblems(markdown: markdown, definitions: definitions).isEmpty)

    // A `.uvTool` declaration alone is never authority. Strip the grants from aider in memory while
    // keeping its declarations, and the same cell the shipped document uses must fail.
    let aider = try #require(definitions.first { $0.id == "aider" })
    let declaredOnly = try derivedDefinition(
        aider, acceptedOperations: [.homebrewFormulaUpdate, .homebrewFormulaUninstall]
    )
    let withoutGrant = definitionsReplacing(definitions, id: "aider", with: declaredOnly)
    let problems = matrixProblems(markdown: markdown, definitions: withoutGrant)
    for label in ["Update", "Uninstall"] {
        #expect(
            problems.contains { $0.contains("aider") && $0.contains(label) },
            "a uvTool declaration without a grant must not agree for \(label): \(problems)"
        )
    }

    // Conversely, the exact accepted cell with the real grant agrees in memory, so the positive
    // branch is exercised and not just the refusal.
    let granted = try derivedDefinition(
        aider,
        acceptedOperations: [
            .homebrewFormulaUpdate, .homebrewFormulaUninstall,
            .uvToolUpdate, .uvToolUninstall,
        ]
    )
    let withGrant = definitionsReplacing(definitions, id: "aider", with: granted)
    #expect(matrixProblems(markdown: markdown, definitions: withGrant).isEmpty)

    // An entry that declares no uvTool candidate can never advertise the uv segment, whatever its
    // accepted operations say. Give goose the two uv grants in memory and seed the uv cell: the
    // grant alone must not agree, because there is no declared `.uvTool` candidate to prove.
    let goose = try #require(definitions.first { $0.id == "goose" })
    let gooseWithUvGrant = try derivedDefinition(
        goose,
        acceptedOperations: [
            .homebrewFormulaUpdate, .homebrewFormulaUninstall,
            .uvToolUpdate, .uvToolUninstall,
        ]
    )
    let seededGoose = definitionsReplacing(definitions, id: "goose", with: gooseWithUvGrant)
    #expect(
        matrixProblems(markdown: markdown, definitions: seededGoose).isEmpty,
        "a uvTool grant without a declared candidate must not be advertised, so the doc still agrees"
    )
    let gooseUvCell = "\(exactFormulaMutationYes); \(exactUvToolMutationYes)"
    let gooseClaim = try #require(replacingMatrixCell(
        in: markdown, rowID: "goose", columnIndex: 6, with: gooseUvCell
    ))
    let gooseProblems = matrixProblems(markdown: gooseClaim, definitions: seededGoose)
    #expect(
        gooseProblems.contains { $0.contains("goose") && $0.contains("Update") },
        "a uvTool grant without a declared candidate must not agree: \(gooseProblems)"
    )
}

@Test func capabilityMatrixRequiresDeclaredPythonCandidates() throws {
    let definitions = try DetectorRegistry.loadDefault()
    let markdown = try String(contentsOf: capabilityMatrixFileURL, encoding: .utf8)

    // Dropping the uvTool identity from the declared-packages cell must fail against the registry.
    let droppedUv = try #require(replacingMatrixCell(
        in: markdown, rowID: "aider", columnIndex: 4,
        with: "homebrewFormula:aider; pip:aider-chat"
    ))
    let droppedUvProblems = matrixProblems(markdown: droppedUv, definitions: definitions)
    #expect(
        droppedUvProblems.count == 1
            && droppedUvProblems[0].contains("aider")
            && droppedUvProblems[0].contains("declared packages"),
        "a dropped Python declaration must fail only its own cell: \(droppedUvProblems)"
    )

    // An injected Python declaration with no matrix segment must fail, so the parity is
    // bidirectional and not just a parse of whatever the document happens to say.
    let goose = try #require(definitions.first { $0.id == "goose" })
    let withPython = try derivedDefinition(
        goose,
        acceptedOperations: goose.acceptedOperations,
        packages: goose.packages + [
            try DeclaredPackage(manager: .uvTool, name: "block-goose-cli"),
            try DeclaredPackage(manager: .pip, name: "block-goose-cli"),
        ]
    )
    let seededDefinitions = definitionsReplacing(definitions, id: "goose", with: withPython)
    let problems = matrixProblems(markdown: markdown, definitions: seededDefinitions)
    #expect(
        problems.contains { $0.contains("goose") && $0.contains("uvTool") },
        "an undeclared matrix Python segment must be named: \(problems)"
    )
}

@Test func latestCheckGrammarKeepsTheFixedPythonOrder() throws {
    let definition = try DetectorDefinition(
        id: "python-order-proof",
        displayName: "Python Order Proof",
        executableName: "python-order-proof",
        extraSearchRoots: [],
        fixture: nil,
        category: .aiHarness,
        packages: [
            try DeclaredPackage(manager: .npm, name: "@example/python-order-proof"),
            try DeclaredPackage(manager: .homebrewFormula, name: "python-order-proof"),
            try DeclaredPackage(manager: .homebrewCask, name: "python-order-proof"),
            try DeclaredPackage(manager: .uvTool, name: "python-order-proof"),
            try DeclaredPackage(manager: .pip, name: "python-order-proof"),
        ],
        informationURL: nil,
        uninstallInstructionsURL: nil,
        versionQuery: .standard
    )
    let ordered = [
        "yes: npm", "yes: homebrewFormula", "yes: homebrewCask",
        exactUvToolLatestYes, exactPipLatestYes,
    ].joined(separator: "; ")
    #expect(latestCheckProblems(ordered, definition: definition).isEmpty)

    let reversedPython = [
        "yes: npm", "yes: homebrewFormula", "yes: homebrewCask",
        exactPipLatestYes, exactUvToolLatestYes,
    ].joined(separator: "; ")
    #expect(!latestCheckProblems(reversedPython, definition: definition).isEmpty)

    // Python after a cask is the only allowed position: npm must stay first.
    let pythonFirst = [
        exactUvToolLatestYes, exactPipLatestYes, "yes: npm", "yes: homebrewFormula",
        "yes: homebrewCask",
    ].joined(separator: "; ")
    #expect(!latestCheckProblems(pythonFirst, definition: definition).isEmpty)

    // A definition with only Python declarations still gets the ordered Python segments.
    let pythonOnly = try DetectorDefinition(
        id: "python-only-proof",
        displayName: "Python Only Proof",
        executableName: "python-only-proof",
        extraSearchRoots: [],
        fixture: nil,
        category: .aiHarness,
        packages: [
            try DeclaredPackage(manager: .uvTool, name: "python-only-proof"),
            try DeclaredPackage(manager: .pip, name: "python-only-proof"),
        ],
        informationURL: nil,
        uninstallInstructionsURL: nil,
        versionQuery: .standard
    )
    let pythonOnlyCell = [exactUvToolLatestYes, exactPipLatestYes].joined(separator: "; ")
    #expect(latestCheckProblems(pythonOnlyCell, definition: pythonOnly).isEmpty)
    #expect(!latestCheckProblems(exactPipLatestYes, definition: pythonOnly).isEmpty)
}

// MARK: - Data-only contribution proof

@Test func dataOnlyContributionLoadsExtraToolWithoutProductionChange() throws {
    let productionDefinitions = try DetectorRegistry.loadDefault()
    let productionIDs = productionDefinitions.map(\.id)
    let frozenCatalogue = [
        "codex", "opencode", "grok", "claude", "gemini", "cline",
        "hermes", "aider", "goose", "kiro-cli", "omp", "agy",
        "dsh", "qodercli",
    ]
    #expect(productionIDs == frozenCatalogue)
    #expect(!productionIDs.contains("contrib-proof-tool"))

    // Extend the CURRENT bundled registry payload with one extra definition, as data only.
    let bundledData = try DetectorRegistry.loadDefaultRegistryData()
    guard var registryObject = try JSONSerialization.jsonObject(with: bundledData) as? [String: Any] else {
        Issue.record("bundled registry root is not a JSON object")
        return
    }
    #expect(registryObject["schemaVersion"] as? Int == 2)
    guard var detectors = registryObject["detectors"] as? [[String: Any]] else {
        Issue.record("bundled registry has no detector array")
        return
    }
    let extraDefinition: [String: Any] = [
        "id": "contrib-proof-tool",
        "displayName": "Contribution Proof Tool",
        "executableName": "contrib-proof-tool",
        "extraSearchRoots": [],
        "fixture": [
            "layout": "singleDirectory",
            "expectedSource": "standalone",
        ],
        "category": "aiHarness",
        "packages": [],
        "versionQuery": [
            "arguments": ["--version"],
            "stream": "stdout",
            "line": "first",
        ],
    ]
    detectors.append(extraDefinition)
    registryObject["detectors"] = detectors
    let extendedData = try JSONSerialization.data(withJSONObject: registryObject, options: [.sortedKeys])

    let extendedDefinitions = try DetectorRegistry.validate(data: extendedData)
    #expect(extendedDefinitions.count == productionDefinitions.count + 1)
    #expect(extendedDefinitions.dropLast().map(\.id) == productionIDs)

    let proofDefinition = try #require(extendedDefinitions.last)
    #expect(proofDefinition.id == "contrib-proof-tool")
    #expect(proofDefinition.executableName == "contrib-proof-tool")
    #expect(proofDefinition.category == .aiHarness)
    #expect(
        proofDefinition.fixture
            == DetectorDefinition.Fixture(
                layout: "singleDirectory", expectedSource: "standalone"
            )
    )
    #expect(proofDefinition.packages.isEmpty)
    #expect(proofDefinition.acceptedOperations.isEmpty)
    #expect(proofDefinition.versionQuery == .standard)

    let fixtureRoot = try contributionTempRoot("contrib")
    defer { try? FileManager.default.removeItem(at: fixtureRoot) }
    try makeContributionExecutable(
        script: "exit 0", at: fixtureRoot.appendingPathComponent("contrib-proof-tool")
    )
    let detected = proofDefinition.makeDetector(versionQuery: { _, _, _, _ in nil })
        .detect(in: contributionEnvironment(pathEntries: [fixtureRoot]))
    #expect(detected.state == .installedAndOnPath)
    #expect(detected.source == "standalone")
    #expect(detected.displayName == "Contribution Proof Tool")

    // The production registry still contains exactly the fourteen bundled ids.
    let reloadedIDs = try DetectorRegistry.loadDefault().map(\.id)
    #expect(reloadedIDs == productionIDs)
    #expect(reloadedIDs == frozenCatalogue)
}
