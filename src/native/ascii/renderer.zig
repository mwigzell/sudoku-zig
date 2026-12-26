const about = @import("../../core/about.zig");
const build_info = @import("../../build_info.zig");
const about_format = @import("about_format.zig");
const board = @import("../../core/board/board.zig");
const cell = @import("../../core/board/cell.zig");
const parser = @import("parser.zig");
const legend_line = @import("legend_line.zig");
const disambiguate = @import("disambiguate.zig");

/// Shown when no command can be typed at the prompt.
const NO_COMMANDS_MSG = "No commands are available right now.";
const _command = @import("../../core/command.zig");
const styler = @import("styler.zig");
const std = @import("std");
const Io = std.Io;
const facade = @import("../../core/renderer/facade.zig");
const input_source = @import("../../native/input_source.zig");
const puzzle_gen = @import("../../core/puzzle_gen/mod.zig");

const config = @import("../../core/config.zig");
const config_table = @import("../../core/config_table.zig");
const menu_entry = @import("menu_entry.zig");
const MenuEntry = menu_entry.MenuEntry;
const menuPick = menu_entry.menuPick;
const settingsPick = menu_entry.settingsPick;
const choicePick = menu_entry.choicePick;
const logger = @import("../../core/logger.zig");
const Difficulty = @import("../../core/puzzle_gen/mod.zig").Difficulty;
const flow_step = @import("../../core/flow/step.zig");
const ask_text = @import("../../core/flow/ask_text.zig");
const help_catalog = @import("../../core/help/catalog.zig");
const FrontEnd = @import("../../core/front_end.zig").FrontEnd;
const help_markdown = @import("../../core/help/markdown.zig");
const help_view = @import("help_view.zig");

const log = logger.Logger(.renderer);

/// Terminal input that ends (EOF) or fails closes the open dialog; that is the player leaving it.
fn noteInputEnded(what: []const u8, err: anyerror) void {
    log.info("expected: terminal input ended, {s} ({s})", .{ what, @errorName(err) });
}

/// A dialog that could not run (its prompt could not be written) leaves the command undone.
fn noteDialogFailed(what: []const u8, err: anyerror) bool {
    log.err("{s} dialog failed: {s}", .{ what, @errorName(err) });
    return false;
}

/// Terminal renderer for the 9x9 Sudoku board.
///
/// Native terminal Facade implementation (ASCII/ANSI). Web presentation is JS
/// from wasm JSON; it does not implement this vtable today.
///
/// Parameterised over StylerType so tests can use PlainStyler and
/// production code swaps in ANSI-capable styler at runtime.

// Box-drawing border strings - shared constants for the 9x9 grid.
pub fn columnHeader() []const u8 {
    return "   A B C │ D E F │ G H I \n";
}

pub fn topBorder() []const u8 {
    return " ╭───────┼───────┼───────╮\n";
}

pub fn midBorder() []const u8 {
    return " ├───────┼───────┼───────┤\n";
}

pub fn bottomBorder() []const u8 {
    return " ╰───────┴───────┴───────╯\n";
}

/// The large board's border run across one box of three large cells.
const LARGE_BOX_RULE = rule: {
    var run: []const u8 = "";
    for (0..board.BOX_DIMENSION * styler.LARGE_CELL_COLS) |_| run = run ++ "─";
    break :rule run;
};
/// Large board (pencil marks shown): column letters centred over each large cell.
const LARGE_COLUMN_HEADER = "    A    B    C  │  D    E    F  │  G    H    I  \n";
const LARGE_TOP_BORDER = " ╭" ++ LARGE_BOX_RULE ++ "┼" ++ LARGE_BOX_RULE ++ "┼" ++ LARGE_BOX_RULE ++ "╮\n";
const LARGE_MID_BORDER = " ├" ++ LARGE_BOX_RULE ++ "┼" ++ LARGE_BOX_RULE ++ "┼" ++ LARGE_BOX_RULE ++ "┤\n";
const LARGE_BOTTOM_BORDER = " ╰" ++ LARGE_BOX_RULE ++ "┴" ++ LARGE_BOX_RULE ++ "┴" ++ LARGE_BOX_RULE ++ "╯\n";
/// Bytes for one styled large-board line: nine cells of codes, marks and reset, plus borders.
const LARGE_LINE_BUF = 512;
const PRESS_ENTER_PROMPT = "Press Enter to continue... ";
/// The Menu's last row: a bare Enter closes it.
const MENU_BACK_ROW = "  Enter) Back\n";
/// Follows the label of a Menu row whose pick is ignored for now.
const MENU_UNAVAILABLE = " (unavailable)";
/// Asks for a button by number; `{d}`s are the button count and the default's number.
const CHOOSE_BUTTON_FMT = "Choose 1-{d} (Enter: {d}): ";

/// The mark for a prompt's type, as the web dialog shows it.
fn typeSymbol(message_type: flow_step.MessageType) []const u8 {
    return switch (message_type) {
        .information => "ℹ",
        .warning => "⚠",
        .@"error" => "✖",
    };
}

/// Zero-based index of a numbered pick in 1..count; null when the answer is not one of them.
fn numberedPick(pick: []const u8, count: usize) ?usize {
    const n = std.fmt.parseInt(usize, pick, 10) catch |err| {
        log.info("expected: answer '{s}' is not a number ({s})", .{ pick, @errorName(err) });
        return null;
    };
    return if (n >= 1 and n <= count) n - 1 else null;
}

/// The Menu entry a typed answer chooses: its number, or "q"/"quit" for Quit; null for anything else.
fn menuPickEntry(pick: []const u8) ?MenuEntry {
    const is_quit_word = std.ascii.eqlIgnoreCase(pick, "q") or std.ascii.eqlIgnoreCase(pick, "quit");
    if (is_quit_word) return .quit;
    return MenuEntry.fromPick(pick);
}

