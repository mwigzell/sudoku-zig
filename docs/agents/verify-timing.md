# Verify timing gate

`zig build verify` runs `scripts/verify-gate.sh`, which first runs `zig build verify-build` untimed to compile every artifact `verify-run` needs, then times `zig build verify-run` with bash's built-in `time` (`TIMEFORMAT='%R'`) and checks `docs/verify-timing.json` with `jq`.

The untimed build is what makes the number mean suite workload: without it, a cold cache (any Zig source edit) reads as a slowdown and the first verify after a change fails while the second passes.

## Tracking file

`docs/verify-timing.json` (committed policy):

| Field | Meaning |
|-------|---------|
| `budget_seconds` | Hard ceiling — verify fails above this |
Last successful run timing is written to local state:
`/.zig-cache/verify-timing-local.json` (untracked).

## Failure rules

Verify fails when elapsed > `budget_seconds`. There is no ratio check against the last run: it failed the gate on noise. `last_seconds` is printed for information only.

Fix the slowdown, or raise `budget_seconds` when the suite legitimately grew (e.g. new tests).

## Commands

```bash
zig build verify        # gate (timed workload; build warm-up untimed)
zig build verify-build  # compile only — the untimed warm-up
zig build verify-run    # work only — no timing check
zig build verify-run  # work only — no timing check
```
