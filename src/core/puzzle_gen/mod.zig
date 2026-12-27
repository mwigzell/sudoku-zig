//! Live puzzle generation, difficulty fixtures, and progress callbacks (`live` / `bench` are adjunct tools).
const board = @import("../board/board.zig");
const builtin = @import("builtin");
const cell = @import("../board/cell.zig");
const serial = @import("../board/serial.zig");
const solver = @import("../solver.zig");
const logic = @import("../logic.zig");
const std = @import("std");
const logger = @import("../logger.zig");

const log = logger.Logger(.puzzle_gen);

/// Canonical puzzle difficulty levels. `.default` is the legacy dot-blanked fixture.
pub const Difficulty = enum { default, easy, medium, hard };

const base_solution = "483921657967345821251876493548132976729564138136798245372689514814253769695417382";

threadlocal var seed_salt: u64 = 0x9E3779B97F4A7C15;

fn runtimeSeed() u64 {
    seed_salt +%= 0xD1B54A32D192ED03;
    return seed_salt;
}

fn mix64(x: u64) u64 {
    var z = x;
    z ^= z >> 30;
    z *%= 0xBF58476D1CE4E5B9;
    z ^= z >> 27;
    z *%= 0x94D049BB133111EB;
    z ^= z >> 31;
    return z;
}

/// Test binary only — native play and wasm play both call `generateInto` via `generate`.
fn useGenerateFixtures() bool {
    return builtin.is_test;
}

const easy_str = "003020600900305001001806400008102900700000008006708200002609500800203009005010300";
const medium_str = "041006200600831000000000800000007000700040903096280014000700149000000006150000370";
const hard_str = "000000000000003085001020000000507000004000100090000000500009300060040210000701000";
const default_str = "67..4..524....1....53.87.91....12.85.2...46..7.5...21..47.3.52.5.62.8.499.....378";

fn fixtureLine(diff: Difficulty) []const u8 {
    return switch (diff) {
        .default => default_str,
        .easy => easy_str,
        .medium => medium_str,
        .hard => hard_str,
    };
}