/// Terminal implementation of the Renderer Facade.
///
/// Stores a writer pointer, a styler
/// reference. Instance methods are routed through the Facade vtable via Make()
/// wrapper functions that coerce fn values to fn pointers.
pub fn AsciiRenderer(StylerType: type) type {
    return struct {
        allocator: std.mem.Allocator,
        writer: *Io.Writer,
        styler: *StylerType,
        inputSource: input_source.ReaderSource,
        // The line the last askText returned; owned here until the next ask or deinit.
        ask_line: ?[]u8 = null,
        can_solve: bool = false,
        /// Whether the legend offers Save: off while Auto Save is on, as on the other front ends.
        can_save: bool = false,
        /// Whether the legend offers Game Info: on while a game is loaded.
        can_game_info: bool = false,
        /// The Pencil switch as of the last frame; the legend lights its entry while on.
        pencil_on: bool = false,
        /// Which front end this renderer is; selects its Help content. The factory sets it.
        front_end: FrontEnd = .ascii,

        /// Construct with writer (all output), styler pointer, and input source.
        pub fn init(allocator: std.mem.Allocator, writer: *Io.Writer, styler_ptr: *StylerType, inputSource: input_source.ReaderSource) @This() {
            return .{ .allocator = allocator, .writer = writer, .styler = styler_ptr, .inputSource = inputSource };
        }

        /// Free the line the last askText returned.
        pub fn deinit(self: *@This()) void {
            if (self.ask_line) |line| self.allocator.free(line);
        }

        /// Draw core's frame: column header, borders, styled rows via formatRow,
        /// with box-drawing borders between 3x3 boxes. A non-null status is drawn as plain lines
        /// below the grid — non-blocking, no input read. With marks_visible the
        /// board is the large one, holding each cell's marks.
        pub fn render(self: *@This(), frame: facade.Frame) anyerror!void {
            self.pencil_on = frame.is_pencil;
            if (frame.marks_visible) try self.drawLargeBoard(frame) else try self.drawBoard(frame);
            if (frame.status.text) |msg| try self.drawText(msg);
        }

        /// The one-character-per-cell board.
        fn drawBoard(self: *@This(), frame: facade.Frame) anyerror!void {
            try self.writer.writeAll(columnHeader());
            try self.writer.writeAll(topBorder());
            for (0..9) |row| {
                var rowBuf: [256]u8 = undefined;
                const line = try self.styler.formatRow(row, frame, &rowBuf);
                try self.writer.writeAll(line);
                if (row == 2 or row == 5) {
                    try self.writer.writeAll(midBorder());
                }
            }
            try self.writer.writeAll(bottomBorder());
        }

        /// The large board: each cell a block of lines showing its pencil marks.
        fn drawLargeBoard(self: *@This(), frame: facade.Frame) anyerror!void {
            try self.writer.writeAll(LARGE_COLUMN_HEADER);
            try self.writer.writeAll(LARGE_TOP_BORDER);
            for (0..9) |row| {
                for (0..styler.LARGE_CELL_LINES) |line| {
                    var line_buf: [LARGE_LINE_BUF]u8 = undefined;
                    try self.writer.writeAll(try self.styler.formatLargeLine(row, line, frame, &line_buf));
                }
                if (row == 2 or row == 5) try self.writer.writeAll(LARGE_MID_BORDER);
            }
            try self.writer.writeAll(LARGE_BOTTOM_BORDER);
        }

        /// A status or error message as plain lines. Pure output — never reads input.
        fn drawText(self: *@This(), msg: []const u8) facade.Error!void {
            self.writer.writeAll(msg) catch return facade.Error.System;
            self.writer.writeAll("\n") catch return facade.Error.System;
        }

        /// Implement Facade showLegend_fn. Build command legend from Legend,
        /// disambiguate prefixes, print "Command: ...". Arena allocates temp strings.
        pub fn showLegend(self: *@This(), commands: legend.Legend) anyerror!void {
            var names: [_command.Commands.len][]const u8 = undefined;
            const count = commands.getNames(&names);

            var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
            defer arena.deinit();

            const entries = try disambiguate.getMinimumPrefixes(arena.allocator(), names[0..count]);
            const shade = self.toggleShade();
            const str = try legend_line.formatLegendShading(arena.allocator(), entries, shade);
            _ = try self.writer.print("  Command: {s}\n", .{str});
            self.can_solve = commands.solve;
            self.can_save = commands.save;
            self.can_game_info = commands.game_info;
        }

        /// The legend shade for the toggles that are on; none while Pencil is off.
        fn toggleShade(self: *@This()) legend_line.Shade {
            if (!self.pencil_on) return .{};
            return .{
                .command = _command.getName(.toggle_pencil_mode),
                .open = StylerType.TOGGLE_ON,
                .close = StylerType.TOGGLE_OFF,
            };
        }

        /// Read one line from the injected input source, trimmed (commands, answers, paths).
        /// Caller owns returned string and must free it.
        pub fn readLine(self: *@This()) facade.Error![]u8 {
            const raw = try self.readRawLine();
            defer self.allocator.free(raw);
            const trimmed = std.mem.trim(u8, raw, &std.ascii.whitespace);
            return self.allocator.dupe(u8, trimmed) catch return facade.Error.System;
        }

        /// Read one line exactly as typed, edge blanks kept.
        fn readRawLine(self: *@This()) facade.Error![]u8 {
            return self.inputSource.readline() catch return facade.Error.System;
        }

        /// Print this renderer's own message (an invalid pick, About) and wait for Enter.
        fn acknowledge(self: *@This(), msg: []const u8) facade.Error!void {
            try self.drawText(msg);
            self.writer.writeAll(PRESS_ENTER_PROMPT) catch return facade.Error.System;
            const line = try self.readLine();
            defer self.allocator.free(line);
        }

        /// Implement Facade promptMessage_fn: the type's symbol and the title, the text as plain lines,
        /// then the buttons numbered left to right. A number picks that button, a bare Enter the rightmost;
        /// anything else asks again. There is no dismiss.
        pub fn promptMessage(self: *@This(), prompt: flow_step.PromptMessage) facade.Error!usize {
            self.writer.print("{s} {s}\n", .{ typeSymbol(prompt.type), prompt.title }) catch return facade.Error.System;
            try self.drawText(prompt.text);
            if (prompt.buttons.len > 1) {
                for (prompt.buttons, 1..) |label, n| self.writer.print("  {d}) {s}\n", .{ n, label }) catch return facade.Error.System;
            }
            while (true) {
                if (prompt.buttons.len > 1) {
                    self.writer.print(CHOOSE_BUTTON_FMT, .{ prompt.buttons.len, prompt.defaultAnswer() + 1 }) catch return facade.Error.System;
                } else {
                    self.writer.writeAll(PRESS_ENTER_PROMPT) catch return facade.Error.System;
                }
                const line = try self.readLine();
                defer self.allocator.free(line);
                if (line.len == 0 or prompt.buttons.len == 1) return prompt.defaultAnswer();
                const n = std.fmt.parseInt(usize, line, 10) catch |err| blk: {
                    log.info("expected: answer '{s}' is not a button number ({s})", .{ line, @errorName(err) });
                    break :blk 0;
                };
                if (n >= 1 and n <= prompt.buttons.len) return n - 1;
            }
        }

        /// Implement Facade askText_fn: show `prompt`, read one line. Null when the line is empty or
        /// input has ended (the player backed out); the line is borrowed until the next ask.
        pub fn askText(self: *@This(), prompt: []const u8) facade.Error!?[]const u8 {
            self.writer.writeAll(prompt) catch return facade.Error.System;
            const line = self.readLine() catch |err| {
                noteInputEnded("text dialog cancelled", err);
                return null;
            };
            if (self.ask_line) |old| self.allocator.free(old);
            self.ask_line = line;
            return if (line.len == 0) null else line;
        }

        /// Ask which of `r`'s choices to take; asks again until the answer is one of them.
        /// Ends with the Menu's `Enter) Back` row; null means the player left the menu.
        fn pickChoice(self: *@This(), r: config_table.Row, choices: []const config_table.Choice) facade.Error!?[]const u8 {
            self.writer.print("{s}:\n", .{r.label()}) catch return facade.Error.System;
            for (choices, 1..) |choice, i| {
                self.writer.print("  {d}) {s}\n", .{ i, choice.label }) catch return facade.Error.System;
            }
            self.writer.writeAll(MENU_BACK_ROW ++ "> ") catch return facade.Error.System;
            const pick = self.readLine() catch return facade.Error.System;
            defer self.allocator.free(pick);
            // A bare Enter leaves the menu, exactly as it does in the Menu itself.
            if (pick.len == 0) return null;
            if (numberedPick(pick, choices.len)) |i| return choices[i].name;
            try self.acknowledge("invalid choice");
            return try self.pickChoice(r, choices);
        }

        /// Terminal settings sheet (native): one numbered row per config table row, ending with the
        /// Menu's `Enter) Back` row. null means the player left the menu (back to the game).
        fn showSettingsMenu(self: *@This(), cfg: config.Config) facade.Error!?_command.ParseCommandResult {
            self.writer.writeAll("\nSettings:\n") catch return facade.Error.System;
            for (config_table.rows, 1..) |r, i| {
                self.writer.print("  {d}) {s} ({s})\n", .{ i, r.label(), r.valueLabel(config_table.get(cfg, r)) }) catch return facade.Error.System;
            }
            self.writer.writeAll(MENU_BACK_ROW ++ "> ") catch return facade.Error.System;
            const pick = self.readLine() catch return facade.Error.System;
            defer self.allocator.free(pick);
            // A bare Enter leaves the menu, exactly as it does in the Menu itself.
            if (pick.len == 0) return null;
            const i = numberedPick(pick, config_table.rows.len) orelse {
                try self.acknowledge("invalid settings choice");
                return try self.showSettingsMenu(cfg);
            };
            const r = config_table.rows[i];
            const change: config_table.Change = switch (r.kind) {
                .on_off => config_table.toggle(cfg, r),
                .choices => |choices| change: {
                    const chosen = try self.pickChoice(r, choices) orelse return null;
                    break :change .{ .field = r.field, .value = .{ .choice = chosen } };
                },
            };
            return .{ .valid = .{ .set_config = change } };
        }

        /// Numbered session/view submenu — file operations, view, hint, quit. Returns the
        /// picked command, or null when the player goes back (a bare Enter).
        pub fn showMenu(self: *@This(), cfg: config.Config) facade.Error!?_command.ParseCommandResult {
            self.drawMenu(cfg) catch return facade.Error.System;

            const pick = self.readLine() catch return facade.Error.System;
            defer self.allocator.free(pick);

            if (pick.len == 0) return null;

            const entry = menuPickEntry(pick) orelse {
                try self.acknowledge("invalid menu choice");
                return try self.showMenu(cfg);
            };
            return try self.runMenuEntry(entry, cfg);
        }

        /// Writes the Menu: one numbered row per `MenuEntry` under its menu's title, then the Back row and the prompt.
        fn drawMenu(self: *@This(), cfg: config.Config) Io.Writer.Error!void {
            try self.writer.writeAll("\nMenu:\n");
            var title: ?menu_entry.Menu = null;
            for (std.enums.values(MenuEntry)) |entry| {
                if (title != entry.menu()) {
                    title = entry.menu();
                    try self.writer.print(" {s}\n", .{entry.menu().title()});
                }
                try self.writer.print("  {d}) {s}", .{ entry.number(), entry.label() });
                try self.writeMenuDetail(entry, cfg);
                try self.writer.writeAll("\n");
            }
            try self.writer.writeAll(MENU_BACK_ROW ++ "> ");
        }

        /// Writes what follows an entry's label when its row depends on state; most rows have none.
        fn writeMenuDetail(self: *@This(), entry: MenuEntry, cfg: config.Config) Io.Writer.Error!void {
            switch (entry) {
                .save => if (!self.can_save) try self.writer.writeAll(MENU_UNAVAILABLE),
                .game_info => if (!self.can_game_info) try self.writer.writeAll(MENU_UNAVAILABLE),
                .show_region => {
                    const region = comptime config_table.row("show_region");
                    try self.writer.print(" ({s})", .{region.valueLabel(config_table.get(cfg, region))});
                },
                .solve => if (!self.can_solve) try self.writer.writeAll(MENU_UNAVAILABLE),
                // Auto Pencil draws its own candidates, so the player's Show Pencil Marks has no pick to make.
                .pencil_marks => if (cfg.auto_pencil) {
                    try self.writer.writeAll(MENU_UNAVAILABLE);
                } else {
                    const marks = comptime config_table.row("show_marks");
                    try self.writer.print(" ({s})", .{marks.valueLabel(config_table.get(cfg, marks))});
                },
                else => {},
            }
        }

        /// Carries out the picked entry: its command, or a sub-dialog; an unavailable entry redraws the Menu.
        fn runMenuEntry(self: *@This(), entry: MenuEntry, cfg: config.Config) facade.Error!?_command.ParseCommandResult {
            const region = comptime config_table.row("show_region");
            const marks = comptime config_table.row("show_marks");
            switch (entry) {
                .save => {
                    if (!self.can_save) return try self.showMenu(cfg);
                    return .{ .valid = _command.Command{ .save = .{ .path = null } } };
                },
                .open => return .{ .valid = _command.Command{ .open = .{ .path = null } } },
                .import => return .{ .valid = _command.Command{ .import = .{ .path = null } } },
                .@"export" => return .{ .valid = _command.Command{ .@"export" = .{ .path = null } } },
                .new => return .{ .valid = _command.Command{ .new = .{} } },
                .save_as => return .{ .valid = _command.Command{ .save_as = .{ .path = null } } },
                .game_info => {
                    if (!self.can_game_info) return try self.showMenu(cfg);
                    return .{ .valid = .{ .game_info = {} } };
                },
                .show_region => return .{ .valid = .{ .set_config = config_table.toggle(cfg, region) } },
                .hint => return .{ .valid = .{ .hint = .{} } },
                .about => {
                    try self.showAbout();
                    return try self.showMenu(cfg);
                },
                .help => return .{ .valid = .{ .help = .{} } },
                .quit => return .{ .valid = _command.Command.quit },
                .solve => {
                    if (!self.can_solve) return try self.showMenu(cfg);
                    return .{ .valid = _command.Command{ .solve = {} } };
                },
                .copy_puzzle => return .{ .valid = _command.Command{ .copy = {} } },
                .paste_puzzle => return .{ .valid = _command.Command{ .paste = .{ .line = null } } },
                .settings => return try self.showSettingsMenu(cfg),
                .pencil_marks => {
                    if (cfg.auto_pencil) return try self.showMenu(cfg);
                    return .{ .valid = .{ .set_config = config_table.toggle(cfg, marks) } };
                },
            }
        }

        /// Help/About — product metadata with acknowledgement.
        pub fn showAbout(self: *@This()) facade.Error!void {
            const text = about_format.formatNativeText(self.allocator) catch return facade.Error.System;
            defer self.allocator.free(text);
            try self.acknowledge(text);
        }

        /// Help: the contents list, the `focus` entry first when core names one; a number opens that entry a
        /// page at a time, Enter goes back.
        pub fn showHelp(self: *@This(), focus: ?[]const u8) facade.Error!void {
            const sections = help_catalog.sections(self.front_end);
            const focus_entry = if (focus) |id| help_catalog.findEntry(self.front_end, id) else null;
            while (true) {
                help_view.writeContents(self.writer, focus_entry, sections) catch return facade.Error.System;
                const pick = try self.readLine();
                defer self.allocator.free(pick);
                if (pick.len == 0) return;
                const entry = help_view.entryAt(focus_entry, sections, pick) orelse {
                    try self.acknowledge("invalid help choice");
                    continue;
                };
                try self.showHelpEntry(entry);
            }
        }

        /// One entry as plain text, `help_view.PAGE_LINES` lines at a time; `q` goes back to the contents.
        fn showHelpEntry(self: *@This(), entry: help_catalog.Entry) facade.Error!void {
            var text = Io.Writer.Allocating.init(self.allocator);
            defer text.deinit();
            help_markdown.renderText(entry.body, &text.writer) catch return facade.Error.System;
            self.writer.print("\n{s}\n\n", .{entry.title}) catch return facade.Error.System;
            var pager = help_view.Pager.init(text.written());
            while (pager.next()) |page| {
                self.writer.writeAll(page) catch return facade.Error.System;
                if (!pager.hasMore()) break;
                self.writer.writeAll(help_view.MORE_PROMPT) catch return facade.Error.System;
                const answer = try self.readLine();
                defer self.allocator.free(answer);
                if (std.ascii.eqlIgnoreCase(answer, "q")) return;
            }
            self.writer.writeAll(PRESS_ENTER_PROMPT) catch return facade.Error.System;
            const done = try self.readLine();
            self.allocator.free(done);
        }

        /// Live puzzle-gen feedback on the session writer (Facade vtable pass-through).
        pub fn reportGenProgress(self: *@This(), event: puzzle_gen.GenProgressEvent) facade.Error!void {
            var msg_buf: [96]u8 = undefined;
            const msg = puzzle_gen.formatProgressEvent(event, &msg_buf) orelse return;
            self.writer.print("{s}\n", .{msg}) catch return facade.Error.System;
        }

        /// New = generate — choose a difficulty; returns an owned puzzle string.
        /// Ask for New's difficulty; null when the pick is not one of the levels.
        pub fn newGameDialog(self: *@This()) facade.Error!?Difficulty {
            self.writer.writeAll("Difficulty:\n") catch return facade.Error.System;
            const levels = [_][]const u8{ "Easy", "Medium", "Hard" };
            for (levels, 0..) |name, i| {
                self.writer.print("  {d}) {s}\n", .{ i + 1, name }) catch return facade.Error.System;
            }
            self.writer.writeAll("> ") catch return facade.Error.System;
            const pick = self.readLine() catch return facade.Error.System;
            defer self.allocator.free(pick);
            if (std.mem.eql(u8, pick, "1")) return .easy;
            if (std.mem.eql(u8, pick, "2")) return .medium;
            if (std.mem.eql(u8, pick, "3")) return .hard;
            return null;
        }

        /// Implement Facade getCommandInput_fn. Reads a line, parses it.
        pub fn getCommandInput(
            self: *@This(),
            names: []const []const u8,
            cfg: config.Config,
        ) facade.Error!_command.ParseCommandResult {
            while (true) {
                self.writer.writeAll("> ") catch return facade.Error.System;
                const raw = self.readLine() catch |err| {
                    noteInputEnded("quitting", err);
                    return .{ .valid = _command.Command.quit };
                };
                defer self.allocator.free(raw);
                if (names.len == 0) return .{ .error_msg = NO_COMMANDS_MSG };

                var rsl = parser.parseWithCommands(raw, names);
                if (rsl == .menu) {
                    // Back from the Menu returns `.menu`, which has the shell show the game again.
                    rsl = try self.showMenu(cfg) orelse return .menu;
                }
                // A cancelled dialog goes back to the command prompt quietly.
                if (self.completeFromDialog(&rsl)) return rsl;
            }
        }

        /// Ask the dialog a command needs (the difficulty for New); false when the player cancels.
        fn completeFromDialog(self: *@This(), rsl: *_command.ParseCommandResult) bool {
            // Open, Import, Paste, Save As and Export carry no input: core's step asks the shell,
            // which asks the player (askText) or answers from its slot.
            // Intercept new: the chosen difficulty rides the command; core generates.
            if (std.meta.activeTag(rsl.*) == .valid and
                std.meta.activeTag(rsl.*.valid) == .new)
            {
                const picked = (self.newGameDialog() catch |err| return noteDialogFailed("new game", err)) orelse return false;
                rsl.*.valid.new.difficulty = picked;
            }

            return true;
        }
    };
}

