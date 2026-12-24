// Hilight Digit: marks every cell holding the same placed digit. Transient view state on the
// engine; it is never saved, and the next command of any kind, New and every load clear it.
const std = @import("std");
const game_engine = @import("game_engine.zig");
const command = @import("../command.zig");
const cell = @import("../board/cell.zig");
const event_mod = @import("../event.zig");
const puzzle_gen = @import("../puzzle_gen/mod.zig");
const config = @import("../config.zig");

/// Status line after a hilight; the digit is the one now hilighted.
pub const HILIGHTED_FMT = "Hilight {d}.";

/// Execute `hilight_digit`: hilight the digit at the target cell and say which. An empty cell
/// hilights nothing and only clears an earlier hilight. The reply says whether a digit is now hilighted.
pub fn execute(engine: *game_engine.GameEngine, data: command.SelectData) game_engine.Event {
    const digit = engine.eventBoard().get(data.row, data.col);
    const marked = engine.state.board.hilightDigit(digit);
    var result = engine.unchanged();
    if (marked) {
        engine.appendPendingStatusFmt(HILIGHTED_FMT, .{@backingInt(digit)});
        result = engine.finishOkEvent(engine.eventBoard(), false, null);
        engine.last_exec_changed = false;
    }
    switch (result) {
        .ok => |*ok| ok.hilighted = marked,
        .error_msg => {},
    }
    return result;
}

/// Execute `press`: a press ends a hilight and does nothing else; with none lit, a press on a cell
/// selects it, or deselects it when it is already selected, and a press on no cell does nothing.
pub fn press(engine: *game_engine.GameEngine, data: command.PressData) game_engine.Event {
    if (engine.state.board.hilight_bits != 0) {
        engine.state.board.clearHilight();
        return engine.unchanged();
    }
    const row = data.row orelse return engine.unchanged();
    const col = data.col orelse return engine.unchanged();
    const target: event_mod.CellCoord = .{ .row = row, .col = col };
    const selected = engine.selected();
    const already = selected != null and selected.?.row == row and selected.?.col == col;
    return engine.selectionEvent(if (already) null else target);
}

/// Is any cell hilighted?
fn anyLit(engine: *const game_engine.GameEngine) bool {
    return engine.state.board.hilight_bits != 0;
}

fn testEngine() !game_engine.GameEngine {
    return game_engine.GameEngine.init(puzzle_gen.PuzzleGen.default(), config.Config.default());
}

test "hilight_digit on a given marks its cell and the reply says so" {
    var engine = try testEngine();
    defer engine.deinit();
    const result = engine.exec(.{ .hilight_digit = .{ .row = 0, .col = 0 } });
    try std.testing.expect(result.ok.hilighted);
    try std.testing.expect(engine.state.board.isHilighted(0, 0));
    try std.testing.expect(!engine.lastExecChanged());
}

test "hilight_digit says which digit it hilighted" {
    var engine = try testEngine();
    defer engine.deinit();
    const given = engine.eventBoard().get(0, 0);
    const result = engine.exec(.{ .hilight_digit = .{ .row = 0, .col = 0 } });
    var buf: [64]u8 = undefined;
    const expected = try std.fmt.bufPrint(&buf, HILIGHTED_FMT, .{@backingInt(given)});
    try std.testing.expectEqualStrings(expected, result.ok.status.text.?);
}

test "hilight_digit on an empty cell hilights nothing and clears an earlier hilight" {
    var engine = try testEngine();
    defer engine.deinit();
    _ = engine.exec(.{ .hilight_digit = .{ .row = 0, .col = 0 } });
    const result = engine.exec(.{ .hilight_digit = .{ .row = 0, .col = 2 } });
    try std.testing.expect(!result.ok.hilighted);
    try std.testing.expect(!anyLit(&engine));
}

test "select and deselect drop the hilight" {
    var engine = try testEngine();
    defer engine.deinit();
    _ = engine.exec(.{ .hilight_digit = .{ .row = 0, .col = 0 } });
    _ = engine.exec(.{ .navigate = .{ .cell = .{ .row = 4, .col = 4 } } });
    try std.testing.expect(!anyLit(&engine));
    _ = engine.exec(.{ .hilight_digit = .{ .row = 0, .col = 0 } });
    _ = engine.exec(.{ .deselect = {} });
    try std.testing.expect(!anyLit(&engine));
}

