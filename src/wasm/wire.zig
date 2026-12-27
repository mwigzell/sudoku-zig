// JSON wire types for the wasm export boundary — the board snapshot.
const std = @import("std");
const board = @import("../core/board/board.zig");
const puzzle_gen = @import("../core/puzzle_gen/mod.zig");
const event = @import("../core/event.zig");
const snapshot_mod = @import("../core/snapshot.zig");
const cell_label = @import("../core/cell_label.zig");

/// Serializable display twin of one board cell.
pub const CellSnapshot = struct {
    value: u8,
    given: bool,
    conflict: bool,
    /// Core's Clear rule for this cell (`clear.canClear`), so front ends enable Clear without deciding it.
    clearable: bool,
    /// Core's fill rule for this cell (`fill.canFill`), so front ends enable the digits without deciding it.
    fillable: bool,
    /// Pencil marks: bit `k` set when digit `k + 1` is marked.
    marks: board.MarkSet,
    /// Core's Hilight Digit rule (`GameSnapshot.isHilighted`): the cell holds the hilighted digit.
    hilight: bool,
};

/// Serializable display twin of core's `GameSnapshot`: every cell of its board with its drawn marks,
/// the Pencil switch, and the selected cell with its shaded region. The status line travels beside it.
pub const WireSnapshot = struct {
    cells: [board.CELL_COUNT]CellSnapshot,
    is_pencil: bool,
    selected: ?event.CellCoord,
    region: ?board.CellMask,

    /// Snapshot what `frame` draws; a cell's `marks` are the ones `marks` draws there.
    pub fn fromFrame(frame: snapshot_mod.GameSnapshot) WireSnapshot {
        var snap: WireSnapshot = .{
            .cells = undefined,
            .is_pencil = frame.isPencil(),
            .selected = frame.selected(),
            .region = regionMask(frame),
        };
        for (0..board.DIMENSION_SIZE) |r_u| {
            const row: u4 = @intCast(r_u);
            for (0..board.DIMENSION_SIZE) |c_u| {
                const col: u4 = @intCast(c_u);
                const idx = @as(usize, @intCast(row)) * board.DIMENSION_SIZE + @as(usize, @intCast(col));
                snap.cells[idx] = .{
                    .value = @backingInt(frame.value(row, col)),
                    .given = frame.isGiven(row, col),
                    .conflict = frame.isConflicting(row, col),
                    .clearable = frame.canClear(row, col),
                    .fillable = frame.canFill(row, col),
                    .marks = frame.marks(row, col),
                    .hilight = frame.isHilighted(row, col),
                };
            }
        }
        return snap;
    }

    /// The cells `frame` shades as the selected cell's region; null when none.
    fn regionMask(frame: snapshot_mod.GameSnapshot) ?board.CellMask {
        var mask: board.CellMask = 0;
        for (0..board.CELL_COUNT) |i| {
            const row: u4 = @intCast(i / board.DIMENSION_SIZE);
            const col: u4 = @intCast(i % board.DIMENSION_SIZE);
            if (frame.inRegion(row, col)) mask |= board.indexBit(i);
        }
        return if (mask == 0) null else mask;
    }

    /// What cell `idx` (row * 9 + col) shows, for its spoken label: its own state plus the selection and region.
    pub fn factsAt(self: WireSnapshot, idx: usize) cell_label.CellFacts {
        const cell = self.cells[idx];
        const row: u4 = @intCast(idx / board.DIMENSION_SIZE);
        const col: u4 = @intCast(idx % board.DIMENSION_SIZE);
        const is_selected = if (self.selected) |sel| sel.row == row and sel.col == col else false;
        const mask = self.region orelse 0;
        return .{
            .row = row,
            .col = col,
            .value = cell.value,
            .given = cell.given,
            .conflict = cell.conflict,
            .selected = is_selected,
            .in_region = mask & board.indexBit(idx) != 0,
            .hilight = cell.hilight,
            .marks = cell.marks,
        };
    }

    pub fn eql(self: WireSnapshot, other: WireSnapshot) bool {
        return std.meta.eql(self, other);
    }
};

/// JSON shape of `WireSnapshot`; the region is its cell indices, since JS numbers cannot hold 81 bits.
const JsonSnapshot = struct {
    cells: [board.CELL_COUNT]CellSnapshot,
    is_pencil: bool,
    selected: ?event.CellCoord,
    region: ?[]const u8,
};

