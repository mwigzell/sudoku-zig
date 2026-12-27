//! GameSnapshot — one draw's worth of state, built by core so no front end works any of it out.

// Board window, cell coordinates, core's region rule, and the engine and Config the builder reads.
const std = @import("std");
const board = @import("board/board.zig");
const cell_module = @import("board/cell.zig");
const conflict = @import("board/conflict.zig");
const event = @import("event.zig");
const game_engine = @import("engine/game_engine.zig");
const config = @import("config.zig");

/// Everything any front end (terminal, web, Android) needs to draw the game once.
pub const GameSnapshot = struct {
    /// The puzzle: values, givens, conflicts, marks.
    board: board.Board.BoardView,
    /// Status line and whether it is news; a null text shows none. A front end that speaks its
    /// status says only a `set` one.
    status: event.Status = event.Status.none,
    /// The selected cell; null when nothing is selected.
    selected: ?event.CellCoord = null,
    /// The selected cell's row, column and box; null when Show Region is off or nothing is selected.
    region: ?board.CellMask = null,
    /// The Pencil switch (the pad's Pencil button); the terminal keeps no switch. It makes a
    /// digit edit a mark instead of filling; it does not show or hide marks.
    is_pencil: bool = false,
    /// The Auto Pencil setting: the marks are the board's candidates with the player's strikes and
    /// additions. Off, the marks are the player's own.
    auto_pencil: bool = false,

    /// Does Hilight Digit mark (row, col)? The board holds the bit.
    pub fn isHilighted(self: GameSnapshot, row: u4, col: u4) bool {
        return self.board.isHilighted(row, col);
    }

    /// Is (row, col) the selected cell?
    pub fn isSelected(self: GameSnapshot, row: u4, col: u4) bool {
        const sel = self.selected orelse return false;
        return sel.row == row and sel.col == col;
    }

    /// Is (row, col) shaded as part of the selected cell's region?
    pub fn inRegion(self: GameSnapshot, row: u4, col: u4) bool {
        const mask = self.region orelse return false;
        return mask & board.cellBit(row, col) != 0;
    }

    /// The marks drawn in every cell, row by row: the one drawing rule, answered for the whole
    /// board in a single pass so no front end derives it.
    ///
    /// Every empty cell draws its marks: with Auto Pencil on the candidates less the player's
    /// strikes plus additions, off the player's own. A cell holding a digit draws none.
    pub fn drawnMarks(self: GameSnapshot) [board.CELL_COUNT]board.MarkSet {
        // Every cell starts with no marks; the loop below fills the ones that draw some.
        var drawn: [board.CELL_COUNT]board.MarkSet = undefined;
        for (&drawn) |*cell_marks| cell_marks.* = 0;
        for (0..board.DIMENSION_SIZE) |r| {
            for (0..board.DIMENSION_SIZE) |c| {
                const row: u4 = @intCast(r);
                const col: u4 = @intCast(c);
                if (self.board.get(row, col) != .zero) continue;
                const idx = @as(usize, @intCast(row)) * board.DIMENSION_SIZE + @as(usize, @intCast(col));
                drawn[idx] = if (self.auto_pencil) self.board.autoMarks(row, col) else self.board.marks(row, col);
            }
        }
        return drawn;
    }
};

/// Build the snapshot for the engine's current game and selection, with this status line;
/// `cfg` is the player's Config (Show Region shades the selected cell's units).
pub fn build(engine: *game_engine.GameEngine, cfg: config.Config, status: event.Status) GameSnapshot {
    const selected = engine.selected();
    return .{
        .board = engine.eventBoard(),
        .status = status,
        .selected = selected,
        .region = if (selected) |sel| (if (cfg.show_region) conflict.unitsMask(sel.row, sel.col) else null) else null,
        .is_pencil = engine.isPencil(),
        .auto_pencil = cfg.auto_pencil,
    };
}

const puzzle_gen = @import("puzzle_gen/mod.zig");
const mark_helper = @import("../test/support/marks.zig");

test "the frame shades the selected cell's row, column and box only while Show Region is on" {
    var cfg = config.Config.default();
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
    try std.testing.expectEqual(@as(?board.CellMask, null), off.region);
}

test "the frame hilights every cell holding the hilighted digit, and no empty cell" {
    var engine = try game_engine.GameEngine.init(puzzle_gen.PuzzleGen.default(), config.Config.default());
    defer engine.deinit();
    const digit = engine.eventBoard().get(0, 0);
    _ = engine.exec(.{ .navigate = .{ .cell = .{ .row = 0, .col = 0 } } });
    const frame = build(&engine, config.Config.default(), game_engine.Status.none);
    for (0..board.DIMENSION_SIZE) |r| {
        for (0..board.DIMENSION_SIZE) |c| {
            const row: u4 = @intCast(r);
            const col: u4 = @intCast(c);
            try std.testing.expectEqual(frame.board.get(row, col) == digit, frame.isHilighted(row, col));
        }
    }
}

