//! Logic rating: how far the solving techniques get on a puzzle before they stall.
//! The techniques are naked and hidden singles; a new technique is added in `rate` alone.

// The board, and the logical-step finder that supplies each naked or hidden single.
const std = @import("std");
const board = @import("board/board.zig");
const serial = @import("board/serial.zig");
const hint_logic = @import("engine/hint_logic.zig");

/// The techniques stall after filling some cells.
pub const FILLED_FMT = "Singles fill {d} cells, then stall.";
/// The techniques fill every empty cell.
pub const SOLVED_TEXT = "Singles solve the whole puzzle.";

/// How a logic-only solve of one puzzle went.
pub const Rating = struct {
    /// Empty cells the puzzle started with (81 minus its clues).
    empties: usize,
    /// Cells the techniques filled before they stalled.
    filled: usize,

    /// Empty cells left at the stall; zero when the techniques solve the puzzle.
    pub fn left(self: Rating) usize {
        return self.empties - self.filled;
    }

    /// Writes the rating as one sentence: what the techniques fill, or that they solve it all.
    pub fn writeSentence(self: Rating, w: *std.Io.Writer) std.Io.Writer.Error!void {
        if (self.solvedByLogic()) return w.writeAll(SOLVED_TEXT);
        try w.print(FILLED_FMT, .{self.filled});
    }

    /// Whether the techniques fill the whole puzzle.
    pub fn solvedByLogic(self: Rating) bool {
        return self.left() == 0;
    }
};

/// Apply the techniques to the givens of `b` until none applies; report what they filled. The player's own digits are ignored, so a puzzle's rating never changes during play.
pub fn rate(b: board.Board) Rating {
    var work = givensOnly(b);
    var rating = Rating{ .empties = countEmpties(work), .filled = 0 };
    while (hint_logic.first(work)) |step| {
        // The step names an empty, non-given cell, so setCell cannot fail.
        work.setCell(step.row, step.col, step.digit) catch unreachable;
        rating.filled += 1;
    }
    return rating;
}

/// A board holding only the givens of `b`; every other cell is empty.
fn givensOnly(b: board.Board) board.Board {
    var flat: [board.CELL_COUNT]u8 = @splat(0);
    for (b.cells, 0..) |c, idx| {
        if (b.given_bits & board.indexBit(idx) != 0) flat[idx] = @backingInt(c.value);
    }
    // Digits are 0 to 9 by construction, so the flat board cannot be rejected.
    return serial.fromFlat(flat, .{}) catch unreachable;
}

/// Empty cells on `b`.
fn countEmpties(b: board.Board) usize {
    var count: usize = 0;
    for (b.cells) |c| {
        if (c.value == .zero) count += 1;
    }
    return count;
}

// ────────────────────── co-located tests ──────────────────────

const puzzle_gen = @import("puzzle_gen/mod.zig");

test "a puzzle the techniques solve fully leaves no cell" {
    const b = try board.fromPuzzle(puzzle_gen.PuzzleGen.default());
    const rating = rate(b);
    try std.testing.expect(rating.empties > 0);
    try std.testing.expectEqual(rating.empties, rating.filled);
    try std.testing.expect(rating.solvedByLogic());
    try std.testing.expectEqual(@as(usize, 0), rating.left());
}

test "the rating reads as one sentence either way" {
    var buf: [64]u8 = undefined;
    var w = std.Io.Writer.fixed(&buf);
    try (Rating{ .empties = 30, .filled = 12 }).writeSentence(&w);
    var expected: [64]u8 = undefined;
    try std.testing.expectEqualStrings(try std.fmt.bufPrint(&expected, FILLED_FMT, .{12}), w.buffered());

    w = std.Io.Writer.fixed(&buf);
    try (Rating{ .empties = 30, .filled = 30 }).writeSentence(&w);
    try std.testing.expectEqualStrings(SOLVED_TEXT, w.buffered());
}

test "a blank board stalls at once with every cell left" {
    const blank: [board.CELL_COUNT]u8 = @splat('0');
    const b = try board.fromPuzzle(&blank);
    const rating = rate(b);
    try std.testing.expectEqual(@as(usize, board.CELL_COUNT), rating.empties);
    try std.testing.expectEqual(@as(usize, 0), rating.filled);
    try std.testing.expectEqual(@as(usize, board.CELL_COUNT), rating.left());
    try std.testing.expect(!rating.solvedByLogic());
}

test "the player's digits do not change the rating" {
    const b = try board.fromPuzzle(puzzle_gen.PuzzleGen.default());
    var played = b;
    const step = hint_logic.first(b) orelse return error.TestFailed;
    try played.setCell(step.row, step.col, step.digit);
    try std.testing.expectEqual(rate(b), rate(played));
}

test "rating leaves the board it was given untouched" {
    const b = try board.fromPuzzle(puzzle_gen.PuzzleGen.default());
    const before = countEmpties(b);
    _ = rate(b);
    try std.testing.expectEqual(before, countEmpties(b));
}

// Calibration set (`docs/rating-baseline.md`): puzzles from the Kaggle "3 million Sudoku puzzles with
// ratings" set (CC0) across the levels of its own rating. `singles_left` is this module's baseline; a new
// technique in `rate` moves it, and the column is then regenerated.
const RATED_PUZZLES = @embedFile("../test/fixtures/rated_puzzles.csv");

test "the calibration set keeps its singles baseline" {
    var lines = std.mem.splitScalar(u8, RATED_PUZZLES, '\n');
    _ = lines.next(); // header
    while (lines.next()) |line| {
        if (line.len == 0) continue;
        var fields = std.mem.splitScalar(u8, line, ',');
        _ = fields.next(); // the source's own rating, kept for comparison only
        const puzzle = fields.next() orelse return error.TestFailed;
        const expected = try std.fmt.parseInt(usize, fields.next() orelse return error.TestFailed, 10);
        const b = try board.fromPuzzle(puzzle);
        try std.testing.expectEqual(expected, rate(b).left());
    }
}