// Tests - real renderer path, no mocks. Use Io.Writer.Allocating to
// capture output for assertions instead of hitting stdout.

const game_engine = @import("../../core/engine/game_engine.zig");
const legend = @import("../../core/renderer/legend.zig");
const parse_support = @import("../../test/support/parse_support.zig");

/// The Config the menu tests show: defaults with the dark theme.
const test_cfg: config.Config = blk: {
    var cfg = config.Config.default();
    cfg.theme = .dark;
    cfg.auto_pencil = false;
    break :blk cfg;
};

test "showLegend: writes Command: with Fill Clear Quit" {
    const io = std.testing.io;
    var aw = Io.Writer.Allocating.init(std.testing.allocator);
    defer aw.deinit();

    var s = styler.PlainStyler{};
    var renderer = AsciiRenderer(styler.PlainStyler).init(std.testing.allocator, &aw.writer, &s, .{ .stdin = input_source.StdinSource.initStdin(std.testing.allocator, io) });

    const cmds = legend.Legend{
        .fill = true,
        .clear = true,
        .quit = true,
        .undo = false,
        .redo = false,
        .menu = true,
        .save = false,
        .open = false,
        .new = false,
        .save_as = false,
    };
    try renderer.showLegend(cmds);

    const contents = aw.writer.buffered();
    try std.testing.expect(std.mem.indexOf(u8, contents, "  Command:") != null);
    try std.testing.expect(std.mem.indexOf(u8, contents, "(F)ill") != null);
    try std.testing.expect(std.mem.indexOf(u8, contents, "(C)lear") != null);
    try std.testing.expect(std.mem.indexOf(u8, contents, "(Q)uit") != null);
    try std.testing.expect(std.mem.indexOf(u8, contents, "(M)enu") != null);
    try std.testing.expect(std.mem.indexOf(u8, contents, "(S)ave") == null);
}

test "showLegend: Pencil is shaded while the last frame had Pencil on, and only then" {
    const io = std.testing.io;
    var aw = Io.Writer.Allocating.init(std.testing.allocator);
    defer aw.deinit();

    var s = styler.AnsiStyler{};
    const stdin: input_source.ReaderSource = .{
        .stdin = input_source.StdinSource.initStdin(std.testing.allocator, io),
    };
    var renderer = AsciiRenderer(styler.AnsiStyler).init(std.testing.allocator, &aw.writer, &s, stdin);
    const lit = styler.AnsiStyler.TOGGLE_ON ++ "(P)encil" ++ styler.AnsiStyler.TOGGLE_OFF;
    const cmds = legend.Legend{
        .fill = true,
        .pencil = true,
        .clear = true,
        .quit = true,
        .undo = false,
        .redo = false,
        .menu = true,
        .save = false,
        .open = false,
        .new = false,
        .save_as = false,
    };
    const b = board.Board.init();

    try renderer.render(.{ .board = b.asView(), .is_pencil = true });
    try renderer.showLegend(cmds);
    try std.testing.expect(std.mem.indexOf(u8, aw.writer.buffered(), lit) != null);

    aw.writer.end = 0;
    try renderer.render(.{ .board = b.asView(), .is_pencil = false });
    try renderer.showLegend(cmds);
    try std.testing.expect(std.mem.indexOf(u8, aw.writer.buffered(), "(P)encil") != null);
    try std.testing.expect(std.mem.indexOf(u8, aw.writer.buffered(), styler.AnsiStyler.TOGGLE_ON) == null);
}

