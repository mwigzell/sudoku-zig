//! GameSnapshot — one draw's worth of state, built by core so no front end works any of it out.

// Board window, cell coordinates, core's region, clear and fill rules, and the engine and Config the builder reads.
const std = @import("std");
const board = @import("board/board.zig");
const cell_module = @import("board/cell.zig");
const conflict = @import("board/conflict.zig");
const cell_label = @import("cell_label.zig");
const clear_command = @import("engine/clear.zig");
const fill_command = @import("engine/fill.zig");
const event = @import("event.zig");
const game_engine = @import("engine/game_engine.zig");
const state_mod = @import("engine/state.zig");
const config_mod = @import("config.zig");
const stopwatch_mod = @import("stopwatch.zig");
const legend_mod = @import("renderer/legend.zig");
const save_handle_mod = @import("save_handle.zig");
const save_defaults = @import("save_defaults.zig");

/// Everything any front end (terminal, web, Android) needs to draw the game once. It reads the
/// engine's `State` and keeps a copy of the player's Config; a front end calls its methods and
/// never sees either. It is a view: it is good until the engine next changes.
pub const GameSnapshot = struct {
    /// The engine's game state, read-only; no front end reaches through it.
    _state: *const state_mod.State,
    /// The player's Config as of the build; `config()` hands out a copy.
    _cfg: config_mod.Config,
    /// Status line and whether it is news; a null text shows none.
    _status: event.Status,
    /// The stopwatch's clock reading at the build, so every read of the time agrees.
    _now_ms: u64,
    /// Which commands the game state offers, worked out by the engine at the build.
    _legend: legend_mod.Legend,
    /// The name of the file the game is bound to; null for a game with none. Set with `withFile`.
    _file_name: ?[]const u8 = null,

    /// The board the snapshot draws.
    fn view(self: GameSnapshot) board.Board.BoardView {
        return self._state.board.asView();
    }

    /// The digit in (row, col); `.zero` when the cell is empty.
    pub fn value(self: GameSnapshot, row: u4, col: u4) cell_module.CellValue {
        return self.view().get(row, col);
    }

    /// Is (row, col) a puzzle clue?
    pub fn isGiven(self: GameSnapshot, row: u4, col: u4) bool {
        return self.view().isGiven(row, col);
    }

    /// Does (row, col) repeat a digit in its row, column or box?
    pub fn isConflicting(self: GameSnapshot, row: u4, col: u4) bool {
        return self.view().isConflictingRowCol(row, col);
    }

    /// Does Hilight Digit mark (row, col)? The board holds the bit.
    pub fn isHilighted(self: GameSnapshot, row: u4, col: u4) bool {
        return self.view().isHilighted(row, col);
    }

    /// Is (row, col) the selected cell?
    pub fn isSelected(self: GameSnapshot, row: u4, col: u4) bool {
        const sel = self._state.selected orelse return false;
        return sel.row == row and sel.col == col;
    }

    /// Is (row, col) shaded as part of the selected cell's region? The region is the selected
    /// cell's row, column and box, and only while Show Region is on.
    pub fn inRegion(self: GameSnapshot, row: u4, col: u4) bool {
        const sel = self._state.selected orelse return false;
        if (!self._cfg.show_region) return false;
        return conflict.unitsMask(sel.row, sel.col) & board.cellBit(row, col) != 0;
    }

    /// The marks drawn in (row, col): the one drawing rule, so no front end derives it.
    ///
    /// An empty cell draws its marks: with Auto Pencil on the candidates less the player's
    /// strikes plus additions, off the player's own. A cell holding a digit draws none.
    pub fn marks(self: GameSnapshot, row: u4, col: u4) board.MarkSet {
        const v = self.view();
        if (v.get(row, col) != .zero) return 0;
        return if (self._cfg.auto_pencil) v.autoMarks(row, col) else v.marks(row, col);
    }

    /// Does core's Clear rule allow clearing (row, col)?
    pub fn canClear(self: GameSnapshot, row: u4, col: u4) bool {
        return clear_command.canClear(self.view(), row, col);
    }

    /// Does core's fill rule allow filling (row, col)?
    pub fn canFill(self: GameSnapshot, row: u4, col: u4) bool {
        return fill_command.canFill(self.view(), row, col);
    }

    /// What (row, col) shows, as the facts its spoken label states.
    pub fn cellFacts(self: GameSnapshot, row: u4, col: u4) cell_label.CellFacts {
        return .{
            .row = row,
            .col = col,
            .value = @backingInt(self.value(row, col)),
            .given = self.isGiven(row, col),
            .conflict = self.isConflicting(row, col),
            .selected = self.isSelected(row, col),
            .in_region = self.inRegion(row, col),
            .hilight = self.isHilighted(row, col),
            .marks = self.marks(row, col),
        };
    }

    /// The selected cell; null when nothing is selected.
    pub fn selected(self: GameSnapshot) ?event.CellCoord {
        return self._state.selected;
    }

    /// The fill that killed the board, while Solvability Warnings are on and the warning shows;
    /// null otherwise. Core decides it; every front end only draws the mark.
    pub fn deadCell(self: GameSnapshot) ?event.CellCoord {
        if (!self._cfg.warn_solvability) return null;
        return self._state.dead_cell;
    }

    /// Is (row, col) the fill `deadCell` names?
    pub fn isDeadCell(self: GameSnapshot, row: u4, col: u4) bool {
        const dead = self.deadCell() orelse return false;
        return dead.row == row and dead.col == col;
    }

    /// The Pencil switch (the pad's Pencil button); the terminal keeps no switch. It makes a
    /// digit edit a mark instead of filling; it does not show or hide marks.
    pub fn isPencil(self: GameSnapshot) bool {
        return self._state.is_pencil;
    }

    /// The digits with nothing left to place, as a mask (bit k = digit k + 1): the pad greys these keys.
    pub fn completeDigits(self: GameSnapshot) u32 {
        return self._state.board.completeDigits();
    }

    /// The status line and whether it is news; a null text shows none. A front end that speaks
    /// its status says only a `set` one.
    pub fn status(self: GameSnapshot) event.Status {
        return self._status;
    }

    /// This snapshot with its status line's life changed and its words kept: a replaced game's
    /// line is news (`set`), whatever the old one was.
    pub fn withLife(self: GameSnapshot, life: event.StatusLife) GameSnapshot {
        var copy = self;
        copy._status.life = life;
        return copy;
    }

    /// This snapshot labelled with the game's file; null means the game has none.
    pub fn withFile(self: GameSnapshot, file: ?save_handle_mod.SaveHandle) GameSnapshot {
        var copy = self;
        copy._file_name = if (file) |handle| handle.displayName() else null;
        return copy;
    }

    /// The name to show for the game's file: its base name, or core's word for a game with none.
    pub fn fileLabel(self: GameSnapshot) []const u8 {
        return self._file_name orelse save_defaults.UNSAVED_FILE_LABEL;
    }

    /// The commands this game state offers, as of the build.
    pub fn legend(self: GameSnapshot) legend_mod.Legend {
        return self._legend;
    }

    /// The stopwatch as of the build: the time, its label and whether it counts.
    pub fn stopwatch(self: GameSnapshot) stopwatch_mod.View {
        return stopwatch_mod.View.of(self._state.stopwatch, self._now_ms);
    }

    /// A copy of the player's Config as of the build.
    pub fn config(self: GameSnapshot) config_mod.Config {
        return self._cfg;
    }
};

