// JSON wire writer for the wasm export boundary — core's `GameSnapshot` as the one draw type.
const std = @import("std");
const board = @import("../core/board/board.zig");
const cell_label = @import("../core/cell_label.zig");
const config_store = @import("../core/config_store.zig");
const snapshot_mod = @import("../core/snapshot.zig");
const time_dialog = @import("../core/flow/time_dialog.zig");
const legend_mod = @import("../core/renderer/legend.zig");

/// One cell as JSON: the snapshot's answers for (row, col) plus `label`, core's spoken text for
/// it (`cell_label`). The label holds no character JSON escapes.
fn writeCellJson(w: *std.Io.Writer, snap: snapshot_mod.GameSnapshot, row: u4, col: u4) !void {
    try std.Io.Writer.print(
        w,
        "{{\"value\":{d},\"given\":{any},\"conflict\":{any},\"clearable\":{any},\"fillable\":{any},\"marks\":{d},\"hilight\":{any},\"label\":\"",
        .{
            @backingInt(snap.value(row, col)),
            snap.isGiven(row, col),
            snap.isConflicting(row, col),
            snap.canClear(row, col),
            snap.canFill(row, col),
            snap.marks(row, col),
            snap.isHilighted(row, col),
        },
    );
    try cell_label.write(w, snap.cellFacts(row, col));
    try std.Io.Writer.writeAll(w, "\"}");
}

/// Write a cell coordinate as `{"row":R,"col":C}`, or `null` when there is none.
fn writeCoordJson(w: *std.Io.Writer, coord: ?event.CellCoord) !void {
    const at = coord orelse return std.Io.Writer.writeAll(w, "null");
    try std.Io.Writer.print(w, "{{\"row\":{d},\"col\":{d}}}", .{ at.row, at.col });
}

/// Write `snap` as the JSON every web reader draws from: the cells, the Pencil switch, the
/// selection, the fill that killed the board, the region as cell indices (JS numbers cannot
/// hold 81 bits), and the player's Config.
pub fn writeSnapshotJson(w: *std.Io.Writer, snap: snapshot_mod.GameSnapshot) !void {
    try std.Io.Writer.writeAll(w, "{\"cells\":[");
    for (0..board.CELL_COUNT) |i| {
        if (i > 0) try std.Io.Writer.writeAll(w, ",");
        const row: u4 = @intCast(i / board.DIMENSION_SIZE);
        const col: u4 = @intCast(i % board.DIMENSION_SIZE);
        try writeCellJson(w, snap, row, col);
    }
    try std.Io.Writer.print(w, "],\"is_pencil\":{any},\"selected\":", .{snap.isPencil()});
    try writeCoordJson(w, snap.selected());
    try std.Io.Writer.writeAll(w, ",\"dead_cell\":");
    try writeCoordJson(w, snap.deadCell());
    try std.Io.Writer.writeAll(w, ",\"region\":");
    try writeRegionJson(w, snap);
    try std.Io.Writer.writeAll(w, ",\"config\":");
    try config_store.writeConfigJson(w, snap.config());
    try std.Io.Writer.print(w, ",\"complete_digits\":{d}", .{snap.completeDigits()});
    try std.Io.Writer.writeAll(w, ",\"stopwatch\":");
    try writeStopwatchJson(w, snap);
    try std.Io.Writer.writeAll(w, ",\"legend\":");
    try writeLegendJson(w, snap.legend());
    try std.Io.Writer.writeAll(w, ",\"file_label\":");
    try std.json.Stringify.encodeJsonString(snap.fileLabel(), .{}, w);
    try std.Io.Writer.writeAll(w, "}");
}

/// The legend as JSON: one boolean per command the page can enable, keyed by its wire name.
pub fn writeLegendJson(w: *std.Io.Writer, legend: legend_mod.Legend) !void {
    try std.Io.Writer.print(
        w,
        "{{\"fill\":{any},\"clear\":{any},\"hint\":{any},\"quit\":{any},\"undo\":{any},\"redo\":{any},\"rewind\":{any},\"save\":{any},\"open\":{any},\"new\":{any},\"import\":{any},\"export\":{any},\"copy\":{any},\"paste\":{any},\"save_as\":{any},\"solve\":{any},\"game_info\":{any}}}",
        .{
            legend.fill,
            legend.clear,
            legend.hint,
            legend.quit,
            legend.undo,
            legend.redo,
            legend.rewind,
            legend.save,
            legend.open,
            legend.new,
            legend.import,
            legend.@"export",
            legend.copy,
            legend.paste,
            legend.save_as,
            legend.solve,
            legend.game_info,
        },
    );
}