test "reportGenProgress: writes formatted line to session writer" {
    const io = std.testing.io;
    var aw = Io.Writer.Allocating.init(std.testing.allocator);
    defer aw.deinit();

    var s = styler.PlainStyler{};
    var renderer = AsciiRenderer(styler.PlainStyler).init(std.testing.allocator, &aw.writer, &s, .{ .stdin = input_source.StdinSource.initStdin(std.testing.allocator, io) });

    const event: puzzle_gen.GenProgressEvent = .{ .attempt = .{ .n = 2, .max = 256 } };
    try renderer.reportGenProgress(event);

    var want_buf: [96]u8 = undefined;
    const want = puzzle_gen.formatProgressEvent(event, &want_buf).?;
    try std.testing.expectEqualStrings(want, std.mem.trimEnd(u8, aw.writer.buffered(), "\n"));
}

test "render: renders empty board end-to-end" {
    const io = std.testing.io;

    var aw = Io.Writer.Allocating.init(std.testing.allocator);
    defer aw.deinit();

    var s = styler.PlainStyler{};
    var renderer = AsciiRenderer(styler.PlainStyler).init(std.testing.allocator, &aw.writer, &s, .{ .stdin = input_source.StdinSource.initStdin(std.testing.allocator, io) });

    const b = board.Board.init();
    try renderer.render(.{ .board = b.asView() });

    const contents = aw.writer.buffered();

    try std.testing.expectEqualStrings(
        "   A B C │ D E F │ G H I \n" ++
            " ╭───────┼───────┼───────╮\n" ++
            "1│       │       │       │\n" ++
            "2│       │       │       │\n" ++
            "3│       │       │       │\n" ++
            " ├───────┼───────┼───────┤\n" ++
            "4│       │       │       │\n" ++
            "5│       │       │       │\n" ++
            "6│       │       │       │\n" ++
            " ├───────┼───────┼───────┤\n" ++
            "7│       │       │       │\n" ++
            "8│       │       │       │\n" ++
            "9│       │       │       │\n" ++
            " ╰───────┴───────┴───────╯\n",
        contents,
    );
}

test "render: renders with digits placed" {
    const io = std.testing.io;

    var aw = Io.Writer.Allocating.init(std.testing.allocator);
    defer aw.deinit();

    var s = styler.PlainStyler{};
    var renderer = AsciiRenderer(styler.PlainStyler).init(std.testing.allocator, &aw.writer, &s, .{ .stdin = input_source.StdinSource.initStdin(std.testing.allocator, io) });

    const givens_row = [_]u8{
        0, 0, 0, 0, 0, 0, 0, 0, 0,
        0, 0, 0, 3, 0, 0, 0, 1, 0,
        0, 9, 8, 0, 2, 7, 0, 6, 0,
    };
    var rest: [54]u8 = undefined;
    @memset(&rest, 0);

    var flat: [81]u8 = undefined;
    @memcpy(flat[0..27], &givens_row);
    @memcpy(flat[27..], &rest);

    const b = try board.fromFlat(flat, .{});
    try renderer.render(.{ .board = b.asView() });

    const contents = aw.writer.buffered();
    try std.testing.expect(std.mem.indexOf(u8, contents, "3") != null);
    try std.testing.expect(std.mem.indexOf(u8, contents, "9") != null);
}

test "promptMessage: an error shows its mark, title and text, and Enter acknowledges it" {
    var aw = Io.Writer.Allocating.init(std.testing.allocator);
    defer aw.deinit();
    var s = styler.PlainStyler{};
    var renderer = scriptedRenderer(&aw, &s, &.{"\n"});

    try std.testing.expectEqual(@as(usize, 0), try renderer.promptMessage(flow_step.makeErrorPrompt("message text 1")));

    const contents = aw.writer.buffered();
    try std.testing.expect(std.mem.indexOf(u8, contents, "✖ " ++ flow_step.ERROR_TITLE) != null);
    try std.testing.expect(std.mem.indexOf(u8, contents, "message text 1") != null);
    try std.testing.expect(std.mem.indexOf(u8, contents, PRESS_ENTER_PROMPT) != null);
}

test "promptMessage: three buttons are numbered in order, a number picks that button and bare Enter the rightmost" {
    const prompt: flow_step.PromptMessage = .{ .type = .warning, .title = "title 1", .text = "text 1", .buttons = &.{ "button A", "button B", "button C" }, .cancel = 0 };
    var aw = Io.Writer.Allocating.init(std.testing.allocator);
    defer aw.deinit();
    var s = styler.PlainStyler{};
    var renderer = scriptedRenderer(&aw, &s, &.{ "2\n", "\n", "7\n", "x\n", "1\n" });

    try std.testing.expectEqual(@as(usize, 1), try renderer.promptMessage(prompt));
    try std.testing.expectEqual(@as(usize, 2), try renderer.promptMessage(prompt));
    try std.testing.expectEqual(@as(usize, 0), try renderer.promptMessage(prompt));

    const contents = aw.writer.buffered();
    try std.testing.expect(std.mem.indexOf(u8, contents, "⚠ title 1") != null);
    const a = std.mem.indexOf(u8, contents, "1) button A").?;
    const b = std.mem.indexOf(u8, contents, "2) button B").?;
    const c = std.mem.indexOf(u8, contents, "3) button C").?;
    try std.testing.expect(a < b and b < c);
}

/// Renderer over scripted input lines, writing into `aw`.
fn scriptedRenderer(aw: *Io.Writer.Allocating, s: *styler.PlainStyler, responses: []const []const u8) AsciiRenderer(styler.PlainStyler) {
    const source: input_source.ReaderSource = .{ .mock = input_source.MockSource.init(std.testing.allocator, responses) };
    return AsciiRenderer(styler.PlainStyler).init(std.testing.allocator, &aw.writer, s, source);
}

/// A renderer reading `responses`, writing into `aw`: the setup every askText test shares.
fn askRenderer(
    aw: *Io.Writer.Allocating,
    s: *styler.PlainStyler,
    responses: []const []const u8,
) AsciiRenderer(styler.PlainStyler) {
    const source: input_source.ReaderSource = .{
        .mock = input_source.MockSource.init(std.testing.allocator, responses),
    };
    return AsciiRenderer(styler.PlainStyler).init(std.testing.allocator, &aw.writer, s, source);
}

test "askText: shows the prompt and returns the typed line" {
    var aw = Io.Writer.Allocating.init(std.testing.allocator);
    defer aw.deinit();
    var s = styler.PlainStyler{};
    var renderer = askRenderer(&aw, &s, &.{"my_save.sud\n"});
    defer renderer.deinit();

    const answer = try renderer.askText("Open file: ");

    try std.testing.expectEqualStrings("my_save.sud", answer.?);
    try std.testing.expectEqualStrings("Open file: ", aw.writer.buffered());
}

test "askText: an empty line answers null" {
    var aw = Io.Writer.Allocating.init(std.testing.allocator);
    defer aw.deinit();
    var s = styler.PlainStyler{};
    var renderer = askRenderer(&aw, &s, &.{"\n"});
    defer renderer.deinit();

    try std.testing.expect(try renderer.askText("Open file: ") == null);
}

test "askText: end of input answers null" {
    var aw = Io.Writer.Allocating.init(std.testing.allocator);
    defer aw.deinit();
    var s = styler.PlainStyler{};
    var renderer = askRenderer(&aw, &s, &.{});
    defer renderer.deinit();

    try std.testing.expect(try renderer.askText("Open file: ") == null);
}

test "askText: a second ask replaces the first line and nothing leaks" {
    var aw = Io.Writer.Allocating.init(std.testing.allocator);
    defer aw.deinit();
    var s = styler.PlainStyler{};
    var renderer = askRenderer(&aw, &s, &.{ "first.sud\n", "second.sud\n" });
    defer renderer.deinit();

    _ = try renderer.askText("Open file: ");
    const answer = try renderer.askText("Open file: ");

    try std.testing.expectEqualStrings("second.sud", answer.?);
}

test "getCommandInput: New opens the difficulty dialog; the pick rides the command" {
    var aw = Io.Writer.Allocating.init(std.testing.allocator);
    defer aw.deinit();
    var s = styler.PlainStyler{};
    const responses = [_][]const u8{ "m\n", menuPick(.new, "\n"), "1\n" };
    const source: input_source.ReaderSource = .{
        .mock = input_source.MockSource.init(std.testing.allocator, &responses),
    };
    var renderer = AsciiRenderer(styler.PlainStyler).init(
        std.testing.allocator,
        &aw.writer,
        &s,
        source,
    );
    const avail = legend.Legend{
        .fill = false,
        .clear = false,
        .quit = true,
        .undo = false,
        .redo = false,
        .menu = true,
        .save = false,
        .open = false,
        .new = true,
        .save_as = false,
    };
    var names: [_command.Commands.len][]const u8 = undefined;
    const count = avail.getNames(&names);
    const result = try renderer.getCommandInput(names[0..count], test_cfg);
    const cmd = try parse_support.expectValid(result);
    switch (cmd) {
        .new => |data| try std.testing.expectEqual(Difficulty.easy, data.difficulty.?),
        else => return error.TestFailed,
    }
    const contents = aw.writer.buffered();
    try std.testing.expect(std.mem.indexOf(u8, contents, "1) Easy") != null);
    try std.testing.expect(std.mem.indexOf(u8, contents, "2) Medium") != null);
    try std.testing.expect(std.mem.indexOf(u8, contents, "3) Hard") != null);
    try std.testing.expect(std.mem.indexOf(u8, contents, "Open From File") == null);
    try std.testing.expect(std.mem.indexOf(u8, contents, "Load From URL") == null);
    try std.testing.expect(std.mem.indexOf(u8, contents, "Paste Puzzle String") == null);
}

