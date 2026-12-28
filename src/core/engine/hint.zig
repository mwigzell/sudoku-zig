// hint.zig — solver-backed hint: one solve, the hint as a sentence on `.ok.status`, display-only.

const std = @import("std");
const game_engine = @import("game_engine.zig");
const command = @import("../command.zig");
const board = @import("../board/board.zig");
const cell = @import("../board/cell.zig");
const solver = @import("../solver.zig");
const hint_logic = @import("hint_logic.zig");

pub const no_solution_msg = "There is no solution from here. Try Undo.";
pub const load_no_solution_msg = "This puzzle has no solution.";
/// Follows the Solvability Warning when core knows the fill that killed the board; `{s}` is its cell.
pub const DEAD_FILL_FMT = "It stopped being solvable at the fill in {s}.";
pub const puzzle_complete_msg = "The puzzle is complete.";
/// Targeted hint when the board has no solution; `{s}` is the cell.
pub const NO_SOLUTION_AT_FMT = "{s} has no solution from here. Try Undo.";
/// Hint for a cell whose digit matches the solution; `{c}` is the digit, `{s}` the cell.
pub const CONSISTENT_FMT = "The {c} in {s} is right.";
/// Hint for a cell whose digit is wrong: cell, solution digit, played digit.
pub const BLOCKER_FMT = "{s} should be {c}, not {c}.";
/// Ends every reasoned hint: the technique's Help entry is what Help lists first next.
const SEE_HELP = " See Help.";
/// Hint for an empty cell no logical step explains: cell, solution digit.
pub const SOLVE_FMT = "{s} takes {c}: by solve.";
/// Hint for a cell with one candidate: cell, digit.
pub const NAKED_SINGLE_FMT = "{s} takes {c}: the only candidate in that cell." ++ SEE_HELP;
/// Hint for the only cell in its row that takes the digit: cell, digit, digit, the row number as the cell label writes it.
pub const HIDDEN_ROW_FMT = "{s} takes {c}: the only place for {c} in row {c}." ++ SEE_HELP;
/// Hint for the only cell in its column that takes the digit: cell, digit, digit, the column letter as the cell label writes it.
pub const HIDDEN_COL_FMT = "{s} takes {c}: the only place for {c} in column {c}." ++ SEE_HELP;
/// Hint for the only cell in its box that takes the digit: cell, digit, digit.
pub const HIDDEN_BOX_FMT = "{s} takes {c}: the only place for {c} in that box." ++ SEE_HELP;

/// The words every no-solution sentence above shares.
const NO_SOLUTION_PHRASE = "no solution";

/// Does `status` carry one of the no-solution sentences (the Solvability Warning or a hint's)?
pub fn mentionsNoSolution(status: []const u8) bool {
    return std.mem.indexOf(u8, status, NO_SOLUTION_PHRASE) != null;
}

/// Append a no-solution sentence after a probe finds no completion (`.ok.status` fragment).
pub fn appendNoSolutionMsg(engine: *game_engine.GameEngine, sentence: []const u8) void {
    engine.appendPendingStatus(sentence);
}

/// The no-solution sentence, naming the cell when the hint targeted one.
fn appendNoSolutionFor(engine: *game_engine.GameEngine, hint: command.HintData) void {
    if (hint.row != null and hint.col != null) {
        var label: [2]u8 = undefined;
        engine.appendPendingStatusFmt(NO_SOLUTION_AT_FMT, .{board.formatCellLabel(&label, hint.row.?, hint.col.?)});
    } else {
        appendNoSolutionMsg(engine, no_solution_msg);
    }
}

/// One above the maximum candidate count (9); empty cells never exceed 9 options.
const candidate_count_sentinel: u8 = board.DIMENSION_SIZE + 1;

fn solutionDigitAt(solution: [81]u8, row: u4, col: u4) u8 {
    const idx = @as(usize, @intCast(row)) * board.DIMENSION_SIZE + @as(usize, @intCast(col));
    return solution[idx];
}