pub const PuzzleGen = struct {
    threadlocal var generated_line: [81]u8 = undefined;
    threadlocal var play_progress_fn: ?GenProgressFn = null;
    threadlocal var play_progress_ctx: ?*anyopaque = null;
    threadlocal var play_abort_fn: ?*const fn (?*anyopaque) bool = null;
    threadlocal var play_abort_ctx: ?*anyopaque = null;
    threadlocal var play_aborted: bool = false;

    /// Optional live feedback during `generate()` (wasm status bar, native stderr, etc.).
    pub fn setPlayProgress(callback: ?GenProgressFn, ctx: ?*anyopaque) void {
        play_progress_fn = callback;
        play_progress_ctx = ctx;
    }

    /// Optional cooperative cancel (wasm worker / main gen); polled at progress boundaries.
    pub fn setPlayAbort(callback: ?*const fn (?*anyopaque) bool, ctx: ?*anyopaque) void {
        play_abort_fn = callback;
        play_abort_ctx = ctx;
        play_aborted = false;
    }

    /// Mix host-provided entropy into the generator seed stream.
    pub fn addEntropy(entropy: u64) void {
        seed_salt ^= mix64(entropy +% 0x9E3779B97F4A7C15);
    }

    /// Returns whether the last `generate()` pass was aborted; clears the latch.
    pub fn takePlayAborted() bool {
        const v = play_aborted;
        play_aborted = false;
        return v;
    }

    fn checkPlayAbort() bool {
        if (play_abort_fn) |cb| {
            if (cb(play_abort_ctx)) {
                play_aborted = true;
                return true;
            }
        }
        return false;
    }

    /// Fixed puzzles for deterministic tests (`GameEngine.init`, save-format tests, etc.).
    pub fn default() []const u8 {
        return default_str;
    }

    /// Fixed easy fixture used only in test mode.
    pub fn easy() []const u8 {
        return easy_str;
    }

    /// Fixed medium fixture used only in test mode.
    pub fn medium() []const u8 {
        return medium_str;
    }

    /// Fixed hard fixture used only in test mode.
    pub fn hard() []const u8 {
        return hard_str;
    }

    /// Generate a puzzle line for play (`init`, native New dialog, wasm New).
    pub fn generate(diff: Difficulty) []const u8 {
        if (useGenerateFixtures() and diff != .default) {
            // A test build returns a fixed puzzle, but still reports the attempt play starts with, so New's progress reaches the front end.
            reportProgress(play_progress_fn, play_progress_ctx, .round) catch |err| noteAborted(err);
            return fixtureLine(diff);
        }
        return switch (diff) {
            .default => default_str,
            else => blk: {
                generateForPlay(diff, &generated_line);
                break :blk generated_line[0..81];
            },
        };
    }

    /// Which carving method produced a play puzzle.
    const Method = enum { fast_strip, dig_hole };

    /// Live play only: keep trying real generators until one yields a puzzle rated `diff`.
    fn generateForPlay(diff: Difficulty, out: *[81]u8) void {
        const progress = playProgressCallback();
        log.info("generation started ({s})", .{@tagName(diff)});
        var round: u32 = 0;
        while (true) {
            if (checkPlayAbort()) return;
            round += 1;
            reportProgress(progress.callback, progress.ctx, .round) catch |err| return noteAborted(err);
            var prng = std.Random.DefaultPrng.init(runtimeSeed());
            const found = playRound(diff, prng.random(), out, progress.callback, progress.ctx) catch |err| {
                return noteAborted(err);
            };
            const method = found orelse continue;
            log.info("generation finished: {s} found a puzzle (round {d})", .{ @tagName(method), round });
            return;
        }
    }

    /// One round of play generation: Easy tries the fast strip first; every level then carves by
    /// dig-hole. Null when no puzzle of the level came out; `GenAborted` when the player cancelled.
    fn playRound(
        diff: Difficulty,
        rng: std.Random,
        out: *[81]u8,
        progress: ?GenProgressFn,
        progress_ctx: ?*anyopaque,
    ) GenAborted!?Method {
        if (diff == .easy) {
            if (generateInto(diff, rng, out, progress, progress_ctx)) {
                return .fast_strip;
            } else |err| switch (err) {
                error.GenAborted => return error.GenAborted,
                else => log.info("expected: fast strip found no puzzle, trying dig-hole ({s})", .{@errorName(err)}),
            }
        }
        try reportProgress(progress, progress_ctx, .dig_hole);
        generateIntoDigHole(diff, rng, out, progress, progress_ctx) catch |err| switch (err) {
            error.GenAborted => return error.GenAborted,
            else => {
                log.info("expected: dig-hole found no puzzle, starting a new attempt ({s})", .{@errorName(err)});
                return null;
            },
        };
        return .dig_hole;
    }

    fn noteAborted(err: anyerror) void {
        log.info("expected: generation stopped by the player ({s})", .{@errorName(err)});
    }

    fn playProgressCallback() struct { callback: ?GenProgressFn, ctx: ?*anyopaque } {
        return .{ .callback = play_progress_fn, .ctx = play_progress_ctx };
    }

    /// Fill `out` with an 81-char generated puzzle (digits and `0` blanks).
    /// Fast path: full grid, bulk-clear to a random givens target, one uniqueness check.
    pub fn generateInto(
        diff: Difficulty,
        rng: std.Random,
        out: *[81]u8,
        progress: ?GenProgressFn,
        progress_ctx: ?*anyopaque,
    ) !void {
        if (diff == .default) {
            @memcpy(out, default_str);
            return;
        }
        // Only Easy is stripped in bulk: a strip leaves a puzzle singles usually solve.
        if (diff != .easy) return error.GenerationFailed;
        const target = carveTarget(diff, rng);
        var attempt: u16 = 0;
        while (attempt < 256) : (attempt += 1) {
            try reportProgress(progress, progress_ctx, .{ .attempt = .{ .n = attempt + 1, .max = 256 } });
            var solution: [81]u8 = undefined;
            shuffledSolution(rng, &solution);
            var puzzle = try board.fromFlat(solution, .{ .given_bits = allGivensMask() });
            var order: [81]u8 = undefined;
            for (0..81) |i| order[i] = @intCast(i);
            rng.shuffle(u8, order[0..]);
            const to_clear = order[target..];
            var step: u8 = 0;
            for (to_clear) |idx_usize| {
                const row: u4 = @intCast(@divTrunc(idx_usize, 9));
                const col: u4 = @intCast(@mod(idx_usize, 9));
                puzzle.given_bits &= ~board.indexBit(idx_usize);
                puzzle.setCell(row, col, cell.CellValue.zero) catch unreachable;
                puzzle.refreshConflictsForCell(row, col);
                step +%= 1;
                const g_now = countGivensBoard(&puzzle);
                if (step == 1 or step % 8 == 0 or step == to_clear.len) {
                    try reportProgress(progress, progress_ctx, .{ .carve = .{
                        .givens = g_now,
                        .target = target,
                        .step = step,
                    } });
                }
            }
            if (countGivensBoard(&puzzle) != target) continue;
            const givens = countGivensBoard(&puzzle);
            try reportProgress(progress, progress_ctx, .{ .strip = .{ .givens = givens, .target = target } });
            if (!try acceptsLevel(puzzle, diff, progress, progress_ctx)) continue;
            if (!try checkUnique(puzzle, givens, progress, progress_ctx)) continue;
            const line = serial.toPuzzle(puzzle);
            @memcpy(out, &line);
            return;
        }
        return error.GenerationFailed;
    }

    /// Uniqueness-preserving carve (slow — for offline batch / bench, not hot path).
    /// Starts at 81 givens and tries removing cells until givens ≤ target, reverting removals that break uniqueness.
    pub fn generateIntoDigHole(
        diff: Difficulty,
        rng: std.Random,
        out: *[81]u8,
        progress: ?GenProgressFn,
        progress_ctx: ?*anyopaque,
    ) !void {
        if (diff == .default) {
            @memcpy(out, default_str);
            return;
        }
        const target = carveTarget(diff, rng);
        var attempt: u8 = 0;
        while (attempt < 16) : (attempt += 1) {
            try reportProgress(progress, progress_ctx, .{ .attempt = .{ .n = @intCast(attempt + 1), .max = 16 } });
            var solution: [81]u8 = undefined;
            shuffledSolution(rng, &solution);
            var puzzle = try board.fromFlat(solution, .{ .given_bits = allGivensMask() });
            var order: [81]u8 = undefined;
            for (0..81) |i| order[i] = @intCast(i);
            rng.shuffle(u8, order[0..]);
            var step: u8 = 0;
            for (order) |idx_usize| {
                if (countGivensBoard(&puzzle) <= target) break;
                const row: u4 = @intCast(@divTrunc(idx_usize, 9));
                const col: u4 = @intCast(@mod(idx_usize, 9));
                const saved_val = puzzle.getCellValue(row, col);
                puzzle.given_bits &= ~board.indexBit(idx_usize);
                puzzle.setCell(row, col, cell.CellValue.zero) catch unreachable;
                puzzle.refreshConflictsForCell(row, col);
                step +%= 1;
                const givens_now = countGivensBoard(&puzzle);
                try reportProgress(progress, progress_ctx, .{ .carve = .{
                    .givens = givens_now,
                    .target = target,
                    .step = step,
                } });
                try reportProgress(progress, progress_ctx, .{ .uniqueness_check = .{ .givens = givens_now } });
                const solutions = try countWatched(puzzle, givens_now, progress, progress_ctx);
                if (solutions != 1) {
                    puzzle.setCell(row, col, saved_val) catch unreachable;
                    puzzle.given_bits |= board.indexBit(idx_usize);
                    puzzle.refreshConflictsForCell(row, col);
                }
            }
            const givens = countGivensBoard(&puzzle);
            if (!try acceptsLevel(puzzle, diff, progress, progress_ctx)) continue;
            if (!try checkUnique(puzzle, givens, progress, progress_ctx)) continue;
            const line = serial.toPuzzle(puzzle);
            @memcpy(out, &line);
            return;
        }
        return error.GenerationFailed;
    }
};

