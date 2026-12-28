const std = @import("std");
const board = @import("../board/board.zig");
const validator = @import("validator.zig");

/// The cells in the row, column and box of (row, col), the cell itself included.
/// Built from the same row, column and box views the validator walks.
pub fn unitsMask(row: u4, col: u4) board.CellMask {
    const scopes = [_][board.DIMENSION_SIZE]usize{
        board.Board.asRow(row).indices,
        board.Board.asCol(col).indices,
        board.Board.asBoxOf(row, col).indices,
    };
    var mask: board.CellMask = 0;
    for (scopes) |indices| {
        for (indices) |idx| mask |= board.indexBit(idx);
    }
    return mask;
}

/// Walk every row, column, and box scope and update conflict_bits on the Board.
pub fn validate(b: *board.Board) void {
    b.clearConflicts();
    var mask: board.CellMask = 0;

    for (0..board.DIMENSION_SIZE) |r| {
        const rv = board.Board.asRow(@intCast(r));
        mask |= validator.Validator.flagScopeConflicts(&b.cells, &rv.indices);
    }

    for (0..board.DIMENSION_SIZE) |c| {
        const cv = board.Board.asCol(@intCast(c));
        mask |= validator.Validator.flagScopeConflicts(&b.cells, &cv.indices);
    }

    for (0..3) |br| {
        for (0..3) |bc| {
            const xv = board.Board.asBox(@intCast(br), @intCast(bc));
            mask |= validator.Validator.flagScopeConflicts(&b.cells, &xv.indices);
        }
    }

    b.conflict_bits = mask;
}

/// Search-speed conflict refresh after placing or removing the digit at (row, col): the flag of that
/// cell is right, nothing else is promised. It clears the flags of the cell's row, column and box
/// and re-detects only those three scopes, so a cell there that clashes through another scope loses
/// its flag. Only a caller that reads just the placed cell's flag (the solver) may use it; anything
/// that draws or reports conflicts calls `validate`.
pub fn refreshPlacedCell(b: *board.Board, row: u4, col: u4) void {
    const umask = unitsMask(row, col);
    b.conflict_bits &= ~umask;

    var new_mask: board.CellMask = 0;
    const rv = board.Board.asRow(row);
    new_mask |= validator.Validator.flagScopeConflicts(&b.cells, &rv.indices);
    const cv = board.Board.asCol(col);
    new_mask |= validator.Validator.flagScopeConflicts(&b.cells, &cv.indices);
    const xv = board.Board.asBoxOf(row, col);
    new_mask |= validator.Validator.flagScopeConflicts(&b.cells, &xv.indices);

    b.conflict_bits |= new_mask;
}

// ---------------------------------------------------------------------------
// Tests (co-located)
// ---------------------------------------------------------------------------

test "unitsMask holds the 21 cells of a cell's row, column and box" {
    const units = unitsMask(4, 4);
    try std.testing.expectEqual(@as(u16, 21), @popCount(units));
    try std.testing.expect(units & board.cellBit(4, 4) != 0);
    try std.testing.expect(units & board.cellBit(4, 0) != 0);
    try std.testing.expect(units & board.cellBit(0, 4) != 0);
    try std.testing.expect(units & board.cellBit(3, 5) != 0);
    try std.testing.expect(units & board.cellBit(3, 2) == 0);
}

test "Board: conflict bits start clear and can be set/cleared individually" {
    var b = board.Board.init();

    // All cells clear to begin with
    for (0..board.CELL_COUNT) |i| {
        try std.testing.expect(!b.isConflicting(@intCast(i)));
    }

    // Mark two arbitrary cells as conflicting
    b.setConflictBit(10); // row 1, col 1
    b.setConflictBit(50); // row 5, col 5

    try std.testing.expect(b.isConflicting(10));
    try std.testing.expect(b.isConflicting(50));
    try std.testing.expect(!b.isConflicting(0)); // untouched

    // Clear all conflicts
    b.clearConflicts();

    try std.testing.expect(!b.isConflicting(10));
    try std.testing.expect(!b.isConflicting(50));
}

// ---------------------------------------------------------------------------
// Integration tests — validate() and refreshPlacedCell()
// ---------------------------------------------------------------------------

test "Board: validate flags row duplicates" {
    var b = board.Board.init();
    try b.setCell(0, 0, .five); // index 0 in row 0
    try b.setCell(0, 5, .five); // index 5 in row 0 — duplicate

    validate(&b);

    try std.testing.expect(b.isConflicting(0));
    try std.testing.expect(b.isConflicting(5));
    try std.testing.expect(!b.isConflicting(1)); // not conflicting
}

test "Board: validate flags column duplicates" {
    var b = board.Board.init();
    try b.setCell(2, 3, .five); // index 21 — row 2 col 3
    try b.setCell(7, 3, .five); // index 66 — row 7 col 3 — duplicate

    validate(&b);

    try std.testing.expect(b.isConflicting(21));
    try std.testing.expect(b.isConflicting(66));
}

