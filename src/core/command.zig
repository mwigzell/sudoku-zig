// Command vocabulary of the game — data tags + parse entry point.
const cell_module = @import("board/cell.zig");
const config = @import("config.zig");
const config_table = @import("config_table.zig");
const Face = @import("face.zig").Face;
const icons = @import("icons.zig");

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
/// Where Navigate goes: to a named cell, one move from the selection, or nowhere (`none`).
pub const NavigateData = union(enum) { cell: SelectData, move: MoveData, none: void };
/// What a `stopwatch` command asks of the stopwatch itself; the Time dialog is the `time` command.
pub const StopwatchAction = enum { pause, play };
pub const HintData = struct {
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
    solve,
    /// Restart the game from its givens, after the player confirms.
    reset,
    hint,
    set_config,
    /// Android Back at the main screen: asks to save when the game is unsaved, then ends.
    save_guard,
    toggle_pencil_mode,
    /// Move the selection to a named cell or one move from the selected cell; core resolves the cell.
    navigate,
    /// Open the Help viewer on the contents.
    help,
    /// Show the facts about the game being played.
    game_info,
    /// Open the Time dialog: the stopwatch's time and its Pause or Play button.
    time,
    /// Pause or resume the stopwatch from outside the Time dialog (the page was hidden).
    stopwatch,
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
    solve: void,
    reset: void,
    hint: HintData,
    /// Change one Config field; core checks the field and value against the config table.
    set_config: config_table.Change,
    /// Android Back at the main screen; a meta command with no name, key or typed form.
    save_guard: void,
    toggle_pencil_mode: void,
    navigate: NavigateData,
    help: void,
    game_info: void,
    time: void,
    /// Pause or play the stopwatch; a meta command with no name, key or typed form.
    stopwatch: StopwatchAction,
};

pub const ParseResultTag = enum { valid, error_msg, menu, auto_pencil };

/// Result of reading one terminal line.
pub const ParseCommandResult = union(ParseResultTag) {
    valid: Command,
    error_msg: []const u8,
    /// The player opened the Menu and backed out without a pick: the shell shows the game again.
    /// Terminal-only; it never becomes a core command.
    menu: void,
    /// The player typed the AutoPencil word. Terminal-only: the shell turns it into one `set_config` that
    /// flips `auto_pencil`, the same command the web pad sends.
    auto_pencil: void,
};

// ---------------------------------------------------------------------------
// Comptime command registration table
// ---------------------------------------------------------------------------

/// What a command does beyond its face; every front end and core seam reads it from `facts`, so a new
/// `CommandTag` is classified once, in its table entry.
pub const Facts = struct {
    /// The command changes what the saved game holds, so autosave writes it afterwards.
    triggers_autosave: bool = false,
    /// The command throws the current game away (a load, a new game, or exit; Android's Back is
    /// `save_guard`), so every front end's guard asks before running it while the game holds unsaved changes.
    discards_game: bool = false,
    /// The command's change belongs in `config.json`.
    persists_config: bool = false,
    /// The core command flow carries the command out; the engine's `exec` never sees it.
    runs_in_flow: bool = false,
    /// Words Menu or Play controls in the Help catalog must contain for this command; null when the Help
    /// text does not name it (`quit` is native-only and has its own Game Controls text).
    help_term: ?[]const u8 = null,
};

/// One command's entry: its `face` (label, typed word, icon, aria name, Help link) and its `facts`. `tag` is
/// null for a word that never becomes a core command (the terminal's Menu and AutoPencil), which names its row
/// in the command table JSON with `untagged_key`.
pub const CommandTableEntry = struct {
    tag: ?CommandTag,
    face: Face,
    facts: Facts = .{},
    /// The row's key in the command table JSON when `tag` is null.
    untagged_key: []const u8 = "",

    /// The row's key in the command table JSON: the tag's name, or `untagged_key`.
    pub fn key(self: CommandTableEntry) []const u8 {
        return if (self.tag) |tag| @tagName(tag) else self.untagged_key;
    }

    /// The word the player types for this command; every command entry has one.
    pub fn typed(self: CommandTableEntry) []const u8 {
        return self.face.typed.?;
    }
};

