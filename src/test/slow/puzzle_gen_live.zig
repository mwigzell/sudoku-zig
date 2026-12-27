// Live puzzle generation properties — included by entry_verify_slow.zig only.
const std = @import("std");
const board = @import("../../core/board/board.zig");
const puzzle_gen = @import("../../core/puzzle_gen/mod.zig");
const solver = @import("../../core/solver.zig");
const logic = @import("../../core/logic.zig");

test "puzzle_gen live: generateInto yields unique solvable puzzle in givens range" {
    var prng = std.Random.DefaultPrng.init(0x1234_5678);
    var line: [81]u8 = undefined;
    try puzzle_gen.PuzzleGen.generateInto(.easy, prng.random(), &line, null, null);
    const b = try board.fromPuzzle(&line);
    try std.testing.expectEqual(@as(usize, 1), try solver.countSolutions(b, 2));
    const givens = puzzle_gen.countGivens(&line);
    try std.testing.expect(givens >= 36 and givens <= 45);
}

test "puzzle_gen live: play retry policy always yields a puzzle" {
    var line: [81]u8 = undefined;
    var seed: u64 = 0;
    while (seed < 30) : (seed += 1) {
        var prng = std.Random.DefaultPrng.init(seed);
        // Medium is dig-hole only, and a round may find no Medium puzzle: the policy retries.
        while (true) {
            puzzle_gen.PuzzleGen.generateIntoDigHole(.medium, prng.random(), &line, null, null) catch continue;
            break;
        }
        const b = try board.fromPuzzle(&line);
        try std.testing.expectEqual(puzzle_gen.Difficulty.medium, puzzle_gen.levelOf(b));
        try std.testing.expectEqual(@as(usize, 1), try solver.countSolutions(b, 2));
    }
}

test "puzzle_gen live: a Hard puzzle leaves 40 or more cells when logic stalls" {
    var line: [81]u8 = undefined;
    var seed: u64 = 0;
    while (seed < 3) : (seed += 1) {
        var prng = std.Random.DefaultPrng.init(seed);
        // Hard is dig-hole only, and a round may find no Hard puzzle: the play policy retries.
        while (true) {
            puzzle_gen.PuzzleGen.generateIntoDigHole(.hard, prng.random(), &line, null, null) catch continue;
            break;
        }
        const b = try board.fromPuzzle(&line);
        try std.testing.expectEqual(@as(usize, 1), try solver.countSolutions(b, 2));
        try std.testing.expect(logic.rate(b).left() >= puzzle_gen.HARD_MIN_LEFT);
    }
}

test "puzzle_gen live: an Easy puzzle is solved by logic alone" {
    var prng = std.Random.DefaultPrng.init(0x5EED);
    var line: [81]u8 = undefined;
    try puzzle_gen.PuzzleGen.generateInto(.easy, prng.random(), &line, null, null);
    const b = try board.fromPuzzle(&line);
    try std.testing.expect(logic.rate(b).solvedByLogic());
}

test "puzzle_gen live: consecutive generated puzzles differ at same difficulty" {
    var prng = std.Random.DefaultPrng.init(0xABCD_EF01);
    var a: [81]u8 = undefined;
    var b: [81]u8 = undefined;
    try puzzle_gen.PuzzleGen.generateInto(.easy, prng.random(), &a, null, null);
    try puzzle_gen.PuzzleGen.generateInto(.easy, prng.random(), &b, null, null);
    try std.testing.expect(!std.mem.eql(u8, &a, &b));
}