pub const GenerationFailed = error{GenerationFailed};
pub const GenAborted = error{GenAborted};

/// Optional progress for bench, verify-slow, and live play (`setPlayProgress`).
pub const GenProgressEvent = union(enum) {
    /// New outer seed in `generateForPlay` (counts restart here).
    round,
    /// Fast batch failed; carving with uniqueness checks this round.
    dig_hole,
    attempt: struct { n: u16, max: u16 },
    /// Fast path: bulk-removed down to `givens` (target band uses `target`).
    strip: struct { givens: usize, target: usize },
    /// Dig-hole: givens while carving down toward `target`.
    carve: struct { givens: usize, target: usize, step: u8 },
    /// Imminent `countSolutions` — usually the slow stretch.
    /// `nodes` is 0 when the check starts, then the search positions visited so far.
    uniqueness_check: struct { givens: usize, nodes: u64 = 0 },
    /// Outcome of an attempt's final `countSolutions`: whether the puzzle has exactly one solution.
    uniqueness_result: struct { givens: usize, unique: bool },
    /// A carved try's rating: its clues and what the logic techniques fill before they stall.
    rated: struct { givens: usize, rating: logic.Rating },
};

pub const GenProgressFn = *const fn (event: GenProgressEvent, ctx: ?*anyopaque) void;

fn reportProgress(progress: ?GenProgressFn, ctx: ?*anyopaque, event: GenProgressEvent) GenAborted!void {
    if (PuzzleGen.checkPlayAbort()) return error.GenAborted;
    if (progress) |cb| cb(event, ctx);
    if (PuzzleGen.checkPlayAbort()) return error.GenAborted;
}

/// Where a long solution count reports to: the generator's progress sink and the clue count it is for.
const CountWatchCtx = struct {
    progress: ?GenProgressFn,
    progress_ctx: ?*anyopaque,
    givens: usize,
    /// Set when the player cancelled, so the caller can tell a stop from a solver error.
    aborted: bool = false,
};

/// Solver hook: report the nodes searched so far; a cancel stops the search.
fn countWatchTick(ctx: ?*anyopaque, nodes: u64) error{Stopped}!void {
    const watch: *CountWatchCtx = @ptrCast(@alignCast(ctx.?));
    const event: GenProgressEvent = .{ .uniqueness_check = .{ .givens = watch.givens, .nodes = nodes } };
    reportProgress(watch.progress, watch.progress_ctx, event) catch {
        watch.aborted = true;
        return error.Stopped;
    };
}