/// Flat solver digit (1–9) → ASCII `'1'`–`'9'` (not `{c}` on raw value — 8 is backspace).
fn flatDigitDisplay(digit: u8) u8 {
    return '0' + digit;
}

fn playerDigitChar(view: board.Board.BoardView, row: u4, col: u4) ?u8 {
    const v = view.get(row, col);
    if (v == .zero) return null;
    return cell.displayChar(v);
}

/// The sentence for a logical step: the cell, the digit and the reason it is forced.
fn appendLogicalMsg(engine: *game_engine.GameEngine, step: hint_logic.LogicalStep) void {
    var label: [2]u8 = undefined;
    const coord = board.formatCellLabel(&label, step.row, step.col);
    const digit = cell.displayChar(step.digit);
    // The sentence points at the technique's page: Help lists it first until another command replaces it.
    engine.help_subject = step.reason.helpEntryId();
    // The row number and column letter come from the label, so the sentence names them as the board does.
    switch (step.reason) {
        .naked_single => engine.appendPendingStatusFmt(NAKED_SINGLE_FMT, .{ coord, digit }),
        .hidden_single_row => engine.appendPendingStatusFmt(HIDDEN_ROW_FMT, .{ coord, digit, digit, coord[1] }),
        .hidden_single_col => engine.appendPendingStatusFmt(HIDDEN_COL_FMT, .{ coord, digit, digit, coord[0] }),
        .hidden_single_box => engine.appendPendingStatusFmt(HIDDEN_BOX_FMT, .{ coord, digit, digit }),
    }
}

fn appendTargetedMsg(
    engine: *game_engine.GameEngine,
    row: u4,
    col: u4,
    solution: [81]u8,
    view: board.Board.BoardView,
) void {
    var label: [2]u8 = undefined;
    const coord = board.formatCellLabel(&label, row, col);
    const sol_digit = flatDigitDisplay(solutionDigitAt(solution, row, col));
    if (playerDigitChar(view, row, col)) |played| {
        if (played == sol_digit) {
            engine.appendPendingStatusFmt(CONSISTENT_FMT, .{ sol_digit, coord });
        } else {
            engine.appendPendingStatusFmt(BLOCKER_FMT, .{ coord, sol_digit, played });
        }
    } else if (hint_logic.forCell(engine.state.board, row, col)) |step| {
        appendLogicalMsg(engine, step);
    } else {
        engine.appendPendingStatusFmt(SOLVE_FMT, .{ coord, sol_digit });
    }
}

fn appendEnginePickMsg(engine: *game_engine.GameEngine, solution: [81]u8) void {
    const view = engine.state.board.asView();
    var i: usize = 0;
    while (i < board.CELL_COUNT) : (i += 1) {
        const row: u4 = @intCast(@divTrunc(i, board.DIMENSION_SIZE));
        const col: u4 = @intCast(@mod(i, board.DIMENSION_SIZE));
        if (engine.state.board.isGiven(row, col)) continue;
        if (view.get(row, col) == .zero) continue;
        const sol_digit = flatDigitDisplay(solutionDigitAt(solution, row, col));
        if (playerDigitChar(view, row, col)) |played| {
            if (played != sol_digit) {
                appendTargetedMsg(engine, row, col, solution, view);
                return;
            }
        }
    }

    // No wrong digit to correct: a forced cell with the fewest candidates is the next move.
    if (hint_logic.first(engine.state.board)) |step| {
        appendLogicalMsg(engine, step);
        return;
    }

    var best_row: ?u4 = null;
    var best_col: ?u4 = null;
    var best_count: u8 = candidate_count_sentinel;
    i = 0;
    while (i < board.CELL_COUNT) : (i += 1) {
        const row: u4 = @intCast(@divTrunc(i, board.DIMENSION_SIZE));
        const col: u4 = @intCast(@mod(i, board.DIMENSION_SIZE));
        if (engine.state.board.isGiven(row, col)) continue;
        if (view.get(row, col) != .zero) continue;
        const n = solver.candidateCountForEmptyCell(&engine.state.board, row, col);
        if (n < best_count) {
            best_count = n;
            best_row = row;
            best_col = col;
        }
    }

    if (best_row == null) {
        engine.appendPendingStatus(puzzle_complete_msg);
        return;
    }
    const row = best_row.?;
    const col = best_col.?;
    appendTargetedMsg(engine, row, col, solution, view);
}

