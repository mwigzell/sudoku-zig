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

/// Execute `navigate`. A cell is a tap: it selects the cell and lights its digit (an empty cell lights
/// nothing), replacing any lit hilight. Tapping the selected cell deselects it, and with a hilight lit it
/// only ends the hilight. A move ends a lit hilight and moves from the selection (A1 when none); `none`
/// does nothing, so a tap on empty space leaves a lit hilight alone. A move past the edge stays put.
/// Only a navigate to a cell or a move ends a hilight; no other command does.
pub fn execute(engine: *game_engine.GameEngine, data: command.NavigateData) game_engine.Event {
    if (data == .none) return engine.unchanged();
    const lit_digit = engine.state.board.hilightedDigit();
    engine.state.board.clearHilight();
    return switch (data) {
        .cell => |c| {
            toggleHilight(engine, c, lit_digit);
            return toggleSelect(engine, c, lit_digit);
        },
        .move => |m| {
            const target = if (engine.selected()) |from| moved(from, m) else START;
            return engine.selectionEvent(target, lit_digit);
        },
        .none => unreachable, // returned above: nowhere changes nothing
    };
}

/// Hilight half of a tap on `c`: light the digit placed there (an empty cell lights nothing), replacing
/// the hilight `execute` cleared. The one exception is a tap on the selected cell with a hilight lit,
/// which only ends it.
fn toggleHilight(engine: *game_engine.GameEngine, c: command.SelectData, lit_digit: ?cell.CellValue) void {
    if (lit_digit != null and isSelected(engine, c)) return;
    _ = engine.state.board.hilightDigit(engine.eventBoard().get(c.row, c.col));
}

/// Is `c` the selected cell?
fn isSelected(engine: *const game_engine.GameEngine, c: command.SelectData) bool {
    const selected = engine.selected() orelse return false;
    return selected.row == c.row and selected.col == c.col;
}

