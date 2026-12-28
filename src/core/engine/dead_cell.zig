// Finds the fill that killed the board: the first player fill, in play order, after which the
// solver finds no completion. Derived from the undo history; nothing here is saved.
const std = @import("std");
const board = @import("../board/board.zig");
const cell = @import("../board/cell.zig");
const event = @import("../event.zig");
const logger = @import("../logger.zig");
const solver = @import("../solver.zig");
const mutation_history = @import("mutation_history.zig");

const log = logger.Logger(.dead_cell);

/// The fill that began the board's present dead stretch: the earliest applied fill, in play order,
/// after which the board has had no solution ever since. A fill that was cleared, reviving the
/// board, is not blamed when a later fill kills it again. Null when the history holds no such fill
/// (a board that was dead when loaded, or whose history a solve cut).
///
/// `current` is the board as it stands with `history.pointer` entries applied. The walk goes
/// backward from it, undoing one cell edit at a time, and stops at the first board that has a
/// solution, so the cost is the length of the dead stretch, not of the whole history. A board
/// with a conflict is not searched, so it neither starts nor ends a dead stretch.
pub fn firstDeadFill(current: board.Board, history: *const mutation_history.MutationHistory) ?event.CellCoord {
    const entries = history.entries.items[0..history.pointer];
    var replay = current;
    var stretch_start: ?event.CellCoord = null;
    var idx = entries.len;
    while (idx > 0) : (idx -= 1) {
        switch (entries[idx - 1]) {
            .cell => |edit| {
                // `replay` is the board right after this edit: a live one ends the stretch.
                switch (verdictOf(replay)) {
                    .alive => return stretch_start,
                    .unsearchable => {},
                    .dead => if (edit.new_value != .zero) {
                        stretch_start = .{ .row = edit.row, .col = edit.col };
                    },
                }
                replay.setCell(edit.row, edit.col, edit.old_value) catch |err| {
                    log.warn("dead fill search stopped, a rewound fill was refused ({s})", .{@errorName(err)});
                    return null;
                };
            },
            .mark => {},
            // The board after a solve is complete, so nothing before it can be the culprit.
            .solve_batch => break,
        }
    }
    return stretch_start;
}

/// What the solver says of a board: a completion exists, none does, or a row, column or box
/// conflict means it is not searched (the warning never speaks of such a board).
const Verdict = enum { alive, dead, unsearchable };

fn verdictOf(b: board.Board) Verdict {
    const solved = solver.solve(b) catch |err| {
        log.info("expected: board not searched ({s})", .{@errorName(err)});
        return .unsearchable;
    };
    return if (solved == .none) .dead else .alive;
}

/// Does the solver find no completion of `b`?
fn killsBoard(b: board.Board) bool {
    return verdictOf(b) == .dead;
}

// Test support: the engine, a puzzle, and the snapshot the front ends read.
const game_engine = @import("game_engine.zig");
const hint_command = @import("hint.zig");
const puzzle_gen = @import("../puzzle_gen/mod.zig");
const config = @import("../config.zig");
const snapshot_mod = @import("../snapshot.zig");

/// A fill a test plays: the cell and the digit.
const Fill = struct {
    row: u4,
    col: u4,
    digit: cell.CellValue,

    /// Plays this fill on `engine` and returns the event the player would see.
    fn play(self: Fill, engine: *game_engine.GameEngine) game_engine.Event {
        return engine.exec(.{ .fill = .{ .row = self.row, .col = self.col, .digit = self.digit } });
    }

    /// Index of this fill's cell in reading order.
    fn index(self: Fill) usize {
        return @as(usize, self.row) * board.DIMENSION_SIZE + self.col;
    }
};

/// Does `digit` fit (row, col) of `b` with no conflict, and leave the board with no solution?
fn leavesBoardDead(b: board.Board, row: u4, col: u4, digit: cell.CellValue) bool {
    var trial = b;
    trial.setCell(row, col, digit) catch |err| {
        log.info("expected: digit not placed in test search ({s})", .{@errorName(err)});
        return false;
    };
    trial.validate();
    return trial.conflict_bits == 0 and killsBoard(trial);
}

/// The first empty cell at or after `from_idx` and a digit that fits it yet leaves the board dead.
fn findKillingFill(engine: *game_engine.GameEngine, from_idx: usize) ?Fill {
    for (from_idx..board.CELL_COUNT) |idx| {
        const row: u4 = @intCast(idx / board.DIMENSION_SIZE);
        const col: u4 = @intCast(idx % board.DIMENSION_SIZE);
        if (engine.state.board.asView().get(row, col) != .zero) continue;
        for (1..board.DIMENSION_SIZE + 1) |d| {
            const digit: cell.CellValue = @fromBackingInt(@intCast(d));
            if (leavesBoardDead(engine.state.board, row, col, digit)) {
                return .{ .row = row, .col = col, .digit = digit };
            }
        }
    }
    return null;
}