test "getCommandInput: New dialog rejects retired pick slots beyond the three difficulties" {
    var aw = Io.Writer.Allocating.init(std.testing.allocator);
    defer aw.deinit();
    var s = styler.PlainStyler{};
    // Difficulty dialog only accepts 1-3; an invalid difficulty choice must be rejected.
    const responses = [_][]const u8{ "m\n", menuPick(.new, "\n"), "4\n" };
    const source: input_source.ReaderSource = .{
        .mock = input_source.MockSource.init(std.testing.allocator, &responses),
    };
    var renderer = AsciiRenderer(styler.PlainStyler).init(
        std.testing.allocator,
        &aw.writer,
        &s,
        source,
    );
    const avail = legend.Legend{
        .fill = false,
        .clear = false,
        .quit = true,
        .undo = false,
        .redo = false,
        .menu = true,
        .save = false,
        .open = false,
        .new = true,
        .save_as = false,
    };
    var names: [_command.Commands.len][]const u8 = undefined;
    const count = avail.getNames(&names);
    const result = try renderer.getCommandInput(names[0..count], test_cfg);
    // The rejected pick cancels New quietly; the prompt reads again and the input has ended.
    try std.testing.expect(result == .valid and result.valid == .quit);
    try std.testing.expect(std.mem.indexOf(u8, aw.written(), "cancelled") == null);
}

test "getCommandInput: fill A1 5 returns valid Fill" {
    var aw = Io.Writer.Allocating.init(std.testing.allocator);
    defer aw.deinit();

    var s = styler.PlainStyler{};
    const responses = [_][]const u8{"fill A1 5\n"};
    const source: input_source.ReaderSource = .{
        .mock = input_source.MockSource.init(std.testing.allocator, &responses),
    };
    var renderer = AsciiRenderer(styler.PlainStyler).init(
        std.testing.allocator,
        &aw.writer,
        &s,
        source,
    );

    const avail = legend.Legend{
        .fill = true,
        .clear = true,
        .quit = true,
        .undo = false,
        .redo = false,
        .menu = true,
        .save = true,
        .open = true,
        .new = true,
        .save_as = true,
    };

    var names: [_command.Commands.len][]const u8 = undefined;
    const count = avail.getNames(&names);
    const result = try renderer.getCommandInput(names[0..count], test_cfg);

    switch (result) {
        .valid => |cmd| {
            try std.testing.expectEqualStrings(@tagName(cmd), "fill");
            try std.testing.expectEqual(@as(u4, 0), cmd.fill.row);
            try std.testing.expectEqual(@as(u4, 0), cmd.fill.col);
            try std.testing.expectEqual(cell.CellValue.five, cmd.fill.digit);
        },
        .menu => return error.TestFailed,
        .error_msg => |msg| {
            try std.testing.expect(std.ascii.eqlIgnoreCase(msg, "")); // should not be an error
        },
    }
}

test "getCommandInput: EOF returns Quit" {
    var aw = Io.Writer.Allocating.init(std.testing.allocator);
    defer aw.deinit();

    var s = styler.PlainStyler{};
    // Empty mock responses list triggers ReadEOF
    const source: input_source.ReaderSource = .{
        .mock = input_source.MockSource.init(std.testing.allocator, &[0][]const u8{}),
    };
    var renderer = AsciiRenderer(styler.PlainStyler).init(
        std.testing.allocator,
        &aw.writer,
        &s,
        source,
    );

    const avail = legend.Legend{
        .fill = true,
        .clear = false,
        .quit = true,
        .undo = false,
        .redo = false,
        .menu = false,
        .save = false,
        .open = false,
        .new = false,
        .save_as = false,
    };

    var names: [_command.Commands.len][]const u8 = undefined;
    const count = avail.getNames(&names);
    const result = try renderer.getCommandInput(names[0..count], test_cfg);

    switch (result) {
        .valid => |cmd| {
            try std.testing.expectEqualStrings(@tagName(cmd), "quit");
        },
        .menu => return error.TestFailed,
        .error_msg => {
            try std.testing.expect(false); // should map to quit, not an error
        },
    }
}
const save_legend = legend.Legend{
    .fill = true,
    .clear = true,
    .quit = true,
    .undo = false,
    .redo = false,
    .menu = true,
    .save = true,
    .open = true,
    .new = true,
    .save_as = true,
};

test "showMenu: Save is not offered while the legend greys it; the pick redraws the Menu" {
    var aw = Io.Writer.Allocating.init(std.testing.allocator);
    defer aw.deinit();
    var s = styler.PlainStyler{};
    var renderer = scriptedRenderer(&aw, &s, &.{ menuPick(.save, "\n"), "\n" });
    defer renderer.deinit();
    renderer.can_save = false;

    try std.testing.expect((try renderer.showMenu(test_cfg)) == null);
    try std.testing.expectEqual(@as(usize, 2), std.mem.count(u8, aw.writer.buffered(), "Menu:\n"));
}

test "getCommandInput: save never prompts; core names the target" {
    var aw = Io.Writer.Allocating.init(std.testing.allocator);
    defer aw.deinit();
    var s = styler.PlainStyler{};
    var renderer = scriptedRenderer(&aw, &s, &.{ "m\n", menuPick(.save, "\n"), "m\n", menuPick(.save, "\n") });
    defer renderer.deinit();
    renderer.can_save = true;
    var names: [_command.Commands.len][]const u8 = undefined;
    const count = save_legend.getNames(&names);
    for (0..2) |_| {
        const result = try renderer.getCommandInput(names[0..count], test_cfg);
        try std.testing.expect(result.valid.save.path == null);
    }
    try std.testing.expect(std.mem.indexOf(u8, aw.writer.buffered(), ask_text.SAVE_AS_PROMPT) == null);
}

test "getCommandInput: a bare Enter in the Menu goes back quietly, with the shell to show the game again" {
    var aw = Io.Writer.Allocating.init(std.testing.allocator);
    defer aw.deinit();
    var s = styler.PlainStyler{};
    var renderer = scriptedRenderer(&aw, &s, &.{ "m\n", "\n" });
    defer renderer.deinit();
    var names: [_command.Commands.len][]const u8 = undefined;
    const count = save_legend.getNames(&names);
    const result = try renderer.getCommandInput(names[0..count], test_cfg);
    try std.testing.expect(result == .menu);
    const written = aw.writer.buffered();
    try std.testing.expectEqual(@as(usize, 1), std.mem.count(u8, written, "Menu:\n"));
    try std.testing.expect(std.mem.indexOf(u8, written, "invalid menu choice") == null);
    try std.testing.expect(std.mem.indexOf(u8, written, MENU_BACK_ROW) != null);
}

test "getCommandInput: save as and export carry no path and ask nothing; core's steps ask" {
    var aw = Io.Writer.Allocating.init(std.testing.allocator);
    defer aw.deinit();
    var s = styler.PlainStyler{};
    var renderer = scriptedRenderer(&aw, &s, &.{ "m\n", menuPick(.save_as, "\n"), "m\n", menuPick(.@"export", "\n") });
    defer renderer.deinit();
    var names: [_command.Commands.len][]const u8 = undefined;
    const count = save_legend.getNames(&names);
    const save_as = try renderer.getCommandInput(names[0..count], test_cfg);
    try std.testing.expect(save_as.valid.save_as.path == null);
    const exported = try renderer.getCommandInput(names[0..count], test_cfg);
    try std.testing.expect(exported.valid.@"export".path == null);
    const written = aw.writer.buffered();
    try std.testing.expect(std.mem.indexOf(u8, written, ask_text.SAVE_AS_PROMPT) == null);
    try std.testing.expect(std.mem.indexOf(u8, written, ask_text.EXPORT_PROMPT) == null);
}

test "getCommandInput: open carries no path and asks nothing; core's step asks" {
    var aw = Io.Writer.Allocating.init(std.testing.allocator);
    defer aw.deinit();
    var s = styler.PlainStyler{};
    var renderer = scriptedRenderer(&aw, &s, &.{ "m\n", menuPick(.open, "\n") });
    defer renderer.deinit();
    var names: [_command.Commands.len][]const u8 = undefined;
    const count = save_legend.getNames(&names);
    const result = try renderer.getCommandInput(names[0..count], test_cfg);
    try std.testing.expect(result.valid.open.path == null);
    try std.testing.expect(std.mem.indexOf(u8, aw.writer.buffered(), ask_text.OPEN_PROMPT) == null);
}

test "getCommandInput: paste asks nothing and carries no line; the shell answers core's step from its slot" {
    var aw = Io.Writer.Allocating.init(std.testing.allocator);
    defer aw.deinit();
    var s = styler.PlainStyler{};
    var renderer = scriptedRenderer(&aw, &s, &.{ "m\n", menuPick(.paste_puzzle, "\n") });
    defer renderer.deinit();
    var names: [_command.Commands.len][]const u8 = undefined;
    const count = save_legend.getNames(&names);
    const result = try renderer.getCommandInput(names[0..count], test_cfg);
    try std.testing.expect(result.valid.paste.line == null);
}

test "showAbout: writes name version commit build date and licence" {
    var aw = Io.Writer.Allocating.init(std.testing.allocator);
    defer aw.deinit();

    var s = styler.PlainStyler{};
    const responses = [_][]const u8{"\n"};
    const source: input_source.ReaderSource = .{
        .mock = input_source.MockSource.init(std.testing.allocator, &responses),
    };
    var renderer = AsciiRenderer(styler.PlainStyler).init(
        std.testing.allocator,
        &aw.writer,
        &s,
        source,
    );

    try renderer.showAbout();

    const contents = aw.writer.buffered();
    const info = about.get(build_info.debug_build);
    try std.testing.expect(std.mem.indexOf(u8, contents, info.name) != null);
    try std.testing.expect(std.mem.indexOf(u8, contents, info.version) != null);
    try std.testing.expect(std.mem.indexOf(u8, contents, info.commit) != null);
    try std.testing.expect(std.mem.indexOf(u8, contents, info.build_date) != null);
    try std.testing.expect(std.mem.indexOf(u8, contents, info.licence) != null);
    try std.testing.expect(std.mem.indexOf(u8, contents, "Press Enter to continue...") != null);
}