/// The hint's target, dropped when it is a given: a given is always right, so core picks the cell instead.
fn effectiveTarget(engine: *const game_engine.GameEngine, hint: command.HintData) command.HintData {
    const row = hint.row orelse return .{};
    const col = hint.col orelse return .{};
    if (engine.state.board.isGiven(row, col)) return .{};
    return hint;
}

/// Display-only hint; uses one `solver.solve` pass. `requested` names the selected cell, if any:
/// a player cell gets a hint about itself, a given or no cell gets core's pick. Returns `.ok` with the sentence on `msg`.
pub fn execute(engine: *game_engine.GameEngine, requested: command.HintData) game_engine.Event {
    const hint = effectiveTarget(engine, requested);
    const solved = solver.solve(engine.state.board) catch |err| switch (err) {
        error.Conflict => {
            appendNoSolutionFor(engine, hint);
            return engine.finishOkEvent(engine.state.board.asView(), false, null);
        },
    };
    switch (solved) {
        .none => {
            appendNoSolutionFor(engine, hint);
            return engine.finishOkEvent(engine.state.board.asView(), false, null);
        },
        .solution => |solution| {
            if (hint.row != null and hint.col != null) {
                appendTargetedMsg(engine, hint.row.?, hint.col.?, solution, engine.state.board.asView());
            } else {
                appendEnginePickMsg(engine, solution);
            }
            if (engine.pending_status.optional() == null) appendNoSolutionMsg(engine, no_solution_msg);
            return engine.finishOkEvent(engine.state.board.asView(), false, null);
        },
    }
}

// ---------------------------------------------------------------------------
// Tests
// ---------------------------------------------------------------------------

const TestCell = struct { row: u4, col: u4, idx: usize };

/// The first cell, in reading order, that `match` accepts.
fn firstCellWhere(engine: *game_engine.GameEngine, comptime match: fn (*game_engine.GameEngine, u4, u4) bool) ?TestCell {
    var idx: usize = 0;
    while (idx < board.CELL_COUNT) : (idx += 1) {
        const row: u4 = @intCast(@divTrunc(idx, board.DIMENSION_SIZE));
        const col: u4 = @intCast(@mod(idx, board.DIMENSION_SIZE));
        if (match(engine, row, col)) return .{ .row = row, .col = col, .idx = idx };
    }
    return null;
}

fn isEmptyPlayerCell(engine: *game_engine.GameEngine, row: u4, col: u4) bool {
    return !engine.state.board.isGiven(row, col) and engine.state.board.asView().get(row, col) == .zero;
}

fn isGivenCell(engine: *game_engine.GameEngine, row: u4, col: u4) bool {
    return engine.state.board.isGiven(row, col);
}

fn firstEmptyPlayerCell(engine: *game_engine.GameEngine) ?TestCell {
    return firstCellWhere(engine, isEmptyPlayerCell);
}

fn firstGivenCell(engine: *game_engine.GameEngine) ?TestCell {
    return firstCellWhere(engine, isGivenCell);
}

/// Room for any hint sentence a test copies out.
const HINT_MSG_CAP = 128;

/// The hint sentence for `hint`, copied out of the engine's reused message buffer.
fn hintMsg(engine: *game_engine.GameEngine, hint: command.HintData, buf: *[HINT_MSG_CAP]u8) ![]const u8 {
    const ev = engine.exec(command.Command{ .hint = hint });
    if (ev != .ok) return error.TestFailed;
    const msg = ev.ok.status.text orelse return error.TestFailed;
    if (msg.len > buf.len) return error.TestFailed;
    @memcpy(buf[0..msg.len], msg);
    return buf[0..msg.len];
}