/// `countSolutions(puzzle, 2)` that keeps the dialog alive: it reports searched nodes and obeys Cancel.
fn countWatched(
    puzzle: board.Board,
    givens: usize,
    progress: ?GenProgressFn,
    progress_ctx: ?*anyopaque,
) !usize {
    var watch = CountWatchCtx{ .progress = progress, .progress_ctx = progress_ctx, .givens = givens };
    const hook = solver.Watch{ .ctx = &watch, .tick = countWatchTick };
    return solver.countSolutionsWatched(puzzle, 2, hook) catch |err| switch (err) {
        error.Stopped => error.GenAborted,
        error.Conflict => error.Conflict,
    };
}

/// An attempt's final uniqueness check: reports the check, counts solutions, reports the outcome.
/// Returns whether `puzzle` has exactly one solution; the outcome stays on the dialog until the next attempt.
fn checkUnique(
    puzzle: board.Board,
    givens: usize,
    progress: ?GenProgressFn,
    progress_ctx: ?*anyopaque,
) !bool {
    try reportProgress(progress, progress_ctx, .{ .uniqueness_check = .{ .givens = givens } });
    const unique = try countWatched(puzzle, givens, progress, progress_ctx) == 1;
    try reportProgress(progress, progress_ctx, .{ .uniqueness_result = .{ .givens = givens, .unique = unique } });
    return unique;
}

/// Compact `(phase, a, b)` for the wasm host import; the phase picks the web dialog row, the text comes from `formatProgressEvent`.
pub fn encodeProgressWire(event: GenProgressEvent) struct { phase: u32, a: u32, b: u32 } {
    return switch (event) {
        .round => .{ .phase = 0, .a = 0, .b = 0 },
        .dig_hole => .{ .phase = 1, .a = 0, .b = 0 },
        .attempt => |x| .{ .phase = 2, .a = x.n, .b = x.max },
        .strip => |s| .{ .phase = 3, .a = @intCast(s.givens), .b = @intCast(s.target) },
        .carve => |c| .{ .phase = 4, .a = @intCast(c.givens), .b = @intCast(c.target) },
        .uniqueness_check => |u| .{ .phase = 5, .a = @intCast(u.givens), .b = @truncate(u.nodes) },
        .uniqueness_result => |u| .{ .phase = 6, .a = @intCast(u.givens), .b = @intFromBool(u.unique) },
        .rated => |r| .{ .phase = 7, .a = @intCast(r.givens), .b = @intCast(r.rating.filled) },
    };
}

/// Human-readable progress text for native renderer and diagnostics.
/// Generating dialog text around the progress lines: title, overall state, then which carving method is running.
pub const GENERATING_TITLE = "Generating game";
pub const GENERATING_MSG = "A new puzzle is being generated.";
pub const GENERATING_DONE_MSG = "The new puzzle is ready.";
pub const GENERATING_CANCELLING_MSG = "The new puzzle is being cancelled.";
pub const FAST_STRIP_MSG = "Using the fast strip method.";
pub const DIG_HOLE_MSG = "Using the dig-hole method.";

fn progressTextFailed(err: anyerror) ?[]const u8 {
    log.err("progress text does not fit its buffer: {s}", .{@errorName(err)});
    return null;
}

/// The rated row: the try's clue count, then what the techniques fill.
fn ratedText(givens: usize, rating: logic.Rating, buf: []u8) ?[]const u8 {
    var w = std.Io.Writer.fixed(buf);
    w.print("The puzzle has {d} clues. ", .{givens}) catch |err| return progressTextFailed(err);
    rating.writeSentence(&w) catch |err| return progressTextFailed(err);
    return w.buffered();
}

/// The uniqueness row: the plain sentence at the start, then the positions searched so far.
fn uniquenessCheckText(givens: usize, nodes: u64, buf: []u8) ?[]const u8 {
    if (nodes == 0) {
        return std.fmt.bufPrint(buf, "Checking that the puzzle with {d} clues has only one solution.", .{givens}) catch |err| progressTextFailed(err);
    }
    const fmt = "Checking that the {d}-clue puzzle has one solution: {d} positions searched.";
    return std.fmt.bufPrint(buf, fmt, .{ givens, nodes }) catch |err| progressTextFailed(err);
}

pub fn formatProgressEvent(event: GenProgressEvent, buf: []u8) ?[]const u8 {
    return switch (event) {
        .round => std.fmt.bufPrint(buf, "Starting a new attempt.", .{}) catch |err| progressTextFailed(err),
        .dig_hole => std.fmt.bufPrint(buf, "Carving out clues.", .{}) catch |err| progressTextFailed(err),
        .attempt => |x| std.fmt.bufPrint(buf, "Trying puzzle {d} of {d}.", .{ x.n, x.max }) catch |err| progressTextFailed(err),
        .strip => |s| std.fmt.bufPrint(buf, "The puzzle has {d} clues; the target is {d} or fewer.", .{ s.givens, s.target }) catch |err| progressTextFailed(err),
        .carve => |c| std.fmt.bufPrint(buf, "Removing clues: {d} left, aiming for {d} or fewer.", .{ c.givens, c.target }) catch |err| progressTextFailed(err),
        .uniqueness_check => |u| uniquenessCheckText(u.givens, u.nodes, buf),
        .uniqueness_result => |u| blk: {
            const verdict = if (u.unique) "exactly one solution" else "more than one solution";
            break :blk std.fmt.bufPrint(buf, "The puzzle with {d} clues has {s}.", .{ u.givens, verdict }) catch |err| progressTextFailed(err);
        },
        .rated => |r| ratedText(r.givens, r.rating, buf),
    };
}