test "Board: validate flags box-only conflicts" {
    var b = board.Board.init();
    try b.setCell(0, 1, .three); // index 1 — box (0,0)
    try b.setCell(2, 0, .three); // index 18 — same box (0,0), different row & col

    validate(&b);

    try std.testing.expect(b.isConflicting(1));
    try std.testing.expect(b.isConflicting(18));
}

test "Board: validate does not flag cells with no conflicts" {
    var b = board.Board.init();
    try b.setCell(0, 0, .one);
    try b.setCell(0, 1, .two);
    try b.setCell(1, 0, .three); // different row from index 0, so no row conflict; diff col, so no col conflict

    validate(&b);

    for (0..81) |i| {
        try std.testing.expect(!b.isConflicting(@intCast(i)));
    }
}

test "Board: validate flags cell when conflicting in multiple scopes" {
    var b = board.Board.init();
    try b.setCell(0, 0, .five); // index 0 — row 0, col 0, box (0,0)
    try b.setCell(0, 5, .five); // index 5 — same row 0 → row conflict
    try b.setCell(3, 0, .five); // index 27 → same col 0 → col conflict

    validate(&b);

    // Cell 0 is in conflict via BOTH row and column
    try std.testing.expect(b.isConflicting(0));
    try std.testing.expect(b.isConflicting(5));
    try std.testing.expect(b.isConflicting(27));
}

test "Board: refreshPlacedCell updates only affected scopes" {
    var b = board.Board.init();
    // Set up conflicts in row 0: five at (0,0) and (0,5)
    try b.setCell(0, 0, .five);
    try b.setCell(0, 5, .five);
    // And a separate conflict in row 4: three at (4,1) and (4,7)
    try b.setCell(4, 1, .three);
    try b.setCell(4, 7, .three);

    validate(&b);

    // Both conflict pairs flagged
    try std.testing.expect(b.isConflicting(0)); // (0,0)
    try std.testing.expect(b.isConflicting(5)); // (0,5)
    try std.testing.expect(b.isConflicting(37)); // (4,1)
    try std.testing.expect(b.isConflicting(43)); // (4,7)

    // Now change cell (0,0) from five to one — removes its row conflict with (0,5)
    b.cells[0].value = .one;
    refreshPlacedCell(&b, 0, 0);

    // Row-0 conflicts resolved: cells 0 and 5 should no longer be conflicting
    try std.testing.expect(!b.isConflicting(0));
    try std.testing.expect(!b.isConflicting(5));

    // Unrelated row-4 conflict untouched
    try std.testing.expect(b.isConflicting(37));
    try std.testing.expect(b.isConflicting(43));
}

test "Board: refreshPlacedCell creates new conflict" {
    var b = board.Board.init();
    // Set up: row 0 has five at (0,3); row 4 has three at (4,1) and (4,7)
    try b.setCell(0, 3, .five);
    try b.setCell(4, 1, .three);
    try b.setCell(4, 7, .three);

    validate(&b);

    // Only the row-4 pair is conflicting
    try std.testing.expect(!b.isConflicting(3)); // (0,3) — five, unique in row 0
    try std.testing.expect(b.isConflicting(37)); // (4,1)
    try std.testing.expect(b.isConflicting(43)); // (4,7)

    // Now make (0,5) also five → creates row-0 conflict for both (0,3) and (0,5)
    b.cells[5].value = .five;
    refreshPlacedCell(&b, 0, 5);

    // New conflict pair flagged in row 0
    try std.testing.expect(b.isConflicting(3)); // (0,3) now conflicts with (0,5)
    try std.testing.expect(b.isConflicting(5)); // (0,5) conflicts with (0,3)

    // Unrelated row-4 conflict still intact
    try std.testing.expect(b.isConflicting(37));
    try std.testing.expect(b.isConflicting(43));
}

test "Board: refreshPlacedCell does not touch unrelated cells" {
    var b = board.Board.init();
    // Conflicts in row 2: eight at (2,0) and (2,5)
    try b.setCell(2, 0, .eight);
    try b.setCell(2, 5, .eight);
    // And a unique cell in row 6 that should never be flagged:
    try b.setCell(6, 3, .one);

    validate(&b);

    // Row-2 pair flagged; row-6 cell is clear
    try std.testing.expect(b.isConflicting(18)); // (2,0)
    try std.testing.expect(b.isConflicting(23)); // (2,5)
    try std.testing.expect(!b.isConflicting(59)); // (6,3) — unique

    // Change an unrelated cell in col 7: set (1,7) to nine
    b.cells[16].value = .nine; // flat index 1*9+7 = 16
    refreshPlacedCell(&b, 1, 7);

    // Row-2 conflicts untouched
    try std.testing.expect(b.isConflicting(18));
    try std.testing.expect(b.isConflicting(23));

    // (6,3) still not flagged — refresh on (1,7) doesn't reach row 6 / col 3 / box 5
    try std.testing.expect(!b.isConflicting(59));
}
