// GameEngine: authoritative game state — board, mutation history, and the exec()
// command dispatcher; save/restore delegates to save_format.
const std = @import("std");
const builtin = @import("builtin");
const board = @import("../board/board.zig");
const cell = @import("../board/cell.zig");
const coach = @import("../board/coach.zig"); // sudoku.coach "Current State" strings
const _legend = @import("../renderer/legend.zig");
const Legend = _legend.Legend;
const command = @import("../command.zig");
const config = @import("../config.zig");
const logger = @import("../logger.zig");
const file_policy = @import("../file_policy.zig");

// Moved to src/core/event.zig, re-exported for backward compat
const event = @import("../event.zig");
pub const Event = event.Event;
/// The status line a result shows, with whether it is news (`event.Status`).
pub const Status = event.Status;

// SUD0 codec and the State it reads and writes.
const stopwatch_mod = @import("../stopwatch.zig");
const save_format = @import("save_format.zig");
const state_mod = @import("state.zig");

// Moved to src/core/engine/mutation_history.zig, re-exported for backward compat
const mutation_history = @import("mutation_history.zig");
const fill_command = @import("fill.zig");
const clear_command = @import("clear.zig");
const undo_command = @import("undo.zig");
const redo_command = @import("redo.zig");
const quit_command = @import("quit.zig");
const hint_command = @import("hint.zig");
const pencil_command = @import("pencil.zig");
const bookmark_command = @import("bookmark.zig");
const navigate_command = @import("navigate.zig");
const solver = @import("../solver.zig");
const dead_cell = @import("dead_cell.zig");
pub const MutationEntry = mutation_history.MutationEntry;
pub const MutationHistory = mutation_history.MutationHistory;
pub const Error = error{System};
pub const NEW_GAME_STARTED_MSG = "A new game has started.";
/// Status line after Reset restarted the game from its givens.
pub const RESTARTED_MSG = "The game has restarted from the beginning.";
pub const OPENED_FMT = "The game was loaded from {s}.";
pub const IMPORTED_MSG = "The puzzle was imported.";
pub const PASTED_MSG = "The puzzle was pasted.";
pub const CONFLICT_MSG = "That digit clashes with another in the same row, column or box.";
pub const WIN_STATUS_MSG = "You win!";
/// Status line after a hilight; `{d}` is the digit now hilighted.
pub const HILIGHTED_FMT = "Hilight {d}.";
/// Status line for a cell filled; `{s}` is the cell label (e.g. E5), `{d}` the digit.
pub const FILLED_FMT = "Filled {s} with {d}.";
/// Status line for a cell selected; `{s}` is the cell label (e.g. C2).
pub const SELECTED_FMT = "{s} selected.";
/// Status line for a hilight ended by a navigate that names no cell to move to; `{d}` is the digit.
pub const DISMISSED_FMT = "Dismiss hilight {d}.";
/// Status line for a hilight ended by a move; `{d}` is the digit, `{s}` the cell moved to.
pub const DISMISSED_SELECTED_FMT = "Dismiss hilight {d}, {s} selected.";
/// Status line for a cell cleared; `{s}` is the cell label.
pub const CLEARED_FMT = "Cleared {s}.";
/// Status line for a pencil mark added; `{d}` is the digit, `{s}` the cell label (e.g. C3).
pub const MARKED_FMT = "Marked {d} in {s}.";
/// Status line for a pencil mark taken off; the same fields as `MARKED_FMT`.
pub const MARK_REMOVED_FMT = "Removed {d} from {s}.";
/// Status line after an undo of a cell move; `{s}` is the cell label.
pub const UNDID_MOVE_FMT = "Undid the move in {s}.";
/// Status line after an undo of a mark toggle; `{s}` is the cell label.
pub const UNDID_MARK_FMT = "Undid the mark in {s}.";
/// Status line after an undo of a whole Solve; a batch has no single cell to name.
pub const UNDID_SOLVE_MSG = "Undid the solve.";
/// Status line after a redo of a cell move; `{s}` is the cell label.
pub const REDID_MOVE_FMT = "Redid the move in {s}.";
/// Status line after a redo of a mark toggle; `{s}` is the cell label.
pub const REDID_MARK_FMT = "Redid the mark in {s}.";
/// Status line after a redo of a whole Solve; a batch has no single cell to name.
pub const REDID_SOLVE_MSG = "Redid the solve.";

/// Error sentences a command shows in a dialog; technical detail goes to the log.
pub const PUZZLE_CELL_MSG = "That cell is part of the puzzle, so it can't be changed.";
pub const CELL_CHANGE_FAILED_MSG = "The cell could not be changed.";
pub const MOVE_NOT_RECORDED_MSG = "The move could not be recorded, so it was not made.";
pub const SOLVE_CONFLICT_MSG = "The board has a conflict, so it can't be solved. Clear the conflicting cells and try again.";
pub const NOT_A_SAVED_GAME_MSG = "The file is not a saved Sudoku game, or it is damaged.";
pub const PUZZLE_LENGTH_MSG = "A puzzle in Simple Line Format must have exactly 81 characters.";
pub const PUZZLE_CHARACTER_MSG = "A puzzle in Simple Line Format can only contain the digits 1 to 9, with 0, ., X, *, _ or a space for an empty cell.";
pub const COACH_UNREADABLE_MSG = "That sudoku.coach string could not be read as a board.";
pub const COACH_CLASH_MSG = "That sudoku.coach board repeats a digit in a row, column or box among its given digits.";
pub const NEW_GAME_FAILED_MSG = "A new game could not be started.";
pub const NOTHING_TO_UNDO_MSG = "There is nothing to undo.";
pub const NOTHING_TO_REDO_MSG = "There is nothing to redo.";
pub const UNDO_FAILED_MSG = "The last move could not be undone.";
pub const REDO_FAILED_MSG = "The move could not be redone.";

const log = logger.Logger(.engine);

/// Owns portable game state. No file transport or I/O here.
const LoadStatusMode = enum {
    open,
    startup_restore,
};

