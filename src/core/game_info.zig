//! Game Info — the facts about the game being played and the sentences that state them,
//! so no front end words or counts any of them.

// The engine and file session the facts come from, and the generator's difficulty bands.
const std = @import("std");
const board = @import("board/board.zig");
const cell = @import("board/cell.zig");
const game_engine = @import("engine/game_engine.zig");
const file_session = @import("flow/file_session.zig");
const logic = @import("logic.zig");
const puzzle_gen = @import("puzzle_gen/mod.zig");
const command = @import("command.zig");
const step_mod = @import("flow/step.zig");
const save_defaults = @import("save_defaults.zig");
const save_handle = @import("save_handle.zig");
const state_mod = @import("engine/state.zig");
const logger = @import("logger.zig");
const stopwatch_mod = @import("stopwatch.zig");
const log = logger.Logger(.sudoku);

/// Longest text: the fixed sentences plus a file name and directory, which are parts of one locator.
pub const MAX_TEXT_LEN = file_session.MAX_NAME_LEN + 1024;

/// The file the game is saved in.
pub const NAME_FMT = "File: {s}.";
/// A game that belongs to no file.
pub const UNSAVED_TEXT = "This game is not saved to a file.";
/// Stands for the part of a path the handle does not tell (the web host hides where its folder is).
pub const FOLDER_UNKNOWN_PARENT = "<unknown>";
/// The file is the app's own default file.
pub const FOLDER_DEFAULT_FMT = "Folder: " ++ FOLDER_UNKNOWN_PARENT ++ "/{s}.";
/// The file sits in a directory the locator names.
pub const FOLDER_DIRECTORY_FMT = "Folder: {s}.";
/// The file's folder cannot be told from its handle alone (web).
pub const FOLDER_UNKNOWN_TEXT = "Folder: " ++ FOLDER_UNKNOWN_PARENT ++ ".";
/// Starts a Uri folder line.
const FOLDER_URI_PREFIX = "Folder: ";
/// "%" and its two hex digits.
const PERCENT_ESCAPE_LEN = 3;

/// The byte a leading "%XX" escape stands for; null when `text` does not start with one.
fn percentByte(text: []const u8) ?u8 {
    if (text.len < PERCENT_ESCAPE_LEN or text[0] != '%') return null;
    return std.fmt.parseInt(u8, text[1..PERCENT_ESCAPE_LEN], 16) catch |err| {
        // A "%" not followed by two hex digits is ordinary text in a Uri, so it is shown as it is.
        log.info("expected: not a percent escape, shown as it is ({s})", .{@errorName(err)});
        return null;
    };
}

/// A game that belongs to no file has no folder.
pub const FOLDER_NONE_TEXT = "There is no folder, because the game is not saved to a file.";
/// The level core rates the puzzle's givens at.
pub const DIFFICULTY_FMT = "Difficulty: {s}.";
/// How many cells the puzzle gave.
pub const GIVENS_FMT = "Givens: {d}.";
/// How many cells hold a digit, and how many do not.
pub const PROGRESS_FMT = "Progress: {d} filled, {d} empty.";
/// How many cells hold a digit that repeats in its row, column or box.
pub const CONFLICTS_FMT = "Conflicts: {d}.";
/// The game holds changes no save has covered.
pub const UNSAVED_CHANGES_TEXT = "Unsaved changes: yes.";
/// Every change is saved.
pub const NO_UNSAVED_CHANGES_TEXT = "Unsaved changes: no.";
/// Moves made (cell edits and solves), pencil-mark toggles made, and how many undone steps a Redo can replay.
pub const MOVE_FMT = "Moves: {d}; pencil marks: {d}; {d} can be redone.";
/// The play time the game holds, as the stopwatch's committed time; `{s}` is `mm:ss` or `h:mm:ss`.
pub const TIME_FMT = "Time played: {s}.";
/// The puzzle came from the generator.
pub const SOURCE_GENERATED_TEXT = "Source: generated.";
/// The puzzle came from a file, the clipboard or a paste.
pub const SOURCE_IMPORTED_TEXT = "Source: imported.";
/// A game saved before the source was recorded.
pub const SOURCE_UNKNOWN_TEXT = "Source: not known.";