/// Build the snapshot for the engine's current game, with this Config and status line.
pub fn build(engine: *const game_engine.GameEngine, cfg: config_mod.Config, status: event.Status) GameSnapshot {
    return .{
        ._state = &engine.state,
        ._cfg = cfg,
        ._status = status,
        ._now_ms = engine.clock.now(),
        ._legend = engine.getLegend(cfg.auto_save),
    };
}

const puzzle_gen = @import("puzzle_gen/mod.zig");
const mark_helper = @import("../test/support/marks.zig");

test "the snapshot shades the selected cell's row, column and box only while Show Region is on" {
    var cfg = config_mod.Config.default();
    cfg.show_region = true;
    var engine = try game_engine.GameEngine.init(puzzle_gen.PuzzleGen.default(), cfg);
    defer engine.deinit();

    engine.setSelected(.{ .row = 4, .col = 4 });
    const on = build(&engine, cfg, game_engine.Status.none);
    try std.testing.expect(on.isSelected(4, 4));
    try std.testing.expect(on.inRegion(4, 0));
    try std.testing.expect(on.inRegion(0, 4));
    try std.testing.expect(on.inRegion(3, 3));
    try std.testing.expect(!on.inRegion(0, 0));

    cfg.show_region = false;
    const off = build(&engine, cfg, game_engine.Status.none);
    try std.testing.expect(off.isSelected(4, 4));
    try std.testing.expect(!off.inRegion(4, 0));
}

