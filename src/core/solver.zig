// Backtracking solver over the empty cells of a board. Placed digits stay.
// The search runs on a `Grid` of digit masks per row, column and box; the Board is read once, to start.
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
    var grid = Grid.init(work);
    if (search(&grid)) return .{ .solution = grid.values };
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
    var grid = Grid.init(work);
    var run = CountRun{ .limit = limit, .watch = watch };
    try countSearch(&grid, &run);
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

const DIM: usize = board.DIMENSION_SIZE;
const BOX: usize = board.BOX_DIMENSION;

/// Nine digit bits, bit `d - 1` for digit `d`: a cell's open candidates, or the digits a unit holds.
const ALL_DIGITS: u16 = (1 << DIM) - 1;

/// The search's own copy of a board: each cell's digit (0 empty) and, per row, column and box, the
/// digits already placed in it as a bit mask. A cell's candidates are what its three units lack, read
/// from three integers, so a trial placement edits two array slots and rescans nothing.
const Grid = struct {
    values: [board.CELL_COUNT]u8,
    rows: [DIM]u16 = @splat(0),
    cols: [DIM]u16 = @splat(0),
    boxes: [DIM]u16 = @splat(0),

    /// The grid of `b`, holding the digits it has placed.
    fn init(b: board.Board) Grid {
        var grid = Grid{ .values = board.toFlat(b) };
        for (grid.values, 0..) |digit, idx| {
            if (digit != 0) grid.mark(idx, digitBit(digit));
        }
        return grid;
    }

    /// The box (0 to 8, row-major) that cell `idx` sits in.
    fn boxOf(idx: usize) usize {
        return (idx / DIM / BOX) * BOX + (idx % DIM) / BOX;
    }

    /// Set or clear `bit` in the three units of cell `idx`; one body for place and lift.
    fn mark(self: *Grid, idx: usize, bit: u16) void {
        self.rows[idx / DIM] ^= bit;
        self.cols[idx % DIM] ^= bit;
        self.boxes[boxOf(idx)] ^= bit;
    }

    /// The digits that fit empty cell `idx`: those none of its row, column and box holds.
    fn candidates(self: *const Grid, idx: usize) u16 {
        const placed = self.rows[idx / DIM] | self.cols[idx % DIM] | self.boxes[boxOf(idx)];
        return ALL_DIGITS & ~placed;
    }

    /// Put `digit` in empty cell `idx`.
    fn place(self: *Grid, idx: usize, digit: u8) void {
        self.values[idx] = digit;
        self.mark(idx, digitBit(digit));
    }

    /// Empty cell `idx` again, after `place` put `digit` there.
    fn lift(self: *Grid, idx: usize, digit: u8) void {
        self.values[idx] = 0;
        self.mark(idx, digitBit(digit));
    }

    /// The empty cell with the fewest candidates, the first such in board order; null when none is empty.
    /// A cell with one candidate or none ends the scan, as nothing can beat it.
    fn mostConstrained(self: *const Grid) ?Slot {
        var best: ?Slot = null;
        var best_count: u8 = DIM + 1;
        for (self.values, 0..) |digit, idx| {
            if (digit != 0) continue;
            const open = self.candidates(idx);
            const count: u8 = @popCount(open);
            if (count >= best_count) continue;
            best_count = count;
            best = .{ .idx = idx, .candidates = open };
            if (count <= 1) break;
        }
        return best;
    }
};

/// The cell a search branches on, with the digits it may try there.
const Slot = struct { idx: usize, candidates: u16 };

/// Bit for digit `digit` (1 to 9).
fn digitBit(digit: u8) u16 {
    return @as(u16, 1) << @intCast(digit - 1);
}

/// Take the lowest digit out of `open` and return it (1 to 9); `open` must not be empty.
fn takeDigit(open: *u16) u8 {
    const digit: u8 = @intCast(@ctz(open.*) + 1);
    open.* &= open.* - 1;
    return digit;
}

fn countSearch(grid: *Grid, run: *CountRun) error{Stopped}!void {
    if (run.count >= run.limit) return;
    try run.visit();
    const slot = grid.mostConstrained() orelse {
        run.count += 1;
        return;
    };
    var open = slot.candidates;
    while (open != 0) {
        const digit = takeDigit(&open);
        grid.place(slot.idx, digit);
        try countSearch(grid, run);
        grid.lift(slot.idx, digit);
        if (run.count >= run.limit) return;
    }
}