/// Where the file lives, as far as its `SaveHandle` can say.
pub const Folder = union(enum) {
    /// The app's own default folder.
    default,
    /// A directory the locator names (native).
    directory: []const u8,
    /// The Uri a media store handle carries (Android), percent-encoded as the platform made it.
    uri: []const u8,
    /// A file whose folder the handle does not tell (a web locator is only a name).
    unknown,
    /// The game belongs to no file.
    none,

    /// The folder of `handle`; `none` when there is no handle. Borrows the locator.
    pub fn of(handle: ?save_handle.SaveHandle) Folder {
        const file = handle orelse return .none;
        switch (file.scheme) {
            .path => {},
            // The handle carries the file's Uri; core shows it as it is and never looks inside.
            .media_store => |uri| return .{ .uri = uri },
        }
        // A locator with a directory names it, the default file included (native); a bare name has
        // no directory to show, so the default file is the app's own folder and any other is unknown.
        if (std.fs.path.dirname(file.locator)) |dir| return .{ .directory = dir };
        return if (file.is_default) .default else .unknown;
    }
};

/// The message every front end shows for `text`: Game Info's own title, the sentences, one OK button.
/// The one place that words the dialog around the sentences.
pub fn prompt(text: []const u8) step_mod.PromptMessage {
    return step_mod.makeInfoPrompt(command.face(.game_info).label, text);
}

