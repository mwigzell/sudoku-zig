# Push gate

`zig build push-gate` runs `scripts/push-gate.sh`: every lane a push must prove, cheapest first,
stopped at the first failure. **This is the only way to push** — the push happens after the gate
passes, never before it, so a red push gate is the "PR red" case: fix, commit, rerun.

There are two gates, one script. The **push gate** (no flag) runs the device-free lanes, cheap enough
for every push. The **release gate** (`zig build push-gate -- --release`) adds the device lanes and runs
once, on the commit a release is cut from. `scripts/push-gate.sh` is the script form, for a gate run
made outside the build.

## Lanes

| # | Lane | Gate | Command | Why it is here |
|---|------|------|---------|----------------|
| 1 | `verify` | push, release | `zig build verify` | the cycle gate: tests, formatting, standards, coverage |
| 2 | `verify-slow` | push, release | `zig build verify-slow` | the costly suites `verify` leaves out (see `docs/agents/verify-slow.md`) |
| 3 | `android-device` | release | `zig build android-test` | the whole device suite, unfiltered |
| 4 | `android-memory` | release | `node scripts/memory-check.mjs` | a 20-game session on the same emulator; fails when Java heap, native heap, wasm memory, fds or CLOSE_WAIT sockets grow past the limits in the script (the WebView's own growth is not limited) |

The order is by cost, and a lane that fails stops the run: a later lane cannot turn a failure green,
and the device lanes are the ones that cost minutes.

The device lane is the **full** suite, never a `-Dtest-filter` run: a filtered run proves a method,
which is what an issue's own steps prove for the Android change they make, not what a release requires.
The device lane starts its own emulator — `scripts/android-emulator-start.sh` — and waits until its boot
animation has stopped, then resets it to the defined state (accessibility off, font scale 1.0, app data
cleared; never a wipe of userdata) and runs the suite. `ANDROID_SERIAL=emulator-<port>` (and `ANDROID_AVD`) override the target, read by the start script; a device that fails to
boot **fails** the gate, and a run is never skipped.
`zig build verify` stays device-free — the release gate is the only place the toolchain reaches a device.
The memory lane reuses the emulator the device lane started and left up.

## Record

Each run writes `.push-gate/<commit>.json` (untracked), failure included:

```json
{
  "commit": "<sha the gate ran on>",
  "gate": "push",
  "result": "passed",
  "at": "2026-01-01T00:00:00Z",
  "coverage_percent": 89.03,
  "lanes": [
    { "name": "verify", "command": "zig build verify", "status": "passed", "duration_s": 94, "warm_s": 10.87 }
  ]
}
```

`coverage_percent` is the overall covered-lines percentage the verify lane's kcov run reported,
or `null` when no coverage summary exists (an overridden verify lane does not produce one).

The `verify` and `verify-slow` lanes each carry a `warm_s`: the measured workload their timing
gate recorded (cache-independent), or `null` when that lane left no timing state. `duration_s` is
the whole-command wall clock, warm-up build included.

`result` is `passed` only when every lane passed. Each lane's `status` is `passed`, `failed` or
`skipped`: a lane after the failing one is `skipped`, because the run already stopped. A failed lane
still leaves its record, so a red push has evidence of which lane failed rather than a transcript.

## Overrides

The lane commands are read from `PUSH_GATE_VERIFY_CMD`, `PUSH_GATE_SLOW_CMD`,
`PUSH_GATE_DEVICE_CMD` and `PUSH_GATE_MEMORY_CMD`, the record directory from `PUSH_GATE_RECORD_DIR`, the coverage
summary path from `PUSH_GATE_COVERAGE_JSON`, and the warm-timing state from
`PUSH_GATE_VERIFY_TIMING` and `PUSH_GATE_SLOW_TIMING`. The gate's own suite
(`.sandcastle/push_gate.test.mts`, part of `zig build verify`) uses them to prove the order, the
stop and the record without a device; they exist for that, not for choosing a cheaper push.

The device lane targets its own emulator by serial — `PUSH_GATE_ANDROID_SERIAL`, defaulting to
`emulator-5556` — so a developer's own emulator attached at the same time is never touched.

`zig build push-gate -- --lanes` prints the lane table and runs nothing.

## Release gate

`zig build push-gate -- --release` runs all four lanes and records `"gate": "release"` in the same
`.push-gate/<commit>.json` a push gate run would write: one store, one file per commit, the latest run
replaces the earlier one. A record without a `gate` field is a push gate record.

The release gate runs on the commit that is pushed and that the `release` branch is cut from.

## Hook

`scripts/hooks/pre-push` is a local git hook that reads this store before anything leaves the machine:

- a branch push needs a `passed` record for the pushed commit, from either gate;
- a `v*` tag push needs a `passed` record from the **release** gate for the commit the tag names;
- deleting a remote ref is not checked.

It is local and `git push --no-verify` skips it, so it catches a forgotten gate, not a deliberate bypass.
It trusts the local `.push-gate/` directory, which is not pushed.

### Setup (once per clone)

```bash
git config core.hooksPath scripts/hooks
```

## Rule

What was decided, so the gates are not renegotiated per issue:

- The push gate is device-free. A push never runs the device suite or the memory check.
- An issue that changes Android-only behaviour proves it with the targeted device scenarios in its own steps
  (`-Dtest-filter=<method>`), not with the whole suite on every push.
- The whole device suite and the memory check run once per release, in the release gate, on the commit the
  `release` branch is cut from.
- A release tag is pushed only for a commit with a passed release gate record; the hook enforces it locally.
- Push gate and release gate share one script and one record store.
