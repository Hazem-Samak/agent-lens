# M15-A review and decision

**2026-12-06 — evidence accepted; product work stopped.** On the surveyed base
`d2e8306`, no authentic Cargo distribution was evidenced for any of the 14 bundled
IDs in the channels examined. That is not a claim about undisclosed or future channels.
The frozen [M15 plan](../../briefs/M15-plan.md) stops before B; no new detector,
production Cargo capability, grant, or release is accepted. M15 as a product milestone
is **not merge-ready**. There is no whole-milestone PR.

| Reviewer | Independent findings | Closure |
|---|---|---|
| MiniMax M3.1 Flash / xHigh (`mcode`) | The surveyed catalogue supports the stop. Requested corrections for the omitted-workdir claim, observed versus enforced toolchain identity, proxy coverage, Git attribution, replay, and archive hashes. | Verified the corrections and both exact-version receipts: “A is ready to record locally; B–H remain stopped.” |
| Grok 4.7 / High (`grok`) | The surveyed catalogue supports the stop. Caught that the first exact-version coexistence check only inspected rows instead of running Cargo. | Verified both real exact-spec invocations, exact remaining tracker/bin sets, unchanged unrelated records and bin hashes, and the unchanged ambiguous-source refusals: “No material blocker remains.” |

The implementer was Token Harbor DeepSeek V4.1 Flash 1017 / max through Pi.
Both reviews were read-only and independent, in separate Rex panes. The coordinator
performed the D-014 acceptance rather than crediting the worker's repeats: two
clean-shell, fresh-root replays of [the exact archived driver](cargo-feasibility.py)
(`c5a9adb5074e0d5b1fb57c94f8637908057ea27d0b178726219aff79ec66d1b5`), each
**103 passed / 0 failed / 0 skipped**, plus non-mutating refusals for a pre-existing
scratch root and malformed label. The [coordinator receipt](coordinator-replay.txt)
retains command and postcondition excerpts with digests of the full local logs; it is
not a complete copy of either raw log. The archived worker R2 transcript predates the
exact-version correction.

Ruff and the primary Python diagnostics passed. The Core and AppSupport import guards
and all 21 guard fixtures passed. Hosted/native product acceptance was not started;
no product code changed. The observed tracker, source recording, and exact targeting
results apply to the disposable fixture and measured Cargo build only.

**Owner decision needed:** close with this evidence (no feature); authorize fixture-only
adapter work (extra work, no shipping capability); or name a detector for a fresh vendor
identity survey (potential product path, subject to all remaining gates). No push, PR,
merge, or publication is implied by accepting A.
