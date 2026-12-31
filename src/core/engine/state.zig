// Portable game state: the board plus mutation history — no deployments, no I/O.
const board_mod = @import("../board/board.zig");
const mutation_history = @import("mutation_history.zig");
const event = @import("../event.zig");
const stopwatch_mod = @import("../stopwatch.zig");

/// Where the puzzle came from (CONTEXT.md, Game Source); saved with the game. Opening or restoring a file
/// keeps the value the file stored, so saving and reopening never changes it.
pub const GameSource = enum(u8) {
    /// A file saved before the source was recorded.
    unknown = 0,
    /// Made by the generator.
    generated = 1,
    /// Read from a file, the clipboard or a paste.
    imported = 2,
};

pub const State = struct {
    board: board_mod.Board,
    history: mutation_history.MutationHistory,
    /// Durable status message persisted with save state (status bar continuity seam).
    status: event.EventMsg = .{},
    /// History position the player pinned with Set Bookmark; null when there is none.
    /// A bookmark is never ahead of `history.pointer`: it is set at the pointer, an undo
    /// that drops the pointer below it discards it, and Redo leaves it alone.
    bookmark: ?u16 = null,
    /// The selected cell, saved with the game and restored on Restore/Open; New, Import and
    /// Paste clear it. Null when nothing is selected.
    selected: ?event.CellCoord = null,
    /// The Pencil switch, saved with the game and restored on Restore/Open; New, Import and
    /// Paste clear it.
    is_pencil: bool = false,
    /// Where the puzzle came from; set by New, Import and Paste, read back from a saved file.
    source: GameSource = .unknown,
    /// How long the game has been played; its committed time is saved with the game.
    stopwatch: stopwatch_mod.Stopwatch = .{},
    /// The Time dialog is what holds the stopwatch paused. Saved with the game, so a restore comes up behind the dialog;
    /// any other pause (the app off screen) is not saved, so a restore plays from the saved time.
    is_timer_dialog: bool = false,
    /// The fill that killed the board, set when the Solvability Warning is raised and dropped when
    /// another status replaces it. Derived from the history; never saved.
    dead_cell: ?event.CellCoord = null,
};

// Io-free codec round-trip over State (seam: save_format takes/returns State)
const save_format = @import("save_format.zig");
const puzzle_gen = @import("../puzzle_gen/mod.zig");
const std = @import("std");

test "State codec: toSaveFormat/fromSaveFormat round-trip without std.Io" {
    const gpa = std.testing.allocator;
    const brd = try board_mod.fromPuzzle(puzzle_gen.PuzzleGen.default());
    var state = State{ .board = brd, .history = mutation_history.MutationHistory.init(gpa) };
    defer state.history.deinit();

    const buf = try save_format.toSaveFormat(&state, gpa);
    defer gpa.free(buf);

    var loaded = try save_format.fromSaveFormat(gpa, buf);
    defer loaded.history.deinit();
    try std.testing.expectEqual(state.history.pointer, loaded.history.pointer);
}
