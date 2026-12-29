//! Legend entity — which commands a game state can show, and their names in
//! main-line order. The terminal's own line formatting lives in the terminal.

const std = @import("std");
const command = @import("../command.zig");

/// Wasm `getLegend()` JSON property for File → Export (`export` is a Zig keyword — use `Legend.@"export"`).
pub const wire_export_json_key = "export";

/// Legend entity — which commands are displayable in the current game state.
pub const Legend = struct {
    fill: bool,
    clear: bool,
    hint: bool = false,
    quit: bool,
    undo: bool,
    redo: bool,
    /// Rewind to Bookmark: on only when a bookmark sits behind the current move.
    rewind: bool = false,
    menu: bool,
    save: bool,
    open: bool,
    new: bool,
    save_as: bool,
    /// Session menu: import a one-line puzzle file (web).
    import: bool = false,
    /// Session menu: export current grid as a one-line puzzle file (web). Wire key: `wire_export_json_key`.
    @"export": bool = false,
    /// Edit menu: copy current grid as a one-line puzzle string (web clipboard).
    copy: bool = false,
    /// Edit menu: paste a one-line puzzle from the clipboard (web).
    paste: bool = false,
    /// Menu Solve. Off when the board is full or has any conflict.
    solve: bool = false,
    /// Terminal line: the Pencil switch (web and Android show it as the Pencil button).
    pencil: bool = false,
    /// Terminal line: the Auto Pencil switch (web and Android show it as the Auto Pencil button).
    auto_pencil: bool = false,
    /// Game Info: on while a game is loaded, so there are facts to show.
    game_info: bool = false,

    /// Fill `names` with main-line terminal commands (play loop + menu entry), in the order of the pad bar:
    /// Fill, Clear, Undo, Redo, Pencil, AutoPencil, Hint, then Menu, Navigate, Bookmark, Rewind, Time and Quit.
    pub fn getNames(self: Legend, names: *[command.Commands.len][]const u8) usize {
        var count: usize = 0;
        // Bookmark and Navigate are always offered: pinning and moving work on any board.
        // Rewind joins the line only when a bookmark sits behind the current move.
        const offers = [_]struct { on: bool, name: []const u8 }{
            .{ .on = self.fill, .name = command.getName(.fill) },
            .{ .on = self.clear, .name = command.getName(.clear) },
            .{ .on = self.undo, .name = command.getName(.undo) },
            .{ .on = self.redo, .name = command.getName(.redo) },
            .{ .on = self.pencil, .name = command.getName(.toggle_pencil_mode) },
            .{ .on = self.auto_pencil, .name = command.AUTO_PENCIL_NAME },
            .{ .on = self.hint, .name = command.getName(.hint) },
            .{ .on = self.menu, .name = command.MENU_NAME },
            .{ .on = true, .name = command.getName(.navigate) },
            .{ .on = true, .name = command.getName(.bookmark) },
            .{ .on = self.rewind, .name = command.getName(.rewind) },
            // The stopwatch always exists while a game is played, so Time is always offered.
            .{ .on = true, .name = command.getName(.time) },
            .{ .on = self.quit, .name = command.getName(.quit) },
        };
        for (offers) |offer| {
            if (!offer.on) continue;
            names[count] = offer.name;
            count += 1;
        }
        return count;
    }
};

// ---------------------------------------------------------------------------
// Tests (co-located)
// ---------------------------------------------------------------------------

/// A main-line legend with every command on; `rewind` is the only thing the tests vary.
fn mainLineLegend(rewind: bool) Legend {
    return .{
        .fill = true,
        .pencil = true,
        .auto_pencil = true,
        .clear = true,
        .hint = true,
        .quit = true,
        .undo = true,
        .redo = true,
        .menu = true,
        .save = true,
        .open = true,
        .new = true,
        .save_as = true,
        .rewind = rewind,
    };
}

/// Whether the drawn line holds `wanted`.
fn hasName(names: []const []const u8, wanted: []const u8) bool {
    for (names) |name| if (std.mem.eql(u8, name, wanted)) return true;
    return false;
}

test "getNames: main line offers menu not session commands" {
    var names: [command.Commands.len][]const u8 = undefined;
    const count = (Legend{
        .fill = true,
        .pencil = true,
        .clear = true,
        .hint = true,
        .quit = true,
        .undo = false,
        .redo = false,
        .menu = true,
        .save = true,
        .open = true,
        .new = true,
        .save_as = true,
    }).getNames(&names);
    try std.testing.expectEqual(@as(usize, 9), count);
    for ([_][]const u8{ "Fill", "Pencil", "Clear", "Hint", "Quit", "Bookmark", "Navigate", "Menu", "Time" }) |wanted| {
        try std.testing.expect(hasName(names[0..count], wanted));
    }
    try std.testing.expect(!hasName(names[0..count], "AutoPencil"));
}

test "getNames: the line follows the pad bar, with Menu, Navigate, Bookmark, Rewind, Time and Quit after Hint" {
    var names: [command.Commands.len][]const u8 = undefined;
    const count = mainLineLegend(true).getNames(&names);
    const expected = [_][]const u8{
        "Fill", "Clear", "Undo",     "Redo",     "Pencil", "AutoPencil",
        "Hint", "Menu",  "Navigate", "Bookmark", "Rewind", "Time",
        "Quit",
    };
    try std.testing.expectEqual(expected.len, count);
    for (expected, names[0..count]) |want, got| try std.testing.expectEqualStrings(want, got);
}

test "getNames: Bookmark is always offered, Rewind only when it can act" {
    var names: [command.Commands.len][]const u8 = undefined;
    const offered = mainLineLegend(true).getNames(&names);
    try std.testing.expect(hasName(names[0..offered], "Bookmark"));
    try std.testing.expect(hasName(names[0..offered], "Rewind"));

    const plain = mainLineLegend(false).getNames(&names);
    try std.testing.expectEqual(offered - 1, plain);
    try std.testing.expect(hasName(names[0..plain], "Bookmark"));
    try std.testing.expect(!hasName(names[0..plain], "Rewind"));
    try std.testing.expect(hasName(names[0..plain], "Menu"));
}
