// Singles-only rating baseline — included by entry_verify_slow.zig only.
// Calibration set (`docs/rating-baseline.md`): puzzles from the Kaggle "3 million Sudoku puzzles with
// ratings" set (CC0) across the levels of its own rating. `singles_left` is the rater's baseline; a new
// technique in `logic.rate` moves it, and the column is then regenerated.
const std = @import("std");
const board = @import("../../core/board/board.zig");
const logic = @import("../../core/logic.zig");

const RATED_PUZZLES = @embedFile("../fixtures/rated_puzzles.csv");

test "rating baseline: the calibration set keeps its singles baseline" {
    var lines = std.mem.splitScalar(u8, RATED_PUZZLES, '\n');
    _ = lines.next(); // header
    while (lines.next()) |line| {
        if (line.len == 0) continue;
        var fields = std.mem.splitScalar(u8, line, ',');
        _ = fields.next(); // the source's own rating, kept for comparison only
        const puzzle = fields.next() orelse return error.TestFailed;
        const expected = try std.fmt.parseInt(usize, fields.next() orelse return error.TestFailed, 10);
        const b = try board.fromPuzzle(puzzle);
        try std.testing.expectEqual(expected, logic.rate(b).left());
    }
}