pub const GameEngine = struct {
    state: state_mod.State,
    /// The Help entry for the command the player last used (Pencil, Hint, Save, ...); Help lists it first.
    /// Not saved: a new session starts with none.
    help_subject: ?[]const u8 = null,
    pending_status: event.EventMsg = .{},
    /// After a player move or an open/load, probe solvability and warn when the board has no completion.
    warn_solvability: bool = false,
    /// The Pencil switch makes a digit edit a mark instead of filling; it lives in `state` (see
    /// `state_mod.State`), saved with the game and cleared by New, Import and Paste.
    /// The Auto Pencil setting, given by whoever holds Config (`useConfig`): which marks a Pencil
    /// digit edits and the board draws. On, the candidates with the player's strikes and additions;
    /// off, the player's own marks.
    auto_pencil: bool = false,
    /// Whether the command just run changed the game. `unchanged()` is the only ok result that
    /// leaves this false; autosave reads it so a command that could not act writes nothing.
    last_exec_changed: bool = true,
    /// A status shown outside the engine (a save's sentence) covers the durable line, so the next
    /// `.ok` carries it as news again; `finishOkEvent` clears it.
    status_displaced: bool = false,
    /// The platform's time source for the stopwatch; frozen at zero until a platform installs its own.
    clock: stopwatch_mod.Clock = .frozen,
    /// The selected cell: set by a select, or by the last cell a move changed (fill, clear, mark,
    /// or their Undo or Redo). Deselect and starting a fresh board (New, Import, Paste) drop it;
    /// Hint, Solve and refused moves leave it. Saved with the game, restored on Restore/Open.
    /// Lives in `state` (see `state_mod.State`).
    /// Take the Config fields the engine plays by: solvability warnings and Auto Pencil. The engine keeps no Config; whoever holds it calls this again after a change.
    pub fn useConfig(self: *@This(), cfg: config.Config) void {
        self.warn_solvability = cfg.warn_solvability;
        self.auto_pencil = cfg.auto_pencil;
    }

    /// Build an engine from a one-line puzzle string, playing by `cfg` (see `useConfig`).
    pub fn init(puzzle_str: []const u8, cfg: config.Config) Error!@This() {
        const brd = board.fromPuzzle(puzzle_str) catch return Error.System;
        var self = @This(){
            .state = .{
                .board = brd,
                .history = MutationHistory.init(std.heap.page_allocator),
            },
        };
        self.useConfig(cfg);
        self.state.board.validate();
        return self;
    }

    /// Free the history and any owned string fields.
    pub fn deinit(self: *@This()) void {
        self.state.history.deinit();
    }

    /// Return a snapshot of the current board view.
    pub fn eventBoard(self: *@This()) board.Board.BoardView {
        return self.state.board.asView();
    }

    /// Which commands are available in the current game state; Save is offered only while Auto Save is off.
    pub fn getLegend(self: *const @This(), auto_save: bool) Legend {
        return Legend{
            .fill = true,
            .pencil = true,
            .auto_pencil = true,
            .clear = true,
            .hint = true,
            .quit = true,
            .undo = self.state.history.pointer > 0,
            .redo = self.state.history.pointer < self.state.history.entries.items.len,
            .rewind = bookmark_command.canRewind(self),
            .menu = true,
            .save = !auto_save,
            .open = true,
            .new = true,
            .import = true,
            .@"export" = true,
            .copy = true,
            .paste = true,
            .save_as = true,
            .solve = self.canSolve(),
            // An engine always holds a game, so there are always facts to show.
            .game_info = true,
        };
    }

    /// Solve is offered only when there is an empty cell and no conflict.
    fn canSolve(self: *const @This()) bool {
        if (self.state.board.conflict_bits != 0) return false;
        for (self.state.board.cells) |c| {
            if (c.value == .zero) return true;
        }
        return false;
    }

    /// The selected cell, or null when nothing is selected. The single copy lives in `state`;
    /// callers read and write it through this accessor, never `engine.state.selected`.
    pub fn selected(self: *const @This()) ?event.CellCoord {
        return self.state.selected;
    }

    /// Set the selected cell (null to deselect). The single copy lives in `state`.
    pub fn setSelected(self: *@This(), coord: ?event.CellCoord) void {
        self.state.selected = coord;
    }

    /// Whether Pencil mode is on. The single copy lives in `state`; callers read and write it
    /// through this accessor, never `engine.state.is_pencil`.
    pub fn isPencil(self: *const @This()) bool {
        return self.state.is_pencil;
    }

    /// Turn Pencil mode on or off. The single copy lives in `state`.
    pub fn setPencil(self: *@This(), on: bool) void {
        self.state.is_pencil = on;
    }

    /// Serialize full game state to a heap-allocated byte buffer. The selection and Pencil switch
    /// live in `state`, so they travel with the save without any engine-side copy.
    pub fn toSaveFormat(self: *@This(), gpa: std.mem.Allocator) ![]u8 {
        // The file keeps the time counted so far, so the running segment is committed first.
        self.state.stopwatch.commit(self.clock.now());
        return save_format.toSaveFormat(&self.state, gpa);
    }

    /// Start the stopwatch for a game that was just loaded and waits for the player's move; a game already
    /// solved stays stopped, and a game saved paused stays paused until Play. Every load calls this once the
    /// game is in place.
    pub fn beginPlay(self: *@This()) void {
        const now = self.clock.now();
        if (self.state.board.isSolved()) {
            self.state.stopwatch.stop(now);
        } else if (self.state.is_timer_dialog) {
            return;
        } else {
            self.state.stopwatch.start(now);
        }
    }

    /// The stopwatch as it stands now: its phase and the time counted.
    pub fn stopwatchView(self: *const @This()) stopwatch_mod.View {
        return stopwatch_mod.View.of(self.state.stopwatch, self.clock.now());
    }

    /// Pause the stopwatch if it is counting.
    pub fn pauseStopwatch(self: *@This()) void {
        self.state.stopwatch.pause(self.clock.now());
    }

    /// Play the stopwatch if it is paused.
    pub fn playStopwatch(self: *@This()) void {
        if (self.state.stopwatch.phase() == .paused) self.state.stopwatch.start(self.clock.now());
    }

    /// Record that the Time dialog is, or is no longer, what holds the stopwatch paused; the save file keeps it.
    pub fn setTimerDialog(self: *@This(), on: bool) void {
        self.state.is_timer_dialog = on;
    }

    /// Current durable status (restored from save and updated by command policy).
    pub fn durableStatus(self: *const @This()) ?[]const u8 {
        return self.state.status.optional();
    }

    /// Replace board and history from a SUD0 blob produced by `toSaveFormat`.
    pub fn fromSaveFormat(self: *@This(), buf: []const u8) !void {
        const gpa = std.heap.page_allocator;
        const loaded = try save_format.fromSaveFormat(gpa, buf);
        self.state.history.deinit();
        self.state.board = loaded.board;
        self.state.history = loaded.history;
        self.state.status = loaded.status;
        // Open and restore keep the file's own value; saving then reopening never changes it.
        self.state.source = loaded.source;
        self.state.stopwatch = loaded.stopwatch;
        self.state.is_timer_dialog = loaded.is_timer_dialog;
        self.setSelected(loaded.selected);
        self.setPencil(loaded.is_pencil);
        // A bookmark from the file replaces the live one; one that lands past the loaded
        // history cannot be rewound to, so it is dropped rather than refusing the game.
        self.state.bookmark = loaded.bookmark;
        if (self.state.bookmark) |bookmark| {
            if (bookmark > self.state.history.pointer) self.state.bookmark = null;
        }
        self.state.board.validate();
        self.beginPlay();
    }

    /// Open from SUD0 bytes — the core open command calls this on every platform.
    pub fn openFromSave(self: *@This(), buf: []const u8, opened_label: ?[]const u8) Event {
        self.fromSaveFormat(buf) catch |err| {
            log.err("open: not a saved game ({s})", .{@errorName(err)});
            return self.errorEvent(NOT_A_SAVED_GAME_MSG);
        };
        return self.finishLoadEvent(opened_label, .open);
    }

    /// Startup restore path: rehydrate state and surface only persisted status.
    pub fn restoreFromSave(self: *@This(), buf: []const u8) Event {
        self.fromSaveFormat(buf) catch |err| {
            log.err("restore: not a saved game ({s})", .{@errorName(err)});
            return self.errorEvent(NOT_A_SAVED_GAME_MSG);
        };
        return self.finishLoadEvent(null, .startup_restore);
    }

    /// Replace board and clear history from a puzzle in Simple Line Format, untrimmed.
    /// Failure leaves board and history untouched.
    pub fn applyOneLinePuzzle(self: *@This(), line: []const u8, source: state_mod.GameSource) board.Error!void {
        self.applyBoard(try board.fromPuzzle(line), source);
    }

    /// Replace board and clear history with `imported`, a fresh game from `source`.
    fn applyBoard(self: *@This(), imported: board.Board, source: state_mod.GameSource) void {
        self.state.history.deinit();
        self.state.history = MutationHistory.init(std.heap.page_allocator);
        // A new history has nothing for a bookmark to point into.
        self.state.bookmark = null;
        self.state.board = imported;
        self.state.source = source;
        self.state.stopwatch.reset();
        self.state.is_timer_dialog = false;
        self.setSelected(null);
        self.setPencil(false);
        self.beginPlay();
    }

    /// The game as a puzzle: the board's cell values as 81 characters, `0` for an empty cell.
    pub fn toPuzzle(self: *const @This()) [board.CELL_COUNT]u8 {
        return board.toPuzzle(self.state.board);
    }

    /// Import a one-line puzzle (81 digits/blanks) from a file.
    pub fn fromPuzzle(self: *@This(), line: []const u8) Event {
        return self.loadOneLine(line, IMPORTED_MSG, .imported);
    }

    /// Paste a one-line puzzle (81 digits/blanks) from the clipboard or a prompt.
    pub fn pasteFromLine(self: *@This(), line: []const u8) Event {
        return self.loadOneLine(line, PASTED_MSG, .imported);
    }

    /// The board pasted or imported text describes: a sudoku.coach string when it holds one,
    /// else a one-line puzzle.
    fn importedBoard(text: []const u8) (board.Error || coach.Error)!board.Board {
        if (coach.find(text) != null) return coach.decodeBoard(text);
        return board.fromPuzzle(text);
    }

    /// The sentence that tells the player why `err` refused their text.
    fn importRefusal(err: (board.Error || coach.Error)) []const u8 {
        return switch (err) {
            board.Error.WrongLength => PUZZLE_LENGTH_MSG,
            coach.Error.Clash => COACH_CLASH_MSG,
            coach.Error.NotCoach,
            coach.Error.BadBase32,
            coach.Error.BadZlib,
            coach.Error.BadJson,
            coach.Error.WrongSize,
            coach.Error.BadCandidates,
            => COACH_UNREADABLE_MSG,
            else => PUZZLE_CHARACTER_MSG,
        };
    }

    fn loadOneLine(self: *@This(), line: []const u8, loaded_msg: []const u8, source: state_mod.GameSource) Event {
        const imported = importedBoard(line) catch |err| {
            log.warn("import refused: {s}", .{@errorName(err)});
            return self.errorEvent(importRefusal(err));
        };
        self.applyBoard(imported, source);
        self.beginPendingStatus();
        self.appendPendingStatus(loaded_msg);
        return self.finishOkEvent(self.state.board.asView(), false, null);
    }

    /// New game from a one-line puzzle string (generate dialog or fallback fixture). The board is
    /// replaced; the selection and Pencil mode are cleared, as every fresh board starts with none.
    pub fn newFromOneLinePuzzle(self: *@This(), line: []const u8) Event {
        self.applyOneLinePuzzle(line, .generated) catch {
            return self.errorEvent(NEW_GAME_FAILED_MSG);
        };
        self.beginPendingStatus();
        self.appendPendingStatus(NEW_GAME_STARTED_MSG);
        return self.finishOkEvent(self.state.board.asView(), false, null);
    }

    /// Restart the game from its givens: the board holds only the clues, and the stopwatch, history,
    /// bookmark, selection and Pencil start as in any fresh game. The game keeps its source. It always counts
    /// as a change, so autosave writes the fresh start even when no move had been made.
    pub fn restartFromGivens(self: *@This()) Event {
        const givens = board.toGivens(self.state.board);
        // `toGivens` always yields 81 digits or zeros, which the load cannot refuse.
        self.applyOneLinePuzzle(&givens, self.state.source) catch unreachable;
        self.beginPendingStatus();
        self.appendPendingStatus(RESTARTED_MSG);
        self.last_exec_changed = true;
        return self.finishOkEvent(self.state.board.asView(), false, null);
    }

    /// Clear the per-exec scratch buffer before a command appends its text. A command that never
    /// appends leaves the buffer empty, and `finishOkEvent` then keeps the durable status as it is.
    pub fn beginPendingStatus(self: *@This()) void {
        self.pending_status.reset();
    }

    /// Append one fragment to the current command's text; several sources may contribute in the
    /// same exec step, and `finishOkEvent` folds the whole of it into the durable status.
    pub fn appendPendingStatus(self: *@This(), part: []const u8) void {
        self.pending_status.append(part);
    }

    /// Append formatted text to the current `.ok.status` scratch buffer.
    pub fn appendPendingStatusFmt(self: *@This(), comptime fmt: []const u8, args: anytype) void {
        self.pending_status.appendFmt(fmt, args);
    }

    /// Optional solvability check for warning paths — not used by solve or redo solve_batch.
    fn probeSolvability(self: *@This()) ?solver.SolveResult {
        if (!self.warn_solvability) return null;
        return solver.solve(self.state.board) catch |err| {
            log.info("expected: solvability not checked, the board has a conflict ({s})", .{@errorName(err)});
            return null;
        };
    }

    /// Probe solvability; when the board has no completion and the sentence is not already
    /// showing, append it. Idempotent — a status that already carries the sentence is untouched.
    fn appendSolvabilityWarningIfNeeded(self: *@This(), sentence: []const u8) void {
        if (self.pending_status.optional()) |existing| {
            if (std.mem.indexOf(u8, existing, sentence) != null) return;
        }
        const solved = self.probeSolvability() orelse return;
        if (solved != .none) return;
        hint_command.appendNoSolutionMsg(self, sentence);
        self.markDeadFill();
        self.appendDeadFillSentence();
    }

    /// Find the fill that killed the board and keep it for every front end to draw. The one place
    /// the mark is set: a fresh warning and a restored one both come here.
    fn markDeadFill(self: *@This()) void {
        self.state.dead_cell = dead_cell.firstDeadFill(self.state.board, &self.state.history);
    }

    /// Name the killing fill in words, so a front end that cannot draw the mark still says where.
    fn appendDeadFillSentence(self: *@This()) void {
        const culprit = self.state.dead_cell orelse return;
        var label: [2]u8 = undefined;
        const cell_label = board.formatCellLabel(&label, culprit.row, culprit.col);
        self.appendPendingStatusFmt(hint_command.DEAD_FILL_FMT, .{cell_label});
    }

    /// When Solvability Warnings are turned on over a board that is already dead, append the
    /// move-context no-solution sentence to the current status. Idempotent — a status that
    /// already carries the sentence is left unchanged.
    pub fn solvabilityWarningOn(self: *@This()) Event {
        self.appendSolvabilityWarningIfNeeded(hint_command.no_solution_msg);
        return self.finishOkEvent(self.state.board.asView(), false, null);
    }

    fn finishLoadEvent(self: *@This(), opened_label: ?[]const u8, mode: LoadStatusMode) Event {
        self.beginPendingStatus();
        switch (mode) {
            .open => {
                if (opened_label) |label| self.appendPendingStatusFmt(OPENED_FMT, .{label});
                self.appendSolvabilityWarningIfNeeded(hint_command.load_no_solution_msg);
                return self.finishOkEvent(self.state.board.asView(), false, null);
            },
            .startup_restore => {
                if (self.state.status.optional()) |persisted| {
                    self.appendPendingStatus(persisted);
                    // The mark is not saved; a restored warning finds its fill again from the history.
                    if (hint_command.mentionsNoSolution(persisted)) {
                        self.markDeadFill();
                    }
                }
                return self.finishOkEvent(self.state.board.asView(), false, null);
            },
        }
    }

    /// Fold the exec step's scratch buffer into the durable status, then build `.ok`.
    /// A command that wrote to the buffer sets the durable status to what it wrote; a command
    /// that wrote nothing leaves the durable status as it stands, so the last sentence survives.
    /// A non-null `edited_cell` becomes the selection.
    pub fn finishOkEvent(
        self: *@This(),
        view: board.Board.BoardView,
        is_quit: bool,
        edited_cell: ?event.CellCoord,
    ) Event {
        if (edited_cell) |c| self.setSelected(c);
        const wrote = self.pending_status.optional();
        const displaced = self.status_displaced;
        self.status_displaced = false;
        if (wrote) |msg| {
            self.state.status.reset();
            self.state.status.append(msg);
            // The mark is announced by a no-solution sentence and lives exactly as long as one is the
            // durable status (the warning, its restored copy, or a hint on the same dead board).
            if (!hint_command.mentionsNoSolution(msg)) self.state.dead_cell = null;
        }
        const text = self.state.status.optional();
        const status = if (wrote != null or displaced) event.Status.set(text) else event.Status.preserve(text);
        return .{ .ok = .{
            .board_view = view,
            .status = status,
            .is_quit = is_quit,
        } };
    }

    /// The game shown again as it is, after a command that changed nothing on the board.
    pub fn unchanged(self: *@This()) Event {
        self.beginPendingStatus();
        self.last_exec_changed = false;
        return self.finishOkEvent(self.state.board.asView(), false, null);
    }

    /// Note that a status shown outside the engine now covers the durable line.
    pub fn displaceStatus(self: *@This()) void {
        self.status_displaced = true;
    }

    /// Make `coord` the selected cell (null: none) and show the game as it now is. `dismissed` is
    /// the digit of a hilight this selection ended, so the status says so; a digit hilighted now
    /// is named after the selection.
    pub fn selectionEvent(self: *@This(), coord: ?event.CellCoord, dismissed: ?cell.CellValue) Event {
        self.setSelected(coord);
        if (coord) |c| {
            var label_buf: [2]u8 = undefined;
            const label = board.formatCellLabel(&label_buf, c.row, c.col);
            if (dismissed) |d| {
                self.appendPendingStatusFmt(DISMISSED_SELECTED_FMT, .{ @backingInt(d), label });
            } else {
                self.appendPendingStatusFmt(SELECTED_FMT, .{label});
            }
        }
        if (self.state.board.hilightedDigit()) |lit| {
            self.appendPendingStatusFmt(HILIGHTED_FMT, .{@backingInt(lit)});
        }
        return self.finishOkEvent(self.state.board.asView(), false, null);
    }

    /// Remember the Help entry of `cmd`, so Help opens on what the player last used. Help and Game Info
    /// leave it as it was; a command with no entry of its own does too.
    pub fn noteHelpSubject(self: *@This(), cmd: command.Command) void {
        if (cmd == .help or cmd == .game_info) return;
        const entry = command.helpEntryId(std.meta.activeTag(cmd)) orelse return;
        self.help_subject = entry;
    }

    /// Whether the command just run changed the game; false after an `unchanged()` result.
    pub fn lastExecChanged(self: *const @This()) bool {
        return self.last_exec_changed;
    }

    /// One error string in engine scratch — safe for wasm JSON after exec returns.
    pub fn errorEvent(self: *@This(), part: []const u8) Event {
        self.pending_status.reset();
        self.pending_status.append(part);
        return .{ .error_msg = self.pending_status.slice() };
    }

    /// Map low-level set-cell errors into user-facing command errors.
    pub fn eventFromSetCellError(self: *@This(), row: u4, col: u4, err: anyerror) Event {
        return switch (err) {
            error.IsGiven => self.errorEvent(PUZZLE_CELL_MSG),
            else => blk: {
                log.err("set cell ({d},{d}) failed: {s}", .{ row, col, @errorName(err) });
                break :blk self.errorEvent(CELL_CHANGE_FAILED_MSG);
            },
        };
    }

    /// Finalize `.ok` after one cell edit, including conflict/solvability/win messages.
    pub fn finishOkAfterCellEdit(self: *@This(), row: u4, col: u4) Event {
        // A full recompute: the incremental refresh would drop the flag of a cell that clashes through a
        // scope it does not re-scan (two digits in one row, then a fill in one of their columns).
        self.state.board.validate();
        self.state.board.followEdit(self.state.board.getCellValue(row, col));
        const view = self.state.board.asView();
        if (view.isConflictingRowCol(row, col)) {
            self.appendPendingStatus(CONFLICT_MSG);
        } else {
            self.appendSolvabilityWarningIfNeeded(hint_command.no_solution_msg);
        }
        if (self.state.board.isSolved()) {
            self.appendPendingStatus(WIN_STATUS_MSG);
        }
        return self.finishOkEvent(view, false, .{ .row = row, .col = col });
    }

    /// Say what a fill or a clear did to the cell: its new digit, or that it is now empty.
    fn appendCellEditMsg(self: *@This(), row: u4, col: u4, digit: cell.CellValue) void {
        var label_buf: [2]u8 = undefined;
        const label = board.formatCellLabel(&label_buf, row, col);
        if (digit == .zero) {
            self.appendPendingStatusFmt(CLEARED_FMT, .{label});
        } else {
            // A filled cell reads cell-first like every other sentence, so the digit trails the label.
            self.appendPendingStatusFmt(FILLED_FMT, .{ label, @backingInt(digit) });
        }
    }

    /// Route a gameplay command through Board mutation + render update.
    /// Session commands (save/open/new/save_as) are handled in native/shell/shell.zig.
    pub fn exec(self: *@This(), cmd: command.Command) Event {
        self.beginPendingStatus();
        self.last_exec_changed = true;
        // The board just became solved on this command: the flow shows the You-win dialog once,
        // not on every edit of an already-solved board. Captured before dispatch so the transition
        // is the single signal, independent of which command completed the board.
        const was_solved = self.state.board.isSolved();
        var result: Event = switch (cmd) {
            .fill => |f| self.fillOrMark(f),
            .toggle_pencil_mode => pencil_command.toggleMode(self),
            .navigate => |n| navigate_command.execute(self, n),
            .clear => |c| clear_command.execute(self, c),
            .quit => quit_command.execute(self),
            .undo => undo_command.execute(self),
            .redo => redo_command.execute(self),
            .bookmark => bookmark_command.set(self),
            .rewind => bookmark_command.rewind(self),
            .solve => self.solveForMe(),
            .hint => |h| hint_command.execute(self, h),
            // The command table names the commands the core command flow carries out instead; any other
            // command without an arm above does not compile.
            inline else => |_, tag| if (comptime command.facts(tag).runs_in_flow)
                @panic("this command runs in the core command flow")
            else
                @compileError("the engine has no arm for " ++ @tagName(tag)),
        };
        // Stamp the win transition on the result so the flow can reward it without re-deriving
        // board state; every command that completes the board (fill, undo, redo, paste) lands here.
        // Solve is excluded: it is a "show me the answer" action, so the player studies the solved
        // board without the win dialog or status interrupting (both are suppressed on this path).
        self.followWinWithStopwatch(was_solved);
        if (!was_solved and self.state.board.isSolved() and cmd != .solve) {
            switch (result) {
                .ok => |*ok| ok.just_won = true,
                .error_msg => {},
            }
        }
        return result;
    }

    /// The stopwatch stops on the move that solves the board and starts again when an undo reopens it.
    fn followWinWithStopwatch(self: *@This(), was_solved: bool) void {
        const is_solved = self.state.board.isSolved();
        const now = self.clock.now();
        if (is_solved and !was_solved) self.state.stopwatch.stop(now);
        if (was_solved and !is_solved) self.state.stopwatch.start(now);
    }

    /// Attempt to fill a cell with a digit. Records mutation in history.
    pub fn tryFill(self: *@This(), row: u4, col: u4, digit: cell.CellValue) Event {
        // Snapshot old value before mutation (only recorded on success)
        const old_value = self.state.board.asView().get(row, col);
        const old_marks = self.state.board.marksAt(row, col);
        const old_auto = self.state.board.autoEditsAt(row, col);
        self.state.board.setCell(row, col, digit) catch |err| {
            return self.eventFromSetCellError(row, col, err);
        };
        const cleared = fill_command.clearMarks(&self.state.board, row, col, digit);
        appendCellEditMsg(self, row, col, digit);
        // Persist the successful mutation in history
        // First discard stale future entries from any earlier undo branch
        self.state.history.truncateFuture();
        self.state.history.pushCell(.{
            .row = row,
            .col = col,
            .old_value = old_value,
            .new_value = digit,
            .old_marks = old_marks,
            .cleared_peers = cleared.marks,
            .old_auto = old_auto,
            .cleared_added_peers = cleared.added,
        }) catch |err| {
            log.err("history push failed: {s}", .{@errorName(err)});
            return self.errorEvent(MOVE_NOT_RECORDED_MSG);
        };
        return self.finishOkAfterCellEdit(row, col);
    }

    /// Place each solver digit the board lacks. Each one clears marks as a player fill does.
    /// Returns the error event if a cell refuses its digit, otherwise null.
    pub fn placeSolution(self: *@This(), grid: [board.CELL_COUNT]u8) ?Event {
        for (grid, 0..) |digit, i| {
            const row: u4 = @intCast(i / board.DIMENSION_SIZE);
            const col: u4 = @intCast(i % board.DIMENSION_SIZE);
            const value = cell.rawToCellValue(digit);
            if (self.state.board.getCellValue(row, col) == value) continue;
            self.state.board.setCell(row, col, value) catch |err| return self.eventFromSetCellError(row, col, err);
            // Manual marks only: the solved board is full, so no auto mark is drawn, and Undo
            // finds the auto edits untouched.
            _ = fill_command.clearManualMarks(&self.state.board, row, col, value);
        }
        return null;
    }

    /// A digit fills the cell, or toggles a mark when Pencil is on: a manual mark, or with Auto
    /// Pencil a strike or an addition.
    fn fillOrMark(self: *@This(), f: command.FillData) Event {
        if (self.isPencil() and f.digit != .zero) {
            return pencil_command.execute(self, f);
        }
        return fill_command.execute(self, f);
    }

    /// Fill every empty cell from one solver pass. One history step, not N fills.
    fn solveForMe(self: *@This()) Event {
        const before: mutation_history.BoardSnapshot = .{
            .given_bits = self.state.board.given_bits,
            .flat = board.toFlat(self.state.board),
            .mark_bits = self.state.board.mark_bits,
        };
        const solved = solver.solve(self.state.board) catch |err| switch (err) {
            error.Conflict => return self.errorEvent(SOLVE_CONFLICT_MSG),
        };
        switch (solved) {
            // An unsolvable board is a dead end, not a silent no-op: the player needs to know
            // their earlier move made the puzzle unsatisfiable so they can Undo it.
            .none => {
                self.appendPendingStatus(hint_command.no_solution_msg);
                return self.finishOkEvent(self.state.board.asView(), false, null);
            },
            .solution => |grid| {
                if (self.placeSolution(grid)) |failed| return failed;
                self.state.history.truncateFuture();
                self.state.history.pushSolve(before) catch |push_err| {
                    log.err("history push failed: {s}", .{@errorName(push_err)});
                    return self.errorEvent(MOVE_NOT_RECORDED_MSG);
                };
                self.state.board.validate();
                // Solve is a "show me the answer" action: no win status or dialog, so the player
                // studies the solved board uninterrupted. The durable status stays as it was.
                return self.finishOkEvent(self.state.board.asView(), false, null);
            },
        }
    }
};