test "the snapshot hilights every cell holding the hilighted digit, and no empty cell" {
    var engine = try game_engine.GameEngine.init(puzzle_gen.PuzzleGen.default(), config_mod.Config.default());
    defer engine.deinit();
    const digit = engine.eventBoard().get(0, 0);
    _ = engine.exec(.{ .navigate = .{ .cell = .{ .row = 0, .col = 0 } } });
    const snapshot = build(&engine, config_mod.Config.default(), game_engine.Status.none);
    for (0..board.DIMENSION_SIZE) |r| {
        for (0..board.DIMENSION_SIZE) |c| {
            const row: u4 = @intCast(r);
            const col: u4 = @intCast(c);
            try std.testing.expectEqual(snapshot.value(row, col) == digit, snapshot.isHilighted(row, col));
        }
    }
}

test "the snapshot's file label is the bound file's name, or core's word for no file" {
    var engine = try game_engine.GameEngine.init(puzzle_gen.PuzzleGen.default(), config_mod.Config.default());
    defer engine.deinit();
    const bare = build(&engine, config_mod.Config.default(), game_engine.Status.none);
    try std.testing.expectEqualStrings(save_defaults.UNSAVED_FILE_LABEL, bare.fileLabel());

    const bound = bare.withFile(save_handle_mod.SaveHandle.other("/docs/game.sud"));
    try std.testing.expectEqualStrings("game.sud", bound.fileLabel());
    try std.testing.expectEqualStrings(save_defaults.UNSAVED_FILE_LABEL, bound.withFile(null).fileLabel());
}

test "the snapshot carries the status line and Pencil; nothing selected shades nothing" {
    var engine = try game_engine.GameEngine.init(puzzle_gen.PuzzleGen.default(), config_mod.Config.default());
    defer engine.deinit();

    const snapshot = build(&engine, config_mod.Config.default(), game_engine.Status.set("status line 1"));
    try std.testing.expectEqualStrings("status line 1", snapshot.status().text.?);
    try std.testing.expectEqual(engine.isPencil(), snapshot.isPencil());
    try std.testing.expectEqual(@as(?event.CellCoord, null), snapshot.selected());
    try std.testing.expect(!snapshot.isSelected(0, 0));
    try std.testing.expect(!snapshot.inRegion(0, 0));
}

// --- drawn marks -----------------------------------------------------------

/// The default puzzle: A1 (0,0) is a given, C1 (0,2) and B2 (1,1) are empty.
const GIVEN: event.CellCoord = .{ .row = 0, .col = 0 };
const EMPTY: event.CellCoord = .{ .row = 0, .col = 2 };

/// A board the player has filled at C1 and marked at B2, with Pencil left off.
fn playedEngine(cfg: config_mod.Config) !game_engine.GameEngine {
    var engine = try game_engine.GameEngine.init(puzzle_gen.PuzzleGen.default(), cfg);
    _ = engine.exec(.{ .fill = .{ .row = EMPTY.row, .col = EMPTY.col, .digit = .five } });
    _ = mark_helper.toggleMark(&engine, 1, 1, .seven);
    // The mark command selects B2; a later command leaves the selection where it is.
    _ = engine.exec(.{ .navigate = .{ .cell = .{ .row = 8, .col = 8 } } });
    return engine;
}

