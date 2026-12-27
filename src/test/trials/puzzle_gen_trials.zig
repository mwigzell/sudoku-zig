// Manual generation trials — included by entry_trials.zig only; run with `zig build trials`.
// Dig-hole generation at Medium and Hard retries until a try rates at that level, so the cost is
// random and long: these check the level rules against real generation, outside every gate.
const std = @import("std");
const board = @import("../../core/board/board.zig");
const puzzle_gen = @import("../../core/puzzle_gen/mod.zig");
const solver = @import("../../core/solver.zig");
const logic = @import("../../core/logic.zig");

/// Puzzles the Medium trial generates, one per seed.
const MEDIUM_PUZZLES: u64 = 30;
/// Puzzles the Hard trial generates, one per seed.
const HARD_PUZZLES: u64 = 3;

test "trial: every generated Medium puzzle rates Medium and is unique" {
    var line: [81]u8 = undefined;
    var seed: u64 = 0;
    while (seed < MEDIUM_PUZZLES) : (seed += 1) {
        var prng = std.Random.DefaultPrng.init(seed);
        // A round may find no Medium puzzle: the play policy retries.
        while (true) {
            puzzle_gen.PuzzleGen.generateIntoDigHole(.medium, prng.random(), &line, null, null) catch continue;
            break;
        }
        const b = try board.fromPuzzle(&line);
        try std.testing.expectEqual(puzzle_gen.Difficulty.medium, puzzle_gen.levelOf(b));
        try std.testing.expectEqual(@as(usize, 1), try solver.countSolutions(b, 2));
    }
}

test "trial: a Hard puzzle leaves 40 or more cells when logic stalls" {
    var line: [81]u8 = undefined;
    var seed: u64 = 0;
    while (seed < HARD_PUZZLES) : (seed += 1) {
        var prng = std.Random.DefaultPrng.init(seed);
        // A round may find no Hard puzzle: the play policy retries.
        while (true) {
            puzzle_gen.PuzzleGen.generateIntoDigHole(.hard, prng.random(), &line, null, null) catch continue;
            break;
        }
        const b = try board.fromPuzzle(&line);
        try std.testing.expectEqual(@as(usize, 1), try solver.countSolutions(b, 2));
        try std.testing.expect(logic.rate(b).left() >= puzzle_gen.HARD_MIN_LEFT);
    }
}
