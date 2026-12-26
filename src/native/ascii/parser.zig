//! ASCII command parser — turns raw terminal text into `command.Command` values.
//! Renderer-specific: prefix matching, case-insensitive disambiguation, coordinate parsing.

const std = @import("std");
const cm = @import("../../core/command.zig");
const cell_module = @import("../../core/board/cell.zig");
const logger = @import("../../core/logger.zig");

const log = logger.Logger(.parser);

// Re-export domain types so callers need only this import
pub const FillData = cm.FillData;
pub const ClearData = cm.ClearData;
pub const SaveData = cm.SaveData;
pub const OpenData = cm.OpenData;
pub const NewData = cm.NewData;
pub const ImportData = cm.ImportData;
pub const CommandTag = cm.CommandTag;
pub const Command = cm.Command;
pub const ParseResultTag = cm.ParseResultTag;
pub const ParseCommandResult = cm.ParseCommandResult;
pub const SaveFileResult = cm.SaveFileResult;
pub const OpenFileResult = cm.OpenFileResult;
pub const CommandTableEntry = cm.CommandTableEntry;
pub const Commands = cm.Commands;
pub const SessionCommands = cm.SessionCommands;
pub const getName = cm.getName;

// ---------------------------------------------------------------------------

/// Sentences the terminal's error box shows for input it can't run.
pub const EMPTY_INPUT_MSG = "Type a command, then press Enter.";
pub const UNKNOWN_COMMAND_MSG = "That command is not available right now.";
pub const FILL_USAGE_MSG = "Fill needs a cell and a digit, for example: fill A1 5.";
pub const CLEAR_USAGE_MSG = "Clear needs a cell, for example: clear A1.";
pub const HINT_USAGE_MSG = "Hint takes at most one cell, for example: hint A1.";
pub const CELL_FORMAT_MSG = "A cell is a letter from A to I followed by a number from 1 to 9, for example A1.";
pub const DIGIT_FORMAT_MSG = "The digit must be a number from 1 to 9.";
pub const DIGIT_USAGE_MSG = "Digit takes at most one cell, for example: digit E5.";
pub const NAVIGATE_USAGE_MSG = "Navigate takes a cell, a direction or nothing, for example: n e5, n up, n box up or n.";
pub const BOOKMARK_USAGE_MSG = "Bookmark takes no words after it, for example: bookmark.";
pub const REWIND_USAGE_MSG = "Rewind takes no words after it, for example: rewind.";
const AMBIGUOUS_FMT = "That could mean {s}. Type more of the command to choose one.";

const coordError: ParseCommandResult = .{ .error_msg = CELL_FORMAT_MSG };

/// Holds the one formatted message; it stays valid until the next parse.
var ambiguity_buf: [256]u8 = undefined;

/// Trim → tokenize → re-dispatch through prefix dispatch (backward compat).
pub fn parse(input_line: []const u8) ParseCommandResult {
    var cmds_buf: [Commands.len][]const u8 = undefined;
    for (Commands, 0..) |entry, i| {
        cmds_buf[i] = entry.typed();
    }
    return parseWithCommands(input_line, &cmds_buf);
}

// ---------------------------------------------------------------------------
// Prefix dispatch
// ---------------------------------------------------------------------------

/// Case-insensitive prefix match up to `len` characters.
fn prefixMatch(a: []const u8, b: []const u8, len: usize) bool {
    var i: usize = 0;
    while (i < len) : (i += 1) {
        if (std.ascii.toLower(a[i]) != std.ascii.toLower(b[i])) return false;
    }
    return true;
}