test "drawn marks: Auto Pencil on draws the candidates, less a strike, with Pencil on or off" {
    var cfg = config_mod.Config.default();
    cfg.auto_pencil = true;
    var engine = try game_engine.GameEngine.init(puzzle_gen.PuzzleGen.default(), cfg);
    defer engine.deinit();
    const candidates = engine.eventBoard().candidates(1, 1);

    for ([_]bool{ false, true }) |pencil| {
        engine.setPencil(pencil);
        try std.testing.expectEqual(candidates, build(&engine, cfg, game_engine.Status.none).marks(1, 1));
    }

    engine.setPencil(true);
    // The lowest candidate: striking it takes exactly that digit off the drawn marks.
    const lowest: u8 = @ctz(candidates) + 1;
    const bit: board.MarkSet = @as(board.MarkSet, 1) << @intCast(lowest - 1);
    _ = engine.exec(.{ .fill = .{ .row = 1, .col = 1, .digit = cell_module.rawToCellValue(lowest) } });
    const struck = build(&engine, cfg, game_engine.Status.none).marks(1, 1);
    try std.testing.expectEqual(candidates & ~bit, struck);
}

test "drawn marks: a filled cell reports none in every combination" {
    const cfg = config_mod.Config.default();
    var engine = try playedEngine(cfg);
    defer engine.deinit();
    try std.testing.expectEqual(.five, engine.eventBoard().get(EMPTY.row, EMPTY.col));

    for ([_]bool{ true, false }) |auto| for ([_]bool{ true, false }) |pencil| {
        var combo = cfg;
        combo.auto_pencil = auto;
        engine.setPencil(pencil);
        try std.testing.expectEqual(@as(board.MarkSet, 0), build(&engine, combo, game_engine.Status.none).marks(EMPTY.row, EMPTY.col));
        // A given holds a digit too.
        try std.testing.expectEqual(@as(board.MarkSet, 0), build(&engine, combo, game_engine.Status.none).marks(GIVEN.row, GIVEN.col));
    };
}

test "drawn marks: Auto Pencil off draws the player's marks with Pencil on or off" {
    var cfg = config_mod.Config.default();
    cfg.auto_pencil = false;
    var engine = try playedEngine(cfg);
    defer engine.deinit();
    // B2 holds the player's mark and is not the selected cell.
    const selected = engine.selected().?;
    try std.testing.expect(selected.row != 1 or selected.col != 1);

    const mark_seven: board.MarkSet = @as(board.MarkSet, 1) << @intCast(board.markPlane(.seven));
    try std.testing.expectEqual(mark_seven, engine.eventBoard().marks(1, 1));
    for ([_]bool{ false, true }) |pencil| {
        engine.setPencil(pencil);
        try std.testing.expectEqual(mark_seven, build(&engine, cfg, game_engine.Status.none).marks(1, 1));
        // A fresh empty cell has no player's marks.
        try std.testing.expectEqual(@as(board.MarkSet, 0), build(&engine, cfg, game_engine.Status.none).marks(1, 3));
    }
}

test "a snapshot answers each cell's facts and rules, and carries its Config and status" {
    var cfg = config_mod.Config.default();
    cfg.show_region = true;
    var engine = try game_engine.GameEngine.init(puzzle_gen.PuzzleGen.default(), cfg);
    defer engine.deinit();
    engine.setSelected(.{ .row = 0, .col = 2 });

    const snap = build(&engine, cfg, game_engine.Status.set("status line 1"));
    // A1 is a given: it holds its digit and cannot be cleared or filled.
    try std.testing.expect(snap.isGiven(0, 0));
    try std.testing.expect(snap.value(0, 0) != .zero);
    try std.testing.expect(!snap.canClear(0, 0));
    try std.testing.expect(!snap.canFill(0, 0));
    // C1 is empty and selected: it can be filled, and A1 shares its row.
    try std.testing.expect(snap.canFill(0, 2));
    const facts = snap.cellFacts(0, 2);
    try std.testing.expect(facts.selected);
    try std.testing.expectEqual(@as(u8, 0), facts.value);
    try std.testing.expect(snap.cellFacts(0, 0).in_region);
    // The Config is a copy, and a replaced game's line can be made news.
    try std.testing.expect(snap.config().show_region);
    const kept = snap.withLife(.preserve).status();
    try std.testing.expectEqual(event.StatusLife.preserve, kept.life);
    try std.testing.expectEqualStrings("status line 1", kept.text.?);
}