/// The facts of one game at one moment. Borrows the file's name and directory from the session.
pub const GameInfo = struct {
    /// The file's name; null while the game is not saved to a file.
    name: ?[]const u8,
    /// Where that file lives.
    folder: Folder,
    /// Cells the puzzle gave.
    givens: usize,
    /// How far the logic techniques get on the puzzle's givens; the level is derived from it.
    rating: logic.Rating,
    /// Cells holding a digit, givens included.
    filled: usize,
    /// Cells holding no digit.
    empty: usize,
    /// Cells holding a digit that repeats in its row, column or box.
    conflicts: usize,
    /// The game holds changes no save has covered.
    unsaved_changes: bool,
    /// Cell edits and solves made, less those undone.
    move: usize,
    /// Pencil-mark toggles made, less those undone.
    marks: usize,
    /// Undone steps a Redo can replay.
    redoable: usize,
    /// The play time as of now: what the stopwatch shows, running segment included.
    played_ms: u64,
    /// Where the puzzle came from.
    source: state_mod.GameSource,

    /// The one constructor: the facts of `engine`'s game and `session`'s file.
    pub fn of(engine: *const game_engine.GameEngine, session: *const file_session.FileSession) GameInfo {
        const brd = &engine.state.board;
        const handle = session.saveHandle();
        var filled: usize = 0;
        for (brd.cells) |c| {
            if (c.value != cell.CellValue.zero) filled += 1;
        }
        return .{
            .name = if (handle) |file| file.displayName() else null,
            .folder = Folder.of(handle),
            .givens = @popCount(brd.given_bits & board.ALL_CELLS),
            .rating = logic.rate(brd.*),
            .filled = filled,
            .empty = board.CELL_COUNT - filled,
            .conflicts = @popCount(brd.conflict_bits & board.ALL_CELLS),
            .unsaved_changes = session.isDirty(),
            .move = engine.state.history.count() - engine.state.history.markCount(),
            .marks = engine.state.history.markCount(),
            .redoable = engine.state.history.redoCount(),
            .played_ms = engine.stopwatchView().elapsed_ms,
            .source = engine.state.source,
        };
    }

    /// The facts as sentences, one per line, in the order a player reads them, written into `buf`.
    /// `MAX_TEXT_LEN` always holds them: the file name and directory are parts of one locator.
    pub fn text(self: GameInfo, buf: *[MAX_TEXT_LEN]u8) std.Io.Writer.Error![]const u8 {
        var w = std.Io.Writer.fixed(buf);
        try self.write(&w);
        return w.buffered();
    }

    /// Writes each sentence and a newline after all but the last.
    fn write(self: GameInfo, w: *std.Io.Writer) std.Io.Writer.Error!void {
        if (self.name) |name| try w.print(NAME_FMT, .{name}) else try w.writeAll(UNSAVED_TEXT);
        try w.writeByte('\n');
        try self.writeFolder(w);
        try w.writeByte('\n');
        try self.writeDifficulty(w);
        try w.writeByte('\n');
        try w.print(GIVENS_FMT ++ "\n", .{self.givens});
        try self.rating.writeSentence(w);
        try w.writeByte('\n');
        try w.print(PROGRESS_FMT ++ "\n", .{ self.filled, self.empty });
        try w.print(CONFLICTS_FMT ++ "\n", .{self.conflicts});
        try w.writeAll(if (self.unsaved_changes) UNSAVED_CHANGES_TEXT else NO_UNSAVED_CHANGES_TEXT);
        try w.writeByte('\n');
        try w.print(MOVE_FMT, .{ self.move, self.marks, self.redoable });
        try w.writeByte('\n');
        const played = stopwatch_mod.TimeText.of(self.played_ms);
        try w.print(TIME_FMT ++ "\n", .{played.slice()});
        try w.writeAll(self.sourceText());
    }

    fn sourceText(self: GameInfo) []const u8 {
        return switch (self.source) {
            .generated => SOURCE_GENERATED_TEXT,
            .imported => SOURCE_IMPORTED_TEXT,
            .unknown => SOURCE_UNKNOWN_TEXT,
        };
    }

    fn writeFolder(self: GameInfo, w: *std.Io.Writer) std.Io.Writer.Error!void {
        switch (self.folder) {
            .default => try w.print(FOLDER_DEFAULT_FMT, .{save_defaults.DEFAULT_FOLDER_NAME}),
            .directory => |dir| try w.print(FOLDER_DIRECTORY_FMT, .{dir}),
            .uri => |uri| try writeUriFolder(w, uri),
            .unknown => try w.writeAll(FOLDER_UNKNOWN_TEXT),
            .none => try w.writeAll(FOLDER_NONE_TEXT),
        }
    }

    /// The folder line for a Uri, with its percent escapes (%3A, %2F) turned back into the characters they stand for.
    fn writeUriFolder(w: *std.Io.Writer, uri: []const u8) std.Io.Writer.Error!void {
        try w.writeAll(FOLDER_URI_PREFIX);
        var at: usize = 0;
        while (at < uri.len) : (at += 1) {
            const escaped = percentByte(uri[at..]);
            try w.writeByte(escaped orelse uri[at]);
            if (escaped != null) at += PERCENT_ESCAPE_LEN - 1;
        }
        try w.writeByte('.');
    }

    fn writeDifficulty(self: GameInfo, w: *std.Io.Writer) std.Io.Writer.Error!void {
        try w.print(DIFFICULTY_FMT, .{@tagName(puzzle_gen.levelOfRating(self.rating))});
    }
};

// ────────────────────── co-located tests ──────────────────────

const config = @import("config.zig");
const SaveHandle = save_handle.SaveHandle;

fn defaultEngine() !game_engine.GameEngine {
    return game_engine.GameEngine.init(puzzle_gen.PuzzleGen.default(), config.Config.default());
}

fn expectLine(text: []const u8, index: usize, expected: []const u8) !void {
    var lines = std.mem.splitScalar(u8, text, '\n');
    var at: usize = 0;
    while (lines.next()) |line| : (at += 1) {
        if (at == index) return std.testing.expectEqualStrings(expected, line);
    }
    return error.TestFailed;
}

test "the prompt is titled by the command's label and has one OK button" {
    const shown = prompt("facts");
    try std.testing.expectEqualStrings(command.face(.game_info).label, shown.title);
    try std.testing.expectEqualStrings("facts", shown.text);
    try std.testing.expectEqual(@as(usize, 1), shown.buttons.len);
    try std.testing.expectEqual(step_mod.MessageType.information, shown.type);
}