/// The inclusive range of givens a puzzle of one difficulty has.
pub const GivensRange = struct { min: usize, max: usize };

/// The clue band the fast strip and dig-hole aim at for Easy.
pub const EASY_GIVENS: GivensRange = .{ .min = 36, .max = 45 };

/// Fewest clues a puzzle with one solution can have; Medium and Hard dig toward it.
const LEAST_CLUES: usize = 17;

/// The clue count a carve aims for. Easy aims inside its band; Medium and Hard dig as far as
/// uniqueness allows, and the rating (not the clue count) decides whether the puzzle fits.
fn carveTarget(diff: Difficulty, rng: std.Random) usize {
    return switch (diff) {
        .easy => rng.intRangeAtMost(usize, EASY_GIVENS.min, EASY_GIVENS.max),
        .medium, .hard => LEAST_CLUES,
        .default => unreachable,
    };
}

/// Rate a carved puzzle, report the try's rating, and say whether it is a `diff` puzzle.
fn acceptsLevel(
    puzzle: board.Board,
    diff: Difficulty,
    progress: ?GenProgressFn,
    progress_ctx: ?*anyopaque,
) GenAborted!bool {
    const rating = logic.rate(puzzle);
    const givens = countGivensBoard(&puzzle);
    try reportProgress(progress, progress_ctx, .{ .rated = .{ .givens = givens, .rating = rating } });
    const level = levelOfRating(rating);
    if (level == diff) return true;
    log.info("expected: the puzzle rates {s}, wanted {s}", .{ @tagName(level), @tagName(diff) });
    return false;
}

/// Cells left at the logic stall from which a puzzle is Hard; fewer is Medium.
pub const HARD_MIN_LEFT: usize = 40;

/// The one mapping from a rating to a level: Easy when logic solves the puzzle, Hard when it
/// stall with `HARD_MIN_LEFT` or more cells left, Medium between.
pub fn levelOfRating(rating: logic.Rating) Difficulty {
    if (rating.solvedByLogic()) return .easy;
    return if (rating.left() >= HARD_MIN_LEFT) .hard else .medium;
}

/// The level of the puzzle on `b`, rated from its givens alone; never `.default`.
pub fn levelOf(b: board.Board) Difficulty {
    return levelOfRating(logic.rate(b));
}

test "the level follows the cells left when logic stalls" {
    const solved = logic.Rating{ .empties = 50, .filled = 50 };
    const medium_edge = logic.Rating{ .empties = 60, .filled = 60 - (HARD_MIN_LEFT - 1) };
    const hard_edge = logic.Rating{ .empties = 60, .filled = 60 - HARD_MIN_LEFT };
    try std.testing.expectEqual(Difficulty.easy, levelOfRating(solved));
    try std.testing.expectEqual(Difficulty.medium, levelOfRating(medium_edge));
    try std.testing.expectEqual(Difficulty.hard, levelOfRating(hard_edge));
}

test "each fixture rates as its own level" {
    const graded = [_]Difficulty{ .easy, .medium, .hard };
    for (graded) |diff| {
        const b = try serial.fromPuzzle(fixtureLine(diff));
        try std.testing.expectEqual(diff, levelOf(b));
    }
}

fn allGivensMask() board.CellMask {
    return board.ALL_CELLS;
}

fn countGivensBoard(b: *const board.Board) usize {
    return @popCount(b.given_bits & allGivensMask());
}

fn shuffledSolution(rng: std.Random, out: *[81]u8) void {
    var digits: [9]u8 = .{ 1, 2, 3, 4, 5, 6, 7, 8, 9 };
    rng.shuffle(u8, digits[0..]);
    var grid: [81]u8 = undefined;
    for (base_solution, 0..) |ch, i| grid[i] = digits[@intCast(ch - '1')];

    var band_order: [3]u8 = .{ 0, 1, 2 };
    rng.shuffle(u8, band_order[0..]);
    var row_in_band: [3][3]u8 = .{ .{ 0, 1, 2 }, .{ 0, 1, 2 }, .{ 0, 1, 2 } };
    for (&row_in_band) |*band| rng.shuffle(u8, band[0..]);
    var row_perm: [81]u8 = undefined;
    for (0..3) |new_band| {
        const old_band = band_order[new_band];
        for (0..3) |new_lr| {
            const old_lr = row_in_band[old_band][new_lr];
            const old_row = old_band * 3 + old_lr;
            const new_row = new_band * 3 + new_lr;
            for (0..9) |c| row_perm[new_row * 9 + c] = grid[old_row * 9 + c];
        }
    }

    var stack_order: [3]u8 = .{ 0, 1, 2 };
    rng.shuffle(u8, stack_order[0..]);
    var col_in_stack: [3][3]u8 = .{ .{ 0, 1, 2 }, .{ 0, 1, 2 }, .{ 0, 1, 2 } };
    for (&col_in_stack) |*stack| rng.shuffle(u8, stack[0..]);
    for (0..9) |r| {
        for (0..3) |new_stack| {
            const old_stack = stack_order[new_stack];
            for (0..3) |new_lc| {
                const old_lc = col_in_stack[old_stack][new_lc];
                const old_col = old_stack * 3 + old_lc;
                const new_col = new_stack * 3 + new_lc;
                out[r * 9 + new_col] = row_perm[r * 9 + old_col];
            }
        }
    }
}

