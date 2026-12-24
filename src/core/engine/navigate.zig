// Navigate: moves the selection to a named cell or one move from the selected cell. Core resolves
// the target cell, so no front end works out cells; the result is the same selection event a
// select ends in.
const std = @import("std");
const game_engine = @import("game_engine.zig");
const command = @import("../command.zig");
const cell = @import("../board/cell.zig");
const event_mod = @import("../event.zig");
const puzzle_gen = @import("../puzzle_gen/mod.zig");
const config = @import("../config.zig");

/// Cells per side of the board.
const SIDE: i16 = 9;
/// Cells per side of a box: a box jump moves by this much.
const BOX_SIDE: i16 = 3;
/// The cell a direction starts from when nothing is selected.
const START: event_mod.CellCoord = .{ .row = 0, .col = 0 };

/// Execute `navigate`. A lit hilight is modal: a cell or `none` only ends it, a move ends it and
/// moves. With none lit, a cell selects it (or deselects it when already selected), a move goes
/// from the selection (A1 when none) and `none` does nothing. A move past the edge stays put.
pub fn execute(engine: *game_engine.GameEngine, data: command.NavigateData) game_engine.Event {
    const lit_digit = engine.state.board.hilightedDigit();
    engine.state.board.clearHilight();
    return switch (data) {
        .cell => |c| if (lit_digit) |d| dismissed(engine, d) else toggled(engine, c),
        .move => |m| {
            const target = if (engine.selected()) |from| moved(from, m) else START;
            return engine.selectionEvent(target, lit_digit);
        },
        .none => if (lit_digit) |d| dismissed(engine, d) else engine.unchanged(),
    };
}

/// A hilight ended with the selection untouched: say which digit it was.
fn dismissed(engine: *game_engine.GameEngine, digit: cell.CellValue) game_engine.Event {
    _ = engine.unchanged();
    engine.appendPendingStatusFmt(game_engine.DISMISSED_FMT, .{@backingInt(digit)});
    return engine.finishOkEvent(engine.eventBoard(), false, null);
}

/// Select the cell, or deselect it when it is the selected one.
fn toggled(engine: *game_engine.GameEngine, c: command.SelectData) game_engine.Event {
    const target: event_mod.CellCoord = .{ .row = c.row, .col = c.col };
    const selected = engine.selected();
    const already = selected != null and selected.?.row == c.row and selected.?.col == c.col;
    return engine.selectionEvent(if (already) null else target, null);
}

/// The cell one move from `from`, or `from` itself when the move would leave the board.
fn moved(from: event_mod.CellCoord, m: command.MoveData) event_mod.CellCoord {
    const step: i16 = if (m.unit == .box) BOX_SIDE else 1;
    var row: i16 = from.row;
    var col: i16 = from.col;
    switch (m.direction) {
        .up => row -= step,
        .down => row += step,
        .left => col -= step,
        .right => col += step,
    }
    if (row < 0 or row >= SIDE or col < 0 or col >= SIDE) return from;
    return .{ .row = @intCast(row), .col = @intCast(col) };
}

// ---------------------------------------------------------------------------
// Tests (co-located)
// ---------------------------------------------------------------------------

fn testEngine() !game_engine.GameEngine {
    return game_engine.GameEngine.init(puzzle_gen.PuzzleGen.default(), config.Config.default());
}

fn go(engine: *game_engine.GameEngine, direction: command.Direction, unit: command.MoveUnit) game_engine.Event {
    return engine.exec(.{ .navigate = .{ .move = .{ .direction = direction, .unit = unit } } });
}

fn expectSelected(engine: *const game_engine.GameEngine, row: u4, col: u4) !void {
    const expected: ?event_mod.CellCoord = .{ .row = row, .col = col };
    try std.testing.expectEqual(expected, engine.selected());
}

test "down from a selected cell selects the cell below" {
    var engine = try testEngine();
    defer engine.deinit();
    _ = engine.exec(.{ .navigate = .{ .cell = .{ .row = 4, .col = 4 } } });
    _ = go(&engine, .down, .cell);
    try expectSelected(&engine, 5, 4);
}