/// The stopwatch as JSON: `elapsed_ms`, `phase` (`stopped`, `running` or `paused`), `time` and `label`, core's
/// text for each, and `pause_icon` and `pause_label`, core's Pause shape (an SVG path) and name for the button that pauses it. The
/// per-second tick reads this alone, so no board is written for it. None of it holds a JSON escape.
pub fn writeStopwatchJson(w: *std.Io.Writer, snap: snapshot_mod.GameSnapshot) !void {
    const view = snap.stopwatch();
    try std.Io.Writer.print(
        w,
        "{{\"elapsed_ms\":{d},\"phase\":\"{s}\",\"time\":\"{s}\",\"label\":\"{s}\",\"pause_icon\":\"{s}\",\"pause_label\":\"{s}\"}}",
        .{
            view.elapsed_ms,
            @tagName(view.phase),
            view.time.slice(),
            view.label.slice(),
            time_dialog.PAUSE_ICON,
            time_dialog.PAUSE_LABEL,
        },
    );
}

/// The cells the snapshot shades as the selected cell's region, as indices (row * 9 + col),
/// ascending; `null` when none.
fn writeRegionJson(w: *std.Io.Writer, snap: snapshot_mod.GameSnapshot) !void {
    var first = true;
    for (0..board.CELL_COUNT) |i| {
        const row: u4 = @intCast(i / board.DIMENSION_SIZE);
        const col: u4 = @intCast(i % board.DIMENSION_SIZE);
        if (!snap.inRegion(row, col)) continue;
        try std.Io.Writer.writeAll(w, if (first) "[" else ",");
        first = false;
        try std.Io.Writer.print(w, "{d}", .{i});
    }
    try std.Io.Writer.writeAll(w, if (first) "null" else "]");
}

const config = @import("../core/config.zig");
const save_defaults = @import("../core/save_defaults.zig");
const event = @import("../core/event.zig");
const game_engine = @import("../core/engine/game_engine.zig");
const puzzle_gen = @import("../core/puzzle_gen/mod.zig");

/// The snapshot JSON of `engine` under `cfg`, owned by the caller.
fn jsonOf(engine: *const game_engine.GameEngine, cfg: config.Config) ![]u8 {
    var aw = std.Io.Writer.Allocating.init(std.testing.allocator);
    defer aw.deinit();
    try writeSnapshotJson(&aw.writer, snapshot_mod.build(engine, cfg, event.Status.none));
    var list = aw.toArrayList();
    return list.toOwnedSlice(std.testing.allocator);
}

test "snapshot JSON reports value given conflict clearable fillable from the snapshot's board" {
    var engine = try game_engine.GameEngine.init(puzzle_gen.PuzzleGen.default(), config.Config.default());
    defer engine.deinit();
    _ = engine.exec(.{ .fill = .{ .row = 0, .col = 2, .digit = .seven } });
    _ = engine.exec(.{ .fill = .{ .row = 0, .col = 3, .digit = .seven } });
    const json = try jsonOf(&engine, config.Config.default());
    defer std.testing.allocator.free(json);

    const parsed = try std.json.parseFromSlice(std.json.Value, std.testing.allocator, json, .{});
    defer parsed.deinit();
    const cells = parsed.value.object.get("cells").?.array.items;
    try std.testing.expectEqual(@as(usize, board.CELL_COUNT), cells.len);

    // C1 holds the player's 7, repeated in its row: not a given, in conflict, clearable.
    const played = cells[2].object;
    try std.testing.expectEqual(@as(i64, 7), played.get("value").?.integer);
    try std.testing.expect(!played.get("given").?.bool);
    try std.testing.expect(played.get("conflict").?.bool);
    try std.testing.expect(played.get("clearable").?.bool);
    // A1 is a clue: it can be neither cleared nor filled.
    const given = cells[0].object;
    try std.testing.expectEqual(@as(i64, 6), given.get("value").?.integer);
    try std.testing.expect(given.get("given").?.bool);
    try std.testing.expect(!given.get("clearable").?.bool);
    try std.testing.expect(!given.get("fillable").?.bool);
    // F1 is empty: nothing to clear, open to a digit.
    const empty = cells[5].object;
    try std.testing.expectEqual(@as(i64, 0), empty.get("value").?.integer);
    try std.testing.expect(!empty.get("clearable").?.bool);
    try std.testing.expect(empty.get("fillable").?.bool);
}

test "snapshot JSON flags the cells holding the hilighted digit" {
    var engine = try game_engine.GameEngine.init(puzzle_gen.PuzzleGen.default(), config.Config.default());
    defer engine.deinit();
    // Selecting A1 hilights its digit.
    _ = engine.exec(.{ .navigate = .{ .cell = .{ .row = 0, .col = 0 } } });
    const json = try jsonOf(&engine, config.Config.default());
    defer std.testing.allocator.free(json);
    try std.testing.expect(std.mem.indexOf(u8, json, "\"hilight\":true") != null);
}