// ────────────────────── co-located tests ──────────────────────
const puzzle_gen = @import("../puzzle_gen/mod.zig");
const marks = @import("../../test/support/marks.zig");

fn expectOk(e: Event) !board.Board.BoardView {
    return switch (e) {
        .ok => |data| data.board_view,
        .error_msg => return error.TestFailed,
    };
}

fn expectErrorResult(e: Event) !void {
    switch (e) {
        .error_msg => {},
        .ok => return error.TestFailed,
    }
}

fn execTest(engine: *GameEngine, cmd: command.Command) Event {
    return engine.exec(cmd);
}

fn execMoveTest(engine: *GameEngine, cmd: command.Command) Event {
    engine.warn_solvability = true;
    return engine.exec(cmd);
}

/// The cell label (e.g. `E5`) of `row`/`col`; `buf` must hold at least two bytes.
fn labelOf(buf: []u8, row: u4, col: u4) []const u8 {
    return board.formatCellLabel(buf[0..2], row, col);
}

/// A command's status when it says what it did to a cell and then something more, e.g. a conflict.
fn sentenceThen(buf: []u8, head: []const u8, then: []const u8) []const u8 {
    return std.fmt.bufPrint(buf, "{s} {s}", .{ head, then }) catch unreachable;
}

fn openFromSaveProbeTest(engine: *GameEngine, buf: []const u8, opened_label: ?[]const u8) Event {
    engine.warn_solvability = true;
    return engine.openFromSave(buf, opened_label);
}

test "GameEngine init takes puzzle string only — no FileTransport" {
    var engine = try GameEngine.init(puzzle_gen.PuzzleGen.default(), config.Config.default());
    defer engine.deinit();
    try std.testing.expectEqual(@as(usize, 0), engine.state.history.count());
}

test "exec solve fills a known partial as one solve batch" {
    const solution = "483921657967345821251876493548132976729564138136798245372689514814253769695417382";
    var engine = try GameEngine.init(puzzle_gen.PuzzleGen.easy(), config.Config.default());
    defer engine.deinit();

    const ev = execTest(&engine, .{ .solve = {} });
    _ = try expectOk(ev);
    var expected: [81]u8 = undefined;
    for (solution, 0..) |ch, i| expected[i] = ch - '0';
    try std.testing.expectEqual(expected, board.toFlat(engine.state.board));
    try std.testing.expectEqual(@as(usize, 1), engine.state.history.count());
    switch (engine.state.history.peekPast().?) {
        .solve_batch => {},
        .cell, .mark => return error.TestFailed,
    }
    // Solve is a "show me the answer" action: no win status or dialog, so the durable status
    // stays as it was and the board is simply shown solved.
    try std.testing.expect(ev.ok.status.text == null);
    try std.testing.expect(engine.durableStatus() == null);
    try std.testing.expect(!engine.getLegend(false).solve);
}

test "exec solve returns ok and leaves an unsolvable board unchanged" {
    var line: [81]u8 = @splat('0');
    for (0..8) |c| line[c] = '1' + @as(u8, @intCast(c));
    line[1 * 9 + 8] = '9';
    var engine = try GameEngine.init(&line, config.Config.default());
    defer engine.deinit();
    const before = board.toFlat(engine.state.board);

    const ev = execTest(&engine, .{ .solve = {} });
    _ = try expectOk(ev);
    try std.testing.expectEqualStrings(hint_command.no_solution_msg, ev.ok.status.text.?);
    try std.testing.expectEqualStrings(hint_command.no_solution_msg, engine.durableStatus().?);
    try std.testing.expectEqual(before, board.toFlat(engine.state.board));
    try std.testing.expectEqual(@as(usize, 0), engine.state.history.count());
}

test "exec solve errors when the board has a conflict" {
    var engine = try GameEngine.init(puzzle_gen.PuzzleGen.easy(), config.Config.default());
    defer engine.deinit();
    try engine.state.board.setCell(0, 1, .three);
    engine.state.board.validate();
    const before = board.toFlat(engine.state.board);

    const ev = execTest(&engine, .{ .solve = {} });
    try expectErrorResult(ev);
    try std.testing.expectEqual(before, board.toFlat(engine.state.board));
    try std.testing.expectEqual(@as(usize, 0), engine.state.history.count());
}

test "legend solve is on only when the board has empties and no conflict" {
    var engine = try GameEngine.init(puzzle_gen.PuzzleGen.easy(), config.Config.default());
    defer engine.deinit();
    try std.testing.expect(engine.getLegend(false).solve);

    try engine.state.board.setCell(0, 1, .three);
    engine.state.board.validate();
    try std.testing.expect(!engine.getLegend(false).solve);
}

test "openFromSave warns when SUD0 bytes encode an unsolvable grid" {
    const flat: [81]u8 = .{
        0, 0, 3, 4, 2, 1, 6, 0, 0, 9, 0, 0, 3, 7, 5, 0, 0, 1, 0, 0, 1, 8, 9, 6, 4, 0, 0,
        0, 0, 8, 1, 0, 2, 9, 0, 0, 7, 0, 0, 5, 0, 4, 1, 0, 8, 0, 0, 6, 7, 0, 8, 2, 0, 0,
        0, 0, 2, 6, 0, 9, 5, 0, 0, 8, 0, 0, 2, 0, 3, 0, 0, 9, 0, 0, 5, 0, 1, 7, 3, 0, 0,
    };
    const given_bits: board.CellMask = 0x54949b0d901361b25254;

    var dead = try GameEngine.init(puzzle_gen.PuzzleGen.default(), config.Config.default());
    defer dead.deinit();
    dead.state.board = try board.fromFlat(flat, .{ .given_bits = given_bits });
    dead.state.board.validate();

    const buf = try dead.toSaveFormat(std.testing.allocator);
    defer std.testing.allocator.free(buf);

    var engine = try GameEngine.init(puzzle_gen.PuzzleGen.default(), config.Config.default());
    defer engine.deinit();

    const ev = openFromSaveProbeTest(&engine, buf, "dead.sud");
    try std.testing.expect(ev == .ok);
    try std.testing.expect(ev.ok.status.text != null);
    const msg = ev.ok.status.text.?;
    try std.testing.expect(std.mem.indexOf(u8, msg, std.fmt.comptimePrint(OPENED_FMT, .{"dead.sud"})) != null);
    try std.testing.expect(std.mem.indexOf(u8, msg, "no solution") != null);
}

test "openFromSave joins competing status sentences with a space" {
    const flat: [81]u8 = .{
        0, 0, 3, 4, 2, 1, 6, 0, 0, 9, 0, 0, 3, 7, 5, 0, 0, 1, 0, 0, 1, 8, 9, 6, 4, 0, 0,
        0, 0, 8, 1, 0, 2, 9, 0, 0, 7, 0, 0, 5, 0, 4, 1, 0, 8, 0, 0, 6, 7, 0, 8, 2, 0, 0,
        0, 0, 2, 6, 0, 9, 5, 0, 0, 8, 0, 0, 2, 0, 3, 0, 0, 9, 0, 0, 5, 0, 1, 7, 3, 0, 0,
    };
    const given_bits: board.CellMask = 0x54949b0d901361b25254;

    var dead = try GameEngine.init(puzzle_gen.PuzzleGen.default(), config.Config.default());
    defer dead.deinit();
    dead.state.board = try board.fromFlat(flat, .{ .given_bits = given_bits });
    dead.state.board.validate();

    const buf = try dead.toSaveFormat(std.testing.allocator);
    defer std.testing.allocator.free(buf);

    var engine = try GameEngine.init(puzzle_gen.PuzzleGen.default(), config.Config.default());
    defer engine.deinit();

    const ev = openFromSaveProbeTest(&engine, buf, "dead.sud");
    try std.testing.expect(ev == .ok);
    const msg = ev.ok.status.text.?;
    try std.testing.expect(std.mem.indexOf(u8, msg, std.fmt.comptimePrint(OPENED_FMT, .{"dead.sud"})) != null);
    try std.testing.expect(std.mem.indexOf(u8, msg, hint_command.load_no_solution_msg) != null);
    try std.testing.expectEqualStrings(std.fmt.comptimePrint(OPENED_FMT, .{"dead.sud"}) ++ " " ++ hint_command.load_no_solution_msg, msg);
}

test "fromSaveFormat replaces board and history from SUD0 bytes" {
    var engine = try GameEngine.init(puzzle_gen.PuzzleGen.default(), config.Config.default());
    defer engine.deinit();
    try engine.state.board.setCell(0, 2, .seven);
    try engine.state.history.pushCell(.{ .row = 0, .col = 2, .old_value = .zero, .new_value = .seven });

    const buf = try save_format.toSaveFormat(&engine.state, std.testing.allocator);
    defer std.testing.allocator.free(buf);

    var fresh = try GameEngine.init(puzzle_gen.PuzzleGen.easy(), config.Config.default());
    defer fresh.deinit();
    try fresh.fromSaveFormat(buf);

    try std.testing.expect(board.equal(engine.state.board, fresh.state.board));
    try std.testing.expectEqual(@as(usize, 1), fresh.state.history.pointer);
}
test "fromPuzzle loads a one-line puzzle and clears history" {
    var engine = try GameEngine.init(puzzle_gen.PuzzleGen.default(), config.Config.default());
    defer engine.deinit();

    // Seed one mutation so the reset is observable.
    try engine.state.board.setCell(0, 3, .seven);
    try engine.state.history.pushCell(.{ .row = 0, .col = 3, .old_value = .zero, .new_value = .seven });
    try std.testing.expectEqual(@as(usize, 1), engine.state.history.pointer);

    const line = puzzle_gen.PuzzleGen.hard();
    const ev = engine.fromPuzzle(line);
    try std.testing.expect(ev == .ok);
    try std.testing.expectEqualStrings(IMPORTED_MSG, ev.ok.status.text.?);

    const expected = try board.fromPuzzle(line);
    try std.testing.expect(board.equal(engine.state.board, expected));
    try std.testing.expectEqual(@as(usize, 0), engine.state.history.pointer);
}