/// The typed word that opens the terminal Menu.
pub const MENU_NAME = "Menu";

/// The typed word that switches Auto Pencil on and off in the terminal.
pub const AUTO_PENCIL_NAME = "AutoPencil";

/// Help entry for the keys of the play pad.
const HELP_PAD = "play_pad";
/// Help entry for the File menu's commands.
const HELP_FILE = "menu_file";
/// Help entry for the Edit menu's commands.
const HELP_EDIT = "menu_edit";

/// Main-line terminal legend and prefix dispatch.
pub const Commands = &[_]CommandTableEntry{
    .{
        .tag = .fill,
        .face = Face.init("Fill", .{ .typed = "Fill", .help = HELP_PAD }),
        .facts = .{ .triggers_autosave = true, .help_term = "digits" },
    },
    .{
        .tag = .clear,
        .face = Face.init("Clear", .{
            .typed = "Clear",
            .icon = icons.eraser,
            .aria = "Clear selected cell",
            .help = HELP_PAD,
        }),
        .facts = .{ .triggers_autosave = true, .help_term = "Clear" },
    },
    .{
        .tag = .hint,
        .face = Face.init("Hint", .{ .typed = "Hint", .icon = icons.bulb, .help = HELP_PAD }),
        .facts = .{ .triggers_autosave = true, .help_term = "Hint" },
    },
    .{ .tag = .quit, .face = Face.init("Quit", .{ .typed = "Quit" }), .facts = .{ .discards_game = true } },
    .{
        .tag = .undo,
        .face = Face.init("Undo", .{ .typed = "Undo", .icon = icons.undo, .help = HELP_PAD }),
        .facts = .{ .triggers_autosave = true, .help_term = "Undo" },
    },
    .{
        .tag = .redo,
        .face = Face.init("Redo", .{ .typed = "Redo", .icon = icons.redo, .help = HELP_PAD }),
        .facts = .{ .triggers_autosave = true, .help_term = "Redo" },
    },
    .{ .tag = null, .untagged_key = "menu", .face = Face.init("Menu", .{ .typed = MENU_NAME }) },
    // The saved game holds the pencil flag, so changing it is written at once.
    .{
        .tag = .toggle_pencil_mode,
        .face = Face.init("Pencil", .{
            .typed = "Pencil",
            .icon = icons.pencil,
            .aria = "Pencil switch",
            .help = "pencil",
        }),
        .facts = .{ .triggers_autosave = true, .help_term = "Pencil" },
    },
    // Both are always dispatchable; the legend line lists Rewind only when it can act. A bookmark is saved
    // data too, so pinning or rewinding writes what the game now holds.
    .{
        .tag = .bookmark,
        .face = Face.init("Set Bookmark", .{ .typed = "Bookmark", .help = HELP_EDIT }),
        .facts = .{ .triggers_autosave = true, .help_term = "Set Bookmark" },
    },
    .{
        .tag = .rewind,
        .face = Face.init("Rewind to Bookmark", .{ .typed = "Rewind", .help = HELP_EDIT }),
        .facts = .{ .triggers_autosave = true, .help_term = "Rewind to Bookmark" },
    },
    // Typed `N e5`, `N up`, `N box up` or bare `N`. The saved game holds the selected cell, so it is written at once.
    .{
        .tag = .navigate,
        .face = Face.init("Navigate", .{ .typed = "Navigate", .help = "select" }),
        .facts = .{ .triggers_autosave = true },
    },
    // The stopwatch label's click on web and Android; typed on the terminal. It changes nothing in the game.
    .{
        .tag = .time,
        .face = Face.init("Time", .{ .typed = "Time", .help = "menu_view" }),
        .facts = .{ .runs_in_flow = true, .triggers_autosave = true, .help_term = "**Time**" },
    },
    // A typed word for the Auto Pencil setting: no tag of its own, since the change is `set_config`.
    .{
        .tag = null,
        .untagged_key = "auto_pencil",
        .face = Face.init("Auto Pencil", .{
            .typed = AUTO_PENCIL_NAME,
            .icon = icons.auto_pencil,
            .help = "pencil",
        }),
    },
};

