# ADR-0006 — Flat `[81]Cell` storage with computed views

Date: 2026-07-16

## Context

The board's cells live in one place, and rows, columns and boxes are views over it. Reasons:
- A renderer draws row-major, so contiguous storage lets it borrow the board instead of copying 81 cells.
- Row and column constraint checks walk contiguous memory instead of jumping across three Boxes.
- O(1) box-membership tests (bitmasks for candidate generation and solving) are simple when one structure holds every cell.
- Tests lend a view of the board rather than rebuilding a copy.

## Decision

- **Board owns `cells: [81]Cell`** — single contiguous allocation indexed `[row][col]` → `row * 9 + col`.
- **Box is a computed view** — given `(boxRow, boxCol)`, the 9 cell indices are computed on demand. No Box struct owning its own cells.
- **RowView and ColView remain lenses** — they still hold references/indices into Board's flat storage rather than duplicating cells.
- **Readers borrow a read-only view of Board** (`BoardView`), never an owned copy.
- **Mutation via chokepoints only.** No direct access to the flat array outside Board methods.
- **Per-cell facts live on Board as masks, not on Cell.** `Cell` is dumb data (its value); the puzzle's clues and the like are Board masks.
- **Box digit bitmask cache** — one mask per Box, kept inside the mutation chokepoints, for O(1) membership tests. Names and shapes: `CONTEXT.md` (**Board**).

## Considered Options

| Option | Verdict |
|--------|---------|
| Box owns its cells (`Cell[3][3]` per Box, rows and columns assembled across three Boxes) | Rejected — a renderer needs a copy to draw; row/col constraint loops scatter across Boxes; adding bitmask cache means keeping two sources of truth per Box. |
| `Cell[9][9]` (2D array) | Close, but `[81]Cell` with math (`row * 9 + col`) is the same binary layout and maps naturally to slices for BoardView. No loss going flat. |
| Separate value/flag arrays (e.g., `[81]u4` + `[81]bool`) | Same total bytes but more confusing API — caller must keep two indices in sync. Keeping the value in one `Cell` struct and the given flags in one Board mask keeps the API simple. |

## Consequences

- **Positive**: Renderer path becomes borrow-and-render (no copy); row iteration is contiguous memory; bitmask cache for solver work is additive over flat storage with simple arithmetic per Box.
- **Negative**: Box cell iteration replaces a tight `[3][3]` loop with index math (`base + colOffset + rowOffset * 9`). Negligible runtime cost; Zig optimizer handles closed-form indexing well.
- **Risk**: Row and column helpers (`row(n)`, `col(n)`) are tested at the Board level; a new view needs its own Board-level test.
