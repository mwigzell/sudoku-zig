// Test helper: a snapshot over a blank board a test sets up, since a snapshot only reads an engine.
const board_mod = @import("../../core/board/board.zig");
const config_mod = @import("../../core/config.zig");
const event = @import("../../core/event.zig");
const game_engine = @import("../../core/engine/game_engine.zig");
const puzzle_gen = @import("../../core/puzzle_gen/mod.zig");
const snapshot_mod = @import("../../core/snapshot.zig");

/// An engine whose board starts blank, and the snapshots built from it. Keep it where it was made:
/// a snapshot points into the engine, so moving the fixture leaves the snapshot dangling.
pub const Fixture = struct {
    /// The engine the snapshots read.
    engine: game_engine.GameEngine,
    /// The Config every snapshot carries.
    cfg: config_mod.Config,

    /// A fixture playing by `cfg`, over a blank board with nothing selected.
    pub fn init(cfg: config_mod.Config) !Fixture {
        var engine = try game_engine.GameEngine.init(puzzle_gen.PuzzleGen.default(), cfg);
        engine.state.board = board_mod.Board.init();
        return .{ .engine = engine, .cfg = cfg };
    }

    /// Free the engine's history.
    pub fn deinit(self: *Fixture) void {
        self.engine.deinit();
    }

    /// The board a test sets cells, marks and hilights on before taking a snapshot.
    pub fn board(self: *Fixture) *board_mod.Board {
        return &self.engine.state.board;
    }

    /// Select (row, col).
    pub fn select(self: *Fixture, row: u4, col: u4) void {
        self.engine.setSelected(.{ .row = row, .col = col });
    }

    /// The snapshot of the game as it stands, with no status line.
    pub fn snapshot(self: *const Fixture) snapshot_mod.GameSnapshot {
        return snapshot_mod.build(&self.engine, self.cfg, event.Status.none);
    }
};