/// Session commands reachable from the terminal menu (not main-line legend).
pub const SessionCommands = &[_]CommandTableEntry{
    .{
        .tag = .save,
        .face = Face.init("Save", .{ .typed = "Save", .help = HELP_FILE }),
        .facts = .{ .runs_in_flow = true, .help_term = "**Save**" },
    },
    // A load writes nothing: the loaded bytes are the game; autosave runs after the player's next change.
    .{
        .tag = .open,
        .face = Face.init("Open", .{ .typed = "Open", .help = HELP_FILE }),
        .facts = .{ .discards_game = true, .runs_in_flow = true, .help_term = "**Open**" },
    },
    .{
        .tag = .import,
        .face = Face.init("Import", .{ .typed = "Import", .help = HELP_FILE }),
        .facts = .{ .discards_game = true, .runs_in_flow = true, .help_term = "**Import**" },
    },
    .{
        .tag = .@"export",
        .face = Face.init("Export", .{ .typed = "Export", .help = HELP_FILE }),
        .facts = .{ .runs_in_flow = true, .help_term = "**Export**" },
    },
    .{
        .tag = .copy,
        .face = Face.init("Copy", .{ .typed = "Copy", .help = HELP_EDIT }),
        .facts = .{ .runs_in_flow = true, .help_term = "**Copy**" },
    },
    .{
        .tag = .paste,
        .face = Face.init("Paste", .{ .typed = "Paste", .help = HELP_EDIT }),
        .facts = .{ .discards_game = true, .runs_in_flow = true, .help_term = "**Paste**" },
    },
    .{
        .tag = .new,
        .face = Face.init("New", .{ .typed = "New", .help = HELP_FILE }),
        .facts = .{ .discards_game = true, .runs_in_flow = true, .help_term = "**New**" },
    },
    .{
        .tag = .save_as,
        .face = Face.init("Save As", .{ .typed = "SaveAs", .help = HELP_FILE }),
        .facts = .{ .runs_in_flow = true, .help_term = "**Save As**" },
    },
    .{
        .tag = .solve,
        .face = Face.init("Solve", .{ .typed = "Solve", .help = HELP_EDIT }),
        .facts = .{ .triggers_autosave = true, .help_term = "**Solve**" },
    },
    // The flow asks for confirmation first; the restart is a change even when no move was made.
    .{
        .tag = .reset,
        .face = Face.init("Reset", .{ .typed = "Reset", .help = HELP_EDIT }),
        .facts = .{ .runs_in_flow = true, .triggers_autosave = true, .help_term = "**Reset**" },
    },
    .{
        .tag = .help,
        .face = Face.init("Help", .{ .typed = "Help" }),
        .facts = .{ .runs_in_flow = true },
    },
    .{
        .tag = .game_info,
        .face = Face.init("Game Info", .{ .typed = "Info", .help = HELP_FILE }),
        .facts = .{ .runs_in_flow = true, .help_term = "**Game Info**" },
    },
};

/// A command with no face: the wire's own meta commands, which no player types or sees in a menu.
const MetaEntry = struct {
    tag: CommandTag,
    facts: Facts,
};

/// `set_config`, `save_guard` and `stopwatch`: all run in the core command flow.
const MetaCommands = &[_]MetaEntry{
    .{ .tag = .set_config, .facts = .{ .persists_config = true, .runs_in_flow = true } },
    .{ .tag = .save_guard, .facts = .{ .discards_game = true, .runs_in_flow = true } },
    .{ .tag = .stopwatch, .facts = .{ .runs_in_flow = true, .triggers_autosave = true } },
};