test "showMenu: quit pick returns quit command" {
    var aw = Io.Writer.Allocating.init(std.testing.allocator);
    defer aw.deinit();

    var s = styler.PlainStyler{};
    const responses = [_][]const u8{menuPick(.quit, "\n")};
    const source: input_source.ReaderSource = .{
        .mock = input_source.MockSource.init(std.testing.allocator, &responses),
    };
    var renderer = AsciiRenderer(styler.PlainStyler).init(
        std.testing.allocator,
        &aw.writer,
        &s,
        source,
    );

    const result = (try renderer.showMenu(test_cfg)).?;
    try std.testing.expectEqualStrings(@tagName(try parse_support.expectValid(result)), "quit");
}

test "showMenu: paste pick returns paste command with null line" {
    var aw = Io.Writer.Allocating.init(std.testing.allocator);
    defer aw.deinit();

    var s = styler.PlainStyler{};
    const responses = [_][]const u8{menuPick(.paste_puzzle, "\n")};
    const source: input_source.ReaderSource = .{
        .mock = input_source.MockSource.init(std.testing.allocator, &responses),
    };
    var renderer = AsciiRenderer(styler.PlainStyler).init(
        std.testing.allocator,
        &aw.writer,
        &s,
        source,
    );

    const result = (try renderer.showMenu(test_cfg)).?;
    const cmd = try parse_support.expectValid(result);
    try std.testing.expectEqualStrings(@tagName(cmd), "paste");
    try std.testing.expect(cmd.paste.line == null);
}

test "showMenu: copy pick returns copy command" {
    var aw = Io.Writer.Allocating.init(std.testing.allocator);
    defer aw.deinit();

    var s = styler.PlainStyler{};
    const responses = [_][]const u8{menuPick(.copy_puzzle, "\n")};
    const source: input_source.ReaderSource = .{
        .mock = input_source.MockSource.init(std.testing.allocator, &responses),
    };
    var renderer = AsciiRenderer(styler.PlainStyler).init(
        std.testing.allocator,
        &aw.writer,
        &s,
        source,
    );

    const result = (try renderer.showMenu(test_cfg)).?;
    try std.testing.expectEqualStrings(@tagName(try parse_support.expectValid(result)), "copy");
}

test "showMenu: help pick returns the help command for core to open" {
    var aw = Io.Writer.Allocating.init(std.testing.allocator);
    defer aw.deinit();

    var s = styler.PlainStyler{};
    const responses = [_][]const u8{menuPick(.help, "\n")};
    const source: input_source.ReaderSource = .{
        .mock = input_source.MockSource.init(std.testing.allocator, &responses),
    };
    var renderer = AsciiRenderer(styler.PlainStyler).init(
        std.testing.allocator,
        &aw.writer,
        &s,
        source,
    );

    const result = (try renderer.showMenu(test_cfg)).?;
    try std.testing.expectEqualStrings(@tagName(try parse_support.expectValid(result)), "help");
}

test "showMenu: import pick returns import command with null path" {
    var aw = Io.Writer.Allocating.init(std.testing.allocator);
    defer aw.deinit();

    var s = styler.PlainStyler{};
    const responses = [_][]const u8{menuPick(.import, "\n")};
    const source: input_source.ReaderSource = .{
        .mock = input_source.MockSource.init(std.testing.allocator, &responses),
    };
    var renderer = AsciiRenderer(styler.PlainStyler).init(
        std.testing.allocator,
        &aw.writer,
        &s,
        source,
    );

    const result = (try renderer.showMenu(test_cfg)).?;
    const cmd = try parse_support.expectValid(result);
    try std.testing.expectEqualStrings(@tagName(cmd), "import");
    try std.testing.expect(cmd.import.path == null);
}
test "showMenu: solve pick is ignored when unavailable" {
    var aw = Io.Writer.Allocating.init(std.testing.allocator);
    defer aw.deinit();

    var s = styler.PlainStyler{};
    const responses = [_][]const u8{ menuPick(.solve, "\n"), menuPick(.quit, "\n") };
    const source: input_source.ReaderSource = .{
        .mock = input_source.MockSource.init(std.testing.allocator, &responses),
    };
    var renderer = AsciiRenderer(styler.PlainStyler).init(
        std.testing.allocator,
        &aw.writer,
        &s,
        source,
    );

    const result = (try renderer.showMenu(test_cfg)).?;
    try std.testing.expectEqualStrings(@tagName(try parse_support.expectValid(result)), "quit");
    const written = aw.writer.buffered();
    try std.testing.expect(std.mem.indexOf(u8, written, menuRow(.solve, "Solve (unavailable)")) != null);
    try std.testing.expect(std.mem.indexOf(u8, written, "invalid menu choice") == null);
}

test "showMenu: solve pick returns solve when available" {
    var aw = Io.Writer.Allocating.init(std.testing.allocator);
    defer aw.deinit();

    var s = styler.PlainStyler{};
    const responses = [_][]const u8{menuPick(.solve, "\n")};
    const source: input_source.ReaderSource = .{
        .mock = input_source.MockSource.init(std.testing.allocator, &responses),
    };
    var renderer = AsciiRenderer(styler.PlainStyler).init(
        std.testing.allocator,
        &aw.writer,
        &s,
        source,
    );
    renderer.can_solve = true;

    const result = (try renderer.showMenu(test_cfg)).?;
    try std.testing.expectEqualStrings(@tagName(try parse_support.expectValid(result)), "solve");
}

test "showMenu: q pick returns quit command" {
    var aw = Io.Writer.Allocating.init(std.testing.allocator);
    defer aw.deinit();

    var s = styler.PlainStyler{};
    const responses = [_][]const u8{"q\n"};
    const source: input_source.ReaderSource = .{
        .mock = input_source.MockSource.init(std.testing.allocator, &responses),
    };
    var renderer = AsciiRenderer(styler.PlainStyler).init(
        std.testing.allocator,
        &aw.writer,
        &s,
        source,
    );

    const result = (try renderer.showMenu(test_cfg)).?;
    try std.testing.expectEqualStrings(@tagName(try parse_support.expectValid(result)), "quit");
}

test "showMenu: invalid pick re-shows menu until valid choice" {
    var aw = Io.Writer.Allocating.init(std.testing.allocator);
    defer aw.deinit();

    var s = styler.PlainStyler{};
    const responses = [_][]const u8{ "x\n", "\n", menuPick(.quit, "\n") };
    const source: input_source.ReaderSource = .{
        .mock = input_source.MockSource.init(std.testing.allocator, &responses),
    };
    var renderer = AsciiRenderer(styler.PlainStyler).init(
        std.testing.allocator,
        &aw.writer,
        &s,
        source,
    );

    const result = (try renderer.showMenu(test_cfg)).?;
    try std.testing.expectEqualStrings(@tagName(try parse_support.expectValid(result)), "quit");

    const contents = aw.writer.buffered();
    const menu_count = std.mem.count(u8, contents, "Menu:\n");
    try std.testing.expectEqual(@as(usize, 2), menu_count);
    try std.testing.expect(std.mem.indexOf(u8, contents, "invalid menu choice") != null);
}

test "showMenu: hint pick is board-wide (core picks the cell)" {
    var aw = Io.Writer.Allocating.init(std.testing.allocator);
    defer aw.deinit();

    var s = styler.PlainStyler{};
    const responses = [_][]const u8{menuPick(.hint, "\n")};
    const source: input_source.ReaderSource = .{
        .mock = input_source.MockSource.init(std.testing.allocator, &responses),
    };
    var renderer = AsciiRenderer(styler.PlainStyler).init(
        std.testing.allocator,
        &aw.writer,
        &s,
        source,
    );

    const result = (try renderer.showMenu(test_cfg)).?;
    const cmd = try parse_support.expectValid(result);
    try std.testing.expectEqualStrings(@tagName(cmd), "hint");
    try std.testing.expect(cmd.hint.row == null and cmd.hint.col == null);
    const written = aw.writer.buffered();
    try std.testing.expect(std.mem.indexOf(u8, written, "Hint (not yet)") == null);
}

test "showMenu: Show Region flips the field with set_config" {
    var aw = Io.Writer.Allocating.init(std.testing.allocator);
    defer aw.deinit();

    var s = styler.PlainStyler{};
    const responses = [_][]const u8{menuPick(.show_region, "\n")};
    const source: input_source.ReaderSource = .{
        .mock = input_source.MockSource.init(std.testing.allocator, &responses),
    };
    var renderer = AsciiRenderer(styler.PlainStyler).init(
        std.testing.allocator,
        &aw.writer,
        &s,
        source,
    );

    const result = (try renderer.showMenu(test_cfg)).?;
    const cmd = try parse_support.expectValid(result);
    try std.testing.expectEqualStrings("show_region", cmd.set_config.field);
    try std.testing.expect(cmd.set_config.value.on);
}

test "showMenu: Settings lists every config table row; an on/off row flips its field" {
    var aw = Io.Writer.Allocating.init(std.testing.allocator);
    defer aw.deinit();

    var s = styler.PlainStyler{};
    const responses = [_][]const u8{ menuPick(.settings, "\n"), settingsPick("warn_solvability", "\n") };
    const source: input_source.ReaderSource = .{
        .mock = input_source.MockSource.init(std.testing.allocator, &responses),
    };
    var renderer = AsciiRenderer(styler.PlainStyler).init(
        std.testing.allocator,
        &aw.writer,
        &s,
        source,
    );

    const result = (try renderer.showMenu(test_cfg)).?;
    const cmd = try parse_support.expectValid(result);
    try std.testing.expectEqualStrings("warn_solvability", cmd.set_config.field);
    try std.testing.expect(cmd.set_config.value.on);
    const written = aw.writer.buffered();
    for (config_table.rows) |r| try std.testing.expect(std.mem.indexOf(u8, written, r.label()) != null);
}

