# M17 acceptance

Astra is the sole reviewer and runs the independent checks. The [phase plan](../briefs/M17-plan.md) records the implementation boundary. The branch starts at the M16 merge `d467d333c740e6905f4984fc796b088018d80031` with documentation closeout `8571bceec2e52f0471c2b3bf4bee032d47f538a2`. M16's [timing miss and native menu limitation](M16-acceptance.md) remain on record.

## A — Rejected inherited candidate

On Apple Swift 6.4.2, arm64, the inherited builder (SHA-256 `2c4f0f1ed347ce4ea63c21cd1c7af401201805f7b581f27e06de36e95a9d7fbf`) and packaging test (`c7f255c1c65c6f18a435989cd9dfd9b04abf464f8824da2dbe4967cba0cbfef1`) allowed a signal to count as a passing negative test. I rebuilt in a fresh root, copied the app to a path with spaces and used an external symlink, isolated working directory, home and login shell, and offline scans.

| Probe | Inherited result |
|---|---|
| Ordinary Swift product and healthy relocated link | Both exited 0 with 14 entries |
| Missing JSON, direct and linked | Direct exit 1, link SIGTRAP in the Core fallback |
| Missing bundle, direct and linked | Direct exit 1, link SIGTRAP in the generated accessor with build access allowed or denied |
| Missing bundle with either Swift debug resource override set to the accessible products directory | Link exited 0 with 14 entries from outside the app. Direct invocation still exited 1 with the path override. |

The generated Swift Build accessor on this machine has debug overrides and bundle-relative candidates. Other supported accessors can embed a build path. A successful scan alone cannot establish registry provenance.

### Independent test environment

macOS 27.2.1 (26B131), arm64, Apple Swift 6.4.2. A clean archive of `8571bce` failed before test execution with the Command Line Tools missing TestingMacros plugin. The [documented invocation-only workaround](../docs/CONTRIBUTING.md#local-gates) passed the sandbox isolation and absent-marker fallback controls (2/2) with both Agent Lens overrides unset. The baseline import guards covered 51 Core and 9 AppSupport files. Guard fixtures passed 21/21 and accessor tests passed 39/39.

A relocated development bundle under a unique fixture identifier used a disposable home, caches, startup scripts and PATH. A sandbox denied repository and build reads and writes under /Users. Native Accessibility reported 14 known tools, 1 installed, 0 off PATH and 0 conflicts. The selected Codex entry was the synthetic executable at version 9.9.9. Opening Settings still showed the old CLI absence message. This is a baseline only.

### Baseline isolation correction

The CLI integration tests launch children with only HOME, ZDOTDIR and PATH. Setting CFFIXED_USER_HOME on the Swift test parent alone redirected the parent’s sandbox denial to a disposable cache while the child still used the account cache. A repeated baseline scan hit that cache. The worker and reviewer runs placed two metadata files there. All five stored entries referenced only the two M17 temporary fixture trees. After checking file identity, hashes and every entry, I moved both synthetic files to the private test root and verified the cache directory was empty. No personal installation or shell profile was changed.

Three baseline ownership tests also failed ten literal path comparisons when TMPDIR used the physical /private/tmp spelling and the renderer showed /tmp. With TMPDIR pointing to the same disposable directory via /tmp, the comparisons passed. For the Swift integration suite I kept HOME, ZDOTDIR, TMPDIR and build caches disposable, omitted the parent-only Foundation override and verified that parent and child now resolved the same cache denial target. An independent sandbox check denied access. The unchanged baseline passed 8/8 isolation, two-run cache and verification controls, with the account cache still empty. Direct app and packaging probes continue to set the Foundation override in the launched process.

### Revision 1 — Rejected

The three files in the [revision 2 brief](../briefs/M17-plan.md#a-revision-2--keep-the-physical-cli-authoritative) matched my clean exported build. All 16 packaging tests passed. Missing JSON and bundle now exited 1 through an ordinary external link with build access denied or allowed and either debug override. Relative link chains, a foreign app surrounding the link, and a registry symlink escaping the bundle behaved correctly.

Changing CFBundleExecutable to agent-lens let an external link use 14 build entries instead of the two packaged entries and still return 14 with the bundle removed. Denying the build tree then produced SIGTRAP. An uppercase .APP suffix independently reproduced the missing-bundle failures. The new override test used the wrong input forms for this accessor and only exercised direct invocation. Both issues went back for correction.

### Revision 2 — Rejected

The independently built export matched the implementer's hashes. All 18 packaging tests, both import guards (51 Core and 9 AppSupport), 21 guard fixtures and 39 accessor cases passed. Linked invocation now refused the altered primary declaration, uppercase suffix damage and a redirected Info.plist. Direct execution still trusted the changed primary name. Removing the two registry markers and bundle with that primary name returned 14 entries under the products override and SIGTRAP under build denial. The [next brief](../briefs/M17-plan.md#a-revision-3--one-rule-for-the-bundled-product) requires the same rule for both invocations.

### Revision 3 — CLI behavior verified, optimized test correction required

The snapshot (registry 8cc486dedd33, packaging 69aa88cab634, builder 3fede67f92d7) passed 18 debug packaging checks, 46 Core and 10 AppSupport focused Swift tests, both guards, 21 guard fixtures and 39 accessor checks. The worker's final registry 5f75f3d4bc45 differs from that snapshot only in comments. The original, linked and direct damaged cases now give ordinary path-free failures. An independent build-tree read control succeeded outside the sandbox and failed with Operation not permitted inside. The optimized unsigned development build passed 17/18. Test 11 counted a same-named DWARF file as a second CLI. The actual product and bundled executable matched (SHA-256 2095ab256976218941b6167890e3f1d0dcfbc3444d8583fcd5b6aacf73370409).

### Revision 4 — Independent verification

The final Swift source and builder were exported over the clean base before the test-only correction. The packaging test was then copied into that export. Test 11 selects the executable beside the unique built Core resource bundle and verifies the real product is regular, executable and byte-identical to the bundled copy.

| Path | Tested SHA-256 |
|---|---|
| Sources/AgentLensCore/Detection/DetectorRegistry.swift | `5f75f3d4bc458458b96b0354e2fe3b43dc76d416883fc220586a01b1fb65ed1f` |
| scripts/build-dev-app.py | `3fede67f92d77cddf656c80c514f8edd1fbd06d3cff332118e95f0f29a0fa1e0` |
| Tests/Packaging/test_dev_app_bundle.py | `db8ba2991acbfc82d5c4298a20fc79c696a87c71098d203d00f2444b492541f6` |

- `swift test --scratch-path <fresh> --no-parallel` passed 875 Core and 227 AppSupport tests (1,102 total, zero failures or skips) without the plugin workaround on this invocation. The isolation probe reported no override. The account cache remained empty.
- Both independent unsigned development builds passed preflight and CLI smoke. The packaging suite passed 18/18 for debug and 18/18 for optimized builds. Import checks covered 51 Core and 9 AppSupport files, with 21/21 behavioral fixtures and 39/39 accessor tests passing.
- A separate offline probe verified 14 entries for the standalone product, 14 for the relocated app via link and 2 after replacing its registry. Relative chains and a link in a different app followed the physical product. Direct and linked missing JSON, missing bundle and misleading primary metadata with missing markers gave exit 1, including with both effective debug override paths and denied build reads. An uppercase app suffix, escaped JSON, redirected plist, absent metadata and malformed registry no longer allowed substitution or a signal in the exercised cases.