/// Dispatch resolved command name to its argument parser.
fn dispatchToParser(cmd_name: []const u8, it: anytype) ParseCommandResult {
    if (std.ascii.eqlIgnoreCase(cmd_name, "fill")) {
        const coord_str = it.next() orelse return .{ .error_msg = FILL_USAGE_MSG };
        const digit_s = it.next() orelse return .{ .error_msg = FILL_USAGE_MSG };
        return parseFill(coord_str, digit_s);
    }
    // The Pencil switch; a mark is made with Pencil on, then fill.
    if (std.ascii.eqlIgnoreCase(cmd_name, "pencil")) return .{ .valid = Command.toggle_pencil_mode };
    if (std.ascii.eqlIgnoreCase(cmd_name, "clear")) {
        const coord_s = it.next() orelse return .{ .error_msg = CLEAR_USAGE_MSG };
        return parseClear(coord_s);
    }
    if (std.ascii.eqlIgnoreCase(cmd_name, "quit")) return parseQuit();
    if (std.ascii.eqlIgnoreCase(cmd_name, "undo")) return .{ .valid = Command.undo };
    if (std.ascii.eqlIgnoreCase(cmd_name, "redo")) return .{ .valid = Command.redo };
    // Both take no argument; a stray word asks for the bare command rather than rewinding anyway.
    if (std.ascii.eqlIgnoreCase(cmd_name, "bookmark")) return parseNoArgs(it, Command.bookmark, BOOKMARK_USAGE_MSG);
    if (std.ascii.eqlIgnoreCase(cmd_name, "rewind")) return parseNoArgs(it, Command.rewind, REWIND_USAGE_MSG);
    if (std.ascii.eqlIgnoreCase(cmd_name, "digit")) return parseDigit(it);
    if (std.ascii.eqlIgnoreCase(cmd_name, "navigate")) return parseNavigate(it);
    if (std.ascii.eqlIgnoreCase(cmd_name, "menu")) return .menu;
    if (std.ascii.eqlIgnoreCase(cmd_name, "save"))
        return .{ .valid = Command{ .save = SaveData{ .path = null } } };
    if (std.ascii.eqlIgnoreCase(cmd_name, "open")) return .{ .valid = Command{ .open = OpenData{ .path = null } } };
    if (std.ascii.eqlIgnoreCase(cmd_name, "import")) return .{ .valid = Command{ .import = ImportData{ .path = null } } };

    if (std.ascii.eqlIgnoreCase(cmd_name, "SaveAs")) return .{ .valid = Command{ .save_as = SaveData{ .path = null } } };
    if (std.ascii.eqlIgnoreCase(cmd_name, "new")) return .{ .valid = Command{ .new = NewData{} } };
    if (std.ascii.eqlIgnoreCase(cmd_name, "Hint")) return parseHint(it);
    if (std.ascii.eqlIgnoreCase(cmd_name, "Solve")) return .{ .valid = Command.solve };

    return .{ .error_msg = UNKNOWN_COMMAND_MSG };
}

const MaxMatchedCommands = 32;

/// Extract CamelCase acronym from a command name. "SaveAs" -> "SA".
fn acronymOf(name: []const u8, buf: []u8) []u8 {
    var idx: usize = 0;
    const first = @as(u8, std.ascii.toUpper(name[0]));
    if (idx < buf.len) buf[idx] = first else return buf[0..idx];
    idx += 1;
    for (name[1..]) |ch| {
        if (std.ascii.isUpper(ch)) {
            if (idx < buf.len) buf[idx] = ch else break;
            idx += 1;
        }
    }
    return buf[0..idx];
}

/// Public entry point — accepts available command names for prefix dispatch.
pub fn parseWithCommands(input_line: []const u8, cmd_names: []const []const u8) ParseCommandResult {
    const trimmed = std.mem.trim(u8, input_line, &std.ascii.whitespace);
    if (trimmed.len == 0) return .{ .error_msg = EMPTY_INPUT_MSG };

    var it = std.mem.tokenizeAny(u8, trimmed, &std.ascii.whitespace);
    const verb = it.next() orelse return .{ .error_msg = EMPTY_INPUT_MSG };

    // Check each command for prefix match — collect matches to report ambiguity
    var matched_cmds: [MaxMatchedCommands][]const u8 = undefined;
    var match_count: usize = 0;
    for (cmd_names) |name| {
        const min_len = @min(verb.len, name.len);
        if (prefixMatch(verb, name, min_len)) {
            matched_cmds[match_count] = name;
            match_count += 1;
        }
    }
    // Second pass: exact case-insensitive match wins over prefix-only matches
    for (matched_cmds[0..match_count]) |exact| {
        if (std.ascii.eqlIgnoreCase(verb, exact))
            return dispatchToParser(exact, &it);
    }
    switch (match_count) {
        0 => return .{ .error_msg = UNKNOWN_COMMAND_MSG },
        1 => return dispatchToParser(matched_cmds[0], &it),
        else => {
            // Tiebreaker: CamelCase acronym match. "sa" -> SaveAs (SA).
            for (matched_cmds[0..match_count]) |candidate| {
                var ac_buf: [16]u8 = undefined;
                const ac = acronymOf(candidate, &ac_buf);
                if (ac.len == verb.len and std.ascii.eqlIgnoreCase(verb, ac))
                    return dispatchToParser(candidate, &it);
            }
            // Ambiguous — list matched commands
            return buildAmbiguityMessage(matched_cmds[0..match_count]);
        },
    }
}

