# M14-E Python catalogue declarations

**Branch** `milestone/m14-python`. **Independent product base** `a9fbd48c1354ce01db8897a0f8c03e4fda76a50a`. The accepted D commit becomes the integration base. Build and review the E patch against C in its own checkout, then apply it after D and verify the exact result on the milestone branch.

## Scope

- Declare `uvTool:aider-chat` and `pip:aider-chat` for `aider`. Add `~/.local/bin` to its extra search roots. Declare `uvTool:hermes-agent` and `pip:hermes-agent` for `hermes` and preserve its search roots. Append Python after the existing formula declarations. Preserve all existing Homebrew grants and catalogue entries. Both Python routes remain informational for operations in E.
- Update the capability matrix and its bidirectional test. Keep existing latest-check order (`npm`, `homebrewFormula`, `homebrewCask`) and append `uvTool`, then `pip`. Each Python segment describes the affirmative verified public-PyPI condition. The Python `pip` segment is conditional vocabulary: supported named pip/pipx layouts currently carry unknown index provenance, so they perform no PyPI request. Describe ordinary implicit uv index evidence, read-only pip guidance, and the Hermes standalone wrapper accurately in the two rows. Preserve Homebrew operation cells. A Python operation claim must fail validation in E. H owns positive uv operation grammar and grants.
- Update both bundled-resource anchors and the affected registry expectations. Assert `goose`, `dsh`, and `agy` declare neither Python manager. Cover malformed, missing, out-of-order and undeclared Python latest-check cells. Adjust CLI tests only for directly affected production catalogue behavior. Keep plain/offline scans free of Python update-stage work.

## Allowed paths

- `Sources/AgentLensCore/Detectors/DefaultDetectors.json`
- `docs/capability-matrix.md`
- `Tests/AgentLensCoreTests/CapabilityMatrixTests.swift`
- `Tests/AgentLensCoreTests/BundledRegistryResourceTests.swift`
- `Tests/AgentLensCoreTests/DetectorRegistryTests.swift`
- `Tests/AgentLensCoreTests/UpdateCLIIntegrationTests.swift` (directly affected expectations only)

`DetectorRegistryTests.swift` overlaps D. E owns catalogue assertions and D owns the accepted-operation error pin. Keep changes localized so both can be applied. Use the R16 clean build and affected suites, including ownership/update regressions and the four named anchors. Report exact base, candidate, commands, results and any missed checks. One local candidate commit in the isolated worktree pins the review. The orchestrator owns milestone integration and push.