/// The mark a front end would draw for `engine` under `cfg`.
fn markShown(engine: *game_engine.GameEngine, cfg: config.Config) ?event.CellCoord {
    const snapshot = snapshot_mod.build(engine, cfg, game_engine.Status.none);
    return snapshot.deadCell();
}

/// `actual` is a mark on the cell of `expected`.
fn expectMarkOn(expected: Fill, actual: ?event.CellCoord) !void {
    const shown = actual orelse return error.TestFailed;
    try std.testing.expectEqual(expected.row, shown.row);
    try std.testing.expectEqual(expected.col, shown.col);
}

/// `status` carries core's sentence naming the cell of `culprit`.
fn expectNamesFill(status: ?[]const u8, culprit: Fill) !void {
    var label: [2]u8 = undefined;
    const cell_label = board.formatCellLabel(&label, culprit.row, culprit.col);
    var expected: [96]u8 = undefined;
    const sentence = try std.fmt.bufPrint(&expected, hint_command.DEAD_FILL_FMT, .{cell_label});
    const text = status orelse return error.TestFailed;
    try std.testing.expect(std.mem.indexOf(u8, text, sentence) != null);
}

test "the first fill after which the board has no solution is named; later fills are not" {
    var engine = try game_engine.GameEngine.init(puzzle_gen.PuzzleGen.default(), config.Config.default());
    defer engine.deinit();
    const killer = findKillingFill(&engine, 0) orelse return error.TestFailed;
    _ = killer.play(&engine);

    const found = firstDeadFill(engine.state.board, &engine.state.history);
    try expectMarkOn(killer, found);
}

test "the engine names the killing fill with the warning, drops it when another status replaces it" {
    var cfg = config.Config.default();
    cfg.warn_solvability = true;
    var engine = try game_engine.GameEngine.init(puzzle_gen.PuzzleGen.default(), cfg);
    defer engine.deinit();
    const killer = findKillingFill(&engine, 0) orelse return error.TestFailed;
    _ = killer.play(&engine);
    try expectMarkOn(killer, markShown(&engine, cfg));

    cfg.warn_solvability = false;
    try std.testing.expectEqual(@as(?event.CellCoord, null), markShown(&engine, cfg));

    _ = engine.exec(.undo);
    cfg.warn_solvability = true;
    try std.testing.expectEqual(@as(?event.CellCoord, null), markShown(&engine, cfg));

    // Redo back onto the dead board raises the warning again, and the mark with it.
    _ = engine.exec(.redo);
    try expectMarkOn(killer, markShown(&engine, cfg));
}

test "the warning names the killing cell in words, and a later fill still names the first" {
    var cfg = config.Config.default();
    cfg.warn_solvability = true;
    var engine = try game_engine.GameEngine.init(puzzle_gen.PuzzleGen.default(), cfg);
    defer engine.deinit();
    const killer = findKillingFill(&engine, 0) orelse return error.TestFailed;
    const killing_event = killer.play(&engine);
    try expectNamesFill(killing_event.ok.status.text, killer);

    // The board is already dead, so the next fill that fits is a later one: the culprit stays the first.
    const later = findKillingFill(&engine, killer.index() + 1) orelse return error.TestFailed;
    const later_event = later.play(&engine);
    try expectNamesFill(later_event.ok.status.text, killer);
}

test "a killing fill that was cleared is not blamed when a later fill kills the board again" {
    var cfg = config.Config.default();
    cfg.warn_solvability = true;
    var engine = try game_engine.GameEngine.init(puzzle_gen.PuzzleGen.default(), cfg);
    defer engine.deinit();
    // Two different cells each kill the board alone: the first is filled and cleared, the second filled.
    const first = findKillingFill(&engine, 0) orelse return error.TestFailed;
    _ = first.play(&engine);
    _ = engine.exec(.{ .clear = .{ .row = first.row, .col = first.col } });
    const second = findKillingFill(&engine, first.index() + 1) orelse return error.TestFailed;
    _ = second.play(&engine);

    try expectMarkOn(second, markShown(&engine, cfg));
}

test "a live board has no dead fill" {
    var engine = try game_engine.GameEngine.init(puzzle_gen.PuzzleGen.default(), config.Config.default());
    defer engine.deinit();
    try std.testing.expectEqual(@as(?event.CellCoord, null), firstDeadFill(engine.state.board, &engine.state.history));
}