test "the folder is worded from the handle alone" {
    try std.testing.expectEqual(Folder.none, Folder.of(null));
    try std.testing.expectEqual(Folder.default, Folder.of(SaveHandle.defaultFile("sudoku.sud")));
    try std.testing.expectEqual(Folder.unknown, Folder.of(SaveHandle.other("game.sud")));
    const media = Folder.of(SaveHandle.mediaStore("b.sud", "content://x/b"));
    try std.testing.expectEqualStrings("content://x/b", media.uri);
    const dir = Folder.of(SaveHandle.other("/home/me/games/game.sud"));
    try std.testing.expectEqualStrings("/home/me/games", dir.directory);
    // Native keeps its default file under a data directory: the directory is the folder worth showing.
    const native_default = Folder.of(SaveHandle.defaultFile("/home/me/.local/share/sudoku/sudoku.sud"));
    try std.testing.expectEqualStrings("/home/me/.local/share/sudoku", native_default.directory);
}

test "an unsaved game names no file and no folder" {
    var engine = try defaultEngine();
    var buf: [MAX_TEXT_LEN]u8 = undefined;
    var session: file_session.FileSession = .{};
    const info = GameInfo.of(&engine, &session);
    const text = try info.text(&buf);
    try expectLine(text, 0, UNSAVED_TEXT);
    try expectLine(text, 1, FOLDER_NONE_TEXT);
}

test "a saved game names its file and directory" {
    var engine = try defaultEngine();
    var buf: [MAX_TEXT_LEN]u8 = undefined;
    var session: file_session.FileSession = .{};
    session.setSaveHandle(SaveHandle.other("/tmp/games/mine.sud"));
    const text = try GameInfo.of(&engine, &session).text(&buf);
    var expected: [64]u8 = undefined;
    try expectLine(text, 0, try std.fmt.bufPrint(&expected, NAME_FMT, .{"mine.sud"}));
    try expectLine(text, 1, try std.fmt.bufPrint(&expected, FOLDER_DIRECTORY_FMT, .{"/tmp/games"}));
}

test "the counts come from the board and the sentences state them" {
    var engine = try defaultEngine();
    var buf: [MAX_TEXT_LEN]u8 = undefined;
    var session: file_session.FileSession = .{};
    const info = GameInfo.of(&engine, &session);
    try std.testing.expectEqual(info.givens, info.filled);
    try std.testing.expectEqual(board.CELL_COUNT, info.filled + info.empty);
    try std.testing.expectEqual(@as(usize, 0), info.conflicts);
    try std.testing.expectEqual(@as(usize, 0), info.move);
    const text = try info.text(&buf);
    var expected: [96]u8 = undefined;
    try expectLine(text, 3, try std.fmt.bufPrint(&expected, GIVENS_FMT, .{info.givens}));
    try expectLine(text, 5, try std.fmt.bufPrint(&expected, PROGRESS_FMT, .{ info.filled, info.empty }));
    try expectLine(text, 6, try std.fmt.bufPrint(&expected, CONFLICTS_FMT, .{info.conflicts}));
}

test "difficulty is the level core rates the givens at" {
    var engine = try defaultEngine();
    var buf: [MAX_TEXT_LEN]u8 = undefined;
    var session: file_session.FileSession = .{};
    var info = GameInfo.of(&engine, &session);
    var expected: [96]u8 = undefined;

    const default_level = puzzle_gen.levelOf(engine.state.board);
    try std.testing.expectEqual(default_level, puzzle_gen.levelOfRating(info.rating));
    const rated = try info.text(&buf);
    try expectLine(rated, 2, try std.fmt.bufPrint(&expected, DIFFICULTY_FMT, .{@tagName(default_level)}));
}

test "the rating line says what the techniques fill, or that they solve it all" {
    var engine = try defaultEngine();
    var buf: [MAX_TEXT_LEN]u8 = undefined;
    var session: file_session.FileSession = .{};
    var info = GameInfo.of(&engine, &session);
    var expected: [96]u8 = undefined;

    info.rating = .{ .empties = 50, .filled = 12 };
    const stalled = try info.text(&buf);
    try expectLine(stalled, 4, try std.fmt.bufPrint(&expected, logic.FILLED_FMT, .{12}));

    info.rating = .{ .empties = 50, .filled = 50 };
    const solved = try info.text(&buf);
    try expectLine(solved, 4, logic.SOLVED_TEXT);
}

