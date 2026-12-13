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

**A accepted locally at `e7b8cab3cfe966fe056c86a7eaa845e9039c0cb6`.** The staged source, builder and test matched the independent hashes and the final implementer report. The temporary agent definition and an untracked Python bytecode cache were excluded. The worker briefly used a shared temporary path pointer contrary to the brief. Its creation and contents were verified before removal. No test relies on that file.

## B — Rejected first candidate

Service `a0e013ae21962fcd5e1c1c14ae31fde02a78db744df7b851fcc73553fc05fc3b`, tests `72c89f1cdac1bdf8bb30f7e084d6c782f3fe285d6f3b122cef6d016ba1f2142e` over A. The independent export first failed at TestingMacros before any test. The documented plugin-path rerun reported 27 passing tests. Both import guards (51 and 10 files) and 21 fixtures passed. One different-volume case returned early. A separate read-only probe with a different device and writes denied returned the same-volume refusal.

A separate process linked against the built Core and AppSupport objects exercised disposable files. The witness survived a fresh process, refused an identical replacement and permitted removal after moving the app and losing the old PATH entry. An existing command in a later PATH entry with a trailing slash was shadowed. An alias to Contents allowed a link inside Resources. A missing AgentLens support directory blocked first install. Redirecting the support directory through a symlink, loosening permissions and changing the receipt to point at its own witness all allowed removal. The last case reported success while leaving the original public link. Denying receipt creation and public unlink left a public link without a witness or receipt despite a refusal claiming nothing was linked. These failures block acceptance.

### B revision 1 — Rejected

Service `0e42b007401f0edf980a1fe9d421616e9082fb79f18c13b24ea8586ceb4c06ae` and tests `8e9a0058a01945c44b81902e10742b6c0a04157768f8310a50eb3f391be0a773`. Independent focused serial run 41/41 without the plugin flag. Both guards and 21 fixtures passed. Prior collision, alias, first-install, tampered proof and rollback probes now gave the expected outcomes. A real relocated CLI installed through the compiled service reported 14 tools through a disposable login shell with build access denied and was removed by a new process. The fixture lacked locale during zsh startup, so this verifies lookup and exit, not clean shell output.

Further disposable controls exposed a second PATH-visible command when an absent witness directory was on PATH, writes inside an app below 67 nested directories, eligibility despite failed X_OK, incorrect off-PATH status for a trailing slash, unsafe support aliases and traversal. Using the supplied boundary hooks I moved the directory or the target just before publication and observed reported success at the wrong location or a dangling new link. A regular file substituted for the receipt during removal was deleted. No personal path was used for these mutations.

### B revision 2 — Rejected

Service `9a57f1da287ae573595f3d10c9ffcf681efeaa93629b6a42bc14d824a84aeb1d` and tests `0fc27efbebbf1177ec6fb5ad48da663c8f8511971661b5bda8462ac3f503c1a5`. On a clean export over A the compiler failed before testing with missing TestingMacros. The documented plugin-path rerun passed 51/51 focused tests. Both guards (51 and 10 files), 21 fixtures and 39 accessor checks passed. Independent probes confirmed the ordinary absent-path cases, deep app ancestry, owner execute denial, moved target, moved destination and receipt substitution were corrected. A stray temporary pointer created by the worker outside its scratch directory was verified and removed.

A second process exposed two PATH commands after one install when the private witness directory was already empty and on PATH. This also occurred through a symlink to that directory, a dangling alias to its future location, a trailing dot or a path containing an existing directory followed by `..`. A user symlink above the selected directory still allowed installation. Redirecting the parent of Application Support allowed installation and removal. The service reported off PATH through an equivalent final symlink, case alias or trailing dot. At the publication hook, moving CLILink aside left a public link with its proof missing from the expected location. Making the destination world-writable there still published the link. Both reported success.

### B revision 3 — Rejected