test "the frame carries the status line and Pencil; nothing selected shades nothing" {
    var engine = try game_engine.GameEngine.init(puzzle_gen.PuzzleGen.default(), config.Config.default());
    defer engine.deinit();

    const frame = build(&engine, config.Config.default(), game_engine.Status.set("status line 1"));
    try std.testing.expectEqualStrings("status line 1", frame.status.text.?);
    try std.testing.expectEqual(engine.isPencil(), frame.is_pencil);
    try std.testing.expectEqual(@as(?board.CellMask, null), frame.region);
    try std.testing.expect(!frame.isSelected(0, 0));
}

// --- drawn marks -----------------------------------------------------------

/// The default puzzle: A1 (0,0) is a given, C1 (0,2) and B2 (1,1) are empty.
const GIVEN: event.CellCoord = .{ .row = 0, .col = 0 };
const EMPTY: event.CellCoord = .{ .row = 0, .col = 2 };

fn cellIndex(row: u4, col: u4) usize {
    return @as(usize, @intCast(row)) * board.DIMENSION_SIZE + @as(usize, @intCast(col));
}

/// The drawn marks of one cell, as `drawnMarks` reports them.
fn drawnAt(frame: GameSnapshot, row: u4, col: u4) board.MarkSet {
    return frame.drawnMarks()[cellIndex(row, col)];
}

/// A board the player has filled at C1 and marked at B2, with Pencil left off.
fn playedEngine(cfg: config.Config) !game_engine.GameEngine {
    var engine = try game_engine.GameEngine.init(puzzle_gen.PuzzleGen.default(), cfg);
    _ = engine.exec(.{ .fill = .{ .row = EMPTY.row, .col = EMPTY.col, .digit = .five } });
    _ = mark_helper.toggleMark(&engine, 1, 1, .seven);
    // The mark command selects B2; a later command leaves the selection where it is.
    _ = engine.exec(.{ .navigate = .{ .cell = .{ .row = 8, .col = 8 } } });
    return engine;
}

test "drawn marks: Auto Pencil on draws the candidates, less a strike, with Pencil on or off" {
    var cfg = config.Config.default();
    cfg.auto_pencil = true;
    var engine = try game_engine.GameEngine.init(puzzle_gen.PuzzleGen.default(), cfg);
    defer engine.deinit();
    const candidates = engine.eventBoard().candidates(1, 1);

    for ([_]bool{ false, true }) |pencil| {
        engine.setPencil(pencil);
        try std.testing.expectEqual(candidates, drawnAt(build(&engine, cfg, game_engine.Status.none), 1, 1));
    }

    engine.setPencil(true);
    // The lowest candidate: striking it takes exactly that digit off the drawn marks.
    const lowest: u8 = @ctz(candidates) + 1;
    const bit: board.MarkSet = @as(board.MarkSet, 1) << @intCast(lowest - 1);
    _ = engine.exec(.{ .fill = .{ .row = 1, .col = 1, .digit = cell_module.rawToCellValue(lowest) } });
    const struck = drawnAt(build(&engine, cfg, game_engine.Status.none), 1, 1);
    try std.testing.expectEqual(candidates & ~bit, struck);
}

test "drawn marks: a filled cell reports none in every combination" {
    const cfg = config.Config.default();
    var engine = try playedEngine(cfg);
    defer engine.deinit();
    try std.testing.expectEqual(.five, engine.eventBoard().get(EMPTY.row, EMPTY.col));

    for ([_]bool{ true, false }) |auto| for ([_]bool{ true, false }) |pencil| {
        var combo = cfg;
        combo.auto_pencil = auto;
        engine.setPencil(pencil);
        try std.testing.expectEqual(@as(board.MarkSet, 0), drawnAt(build(&engine, combo, game_engine.Status.none), EMPTY.row, EMPTY.col));
        // A given holds a digit too.
        try std.testing.expectEqual(@as(board.MarkSet, 0), drawnAt(build(&engine, combo, game_engine.Status.none), GIVEN.row, GIVEN.col));
    };
}

test "drawn marks: Auto Pencil off draws the player's marks with Pencil on or off" {
    var cfg = config.Config.default();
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
        try std.testing.expectEqual(mark_seven, drawnAt(build(&engine, cfg, game_engine.Status.none), 1, 1));
        // A fresh empty cell has no player's marks.
        try std.testing.expectEqual(@as(board.MarkSet, 0), drawnAt(build(&engine, cfg, game_engine.Status.none), 1, 3));
    }
}
