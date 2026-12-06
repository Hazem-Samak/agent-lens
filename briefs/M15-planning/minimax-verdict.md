NO BLOCKERS.

**Round-1 issues are handled, and each is gated on evidence rather than assumption.**

- **Catalogue:** the Goose → `goose-cli` mapping is explicitly rejected on ownership evidence; A must survey all 14 IDs and publish per-ID × per-operation `proved / not proved / unsupported`; E adds rows only for proved distributions and "records zero" otherwise. No presupposed first production row.
- **Replay:** a registry name plus a non-empty v2 receipt is explicitly *not* evidence of install intent (selection, features, profile, target, toolchain, pins, lock policy). Update is guidance-only throughout M15 unless A demonstrates a production replay shape — "regardless of fixture success." D splits `cargoUninstall` from `cargoUpdate`; grants stay empty until H.
- **Source:** source classes (crates.io / other registry / VCS / path / unknown) are enumerated; "logical public ID is not evidence of the transport or the absence of a source replacement"; affirmative provenance precedes *any* cache read or network request, with no public-name fallback.
- **Honest stop:** present, costed, three choices, no automatic scope expansion, and a test-only adapter or zero production actions explicitly cannot be reported as the user-facing checkpoint. Phase D, E, H grant per ID × operation only, so no implicit inheritance.

**Nonblocking notes**

1. A's "real registry-backed installs" of the fixture should be bound to the same containment G uses — disposable **install root, CARGO_HOME, HOME and toolchain config** — not just `--root`. Otherwise A's experiments write into the developer's real `~/.cargo` registry cache and bin dir, i.e. the very state the product later measures.
2. A must settle whether `cargo uninstall` for a registry-installed crate can enumerate its binaries offline (index access or a seeded index). If the bin set cannot be bound without network, both the "no-network uninstall" posture and the "complete unique set of live binaries" proof are unprovable, and Uninstall should be reported not-proved rather than assumed shippable.
3. Specify that divergent independent repeats in A resolve to *not proved* (no adjudication by fiat), with signed per-ID/operation verdicts and evidence pointers.
4. Make the A branch structural: today the stop rule is prose while the dependency table lists A's dependency as only "Owner start." State that A's exit is either ≥1 proved (ID × operation) or the documented stop, with B–H blocked until then.
5. Clarify the ownership-vs-targeting boundary for the `bin/cargo → rustup` proxy: resolving the effective toolchain may require invoking the proxy. If so, classify that as a gated, non-installing, no-download *targeting* operation, explicitly not as ownership proof.
6. When moving the negative registry test off the `cargo` token, keep an explicit assertion that Cargo is not a bundled manager at base, and add a guard that Core mutation operations are unreachable from the CLI surface (D-022) — "no CLI mutation surface" currently appears only in Phase F.

Scope note: this is a review of the plan text as supplied; I did not open the repo, so the plan's references to `DetectorMetadata.swift`, `InstallationOwnershipVerifier.swift`, `OperationExecutionGate.shared`, `VersionComparison`, `.cargo` schema 2, D-014/D-021/D-022, and the current negative registry test are taken on trust and were not independently confirmed.