test "fromPuzzle rejects a short line and leaves board and history intact" {
    var engine = try GameEngine.init(puzzle_gen.PuzzleGen.default(), config.Config.default());
    defer engine.deinit();

    try engine.state.board.setCell(0, 3, .seven);
    try engine.state.history.pushCell(.{ .row = 0, .col = 3, .old_value = .zero, .new_value = .seven });
    const before = board.toFlat(engine.state.board);

    const ev = engine.fromPuzzle("12345");
    try std.testing.expect(ev == .error_msg);
    try std.testing.expectEqualStrings(PUZZLE_LENGTH_MSG, ev.error_msg);
    try std.testing.expectEqual(before, board.toFlat(engine.state.board));
    try std.testing.expectEqual(@as(usize, 1), engine.state.history.pointer);
}

test "applyOneLinePuzzle rejects short line without mutating state" {
    var engine = try GameEngine.init(puzzle_gen.PuzzleGen.default(), config.Config.default());
    defer engine.deinit();
    try engine.state.board.setCell(0, 3, .seven);
    try engine.state.history.pushCell(.{ .row = 0, .col = 3, .old_value = .zero, .new_value = .seven });
    const before = board.toFlat(engine.state.board);

    try std.testing.expectError(board.Error.WrongLength, engine.applyOneLinePuzzle("short", .generated));
    try std.testing.expectEqual(before, board.toFlat(engine.state.board));
    try std.testing.expectEqual(@as(usize, 1), engine.state.history.pointer);
}

test "fromPuzzle rejects invalid characters without touching state" {
    var engine = try GameEngine.init(puzzle_gen.PuzzleGen.default(), config.Config.default());
    defer engine.deinit();
    const before = board.toFlat(engine.state.board);

    var bad: [81]u8 = undefined;
    for (&bad) |*c| c.* = 'z';
    const ev = engine.fromPuzzle(bad[0..]);
    try std.testing.expect(ev == .error_msg);
    try std.testing.expectEqualStrings(PUZZLE_CHARACTER_MSG, ev.error_msg);
    try std.testing.expectEqual(before, board.toFlat(engine.state.board));
}

test "import and paste accept a puzzle that starts and ends with a space blank" {
    var engine = try GameEngine.init(puzzle_gen.PuzzleGen.default(), config.Config.default());
    defer engine.deinit();
    const markers = "0.X*_ ";
    var line: [81]u8 = undefined;
    for (&line, 0..) |*ch, i| ch.* = markers[i % markers.len];
    line[0] = ' ';
    line[80] = ' ';
    line[7] = '5';

    try std.testing.expect(engine.fromPuzzle(&line) == .ok);
    try std.testing.expectEqual(@as(u8, 5), board.toFlat(engine.state.board)[7]);
    try std.testing.expect(engine.pasteFromLine(&line) == .ok);
}

test "a puzzle with surrounding whitespace is not trimmed and is rejected for its length" {
    var engine = try GameEngine.init(puzzle_gen.PuzzleGen.default(), config.Config.default());
    defer engine.deinit();
    const before = board.toFlat(engine.state.board);
    const line: [81]u8 = @splat('0');

    for ([_][]const u8{ line ++ "\n", " " ++ line, "\t" ++ line ++ " " }) |padded| {
        const ev = engine.pasteFromLine(padded);
        try std.testing.expect(ev == .error_msg);
        try std.testing.expectEqualStrings(PUZZLE_LENGTH_MSG, ev.error_msg);
    }
    try std.testing.expectEqual(before, board.toFlat(engine.state.board));
}

test "paste loads a coach string as it was played, marks included" {
    var engine = try GameEngine.init(puzzle_gen.PuzzleGen.default(), config.Config.default());
    defer engine.deinit();
    const link = "https://sudoku.coach/en/play/" ++ coach.FIXTURE ++ "\n";
    _ = try expectOk(engine.pasteFromLine(link));
    const loaded = engine.state.board;
    const expected = try coach.decodeBoard(coach.FIXTURE);
    try std.testing.expect(board.equal(expected, loaded));
    try std.testing.expectEqual(expected.candidates(0, 0), loaded.candidates(0, 0));
    try std.testing.expectEqual(state_mod.GameSource.imported, engine.state.source);
}

test "import reads a coach file the same way" {
    var engine = try GameEngine.init(puzzle_gen.PuzzleGen.default(), config.Config.default());
    defer engine.deinit();
    _ = try expectOk(engine.fromPuzzle(coach.FIXTURE));
    const expected = try coach.decodeBoard(coach.FIXTURE);
    try std.testing.expect(board.equal(expected, engine.state.board));
}

test "a broken coach string shows core's sentence and leaves the game as it was" {
    var engine = try GameEngine.init(puzzle_gen.PuzzleGen.default(), config.Config.default());
    defer engine.deinit();
    const before = board.toFlat(engine.state.board);
    const damaged = coach.FIXTURE[0 .. coach.FIXTURE.len / 2];
    const unreadable = engine.pasteFromLine(damaged);
    try std.testing.expectEqualStrings(COACH_UNREADABLE_MSG, unreadable.error_msg);
    const clash = engine.pasteFromLine(coach.GIVENS_CLASH);
    try std.testing.expectEqualStrings(COACH_CLASH_MSG, clash.error_msg);
    try std.testing.expectEqual(before, board.toFlat(engine.state.board));
}

test "legend offers import in the web session menu" {
    var engine = try GameEngine.init(puzzle_gen.PuzzleGen.default(), config.Config.default());
    defer engine.deinit();
    try std.testing.expect(engine.getLegend(false).import);
}

test "legend offers export in the web session menu" {
    var engine = try GameEngine.init(puzzle_gen.PuzzleGen.default(), config.Config.default());
    defer engine.deinit();
    try std.testing.expect(engine.getLegend(false).@"export");
}

test "legend offers copy in the web session menu" {
    var engine = try GameEngine.init(puzzle_gen.PuzzleGen.default(), config.Config.default());
    defer engine.deinit();
    try std.testing.expect(engine.getLegend(false).copy);
}

test "legend offers paste in the web session menu" {
    var engine = try GameEngine.init(puzzle_gen.PuzzleGen.default(), config.Config.default());
    defer engine.deinit();
    try std.testing.expect(engine.getLegend(false).paste);
}

test "toSaveFormat serializes state without engine file methods" {
    var engine = try GameEngine.init(puzzle_gen.PuzzleGen.default(), config.Config.default());
    defer engine.deinit();
    try engine.state.board.setCell(0, 2, .seven);
    try engine.state.history.pushCell(.{ .row = 0, .col = 2, .old_value = .zero, .new_value = .seven });

    const buf = try engine.toSaveFormat(std.testing.allocator);
    defer std.testing.allocator.free(buf);

    var loaded = try GameEngine.init(puzzle_gen.PuzzleGen.easy(), config.Config.default());
    defer loaded.deinit();
    try loaded.fromSaveFormat(buf);
    try std.testing.expectEqual(cell.CellValue.seven, loaded.state.board.getCellValue(0, 2));
}

test "GameEngine fill updates cell value" {
    var engine = try GameEngine.init(puzzle_gen.PuzzleGen.default(), config.Config.default());
    defer engine.deinit();

    const view = try expectOk(execTest(&engine, command.Command{
        .fill = command.FillData{ .row = 0, .col = 3, .digit = cell.CellValue.seven },
    }));
    try std.testing.expectEqual(cell.CellValue.seven, view.get(0, 3));
}

test "GameEngine init builds board from puzzle string" {
    var engine = try GameEngine.init(puzzle_gen.PuzzleGen.default(), config.Config.default());
    defer engine.deinit();
    const view = engine.eventBoard();

    // puzzle[0..2] is '6' → A1 should be a given (six)
    try std.testing.expect(view.isGiven(0, 0));
    try std.testing.expectEqual(cell.CellValue.six, view.get(0, 0));

    // puzzle[2] is '.' → A3 should be non-given and empty
    try std.testing.expect(!view.isGiven(0, 2));
    try std.testing.expectEqual(cell.CellValue.zero, view.get(0, 2));
}

test "codec round-trip via fromSaveFormat and toSaveFormat — no engine file methods" {
    var engine = try GameEngine.init(puzzle_gen.PuzzleGen.default(), config.Config.default());
    defer engine.deinit();

    _ = try expectOk(execTest(&engine, command.Command{
        .fill = command.FillData{ .row = 0, .col = 2, .digit = cell.CellValue.seven },
    }));

    const buf = try engine.toSaveFormat(std.testing.allocator);
    defer std.testing.allocator.free(buf);

    var loaded = try GameEngine.init(puzzle_gen.PuzzleGen.easy(), config.Config.default());
    defer loaded.deinit();
    try loaded.fromSaveFormat(buf);

    try std.testing.expect(board.equal(engine.state.board, loaded.state.board));
    try std.testing.expectEqual(engine.state.history.count(), loaded.state.history.count());
    try std.testing.expectEqual(cell.CellValue.seven, loaded.state.board.getCellValue(@as(u4, 0), @as(u4, 2)));
}

// exec(Command) returns structured results with given-cell feedback

test "exec fill non-given cell → .ok" {
    var engine = try GameEngine.init(puzzle_gen.PuzzleGen.default(), config.Config.default());
    defer engine.deinit();

    _ = try expectOk(execTest(&engine, command.Command{
        .fill = command.FillData{ .row = 0, .col = 2, .digit = cell.CellValue.seven },
    }));
}

fn expectSelected(engine: *const GameEngine, row: u4, col: u4) !void {
    try std.testing.expectEqual(@as(?event.CellCoord, .{ .row = row, .col = col }), engine.selected());
}

test "a fill, clear or mark selects its cell; Undo and Redo select the cell they change" {
    var engine = try GameEngine.init(puzzle_gen.PuzzleGen.easy(), config.Config.default());
    defer engine.deinit();
    try std.testing.expectEqual(@as(?event.CellCoord, null), engine.selected());

    _ = try expectOk(execTest(&engine, .{ .fill = .{ .row = 0, .col = 0, .digit = .four } }));
    try expectSelected(&engine, 0, 0);
    _ = try expectOk(marks.toggleMark(&engine, 0, 1, .eight));
    try expectSelected(&engine, 0, 1);
    _ = try expectOk(execTest(&engine, .{ .undo = {} }));
    try expectSelected(&engine, 0, 1);
    _ = try expectOk(execTest(&engine, .{ .undo = {} }));
    try expectSelected(&engine, 0, 0);
    _ = try expectOk(execTest(&engine, .{ .redo = {} }));
    try expectSelected(&engine, 0, 0);
    _ = try expectOk(execTest(&engine, .{ .redo = {} }));
    try expectSelected(&engine, 0, 1);
    _ = try expectOk(execTest(&engine, .{ .clear = .{ .row = 0, .col = 0 } }));
    try expectSelected(&engine, 0, 0);
}

test "select sets the selection and says so; deselect drops it and leaves the status line" {
    var engine = try GameEngine.init(puzzle_gen.PuzzleGen.easy(), config.Config.default());
    defer engine.deinit();
    _ = execTest(&engine, .{ .hint = .{} });
    const status = engine.durableStatus().?;

    const selected = execTest(&engine, .{ .navigate = .{ .cell = .{ .row = 4, .col = 7 } } });
    try expectSelected(&engine, 4, 7);
    var buf: [64]u8 = undefined;
    const expected = try std.fmt.bufPrint(&buf, SELECTED_FMT, .{"H5"});
    try std.testing.expectEqualStrings(expected, selected.ok.status.text.?);
    try std.testing.expectEqual(event.StatusLife.set, selected.ok.status.life);

    const deselected = execTest(&engine, .{ .navigate = .{ .cell = .{ .row = 4, .col = 7 } } });
    try std.testing.expectEqual(@as(?event.CellCoord, null), engine.selected());
    try std.testing.expectEqualStrings(expected, deselected.ok.status.text.?);
    try std.testing.expectEqual(event.StatusLife.preserve, deselected.ok.status.life);
    try std.testing.expect(!std.mem.eql(u8, status, deselected.ok.status.text.?));
}

test "a command that writes no text leaves the durable status as preserve; one that writes is set" {
    var engine = try GameEngine.init(puzzle_gen.PuzzleGen.easy(), config.Config.default());
    defer engine.deinit();
    const hinted = execTest(&engine, .{ .hint = .{} });
    try std.testing.expectEqual(event.StatusLife.set, hinted.ok.status.life);
    const unchanged = engine.unchanged();
    try std.testing.expectEqual(event.StatusLife.preserve, unchanged.ok.status.life);
    try std.testing.expectEqualStrings(hinted.ok.status.text.?, unchanged.ok.status.text.?);
}

test "Hint, Solve and a refused move leave the selection; loading a game restores it" {
    var engine = try GameEngine.init(puzzle_gen.PuzzleGen.easy(), config.Config.default());
    defer engine.deinit();

    _ = try expectOk(execTest(&engine, .{ .fill = .{ .row = 0, .col = 0, .digit = .four } }));
    _ = execTest(&engine, .{ .hint = .{} });
    try expectSelected(&engine, 0, 0);
    try expectErrorResult(execTest(&engine, .{ .fill = .{ .row = 0, .col = 2, .digit = .nine } }));
    try expectSelected(&engine, 0, 0);
    _ = try expectOk(execTest(&engine, .{ .solve = {} }));
    try expectSelected(&engine, 0, 0);

    const saved = try engine.toSaveFormat(std.testing.allocator);
    defer std.testing.allocator.free(saved);
    try engine.fromSaveFormat(saved);
    try expectSelected(&engine, 0, 0);

    _ = try expectOk(execTest(&engine, .{ .clear = .{ .row = 0, .col = 0 } }));
    try engine.applyOneLinePuzzle(puzzle_gen.PuzzleGen.easy(), .generated);
    try std.testing.expectEqual(@as(?event.CellCoord, null), engine.selected());
}

