//! The terminal's numbered picks: the Menu's entries in the order shown, and the Settings rows and
//! choice lists, which number from the config table. A number is a position, so the drawn rows, the
//! typed pick and the tests all read one table.

const std = @import("std");
const config_table = @import("../../core/config_table.zig");

/// One row of the terminal Menu. Declaration order is display order; numbers start at 1.
pub const MenuEntry = enum {
    save,
    open,
    import,
    @"export",
    new,
    save_as,
    show_region,
    hint,
    about,
    help,
    quit,
    solve,
    copy_puzzle,
    paste_puzzle,
    settings,
    pencil_marks,

    /// The number the player types to choose this entry.
    pub fn number(self: MenuEntry) usize {
        return @as(usize, @backingInt(self)) + 1;
    }

    /// The row's text before any state detail; the config-backed rows borrow the table's label.
    pub fn label(self: MenuEntry) []const u8 {
        return switch (self) {
            .save => "Save",
            .open => "Open",
            .import => "Import",
            .@"export" => "Export",
            .new => "New",
            .save_as => "Save As",
            .show_region => comptime config_table.row("show_region").label,
            .hint => "Hint",
            .about => "About",
            .help => "Help",
            .quit => "Quit",
            .solve => "Solve",
            .copy_puzzle => "Copy puzzle",
            .paste_puzzle => "Paste puzzle",
            .settings => "Settings",
            .pencil_marks => comptime config_table.row("show_marks").label,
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
    try std.testing.expectEqual(@as(usize, std.enums.values(MenuEntry).len), MenuEntry.pencil_marks.number());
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