test "hint: unsolvable board returns the no-solution sentence" {
    var engine = try game_engine.GameEngine.init(@import("../puzzle_gen/mod.zig").PuzzleGen.easy(), @import("../config.zig").Config.default());
    defer engine.deinit();
    engine.warn_solvability = true;
    const fill_ev = engine.exec(command.Command{
        .fill = .{ .row = 1, .col = 1, .digit = cell.CellValue.eight },
    });
    if (fill_ev != .ok) return error.TestFailed;

    const ev = engine.exec(command.Command{ .hint = .{} });
    try std.testing.expect(ev == .ok);
    const msg = ev.ok.status.text orelse return error.TestFailed;
    try std.testing.expect(std.mem.indexOf(u8, msg, "no solution") != null);
}

test "hint: targeted at a given gives the untargeted hint" {
    var engine = try game_engine.GameEngine.init(@import("../puzzle_gen/mod.zig").PuzzleGen.easy(), @import("../config.zig").Config.default());
    defer engine.deinit();
    const given = firstGivenCell(&engine) orelse return error.TestFailed;

    var untargeted_buf: [HINT_MSG_CAP]u8 = undefined;
    var targeted_buf: [HINT_MSG_CAP]u8 = undefined;
    const untargeted = try hintMsg(&engine, .{}, &untargeted_buf);
    const targeted = try hintMsg(&engine, .{ .row = given.row, .col = given.col }, &targeted_buf);
    try std.testing.expectEqualStrings(untargeted, targeted);
}

test "hint: targeted at a given on a dead board gives the untargeted no-solution sentence" {
    var engine = try game_engine.GameEngine.init(@import("../puzzle_gen/mod.zig").PuzzleGen.easy(), @import("../config.zig").Config.default());
    defer engine.deinit();
    engine.warn_solvability = true;
    const fill_ev = engine.exec(command.Command{
        .fill = .{ .row = 1, .col = 1, .digit = cell.CellValue.eight },
    });
    if (fill_ev != .ok) return error.TestFailed;
    const given = firstGivenCell(&engine) orelse return error.TestFailed;

    var buf: [HINT_MSG_CAP]u8 = undefined;
    try std.testing.expectEqualStrings(no_solution_msg, try hintMsg(&engine, .{ .row = given.row, .col = given.col }, &buf));
}

test "hint: targeted consistent sentence" {
    var engine = try game_engine.GameEngine.init(@import("../puzzle_gen/mod.zig").PuzzleGen.easy(), @import("../config.zig").Config.default());
    defer engine.deinit();

    const sr = try solver.solve(engine.state.board);
    const solution = switch (sr) {
        .solution => |s| s,
        else => return error.TestFailed,
    };
    const slot = firstEmptyPlayerCell(&engine) orelse return error.TestFailed;
    const digit = cell.rawToCellValue(solution[slot.idx]);
    const fill_ev = engine.exec(command.Command{
        .fill = .{ .row = slot.row, .col = slot.col, .digit = digit },
    });
    if (fill_ev != .ok) return error.TestFailed;

    const ev = engine.exec(command.Command{
        .hint = .{ .row = slot.row, .col = slot.col },
    });
    try std.testing.expect(ev == .ok);
    const msg = ev.ok.status.text orelse return error.TestFailed;
    var label: [2]u8 = undefined;
    var want_buf: [64]u8 = undefined;
    const want = try std.fmt.bufPrint(&want_buf, CONSISTENT_FMT, .{ flatDigitDisplay(solution[slot.idx]), board.formatCellLabel(&label, slot.row, slot.col) });
    try std.testing.expectEqualStrings(want, msg);
}