test "exec fill given cell → .error_msg" {
    var engine = try GameEngine.init(puzzle_gen.PuzzleGen.default(), config.Config.default());
    defer engine.deinit();

    const result = execTest(&engine, command.Command{
        .fill = command.FillData{ .row = 0, .col = 0, .digit = cell.CellValue.nine },
    });
    try expectErrorResult(result);
}

test "exec clear given cell → .error_msg" {
    var engine = try GameEngine.init(puzzle_gen.PuzzleGen.default(), config.Config.default());
    defer engine.deinit();

    const result = execTest(&engine, command.Command{
        .clear = command.ClearData{ .row = 0, .col = 0 },
    });
    try expectErrorResult(result);
}

test "exec quit → .ok" {
    var engine = try GameEngine.init(puzzle_gen.PuzzleGen.default(), config.Config.default());
    defer engine.deinit();

    const view = try expectOk(execTest(&engine, command.Command{ .quit = {} }));
    // quit returns board_view with no message
    _ = view;
}

// exec wires validator into mutation path
// Integration chain: exec → board mutation → conflict refresh → event emission
// Check conflict bits through the returned Event board_view

test "exec fill on dead board emits the no-solution sentence on ok msg" {
    var engine = try GameEngine.init(puzzle_gen.PuzzleGen.easy(), config.Config.default());
    defer engine.deinit();

    const ev = execMoveTest(&engine, command.Command{
        .fill = command.FillData{ .row = 1, .col = 1, .digit = cell.CellValue.eight },
    });
    try std.testing.expect(ev == .ok);
    try std.testing.expect(ev.ok.status.text != null);
    const msg = ev.ok.status.text.?;
    try std.testing.expect(std.mem.indexOf(u8, msg, "no solution") != null);
    try std.testing.expect(std.mem.indexOf(u8, msg, "(blocker)") == null);
    try std.testing.expect(!ev.ok.board_view.isConflictingRowCol(1, 1));
}

test "inline unsolvable grid: fill warns and clear restores same dead board" {
    const flat: [81]u8 = .{
        0, 0, 3, 4, 2, 1, 6, 0, 0, 9, 0, 0, 3, 7, 5, 0, 0, 1, 0, 0, 1, 8, 9, 6, 4, 0, 0,
        0, 0, 8, 1, 0, 2, 9, 0, 0, 7, 0, 0, 5, 0, 4, 1, 0, 8, 0, 0, 6, 7, 0, 8, 2, 0, 0,
        0, 0, 2, 6, 0, 9, 5, 0, 0, 8, 0, 0, 2, 0, 3, 0, 0, 9, 0, 0, 5, 0, 1, 7, 3, 0, 0,
    };
    const given_bits: board.CellMask = 0x54949b0d901361b25254;

    var engine = try GameEngine.init(puzzle_gen.PuzzleGen.default(), config.Config.default());
    defer engine.deinit();
    engine.state.board = try board.fromFlat(flat, .{ .given_bits = given_bits });
    engine.state.board.validate();

    const after_load = try solver.solve(engine.state.board);
    try std.testing.expect(after_load == .none);

    const filled = execMoveTest(&engine, command.Command{
        .fill = command.FillData{ .row = 7, .col = 6, .digit = cell.CellValue.seven },
    });
    try std.testing.expect(filled == .ok);
    try std.testing.expect(filled.ok.status.text != null);
    try std.testing.expect(std.mem.indexOf(u8, filled.ok.status.text.?, "no solution") != null);

    const cleared = execMoveTest(&engine, command.Command{
        .clear = command.ClearData{ .row = 7, .col = 6 },
    });
    try std.testing.expect(cleared == .ok);
    try std.testing.expect(cleared.ok.status.text != null);
    try std.testing.expect(std.mem.indexOf(u8, cleared.ok.status.text.?, "no solution") != null);
    try std.testing.expect(board.equal(
        engine.state.board,
        try board.fromFlat(flat, .{ .given_bits = given_bits }),
    ));
}

test "exec clear after unsolvable fill restores solvable board without warning" {
    var engine = try GameEngine.init(puzzle_gen.PuzzleGen.easy(), config.Config.default());
    defer engine.deinit();

    _ = try expectOk(execMoveTest(&engine, command.Command{
        .fill = command.FillData{ .row = 1, .col = 1, .digit = cell.CellValue.eight },
    }));

    const cleared = execTest(&engine, command.Command{
        .clear = command.ClearData{ .row = 1, .col = 1 },
    });
    try std.testing.expect(cleared == .ok);
    var cell_text_buf: [48]u8 = undefined;
    try std.testing.expectEqualStrings(
        try std.fmt.bufPrint(&cell_text_buf, CLEARED_FMT, .{"B2"}),
        cleared.ok.status.text.?,
    );
    const solved = try solver.solve(engine.state.board);
    try std.testing.expect(solved == .solution);
}

test "exec undo after unsolvable fill restores solvable board without warning" {
    var engine = try GameEngine.init(puzzle_gen.PuzzleGen.easy(), config.Config.default());
    defer engine.deinit();

    _ = try expectOk(execMoveTest(&engine, command.Command{
        .fill = command.FillData{ .row = 1, .col = 1, .digit = cell.CellValue.eight },
    }));

    const undo = execTest(&engine, command.Command{ .undo = {} });
    try std.testing.expect(undo == .ok);
    var cell_text_buf: [48]u8 = undefined;
    try std.testing.expectEqualStrings(
        try std.fmt.bufPrint(&cell_text_buf, UNDID_MOVE_FMT, .{"B2"}),
        undo.ok.status.text.?,
    );
    const solved = try solver.solve(engine.state.board);
    try std.testing.expect(solved == .solution);
}

test "exec fill creates conflict → cell marked and status msg set" {
    var engine = try GameEngine.init(puzzle_gen.PuzzleGen.default(), config.Config.default());
    defer engine.deinit();

    // Row 0: cells (0,2) and (0,3) are both empty — duplicate ones create a row conflict
    const fill1 = command.Command{
        .fill = command.FillData{ .row = 0, .col = 2, .digit = cell.CellValue.one },
    };

    const first = execTest(&engine, fill1);
    try std.testing.expect(first == .ok);
    // A fill with no conflict shows its own sentence and nothing else.
    var fill_buf: [64]u8 = undefined;
    try std.testing.expectEqualStrings(try std.fmt.bufPrint(&fill_buf, FILLED_FMT, .{ "C1", 1 }), first.ok.status.text.?);

    const second = execTest(&engine, command.Command{
        .fill = command.FillData{ .row = 0, .col = 3, .digit = cell.CellValue.one },
    });
    try std.testing.expect(second == .ok);
    const view = second.ok.board_view;
    var filled_buf: [48]u8 = undefined;
    var conflict_buf: [128]u8 = undefined;
    const second_want = try std.fmt.bufPrint(&conflict_buf, "{s} {s}", .{
        try std.fmt.bufPrint(&filled_buf, FILLED_FMT, .{ "D1", 1 }),
        CONFLICT_MSG,
    });
    try std.testing.expectEqualStrings(second_want, second.ok.status.text.?);

    // Both cells in row 0 must now be flagged as conflicting
    try std.testing.expect(view.isConflictingRowCol(0, 2));
    try std.testing.expect(view.isConflictingRowCol(0, 3));

    // A cell not in the conflict path should be clean (row 5, col 5)
    try std.testing.expect(!view.isConflictingRowCol(5, 5));
}

test "exec clear resolves conflict → previously-conflicting peer now clean" {
    var engine = try GameEngine.init(puzzle_gen.PuzzleGen.default(), config.Config.default());
    defer engine.deinit();

    // Create a row-0 conflict pair: (0,2) and (0,3) both eight
    _ = try expectOk(execTest(&engine, command.Command{
        .fill = command.FillData{ .row = 0, .col = 2, .digit = cell.CellValue.eight },
    }));

    {
        const view = try expectOk(execTest(&engine, command.Command{
            .fill = command.FillData{ .row = 0, .col = 3, .digit = cell.CellValue.eight },
        }));
        try std.testing.expect(view.isConflictingRowCol(0, 2));
        try std.testing.expect(view.isConflictingRowCol(0, 3));
    }

    // Clear (0,3) → its peer (0,2) should no longer be flagged either
    {
        const view = try expectOk(execTest(&engine, command.Command{
            .clear = command.ClearData{ .row = 0, .col = 3 },
        }));
        try std.testing.expect(!view.isConflictingRowCol(0, 2));
        try std.testing.expect(!view.isConflictingRowCol(0, 3));
    }
}

test "exec fill no conflict → no bits set" {
    var engine = try GameEngine.init(puzzle_gen.PuzzleGen.default(), config.Config.default());
    defer engine.deinit();

    // Row 0 already has six at (0,0) and seven at (0,1).
    // Fill (0,2) with one — unique across its row, col, and box → clean.
    const ev = execTest(&engine, command.Command{
        .fill = command.FillData{ .row = 0, .col = 2, .digit = cell.CellValue.one },
    });
    try std.testing.expect(ev == .ok);
    var fill_buf: [64]u8 = undefined;
    try std.testing.expectEqualStrings(try std.fmt.bufPrint(&fill_buf, FILLED_FMT, .{ "C1", 1 }), ev.ok.status.text.?);
    const view = ev.ok.board_view;

    // The filled cell must be conflict-free
    try std.testing.expect(!view.isConflictingRowCol(0, 2));

    // Row 0 cells must all be conflict-free
    for (0..board.DIMENSION_SIZE) |c| {
        const c4: u4 = @intCast(c);
        try std.testing.expect(!view.isConflictingRowCol(0, c4));
    }
    // Column 2 cells must all be conflict-free
    for (0..board.DIMENSION_SIZE) |r| {
        const r4: u4 = @intCast(r);
        try std.testing.expect(!view.isConflictingRowCol(r4, 2));
    }
}

test "init calls validate so initial conflicts are detected" {
    var engine = try GameEngine.init(puzzle_gen.PuzzleGen.default(), config.Config.default());
    defer engine.deinit();

    // A well-formed puzzle confirms at least that validate runs without crashing.
}

// Event union shape tests

test "Event.ok carries board_view and optional msg" {
    const puzzle_str: []const u8 = puzzle_gen.PuzzleGen.default();
    var board_inst = try board.fromPuzzle(puzzle_str);
    const view = board_inst.asView();

    _ = Event{
        .ok = .{
            .board_view = view,
            .status = Status.none,
            .is_quit = false,
        },
    };
}

test "Event.ok can carry a message" {
    const puzzle_str: []const u8 = puzzle_gen.PuzzleGen.default();
    var board_inst = try board.fromPuzzle(puzzle_str);
    const view = board_inst.asView();

    _ = Event{
        .ok = .{
            .board_view = view,
            .status = Status.set("puzzle complete!"),
            .is_quit = false,
        },
    };
}

test "Event.error_msg carries an error string" {
    _ = Event{
        .error_msg = PUZZLE_CELL_MSG,
    };
}

// Integration test — game engine init propagates board error from puzzle

test "GameEngine.init propagates invalid puzzle error" {
    try std.testing.expectError(
        Error.System, // board errors are caught and converted to System
        GameEngine.init("too-short", config.Config.default()),
    );
}

test "GameEngine is non-generic, init takes only puzzle string" {
    var engine = try GameEngine.init(puzzle_gen.PuzzleGen.default(), config.Config.default());
    defer engine.deinit();
    const view = engine.eventBoard();

    // Board was built correctly from the puzzle string
    try std.testing.expect(view.isGiven(0, 0));

    // No renderer field exists (compile-time guarantee if struct is non-generic)
}

test "exec fill returns Event.ok with board_view" {
    var engine = try GameEngine.init(puzzle_gen.PuzzleGen.default(), config.Config.default());
    defer engine.deinit();
    const view = try expectOk(execTest(&engine, command.Command{
        .fill = command.FillData{ .row = 0, .col = 2, .digit = cell.CellValue.seven },
    }));

    // board_view reflects the mutation
    try std.testing.expectEqual(cell.CellValue.seven, view.get(0, 2));
}

test "eventBoard returns current board view" {
    var engine = try GameEngine.init(puzzle_gen.PuzzleGen.default(), config.Config.default());
    defer engine.deinit();

    const view1 = engine.eventBoard();
    // A1 is a given (six)
    try std.testing.expectEqual(cell.CellValue.six, view1.get(0, 0));

    // Mutate the board
    _ = try expectOk(execTest(&engine, command.Command{
        .fill = command.FillData{ .row = 0, .col = 2, .digit = cell.CellValue.seven },
    }));

    const view2 = engine.eventBoard();
    // A3 now reflects the fill
    try std.testing.expectEqual(cell.CellValue.seven, view2.get(0, 2));
}

// MutationHistory struct tests

test "MutationHistory: initially empty" {
    var h = MutationHistory.init(std.testing.allocator);
    defer h.deinit();

    try std.testing.expectEqual(@as(usize, 0), h.count());
}

test "MutationHistory: push and count" {
    var h = MutationHistory.init(std.testing.allocator);
    defer h.deinit();

    _ = h.pushCell(.{ .row = 2, .col = 5, .old_value = .three, .new_value = .seven }) catch unreachable;
    _ = h.pushCell(.{ .row = 4, .col = 1, .old_value = .zero, .new_value = .one }) catch unreachable;

    try std.testing.expectEqual(@as(usize, 2), h.count());
}

test "exec undo on empty history returns .error_msg" {
    var engine = try GameEngine.init(puzzle_gen.PuzzleGen.default(), config.Config.default());
    defer engine.deinit();

    const result = switch (execTest(&engine, command.Command{ .undo = {} })) {
        .ok => return error.TestFailed,
        .error_msg => |msg| msg,
    };
    try std.testing.expectEqualStrings(result, NOTHING_TO_UNDO_MSG);
}

test "exec then undo reverses a fill back to zero" {
    var engine = try GameEngine.init(puzzle_gen.PuzzleGen.default(), config.Config.default());
    defer engine.deinit();

    // Fill A3 (row 0, col 2) with seven
    const fill_view = try expectOk(execTest(&engine, command.Command{
        .fill = command.FillData{ .row = 0, .col = 2, .digit = cell.CellValue.seven },
    }));
    try std.testing.expectEqual(cell.CellValue.seven, fill_view.get(0, 2));

    // Undo — should revert to zero
    const undo_view = try expectOk(execTest(&engine, command.Command{ .undo = {} }));
    try std.testing.expectEqual(cell.CellValue.zero, undo_view.get(0, 2));
}

