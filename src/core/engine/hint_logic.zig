//! Logical hints: the singles a player can see from the digits on the board, found without a solve.

// The board and its candidate rule (`Board.candidates`: digits not in the cell's row, column or box).
const std = @import("std");
const board = @import("../board/board.zig");
const cell = @import("../board/cell.zig");

/// Why a cell takes a digit. The order is the order a cell's reasons are tried in.
pub const Reason = enum {
    /// The cell has one candidate.
    naked_single,
    /// No other empty cell in the row can take the digit.
    hidden_single_row,
    /// No other empty cell in the column can take the digit.
    hidden_single_col,
    /// No other empty cell in the box can take the digit.
    hidden_single_box,

    /// The id of this technique's Help entry; exhaustive, so a new reason needs an entry.
    pub fn helpEntryId(self: Reason) []const u8 {
        return switch (self) {
            .naked_single => "naked_single",
            .hidden_single_row => "hidden_single_row",
            .hidden_single_col => "hidden_single_col",
            .hidden_single_box => "hidden_single_box",
        };
    }
};

/// One move the board's digits force.
pub const LogicalStep = struct {
    /// The cell that takes the digit.
    row: u4,
    col: u4,
    /// The digit it takes.
    digit: cell.CellValue,
    /// Why no other digit or cell will do.
    reason: Reason,
};

/// Whether `digit_bit` is a candidate of any empty cell in `indices` other than `self_idx`.
fn otherCellTakes(b: board.Board, indices: [board.DIMENSION_SIZE]usize, self_idx: usize, digit_bit: board.MarkSet) bool {
    for (indices) |idx| {
        if (idx == self_idx or b.cells[idx].value != .zero) continue;
        const row: u4 = @intCast(idx / board.DIMENSION_SIZE);
        const col: u4 = @intCast(idx % board.DIMENSION_SIZE);
        if (b.candidates(row, col) & digit_bit != 0) return true;
    }
    return false;
}

/// The digit of `candidates` that no other empty cell in `indices` can take, if there is one.
fn hiddenDigit(
    b: board.Board,
    indices: [board.DIMENSION_SIZE]usize,
    self_idx: usize,
    candidates: board.MarkSet,
) ?cell.CellValue {
    var plane: usize = 0;
    while (plane < board.DIMENSION_SIZE) : (plane += 1) {
        const digit_bit: board.MarkSet = @as(board.MarkSet, 1) << @intCast(plane);
        if (candidates & digit_bit == 0) continue;
        if (!otherCellTakes(b, indices, self_idx, digit_bit)) return cell.rawToCellValue(@intCast(plane + 1));
    }
    return null;
}

/// The logical step for the empty cell (row, col): a naked single, else the first hidden single
/// in its row, column or box. Null when the cell is filled or no single explains it.
pub fn forCell(b: board.Board, row: u4, col: u4) ?LogicalStep {
    if (b.getCellValue(row, col) != .zero) return null;
    const candidates = b.candidates(row, col);
    if (@popCount(candidates) == 1) {
        const only: board.MarkSet = candidates;
        const digit = cell.rawToCellValue(@intCast(@ctz(only) + 1));
        return .{ .row = row, .col = col, .digit = digit, .reason = .naked_single };
    }
    const self_idx = @as(usize, row) * board.DIMENSION_SIZE + col;
    const scopes = [_]struct { reason: Reason, indices: [board.DIMENSION_SIZE]usize }{
        .{ .reason = .hidden_single_row, .indices = board.Board.asRow(row).indices },
        .{ .reason = .hidden_single_col, .indices = board.Board.asCol(col).indices },
        .{ .reason = .hidden_single_box, .indices = board.Board.asBoxOf(row, col).indices },
    };
    for (scopes) |scope| {
        const digit = hiddenDigit(b, scope.indices, self_idx, candidates) orelse continue;
        return .{ .row = row, .col = col, .digit = digit, .reason = scope.reason };
    }
    return null;
}

/// The board's logical step on the cell with the fewest candidates; the first in reading order
/// among equals. Null when no empty cell has one.
pub fn first(b: board.Board) ?LogicalStep {
    var best: ?LogicalStep = null;
    var best_count: usize = board.DIMENSION_SIZE + 1;
    var idx: usize = 0;
    while (idx < board.CELL_COUNT) : (idx += 1) {
        const row: u4 = @intCast(idx / board.DIMENSION_SIZE);
        const col: u4 = @intCast(idx % board.DIMENSION_SIZE);
        const step = forCell(b, row, col) orelse continue;
        const count: usize = @popCount(b.candidates(row, col));
        if (count < best_count) {
            best = step;
            best_count = count;
        }
    }
    return best;
}