test "hint: targeted blocker sentence when completion disagrees with cell" {
    var engine = try game_engine.GameEngine.init(@import("../puzzle_gen/mod.zig").PuzzleGen.easy(), @import("../config.zig").Config.default());
    defer engine.deinit();

    const sr = try solver.solve(engine.state.board);
    var solution = switch (sr) {
        .solution => |s| s,
        else => return error.TestFailed,
    };
    const slot = firstEmptyPlayerCell(&engine) orelse return error.TestFailed;
    const played_flat = solution[slot.idx];
    const alt_flat: u8 = if (played_flat == 1) 2 else 1;
    const fill_ev = engine.exec(command.Command{
        .fill = .{ .row = slot.row, .col = slot.col, .digit = cell.rawToCellValue(played_flat) },
    });
    if (fill_ev != .ok) return error.TestFailed;

    solution[slot.idx] = alt_flat;
    engine.beginPendingStatus();
    appendTargetedMsg(&engine, slot.row, slot.col, solution, engine.state.board.asView());
    const msg = engine.pending_status.optional() orelse return error.TestFailed;
    try std.testing.expect(std.mem.indexOf(u8, msg, " should be ") != null);
    try std.testing.expect(std.mem.indexOf(u8, msg, "should be") != null);
}

test "hint: engine-pick surfaces blocker before placement" {
    var engine = try game_engine.GameEngine.init(@import("../puzzle_gen/mod.zig").PuzzleGen.easy(), @import("../config.zig").Config.default());
    defer engine.deinit();

    const sr = try solver.solve(engine.state.board);
    var solution = switch (sr) {
        .solution => |s| s,
        else => return error.TestFailed,
    };
    const slot = firstEmptyPlayerCell(&engine) orelse return error.TestFailed;
    const played_flat = solution[slot.idx];
    const alt_flat: u8 = if (played_flat == 1) 2 else 1;
    const fill_ev = engine.exec(command.Command{
        .fill = .{ .row = slot.row, .col = slot.col, .digit = cell.rawToCellValue(played_flat) },
    });
    if (fill_ev != .ok) return error.TestFailed;

    solution[slot.idx] = alt_flat;
    engine.beginPendingStatus();
    appendEnginePickMsg(&engine, solution);
    const msg = engine.pending_status.optional() orelse return error.TestFailed;
    try std.testing.expect(std.mem.indexOf(u8, msg, " should be ") != null);
    try std.testing.expect(std.mem.indexOf(u8, msg, " takes ") == null);
}

test "hint: targeted empty cell returns placement sentence" {
    var engine = try game_engine.GameEngine.init(@import("../puzzle_gen/mod.zig").PuzzleGen.easy(), @import("../config.zig").Config.default());
    defer engine.deinit();

    const ev = engine.exec(command.Command{
        .hint = .{ .row = 0, .col = 0 },
    });
    try std.testing.expect(ev == .ok);
    const msg = ev.ok.status.text orelse return error.TestFailed;
    try std.testing.expect(std.mem.indexOf(u8, msg, " takes ") != null);
    try std.testing.expect(std.mem.indexOf(u8, msg, "A1") != null);
    try std.testing.expect(msg.len > 0 and msg[0] != 0x08);
    var has_digit = false;
    for (msg) |ch| {
        if (ch >= '1' and ch <= '9') has_digit = true;
        try std.testing.expect(ch != 0x08);
    }
    try std.testing.expect(has_digit);
}

test "hint: targeted on dead board returns no-solution not blocker" {
    var engine = try game_engine.GameEngine.init(@import("../puzzle_gen/mod.zig").PuzzleGen.easy(), @import("../config.zig").Config.default());
    defer engine.deinit();
    engine.warn_solvability = true;
    const fill_ev = engine.exec(command.Command{
        .fill = .{ .row = 1, .col = 1, .digit = cell.CellValue.eight },
    });
    if (fill_ev != .ok) return error.TestFailed;

    const ev = engine.exec(command.Command{
        .hint = .{ .row = 1, .col = 1 },
    });
    try std.testing.expect(ev == .ok);
    const msg = ev.ok.status.text orelse return error.TestFailed;
    try std.testing.expect(std.mem.indexOf(u8, msg, "no solution") != null);
    try std.testing.expect(std.mem.indexOf(u8, msg, "B2") != null);
    try std.testing.expect(std.mem.indexOf(u8, msg, " should be ") == null);
}