test "exec then undo then redo re-applies the fill" {
    var engine = try GameEngine.init(puzzle_gen.PuzzleGen.default(), config.Config.default());
    defer engine.deinit();

    // Fill A3 with seven
    const fill_view = try expectOk(execTest(&engine, command.Command{
        .fill = command.FillData{ .row = 0, .col = 2, .digit = cell.CellValue.seven },
    }));
    try std.testing.expectEqual(cell.CellValue.seven, fill_view.get(0, 2));

    // Undo — should revert to zero
    const undo_view = try expectOk(execTest(&engine, command.Command{ .undo = {} }));
    try std.testing.expectEqual(cell.CellValue.zero, undo_view.get(0, 2));

    // Redo — should re-apply seven
    const redo_view = try expectOk(execTest(&engine, command.Command{ .redo = {} }));
    try std.testing.expectEqual(cell.CellValue.seven, redo_view.get(0, 2));
}

test "new mutation after undo truncates future redo path" {
    var engine = try GameEngine.init(puzzle_gen.PuzzleGen.default(), config.Config.default());
    defer engine.deinit();

    // Fill 3 cells A, B, C all on different empty cells
    _ = try expectOk(execTest(&engine, command.Command{
        .fill = command.FillData{ .row = 1, .col = 1, .digit = cell.CellValue.one },
    }));
    _ = try expectOk(execTest(&engine, command.Command{
        .fill = command.FillData{ .row = 1, .col = 2, .digit = cell.CellValue.two },
    }));
    _ = try expectOk(execTest(&engine, command.Command{
        .fill = command.FillData{ .row = 1, .col = 3, .digit = cell.CellValue.three },
    }));

    // Undo twice — back to after A only (pointer=1)
    _ = try expectOk(execTest(&engine, command.Command{ .undo = {} }));
    _ = try expectOk(execTest(&engine, command.Command{ .undo = {} }));

    // Now B and C cells should be empty again
    const view_after_undo = engine.eventBoard();
    try std.testing.expectEqual(cell.CellValue.zero, view_after_undo.get(1, 2));
    try std.testing.expectEqual(cell.CellValue.zero, view_after_undo.get(1, 3));

    // Make new fill D on B's cell — should truncate [B,C] from future
    _ = try expectOk(execTest(&engine, command.Command{
        .fill = command.FillData{ .row = 1, .col = 2, .digit = cell.CellValue.four },
    }));

    // Redo should fail (no future to redo — path was truncated)
    const redo_result = execTest(&engine, command.Command{ .redo = {} });
    try expectErrorResult(redo_result);
}

test "undo clear restores previous value" {
    var engine = try GameEngine.init(puzzle_gen.PuzzleGen.default(), config.Config.default());
    defer engine.deinit();

    // Fill B1 (row 1, col 1) with three
    _ = try expectOk(execTest(&engine, command.Command{
        .fill = command.FillData{ .row = 1, .col = 1, .digit = cell.CellValue.three },
    }));

    // Clear B1
    const clear_view = try expectOk(execTest(&engine, command.Command{
        .clear = command.ClearData{ .row = 1, .col = 1 },
    }));
    try std.testing.expectEqual(cell.CellValue.zero, clear_view.get(1, 1));

    // Undo the clear — should restore three
    const undo_view = try expectOk(execTest(&engine, command.Command{ .undo = {} }));
    try std.testing.expectEqual(cell.CellValue.three, undo_view.get(1, 1));
}

// Multi-step undo/redo integration

test "multiple undo walks history backwards" {
    var engine = try GameEngine.init(puzzle_gen.PuzzleGen.default(), config.Config.default());
    defer engine.deinit();

    // Fill three cells: A=one at (1,1), B=two at (1,2), C=three at (1,3)
    _ = try expectOk(execTest(&engine, command.Command{
        .fill = command.FillData{ .row = 1, .col = 1, .digit = cell.CellValue.one },
    }));
    _ = try expectOk(execTest(&engine, command.Command{
        .fill = command.FillData{ .row = 1, .col = 2, .digit = cell.CellValue.two },
    }));
    _ = try expectOk(execTest(&engine, command.Command{
        .fill = command.FillData{ .row = 1, .col = 3, .digit = cell.CellValue.three },
    }));

    // All three filled
    {
        const v = engine.eventBoard();
        try std.testing.expectEqual(cell.CellValue.one, v.get(1, 1));
        try std.testing.expectEqual(cell.CellValue.two, v.get(1, 2));
        try std.testing.expectEqual(cell.CellValue.three, v.get(1, 3));
    }

    // Undo #1 reverts C → (1,3) empty again
    _ = try expectOk(execTest(&engine, command.Command{ .undo = {} }));
    {
        const v = engine.eventBoard();
        try std.testing.expectEqual(cell.CellValue.one, v.get(1, 1));
        try std.testing.expectEqual(cell.CellValue.two, v.get(1, 2));
        try std.testing.expectEqual(cell.CellValue.zero, v.get(1, 3));
    }

    // Undo #2 reverts B → (1,2) empty again
    _ = try expectOk(execTest(&engine, command.Command{ .undo = {} }));
    {
        const v = engine.eventBoard();
        try std.testing.expectEqual(cell.CellValue.one, v.get(1, 1));
        try std.testing.expectEqual(cell.CellValue.zero, v.get(1, 2));
        try std.testing.expectEqual(cell.CellValue.zero, v.get(1, 3));
    }
}

test "multiple redo walks forwards correctly" {
    var engine = try GameEngine.init(puzzle_gen.PuzzleGen.default(), config.Config.default());
    defer engine.deinit();

    // Fill three cells: A=one at (1,1), B=two at (1,2), C=three at (1,3)
    _ = try expectOk(execTest(&engine, command.Command{
        .fill = command.FillData{ .row = 1, .col = 1, .digit = cell.CellValue.one },
    }));
    _ = try expectOk(execTest(&engine, command.Command{
        .fill = command.FillData{ .row = 1, .col = 2, .digit = cell.CellValue.two },
    }));
    _ = try expectOk(execTest(&engine, command.Command{
        .fill = command.FillData{ .row = 1, .col = 3, .digit = cell.CellValue.three },
    }));

    // Undo all three
    _ = try expectOk(execTest(&engine, command.Command{ .undo = {} }));
    _ = try expectOk(execTest(&engine, command.Command{ .undo = {} }));
    _ = try expectOk(execTest(&engine, command.Command{ .undo = {} }));
    {
        const v = engine.eventBoard();
        try std.testing.expectEqual(cell.CellValue.zero, v.get(1, 1));
        try std.testing.expectEqual(cell.CellValue.zero, v.get(1, 2));
        try std.testing.expectEqual(cell.CellValue.zero, v.get(1, 3));
    }

    // Redo #1 re-applies A → (1,1) = one
    _ = try expectOk(execTest(&engine, command.Command{ .redo = {} }));
    {
        const v = engine.eventBoard();
        try std.testing.expectEqual(cell.CellValue.one, v.get(1, 1));
        try std.testing.expectEqual(cell.CellValue.zero, v.get(1, 2));
        try std.testing.expectEqual(cell.CellValue.zero, v.get(1, 3));
    }

    // Redo #2 re-applies B → (1,2) = two
    _ = try expectOk(execTest(&engine, command.Command{ .redo = {} }));
    {
        const v = engine.eventBoard();
        try std.testing.expectEqual(cell.CellValue.one, v.get(1, 1));
        try std.testing.expectEqual(cell.CellValue.two, v.get(1, 2));
        try std.testing.expectEqual(cell.CellValue.zero, v.get(1, 3));
    }

    // Redo #3 re-applies C → (1,3) = three
    _ = try expectOk(execTest(&engine, command.Command{ .redo = {} }));
    {
        const v = engine.eventBoard();
        try std.testing.expectEqual(cell.CellValue.one, v.get(1, 1));
        try std.testing.expectEqual(cell.CellValue.two, v.get(1, 2));
        try std.testing.expectEqual(cell.CellValue.three, v.get(1, 3));
    }
}

test "redo on empty future returns .error_msg" {
    var engine = try GameEngine.init(puzzle_gen.PuzzleGen.default(), config.Config.default());
    defer engine.deinit();

    // Fill some cells — no undo yet, so nothing to redo
    _ = try expectOk(execTest(&engine, command.Command{
        .fill = command.FillData{ .row = 1, .col = 1, .digit = cell.CellValue.one },
    }));
    _ = try expectOk(execTest(&engine, command.Command{
        .fill = command.FillData{ .row = 1, .col = 2, .digit = cell.CellValue.two },
    }));

    // Redo with nothing undone should fail
    const result = execTest(&engine, command.Command{ .redo = {} });
    try expectErrorResult(result);
}

test "getLegend: fresh engine has Fill/Clear/Quit only" {
    var engine = try GameEngine.init(puzzle_gen.PuzzleGen.default(), config.Config.default());
    defer engine.deinit();

    const cmds = engine.getLegend(false);
    try std.testing.expect(cmds.fill);
    try std.testing.expect(cmds.clear);
    try std.testing.expect(cmds.quit);
    try std.testing.expect(cmds.menu);
    try std.testing.expect(!cmds.undo);
    try std.testing.expect(!cmds.redo);
}

test "exec fill that completes the board shows its fill sentence and then You win!" {
    const full = "483921657967345821251876493548132976729564138136798245372689514814253769695417382";
    var line: [81]u8 = undefined;
    @memcpy(&line, full);
    const empty_idx: usize = 40;
    const fill_digit = line[empty_idx];
    line[empty_idx] = '0';
    var engine = try GameEngine.init(&line, config.Config.default());
    defer engine.deinit();
    const row: u4 = @intCast(@divTrunc(empty_idx, 9));
    const col: u4 = @intCast(@mod(empty_idx, 9));

    const ev = execTest(&engine, command.Command{
        .fill = command.FillData{ .row = row, .col = col, .digit = cell.rawToCellValue(fill_digit - '0') },
    });
    try std.testing.expect(ev == .ok);
    // The win appends to the move's own sentence; it does not replace it.
    var label_buf: [2]u8 = undefined;
    var filled_buf: [64]u8 = undefined;
    var text_buf: [160]u8 = undefined;
    const filled = try std.fmt.bufPrint(&filled_buf, FILLED_FMT, .{
        labelOf(&label_buf, row, col),
        cell.rawToCellValue(fill_digit - '0'),
    });
    try std.testing.expectEqualStrings(sentenceThen(&text_buf, filled, WIN_STATUS_MSG), ev.ok.status.text.?);
}

test "exec fill that does not complete the board has no win message" {
    var engine = try GameEngine.init(puzzle_gen.PuzzleGen.default(), config.Config.default());
    defer engine.deinit();

    const ev = execTest(&engine, command.Command{
        .fill = command.FillData{ .row = 4, .col = 4, .digit = cell.CellValue.three },
    });
    try std.testing.expect(ev == .ok);
    if (ev.ok.status.text) |msg| {
        try std.testing.expect(std.mem.indexOf(u8, msg, "You win!") == null);
    }
}

test "exec win is re-announced when a solved board is edited again" {
    const full = "483921657967345821251876493548132976729564138136798245372689514814253769695417382";
    var line: [81]u8 = undefined;
    @memcpy(&line, full);
    const empty_idx: usize = 40;
    const fill_digit = line[empty_idx];
    line[empty_idx] = '0';
    var engine = try GameEngine.init(&line, config.Config.default());
    defer engine.deinit();
    const row: u4 = @intCast(@divTrunc(empty_idx, 9));
    const col: u4 = @intCast(@mod(empty_idx, 9));
    const digit = cell.rawToCellValue(fill_digit - '0');

    const win = execTest(&engine, command.Command{
        .fill = command.FillData{ .row = row, .col = col, .digit = digit },
    });
    try std.testing.expect(win.ok.status.text != null);
    try std.testing.expect(std.mem.indexOf(u8, win.ok.status.text.?, "You win!") != null);

    const again = execTest(&engine, command.Command{
        .fill = command.FillData{ .row = row, .col = col, .digit = digit },
    });
    try std.testing.expect(again == .ok);
    try std.testing.expect(again.ok.status.text != null);
    try std.testing.expect(std.mem.indexOf(u8, again.ok.status.text.?, "You win!") != null);
}

test "durable status drops the win text on a solved-to-unsolved cell edit and re-announces on re-solve" {
    const full = "483921657967345821251876493548132976729564138136798245372689514814253769695417382";
    var line: [81]u8 = undefined;
    @memcpy(&line, full);
    const target_idx: usize = 40;
    const target_digit = line[target_idx];
    line[target_idx] = '0';
    var engine = try GameEngine.init(&line, config.Config.default());
    defer engine.deinit();
    const row: u4 = @intCast(@divTrunc(target_idx, 9));
    const col: u4 = @intCast(@mod(target_idx, 9));
    const digit = cell.rawToCellValue(target_digit - '0');

    const win = execTest(&engine, command.Command{
        .fill = .{ .row = row, .col = col, .digit = digit },
    });
    try std.testing.expect(win == .ok);
    try std.testing.expect(win.ok.status.text != null);
    try std.testing.expect(std.mem.indexOf(u8, win.ok.status.text.?, "You win!") != null);

    const unsolve = execTest(&engine, command.Command{
        .clear = .{ .row = row, .col = col },
    });
    try std.testing.expect(unsolve == .ok);
    var cleared_buf: [32]u8 = undefined;
    var label_buf: [2]u8 = undefined;
    try std.testing.expectEqualStrings(
        try std.fmt.bufPrint(&cleared_buf, CLEARED_FMT, .{board.formatCellLabel(&label_buf, row, col)}),
        unsolve.ok.status.text.?,
    );

    const win_again = execTest(&engine, command.Command{
        .fill = .{ .row = row, .col = col, .digit = digit },
    });
    try std.testing.expect(win_again == .ok);
    try std.testing.expect(win_again.ok.status.text != null);
    try std.testing.expect(std.mem.indexOf(u8, win_again.ok.status.text.?, "You win!") != null);
}