/// Quit takes no arguments.
fn parseQuit() ParseCommandResult {
    return .{ .valid = Command.quit };
}

/// A command that takes no arguments: a word after it asks for the bare command.
fn parseNoArgs(it: anytype, cmd: Command, usage_msg: []const u8) ParseCommandResult {
    if (it.next() != null) return .{ .error_msg = usage_msg };
    return .{ .valid = cmd };
}

/// Fill requires a chess-style coordinate and a digit 1-9.
fn parseFill(coord_str: []const u8, digit_s: []const u8) ParseCommandResult {
    const pos = parseCoordinate(coord_str) orelse return coordError;
    const dch = digit_s[0];
    if (dch < '1' or dch > '9') return .{ .error_msg = DIGIT_FORMAT_MSG };

    return .{ .valid = Command{
        .fill = FillData{
            .row = pos.row,
            .col = pos.col,
            .digit = cell_module.rawToCellValue(dch - '0'),
        },
    } };
}

/// Hint with optional coordinate — omit args for engine-pick.
fn parseHint(it: anytype) ParseCommandResult {
    const coord_s = it.next();
    if (coord_s == null) return .{ .valid = Command{ .hint = .{} } };
    const pos = parseCoordinate(coord_s.?) orelse return coordError;
    if (it.next() != null) return .{ .error_msg = HINT_USAGE_MSG };
    return .{ .valid = Command{ .hint = .{ .row = pos.row, .col = pos.col } } };
}

/// Digit with a cell hilights that cell's digit; bare Digit clears the hilight.
fn parseDigit(it: anytype) ParseCommandResult {
    const coord_s = it.next() orelse return .{ .valid = Command{ .navigate = .{ .none = {} } } };
    const pos = parseCoordinate(coord_s) orelse return coordError;
    if (it.next() != null) return .{ .error_msg = DIGIT_USAGE_MSG };
    return .{ .valid = Command{ .hilight_digit = .{ .row = pos.row, .col = pos.col } } };
}

/// Navigate takes a cell (`N e5`), a direction, optionally by box (`N up`, `N box up`), or nothing (`N`).
fn parseNavigate(it: anytype) ParseCommandResult {
    const first = it.next() orelse return .{ .valid = Command{ .navigate = .{ .none = {} } } };
    const second = it.next();
    if (it.next() != null) return .{ .error_msg = NAVIGATE_USAGE_MSG };
    if (second == null) {
        if (parseDirection(first)) |direction| return navigateMove(direction, .cell);
        const pos = parseCoordinate(first) orelse return .{ .error_msg = NAVIGATE_USAGE_MSG };
        return .{ .valid = Command{ .navigate = .{ .cell = .{ .row = pos.row, .col = pos.col } } } };
    }
    if (!std.ascii.eqlIgnoreCase(first, "box")) return .{ .error_msg = NAVIGATE_USAGE_MSG };
    const direction = parseDirection(second.?) orelse return .{ .error_msg = NAVIGATE_USAGE_MSG };
    return navigateMove(direction, .box);
}

/// The Navigate command for one move.
fn navigateMove(direction: cm.Direction, unit: cm.MoveUnit) ParseCommandResult {
    return .{ .valid = Command{ .navigate = .{ .move = .{ .direction = direction, .unit = unit } } } };
}

/// A direction word, any case; null for anything else.
fn parseDirection(word: []const u8) ?cm.Direction {
    var buf: [8]u8 = undefined;
    if (word.len > buf.len) return null;
    return std.meta.stringToEnum(cm.Direction, std.ascii.lowerString(&buf, word));
}