/// Return the number of given cells in a one-line string.
pub fn countGivens(s: []const u8) usize {
    var n: usize = 0;
    for (s) |ch| {
        if (ch != '.' and ch != '0') n += 1;
    }
    return n;
}

test "puzzle_gen: fixture strings are exactly 81 chars" {
    try std.testing.expectEqual(81, PuzzleGen.default().len);
    try std.testing.expectEqual(81, PuzzleGen.easy().len);
    try std.testing.expectEqual(81, PuzzleGen.medium().len);
    try std.testing.expectEqual(81, PuzzleGen.hard().len);
}

test "puzzle_gen: fixture puzzles load into Board" {
    _ = try board.fromPuzzle(PuzzleGen.default());
    _ = try board.fromPuzzle(PuzzleGen.easy());
    _ = try board.fromPuzzle(PuzzleGen.medium());
    _ = try board.fromPuzzle(PuzzleGen.hard());
}

test "puzzle_gen: default generate stays on legacy fixture" {
    try std.testing.expectEqualStrings(PuzzleGen.default(), PuzzleGen.generate(.default));
}

test "puzzle_gen: formatProgressEvent covers carve" {
    var buf: [64]u8 = undefined;
    const msg = formatProgressEvent(.{ .carve = .{ .givens = 42, .target = 36, .step = 3 } }, &buf).?;
    try std.testing.expectEqualStrings("Removing clues: 42 left, aiming for 36 or fewer.", msg);
}

test "puzzle_gen: generate uses fixtures in test binary" {
    try std.testing.expectEqualStrings(PuzzleGen.easy(), PuzzleGen.generate(.easy));
    try std.testing.expectEqualStrings(PuzzleGen.medium(), PuzzleGen.generate(.medium));
    try std.testing.expectEqualStrings(PuzzleGen.hard(), PuzzleGen.generate(.hard));
}

test "puzzle_gen: encodeProgressWire covers all phases" {
    const events = [_]GenProgressEvent{
        .round,
        .dig_hole,
        .{ .attempt = .{ .n = 2, .max = 16 } },
        .{ .strip = .{ .givens = 40, .target = 36 } },
        .{ .carve = .{ .givens = 35, .target = 30, .step = 7 } },
        .{ .uniqueness_check = .{ .givens = 28 } },
        .{ .uniqueness_result = .{ .givens = 24, .unique = true } },
        .{ .rated = .{ .givens = 22, .rating = .{ .empties = 59, .filled = 12 } } },
    };
    const expected = [_]struct { phase: u32, a: u32, b: u32 }{
        .{ .phase = 0, .a = 0, .b = 0 },
        .{ .phase = 1, .a = 0, .b = 0 },
        .{ .phase = 2, .a = 2, .b = 16 },
        .{ .phase = 3, .a = 40, .b = 36 },
        .{ .phase = 4, .a = 35, .b = 30 },
        .{ .phase = 5, .a = 28, .b = 0 },
        .{ .phase = 6, .a = 24, .b = 1 },
        .{ .phase = 7, .a = 22, .b = 12 },
    };
    for (events, expected) |ev, want| {
        const got = encodeProgressWire(ev);
        try std.testing.expectEqual(want.phase, got.phase);
        try std.testing.expectEqual(want.a, got.a);
        try std.testing.expectEqual(want.b, got.b);
    }
}

