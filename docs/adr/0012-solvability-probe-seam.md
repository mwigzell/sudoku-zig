# ADR-0012 — Solvability probe seam on GameEngine; solver stays pure

Date: 2026-09-23

## Context

Unsolvable warnings were added after player moves and on open/load. Both paths called the solver directly inside the engine. Integration tests route most gameplay through the test executor, so every fill/clear/undo/redo paid a full backtracking solve — test time jumped from ~2.5s to ~75s on wasm-era baselines.

The slowdown is not the solver algorithm; it is **when the engine chooses to run it**. Warning-after-move and warning-on-load are engine policy. Solve-for-me and redo of a solve batch are different semantics (mutate board + history, not probe-and-warn).

A partial fix gated the solver at the move call site behind a flag. That scattered policy across call sites, left the load path ungated, and invited a guard inside the solver itself — which would break tests and commands that need an honest solve.

## Decision

### The solver stays pure

The solver answers one question: can this board be completed? It does not know about player warnings, test binaries, or deployment. No guards, stubs, or test-build branches inside it.

### One engine seam for probe-and-warn gameplay

The engine exposes a single private seam for solvability **checks that may produce warnings**. It is the only path by which the move and load warnings decide whether the board is solvable, and both the post-edit path (fill/clear/undo/redo) and the load/open path go through it, never through duplicate inline solver calls. Its result is what callers use to append the warning.

### Policy lives on the engine, not in the solver

Whether the seam runs is one engine-held policy, shared by the move and load paths, taken from the player's `warn_solvability` setting. The engine's own default is off, so bulk test execution stays fast unless a test turns it on. Specs that assert warning text opt in on their own engine instance rather than making every integration test pay for probes.

### Three distinct solver roles — do not conflate

| Role | Owner | Uses the seam? | Runs in tests when exercised? |
|---|---|---|---|
| Probe and warn (move, load) | the seam | — (is the seam) | only in opt-in warning specs |
| Solve for me | engine solve-for-me | no | yes — tests need real solve + board mutation |
| Redo solve batch | redo | no | yes when that redo path is under test |
| Hint, and the search for the fill that killed a dead board | hint, dead-cell search | no | yes when exercised; hint runs on request, the dead-cell search once a warning exists |

Solve-for-me and redo solve batch call the solver directly to **apply the grid**, not for optional status messages. A hint is requested by the player, and the dead-cell search runs only once a no-solution warning exists, found by the seam or restored with the saved game. None of them goes through the seam.

## Consequences

- Warning policy is one place to read and one place to gate for performance; load and move paths cannot drift to different guard rules.
- Solver tests and engine tests that need a real solve stay unchanged.
- Warning paths do not call the solver inline; the one policy gates them without moving policy into the solver.
