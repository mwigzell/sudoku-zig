// Backtracking solver over empty cells on a Board copy. Placed digits stay.
// Candidate pruning uses setCell + refreshConflictsForCell — same path as play.
const std = @import("std");
const board = @import("board/board.zig");
const cell = @import("board/cell.zig");

pub const SolveResult = union(enum) {
    solution: [81]u8,
    none,
};

pub const SolveError = error{Conflict};

/// Solve one board; returns one completed grid or `.none` if unsatisfiable.
pub fn solve(b: board.Board) SolveError!SolveResult {
    var work = b;
    work.validate();
    if (work.conflict_bits != 0) return error.Conflict;
    if (search(&work)) return .{ .solution = board.toFlat(work) };
    return .none;
}

/// Count completions up to `limit` (use 2 to test unique-solution puzzles).
pub fn countSolutions(b: board.Board, limit: usize) SolveError!usize {
    return countSolutionsWatched(b, limit, null) catch |err| switch (err) {
        error.Conflict => error.Conflict,
        error.Stopped => unreachable, // no watch, nothing stops the search
    };
}

/// Search nodes between two `Watch.tick` calls: a sparse puzzle can run for minutes, so the
/// watcher hears about it about once a second on a phone.
pub const WATCH_INTERVAL: u64 = 100_000;

/// A long search's progress hook: `tick` gets the nodes visited so far every `interval` nodes
/// (`WATCH_INTERVAL` unless a test shortens it); returning `error.Stopped` abandons the search.
pub const Watch = struct {
    ctx: ?*anyopaque,
    interval: u64 = WATCH_INTERVAL,
    tick: *const fn (ctx: ?*anyopaque, nodes: u64) error{Stopped}!void,
};

pub const CountError = SolveError || error{Stopped};

/// `countSolutions` that reports to `watch` while it searches and can be stopped by it.
pub fn countSolutionsWatched(b: board.Board, limit: usize, watch: ?Watch) CountError!usize {
    var work = b;
    work.validate();
    if (work.conflict_bits != 0) return error.Conflict;
    var run = CountRun{ .limit = limit, .watch = watch };
    try countSearch(&work, &run);
    return run.count;
}

/// Mutable state of one counting search: solutions found, nodes visited, the optional watcher.
const CountRun = struct {
    limit: usize,
    count: usize = 0,
    nodes: u64 = 0,
    watch: ?Watch,

    /// Count one visited node and call the watcher every `Watch.interval` nodes.
    fn visit(self: *CountRun) error{Stopped}!void {
        self.nodes += 1;
        const w = self.watch orelse return;
        if (self.nodes % w.interval != 0) return;
        try w.tick(w.ctx, self.nodes);
    }
};

fn countSearch(work: *board.Board, run: *CountRun) error{Stopped}!void {
    if (run.count >= run.limit) return;
    try run.visit();
    const slot = nextEmptyMRV(work) orelse {
        run.count += 1;
        return;
    };
    var digit: u8 = 1;
    while (digit <= 9) : (digit += 1) {
        const val = cell.rawToCellValue(digit);
        work.setCell(slot.row, slot.col, val) catch unreachable;
        work.refreshConflictsForCell(slot.row, slot.col);
        if (work.isConflicting(slot.idx)) {
            work.setCell(slot.row, slot.col, .zero) catch unreachable;
            work.refreshConflictsForCell(slot.row, slot.col);
            continue;
        }
        try countSearch(work, run);
        work.setCell(slot.row, slot.col, .zero) catch unreachable;
        work.refreshConflictsForCell(slot.row, slot.col);
        if (run.count >= run.limit) return;
    }
}

fn search(work: *board.Board) bool {
    const slot = nextEmptyMRV(work) orelse return true;
    var digit: u8 = 1;
    while (digit <= 9) : (digit += 1) {
        const val = cell.rawToCellValue(digit);
        work.setCell(slot.row, slot.col, val) catch unreachable;
        work.refreshConflictsForCell(slot.row, slot.col);
        if (work.isConflicting(slot.idx)) {
            work.setCell(slot.row, slot.col, .zero) catch unreachable;
            work.refreshConflictsForCell(slot.row, slot.col);
            continue;
        }
        if (search(work)) return true;
        work.setCell(slot.row, slot.col, .zero) catch unreachable;
        work.refreshConflictsForCell(slot.row, slot.col);
    }
    return false;
}

/// Count digits 1–9 that can occupy `(row, col)` without row/col/box clash on a board copy.
/// Used by hint engine-pick to prefer empties with fewer local options (selection only; digit still from `solve`).
pub fn candidateCountForEmptyCell(work: *board.Board, row: u4, col: u4) u8 {
    return candidateCount(work, row, col);
}

