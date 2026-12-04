# M14-H Python milestone closeout

> **Delivery update (2026-12-04).** [PR #5](https://github.com/Hazem-Samak/agent-lens/pull/5) merged
> to `main` on 2026-12-03 at `24e3254`. Hosted CI on that merge passed
> ([run 47121240808](https://github.com/Hazem-Samak/agent-lens/actions/runs/47121240808)). The
> sentence below that merge and release remain separate owner decisions was the brief at dispatch.
> Release remains a separate owner decision. The milestone branch is removed at the close of the
> delivery record.

**Accepted G product and fixture base** `c6f90dbfe4f20444720de6286ced83c3e1e06109`.
**Delivery** One pull request from `milestone/m14-python` to `main`. Merge and
release remain separate owner decisions.

The owner authorized Update and Uninstall individually for uv-managed
Aider and Hermes on 2026-12-02, conditional on passing independent
disposable acceptance. The accepted [G walkthrough](../walkthroughs/M14-python-acceptance.md)
records all four confirmations and their individual terminal results.

## Parallel worktrees

The catalogue and documentation worktree owns the R13-H files other than
`.github/workflows/ci.yml`. The CI worktree owns that one workflow only.
Both use this same branch base. Each has separate scratch paths and produces
one local candidate. The orchestrator integrates both before final
independent review and verification.

- Apply only `uvToolUpdate` and `uvToolUninstall` to the exact shipped
  Aider and Hermes definitions. Preserve their Homebrew grants and
  declarations. Reflect eligibility and limits together in the matrix,
  parity tests, detector tests and packaged resource assertions. Pip
  remains read-only. No unrelated tool gains a grant.
- Update the R13-H decision and living docs. Include the four G receipts,
  verified installation and index requirements, supported interpreter and
  constraints, manual confirmation and truthful reconciliation, offline
  Uninstall, no CLI mutation, and no implied support for the standalone
  Hermes wrapper. Preserve historical catalogue rulings with a pointer to
  the new evidence. Explain that the supported pip layouts have no
  affirmative public PyPI provenance. Keep matrix parser/order coverage.
- Ratchet hosted Swift floors to the observed 862 Core and 184
  AppSupport, 1,046 combined. Retain zero-skip and failure handling,
  action pins, read-only permissions, macOS selected toolchain, named
  anchors, import guards and packaging with the new 10-test floor. Add
  the pinned real-uv isolated headless acceptance gate using the accepted
  G harness. Validate 124+ fixture and 95+ integrated host checks,
  no failures, four exact successful mutations, and zero upstream
  connections. Measure the actual Swift products layout in the CI step.
  Keep the finite watched fixture process and archive failure receipts.
  Provisioning fetch is separate and is allowed to access only the
  pinned official artifact. The runtime fixture uses a short physical
  per-user Darwin temporary path and the loopback proxy. Preserve native
  AX verification as separately recorded local evidence.
- Run the combined full Swift suite, build, debug package parity, imports,
  and real uv headless gate before opening the PR. Review the exact
  combined diff with both owner-designated reviewers. Hosted checks are
  reported for the exact submitted commit. No new product logic is
  needed for this phase.