/// Select the cell, or deselect it when it is the selected one. `ended` is the digit of a
/// hilight this tap ended.
fn toggleSelect(
    engine: *game_engine.GameEngine,
    c: command.SelectData,
    ended: ?cell.CellValue,
) game_engine.Event {
    const target: event_mod.CellCoord = .{ .row = c.row, .col = c.col };
    return engine.selectionEvent(if (isSelected(engine, c)) null else target, ended);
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
    tap(&engine, 0, 8);
    // The tap hilighted I1's digit, which the move ends: its status names the digit and the cell.
    const digit = engine.eventBoard().get(0, 8);
    const result = go(&engine, .up, .cell);
    try expectSelected(&engine, 0, 8);
    var buf: [64]u8 = undefined;
    const expected = try std.fmt.bufPrint(&buf, game_engine.DISMISSED_SELECTED_FMT, .{ @backingInt(digit), "I1" });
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

/// Light A1's digit directly on the board, without selecting: the state a lit hilight starts from.
fn lightA1(engine: *game_engine.GameEngine) void {
    _ = engine.state.board.hilightDigit(engine.eventBoard().get(0, 0));
}

test "navigate clears a lit hilight and selects" {
    var engine = try testEngine();
    defer engine.deinit();
    lightA1(&engine);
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
    lightA1(&engine);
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

fn tap(engine: *game_engine.GameEngine, row: u4, col: u4) void {
    _ = engine.exec(.{ .navigate = .{ .cell = .{ .row = row, .col = col } } });
}

test "R1: a tap on an unselected digit cell selects it and hilights its digit" {
    var engine = try testEngine();
    defer engine.deinit();
    tap(&engine, 0, 0);
    try expectSelected(&engine, 0, 0);
    try std.testing.expect(engine.state.board.isHilighted(0, 0));
}

test "R2: a tap on an unselected empty cell selects it and hilights nothing" {
    var engine = try testEngine();
    defer engine.deinit();
    tap(&engine, 0, 2);
    try expectSelected(&engine, 0, 2);
    try std.testing.expect(!lit(&engine));
}

test "R3: a tap on the selected digit cell deselects it and hilights its digit" {
    var engine = try testEngine();
    defer engine.deinit();
    // A move onto B1 (a digit cell) ends the hilight and selects it unlit; tapping it deselects and lights it.
    tap(&engine, 0, 0);
    _ = go(&engine, .right, .cell);
    try std.testing.expect(!lit(&engine));
    tap(&engine, 0, 1);
    try std.testing.expectEqual(@as(?event_mod.CellCoord, null), engine.selected());
    try std.testing.expect(engine.state.board.isHilighted(0, 1));
}

test "R4: a tap on another digit cell with a hilight lit moves the hilight to its digit and selects it" {
    var engine = try litEngineSelecting(2, 2);
    defer engine.deinit();
    // A1 holds 6 and B1 holds 7 in the default puzzle; the hilight starts on A1's digit.
    try std.testing.expect(engine.state.board.isHilighted(0, 0));
    tap(&engine, 0, 1);
    try std.testing.expect(!engine.state.board.isHilighted(0, 0));
    try std.testing.expect(engine.state.board.isHilighted(0, 1));
    try expectSelected(&engine, 0, 1);
}

test "R4: a tap on an unselected empty cell with a hilight lit ends it and selects the cell" {
    var engine = try litEngineSelecting(2, 2);
    defer engine.deinit();
    tap(&engine, 0, 2);
    try std.testing.expect(!lit(&engine));
    try expectSelected(&engine, 0, 2);
}

test "R5: a tap on the selected cell with a hilight lit ends it and deselects the cell" {
    var engine = try litEngineSelecting(4, 4);
    defer engine.deinit();
    tap(&engine, 4, 4);
    try std.testing.expect(!lit(&engine));
    try std.testing.expectEqual(@as(?event_mod.CellCoord, null), engine.selected());
}

test "a move with a hilight lit ends it and moves" {
    var engine = try litEngineSelecting(4, 4);
    defer engine.deinit();
    _ = go(&engine, .down, .cell);
    try std.testing.expect(!lit(&engine));
    try expectSelected(&engine, 5, 4);
}

test "none with a hilight lit leaves it and the selection alone" {
    var engine = try litEngineSelecting(4, 4);
    defer engine.deinit();
    const result = engine.exec(.{ .navigate = .{ .none = {} } });
    try std.testing.expect(lit(&engine));
    try expectSelected(&engine, 4, 4);
    try std.testing.expect(result == .ok);
    try std.testing.expect(!engine.lastExecChanged());
}

test "entering the digit a dismissed hilight showed lights every cell holding it, the new one too" {
    var engine = try testEngine();
    defer engine.deinit();
    // B1 holds 7: tap it, then tap empty C1, which ends the hilight.
    tap(&engine, 0, 1);
    tap(&engine, 0, 2);
    try std.testing.expect(!lit(&engine));
    _ = engine.exec(.{ .fill = .{ .row = 0, .col = 2, .digit = .seven } });
    try std.testing.expect(engine.state.board.isHilighted(0, 1));
    try std.testing.expect(engine.state.board.isHilighted(0, 2));
}

test "entering another digit makes the board forget the dismissed hilight" {
    var engine = try testEngine();
    defer engine.deinit();
    tap(&engine, 0, 1);
    tap(&engine, 0, 2);
    _ = engine.exec(.{ .fill = .{ .row = 0, .col = 2, .digit = .five } });
    try std.testing.expect(!lit(&engine));
    _ = engine.exec(.{ .fill = .{ .row = 0, .col = 3, .digit = .seven } });
    try std.testing.expect(!lit(&engine));
}

test "clearing a cell drops it from a lit hilight" {
    var engine = try testEngine();
    defer engine.deinit();
    tap(&engine, 0, 1);
    tap(&engine, 0, 2);
    _ = engine.exec(.{ .fill = .{ .row = 0, .col = 2, .digit = .seven } });
    _ = engine.exec(.{ .clear = .{ .row = 0, .col = 2 } });
    try std.testing.expect(engine.state.board.isHilighted(0, 1));
    try std.testing.expect(!engine.state.board.isHilighted(0, 2));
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

test "ending a hilight by a cell says which digit was dismissed, and the cell" {
    var engine = try litEngineSelecting(4, 4);
    defer engine.deinit();
    const digit = engine.eventBoard().get(0, 0);
    var cell_buf: [64]u8 = undefined;
    const with_cell = try std.fmt.bufPrint(&cell_buf, game_engine.DISMISSED_SELECTED_FMT, .{ @backingInt(digit), "C1" });
    // C1 is empty: nothing new lights, so the status has no hilight sentence.
    const result = engine.exec(.{ .navigate = .{ .cell = .{ .row = 0, .col = 2 } } });
    try std.testing.expectEqualStrings(with_cell, result.ok.status.text.?);
}

test "a tap that lights a digit ends its status with that hilight" {
    var engine = try testEngine();
    defer engine.deinit();
    // A1 holds 6 and B1 holds 7 in the default puzzle.
    var buf: [96]u8 = undefined;
    const first = engine.exec(.{ .navigate = .{ .cell = .{ .row = 0, .col = 0 } } });
    const selected = try std.fmt.bufPrint(&buf, game_engine.SELECTED_FMT ++ " " ++ game_engine.HILIGHTED_FMT, .{ "A1", 6 });
    try std.testing.expectEqualStrings(selected, first.ok.status.text.?);
    const second = engine.exec(.{ .navigate = .{ .cell = .{ .row = 0, .col = 1 } } });
    const moved_lit = game_engine.DISMISSED_SELECTED_FMT ++ " " ++ game_engine.HILIGHTED_FMT;
    const expected = try std.fmt.bufPrint(&buf, moved_lit, .{ 6, "B1", 7 });
    try std.testing.expectEqualStrings(expected, second.ok.status.text.?);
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

test "a puzzle replacement and a load clear the hilight" {
    var engine = try testEngine();
    defer engine.deinit();
    lightA1(&engine);
    try engine.applyOneLinePuzzle(puzzle_gen.PuzzleGen.default(), .generated);
    try std.testing.expect(!lit(&engine));

    lightA1(&engine);
    const saved = try engine.toSaveFormat(std.testing.allocator);
    defer std.testing.allocator.free(saved);
    try engine.fromSaveFormat(saved);
    try std.testing.expect(!lit(&engine));
}

test "no command but a navigate to a cell or a move ends the hilight" {
    var engine = try testEngine();
    defer engine.deinit();
    lightA1(&engine);
    try std.testing.expect(lit(&engine));
    _ = engine.exec(.{ .fill = .{ .row = 0, .col = 2, .digit = .five } });
    try std.testing.expect(lit(&engine));
    _ = engine.exec(.{ .navigate = .none });
    try std.testing.expect(lit(&engine));
    _ = go(&engine, .down, .cell);
    try std.testing.expect(!lit(&engine));
}