test "showMenu: the test-only Config field is listed in Settings and set like any other" {
    var aw = Io.Writer.Allocating.init(std.testing.allocator);
    defer aw.deinit();
    var s = styler.PlainStyler{};
    var pick_buf: [8]u8 = undefined;
    // The test build's row is appended after the app's rows, so it is the last Settings entry.
    const pick = try std.fmt.bufPrint(&pick_buf, "{d}\n", .{config_table.rows.len});
    var renderer = scriptedRenderer(&aw, &s, &.{ menuPick(.settings, "\n"), pick });

    const result = (try renderer.showMenu(test_cfg)).?;
    try std.testing.expectEqualStrings("test_probe", result.valid.set_config.field);
    try std.testing.expect(result.valid.set_config.value.on);
    try std.testing.expect(std.mem.indexOf(u8, aw.writer.buffered(), config_table.row("test_probe").label()) != null);
}

test "showMenu: Settings offers a choice row's choices and sends the picked name" {
    var aw = Io.Writer.Allocating.init(std.testing.allocator);
    defer aw.deinit();
    var s = styler.PlainStyler{};
    var renderer = scriptedRenderer(&aw, &s, &.{ menuPick(.settings, "\n"), settingsPick("theme", "\n"), choicePick("theme", "light", "\n") });

    const result = (try renderer.showMenu(test_cfg)).?;
    try std.testing.expectEqualStrings("theme", result.valid.set_config.field);
    try std.testing.expectEqualStrings("light", result.valid.set_config.value.choice);
    const theme = config_table.row("theme");
    const dark = theme.choiceLabel("dark").?;
    const written = aw.writer.buffered();
    var buf: [64]u8 = undefined;
    try std.testing.expect(std.mem.indexOf(u8, written, try std.fmt.bufPrint(&buf, "{s}) {s} ({s})", .{ settingsPick("theme", ""), theme.label(), dark })) != null);
    try std.testing.expect(std.mem.indexOf(u8, written, try std.fmt.bufPrint(&buf, "{s}) {s}", .{ choicePick("theme", "dark", ""), dark })) != null);
}

test "getCommandInput: a bare Enter in Settings leaves the menu quietly" {
    var aw = Io.Writer.Allocating.init(std.testing.allocator);
    defer aw.deinit();
    var s = styler.PlainStyler{};
    var renderer = scriptedRenderer(&aw, &s, &.{ "m\n", menuPick(.settings, "\n"), "\n" });
    defer renderer.deinit();
    var names: [_command.Commands.len][]const u8 = undefined;
    const count = save_legend.getNames(&names);

    const result = try renderer.getCommandInput(names[0..count], test_cfg);
    try std.testing.expect(result == .menu);

    const written = aw.writer.buffered();
    try std.testing.expectEqual(@as(usize, 1), std.mem.count(u8, written, "Settings:\n"));
    try std.testing.expect(std.mem.endsWith(u8, written, MENU_BACK_ROW ++ "> "));
    try std.testing.expect(std.mem.indexOf(u8, written, "invalid settings choice") == null);
    var buf: [32]u8 = undefined;
    const numbered_back = try std.fmt.bufPrint(&buf, "{d}) Back", .{config_table.rows.len + 1});
    try std.testing.expect(std.mem.indexOf(u8, written, numbered_back) == null);
}

test "getCommandInput: a bare Enter in a choice list leaves the menu and sends no change" {
    var aw = Io.Writer.Allocating.init(std.testing.allocator);
    defer aw.deinit();
    var s = styler.PlainStyler{};
    // Settings → Theme → a bare Enter at the choice list.
    var renderer = scriptedRenderer(&aw, &s, &.{ "m\n", menuPick(.settings, "\n"), settingsPick("theme", "\n"), "\n" });
    defer renderer.deinit();
    var names: [_command.Commands.len][]const u8 = undefined;
    const count = save_legend.getNames(&names);

    const result = try renderer.getCommandInput(names[0..count], test_cfg);
    try std.testing.expect(result == .menu);

    const written = aw.writer.buffered();
    // The Menu, the Settings sheet and the choice list each end with the Back row.
    try std.testing.expectEqual(@as(usize, 3), std.mem.count(u8, written, MENU_BACK_ROW));
    try std.testing.expect(std.mem.endsWith(u8, written, MENU_BACK_ROW ++ "> "));
    try std.testing.expect(std.mem.indexOf(u8, written, "invalid choice") == null);
}

test "showMenu: a number past the last Settings row is refused" {
    var aw = Io.Writer.Allocating.init(std.testing.allocator);
    defer aw.deinit();
    var s = styler.PlainStyler{};
    var buf: [32]u8 = undefined;
    const past_last = try std.fmt.bufPrint(&buf, "{d}\n", .{config_table.rows.len + 1});
    // The refusal's acknowledgement reads a line of its own before Settings is drawn again.
    var renderer = scriptedRenderer(&aw, &s, &.{ menuPick(.settings, "\n"), past_last, "\n", "\n" });

    try std.testing.expect((try renderer.showMenu(test_cfg)) == null);
    const written = aw.writer.buffered();
    try std.testing.expectEqual(@as(usize, 2), std.mem.count(u8, written, "Settings:\n"));
    try std.testing.expect(std.mem.indexOf(u8, written, "invalid settings choice") != null);
}

test "showMenu: a number past a choice list's last choice is refused" {
    var aw = Io.Writer.Allocating.init(std.testing.allocator);
    defer aw.deinit();
    var s = styler.PlainStyler{};
    const past_last_choice = std.fmt.comptimePrint("{d}\n", .{comptime config_table.row("theme").kind.choices.len + 1});
    // The refusal's acknowledgement reads a line of its own before the choice list is drawn again.
    var renderer = scriptedRenderer(&aw, &s, &.{ menuPick(.settings, "\n"), settingsPick("theme", "\n"), past_last_choice, "\n", "\n" });

    try std.testing.expect((try renderer.showMenu(test_cfg)) == null);
    const written = aw.writer.buffered();
    try std.testing.expect(std.mem.indexOf(u8, written, "invalid choice") != null);
}

test "showMenu: Show Pencil Marks shows its state and toggles the setting" {
    var aw = Io.Writer.Allocating.init(std.testing.allocator);
    defer aw.deinit();

    var s = styler.PlainStyler{};
    const responses = [_][]const u8{menuPick(.pencil_marks, "\n")};
    const source: input_source.ReaderSource = .{
        .mock = input_source.MockSource.init(std.testing.allocator, &responses),
    };
    var renderer = AsciiRenderer(styler.PlainStyler).init(
        std.testing.allocator,
        &aw.writer,
        &s,
        source,
    );

    const result = (try renderer.showMenu(test_cfg)).?;
    try std.testing.expectEqualStrings("show_marks", result.valid.set_config.field);
    try std.testing.expect(!result.valid.set_config.value.on);
    var buf: [64]u8 = undefined;
    const marks_row = try std.fmt.bufPrint(&buf, "{d}) {s} ({s})", .{ MenuEntry.pencil_marks.number(), config_table.row("show_marks").label(), config_table.ON_LABEL });
    try std.testing.expect(std.mem.indexOf(u8, aw.writer.buffered(), marks_row) != null);
}

test "showMenu: Show Pencil Marks reads unavailable and its pick is ignored while Auto Pencil is on" {
    var aw = Io.Writer.Allocating.init(std.testing.allocator);
    defer aw.deinit();

    var s = styler.PlainStyler{};
    // The ignored pick falls through to Quit, so the menu is not merely re-drawn.
    const responses = [_][]const u8{ menuPick(.pencil_marks, "\n"), menuPick(.quit, "\n") };
    const source: input_source.ReaderSource = .{
        .mock = input_source.MockSource.init(std.testing.allocator, &responses),
    };
    var renderer = AsciiRenderer(styler.PlainStyler).init(
        std.testing.allocator,
        &aw.writer,
        &s,
        source,
    );
    var cfg = test_cfg;
    cfg.auto_pencil = true;

    const result = (try renderer.showMenu(cfg)).?;
    try std.testing.expectEqualStrings(@tagName(try parse_support.expectValid(result)), "quit");
    var buf: [64]u8 = undefined;
    const marks_row = try std.fmt.bufPrint(&buf, "{d}) {s} (unavailable)", .{ MenuEntry.pencil_marks.number(), config_table.row("show_marks").label() });
    const written = aw.writer.buffered();
    try std.testing.expect(std.mem.indexOf(u8, written, marks_row) != null);
    try std.testing.expect(std.mem.indexOf(u8, written, "invalid menu choice") == null);
}

test "render: with marks visible the board is the large one, three lines per row" {
    var aw = Io.Writer.Allocating.init(std.testing.allocator);
    defer aw.deinit();

    var s = styler.PlainStyler{};
    var renderer = AsciiRenderer(styler.PlainStyler).init(
        std.testing.allocator,
        &aw.writer,
        &s,
        .{ .stdin = input_source.StdinSource.initStdin(std.testing.allocator, std.testing.io) },
    );

    var b = board.Board.init();
    b.toggleMark(8, 8, .nine);
    try renderer.render(.{ .board = b.asView(), .marks_visible = true });

    const contents = aw.writer.buffered();
    try std.testing.expect(std.mem.startsWith(u8, contents, LARGE_COLUMN_HEADER ++ LARGE_TOP_BORDER));
    try std.testing.expect(std.mem.endsWith(u8, contents, " ··9 │\n" ++ LARGE_BOTTOM_BORDER));
    const frame_lines = 5; // column header, top border, two box rules, bottom border
    try std.testing.expectEqual(9 * @as(usize, styler.LARGE_CELL_LINES) + frame_lines, std.mem.count(u8, contents, "\n"));
}