/// A menu entry that runs no core command: the front end carries it out (opening Settings or About).
pub const MenuOnlyEntry = struct {
    /// The entry's key in the command table JSON.
    key: []const u8,
    face: Face,
};

/// Menu entries with a face but no command behind them: the four menu titles every menu is grouped under,
/// and the entries the front end carries out itself.
pub const MenuOnly = &[_]MenuOnlyEntry{
    .{ .key = "menu_file", .face = Face.init("File", .{ .help = HELP_FILE }) },
    .{ .key = "menu_edit", .face = Face.init("Edit", .{ .help = HELP_EDIT }) },
    .{ .key = "menu_view", .face = Face.init("View", .{ .help = "menu_view" }) },
    .{ .key = "menu_help", .face = Face.init("Help", .{ .help = "menu_help" }) },
    .{ .key = "settings", .face = Face.init("Settings", .{ .help = "settings" }) },
    .{ .key = "about", .face = Face.init("About", .{}) },
};

/// The face of the menu-only entry `key` (`menu_file`, `settings`, `about`, ...); a key not in `MenuOnly` is a bug.
pub fn menuOnlyFace(comptime key: []const u8) Face {
    for (MenuOnly) |entry|
        if (std.mem.eql(u8, entry.key, key)) return entry.face;
    @compileError("no menu-only entry named " ++ key);
}

/// Look up the typed word for a command tag from the comptime tables.
pub fn getName(tag: CommandTag) []const u8 {
    return face(tag).typed.?;
}

/// The facts of the command `tag`, from the comptime tables; a tag in none of them is a bug.
pub fn facts(tag: CommandTag) Facts {
    for (Commands ++ SessionCommands) |entry|
        if (entry.tag == tag) return entry.facts;
    for (MetaCommands) |entry|
        if (entry.tag == tag) return entry.facts;
    @panic("unreachable: unknown command tag");
}

/// The Help entry that explains command `tag`, or null when it has no face or its face names no entry.
/// Core uses it to remember what the player last used, so every front end opens Help on the same entry.
pub fn helpEntryId(tag: CommandTag) ?[]const u8 {
    for (Commands ++ SessionCommands) |entry| {
        if (entry.tag == tag) return entry.face.help;
    }
    return null;
}

/// The face of the command `tag`, from the comptime tables.
pub fn face(tag: CommandTag) Face {
    for (Commands) |entry|
        if (entry.tag == tag) return entry.face;
    for (SessionCommands) |entry|
        if (entry.tag == tag) return entry.face;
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

test "CommandTag enum has 26 variants" {
    const info = @typeInfo(CommandTag).@"enum";
    try std.testing.expectEqual(@as(usize, 26), info.field_names.len);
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
    try std.testing.expectEqualStrings("Solve", getName(.solve));
    try std.testing.expectEqualStrings("Hint", getName(.hint));
}

test "comptime invariant: CommandTag covers terminal line plus session and config commands" {
    const enum_field_count = @typeInfo(CommandTag).@"enum".field_names.len;
    // Commands and SessionCommands hold every tag with a face, plus the tagless Menu and AutoPencil words; the
    // MetaCommands hold the tags with none.
    const tagless_words = 2;
    const tables = Commands.len + SessionCommands.len + MetaCommands.len;
    try std.testing.expectEqual(enum_field_count, tables - tagless_words);
}

test "every command row has a label and a typed word" {
    for (Commands ++ SessionCommands) |entry| {
        try std.testing.expect(entry.face.label.len > 0);
        try std.testing.expect(entry.typed().len > 0);
    }
}

test "a row's label can differ from its typed word" {
    try std.testing.expectEqualStrings("Save As", face(.save_as).label);
    try std.testing.expectEqualStrings("SaveAs", getName(.save_as));
    try std.testing.expectEqualStrings("Pencil switch", face(.toggle_pencil_mode).ariaName());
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