/// Search for one completion; on success the grid holds it.
fn search(grid: *Grid) bool {
    const slot = grid.mostConstrained() orelse return true;
    var open = slot.candidates;
    while (open != 0) {
        const digit = takeDigit(&open);
        grid.place(slot.idx, digit);
        if (search(grid)) return true;
        grid.lift(slot.idx, digit);
    }
    return false;
}

/// Count digits 1–9 that can occupy `(row, col)` without row/col/box clash.
/// Used by hint engine-pick to prefer empties with fewer local options (selection only; digit still from `solve`).
pub fn candidateCountForEmptyCell(work: *const board.Board, row: u4, col: u4) u8 {
    return @popCount(work.candidates(row, col));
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

/// The benchmark board: about 24 givens, rated hard, slow for a plain search.
const BENCH_LINE = "800340000000000000040000270350100000000003500079200100007002900000030060000460005";

/// One empty cell's verdicts: for each digit 1 to 9 put into that cell, `c` when it clashes with a
/// peer, `s` when a completion exists, `n` when none does.
fn sweepCell(base: board.Board, idx: usize) [9]u8 {
    var verdicts: [9]u8 = undefined;
    const row: u4 = @intCast(idx / board.DIMENSION_SIZE);
    const col: u4 = @intCast(idx % board.DIMENSION_SIZE);
    for (&verdicts, 1..) |*verdict, digit| {
        var b = base;
        b.setCell(row, col, cell.rawToCellValue(@intCast(digit))) catch unreachable;
        const result = solve(b) catch {
            verdict.* = 'c';
            continue;
        };
        verdict.* = if (result == .none) 'n' else 's';
    }
    return verdicts;
}

/// What the solver said of every digit put into every empty cell of the benchmark board, one row per
/// empty cell in board order. The puzzle is well posed, so each row holds exactly one `s`: the
/// digit of its solution.
const BENCH_VERDICTS =
    \\nscccnccn
    \\nnccsnccc
    \\ncccnnscn
    \\cccccsccc
    \\scccncccn
    \\nccccnccs
    \\nnccnnscn
    \\snnccnccn
    \\nnncnsccc
    \\ccccnnnns
    \\nsccncnnn
    \\ncccnnnsn
    \\ccsncncnc
    \\ncnnsccnn
    \\ncnscncnn
    \\ncccnnccs
    \\ncscnnccc
    \\ccccsncnn
    \\scccnccnn
    \\ncccnscnn
    \\ncnccncsn
    \\cscncncnc
    \\ccccccsnn
    \\cccscnnnn
    \\cccncnnsc
    \\cncncccns
    \\cncncsnnn
    \\sncncnccc
    \\nncccncsc
    \\nncscncnc
    \\cccccsnnn
    \\ccccccnns
    \\cscncccnn
    \\cncncnsnn
    \\cccncsccc
    \\ccccnccsc
    \\cccnsncnc
    \\ccnscccnc
    \\ccsncncnc
    \\nccsnnccc
    \\ncnccscnc
    \\ccccnccsc
    \\ncccsccnc
    \\ncsncccnc
    \\scnncccnc
    \\nncnscccn
    \\nncccccns
    \\nncnnccsc
    \\ccccncsnn
    \\scccncnnn
    \\cccsccnnc
    \\nscnccnnc
    \\nsccccccn
    \\nnsccccnn
    \\snnccccnc
    \\ncccccnns
    \\ccncccsnc
    \\nnnccccsc
;

test "every digit in every empty cell of the benchmark board gets the verdict it always had" {
    const base = try board.fromPuzzle(BENCH_LINE);
    const before = board.toFlat(base);
    var rows = std.mem.splitScalar(u8, BENCH_VERDICTS, '\n');
    for (BENCH_LINE, 0..) |ch, idx| {
        if (ch != '0') continue;
        const expected = rows.next() orelse return error.TestFailed;
        try std.testing.expectEqualStrings(expected, &sweepCell(base, idx));
    }
    try std.testing.expectEqual(@as(?[]const u8, null), rows.next());
    try std.testing.expectEqual(before, board.toFlat(base)); // the sweep leaves the board as it found it
}
