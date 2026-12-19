// Hilight Digit: marks every cell holding the same placed digit. Transient view state on the
// engine; it is never saved, and select, deselect, New and every load clear it.
const std = @import("std");
const game_engine = @import("game_engine.zig");
const command = @import("../command.zig");
const cell = @import("../board/cell.zig");
const event_mod = @import("../event.zig");
const puzzle_gen = @import("../puzzle_gen/mod.zig");
const config = @import("../config.zig");

/// Execute `hilight_digit`: hilight the digit at the target cell. An empty cell hilights
/// nothing and only clears an earlier hilight. The reply says whether a digit is now hilighted.
pub fn execute(engine: *game_engine.GameEngine, data: command.SelectData) game_engine.Event {
    const digit = engine.eventBoard().get(data.row, data.col);
    engine.hilighted_digit = if (digit == .zero) null else digit;
    var result = engine.unchanged();
    switch (result) {
        .ok => |*ok| ok.hilighted = engine.hilighted_digit != null,
        .error_msg => {},
    }
    return result;
}

/// Execute `clear_hilight_digit`: drop the hilight; the game is shown again as it is.
pub fn clear(engine: *game_engine.GameEngine) game_engine.Event {
    engine.hilighted_digit = null;
    return engine.unchanged();
}

fn testEngine() !game_engine.GameEngine {
    return game_engine.GameEngine.init(puzzle_gen.PuzzleGen.default(), config.Config.default());
}

test "hilight_digit on a given sets the digit and the reply says so" {
    var engine = try testEngine();
    defer engine.deinit();
    const given = engine.eventBoard().get(0, 0);
    const result = engine.exec(.{ .hilight_digit = .{ .row = 0, .col = 0 } });
    try std.testing.expect(result.ok.hilighted);
    try std.testing.expectEqual(@as(?cell.CellValue, given), engine.hilighted_digit);
    try std.testing.expect(!engine.lastExecChanged());
}

test "hilight_digit on an empty cell hilights nothing and clears an earlier hilight" {
    var engine = try testEngine();
    defer engine.deinit();
    _ = engine.exec(.{ .hilight_digit = .{ .row = 0, .col = 0 } });
    const result = engine.exec(.{ .hilight_digit = .{ .row = 0, .col = 2 } });
    try std.testing.expect(!result.ok.hilighted);
    try std.testing.expectEqual(@as(?cell.CellValue, null), engine.hilighted_digit);
}

test "hilight follows the digit: fill and undo keep it, select and deselect drop it" {
    var engine = try testEngine();
    defer engine.deinit();
    _ = engine.exec(.{ .hilight_digit = .{ .row = 0, .col = 0 } });
    const digit = engine.hilighted_digit;
    _ = engine.exec(.{ .fill = .{ .row = 0, .col = 2, .digit = .five } });
    try std.testing.expectEqual(digit, engine.hilighted_digit);
    _ = engine.exec(.{ .undo = {} });
    try std.testing.expectEqual(digit, engine.hilighted_digit);
    _ = engine.exec(.{ .select = .{ .row = 4, .col = 4 } });
    try std.testing.expectEqual(@as(?cell.CellValue, null), engine.hilighted_digit);
    _ = engine.exec(.{ .hilight_digit = .{ .row = 0, .col = 0 } });
    _ = engine.exec(.{ .deselect = {} });
    try std.testing.expectEqual(@as(?cell.CellValue, null), engine.hilighted_digit);
}

test "clear_hilight_digit drops the hilight and does not select" {
    var engine = try testEngine();
    defer engine.deinit();
    _ = engine.exec(.{ .hilight_digit = .{ .row = 0, .col = 0 } });
    _ = engine.exec(.{ .clear_hilight_digit = {} });
    try std.testing.expectEqual(@as(?cell.CellValue, null), engine.hilighted_digit);
    try std.testing.expectEqual(@as(?event_mod.CellCoord, null), engine.selected());
}

test "a puzzle replacement and a load clear the hilight" {
    var engine = try testEngine();
    defer engine.deinit();
    _ = engine.exec(.{ .hilight_digit = .{ .row = 0, .col = 0 } });
    try engine.applyOneLinePuzzle(puzzle_gen.PuzzleGen.default());
    try std.testing.expectEqual(@as(?cell.CellValue, null), engine.hilighted_digit);

    _ = engine.exec(.{ .hilight_digit = .{ .row = 0, .col = 0 } });
    const saved = try engine.toSaveFormat(std.testing.allocator);
    defer std.testing.allocator.free(saved);
    try engine.fromSaveFormat(saved);
    try std.testing.expectEqual(@as(?cell.CellValue, null), engine.hilighted_digit);
}

test "one-shot mode clears the hilight on the next command of any kind" {
    var engine = try testEngine();
    defer engine.deinit();
    engine.hilight_one_shot = true;
    _ = engine.exec(.{ .hilight_digit = .{ .row = 0, .col = 0 } });
    try std.testing.expect(engine.hilighted_digit != null);
    _ = engine.exec(.{ .fill = .{ .row = 0, .col = 2, .digit = .five } });
    try std.testing.expectEqual(@as(?cell.CellValue, null), engine.hilighted_digit);
}