test "puzzle_gen: formatProgressEvent covers all variants" {
    var buf: [96]u8 = undefined;
    try std.testing.expectEqualStrings("Starting a new attempt.", formatProgressEvent(.round, &buf).?);
    try std.testing.expectEqualStrings("Carving out clues.", formatProgressEvent(.dig_hole, &buf).?);
    try std.testing.expectEqualStrings("Trying puzzle 4 of 16.", formatProgressEvent(.{ .attempt = .{ .n = 4, .max = 16 } }, &buf).?);
    try std.testing.expectEqualStrings("The puzzle has 41 clues; the target is 36 or fewer.", formatProgressEvent(.{ .strip = .{ .givens = 41, .target = 36 } }, &buf).?);
    try std.testing.expectEqualStrings("Removing clues: 33 left, aiming for 28 or fewer.", formatProgressEvent(.{ .carve = .{ .givens = 33, .target = 28, .step = 9 } }, &buf).?);
    try std.testing.expectEqualStrings(
        "Checking that the puzzle with 27 clues has only one solution.",
        formatProgressEvent(.{ .uniqueness_check = .{ .givens = 27 } }, &buf).?,
    );
    try std.testing.expectEqualStrings(
        "The puzzle with 24 clues has exactly one solution.",
        formatProgressEvent(.{ .uniqueness_result = .{ .givens = 24, .unique = true } }, &buf).?,
    );
    try std.testing.expectEqualStrings(
        "The puzzle with 24 clues has more than one solution.",
        formatProgressEvent(.{ .uniqueness_result = .{ .givens = 24, .unique = false } }, &buf).?,
    );
}

test "puzzle_gen: a rated try reads as its clues, then what the techniques fill" {
    var buf: [96]u8 = undefined;
    var expected: [96]u8 = undefined;
    const stalled = GenProgressEvent{ .rated = .{ .givens = 22, .rating = .{ .empties = 59, .filled = 12 } } };
    const stalled_tail = try std.fmt.bufPrint(&expected, "The puzzle has 22 clues. " ++ logic.FILLED_FMT, .{12});
    try std.testing.expectEqualStrings(stalled_tail, formatProgressEvent(stalled, &buf).?);
    const solved = GenProgressEvent{ .rated = .{ .givens = 30, .rating = .{ .empties = 51, .filled = 51 } } };
    try std.testing.expectEqualStrings("The puzzle has 30 clues. " ++ logic.SOLVED_TEXT, formatProgressEvent(solved, &buf).?);
}

test "puzzle_gen: a dig-hole try is rated before it is accepted" {
    var prng = std.Random.DefaultPrng.init(11);
    var out: [81]u8 = undefined;
    var rated: usize = 0;
    try PuzzleGen.generateIntoDigHole(.easy, prng.random(), &out, testRatedCounter, @ptrCast(&rated));
    const b = try serial.fromPuzzle(&out);
    try std.testing.expectEqual(Difficulty.easy, levelOf(b));
    try std.testing.expect(rated >= 1);
}

test "puzzle_gen: only Easy is stripped in bulk" {
    var prng = std.Random.DefaultPrng.init(3);
    var out: [81]u8 = undefined;
    try std.testing.expectError(error.GenerationFailed, PuzzleGen.generateInto(.hard, prng.random(), &out, null, null));
}

test "puzzle_gen: every progress line reads as a sentence" {
    const sentence = @import("../../test/sentence.zig");
    const events = [_]GenProgressEvent{
        .round,
        .dig_hole,
        .{ .attempt = .{ .n = 256, .max = 256 } },
        .{ .strip = .{ .givens = 81, .target = 45 } },
        .{ .carve = .{ .givens = 81, .target = 45, .step = 1 } },
        .{ .uniqueness_check = .{ .givens = 81 } },
        .{ .uniqueness_result = .{ .givens = 81, .unique = true } },
        .{ .uniqueness_result = .{ .givens = 81, .unique = false } },
        .{ .rated = .{ .givens = 22, .rating = .{ .empties = 59, .filled = 12 } } },
        .{ .rated = .{ .givens = 30, .rating = .{ .empties = 51, .filled = 51 } } },
    };
    var buf: [96]u8 = undefined;
    for (events) |ev| try sentence.expectSentence(formatProgressEvent(ev, &buf).?);
    for ([_][]const u8{ GENERATING_MSG, GENERATING_DONE_MSG, GENERATING_CANCELLING_MSG, FAST_STRIP_MSG, DIG_HOLE_MSG }) |msg| {
        try sentence.expectSentence(msg);
    }
}

test "puzzle_gen: countGivens counts digits and ignores dot/zero" {
    try std.testing.expectEqual(@as(usize, 4), countGivens("1.2030004"));
    try std.testing.expectEqual(@as(usize, 0), countGivens("...000..."));
}

fn testProgressSink(_: GenProgressEvent, ctx: ?*anyopaque) void {
    if (ctx) |p| {
        const n: *usize = @ptrCast(@alignCast(p));
        n.* += 1;
    }
}

fn testRoundEventCounter(event: GenProgressEvent, ctx: ?*anyopaque) void {
    const n: *usize = @ptrCast(@alignCast(ctx.?));
    switch (event) {
        .round => n.* += 1,
        else => {},
    }
}

fn testAbortNow(_: ?*anyopaque) bool {
    return true;
}

fn testAbortAfterOne(ctx: ?*anyopaque) bool {
    const n: *usize = @ptrCast(@alignCast(ctx.?));
    n.* += 1;
    return n.* >= 2;
}

fn testAbortAfterTwo(ctx: ?*anyopaque) bool {
    const n: *usize = @ptrCast(@alignCast(ctx.?));
    n.* += 1;
    return n.* >= 3;
}

