# Evidence: making a provider usage limit survivable

All artifacts are command output from the shipped scripts on branch
`fm/fm-usage-limit-survivable-v4` at `f5ab3aa`. No implementation source is
grepped or snapshotted anywhere; every line below is a command's own stdout.

## `usage-wall-replay.txt` — the incident, replayed end to end

Produced by `replay-usage-wall.sh` (in this directory), which builds a synthetic
fleet shaped like 2026-08-23 — two ships in flight, one stranded by a provider
usage limit and one by a genuine code failure, on the same account, in the same
minute — and then drives the commands an operator would actually run.

| Section | User-intent outcome shown |
| --- | --- |
| 1a / 1b | Headroom read **live** against this host's real `quota-axi 0.1.34`, text and `--json`. |
| 1c | Gauge absent, erroring, and hanging: each reads `unknown` with its true reason, never "fine". |
| 1d | A `0.1.20` build is refused loudly, naming installed version and floor `0.1.29`; its 92%-remaining report is never read. |
| 1e | `wall` and `tight` are distinguishable from `ok`; the row ledger reports `emitted=6 read=5 declined=1 reasons=not-account-scope=1`. |
| 1f | The same gauge rendered in `fm-fleet-view.sh`, the heartbeat surface where dispatch happens. |
| 4 | `fm-session-start.sh` reads the gauge on every session open, and emits a `USAGE_WALL:` first read plus the routing line for every endpoint that is not alive — unprompted. |
| 3a | `diagnose` separates the walled ship (`wall source=endpoint`, quoting the vendor line) from the ship that really failed (`no-signature`). |
| 3b | With the terminal gone — the real 2026-08-23 shape — the verdict comes from the pipeline step log. |
| 3b2 | Corroboration holds: prose narrating a limit, and an HTTP 429, are both `no-signature`. |
| 2 | `resume` generates the durable record from live state, carrying merge posture, branch, head, pipeline custody, and the "the run holds commits this local copy does not have" warning. |
| 2b | Regenerating picks up a moved branch and a dirty tree; a hand-written plan could not. |
| 3c | The procedure is in the tracked skill behind an `AGENTS.md` trigger line, carrying diagnose-from-the-step-log, settle-custody-first, the #3113 relaunch refusal, its endpoint-recreation workaround, and why that workaround is safe only when a live agent is positively excluded. |
| Non-goals | A reading at the wall still exits 0: it reports, it never gates or refuses a dispatch. |

## `ledger-before-after.txt` — the round's own regression, before and after

The same two `headroom` invocations run against `bin/` at `06664d5` (the commit
before this round's fix) and at `f5ab3aa`. Before: no `HEADROOM_ROWS` line at
all on an unmeasurable reading. After: the ledger is published on both, and
`emitted = read + declined` holds — including the row a reading saw but could
not read, which is declined with `no-readable-table` rather than omitted.