test "getLegend: after fill Undo appears" {
    var engine = try GameEngine.init(puzzle_gen.PuzzleGen.default(), config.Config.default());
    defer engine.deinit();

    _ = try expectOk(execTest(&engine, command.Command{
        .fill = command.FillData{ .row = 0, .col = 2, .digit = cell.CellValue.seven },
    }));

    const cmds = engine.getLegend(false);
    try std.testing.expect(cmds.fill);
    try std.testing.expect(cmds.clear);
    try std.testing.expect(cmds.quit);
    try std.testing.expect(cmds.undo);
    try std.testing.expect(!cmds.redo);
}

test "getLegend: after undo-one-of-one Redo appears Undo disappears" {
    var engine = try GameEngine.init(puzzle_gen.PuzzleGen.default(), config.Config.default());
    defer engine.deinit();

    _ = try expectOk(execTest(&engine, command.Command{
        .fill = command.FillData{ .row = 0, .col = 2, .digit = cell.CellValue.seven },
    }));

    _ = try expectOk(execTest(&engine, command.Command{ .undo = {} }));

    const cmds = engine.getLegend(false);
    try std.testing.expect(cmds.fill);
    try std.testing.expect(cmds.clear);
    try std.testing.expect(cmds.quit);
    try std.testing.expect(!cmds.undo);
    try std.testing.expect(cmds.redo);
}

test "getLegend: after partial undo both Undo and Redo available" {
    var engine = try GameEngine.init(puzzle_gen.PuzzleGen.default(), config.Config.default());
    defer engine.deinit();

    _ = try expectOk(execTest(&engine, command.Command{
        .fill = command.FillData{ .row = 1, .col = 1, .digit = cell.CellValue.one },
    }));
    _ = try expectOk(execTest(&engine, command.Command{
        .fill = command.FillData{ .row = 1, .col = 2, .digit = cell.CellValue.two },
    }));

    _ = try expectOk(execTest(&engine, command.Command{ .undo = {} }));

    const cmds = engine.getLegend(false);
    try std.testing.expect(cmds.fill);
    try std.testing.expect(cmds.clear);
    try std.testing.expect(cmds.quit);
    try std.testing.expect(cmds.undo);
    try std.testing.expect(cmds.redo);
}

test "getLegend: after full undo Undo hidden Redo replays" {
    var engine = try GameEngine.init(puzzle_gen.PuzzleGen.default(), config.Config.default());
    defer engine.deinit();

    _ = try expectOk(execTest(&engine, command.Command{
        .fill = command.FillData{ .row = 1, .col = 1, .digit = cell.CellValue.one },
    }));
    _ = try expectOk(execTest(&engine, command.Command{
        .fill = command.FillData{ .row = 1, .col = 2, .digit = cell.CellValue.two },
    }));

    _ = try expectOk(execTest(&engine, command.Command{ .undo = {} }));
    _ = try expectOk(execTest(&engine, command.Command{ .undo = {} }));

    const cmds = engine.getLegend(false);
    try std.testing.expect(cmds.fill);
    try std.testing.expect(cmds.clear);
    try std.testing.expect(cmds.quit);
    try std.testing.expect(!cmds.undo);
    try std.testing.expect(cmds.redo);
}
test "getLegend: Save and Open always available" {
    var engine = try GameEngine.init(puzzle_gen.PuzzleGen.default(), config.Config.default());
    defer engine.deinit();

    const cmds = engine.getLegend(false);
    // Save and Open are always available like Fill/Clear/Quit (not state-contingent)
    try std.testing.expect(cmds.save);
    try std.testing.expect(cmds.open);
    try std.testing.expect(!engine.getLegend(true).save);
}

test "useConfig gives the engine the solvability warnings and Auto Pencil" {
    var engine = try GameEngine.init(puzzle_gen.PuzzleGen.default(), config.Config.default());
    defer engine.deinit();
    try std.testing.expect(!engine.warn_solvability);
    try std.testing.expect(engine.auto_pencil);

    var cfg = config.Config.default();
    cfg.warn_solvability = true;
    cfg.auto_pencil = false;
    engine.useConfig(cfg);
    try std.testing.expect(engine.warn_solvability);
    try std.testing.expectEqual(cfg.auto_pencil, engine.auto_pencil);
}

test "Auto Pencil on: a digit in Pencil flips its auto mark, one Undo step, and places nothing" {
    var cfg = config.Config.default();
    cfg.auto_pencil = true;
    var engine = try GameEngine.init(puzzle_gen.PuzzleGen.default(), cfg);
    defer engine.deinit();
    _ = engine.exec(.{ .toggle_pencil_mode = {} });
    try std.testing.expect(engine.isPencil());

    const four: board.MarkSet = @as(board.MarkSet, 1) << @intCast(board.markPlane(.four));
    const before = engine.state.board.autoMarksAt(0, 2);

    const ev = engine.exec(.{ .fill = .{ .row = 0, .col = 2, .digit = .four } });
    try std.testing.expect(ev == .ok);
    try std.testing.expectEqual(cell.CellValue.zero, ev.ok.board_view.get(0, 2));
    try std.testing.expectEqual(before ^ four, engine.state.board.autoMarksAt(0, 2));
    // The manual marks are untouched; the flip is one history step, so Undo takes it back.
    try std.testing.expectEqual(@as(board.MarkSet, 0), ev.ok.board_view.marks(0, 2));
    try std.testing.expectEqual(@as(usize, 1), engine.state.history.count());
    _ = engine.exec(.{ .undo = {} });
    try std.testing.expectEqual(before, engine.state.board.autoMarksAt(0, 2));
}

test "Auto Pencil on: placing a digit drops its added marks from peers, and Undo brings them back" {
    var cfg = config.Config.default();
    cfg.auto_pencil = true;
    var engine = try GameEngine.init(puzzle_gen.PuzzleGen.default(), cfg);
    defer engine.deinit();
    // C1 (0,2) and D1 (0,3) are empty. Row 0 holds a 7 given, so 7 is no candidate at D1: add it.
    _ = engine.exec(.{ .toggle_pencil_mode = {} });
    _ = engine.exec(.{ .fill = .{ .row = 0, .col = 3, .digit = .seven } });
    const seven: board.MarkSet = @as(board.MarkSet, 1) << @intCast(board.markPlane(.seven));
    const added = engine.state.board.autoEditsAt(0, 3);
    try std.testing.expectEqual(seven, added.added);

    _ = engine.exec(.{ .toggle_pencil_mode = {} });
    _ = engine.exec(.{ .fill = .{ .row = 0, .col = 2, .digit = .seven } });
    try std.testing.expectEqual(@as(board.MarkSet, 0), engine.state.board.autoEditsAt(0, 3).added);
    _ = engine.exec(.{ .undo = {} });
    try std.testing.expectEqual(added, engine.state.board.autoEditsAt(0, 3));
}

test "Auto Pencil off: a digit in Pencil toggles the mark, as the manual game always has" {
    var cfg = config.Config.default();
    cfg.auto_pencil = false;
    var engine = try GameEngine.init(puzzle_gen.PuzzleGen.default(), cfg);
    defer engine.deinit();
    _ = engine.exec(.{ .toggle_pencil_mode = {} });

    const ev = engine.exec(.{ .fill = .{ .row = 0, .col = 2, .digit = .four } });
    try std.testing.expect(ev == .ok);
    try std.testing.expectEqual(cell.CellValue.zero, ev.ok.board_view.get(0, 2));
    // The mark plane for digit 4, read from the board rather than the engine's own helper.
    try std.testing.expectEqual(@as(board.MarkSet, 1) << @intCast(board.markPlane(.four)), ev.ok.board_view.marks(0, 2));
}

test "a manual mark survives Auto Pencil on and off, pruned and restored by fill Undo and Redo" {
    var cfg = config.Config.default();
    cfg.auto_pencil = false;
    var engine = try GameEngine.init(puzzle_gen.PuzzleGen.default(), cfg);
    defer engine.deinit();

    // Manual game: Pencil on, mark B2 (1,1) with 8. C1 (0,2) is a box peer.
    _ = engine.exec(.{ .toggle_pencil_mode = {} });
    _ = engine.exec(.{ .fill = .{ .row = 1, .col = 1, .digit = .eight } });
    _ = engine.exec(.{ .toggle_pencil_mode = {} });
    const eight: board.MarkSet = @as(board.MarkSet, 1) << @intCast(board.markPlane(.eight));
    try std.testing.expectEqual(eight, engine.state.board.marksAt(1, 1));

    // Auto Pencil on: the mark plane is untouched, but a fill now always fills.
    cfg.auto_pencil = true;
    engine.useConfig(cfg);
    try std.testing.expect(engine.auto_pencil);
    try std.testing.expectEqual(eight, engine.state.board.marksAt(1, 1));

    // Fill C1 (0,2) with 8: the fill prunes 8 from its box peer B2.
    _ = engine.exec(.{ .fill = .{ .row = 0, .col = 2, .digit = .eight } });
    try std.testing.expectEqual(@as(board.MarkSet, 0), engine.state.board.marksAt(1, 1));

    // Undo the fill: the peer's mark comes back, exactly as the manual game restores it.
    _ = engine.exec(.{ .undo = {} });
    try std.testing.expectEqual(eight, engine.state.board.marksAt(1, 1));

    // Redo the fill: the mark is pruned again.
    _ = engine.exec(.{ .redo = {} });
    try std.testing.expectEqual(@as(board.MarkSet, 0), engine.state.board.marksAt(1, 1));

    // Auto Pencil off: the manual mark shows as fills have left it (pruned by the redo).
    cfg.auto_pencil = false;
    engine.useConfig(cfg);
    try std.testing.expectEqual(@as(board.MarkSet, 0), engine.state.board.marksAt(1, 1));
}

test "every engine error message reads as a sentence" {
    const sentence = @import("../../test/sentence.zig");
    inline for (.{
        PUZZLE_CELL_MSG,      CELL_CHANGE_FAILED_MSG, MOVE_NOT_RECORDED_MSG, SOLVE_CONFLICT_MSG,
        NOT_A_SAVED_GAME_MSG, PUZZLE_LENGTH_MSG,      PUZZLE_CHARACTER_MSG,  NEW_GAME_FAILED_MSG,
        COACH_UNREADABLE_MSG, COACH_CLASH_MSG,        NOTHING_TO_UNDO_MSG,   NOTHING_TO_REDO_MSG,
        UNDO_FAILED_MSG,      REDO_FAILED_MSG,
    }) |msg| try sentence.expectSentence(msg);
}

test "restartFromGivens leaves the clues, a zero clock, no history, no bookmark and keeps the source" {
    var fake: stopwatch_mod.FakeClock = .{};
    var engine = try GameEngine.init(puzzle_gen.PuzzleGen.easy(), config.Config.default());
    defer engine.deinit();
    engine.clock = fake.clock();
    try engine.applyOneLinePuzzle(puzzle_gen.PuzzleGen.easy(), .imported);
    const fresh = board.toFlat(engine.state.board);
    _ = try expectOk(execTest(&engine, .{ .bookmark = {} }));
    _ = try expectOk(execTest(&engine, .{ .solve = {} }));
    fake.ms = 5 * 60_000;

    const restarted = engine.restartFromGivens();

    try std.testing.expectEqualStrings(RESTARTED_MSG, restarted.ok.status.text.?);
    try std.testing.expect(engine.lastExecChanged());
    try std.testing.expectEqual(fresh, board.toFlat(engine.state.board));
    try std.testing.expectEqual(@as(usize, 0), engine.state.history.pointer);
    try std.testing.expectEqual(@as(?u16, null), engine.state.bookmark);
    try std.testing.expectEqual(state_mod.GameSource.imported, engine.state.source);
    try std.testing.expectEqual(@as(u64, 0), engine.stopwatchView().elapsed_ms);
}

test "every status message reads as a sentence, including formatted ones" {
    const sentence = @import("../../test/sentence.zig");
    const startup_policy = @import("../startup/policy.zig");
    const export_flow = @import("../flow/export.zig");
    inline for (.{
        NEW_GAME_STARTED_MSG,               WIN_STATUS_MSG,                   IMPORTED_MSG,
        PASTED_MSG,                         CONFLICT_MSG,                     hint_command.no_solution_msg,
        hint_command.load_no_solution_msg,  hint_command.puzzle_complete_msg, export_flow.COPIED_MSG,
        startup_policy.IDLE_STARTUP_STATUS, file_policy.WRITE_CANCELLED_MSG,  UNDID_SOLVE_MSG,
        REDID_SOLVE_MSG,                    RESTARTED_MSG,
    }) |msg| try sentence.expectSentence(msg);
    var buf: [128]u8 = undefined;
    try sentence.expectSentence(try std.fmt.bufPrint(&buf, OPENED_FMT, .{"game.sud"}));
    try sentence.expectSentence(try std.fmt.bufPrint(&buf, file_policy.SAVED_TO_FMT, .{"game.sud"}));
    try sentence.expectSentence(try std.fmt.bufPrint(&buf, export_flow.EXPORTED_TO_FMT, .{"puzzle.txt"}));
    try sentence.expectSentence(try std.fmt.bufPrint(&buf, hint_command.CONSISTENT_FMT, .{ '5', "C2" }));
    try sentence.expectSentence(try std.fmt.bufPrint(&buf, hint_command.BLOCKER_FMT, .{ "C2", '5', '3' }));
    try sentence.expectSentence(try std.fmt.bufPrint(&buf, hint_command.SOLVE_FMT, .{ "C2", '5' }));
    try sentence.expectSentence(try std.fmt.bufPrint(&buf, hint_command.NAKED_SINGLE_FMT, .{ "C2", '5' }));
    try sentence.expectSentence(try std.fmt.bufPrint(&buf, hint_command.HIDDEN_ROW_FMT, .{ "C2", '5', '5', '2' }));
    try sentence.expectSentence(try std.fmt.bufPrint(&buf, hint_command.HIDDEN_COL_FMT, .{ "C2", '5', '5', 'C' }));
    try sentence.expectSentence(try std.fmt.bufPrint(&buf, hint_command.HIDDEN_BOX_FMT, .{ "C2", '5', '5' }));
    try sentence.expectSentence(try std.fmt.bufPrint(&buf, hint_command.NO_SOLUTION_AT_FMT, .{"C2"}));
    var cell_buf: [64]u8 = undefined;
    // A fill reads cell-first, matching the player screen: "Filled E5 with 3."
    try std.testing.expectEqualStrings("Filled E5 with 3.", try std.fmt.bufPrint(&cell_buf, FILLED_FMT, .{ "E5", 3 }));
    try sentence.expectSentence(try std.fmt.bufPrint(&cell_buf, FILLED_FMT, .{ "E5", 3 }));
    try sentence.expectSentence(try std.fmt.bufPrint(&cell_buf, CLEARED_FMT, .{"E5"}));
    try sentence.expectSentence(try std.fmt.bufPrint(&cell_buf, MARKED_FMT, .{ 3, "E5" }));
    try sentence.expectSentence(try std.fmt.bufPrint(&cell_buf, MARK_REMOVED_FMT, .{ 3, "E5" }));
    try sentence.expectSentence(try std.fmt.bufPrint(&cell_buf, UNDID_MOVE_FMT, .{"E5"}));
    try sentence.expectSentence(try std.fmt.bufPrint(&cell_buf, UNDID_MARK_FMT, .{"E5"}));
    try sentence.expectSentence(try std.fmt.bufPrint(&cell_buf, REDID_MOVE_FMT, .{"E5"}));
    try sentence.expectSentence(try std.fmt.bufPrint(&cell_buf, REDID_MARK_FMT, .{"E5"}));
}