/// Counts the `rated` events a generation reports.
fn testRatedCounter(event: GenProgressEvent, ctx: ?*anyopaque) void {
    const n: *usize = @ptrCast(@alignCast(ctx.?));
    if (event == .rated) n.* += 1;
}

fn testLastEventRecorder(event: GenProgressEvent, ctx: ?*anyopaque) void {
    const last: *?GenProgressEvent = @ptrCast(@alignCast(ctx.?));
    last.* = event;
}

test "puzzle_gen: a successful attempt ends with its uniqueness outcome, in both carve methods" {
    var out: [81]u8 = undefined;
    var last: ?GenProgressEvent = null;
    var prng = std.Random.DefaultPrng.init(7);
    try PuzzleGen.generateInto(.easy, prng.random(), &out, testLastEventRecorder, @ptrCast(&last));
    try std.testing.expect(last.? == .uniqueness_result);
    try std.testing.expect(last.?.uniqueness_result.unique);
    try std.testing.expectEqual(countGivens(&out), last.?.uniqueness_result.givens);

    last = null;
    try PuzzleGen.generateIntoDigHole(.easy, prng.random(), &out, testLastEventRecorder, @ptrCast(&last));
    try std.testing.expect(last.? == .uniqueness_result);
    try std.testing.expect(last.?.uniqueness_result.unique);
    try std.testing.expectEqual(countGivens(&out), last.?.uniqueness_result.givens);
}

test "puzzle_gen: generateInto default returns legacy fixture line" {
    var out: [81]u8 = undefined;
    var prng = std.Random.DefaultPrng.init(12345);
    try PuzzleGen.generateInto(.default, prng.random(), &out, null, null);
    try std.testing.expectEqualStrings(default_str, &out);
}

test "puzzle_gen: generateInto and dig-hole honor cooperative abort quickly" {
    var out_fast: [81]u8 = undefined;
    var out_dig: [81]u8 = undefined;
    var prng_fast = std.Random.DefaultPrng.init(42);
    var prng_dig = std.Random.DefaultPrng.init(1337);

    PuzzleGen.setPlayAbort(testAbortNow, null);
    const fast = PuzzleGen.generateInto(.easy, prng_fast.random(), &out_fast, null, null);
    try std.testing.expectError(error.GenAborted, fast);

    const dig = PuzzleGen.generateIntoDigHole(.hard, prng_dig.random(), &out_dig, null, null);
    try std.testing.expectError(error.GenAborted, dig);
    try std.testing.expect(PuzzleGen.takePlayAborted());
    PuzzleGen.setPlayAbort(null, null);
}

test "puzzle_gen: reportProgress and play abort paths latch aborted state" {
    var calls: usize = 0;
    PuzzleGen.setPlayAbort(testAbortNow, null);
    try std.testing.expectError(error.GenAborted, reportProgress(testProgressSink, @ptrCast(&calls), .round));
    try std.testing.expect(PuzzleGen.takePlayAborted());

    calls = 0;
    var abort_polls: usize = 0;
    PuzzleGen.setPlayAbort(testAbortAfterOne, @ptrCast(&abort_polls));
    try std.testing.expectError(
        error.GenAborted,
        reportProgress(testProgressSink, @ptrCast(&calls), .{ .attempt = .{ .n = 1, .max = 2 } }),
    );
    try std.testing.expectEqual(@as(usize, 1), calls);
    try std.testing.expect(PuzzleGen.takePlayAborted());
    try std.testing.expect(!PuzzleGen.takePlayAborted());
    PuzzleGen.setPlayAbort(null, null);
}

test "puzzle_gen: reportProgress without callback returns when abort is disabled" {
    PuzzleGen.setPlayAbort(null, null);
    try reportProgress(null, null, .dig_hole);
}

test "puzzle_gen: generateForPlay reports round and exits on cooperative abort" {
    var out: [81]u8 = undefined;
    var rounds: usize = 0;
    var abort_polls: usize = 0;
    PuzzleGen.setPlayProgress(testRoundEventCounter, @ptrCast(&rounds));
    PuzzleGen.setPlayAbort(testAbortAfterTwo, @ptrCast(&abort_polls));
    PuzzleGen.generateForPlay(.hard, &out);
    try std.testing.expect(rounds >= 1);
    try std.testing.expect(PuzzleGen.takePlayAborted());
    PuzzleGen.setPlayProgress(null, null);
    PuzzleGen.setPlayAbort(null, null);
}

test "puzzle_gen: the uniqueness row shows the positions searched once the count is running" {
    var buf: [96]u8 = undefined;
    const running = formatProgressEvent(.{ .uniqueness_check = .{ .givens = 24, .nodes = 3_200_000 } }, &buf).?;
    try std.testing.expect(std.mem.indexOf(u8, running, "3200000") != null);
    try std.testing.expectEqual(@as(u32, 3_200_000), encodeProgressWire(.{ .uniqueness_check = .{ .givens = 24, .nodes = 3_200_000 } }).b);
}