/// One cell as JSON: its snapshot fields plus `label`, core's spoken text for it (`cell_label`). The label holds
/// no character JSON escapes.
pub fn writeCellJson(w: *std.Io.Writer, cell: CellSnapshot, facts: cell_label.CellFacts) !void {
    try std.Io.Writer.print(
        w,
        "{{\"value\":{d},\"given\":{any},\"conflict\":{any},\"clearable\":{any},\"fillable\":{any},\"marks\":{d},\"hilight\":{any},\"label\":\"",
        .{ cell.value, cell.given, cell.conflict, cell.clearable, cell.fillable, cell.marks, cell.hilight },
    );
    try cell_label.write(w, facts);
    try std.Io.Writer.writeAll(w, "\"}");
}

pub fn writeGameSnapshotJson(w: *std.Io.Writer, snap: WireSnapshot) !void {
    try std.Io.Writer.writeAll(w, "{\"cells\":[");
    for (snap.cells, 0..) |cell, i| {
        if (i > 0) try std.Io.Writer.writeAll(w, ",");
        try writeCellJson(w, cell, snap.factsAt(i));
    }
    try std.Io.Writer.print(w, "],\"is_pencil\":{any},\"selected\":", .{snap.is_pencil});
    if (snap.selected) |sel| {
        try std.Io.Writer.print(w, "{{\"row\":{d},\"col\":{d}}}", .{ sel.row, sel.col });
    } else try std.Io.Writer.writeAll(w, "null");
    try std.Io.Writer.writeAll(w, ",\"region\":");
    if (snap.region) |mask| try writeRegionJson(w, mask) else try std.Io.Writer.writeAll(w, "null");
    try std.Io.Writer.writeAll(w, "}");
}

/// The region's cell indices (row * 9 + col), ascending.
fn writeRegionJson(w: *std.Io.Writer, mask: board.CellMask) !void {
    try std.Io.Writer.writeAll(w, "[");
    var first = true;
    for (0..board.CELL_COUNT) |i| {
        if (mask & board.indexBit(i) == 0) continue;
        if (!first) try std.Io.Writer.writeAll(w, ",");
        first = false;
        try std.Io.Writer.print(w, "{d}", .{i});
    }
    try std.Io.Writer.writeAll(w, "]");
}

/// Serialize a snapshot to a heap-owned JSON string.
pub fn serializeSnapshot(allocator: std.mem.Allocator, snap: WireSnapshot) ![]u8 {
    var aw = std.Io.Writer.Allocating.init(allocator);
    defer aw.deinit();
    try writeGameSnapshotJson(&aw.writer, snap);
    var list = aw.toArrayList();
    return list.toOwnedSlice(allocator);
}

/// Parse a JSON snapshot produced by `serializeSnapshot`.
pub fn deserializeSnapshot(allocator: std.mem.Allocator, json_text: []const u8) !WireSnapshot {
    // `label` is derived on the way out, so it is not read back.
    const parsed = try std.json.parseFromSlice(JsonSnapshot, allocator, json_text, .{ .ignore_unknown_fields = true });
    defer parsed.deinit();
    var region: ?board.CellMask = null;
    if (parsed.value.region) |indices| {
        var mask: board.CellMask = 0;
        for (indices) |i| mask |= board.indexBit(i);
        region = mask;
    }
    return .{
        .cells = parsed.value.cells,
        .is_pencil = parsed.value.is_pencil,
        .selected = parsed.value.selected,
        .region = region,
    };
}

test "WireSnapshot captures value given conflict clearable fillable from the frame's board" {
    var engine = try game_engine.GameEngine.init(puzzle_gen.PuzzleGen.default(), config.Config.default());
    defer engine.deinit();
    _ = engine.exec(.{ .fill = .{ .row = 0, .col = 2, .digit = .seven } });
    _ = engine.exec(.{ .fill = .{ .row = 0, .col = 3, .digit = .seven } });

    const snap = WireSnapshot.fromFrame(snapshot_mod.build(&engine, config.Config.default(), event.Status.none));
    const idx = @as(usize, 0) * board.DIMENSION_SIZE + @as(usize, 2);
    try std.testing.expectEqual(@as(u8, 7), snap.cells[idx].value);
    try std.testing.expect(!snap.cells[idx].given);
    try std.testing.expect(snap.cells[idx].conflict);
    try std.testing.expect(snap.cells[idx].clearable);
    try std.testing.expect(snap.cells[idx].fillable);

    const given_idx = @as(usize, 0) * board.DIMENSION_SIZE + @as(usize, 0);
    try std.testing.expectEqual(@as(u8, 6), snap.cells[given_idx].value);
    try std.testing.expect(snap.cells[given_idx].given);
    try std.testing.expect(!snap.cells[given_idx].conflict);
    try std.testing.expect(!snap.cells[given_idx].clearable);
    try std.testing.expect(!snap.cells[given_idx].fillable);

    const empty_idx = @as(usize, 0) * board.DIMENSION_SIZE + @as(usize, 5);
    try std.testing.expectEqual(@as(u8, 0), snap.cells[empty_idx].value);
    try std.testing.expect(!snap.cells[empty_idx].clearable);
    try std.testing.expect(snap.cells[empty_idx].fillable);
}