/// Clear requires a chess-style coordinate.
fn parseClear(cmd_coord_s: []const u8) ParseCommandResult {
    const pos = parseCoordinate(cmd_coord_s) orelse return coordError;
    return .{ .valid = Command{
        .clear = ClearData{ .row = pos.row, .col = pos.col },
    } };
}

/// Parse a chess-style coordinate (e.g. "A1") into row/col indices 0-8.
fn parseCoordinate(s: []const u8) ?ClearData {
    if (s.len != 2) return null;
    const col_l = std.ascii.toLower(s[0]);
    const row_d = s[1];
    if (col_l < 'a' or col_l > 'i') return null;
    if (row_d < '1' or row_d > '9') return null;
    return .{ .row = @intCast(row_d - '1'), .col = @intCast(col_l - 'a') };
}

/// "That could mean Save, SaveAs. …" for a prefix several commands share.
fn buildAmbiguityMessage(matched: []const []const u8) ParseCommandResult {
    var names_buf: [192]u8 = undefined;
    var w: std.Io.Writer = .fixed(&names_buf);
    for (matched, 0..) |name, i| {
        if (i > 0) w.writeAll(", ") catch |err| {
            log.warn("ambiguous command list cut short: {s}", .{@errorName(err)});
            break;
        };
        w.writeAll(name) catch |err| {
            log.warn("ambiguous command list cut short: {s}", .{@errorName(err)});
            break;
        };
    }
    const msg = std.fmt.bufPrint(&ambiguity_buf, AMBIGUOUS_FMT, .{w.buffered()}) catch |err| {
        log.err("ambiguity message does not fit its buffer: {s}", .{@errorName(err)});
        return .{ .error_msg = UNKNOWN_COMMAND_MSG };
    };
    return .{ .error_msg = msg };
}

// ---------------------------------------------------------------------------
// Tests — parser returns correct tagged unions
// ---------------------------------------------------------------------------

test "parse fill command A1 7 → .valid with row 0, col 0, digit seven" {
    const res = parse("fill A1 7");
    if (res != .valid) return error.TestFailed;
    try std.testing.expectEqual(@as(u4, 0), res.valid.fill.row);
    try std.testing.expectEqual(@as(u4, 0), res.valid.fill.col);
    try std.testing.expectEqual(cell_module.CellValue.seven, res.valid.fill.digit);
}

test "parse digit E5 and d e5 hilight that cell; bare digit clears; extra words are refused" {
    const full = parse("digit e5").valid.hilight_digit;
    try std.testing.expectEqual(@as(u4, 4), full.row);
    try std.testing.expectEqual(@as(u4, 4), full.col);
    const short = parse("d e5").valid.hilight_digit;
    try std.testing.expectEqual(full, short);
    try std.testing.expectEqual(Command{ .navigate = .{ .none = {} } }, parse("digit").valid);
    try std.testing.expectEqualStrings(DIGIT_USAGE_MSG, parse("digit e5 e6").error_msg);
    try std.testing.expectEqualStrings(CELL_FORMAT_MSG, parse("digit z9").error_msg);
}

test "parse clear command C3 → .valid clear at row 2 col 2" {
    const res = parse("clear C3");
    if (res != .valid) return error.TestFailed;
    try std.testing.expectEqual(@as(u4, 2), res.valid.clear.row);
    try std.testing.expectEqual(@as(u4, 2), res.valid.clear.col);
}

test "parse quit → .valid quit" {
    const res = parse("quit");
    if (res != .valid) return error.TestFailed;
}

test "parse empty line → .error_msg" {
    const res = parse("   ");
    if (res == .error_msg) {
        try std.testing.expectEqualStrings(EMPTY_INPUT_MSG, res.error_msg);
    } else {
        return error.TestFailed;
    }
}

test "parse unknown verb → .error_msg describing the issue" {
    const res = parse("foobar");
    if (res != .error_msg) return error.TestFailed;
}

test "parse fill with out-of-range column (J1) → .error_msg" {
    const res = parse("fill J1 5");
    if (res != .error_msg) return error.TestFailed;
}

test "parse fill with out-of-range row (A0) → .error_msg" {
    const res = parse("fill A0 5");
    if (res != .error_msg) return error.TestFailed;
}