Service `caff2575c74a299df819f62dd7ca540231ab812cb91e17cac418b166a9120884`, tests `eec71b2cc31648a4a31879f24486a1a34d877a528d991f5aa86ad9f9bc62f82f`. Independent serial run passed 56/56 without plugin flags. Both import guards covered 51 Core and 10 AppSupport files. All 21 guard fixtures and 39 accessor tests passed. The previous overlap, ancestor, identity and publication failures were corrected. The independent service driver installed the relocated A CLI. The native Overview and login-shell offline scan agreed on 14 known, 1 installed, standalone Codex 9.9.9 at the same path, 0 off PATH and 0 conflicts. Direct and linked stdout matched exactly with empty stderr. A fresh process removed the link. Fixture startup files were unchanged.

Two remaining cases failed independently. On the case-insensitive fixture volume an existing bin spelled BIN in PATH was previewed but installation falsely reported replacement. A dangling symlink with a control character in its own filename pointing at the future witness directory was skipped. The service created that PATH directory before refusing on reinspection. Neither case published a public link.

### B revision 4 — Accepted service

The clean export over A contained service `20880a4e4f371f76f4d1cd65ac39bf72ae7f105fff46159dd7ff1e1316b4ff62` and tests `1b2b5e5adf27e8333bbfbec4ce16e309f03e88aa69ad5c3c4a806c250d92078b`. The first focused serial run failed before testing with missing TestingMacros. The [plugin-path rerun](../docs/CONTRIBUTING.md#local-gates) passed all 59 tests without skips or warnings in the B files. Import guards covered 51 Core and 10 AppSupport files. The 21 guard fixtures and 39 accessor cases passed.

Separate processes using the built service installed, re-inspected and removed the link with the correct physical spelling through an uppercase PATH variant. A dangling alias containing U+0007 was refused before creating the witness directory. I repeated the earlier independent controls for existing files and links, PATH variants and private storage, changed targets and directories, writable or redirected proof, replacement with the same link text or a file, failed writes and removal after moving the app. The mutation hooks refused publication after directory movement, target movement, proof movement or a mode change to 0777. A replacement receipt survived removal. No prior failure reproduced.

A relocated A app ran in a disposable home under a unique fixture identifier with repository and build access denied. The B driver installed the actual packaged CLI. Direct and linked login-shell offline scans had identical stdout and empty stderr. Both agreed with native Overview and the selected entry on 14 known tools, one installed standalone Codex 9.9.9, the winning path, no off-PATH installations and no conflicts. Another process removed the owned link. The bundled CLI and both fixture startup files were intact. This exercised the service independently of Settings.

**Limits.** The fixture volume was case-insensitive. The different-device test compared against /dev without performing cross-volume writes. Ownership requires a private same-volume hard-link witness. Advisory locking and final revalidation cannot make multiple filesystem calls atomic against unrelated writers. A refused attempt can leave empty private directories and a lock. A crash can leave incomplete proof, which prevents automatic repair. Phase C owns native actions and D owns the combined full suite.

**B accepted locally at `7204cbf3c2eb18e9cadad5f289570d3c368900fe`.** The staged and committed service and test matched the tested export.

## C — First native candidate, corrections required

Exported the five files over `7204cbf3c2eb18e9cadad5f289570d3c368900fe` and verified the B files were unchanged. SHA-256 prefixes were b2327f6c1d11 (section model), 8a1cef0552c9 (section view), 040d5af6fc38 (Settings), f1627a41f510 (inventory model) and a6a20e87009d (tests). Both guards passed (51 Core, 11 AppSupport), as did 21 guard fixtures, 39 accessor tests and 18 packaging tests. Relocated CLI missing resources still gave exit 1 with and without build access. The first Swift run failed at TestingMacros before testing. The plugin-path rerun reported one failure in 162 tests. Two B messages tripped the existing source guard for use of the shell command which. Both matches were prose. My B-only test filter had missed this AppSupport regression.

I used native Accessibility on copies of the real debug bundle with a unique disposable identifier, sandboxed away from checkout/build reads and writes under /Users. Each had an isolated home, cache, zsh startup files and fixture-only PATH. Opening Settings created no proof or link. The full link and target appeared. After the install button the link and witness shared an inode. Before and after installation the direct and linked offline inventories matched byte for byte, with empty stderr. Overview and the detail pane agreed on the counts and winning Codex entry. Restart preserved ownership. The Remove button removed the public link, receipt and witness. Moving the app left a dangling link, then the moved copy removed it and separately installed and removed a fresh link. Rescan tracked two different fixture PATHs and permitted removal off PATH. The bundled binary and fixture startup files stayed intact.

A file, identical link, dangling link and directory all blocked installation. Late creation after preview was refused, and replacing an installed link with a file or same-target link preserved the replacement. A read-only directory offered no install until refreshed after permission restoration. Missing CLI gave recovery guidance. The example still advertised the bare command during a collision and replacement guidance lost the path. Review also found dropped action warnings, conflicting failure descriptions, a redundant generation check, and a nondeterministic duplicate-press test. See the revision brief.

### C revision 1 — Corrections still required

Section model 6bf48d4d7529, section view 250c35166301, Settings 040d5af6fc38, inventory model baaa8a300196, tests 68ee66808cd7, service d0b1821ec83e. The service diff changed only message text. The first serial run passed 167 tests including session wiring, without plugin flags. Both import guards, 21 fixtures, 39 accessor cases and 18 packaging tests passed. The relocated native journey passed the prior cases. A degraded capture and missing proof offered no link mutation. Replacement refusals now name the path, and the bare command was absent for every initial collision.

Three additional native controls contradicted the proposed behavior. After replacing an installed link with a new same-target link, Check Link Status showed both Recorded link replaced and Link installed at the same path. While the service lock was held, Accessibility exposed Applying the change alongside enabled Rescan and Check Updates buttons. After a new earlier executable appeared on PATH and Rescan finished, the login shell's command -v selected that fixture while Settings promised the installed target. The fixture was never executed. A second copy at another location also claimed that the first copy's link belonged to itself.

### C revision 2 — Native acceptance

The initial focused serial command stopped before tests at TestingMacros. The documented plugin-path rerun passed 170 tests with 170 individual passing test events, including 59 service and 25 section tests. The summary itself also starts with a check mark and is not an additional test. Both import checks (51 Core and 11 AppSupport files), 21 guard fixtures, 39 accessor tests and 18 packaging tests passed. The existing login-shell source guard passed unmodified.

| Exported path | SHA-256 |
|---|---|
| Sources/AgentLensAppSupport/CLILinkSettings.swift | `e618ef848d92f542165a67f28dd0b2a95e19444a12378bb21e0db0c4a0e871d7` |
| Tests/AgentLensAppSupportTests/CLILinkSettingsTests.swift | `89601026efd7a8f2e66562eb5ce45a5389818bfff8fcdbbb6594aee445f88e00` |
| Sources/AgentLensApp/CLILinkSettingsView.swift | `56eccf717207431a0d91eda56acca166c12f08915b2f2c7847c213fceb34b216` |
| Sources/AgentLensApp/SettingsView.swift | `040d5af6fc389604e6844257cca4697d691cef64a4216a9578f82c3f54023aaf` |
| Sources/AgentLensAppSupport/InventoryViewModel.swift | `f99a9159e40756804bf775db63f5e3ec75d63c8b8bc371f4556147061d395121` |
| Sources/AgentLensAppSupport/CLILinkService.swift | `d0b1821ec83eb232e7ced13fdf7d856a7daf33edca62463d448e1bb8290710ac` |
| Sources/AgentLensApp/MainWindow.swift | `dcfded53d2d7b724e72d6da36356d13280006d99a9955ef12e975d5262dfc231` |

I repeated the native matrix on the exported debug app. The locked install displayed Applying the change and disabled Rescan, Check Updates and Refresh Updates. The earlier executable won the disposable shell's command lookup. Accessibility placed the command -v check before the example and explicitly conditioned its use on the shown link path. A separate app copy now described the recorded target without claiming it belonged to that copy. Check Link Status withdrew the old success after an identical replacement and displayed the correct path. No example appeared during initial collisions or with missing proof.

The working app and linked command agreed on 14 known tools with one standalone Codex 9.9.9 and the same winner. Restart, owned removal, app movement, explicit reinstall, file and link replacements, initial and late collisions, missing product, unavailable directory, explicit refresh, degraded startup, PATH change via Rescan and off-PATH removal passed. Checks ran in isolated, relocated copies and used native Accessibility, not a simulator. The section tests exercise preserved removal and warning presentation. A real disk flush failure was not forced. A quit during the short filesystem change is not joined by the existing window termination gate. As with a crash, interrupted proof may require manual review. Wait for the result before quitting.

**C accepted locally at `82b0b49578c93bfc14ed5708aaae6f48a3648238`.** All seven files matched the tested hashes above.

## D — Combined acceptance

I exported the committed product at `82b0b49578c93bfc14ed5708aaae6f48a3648238` with `git archive`. The following checks used that export on an arm64 Mac with Apple Swift 6.4.2. The Swift suite used a fresh build tree, a disposable HOME, ZDOTDIR, caches and TMPDIR, neither Agent Lens test override, and the [corrected cache isolation](#baseline-isolation-correction). The parent and minimal child resolved the same denied cache location. The account cache was empty after testing.

| Independent check | Result |
|---|---|
| `swift test --scratch-path <fresh> --no-parallel` | 875 Core and 311 AppSupport, 1,186 individual passing events, zero failures or skips. The clean run needed no plugin flag. |
| `scripts/check-core-ui-imports.py` with each source root | 51 Core and 11 AppSupport files clean |
| `Tests/Packaging/test_core_ui_imports.py` | 21 passed |
| `Tests/Packaging/test_build_dev_app_accessor.py` | 39 passed |
| Separate debug and optimized builds with `scripts/build-dev-app.py` followed by `Tests/Packaging/test_dev_app_bundle.py` | 18 passed in each configuration |
| Debug packaged CLI SHA-256 | `6f6b98e52a361b3b1064046e753369f1b9c536472740c250d62a384462548421` |
| Optimized packaged CLI SHA-256 | `f9fa2d69ecb1fc4b7f5f28c0d7bcc79ed2d6a36dde1927ab8c9436216402b579` |

I repeated the relocated debug checks in disposable homes with private startup files and fixture paths. The unbundled product and healthy linked copy returned 14 tools. Removing the bundled JSON or bundle gave a diagnostic, empty stdout and exit 1. Neither an accessible build nor either effective debug override rescued a missing bundle. Denying the build tree also produced a clean refusal.

The native Accessibility run repeated the C matrix with the newly built app. I compared the app's inventory and winning path to direct and linked offline output, including after moving the app. The 14 known tools included one installed synthetic Codex 9.9.9, no off-PATH installations and no shadowed tools. Installation required the button. Restart, removal, move, reinstall, missing and unwritable destinations, PATH changes, initial and late collisions, stale removal, missing proof, replaced-link refresh, degraded capture, lock contention and a second copy behaved as recorded above. The native journey used the debug app. The optimized build received the packaging checks only.

No signed or public distribution was produced. The M16 timing miss and menu verification limits remain open. Merge, release, branch deletion and M18 require separate authorization.

### Additional controls

- I also selected SwiftPM's native backend for the three builder invocations through a temporary PATH wrapper. Its generated accessor had a literal fallback into the build tree. All 18 debug packaging tests passed, including the missing-resource checks with build access. This was a local compatibility probe. The toolchain warned that this backend is deprecated.
- With one nonexistent directory and one unwritable directory on the fixture PATH, native Settings showed guidance and created neither the missing directory nor ownership records. After the original app path disappeared, a fresh copy reported the missing target, hid the command example and removed the original proven link only after an explicit press.
- I parsed both workflow jobs and executed the embedded count verifier with the real Swift and packaging logs. The longest run step was 19,556 characters. The verifier accepted the measured counts, a single combined summary and reversed component summaries. It rejected 1,185 combined tests, either component losing one test even with the same overall total, each missing required event, a Swift skip or failure, 17 packaging tests and a packaging skip. The guard fixture minimum remains 21. The two new required events cover same-target replacement and withdrawal of a stale success message.

Hosted CI is a separate delivery check. Use the head SHA and check URLs recorded on the pull request. These local results do not establish hosted success.

The D worker initially wrote a temporary path pointer and a line-length check outside its private root. I declined a recursive cleanup based on that pointer. After checking the two notes' identity and contents, I authorized their individual removal and confirmed both were gone. The private evidence remained available. The workflow at SHA-256 `24df96fd168d1011f7070f0dd1334fb8a1224184c9b39618e66c998014971e8d` passed the independent controls above but still described ten packaging tests in the step label. I requested a label-only correction.

**D accepted locally.** The final workflow SHA-256 is `a41b0e4ebc9c62904bab6a9ce0bfceb53ecf2ac0aed95783ed78a900463553ee`. Restoring the old display label in memory reproduced the previous digest exactly. I compared the parsed jobs and verifier syntax with the committed base and replayed all the independent count controls successfully. The accepted product, tests, package manifest and build scripts remain identical to `82b0b49578c93bfc14ed5708aaae6f48a3648238`.

## Hosted verification — PR #8

The [macOS job](https://github.com/Hazem-Samak/agent-lens/actions/runs/49153793466/job/151206498072) failed on `98f816264dc55da1a0ccb3b61ed457ba40f5e09a` while compiling tests for the isolation gate. At lines 1877 and 1916 of CLILinkServiceTests.swift, the hosted Swift Testing macro expanded a call to the helper `refusal` inside a closure in the initializer of a binding also named `refusal`. The compiler tried to call the local CLILinkInstallRefusal value. Local Swift 6.4.2 had accepted both calls. No isolation test ran and the verifier correctly rejected the missing summary. The full suite and packaging steps did not run in that job.

I verified the corrected test file (SHA-256 `ed6aa974432c8ec06876be02da80c0a13908a0308e7ca088543816d81e27da81`) against that head. Seven lines changed, limited to two local bindings and five uses. Both helper calls, test names and assertions remained intact. Product sources, packaging and CI were unchanged. Both import checks, 21 guard fixtures and 39 accessor tests passed again.

On a fresh export with that file substituted, the first serial Swift run stopped before tests because Command Line Tools could not find TestingMacros. The [invocation-only workaround](../docs/CONTRIBUTING.md) passed all 875 Core and 311 AppSupport tests. There were 1,186 individual passes, including the isolation test and both publication-failure tests, with no failures or skips. The account cache stayed empty. The unchanged workflow verifier accepted the new log and continued to reject missing events and below-minimum results. Hosted Xcode must compile without the local plugin flag.

The next [macOS job](https://github.com/Hazem-Samak/agent-lens/actions/runs/49154733492/job/151209500780) on `a5734f1ed14e3e7e75c452e98744044dae43e516` passed the guard, 21 fixtures, Swift build, one isolation test, 1,186 combined serial tests with zero skips and the app build. Packaging reported three failures among 18 cases. The visible traceback for test 16 showed 14 catalogue entries and no fixture Codex. The login-shell PATH assertion failed. Tests 12, 13 and 16 share that assertion.

I ran each login shell with the old fixture, startup files, disposable environment and sandbox. zsh exported the fixture path exactly. Bash exited 0 without it. The resolver uses the account shell, and the existing Core integration fixture documents Bash on the hosted image. I also found that the required fixture path was inside the runner's home. A successful scan would then trip the separate home-leak assertion.

For a separate negative control I built the real debug app under a new disposable home in `work/_temp/dev-app`. The old packaging suite on this zsh workstation found Codex 9.9.9 but failed tests 12, 13 and 16 because the reported paths contained the parent home. That exposed the second problem even with successful shell capture.

The corrected packaging suite (SHA-256 `a05347da8f878740239934233879e9429f6273425c5858ebd14cc66f6e4e78ea`) writes the same quoted PATH to three disposable startup files, checks exact PATH output from login-interactive Bash and zsh, and places each CLI fixture outside the invoking home. Comparing the syntax trees confirmed that all 202 previous assertion calls remain and two were added. With deliberately incorrect startup files, the new check rejected each shell separately and cleaned up each fixture.

All 18 tests passed in each of four local runs. These covered the same nested-home debug app, a separate-home debug app, the optimized app and the native SwiftPM debug build. The unchanged CI verifier accepted the nested-home result. No Swift code, workflow, builder or detector changes accompanied this test correction.