test "hint: engine-pick on complete puzzle reports complete" {
    var engine = try game_engine.GameEngine.init(@import("../puzzle_gen/mod.zig").PuzzleGen.easy(), @import("../config.zig").Config.default());
    defer engine.deinit();
    const solved = engine.exec(command.Command{ .solve = {} });
    try std.testing.expect(solved == .ok);

    const ev = engine.exec(command.Command{ .hint = .{} });
    try std.testing.expect(ev == .ok);
    const msg = ev.ok.status.text orelse return error.TestFailed;
    try std.testing.expect(std.mem.eql(u8, msg, puzzle_complete_msg));
}

test "hint: engine-pick on solvable board returns placement" {
    var engine = try game_engine.GameEngine.init(@import("../puzzle_gen/mod.zig").PuzzleGen.easy(), @import("../config.zig").Config.default());
    defer engine.deinit();

    const ev = engine.exec(command.Command{ .hint = .{} });
    try std.testing.expect(ev == .ok);
    const msg = ev.ok.status.text orelse return error.TestFailed;
    try std.testing.expect(std.mem.indexOf(u8, msg, " takes ") != null);
}

test "fill on dead board uses no-solution hint copy only" {
    var engine = try game_engine.GameEngine.init(@import("../puzzle_gen/mod.zig").PuzzleGen.easy(), @import("../config.zig").Config.default());
    defer engine.deinit();
    engine.warn_solvability = true;

    const ev = engine.exec(command.Command{
        .fill = .{ .row = 1, .col = 1, .digit = cell.CellValue.eight },
    });
    try std.testing.expect(ev == .ok);
    const msg = ev.ok.status.text orelse return error.TestFailed;
    try std.testing.expect(std.mem.indexOf(u8, msg, "no solution") != null);
    try std.testing.expect(std.mem.indexOf(u8, msg, " should be ") == null);
    try std.testing.expect(std.mem.indexOf(u8, msg, "unsolvable") == null);
}

test "hint: targeted or engine-picked, a hint leaves every mark as it was" {
    var engine = try game_engine.GameEngine.init(@import("../puzzle_gen/mod.zig").PuzzleGen.easy(), @import("../config.zig").Config.default());
    defer engine.deinit();
    const mark_helper = @import("../../test/support/marks.zig");
    const target = firstEmptyPlayerCell(&engine) orelse return error.TestFailed;
    for ([_]cell.CellValue{ .one, .five, .nine }) |digit| {
        _ = mark_helper.toggleMark(&engine, target.row, target.col, digit);
    }
    const marks = engine.state.board.mark_bits;

    _ = engine.exec(.{ .hint = .{ .row = target.row, .col = target.col } });
    try std.testing.expectEqual(marks, engine.state.board.mark_bits);
    _ = engine.exec(.{ .hint = .{} });
    try std.testing.expectEqual(marks, engine.state.board.mark_bits);
}

/// The default puzzle's engine, the board the hint outcomes below are pinned on.
fn defaultEngine() !game_engine.GameEngine {
    const puzzles = @import("../puzzle_gen/mod.zig");
    return game_engine.GameEngine.init(puzzles.PuzzleGen.default(), @import("../config.zig").Config.default());
}

test "hint: a bare hint on the default puzzle names the cell with the fewest candidates and why" {
    var engine = try defaultEngine();
    defer engine.deinit();
    var buf: [HINT_MSG_CAP]u8 = undefined;
    var want: [HINT_MSG_CAP]u8 = undefined;
    // Row 0, column 6 (G1) has one candidate, 8, and is first among the cells that have only one.
    const expected = try std.fmt.bufPrint(&want, NAKED_SINGLE_FMT, .{ "G1", '8' });
    try std.testing.expectEqualStrings(expected, try hintMsg(&engine, .{}, &buf));
}