test "snapshot JSON carries the selection, the region and the Config" {
    var cfg = config.Config.default();
    cfg.show_region = true;
    var engine = try game_engine.GameEngine.init(puzzle_gen.PuzzleGen.medium(), cfg);
    defer engine.deinit();
    engine.setSelected(.{ .row = 1, .col = 2 });
    const json = try jsonOf(&engine, cfg);
    defer std.testing.allocator.free(json);

    try std.testing.expect(std.mem.indexOf(u8, json, "\"selected\":{\"row\":1,\"col\":2},\"dead_cell\":null,\"region\":[0,1,2,") != null);
    try std.testing.expect(std.mem.indexOf(u8, json, ",\"config\":{\"difficulty\":") != null);
    try std.testing.expect(std.mem.indexOf(u8, json, "},\"complete_digits\":") != null);
    try std.testing.expect(std.mem.endsWith(u8, json, "}"));
}

test "snapshot JSON gives each cell core's label, with the selection and region applied" {
    var cfg = config.Config.default();
    cfg.show_region = true;
    var engine = try game_engine.GameEngine.init(puzzle_gen.PuzzleGen.medium(), cfg);
    defer engine.deinit();
    _ = engine.exec(.{ .fill = .{ .row = 1, .col = 2, .digit = .five } });
    engine.setSelected(.{ .row = 1, .col = 2 });
    const snap = snapshot_mod.build(&engine, cfg, event.Status.none);
    const json = try jsonOf(&engine, cfg);
    defer std.testing.allocator.free(json);

    var buf: [128]u8 = undefined;
    var w = std.Io.Writer.fixed(&buf);
    try cell_label.write(&w, snap.cellFacts(1, 2));
    const needle = try std.fmt.allocPrint(std.testing.allocator, "\"label\":\"{s}\"", .{w.buffered()});
    defer std.testing.allocator.free(needle);
    try std.testing.expect(std.mem.indexOf(u8, json, needle) != null);
    try std.testing.expect(std.mem.indexOf(u8, w.buffered(), cell_label.SELECTED_TEXT) != null);
    try std.testing.expect(std.mem.indexOf(u8, w.buffered(), cell_label.IN_REGION_TEXT) != null);
}

test "snapshot JSON names the dead fill only while Solvability Warnings are on" {
    var cfg = config.Config.default();
    cfg.warn_solvability = true;
    var engine = try game_engine.GameEngine.init(puzzle_gen.PuzzleGen.medium(), cfg);
    defer engine.deinit();
    engine.state.dead_cell = .{ .row = 3, .col = 4 };
    const on = try jsonOf(&engine, cfg);
    defer std.testing.allocator.free(on);
    try std.testing.expect(std.mem.indexOf(u8, on, "\"dead_cell\":{\"row\":3,\"col\":4}") != null);

    cfg.warn_solvability = false;
    const off = try jsonOf(&engine, cfg);
    defer std.testing.allocator.free(off);
    try std.testing.expect(std.mem.indexOf(u8, off, "\"dead_cell\":null") != null);
}

test "snapshot JSON carries the legend, with Rewind and Undo off on a fresh game" {
    var engine = try game_engine.GameEngine.init(puzzle_gen.PuzzleGen.medium(), config.Config.default());
    defer engine.deinit();
    const json = try jsonOf(&engine, config.Config.default());
    defer std.testing.allocator.free(json);
    try std.testing.expect(std.mem.indexOf(u8, json, "\"legend\":{\"fill\":true") != null);
    try std.testing.expect(std.mem.indexOf(u8, json, "\"undo\":false") != null);
}

test "snapshot JSON carries the file label, core's word for no file until one is bound" {
    var engine = try game_engine.GameEngine.init(puzzle_gen.PuzzleGen.medium(), config.Config.default());
    defer engine.deinit();
    const json = try jsonOf(&engine, config.Config.default());
    defer std.testing.allocator.free(json);
    var buf: [48]u8 = undefined;
    const needle = try std.fmt.bufPrint(&buf, "\"file_label\":\"{s}\"", .{save_defaults.UNSAVED_FILE_LABEL});
    try std.testing.expect(std.mem.indexOf(u8, json, needle) != null);
}

test "snapshot JSON carries the mask of digits with nothing left to place" {
    var engine = try game_engine.GameEngine.init(puzzle_gen.PuzzleGen.medium(), config.Config.default());
    defer engine.deinit();
    const json = try jsonOf(&engine, config.Config.default());
    defer std.testing.allocator.free(json);
    var buf: [48]u8 = undefined;
    const needle = try std.fmt.bufPrint(&buf, ",\"complete_digits\":{d},", .{engine.state.board.completeDigits()});
    try std.testing.expect(std.mem.indexOf(u8, json, needle) != null);
    try std.testing.expect(std.mem.indexOf(u8, json, "\"stopwatch\":{\"elapsed_ms\":") != null);
}

test "snapshot JSON writes null selection and region when nothing is selected" {
    var engine = try game_engine.GameEngine.init(puzzle_gen.PuzzleGen.medium(), config.Config.default());
    defer engine.deinit();
    const json = try jsonOf(&engine, config.Config.default());
    defer std.testing.allocator.free(json);
    try std.testing.expect(std.mem.indexOf(u8, json, "],\"is_pencil\":false,\"selected\":null,\"dead_cell\":null,\"region\":null,\"config\":{") != null);
}
