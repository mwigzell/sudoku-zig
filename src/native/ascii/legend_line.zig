//! Terminal legend line — formats disambiguation entries into the one-line
//! "Command: (F)ill (C)lear …" string the AsciiRenderer draws.
const std = @import("std");
const mem = std.mem;
const command = @import("../../core/command.zig");
const disambiguate = @import("disambiguate.zig");

/// Wraps one command's entry in a styler's escape pair, so a toggle that is on reads as lit.
pub const Shade = struct {
    /// The command whose entry is wrapped; null wraps none.
    command: ?[]const u8 = null,
    /// Written before that entry.
    open: []const u8 = "",
    /// Written after that entry.
    close: []const u8 = "",
};

/// Format a list of disambiguation entries into a single-line legend string.
/// Each entry becomes "(PREFIX)rest_of_name" joined by spaces.
/// Caller must free the returned string.
pub fn formatLegend(allocator: mem.Allocator, entries: []const disambiguate.DisambigEntry) mem.Allocator.Error![]u8 {
    return formatLegendShading(allocator, entries, .{});
}

/// `formatLegend` with the entry named by `shade` wrapped in its escape pair.
/// Caller must free the returned string.
pub fn formatLegendShading(
    allocator: mem.Allocator,
    entries: []const disambiguate.DisambigEntry,
    shade: Shade,
) mem.Allocator.Error![]u8 {
    if (entries.len == 0) return allocator.dupe(u8, "");

    var list: std.ArrayList(u8) = .empty;
    errdefer list.deinit(allocator);

    for (0..entries.len) |i| {
        const entry = entries[i];
        const cmd = entry.command;
        const plen = @min(entry.prefix_len, cmd.len);
        const shaded = if (shade.command) |name| mem.eql(u8, name, cmd) else false;

        if (shaded) try list.appendSlice(allocator, shade.open);
        try list.append(allocator, '(');
        try list.appendSlice(allocator, cmd[0..plen]);
        try list.append(allocator, ')');
        if (plen < cmd.len) {
            try list.appendSlice(allocator, cmd[plen..]);
        }
        if (shaded) try list.appendSlice(allocator, shade.close);

        if (i + 1 < entries.len) {
            try list.append(allocator, ' ');
        }
    }

    return list.toOwnedSlice(allocator);
}

test "formatLegendShading: only the named toggle is wrapped in the shade" {
    const allocator = std.testing.allocator;
    const entries: []const disambiguate.DisambigEntry = &[_]disambiguate.DisambigEntry{
        .{ .command = command.getName(.fill), .prefix_len = 1 },
        .{ .command = command.getName(.toggle_pencil_mode), .prefix_len = 1 },
        .{ .command = command.getName(.clear), .prefix_len = 1 },
    };
    const shade = Shade{ .command = command.getName(.toggle_pencil_mode), .open = "<", .close = ">" };

    const result = try formatLegendShading(allocator, entries, shade);
    defer allocator.free(result);

    try std.testing.expectEqualStrings("(F)ill <(P)encil> (C)lear", result);
}

test "formatLegend: five non-colliding commands → each prefix is 1 char" {
    const allocator = std.testing.allocator;

    const entries: []const disambiguate.DisambigEntry = &[_]disambiguate.DisambigEntry{
        .{ .command = command.getName(.fill), .prefix_len = 1 },
        .{ .command = command.getName(.clear), .prefix_len = 1 },
        .{ .command = command.getName(.hint), .prefix_len = 1 },
        .{ .command = command.getName(.undo), .prefix_len = 1 },
        .{ .command = command.getName(.redo), .prefix_len = 1 },
        .{ .command = command.getName(.quit), .prefix_len = 1 },
    };

    const result = try formatLegend(allocator, entries);
    defer allocator.free(result);

    try std.testing.expectEqualStrings(
        "(F)ill (C)lear (H)int (U)ndo (R)edo (Q)uit",
        result,
    );
}

test "formatLegend: hump-seed collision Save vs SaveAs" {
    const allocator = std.testing.allocator;

    const entries: []const disambiguate.DisambigEntry = &[_]disambiguate.DisambigEntry{
        .{ .command = command.getName(.save), .prefix_len = 1 },
        .{ .command = "SaveAs", .prefix_len = 2 },
    };

    const result = try formatLegend(allocator, entries);
    defer allocator.free(result);

    try std.testing.expectEqualStrings("(S)ave (Sa)veAs", result);
}

test "formatLegend: empty list returns empty string" {
    const allocator = std.testing.allocator;

    const entries: []const disambiguate.DisambigEntry = &[_]disambiguate.DisambigEntry{};

    const result = try formatLegend(allocator, entries);
    defer allocator.free(result);

    try std.testing.expectEqualStrings("", result);
}

test "formatLegend: single command returns parenthesized name" {
    const allocator = std.testing.allocator;

    const entries: []const disambiguate.DisambigEntry = &[_]disambiguate.DisambigEntry{
        .{ .command = command.getName(.quit), .prefix_len = 1 },
    };

    const result = try formatLegend(allocator, entries);
    defer allocator.free(result);

    try std.testing.expectEqualStrings("(Q)uit", result);
}

test "formatLegend: prefix_len equals command length → whole word in parens" {
    const allocator = std.testing.allocator;

    // When a collision pushes prefix_len to the full command length
    const entries: []const disambiguate.DisambigEntry = &[_]disambiguate.DisambigEntry{
        .{ .command = command.getName(.fill), .prefix_len = 4 },
    };

    const result = try formatLegend(allocator, entries);
    defer allocator.free(result);

    try std.testing.expectEqualStrings("(Fill)", result);
}

test "formatLegend: redo alone on R vs competing → dynamic prefix shift" {
    const allocator = std.testing.allocator;

    // When Redo is alone on 'R': prefix_len=1 → (R)edo
    const solo_entries: []const disambiguate.DisambigEntry = &[_]disambiguate.DisambigEntry{
        .{ .command = command.getName(.fill), .prefix_len = 1 },
        .{ .command = command.getName(.clear), .prefix_len = 1 },
        .{ .command = command.getName(.undo), .prefix_len = 1 },
        .{ .command = command.getName(.redo), .prefix_len = 1 },
        .{ .command = command.getName(.quit), .prefix_len = 1 },
    };

    {
        const result = try formatLegend(allocator, solo_entries);
        defer allocator.free(result);

        // Should contain "(R)edo" when prefix_len is 1
        try std.testing.expect(std.mem.indexOf(u8, result, "(R)edo") != null);
    }

    // When Recents joins: Redo needs prefix_len=2 → (RE)do
    const competing_entries: []const disambiguate.DisambigEntry = &[_]disambiguate.DisambigEntry{
        .{ .command = command.getName(.fill), .prefix_len = 1 },
        .{ .command = command.getName(.clear), .prefix_len = 1 },
        .{ .command = command.getName(.undo), .prefix_len = 1 },
        .{ .command = command.getName(.redo), .prefix_len = 2 }, // needs RE now
        .{ .command = command.getName(.quit), .prefix_len = 1 },
    };

    {
        const result = try formatLegend(allocator, competing_entries);
        defer allocator.free(result);

        // Redo should show (Re)do when prefix_len is 2
        try std.testing.expect(std.mem.indexOf(u8, result, "(Re)do") != null);
    }
}
