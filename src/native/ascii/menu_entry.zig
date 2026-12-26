//! The terminal's numbered picks: the Menu's entries in the order shown, and the Settings rows and
//! choice lists, which number from the config table. A number is a position, so the drawn rows, the
//! typed pick and the tests all read one table.

const std = @import("std");
const command = @import("../../core/command.zig");
const config_table = @import("../../core/config_table.zig");

/// The titles the Menu's rows are grouped under: core's menu labels, the same words the web menu bar shows.
pub const Menu = enum {
    file,
    edit,
    view,
    help,

    /// Core's label for this menu.
    pub fn title(self: Menu) []const u8 {
        return switch (self) {
            .file => comptime command.menuOnlyFace("menu_file").label,
            .edit => comptime command.menuOnlyFace("menu_edit").label,
            .view => comptime command.menuOnlyFace("menu_view").label,
            .help => comptime command.menuOnlyFace("menu_help").label,
        };
    }
};

/// One row of the terminal Menu. Declaration order is display order, grouped under core's menu titles;
/// numbers start at 1.
pub const MenuEntry = enum {
    // File
    save,
    open,
    import,
    @"export",
    new,
    save_as,
    settings,
    quit,
    // Edit
    hint,
    solve,
    copy_puzzle,
    paste_puzzle,
    // View
    show_region,
    pencil_marks,
    game_info,
    // Help
    about,
    help,

    /// The menu this entry sits under.
    pub fn menu(self: MenuEntry) Menu {
        return switch (self) {
            .save, .open, .import, .@"export", .new, .save_as, .settings, .quit => .file,
            .hint, .solve, .copy_puzzle, .paste_puzzle => .edit,
            .show_region, .pencil_marks, .game_info => .view,
            .about, .help => .help,
        };
    }

    /// The number the player types to choose this entry.
    pub fn number(self: MenuEntry) usize {
        return @as(usize, @backingInt(self)) + 1;
    }

    /// The row's text before any state detail: core's label for the command, setting or menu entry behind it.
    pub fn label(self: MenuEntry) []const u8 {
        return switch (self) {
            .save => comptime command.face(.save).label,
            .open => comptime command.face(.open).label,
            .import => comptime command.face(.import).label,
            .@"export" => comptime command.face(.@"export").label,
            .new => comptime command.face(.new).label,
            .save_as => comptime command.face(.save_as).label,
            .game_info => comptime command.face(.game_info).label,
            .show_region => comptime config_table.row("show_region").label(),
            .hint => comptime command.face(.hint).label,
            .about => comptime command.menuOnlyFace("about").label,
            .help => comptime command.face(.help).label,
            .quit => comptime command.face(.quit).label,
            .solve => comptime command.face(.solve).label,
            .copy_puzzle => comptime command.face(.copy).label,
            .paste_puzzle => comptime command.face(.paste).label,
            .settings => comptime command.menuOnlyFace("settings").label,
            .pencil_marks => comptime config_table.row("show_marks").label(),
        };
    }

    /// The entry whose number is exactly `pick` (no sign, no leading zero); null for anything else.
    pub fn fromPick(pick: []const u8) ?MenuEntry {
        inline for (std.enums.values(MenuEntry)) |entry| {
            if (std.mem.eql(u8, pick, comptime numberText(entry))) return entry;
        }
        return null;
    }
};

/// `entry`'s number as text, known at compile time.
fn numberText(comptime entry: MenuEntry) []const u8 {
    return std.fmt.comptimePrint("{d}", .{comptime entry.number()});
}

/// The text that picks `entry` in the Menu, ending in `ending` ("" or "\n"). For tests: the Menu numbers
/// its rows from `MenuEntry`, so an inserted entry moves the numbers; tests ask the enum.
pub fn menuPick(comptime entry: MenuEntry, comptime ending: []const u8) []const u8 {
    return comptime numberText(entry) ++ ending;
}

test "MenuEntry: numbers follow the declaration order from 1" {
    try std.testing.expectEqual(@as(usize, 1), MenuEntry.save.number());
    try std.testing.expectEqual(@as(usize, std.enums.values(MenuEntry).len), MenuEntry.help.number());
}

test "MenuEntry.menu: each menu's entries are adjacent, in the order of the Menu enum" {
    var expected: usize = 0;
    for (std.enums.values(MenuEntry)) |entry| {
        const index: usize = @backingInt(entry.menu());
        try std.testing.expect(index == expected or index == expected + 1);
        expected = index;
    }
    try std.testing.expectEqual(@as(usize, std.enums.values(Menu).len - 1), expected);
}

test "Menu.title: every menu has a title from core" {
    for (std.enums.values(Menu)) |menu| try std.testing.expect(menu.title().len > 0);
}

test "MenuEntry.fromPick: every entry round-trips through its own number" {
    inline for (std.enums.values(MenuEntry)) |entry| {
        try std.testing.expectEqual(entry, MenuEntry.fromPick(menuPick(entry, "")).?);
    }
}

test "MenuEntry.fromPick: other text is not an entry" {
    const past_last = std.fmt.comptimePrint("{d}", .{std.enums.values(MenuEntry).len + 1});
    const rejected = [_][]const u8{ "", "0", "01", "+1", " 1", "x", past_last };
    for (rejected) |pick| try std.testing.expect(MenuEntry.fromPick(pick) == null);
}

test "menuPick: appends the ending to the entry's number" {
    try std.testing.expectEqualStrings("1\n", menuPick(.save, "\n"));
    try std.testing.expectEqualStrings(numberText(.new), menuPick(.new, ""));
}

/// The text that picks `field`'s row in the terminal Settings sheet, ending in `ending`. The sheet
/// numbers its rows from `config_table.rows`, so a row added there moves the numbers.
pub fn settingsPick(comptime field: []const u8, comptime ending: []const u8) []const u8 {
    inline for (config_table.rows, 1..) |r, number| {
        if (comptime std.mem.eql(u8, r.field, field)) return std.fmt.comptimePrint("{d}", .{number}) ++ ending;
    }
    @compileError("no Settings row for " ++ field);
}

/// The text that picks the choice named `choice` in `field`'s choice list, ending in `ending`.
pub fn choicePick(comptime field: []const u8, comptime choice: []const u8, comptime ending: []const u8) []const u8 {
    inline for (comptime config_table.row(field).kind.choices, 1..) |c, number| {
        if (comptime std.mem.eql(u8, c.name, choice)) return std.fmt.comptimePrint("{d}", .{number}) ++ ending;
    }
    @compileError("no choice " ++ choice ++ " for " ++ field);
}

test "settingsPick and choicePick: numbers come from the config table" {
    try std.testing.expectEqualStrings("1\n", settingsPick(config_table.rows[0].field, "\n"));
    const theme_choices = comptime config_table.row("theme").kind.choices;
    try std.testing.expectEqualStrings("2", choicePick("theme", theme_choices[1].name, ""));
}