test "unsaved changes follow the session; move and redo follow the history" {
    var engine = try defaultEngine();
    defer engine.state.history.deinit();
    var buf: [MAX_TEXT_LEN]u8 = undefined;
    var session: file_session.FileSession = .{};
    try engine.state.history.pushCell(.{ .row = 0, .col = 0, .old_value = .zero, .new_value = .one });
    try engine.state.history.pushMark(.{ .row = 0, .col = 2, .digit = .three, .old_value = .zero });
    try engine.state.history.pushCell(.{ .row = 0, .col = 1, .old_value = .zero, .new_value = .two });
    engine.state.history.pointer = 2;
    session.markDirty();

    const info = GameInfo.of(&engine, &session);
    try std.testing.expect(info.unsaved_changes);
    try std.testing.expectEqual(@as(usize, 1), info.move);
    try std.testing.expectEqual(@as(usize, 1), info.marks);
    try std.testing.expectEqual(@as(usize, 1), info.redoable);
    const text = try info.text(&buf);
    try expectLine(text, 7, UNSAVED_CHANGES_TEXT);
    var expected: [64]u8 = undefined;
    try expectLine(text, 8, try std.fmt.bufPrint(&expected, MOVE_FMT, .{ 1, 1, 1 }));
}

test "the longest locator the session keeps still fits the text" {
    var engine = try defaultEngine();
    var session: file_session.FileSession = .{};
    var locator: [file_session.MAX_NAME_LEN]u8 = undefined;
    @memset(&locator, 'a');
    locator[locator.len / 2] = '/';
    session.setSaveHandle(SaveHandle.other(&locator));
    var buf: [MAX_TEXT_LEN]u8 = undefined;
    const text = try GameInfo.of(&engine, &session).text(&buf);
    try std.testing.expect(text.len > file_session.MAX_NAME_LEN);
}

test "the source line words each game source" {
    var engine = try defaultEngine();
    var buf: [MAX_TEXT_LEN]u8 = undefined;
    var session: file_session.FileSession = .{};
    const cases = [_]struct { state_mod.GameSource, []const u8 }{
        .{ .generated, SOURCE_GENERATED_TEXT },
        .{ .imported, SOURCE_IMPORTED_TEXT },
        .{ .unknown, SOURCE_UNKNOWN_TEXT },
    };
    for (cases) |case| {
        engine.state.source = case[0];
        const text = try GameInfo.of(&engine, &session).text(&buf);
        try expectLine(text, 10, case[1]);
    }
}

test "the time line states the time the stopwatch shows now, running segment included" {
    var fake: stopwatch_mod.FakeClock = .{};
    var engine = try defaultEngine();
    engine.clock = fake.clock();
    engine.beginPlay();
    fake.ms = 5_000;
    engine.state.stopwatch.commit(fake.ms);
    fake.ms = 65_000;
    var buf: [MAX_TEXT_LEN]u8 = undefined;
    var session: file_session.FileSession = .{};
    const text = try GameInfo.of(&engine, &session).text(&buf);
    var expected: [64]u8 = undefined;
    try expectLine(text, 9, try std.fmt.bufPrint(&expected, TIME_FMT, .{"01:05"}));
}

test "a Uri folder line shows its percent escapes as the characters they stand for" {
    var engine = try defaultEngine();
    var session: file_session.FileSession = .{};
    const uri = "content://tree/primary%3ADownload%2FSudoku/100%";
    session.setSaveHandle(SaveHandle.mediaStore("a.sud", uri));
    var buf: [MAX_TEXT_LEN]u8 = undefined;
    const text = try GameInfo.of(&engine, &session).text(&buf);
    // A lone or malformed "%" stays as it is.
    try expectLine(text, 1, "Folder: content://tree/primary:Download/Sudoku/100%.");
}