test "WireSnapshot flags the cells holding the hilighted digit" {
    var engine = try game_engine.GameEngine.init(puzzle_gen.PuzzleGen.default(), config.Config.default());
    defer engine.deinit();
    // Selecting A1 hilights its digit.
    _ = engine.exec(.{ .navigate = .{ .cell = .{ .row = 0, .col = 0 } } });
    const snap = WireSnapshot.fromFrame(snapshot_mod.build(&engine, config.Config.default(), event.Status.none));
    try std.testing.expect(snap.cells[0].hilight);
    const empty_idx = @as(usize, 0) * board.DIMENSION_SIZE + @as(usize, 5);
    try std.testing.expect(!snap.cells[empty_idx].hilight);
    const json = try serializeSnapshot(std.testing.allocator, snap);
    defer std.testing.allocator.free(json);
    try std.testing.expect(std.mem.indexOf(u8, json, "\"hilight\":true") != null);
    const restored = try deserializeSnapshot(std.testing.allocator, json);
    try std.testing.expect(snap.eql(restored));
}

test "WireSnapshot JSON round-trip preserves cells, selection and region" {
    var cfg = config.Config.default();
    cfg.show_region = true;
    var engine = try game_engine.GameEngine.init(puzzle_gen.PuzzleGen.medium(), cfg);
    defer engine.deinit();
    _ = engine.exec(.{ .fill = .{ .row = 1, .col = 2, .digit = .five } });
    engine.setSelected(.{ .row = 1, .col = 2 });
    engine.setPencil(true);

    const original = WireSnapshot.fromFrame(snapshot_mod.build(&engine, cfg, event.Status.none));
    const json = try serializeSnapshot(std.testing.allocator, original);
    defer std.testing.allocator.free(json);

    try std.testing.expect(std.mem.indexOf(u8, json, "\"selected\":{\"row\":1,\"col\":2},\"region\":[0,1,2,") != null);
    const restored = try deserializeSnapshot(std.testing.allocator, json);
    try std.testing.expect(original.eql(restored));
}

test "WireSnapshot JSON gives each cell core's label, with the selection and region applied" {
    var cfg = config.Config.default();
    cfg.show_region = true;
    var engine = try game_engine.GameEngine.init(puzzle_gen.PuzzleGen.medium(), cfg);
    defer engine.deinit();
    _ = engine.exec(.{ .fill = .{ .row = 1, .col = 2, .digit = .five } });
    engine.setSelected(.{ .row = 1, .col = 2 });
    const snap = WireSnapshot.fromFrame(snapshot_mod.build(&engine, cfg, event.Status.none));
    const json = try serializeSnapshot(std.testing.allocator, snap);
    defer std.testing.allocator.free(json);

    var buf: [128]u8 = undefined;
    var w = std.Io.Writer.fixed(&buf);
    const selected_idx = 1 * board.DIMENSION_SIZE + 2;
    try cell_label.write(&w, snap.factsAt(selected_idx));
    const needle = try std.fmt.allocPrint(std.testing.allocator, "\"label\":\"{s}\"", .{w.buffered()});
    defer std.testing.allocator.free(needle);
    try std.testing.expect(std.mem.indexOf(u8, json, needle) != null);
    try std.testing.expect(std.mem.indexOf(u8, w.buffered(), cell_label.SELECTED_TEXT) != null);
    try std.testing.expect(std.mem.indexOf(u8, w.buffered(), cell_label.IN_REGION_TEXT) != null);
    try std.testing.expect(snap.factsAt(0).in_region);
    try std.testing.expect(!snap.factsAt(0).selected);
}

test "WireSnapshot JSON writes null selection and region when nothing is selected" {
    var engine = try game_engine.GameEngine.init(puzzle_gen.PuzzleGen.medium(), config.Config.default());
    defer engine.deinit();
    const snap = WireSnapshot.fromFrame(snapshot_mod.build(&engine, config.Config.default(), event.Status.none));
    const json = try serializeSnapshot(std.testing.allocator, snap);
    defer std.testing.allocator.free(json);
    try std.testing.expect(std.mem.endsWith(u8, json, ",\"selected\":null,\"region\":null}"));
}

const config = @import("../core/config.zig");
const game_engine = @import("../core/engine/game_engine.zig");