test "each direction moves one cell" {
    var engine = try testEngine();
    defer engine.deinit();
    _ = engine.exec(.{ .navigate = .{ .cell = .{ .row = 4, .col = 4 } } });
    _ = go(&engine, .up, .cell);
    try expectSelected(&engine, 3, 4);
    _ = go(&engine, .left, .cell);
    try expectSelected(&engine, 3, 3);
    _ = go(&engine, .right, .cell);
    try expectSelected(&engine, 3, 4);
}

test "a move at the edge stays on the edge and still says the cell" {
    var engine = try testEngine();
    defer engine.deinit();
    _ = engine.exec(.{ .navigate = .{ .cell = .{ .row = 0, .col = 8 } } });
    const result = go(&engine, .up, .cell);
    try expectSelected(&engine, 0, 8);
    var buf: [32]u8 = undefined;
    const expected = try std.fmt.bufPrint(&buf, game_engine.SELECTED_FMT, .{"I1"});
    try std.testing.expectEqualStrings(expected, result.ok.status.text.?);
    _ = go(&engine, .right, .cell);
    try expectSelected(&engine, 0, 8);
}

test "a direction with nothing selected starts at A1; with a selection it never does" {
    var engine = try testEngine();
    defer engine.deinit();
    _ = go(&engine, .down, .cell);
    try expectSelected(&engine, 0, 0);
    _ = go(&engine, .down, .cell);
    try expectSelected(&engine, 1, 0);
}

test "navigate to a cell says what select says" {
    var engine = try testEngine();
    defer engine.deinit();
    const navigated = engine.exec(.{ .navigate = .{ .cell = .{ .row = 4, .col = 7 } } });
    try expectSelected(&engine, 4, 7);
    var buf: [32]u8 = undefined;
    const expected = try std.fmt.bufPrint(&buf, game_engine.SELECTED_FMT, .{"H5"});
    try std.testing.expectEqualStrings(expected, navigated.ok.status.text.?);
}

test "navigate clears a lit hilight and selects" {
    var engine = try testEngine();
    defer engine.deinit();
    _ = engine.exec(.{ .hilight_digit = .{ .row = 0, .col = 0 } });
    try std.testing.expect(engine.state.board.hilight_bits != 0);
    _ = go(&engine, .down, .cell);
    try std.testing.expect(engine.state.board.hilight_bits == 0);
    try expectSelected(&engine, 0, 0);
}

fn lit(engine: *const game_engine.GameEngine) bool {
    return engine.state.board.hilight_bits != 0;
}

fn litEngineSelecting(row: u4, col: u4) !game_engine.GameEngine {
    var engine = try testEngine();
    _ = engine.exec(.{ .navigate = .{ .cell = .{ .row = row, .col = col } } });
    _ = engine.exec(.{ .hilight_digit = .{ .row = 0, .col = 0 } });
    return engine;
}

test "a cell with nothing lit selects it, and deselects it when already selected" {
    var engine = try testEngine();
    defer engine.deinit();
    _ = engine.exec(.{ .navigate = .{ .cell = .{ .row = 4, .col = 4 } } });
    try expectSelected(&engine, 4, 4);
    _ = engine.exec(.{ .navigate = .{ .cell = .{ .row = 4, .col = 4 } } });
    try std.testing.expectEqual(@as(?event_mod.CellCoord, null), engine.selected());
}

test "a cell with a hilight lit only ends the hilight" {
    var engine = try litEngineSelecting(2, 2);
    defer engine.deinit();
    _ = engine.exec(.{ .navigate = .{ .cell = .{ .row = 4, .col = 4 } } });
    try std.testing.expect(!lit(&engine));
    try expectSelected(&engine, 2, 2);
}

test "the selected cell with a hilight lit keeps the selection" {
    var engine = try litEngineSelecting(4, 4);
    defer engine.deinit();
    _ = engine.exec(.{ .navigate = .{ .cell = .{ .row = 4, .col = 4 } } });
    try std.testing.expect(!lit(&engine));
    try expectSelected(&engine, 4, 4);
}

