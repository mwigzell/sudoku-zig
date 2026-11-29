// Portable game state: the board plus mutation history — no deployments, no I/O.
const board_mod = @import("../board/board.zig");
const mutation_history = @import("mutation_history.zig");
const event = @import("../event.zig");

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