// ────────────────────── co-located tests ──────────────────────

const puzzle_gen = @import("../puzzle_gen/mod.zig");

const solver = @import("../solver.zig");

/// A board from nine row strings, `0` for an empty cell.
fn boardOf(rows: [board.DIMENSION_SIZE][]const u8) !board.Board {
    var line: [board.CELL_COUNT]u8 = undefined;
    for (rows, 0..) |row, r| @memcpy(line[r * board.DIMENSION_SIZE ..][0..board.DIMENSION_SIZE], row);
    return board.fromPuzzle(&line);
}

const BLANK = "000000000";

fn expectStep(step: ?LogicalStep, row: u4, col: u4, digit: u8, reason: Reason) !void {
    const found = step orelse return error.TestFailed;
    try std.testing.expectEqual(row, found.row);
    try std.testing.expectEqual(col, found.col);
    try std.testing.expectEqual(cell.rawToCellValue(digit), found.digit);
    try std.testing.expectEqual(reason, found.reason);
}

test "a cell with one candidate is a naked single" {
    const b = try board.fromPuzzle(puzzle_gen.PuzzleGen.default());
    try expectStep(forCell(b, 0, 6), 0, 6, 8, .naked_single);
}

test "a digit no other cell of the row can take is a hidden single in the row" {
    // Cells (0,0) and (0,8) are the row's empty cells, so each takes 1 or 9; the 1 in column 8 leaves only (0,0) for the 1.
    const b = try boardOf(.{ "023456780", BLANK, BLANK, BLANK, "000000001", BLANK, BLANK, BLANK, BLANK });
    try expectStep(forCell(b, 0, 0), 0, 0, 1, .hidden_single_row);
}

test "a digit no other cell of the column can take is a hidden single in the column" {
    // Cells (0,0) and (8,0) are the column's empty cells, so each takes 1 or 9; the 1 in row 8 leaves only (0,0) for the 1.
    const b = try boardOf(.{ "000000000", "200000000", "300000000", "400000000", "500000000", "600000000", "700000000", "800000000", "000000010" });
    try expectStep(forCell(b, 0, 0), 0, 0, 1, .hidden_single_col);
}

test "a digit no other cell of the box can take is a hidden single in the box" {
    // Cell (0,0) takes 1 or 9; the 1 in column 2 keeps the box's one other empty cell (2,2) off 1, while its row and
    // column still have other places for the 1.
    const b = try boardOf(.{ "023000000", "456000000", "780000000", BLANK, BLANK, "001000000", BLANK, BLANK, BLANK });
    try expectStep(forCell(b, 0, 0), 0, 0, 1, .hidden_single_box);
}

test "a filled cell and a cell no single explains have no step" {
    const b = try board.fromPuzzle(puzzle_gen.PuzzleGen.default());
    try std.testing.expectEqual(@as(?LogicalStep, null), forCell(b, 0, 0));
    try std.testing.expectEqual(@as(?LogicalStep, null), forCell(b, 0, 3));
}

test "first takes the cell with the fewest candidates, the earliest among equals" {
    const b = try board.fromPuzzle(puzzle_gen.PuzzleGen.default());
    // (0,2) has three candidates and a step and sits before (0,6), but (0,6) has one candidate; (0,6) and
    // (2,0) both have one and (0,6) is first in reading order.
    try expectStep(forCell(b, 0, 2), 0, 2, 1, .hidden_single_row);
    try expectStep(first(b), 0, 6, 8, .naked_single);
}

test "every step's digit is the solution's digit" {
    const b = try board.fromPuzzle(puzzle_gen.PuzzleGen.default());
    const solution = (try solver.solve(b)).solution;
    var idx: usize = 0;
    while (idx < board.CELL_COUNT) : (idx += 1) {
        const row: u4 = @intCast(idx / board.DIMENSION_SIZE);
        const col: u4 = @intCast(idx % board.DIMENSION_SIZE);
        const step = forCell(b, row, col) orelse continue;
        try std.testing.expectEqual(cell.rawToCellValue(solution[idx]), step.digit);
    }
}

test "a solved board has no step" {
    const b = try board.fromPuzzle(puzzle_gen.PuzzleGen.default());
    const line = (try solver.solve(b)).solution;
    var digits: [board.CELL_COUNT]u8 = undefined;
    for (line, 0..) |d, i| digits[i] = '0' + d;
    try std.testing.expectEqual(@as(?LogicalStep, null), first(try board.fromPuzzle(&digits)));
}