test "a move with a hilight lit ends it and moves" {
    var engine = try litEngineSelecting(4, 4);
    defer engine.deinit();
    _ = go(&engine, .down, .cell);
    try std.testing.expect(!lit(&engine));
    try expectSelected(&engine, 5, 4);
}

test "none with a hilight lit only ends it" {
    var engine = try litEngineSelecting(4, 4);
    defer engine.deinit();
    const result = engine.exec(.{ .navigate = .{ .none = {} } });
    try std.testing.expect(!lit(&engine));
    try expectSelected(&engine, 4, 4);
    try std.testing.expect(result == .ok);
    try std.testing.expect(!engine.lastExecChanged());
}

test "none with nothing lit does nothing" {
    var engine = try testEngine();
    defer engine.deinit();
    _ = engine.exec(.{ .navigate = .{ .cell = .{ .row = 4, .col = 4 } } });
    _ = engine.exec(.{ .navigate = .{ .none = {} } });
    try expectSelected(&engine, 4, 4);
    try std.testing.expect(!engine.lastExecChanged());
}

test "a box move keeps the position in the neighbouring box and stays at the edge" {
    var engine = try testEngine();
    defer engine.deinit();
    _ = engine.exec(.{ .navigate = .{ .cell = .{ .row = 1, .col = 1 } } });
    _ = go(&engine, .right, .box);
    try expectSelected(&engine, 1, 4);
    _ = go(&engine, .down, .box);
    try expectSelected(&engine, 4, 4);
    _ = go(&engine, .up, .box);
    _ = go(&engine, .up, .box);
    try expectSelected(&engine, 1, 4);
    _ = go(&engine, .left, .box);
    _ = go(&engine, .left, .box);
    try expectSelected(&engine, 1, 1);
}

test "navigate works on the empty startup grid like on any board" {
    var blank: [81]u8 = undefined;
    @memset(&blank, '0');
    var engine = try game_engine.GameEngine.init(&blank, config.Config.default());
    defer engine.deinit();
    _ = go(&engine, .right, .cell);
    try expectSelected(&engine, 0, 0);
    _ = go(&engine, .down, .box);
    try expectSelected(&engine, 3, 0);
}

test "a move lands on a given, moves through it and on to an empty cell" {
    var engine = try testEngine();
    defer engine.deinit();
    // The default puzzle has givens at A1 and B1 and an empty C1.
    _ = go(&engine, .down, .cell);
    try expectSelected(&engine, 0, 0);
    try std.testing.expect(engine.eventBoard().isGiven(0, 0));
    _ = go(&engine, .right, .cell);
    try expectSelected(&engine, 0, 1);
    try std.testing.expect(engine.eventBoard().isGiven(0, 1));
    _ = go(&engine, .right, .cell);
    try expectSelected(&engine, 0, 2);
    try std.testing.expect(!engine.eventBoard().isGiven(0, 2));
}

test "ending a hilight by cell or none says which digit was dismissed" {
    var engine = try litEngineSelecting(4, 4);
    defer engine.deinit();
    const digit = engine.eventBoard().get(0, 0);
    var buf: [64]u8 = undefined;
    const expected = try std.fmt.bufPrint(&buf, game_engine.DISMISSED_FMT, .{@backingInt(digit)});
    const result = engine.exec(.{ .navigate = .{ .cell = .{ .row = 2, .col = 2 } } });
    try std.testing.expectEqualStrings(expected, result.ok.status.text.?);
    _ = engine.exec(.{ .hilight_digit = .{ .row = 0, .col = 0 } });
    const bare = engine.exec(.{ .navigate = .none });
    try std.testing.expectEqualStrings(expected, bare.ok.status.text.?);
}

test "ending a hilight by a move says the digit and the cell moved to" {
    var engine = try litEngineSelecting(4, 4);
    defer engine.deinit();
    const digit = engine.eventBoard().get(0, 0);
    var buf: [64]u8 = undefined;
    const expected = try std.fmt.bufPrint(&buf, game_engine.DISMISSED_SELECTED_FMT, .{ @backingInt(digit), "E6" });
    const result = go(&engine, .down, .cell);
    try std.testing.expectEqualStrings(expected, result.ok.status.text.?);
}
