// Command vocabulary of the game — data tags + parse entry point.
const cell_module = @import("board/cell.zig");
const config = @import("config.zig");
const config_table = @import("config_table.zig");

// ---------------------------------------------------------------------------
// Command Data Types — domain-neutral, consumed by GameEngine.exec()
// ---------------------------------------------------------------------------

pub const FillData = struct { row: u4, col: u4, digit: cell_module.CellValue };
pub const ClearData = struct { row: u4, col: u4 };
/// Select the cell at (row, col).
pub const SelectData = struct { row: u4, col: u4 };
/// A direction on the board; core resolves it to one cell.
pub const Direction = enum { up, down, left, right };
/// How far one move goes: one cell, or the same position in the neighbouring box.
pub const MoveUnit = enum { cell, box };
/// One move from the selected cell: `direction` by `unit`.
pub const MoveData = struct { direction: Direction, unit: MoveUnit = .cell };
/// Where Navigate goes: to a named cell, or one move from the selection.
pub const NavigateData = union(enum) { cell: SelectData, move: MoveData };
pub const HintData = struct {
    row: ?u4 = null,
    col: ?u4 = null,
};
/// A press on the board: the cell it landed on, or no cell when it landed anywhere else.
/// Core decides what it means: it ends a hilight, else it selects or deselects the cell.
pub const PressData = struct {
    row: ?u4 = null,
    col: ?u4 = null,
};
pub const SaveData = struct { path: ?[]const u8 };

pub const OpenData = struct { path: ?[]const u8 };
/// New game: `difficulty` (default: the configured one) becomes the game's difficulty.
pub const NewData = struct { difficulty: ?config.Difficulty = null };
pub const ImportData = struct { path: ?[]const u8 };
pub const ExportData = struct { path: ?[]const u8 };
pub const PasteData = struct { line: ?[]const u8 };

pub const CommandTag = enum {
    fill,
    clear,
    quit,
    undo,
    redo,
    /// Pin the current history position as the bookmark.
    bookmark,
    /// Undo back to the bookmark in one step.
    rewind,
    save,
    open,
    import,
    @"export",
    copy,
    paste,
    new,
    save_as,
    solve_for_me,
    hint,
    set_config,
    /// Android Back at the main screen: asks to save when the game is unsaved, then ends.
    save_guard,
    toggle_pencil_mode,
    select,
    deselect,
    /// Hilight every cell holding the digit at (row, col); a transient view, never saved.
    hilight_digit,
    /// A press on a cell or on nothing: it ends a hilight, else selects or deselects the cell.
    press,
    /// Move the selection to a named cell or one move from the selected cell; core resolves the cell.
    navigate,
};

/// Command a player can issue to the game.
pub const Command = union(CommandTag) {
    fill: FillData,
    clear: ClearData,
    quit: void,
    undo: void,
    redo: void,
    bookmark: void,
    rewind: void,
    save: SaveData,
    open: OpenData,
    import: ImportData,
    @"export": ExportData,
    copy: void,
    paste: PasteData,
    new: NewData,
    save_as: SaveData,
    solve_for_me: void,
    hint: HintData,
    /// Change one Config field; core checks the field and value against the config table.
    set_config: config_table.Change,
    /// Android Back at the main screen; a meta command with no name, key or typed form.
    save_guard: void,
    toggle_pencil_mode: void,
    select: SelectData,
    deselect: void,
    hilight_digit: SelectData,
    press: PressData,
    navigate: NavigateData,
};

pub const ParseResultTag = enum { valid, error_msg, menu };

/// Result of reading one terminal line.
pub const ParseCommandResult = union(ParseResultTag) {
    valid: Command,
    error_msg: []const u8,
    /// The player opened the Menu and backed out without a pick: the shell shows the game again.
    /// Terminal-only; it never becomes a core command.
    menu: void,
};

// ---------------------------------------------------------------------------
// Comptime command registration table
// ---------------------------------------------------------------------------

/// One typed word. `tag` is null for a word that never becomes a core command (the terminal's Menu).
pub const CommandTableEntry = struct {
    tag: ?CommandTag,
    name: []const u8,
};

/// The typed word that opens the terminal Menu.
pub const MENU_NAME = "Menu";