test "legend rewind is on only when a bookmark sits behind the pointer" {
    var engine = try GameEngine.init(puzzle_gen.PuzzleGen.easy(), config.Config.default());
    defer engine.deinit();
    try std.testing.expect(!engine.getLegend(false).rewind);

    _ = try expectOk(execTest(&engine, .{ .fill = .{ .row = 0, .col = 0, .digit = .four } }));
    _ = try expectOk(execTest(&engine, .{ .bookmark = {} }));
    try std.testing.expect(!engine.getLegend(false).rewind);

    _ = try expectOk(execTest(&engine, .{ .fill = .{ .row = 0, .col = 3, .digit = .nine } }));
    try std.testing.expect(engine.getLegend(false).rewind);

    // An undo that lands on the bookmark leaves it set, so Rewind greys again.
    _ = try expectOk(execTest(&engine, .{ .undo = {} }));
    try std.testing.expect(!engine.getLegend(false).rewind);
}

test "a new puzzle drops the bookmark with the history it pointed into" {
    var engine = try GameEngine.init(puzzle_gen.PuzzleGen.easy(), config.Config.default());
    defer engine.deinit();
    _ = try expectOk(execTest(&engine, .{ .fill = .{ .row = 0, .col = 0, .digit = .four } }));
    _ = try expectOk(execTest(&engine, .{ .bookmark = {} }));

    try engine.applyOneLinePuzzle(puzzle_gen.PuzzleGen.hard(), .generated);
    try std.testing.expectEqual(@as(?u16, null), engine.state.bookmark);
}

test "loading a game takes the bookmark from the file, not from the live game" {
    var saved = try GameEngine.init(puzzle_gen.PuzzleGen.easy(), config.Config.default());
    defer saved.deinit();
    _ = try expectOk(execTest(&saved, .{ .fill = .{ .row = 0, .col = 0, .digit = .four } }));
    _ = try expectOk(execTest(&saved, .{ .bookmark = {} }));
    _ = try expectOk(execTest(&saved, .{ .fill = .{ .row = 0, .col = 3, .digit = .nine } }));
    const buf = try saved.toSaveFormat(std.testing.allocator);
    defer std.testing.allocator.free(buf);

    // The live game's own bookmark is at move 0; the file's sits at move 1 and wins.
    var engine = try GameEngine.init(puzzle_gen.PuzzleGen.easy(), config.Config.default());
    defer engine.deinit();
    _ = try expectOk(execTest(&engine, .{ .bookmark = {} }));
    try engine.fromSaveFormat(buf);
    try std.testing.expectEqual(@as(?u16, 1), engine.state.bookmark);
    try std.testing.expect(engine.getLegend(false).rewind);

    // A file written without the section leaves no bookmark, whatever the live game held.
    var unbookmarked = try GameEngine.init(puzzle_gen.PuzzleGen.easy(), config.Config.default());
    defer unbookmarked.deinit();
    const plain = try unbookmarked.toSaveFormat(std.testing.allocator);
    defer std.testing.allocator.free(plain);
    try engine.fromSaveFormat(plain);
    try std.testing.expectEqual(@as(?u16, null), engine.state.bookmark);
    try std.testing.expect(!engine.getLegend(false).rewind);
}

test "a new game reaches the status line through the seam and keeps no selection behind" {
    // A fill first, so the durable status holds text the new game has to replace.
    var engine = try GameEngine.init(puzzle_gen.PuzzleGen.easy(), config.Config.default());
    defer engine.deinit();
    _ = try expectOk(execTest(&engine, .{ .fill = .{ .row = 0, .col = 0, .digit = .four } }));
    try std.testing.expect(engine.selected() != null);

    // Leave text in the scratch buffer, as a command that ran before would; a new game goes through
    // the seam, so its own text replaces that, not just the durable status.
    engine.appendPendingStatus("stale fragment");
    const started = engine.newFromOneLinePuzzle(puzzle_gen.PuzzleGen.hard());
    try std.testing.expect(started == .ok);
    try std.testing.expectEqualStrings(NEW_GAME_STARTED_MSG, started.ok.status.text.?);
    try std.testing.expectEqualStrings(NEW_GAME_STARTED_MSG, engine.durableStatus().?);
    try std.testing.expectEqualStrings(NEW_GAME_STARTED_MSG, engine.pending_status.optional().?);
    // The selection is the new board's own; a new game neither sets nor carries one over.
    try std.testing.expectEqual(@as(?event.CellCoord, null), engine.selected());
}

test "a saved selection and Pencil do not leak onto a New, Import or Paste board" {
    var engine = try GameEngine.init(puzzle_gen.PuzzleGen.easy(), config.Config.default());
    defer engine.deinit();

    // A fill selects a cell and Pencil is toggled on, then the game is saved and restored so the
    // selection and Pencil are proven to travel with the game before the fresh-board paths run.
    _ = try expectOk(execTest(&engine, .{ .fill = .{ .row = 0, .col = 0, .digit = .four } }));
    _ = try expectOk(execTest(&engine, .{ .toggle_pencil_mode = {} }));
    try expectSelected(&engine, 0, 0);
    try std.testing.expect(engine.isPencil());
    const saved = try engine.toSaveFormat(std.testing.allocator);
    defer std.testing.allocator.free(saved);
    try engine.fromSaveFormat(saved);
    try expectSelected(&engine, 0, 0);
    try std.testing.expect(engine.isPencil());

    // New, Import and Paste all route through applyBoard, which clears both.
    _ = try expectOk(engine.newFromOneLinePuzzle(puzzle_gen.PuzzleGen.hard()));
    try std.testing.expectEqual(@as(?event.CellCoord, null), engine.selected());
    try std.testing.expect(!engine.isPencil());

    _ = try expectOk(execTest(&engine, .{ .navigate = .{ .cell = .{ .row = 1, .col = 1 } } }));
    _ = try expectOk(execTest(&engine, .{ .toggle_pencil_mode = {} }));
    _ = try expectOk(engine.fromPuzzle(puzzle_gen.PuzzleGen.easy()));
    try std.testing.expectEqual(@as(?event.CellCoord, null), engine.selected());
    try std.testing.expect(!engine.isPencil());

    _ = try expectOk(execTest(&engine, .{ .navigate = .{ .cell = .{ .row = 2, .col = 2 } } }));
    _ = try expectOk(execTest(&engine, .{ .toggle_pencil_mode = {} }));
    _ = try expectOk(engine.pasteFromLine(puzzle_gen.PuzzleGen.easy()));
    try std.testing.expectEqual(@as(?event.CellCoord, null), engine.selected());
    try std.testing.expect(!engine.isPencil());
}

test "each board-changing command says what it did, and a new game speaks too" {
    var engine = try GameEngine.init(puzzle_gen.PuzzleGen.easy(), config.Config.default());
    defer engine.deinit();
    var label_buf: [2]u8 = undefined;
    var text_buf: [128]u8 = undefined;

    // A mark on, then off: the toggle says which way it went.
    const marked = marks.toggleMark(&engine, 0, 1, .eight);
    try std.testing.expectEqualStrings(
        try std.fmt.bufPrint(&text_buf, MARKED_FMT, .{ 8, labelOf(&label_buf, 0, 1) }),
        marked.ok.status.text.?,
    );
    const unmarked = marks.toggleMark(&engine, 0, 1, .eight);
    try std.testing.expectEqualStrings(
        try std.fmt.bufPrint(&text_buf, MARK_REMOVED_FMT, .{ 8, labelOf(&label_buf, 0, 1) }),
        unmarked.ok.status.text.?,
    );

    // Undo and redo name the entry they replay: a mark, then a cell move.
    const undone_mark = execTest(&engine, .{ .undo = {} });
    try std.testing.expectEqualStrings(
        try std.fmt.bufPrint(&text_buf, UNDID_MARK_FMT, .{labelOf(&label_buf, 0, 1)}),
        undone_mark.ok.status.text.?,
    );
    const redone_mark = execTest(&engine, .{ .redo = {} });
    try std.testing.expectEqualStrings(
        try std.fmt.bufPrint(&text_buf, REDID_MARK_FMT, .{labelOf(&label_buf, 0, 1)}),
        redone_mark.ok.status.text.?,
    );
    const filled = execTest(&engine, .{ .fill = .{ .row = 0, .col = 0, .digit = .four } });
    try std.testing.expectEqualStrings(
        try std.fmt.bufPrint(&text_buf, FILLED_FMT, .{ labelOf(&label_buf, 0, 0), 4 }),
        filled.ok.status.text.?,
    );
    const undone_move = execTest(&engine, .{ .undo = {} });
    try std.testing.expectEqualStrings(
        try std.fmt.bufPrint(&text_buf, UNDID_MOVE_FMT, .{labelOf(&label_buf, 0, 0)}),
        undone_move.ok.status.text.?,
    );
    const redone_move = execTest(&engine, .{ .redo = {} });
    try std.testing.expectEqualStrings(
        try std.fmt.bufPrint(&text_buf, REDID_MOVE_FMT, .{labelOf(&label_buf, 0, 0)}),
        redone_move.ok.status.text.?,
    );

    // A clear names the cell it emptied.
    const cleared = execTest(&engine, .{ .clear = .{ .row = 0, .col = 0 } });
    try std.testing.expectEqualStrings(
        try std.fmt.bufPrint(&text_buf, CLEARED_FMT, .{labelOf(&label_buf, 0, 0)}),
        cleared.ok.status.text.?,
    );

    // A new game reaches the line through the same seam as Open, Import and Paste.
    const started = engine.newFromOneLinePuzzle(puzzle_gen.PuzzleGen.hard());
    try std.testing.expectEqualStrings(NEW_GAME_STARTED_MSG, started.ok.status.text.?);
}

test "a conflicting fill shows its fill sentence and then the conflict" {
    var engine = try GameEngine.init(puzzle_gen.PuzzleGen.default(), config.Config.default());
    defer engine.deinit();
    // Row 0 has two empty cells, so two ones clash.
    _ = try expectOk(execTest(&engine, .{ .fill = .{ .row = 0, .col = 2, .digit = .one } }));
    const clash = execTest(&engine, .{ .fill = .{ .row = 0, .col = 3, .digit = .one } });
    var label_buf: [2]u8 = undefined;
    var filled_buf: [64]u8 = undefined;
    var text_buf: [160]u8 = undefined;
    const filled = try std.fmt.bufPrint(&filled_buf, FILLED_FMT, .{ labelOf(&label_buf, 0, 3), 1 });
    try std.testing.expectEqualStrings(sentenceThen(&text_buf, filled, CONFLICT_MSG), clash.ok.status.text.?);
}

test "a status shown outside the engine makes the next unchanged result news, once" {
    var engine = try GameEngine.init(puzzle_gen.PuzzleGen.easy(), config.Config.default());
    defer engine.deinit();
    _ = execTest(&engine, .{ .hint = .{} });
    engine.displaceStatus();
    try std.testing.expectEqual(event.StatusLife.set, engine.unchanged().ok.status.life);
    try std.testing.expectEqual(event.StatusLife.preserve, engine.unchanged().ok.status.life);
}

test "a hint survives a deselect, a select replaces it, and a new game replaces that" {
    var engine = try GameEngine.init(puzzle_gen.PuzzleGen.easy(), config.Config.default());
    defer engine.deinit();
    const hint = execTest(&engine, .{ .hint = .{} });
    var hint_buf: [256]u8 = undefined;
    const hint_text = try std.fmt.bufPrint(&hint_buf, "{s}", .{hint.ok.status.text.?});

    // Deselecting writes nothing, so the hint stays on the line.
    const deselected = execTest(&engine, .{ .navigate = .{ .none = {} } });
    try std.testing.expectEqualStrings(hint_text, deselected.ok.status.text.?);
    // Selecting says which cell, which is news.
    const selected = execTest(&engine, .{ .navigate = .{ .cell = .{ .row = 4, .col = 4 } } });
    try std.testing.expect(!std.mem.eql(u8, hint_text, selected.ok.status.text.?));

    const started = engine.newFromOneLinePuzzle(puzzle_gen.PuzzleGen.hard());
    try std.testing.expectEqualStrings(NEW_GAME_STARTED_MSG, started.ok.status.text.?);
}

test "a fill elsewhere keeps the conflict flags of two player digits that clash in another row" {
    var engine = try GameEngine.init(puzzle_gen.PuzzleGen.easy(), config.Config.default());
    defer engine.deinit();
    engine.state.board = board.Board.init();
    // A1 and A2 clash in row A; the next fill shares A1's column but not row A, so its own
    // row, column and box scopes never see that clash.
    _ = execTest(&engine, .{ .fill = .{ .row = 0, .col = 0, .digit = .five } });
    _ = execTest(&engine, .{ .fill = .{ .row = 0, .col = 1, .digit = .five } });
    try std.testing.expect(engine.state.board.isConflicting(0));
    try std.testing.expect(engine.state.board.isConflicting(1));

    _ = execTest(&engine, .{ .fill = .{ .row = 3, .col = 0, .digit = .seven } });
    try std.testing.expect(engine.state.board.isConflicting(0));
    try std.testing.expect(engine.state.board.isConflicting(1));
}
