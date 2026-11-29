# Session state — issue #160 (persist selected cell + pencil mode)

## Cycle 1 (RED → GREEN) — DONE

**Seam:** `State` ↔ `save_format` codec (ADR-0018 sectioned SUD0), plus
`GameEngine.fromSaveFormat`/`applyOneLinePuzzle` lifecycle.

### RED (failing tests written first)
- `save_format.zig`: "save round-trip keeps the selected cell and pencil mode"
- `save_format.zig`: "a save without a selection section opens with nothing selected and pencil off"

### GREEN (implementation)
- `state.zig`: added `selected: ?event.CellCoord = null` and `is_pencil: bool = false` to `State`.
- `save_format.zig`: new `SectionTag.selection = 7`; `SELECTION_SIZE = 2`, `NO_SELECTION = 0xFF`;
  serialize in `toSaveFormat`, deserialize in `fromSaveFormat` (old files default to none/off).
- `game_engine.zig`:
  - `toSaveFormat` now `*@This()` (was `*const`), syncs `state.selected`/`state.is_pencil` from live fields.
  - `fromSaveFormat` copies `loaded.selected`/`loaded.is_pencil` into `state`, then sets live fields.
  - `applyOneLinePuzzle` clears both `selected` and `is_pencil` (and their state copies).

### Tests updated to new contract
- `game_engine.zig`: "loading a game restores it" (was "drops it").
- `pencil.zig`: "the mode is cleared by a new game" (was "survives a new game").
- `glue.test.mjs`: "open restores the selection" (was "open drops the selection").

### Parity
- `parity_scenarios.json`: `open_drops_selection` → `open_restores_selection`, expect `selected: {row:0,col:1}`.
- `docs/parity-matrix.md`: renamed row.
- ADR-0019 amended (selection/pencil travel with the game; cleared on New/Import/Paste).

### Gate
`zig build verify -Dparity=off -Dparity-off-issue=160` → exit 0 (PASSED).

## Remaining steps (issue #160)
- [x] Step 2: confirm New/Import/Paste clearing + no-leak test — DONE.
- [x] Step 4: verify restore on native/web/Android — DONE (added `is_pencil` to parity `Final`/`Recorder`/`Expect` + web `final`/`checkExpect`; new scenario `restore_keeps_pencil_and_selection`).

## Notes
- Parity window OFF for step 1 only; steps 2+ run plain `zig build verify`.
- `is_pencil` now captured in the parity recorder; `✓ parity: 90 scenario(s)`.
## Notes
- Parity window OFF for step 1 only; steps 2+ run plain `zig build verify`.
- `is_pencil` is NOT yet captured in the parity recorder (`Final`/`Recorder`); step 4 will need it.