/// Main-line terminal legend and prefix dispatch.
pub const Commands = &[_]CommandTableEntry{
    .{ .tag = .fill, .name = "Fill" },
    .{ .tag = .clear, .name = "Clear" },
    .{ .tag = .hint, .name = "Hint" },
    .{ .tag = .quit, .name = "Quit" },
    .{ .tag = .undo, .name = "Undo" },
    .{ .tag = .redo, .name = "Redo" },
    .{ .tag = null, .name = MENU_NAME },
    .{ .tag = .toggle_pencil_mode, .name = "Pencil" },
    // Both are always dispatchable; the legend line lists Rewind only when it can act.
    .{ .tag = .bookmark, .name = "Bookmark" },
    .{ .tag = .rewind, .name = "Rewind" },
    // Typed `digit e5` (or `d e5`); bare `digit` is a `press` on no cell, which clears a hilight.
    .{ .tag = .hilight_digit, .name = "Digit" },
    // Typed `N e5`, `N up` or `N box up`.
    .{ .tag = .navigate, .name = "Navigate" },
};

/// Session commands reachable from the terminal menu (not main-line legend).
pub const SessionCommands = &[_]CommandTableEntry{
    .{ .tag = .save, .name = "Save" },
    .{ .tag = .open, .name = "Open" },
    .{ .tag = .import, .name = "Import" },
    .{ .tag = .@"export", .name = "Export" },
    .{ .tag = .copy, .name = "Copy" },
    .{ .tag = .paste, .name = "Paste" },
    .{ .tag = .new, .name = "New" },
    .{ .tag = .save_as, .name = "SaveAs" },
    .{ .tag = .solve_for_me, .name = "Solve" },
};

/// Look up the display name for a command tag from the comptime tables.
pub fn getName(tag: CommandTag) []const u8 {
    for (Commands) |entry|
        if (entry.tag == tag) return entry.name;
    for (SessionCommands) |entry|
        if (entry.tag == tag) return entry.name;
    @panic("unreachable: unknown command tag");
}

// ---------------------------------------------------------------------------
// Dialog results — renderer returns these after user interaction
// ---------------------------------------------------------------------------

/// Result of a save dialog interaction.
pub const SaveFileResult = union(enum) {
    FileName: []u8, // Owned allocated filename to save to
    Cancelled,
};

/// Result of an open dialog interaction.
pub const OpenFileResult = SaveFileResult;

/// Result of an import dialog interaction.
pub const ImportFileResult = SaveFileResult;
/// Result of an export dialog interaction.
pub const ExportFileResult = SaveFileResult;

// ---------------------------------------------------------------------------
// Tests — types are correct and getName works
// ---------------------------------------------------------------------------

const std = @import("std");

test "CommandTag enum has 25 variants" {
    const info = @typeInfo(CommandTag).@"enum";
    try std.testing.expectEqual(@as(usize, 25), info.field_names.len);
}

test "getName returns correct display name for each tag" {
    try std.testing.expectEqualStrings("Fill", getName(.fill));
    try std.testing.expectEqualStrings("Clear", getName(.clear));
    try std.testing.expectEqualStrings("Quit", getName(.quit));
    try std.testing.expectEqualStrings("Undo", getName(.undo));
    try std.testing.expectEqualStrings("Redo", getName(.redo));
    try std.testing.expectEqualStrings("Bookmark", getName(.bookmark));
    try std.testing.expectEqualStrings("Rewind", getName(.rewind));
    try std.testing.expectEqualStrings("Save", getName(.save));
    try std.testing.expectEqualStrings("Open", getName(.open));
    try std.testing.expectEqualStrings("Import", getName(.import));
    try std.testing.expectEqualStrings("Export", getName(.@"export"));
    try std.testing.expectEqualStrings("Copy", getName(.copy));
    try std.testing.expectEqualStrings("Paste", getName(.paste));
    try std.testing.expectEqualStrings("SaveAs", getName(.save_as));
    try std.testing.expectEqualStrings("Solve", getName(.solve_for_me));
    try std.testing.expectEqualStrings("Hint", getName(.hint));
}

test "comptime invariant: CommandTag covers terminal line plus session and config commands" {
    const enum_field_count = @typeInfo(CommandTag).@"enum".field_names.len;
    // Commands (less the tagless Menu word) + SessionCommands + set_config, save_guard, select/deselect and press cover all CommandTag variants.
    try std.testing.expectEqual(enum_field_count, Commands.len + SessionCommands.len + 4);
}

test "comptime invariant: Bookmark and Rewind are main-line terminal commands" {
    var has_bookmark = false;
    var has_rewind = false;
    for (Commands) |entry| {
        if (entry.tag == .bookmark) has_bookmark = true;
        if (entry.tag == .rewind) has_rewind = true;
    }
    try std.testing.expect(has_bookmark);
    try std.testing.expect(has_rewind);
}