test "parse fill A1 with non-digit value → .error_msg" {
    const res = parse("fill A1 X");
    if (res != .error_msg) return error.TestFailed;
}

test "parse fill with malformed coordinate (extra chars) → .error_msg" {
    const res = parse("fill ABC 5");
    if (res != .error_msg) return error.TestFailed;
}

test "parse clear with out-of-range column (J3) → .error_msg" {
    const res = parse("clear J3");
    if (res != .error_msg) return error.TestFailed;
}

test "parse clear with out-of-range row (C0) → .error_msg" {
    const res = parse("clear C0");
    if (res != .error_msg) return error.TestFailed;
}

test "parse clear with single-char coordinate → .error_msg" {
    const res = parse("clear Z");
    if (res != .error_msg) return error.TestFailed;
}

test "parse error cases return .error_msg tag (not .invalid_message)" {
    const empty = parse("");
    if (empty != .error_msg) return error.TestFailed;

    const unknown = parse("foobar");
    if (unknown != .error_msg) return error.TestFailed;

    const bad_coord = parse("fill J1 5");
    if (bad_coord != .error_msg) return error.TestFailed;

    const bad_digit = parse("fill A1 X");
    if (bad_digit != .error_msg) return error.TestFailed;
}

test "parse undo command (upper U) → .valid .undo" {
    const res = parse("U");
    if (res != .valid) return error.TestFailed;
    try std.testing.expectEqualStrings(@tagName(res.valid), "undo");
}

test "parse undo command (lower u) → .valid .undo" {
    const res = parse("u");
    if (res != .valid) return error.TestFailed;
    try std.testing.expectEqualStrings(@tagName(res.valid), "undo");
}

test "parse redo command (upper R) → .valid .redo" {
    const res = parse("R");
    if (res != .valid) return error.TestFailed;
    try std.testing.expectEqualStrings(@tagName(res.valid), "redo");
}

test "parse redo command (lower r) → .valid .redo" {
    const res = parse("r");
    if (res != .valid) return error.TestFailed;
    try std.testing.expectEqualStrings(@tagName(res.valid), "redo");
}

test "parseWithCommands: partial prefix resolves to Fill" {
    const cmds = [_][]const u8{ getName(.fill), getName(.clear), getName(.quit) };
    const res = parseWithCommands("f A1 7", &cmds);
    if (res != .valid) return error.TestFailed;
    try std.testing.expectEqualStrings(@tagName(res.valid), "fill");
    try std.testing.expectEqual(@as(u4, 0), res.valid.fill.row);
}

test "parseWithCommands: u resolves to Undo naturally" {
    const cmds = [_][]const u8{ getName(.fill), getName(.clear), getName(.undo), getName(.quit) };
    const res = parseWithCommands("u", &cmds);
    if (res != .valid) return error.TestFailed;
    try std.testing.expectEqualStrings(@tagName(res.valid), "undo");
}

test "parseWithCommands: r resolves to Redo naturally" {
    const cmds = [_][]const u8{ getName(.fill), getName(.clear), getName(.redo), getName(.quit) };
    const res = parseWithCommands("r", &cmds);
    if (res != .valid) return error.TestFailed;
    try std.testing.expectEqualStrings(@tagName(res.valid), "redo");
}

test "parseWithCommands: single-char q resolves to Quit" {
    const cmds = [_][]const u8{ getName(.fill), getName(.clear), getName(.undo), getName(.redo), getName(.quit) };
    const res = parseWithCommands("q", &cmds);
    if (res != .valid) return error.TestFailed;
    try std.testing.expectEqualStrings(@tagName(res.valid), "quit");
}

test "parseWithCommands: unknown verb returns error_msg" {
    const cmds = [_][]const u8{ getName(.fill), getName(.clear), getName(.quit) };
    const res = parseWithCommands("foobar", &cmds);
    if (res != .error_msg) return error.TestFailed;
}

test "parseWithCommands: fill missing arguments still errors" {
    const cmds = [_][]const u8{ getName(.fill), getName(.clear), getName(.quit) };
    const res = parseWithCommands("fi A1", &cmds);
    if (res != .error_msg) return error.TestFailed;
}