test "a press on a cell or on nothing ends a hilight and selects nothing" {
    var engine = try testEngine();
    defer engine.deinit();
    _ = engine.exec(.{ .hilight_digit = .{ .row = 0, .col = 0 } });
    _ = engine.exec(.{ .press = .{ .row = 4, .col = 4 } });
    try std.testing.expect(!anyLit(&engine));
    try std.testing.expectEqual(@as(?event_mod.CellCoord, null), engine.selected());
    _ = engine.exec(.{ .hilight_digit = .{ .row = 0, .col = 0 } });
    _ = engine.exec(.{ .press = .{} });
    try std.testing.expect(!anyLit(&engine));
    try std.testing.expect(!engine.lastExecChanged());
}

test "with nothing lit, a press selects a cell, deselects it when pressed again, and no cell does nothing" {
    var engine = try testEngine();
    defer engine.deinit();
    _ = engine.exec(.{ .press = .{ .row = 4, .col = 4 } });
    try std.testing.expectEqual(@as(?event_mod.CellCoord, .{ .row = 4, .col = 4 }), engine.selected());
    _ = engine.exec(.{ .press = .{} });
    try std.testing.expectEqual(@as(?event_mod.CellCoord, .{ .row = 4, .col = 4 }), engine.selected());
    _ = engine.exec(.{ .press = .{ .row = 4, .col = 4 } });
    try std.testing.expectEqual(@as(?event_mod.CellCoord, null), engine.selected());
}

test "a puzzle replacement and a load clear the hilight" {
    var engine = try testEngine();
    defer engine.deinit();
    _ = engine.exec(.{ .hilight_digit = .{ .row = 0, .col = 0 } });
    try engine.applyOneLinePuzzle(puzzle_gen.PuzzleGen.default());
    try std.testing.expect(!anyLit(&engine));

    _ = engine.exec(.{ .hilight_digit = .{ .row = 0, .col = 0 } });
    const saved = try engine.toSaveFormat(std.testing.allocator);
    defer std.testing.allocator.free(saved);
    try engine.fromSaveFormat(saved);
    try std.testing.expect(!anyLit(&engine));
}

test "the next command of any kind clears the hilight" {
    var engine = try testEngine();
    defer engine.deinit();
    _ = engine.exec(.{ .hilight_digit = .{ .row = 0, .col = 0 } });
    try std.testing.expect(anyLit(&engine));
    _ = engine.exec(.{ .fill = .{ .row = 0, .col = 2, .digit = .five } });
    try std.testing.expect(!anyLit(&engine));
}

test "a press on the selected cell while a hilight is lit ends the hilight and keeps the selection" {
    var engine = try testEngine();
    defer engine.deinit();
    _ = engine.exec(.{ .navigate = .{ .cell = .{ .row = 4, .col = 4 } } });
    _ = engine.exec(.{ .hilight_digit = .{ .row = 0, .col = 0 } });
    _ = engine.exec(.{ .press = .{ .row = 4, .col = 4 } });
    try std.testing.expect(!anyLit(&engine));
    try std.testing.expectEqual(@as(?event_mod.CellCoord, .{ .row = 4, .col = 4 }), engine.selected());
}

test "deselect with nothing selected leaves nothing selected" {
    var engine = try testEngine();
    defer engine.deinit();
    const result = engine.exec(.{ .deselect = {} });
    try std.testing.expectEqual(@as(?event_mod.CellCoord, null), engine.selected());
    try std.testing.expect(result == .ok);
}

test "a press with a row but no column does nothing" {
    var engine = try testEngine();
    defer engine.deinit();
    _ = engine.exec(.{ .press = .{ .row = 4 } });
    try std.testing.expectEqual(@as(?event_mod.CellCoord, null), engine.selected());
    try std.testing.expect(!engine.lastExecChanged());
}

test "hilighting an empty cell keeps the selection" {
    var engine = try testEngine();
    defer engine.deinit();
    _ = engine.exec(.{ .navigate = .{ .cell = .{ .row = 4, .col = 4 } } });
    _ = engine.exec(.{ .hilight_digit = .{ .row = 0, .col = 2 } });
    try std.testing.expectEqual(@as(?event_mod.CellCoord, .{ .row = 4, .col = 4 }), engine.selected());
}