fn candidateCount(work: *board.Board, row: u4, col: u4) u8 {
    var n: u8 = 0;
    var digit: u8 = 1;
    while (digit <= 9) : (digit += 1) {
        const val = cell.rawToCellValue(digit);
        work.setCell(row, col, val) catch unreachable;
        work.refreshConflictsForCell(row, col);
        const idx: usize = @as(usize, @intCast(row)) * board.DIMENSION_SIZE + @as(usize, @intCast(col));
        if (!work.isConflicting(idx)) {
            n += 1;
        }
        work.setCell(row, col, .zero) catch unreachable;
        work.refreshConflictsForCell(row, col);
    }
    return n;
}

const SearchSlot = struct { row: u4, col: u4, idx: usize };

fn nextEmptyMRV(work: *board.Board) ?SearchSlot {
    var best: ?SearchSlot = null;
    var best_n: u8 = 10;
    var i: usize = 0;
    while (i < board.CELL_COUNT) : (i += 1) {
        const row: u4 = @intCast(@divTrunc(i, board.DIMENSION_SIZE));
        const col: u4 = @intCast(@mod(i, board.DIMENSION_SIZE));
        if (work.isGiven(row, col)) continue;
        if (work.getCellValue(row, col) != .zero) continue;
        const n = candidateCount(work, row, col);
        if (n < best_n) {
            best_n = n;
            best = .{ .row = row, .col = col, .idx = i };
            if (n <= 1) break;
        }
    }
    return best;
}

const easy = "003020600900305001001806400008102900700000008006708200002609500800203009005010300";
const solution = "483921657967345821251876493548132976729564138136798245372689514814253769695417382";

test "solve fills a known partial to the hardcoded solution" {
    const b = try board.fromPuzzle(easy);
    const result = try solve(b);
    switch (result) {
        .none => return error.TestFailed,
        .solution => |grid| {
            var expected: [81]u8 = undefined;
            for (solution, 0..) |ch, i| expected[i] = ch - '0';
            try std.testing.expectEqual(expected, grid);
        },
    }
}

test "solve returns none when a conflict-free partial has no completion" {
    var line: [81]u8 = @splat('0');
    for (0..8) |c| line[c] = '1' + @as(u8, @intCast(c));
    line[1 * 9 + 8] = '9';
    const b = try board.fromPuzzle(&line);
    const before = board.toFlat(b);
    const result = try solve(b);
    try std.testing.expect(result == .none);
    try std.testing.expectEqual(before, board.toFlat(b));
}

test "solve errors when the board already has a conflict" {
    var line: [81]u8 = @splat('0');
    line[0] = '5';
    line[1] = '5';
    const b = try board.fromPuzzle(&line);
    const before = board.toFlat(b);
    const result = solve(b) catch |err| {
        try std.testing.expectEqual(error.Conflict, err);
        try std.testing.expectEqual(before, board.toFlat(b));
        return;
    };
    _ = result;
    return error.TestFailed;
}

test "countSolutions reports one completion for a well-posed puzzle" {
    const b = try board.fromPuzzle(easy);
    try std.testing.expectEqual(@as(usize, 1), try countSolutions(b, 2));
}

test "countSolutions stops at limit for ambiguous partials" {
    var line: [81]u8 = @splat('0');
    line[0] = '1';
    const b = try board.fromPuzzle(&line);
    const n = try countSolutions(b, 2);
    try std.testing.expect(n >= 2);
}

/// A short interval keeps the watcher test fast; production uses `WATCH_INTERVAL`.
const TEST_INTERVAL: u64 = 100;

/// Test watcher: counts its ticks in `ctx` and stops the search at the second.
fn stopAtSecondTick(ctx: ?*anyopaque, nodes: u64) error{Stopped}!void {
    const ticks: *u64 = @ptrCast(@alignCast(ctx.?));
    ticks.* += 1;
    std.debug.assert(nodes == ticks.* * TEST_INTERVAL); // ticks arrive exactly one interval apart
    if (ticks.* == 2) return error.Stopped;
}

test "a watched count ticks every WATCH_INTERVAL nodes and a Stopped tick abandons the search" {
    var line: [81]u8 = @splat('0');
    line[0] = '1';
    const b = try board.fromPuzzle(&line);
    var ticks: u64 = 0;
    const watch = Watch{ .ctx = &ticks, .interval = TEST_INTERVAL, .tick = stopAtSecondTick };
    try std.testing.expectError(error.Stopped, countSolutionsWatched(b, 1_000_000, watch));
    try std.testing.expectEqual(@as(u64, 2), ticks);
}

test "solve completes the single empty cell of a known grid" {
    const full = "483921657967345821251876493548132976729564138136798245372689514814253769695417382";
    var line: [81]u8 = undefined;
    @memcpy(&line, full);
    line[40] = '0';
    const b = try board.fromPuzzle(&line);
    const result = try solve(b);
    switch (result) {
        .none => return error.TestFailed,
        .solution => |grid| {
            var expected: [81]u8 = undefined;
            for (full, 0..) |ch, i| expected[i] = ch - '0';
            try std.testing.expectEqual(expected, grid);
        },
    }
}