test "parseWithCommands: ambiguous prefix returns error_msg listing matched commands" {
    const cmds = [_][]const u8{ getName(.redo), "Repeat", getName(.fill), getName(.quit) };
    const res = parseWithCommands("Re", &cmds);
    try std.testing.expect(res == .error_msg);
    try std.testing.expect(std.mem.indexOf(u8, res.error_msg, getName(.redo)) != null);
    try std.testing.expect(std.mem.indexOf(u8, res.error_msg, "Repeat") != null);
}

test "typed Bookmark and Rewind reach the engine; Redo keeps Red as its prefix" {
    const marked = parse("B");
    if (marked != .valid) return error.TestFailed;
    try std.testing.expectEqualStrings("bookmark", @tagName(marked.valid));

    const rewound = parse("Rew");
    if (rewound != .valid) return error.TestFailed;
    try std.testing.expectEqualStrings("rewind", @tagName(rewound.valid));

    // Rewind's arrival on R does not take Redo's prefix.
    const redone = parse("Red");
    if (redone != .valid) return error.TestFailed;
    try std.testing.expectEqualStrings("redo", @tagName(redone.valid));
}

test "the exact names work in any case" {
    const bookmark = parse("BOOKMARK");
    if (bookmark != .valid) return error.TestFailed;
    try std.testing.expectEqualStrings("bookmark", @tagName(bookmark.valid));

    const rewind = parse("rEwInD");
    if (rewind != .valid) return error.TestFailed;
    try std.testing.expectEqualStrings("rewind", @tagName(rewind.valid));
}

test "a word after Bookmark or Rewind asks for the bare command" {
    try std.testing.expectEqualStrings(BOOKMARK_USAGE_MSG, parse("bookmark A1").error_msg);
    try std.testing.expectEqualStrings(REWIND_USAGE_MSG, parse("rew 5").error_msg);
}

test "parser error messages read as sentences, including a formatted ambiguous one" {
    const sentence = @import("../../test/sentence.zig");
    inline for (.{ EMPTY_INPUT_MSG, UNKNOWN_COMMAND_MSG, FILL_USAGE_MSG, CLEAR_USAGE_MSG, HINT_USAGE_MSG, CELL_FORMAT_MSG, DIGIT_FORMAT_MSG, BOOKMARK_USAGE_MSG, REWIND_USAGE_MSG }) |msg|
        try sentence.expectSentence(msg);
    const cmds = [_][]const u8{ getName(.save), getName(.save_as), getName(.quit) };
    const res = parseWithCommands("sav", &cmds);
    try std.testing.expectEqualStrings("That could mean Save, SaveAs. Type more of the command to choose one.", res.error_msg);
    try sentence.expectSentence(res.error_msg);
}

test "parseWithCommands: Fi A1 3 resolves to Fill (mixed case prefix)" {
    const cmds = [_][]const u8{ getName(.fill), getName(.clear), getName(.quit) };
    const res = parseWithCommands("Fi A1 3", &cmds);
    if (res != .valid) return error.TestFailed;
    try std.testing.expectEqualStrings(@tagName(res.valid), "fill");
    try std.testing.expectEqual(@as(u4, 0), res.valid.fill.row);
    try std.testing.expectEqual(@as(u4, 0), res.valid.fill.col);
    try std.testing.expectEqual(cell_module.CellValue.three, res.valid.fill.digit);
}

test "parseWithCommands: FI B2 5 resolves to Fill (all caps prefix)" {
    const cmds = [_][]const u8{ getName(.fill), getName(.clear), getName(.quit) };
    const res = parseWithCommands("FI B2 5", &cmds);
    if (res != .valid) return error.TestFailed;
    try std.testing.expectEqualStrings(@tagName(res.valid), "fill");
    try std.testing.expectEqual(@as(u4, 1), res.valid.fill.row);
    try std.testing.expectEqual(@as(u4, 1), res.valid.fill.col);
    try std.testing.expectEqual(cell_module.CellValue.five, res.valid.fill.digit);
}

test "parse menu → .menu" {
    try std.testing.expect(parse("menu") == .menu);
}

test "parse save is not on main-line Commands" {
    const res = parse("save");
    try std.testing.expect(res == .error_msg);
}