const region_on = styler.REGION_ON;

test "render: no region shading when selection is null" {
    var aw = Io.Writer.Allocating.init(std.testing.allocator);
    defer aw.deinit();

    var s = styler.AnsiStyler{};
    var renderer = AsciiRenderer(styler.AnsiStyler).init(
        std.testing.allocator,
        &aw.writer,
        &s,
        .{ .stdin = input_source.StdinSource.initStdin(std.testing.allocator, std.testing.io) },
    );

    const b = board.Board.init();
    try renderer.render(.{ .board = b.asView() });

    const contents = aw.writer.buffered();
    try std.testing.expect(std.mem.indexOf(u8, contents, region_on) == null);
}

const conflict = @import("../../core/board/conflict.zig");

test "render: region shading when selection provided" {
    var aw = Io.Writer.Allocating.init(std.testing.allocator);
    defer aw.deinit();

    var s = styler.AnsiStyler{};
    var renderer = AsciiRenderer(styler.AnsiStyler).init(
        std.testing.allocator,
        &aw.writer,
        &s,
        .{ .stdin = input_source.StdinSource.initStdin(std.testing.allocator, std.testing.io) },
    );

    const b = board.Board.init();
    try renderer.render(.{ .board = b.asView(), .selected = .{ .row = 4, .col = 4 }, .region = conflict.unitsMask(4, 4) });

    const contents = aw.writer.buffered();
    try std.testing.expect(std.mem.indexOf(u8, contents, region_on) != null);
}

test "renderer prompt messages read as sentences" {
    const sentence = @import("../../test/sentence.zig");
    try sentence.expectSentence(NO_COMMANDS_MSG);
}

/// One Menu row as the player sees it: the entry's number from `MenuEntry`, the text spelled out here.
fn menuRow(comptime entry: MenuEntry, comptime text: []const u8) []const u8 {
    return std.fmt.comptimePrint("  {d}) {s}\n", .{ comptime entry.number(), text });
}

test "showMenu: Game Info is greyed while the legend does not offer it, and picks the command when it does" {
    var aw = Io.Writer.Allocating.init(std.testing.allocator);
    defer aw.deinit();
    var s = styler.PlainStyler{};
    var renderer = scriptedRenderer(&aw, &s, &.{ menuPick(.game_info, "\n"), "\n", menuPick(.game_info, "\n") });
    try std.testing.expect((try renderer.showMenu(test_cfg)) == null);
    const greyed = menuRow(.game_info, "Game Info (unavailable)");
    try std.testing.expect(std.mem.indexOf(u8, aw.writer.buffered(), greyed) != null);

    renderer.can_game_info = true;
    const picked = (try renderer.showMenu(test_cfg)).?;
    try std.testing.expect(picked.valid == .game_info);
}

test "showMenu: every row reads as pinned in every state" {
    inline for (.{ false, true }) |auto_save| inline for (.{ false, true }) |solve| inline for (.{ false, true }) |auto_pencil| {
        var aw = Io.Writer.Allocating.init(std.testing.allocator);
        defer aw.deinit();
        var s = styler.PlainStyler{};
        var renderer = scriptedRenderer(&aw, &s, &.{"\n"});
        renderer.can_solve = solve;
        // The legend greys Save while Auto Save is on; the Menu follows it.
        renderer.can_save = !auto_save;
        renderer.can_game_info = true;
        var cfg = test_cfg;
        cfg.auto_save = auto_save;
        cfg.auto_pencil = auto_pencil;

        try std.testing.expect((try renderer.showMenu(cfg)) == null);

        const save_text = if (auto_save) "Save (unavailable)" else "Save";
        const solve_text = if (solve) "Solve" else "Solve (unavailable)";
        const marks_text = if (auto_pencil) "Pencil Marks (unavailable)" else "Pencil Marks (On)";
        const expected_rows = [_][]const u8{
            menuRow(.save, save_text),
            menuRow(.open, "Open"),
            menuRow(.import, "Import"),
            menuRow(.@"export", "Export"),
            menuRow(.new, "New"),
            menuRow(.save_as, "Save As"),
            menuRow(.game_info, "Game Info"),
            menuRow(.settings, "Settings"),
            menuRow(.quit, "Quit"),
            menuRow(.hint, "Hint"),
            menuRow(.solve, solve_text),
            menuRow(.copy_puzzle, "Copy"),
            menuRow(.paste_puzzle, "Paste"),
            menuRow(.show_region, "Show Region (Off)"),
            menuRow(.pencil_marks, marks_text),
            menuRow(.about, "About"),
            menuRow(.help, "Help"),
        };
        const written = aw.writer.buffered();
        try std.testing.expect(std.mem.startsWith(u8, written, "\nMenu:\n"));
        try std.testing.expect(std.mem.endsWith(u8, written, MENU_BACK_ROW ++ "> "));
        // A row in the wrong order or state would not sit on a line of its own.
        for (expected_rows) |row| try std.testing.expect(std.mem.indexOf(u8, written, row) != null);
        try expectMenuTitlesAbove(written);
    };
}

/// Each menu's title is on a line of its own, directly above the menu's first row.
fn expectMenuTitlesAbove(written: []const u8) !void {
    inline for (std.enums.values(menu_entry.Menu)) |menu| {
        const first = comptime firstEntryOf(menu);
        const heading = std.fmt.comptimePrint(" {s}\n  {d}) ", .{ comptime menu.title(), comptime first.number() });
        try std.testing.expect(std.mem.indexOf(u8, written, heading) != null);
    }
}

/// The first Menu entry that sits under `menu`.
fn firstEntryOf(comptime menu: menu_entry.Menu) MenuEntry {
    for (std.enums.values(MenuEntry)) |entry| {
        if (entry.menu() == menu) return entry;
    }
    @compileError("a menu with no entries");
}

test "showHelp: a contents number shows the entry as plain text and Enter goes back" {
    var aw = Io.Writer.Allocating.init(std.testing.allocator);
    defer aw.deinit();

    var s = styler.PlainStyler{};
    const responses = [_][]const u8{ "1\n", "\n", "\n" };
    const source: input_source.ReaderSource = .{
        .mock = input_source.MockSource.init(std.testing.allocator, &responses),
    };
    var renderer = AsciiRenderer(styler.PlainStyler).init(std.testing.allocator, &aw.writer, &s, source);

    try renderer.showHelp(null);

    const written = aw.writer.buffered();
    try std.testing.expect(std.mem.indexOf(u8, written, "Help:\n Rules\n  1) The Rules\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, written, "- each row holds every digit once,") != null);
    try std.testing.expect(std.mem.indexOf(u8, written, "**") == null);
}

test "showHelpEntry: a long entry waits after a page, and q goes back without reading on" {
    var aw = Io.Writer.Allocating.init(std.testing.allocator);
    defer aw.deinit();

    var body = Io.Writer.Allocating.init(std.testing.allocator);
    defer body.deinit();
    for (0..help_view.PAGE_LINES + 5) |i| try body.writer.print("line {d}\n\n", .{i});
    const long: help_catalog.Entry = .{ .id = "long", .title = "Long", .body = body.written() };

    var s = styler.PlainStyler{};
    const responses = [_][]const u8{"q\n"};
    const source: input_source.ReaderSource = .{
        .mock = input_source.MockSource.init(std.testing.allocator, &responses),
    };
    var renderer = AsciiRenderer(styler.PlainStyler).init(std.testing.allocator, &aw.writer, &s, source);

    try renderer.showHelpEntry(long);

    const written = aw.writer.buffered();
    try std.testing.expect(std.mem.indexOf(u8, written, "line 0") != null);
    try std.testing.expect(std.mem.indexOf(u8, written, help_view.MORE_PROMPT) != null);
    try std.testing.expect(std.mem.indexOf(u8, written, "line 24") == null);
    try std.testing.expect(std.mem.indexOf(u8, written, PRESS_ENTER_PROMPT) == null);
}

test "showHelp: a focus entry is listed first and a contents number picks it" {
    var aw = Io.Writer.Allocating.init(std.testing.allocator);
    defer aw.deinit();

    var s = styler.PlainStyler{};
    const responses = [_][]const u8{ "1\n", "\n", "\n" };
    const source: input_source.ReaderSource = .{
        .mock = input_source.MockSource.init(std.testing.allocator, &responses),
    };
    var renderer = AsciiRenderer(styler.PlainStyler).init(std.testing.allocator, &aw.writer, &s, source);

    try renderer.showHelp("pencil");

    const written = aw.writer.buffered();
    const entry = help_catalog.findEntry(renderer.front_end, "pencil").?;
    var listed: [64]u8 = undefined;
    const first = try std.fmt.bufPrint(&listed, "Help:\n  1) {s}\n Rules\n  2) The Rules\n", .{entry.title});
    try std.testing.expect(std.mem.indexOf(u8, written, first) != null);
    try std.testing.expect(std.mem.indexOf(u8, written, "Pencil is a switch") != null);
}

test "showHelp: a focus that is no entry leaves the contents as they are" {
    var aw = Io.Writer.Allocating.init(std.testing.allocator);
    defer aw.deinit();

    var s = styler.PlainStyler{};
    const responses = [_][]const u8{"\n"};
    const source: input_source.ReaderSource = .{
        .mock = input_source.MockSource.init(std.testing.allocator, &responses),
    };
    var renderer = AsciiRenderer(styler.PlainStyler).init(std.testing.allocator, &aw.writer, &s, source);

    try renderer.showHelp("no_such_entry");

    try std.testing.expect(std.mem.indexOf(u8, aw.writer.buffered(), "Help:\n Rules\n  1) The Rules\n") != null);
}
