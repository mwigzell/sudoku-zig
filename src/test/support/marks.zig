// Test helper: make one pencil mark the way every front end does, with Pencil on and a fill.
const std = @import("std");
const game_engine = @import("../../core/engine/game_engine.zig");
const cell = @import("../../core/board/cell.zig");

/// Toggle the mark `digit` in (row, col) through Pencil mode and `fill`, then put the Pencil switch
/// and Auto Pencil back as they were. Returns the fill's event, which is the mark toggle's.
pub fn toggleMark(engine: *game_engine.GameEngine, row: u4, col: u4, digit: cell.CellValue) game_engine.Event {
    const pencil_was = engine.isPencil();
    const auto_was = engine.auto_pencil;
    engine.setPencil(true);
    engine.auto_pencil = false;
    const ev = engine.exec(.{ .fill = .{ .row = row, .col = col, .digit = digit } });
    engine.setPencil(pencil_was);
    engine.auto_pencil = auto_was;
    return ev;
}