test "hint: a targeted cell with a hidden single in its row, column or box says which" {
    var engine = try defaultEngine();
    defer engine.deinit();
    var buf: [HINT_MSG_CAP]u8 = undefined;
    var want: [HINT_MSG_CAP]u8 = undefined;

    // C1 can only be 1 in row 1; E2 can only be 2 in column E.
    const in_row = try std.fmt.bufPrint(&want, HIDDEN_ROW_FMT, .{ "C1", '1', '1', '1' });
    try std.testing.expectEqualStrings(in_row, try hintMsg(&engine, .{ .row = 0, .col = 2 }, &buf));
    const in_col = try std.fmt.bufPrint(&want, HIDDEN_COL_FMT, .{ "E2", '2', '2', 'E' });
    try std.testing.expectEqualStrings(in_col, try hintMsg(&engine, .{ .row = 1, .col = 4 }, &buf));
}

test "hint: a targeted cell that is the only place in its box for a digit says so" {
    const line = "023000000" ++ "456000000" ++ "780000000" ++ "000000000" ++ "000000000" ++ "001000000" ++ "000000000" ++ "000000000" ++ "000000000";
    var engine = try game_engine.GameEngine.init(line, @import("../config.zig").Config.default());
    defer engine.deinit();
    var buf: [HINT_MSG_CAP]u8 = undefined;
    var want: [HINT_MSG_CAP]u8 = undefined;
    const expected = try std.fmt.bufPrint(&want, HIDDEN_BOX_FMT, .{ "A1", '1', '1' });
    try std.testing.expectEqualStrings(expected, try hintMsg(&engine, .{ .row = 0, .col = 0 }, &buf));
}

test "hint: a targeted empty cell no single explains says the digit came from the solve" {
    var engine = try defaultEngine();
    defer engine.deinit();
    const solution = (try solver.solve(engine.state.board)).solution;
    var buf: [HINT_MSG_CAP]u8 = undefined;
    var want: [HINT_MSG_CAP]u8 = undefined;
    // Row 0, column 3 (D1) is empty and has no logical step.
    const expected = try std.fmt.bufPrint(&want, SOLVE_FMT, .{ "D1", flatDigitDisplay(solution[3]) });
    try std.testing.expectEqualStrings(expected, try hintMsg(&engine, .{ .row = 0, .col = 3 }, &buf));
}

test "hint: each reason sets the Help subject to its technique's entry" {
    var buf: [HINT_MSG_CAP]u8 = undefined;
    const box_line = "023000000" ++ "456000000" ++ "780000000" ++ "000000000" ++ "000000000" ++ "001000000" ++ "000000000" ++ "000000000" ++ "000000000";
    var box_engine = try game_engine.GameEngine.init(box_line, @import("../config.zig").Config.default());
    defer box_engine.deinit();
    _ = try hintMsg(&box_engine, .{ .row = 0, .col = 0 }, &buf);
    try std.testing.expectEqualStrings("hidden_single_box", box_engine.help_subject.?);

    var engine = try defaultEngine();
    defer engine.deinit();
    _ = try hintMsg(&engine, .{}, &buf);
    try std.testing.expectEqualStrings("naked_single", engine.help_subject.?);
    _ = try hintMsg(&engine, .{ .row = 0, .col = 2 }, &buf);
    try std.testing.expectEqualStrings("hidden_single_row", engine.help_subject.?);
    _ = try hintMsg(&engine, .{ .row = 1, .col = 4 }, &buf);
    try std.testing.expectEqualStrings("hidden_single_col", engine.help_subject.?);
}

test "hint: a hint with no logical reason leaves the Help subject as it was" {
    var engine = try defaultEngine();
    defer engine.deinit();
    engine.help_subject = "play_pad";
    var buf: [HINT_MSG_CAP]u8 = undefined;
    // D1 has no logical step: the sentence comes from the solve.
    _ = try hintMsg(&engine, .{ .row = 0, .col = 3 }, &buf);
    try std.testing.expectEqualStrings("play_pad", engine.help_subject.?);
}