test "parseWithCommands still resolves session names for menu dispatch" {
    const names = [_][]const u8{ "Save", "Open" };
    const res = parseWithCommands("save", &names);
    try std.testing.expect(res == .valid);
    try std.testing.expectEqualStrings(@tagName(res.valid), "save");
}

test "parseWithCommands: hint engine-pick" {
    const names = [_][]const u8{"Hint"};
    const res = parseWithCommands("hint", &names);
    try std.testing.expect(res == .valid);
    try std.testing.expectEqualStrings(@tagName(res.valid), "hint");
    try std.testing.expect(res.valid.hint.row == null and res.valid.hint.col == null);
}

test "parseWithCommands: hint targeted coordinate" {
    const names = [_][]const u8{"Hint"};
    const res = parseWithCommands("hint e5", &names);
    try std.testing.expect(res == .valid);
    try std.testing.expectEqualStrings(@tagName(res.valid), "hint");
    try std.testing.expectEqual(@as(?u4, 4), res.valid.hint.row);
    try std.testing.expectEqual(@as(?u4, 4), res.valid.hint.col);
}

test "Commands table: tag-name mapping" {
    const entries = Commands;
    try std.testing.expectEqualStrings("Fill", entries[0].typed());
    try std.testing.expect(entries[0].tag == .fill);
    try std.testing.expectEqualStrings("Clear", entries[1].typed());
    try std.testing.expect(entries[1].tag == .clear);
    try std.testing.expectEqualStrings("Hint", entries[2].typed());
    try std.testing.expect(entries[2].tag == .hint);
    try std.testing.expectEqualStrings("Quit", entries[3].typed());
    try std.testing.expect(entries[3].tag == .quit);
    try std.testing.expectEqualStrings("Undo", entries[4].typed());
    try std.testing.expect(entries[4].tag == .undo);
    try std.testing.expectEqualStrings("Redo", entries[5].typed());
    try std.testing.expect(entries[5].tag == .redo);
    try std.testing.expectEqualStrings("Menu", entries[6].typed());
    try std.testing.expect(entries[6].tag == null);
    try std.testing.expectEqualStrings("Pencil", entries[7].typed());
    try std.testing.expect(entries[7].tag == .toggle_pencil_mode);
}

test "pencil: bare p toggles the Pencil switch" {
    try std.testing.expectEqual(Command.toggle_pencil_mode, parse("p").valid);
    try std.testing.expectEqual(Command.toggle_pencil_mode, parse("Pencil").valid);
}

test "getName returns correct display name for each tag" {
    try std.testing.expectEqualStrings("Fill", getName(.fill));
    try std.testing.expectEqualStrings("Clear", getName(.clear));
    try std.testing.expectEqualStrings("Quit", getName(.quit));
    try std.testing.expectEqualStrings("Undo", getName(.undo));
    try std.testing.expectEqualStrings("Redo", getName(.redo));
    try std.testing.expectEqualStrings("Save", getName(.save));
    try std.testing.expectEqualStrings("Open", getName(.open));
    try std.testing.expectEqualStrings("Import", getName(.import));
    try std.testing.expectEqualStrings("New", getName(.new));
}

test "parse navigate: a cell, a direction, or a box move" {
    const cell = parse("n e5").valid.navigate.cell;
    try std.testing.expectEqual(@as(u4, 4), cell.row);
    try std.testing.expectEqual(@as(u4, 4), cell.col);
    const up = parse("N UP").valid.navigate.move;
    try std.testing.expectEqual(cm.Direction.up, up.direction);
    try std.testing.expectEqual(cm.MoveUnit.cell, up.unit);
    const box = parse("navigate box left").valid.navigate.move;
    try std.testing.expectEqual(cm.Direction.left, box.direction);
    try std.testing.expectEqual(cm.MoveUnit.box, box.unit);
}

test "parse navigate: bare n is a navigate to nowhere" {
    try std.testing.expect(parse("n").valid.navigate == .none);
    try std.testing.expect(parse("navigate").valid.navigate == .none);
}

test "parse navigate: anything else gets the usage sentence" {
    for ([_][]const u8{ "n sideways", "n box", "n box e5", "n up up up", "n z9" }) |line| {
        try std.testing.expectEqualStrings(NAVIGATE_USAGE_MSG, parse(line).error_msg);
    }
}
