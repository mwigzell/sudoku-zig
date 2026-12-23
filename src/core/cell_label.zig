//! Cell label — the words a screen reader speaks for one board cell, so no front end words it.

// Cell coordinates, the board's mark set, and the writer the label goes to.
const std = @import("std");
const board = @import("board/board.zig");

/// A cell's position and value: column letter and row number, then the digit ("B3, 5").
pub const FILLED_FMT = "{s}, {d}";
/// A cell's position when it holds no digit ("B3, empty").
pub const EMPTY_FMT = "{s}, empty";
/// A puzzle clue.
pub const GIVEN_TEXT = "given";
/// A digit that repeats in its row, column or box.
pub const CONFLICT_TEXT = "conflict";
/// The cell holding the selection.
pub const SELECTED_TEXT = "selected";
/// A cell shaded as part of the selected cell's row, column and box.
pub const IN_REGION_TEXT = "in region";
/// A cell holding the hilighted digit.
pub const HILIGHTED_TEXT = "highlighted";
/// Leads the digits a cell shows as marks ("candidates 1 4 7").
pub const CANDIDATES_PREFIX = "candidates";
/// Separates a label's parts.
const PART_SEPARATOR = ", ";
/// Separates the digits after `CANDIDATES_PREFIX`.
const DIGIT_SEPARATOR = " ";

/// What a cell shows, as one value: the facts its label states.
pub const CellFacts = struct {
    /// Row, 0 at the top.
    row: u4,
    /// Column, 0 at the left.
    col: u4,
    /// The digit, 0 when the cell is empty.
    value: u8,
    /// Puzzle clue.
    given: bool,
    /// Repeats a digit in its row, column or box.
    conflict: bool,
    /// Holds the selection.
    selected: bool,
    /// Shaded as part of the selected cell's region.
    in_region: bool,
    /// Holds the hilighted digit.
    hilight: bool,
    /// The marks the cell draws: bit `k` set when digit `k + 1` shows.
    marks: board.MarkSet,
};

/// Write the label for `facts` to `w`: position and value, then each state that applies in a fixed
/// order (given, conflict, selected, in region, highlighted), then the candidates when marks show.
pub fn write(w: *std.Io.Writer, facts: CellFacts) std.Io.Writer.Error!void {
    var position: [2]u8 = undefined;
    const name = board.formatCellLabel(&position, facts.row, facts.col);
    if (facts.value == 0) {
        try w.print(EMPTY_FMT, .{name});
    } else {
        try w.print(FILLED_FMT, .{ name, facts.value });
    }
    const states = [_]struct { on: bool, text: []const u8 }{
        .{ .on = facts.given, .text = GIVEN_TEXT },
        .{ .on = facts.conflict, .text = CONFLICT_TEXT },
        .{ .on = facts.selected, .text = SELECTED_TEXT },
        .{ .on = facts.in_region, .text = IN_REGION_TEXT },
        .{ .on = facts.hilight, .text = HILIGHTED_TEXT },
    };
    for (states) |state| {
        if (!state.on) continue;
        try w.writeAll(PART_SEPARATOR);
        try w.writeAll(state.text);
    }
    if (facts.marks != 0) try writeCandidates(w, facts.marks);
}

/// ", candidates 1 4 7": the marked digits, ascending.
fn writeCandidates(w: *std.Io.Writer, marks: board.MarkSet) std.Io.Writer.Error!void {
    try w.writeAll(PART_SEPARATOR);
    try w.writeAll(CANDIDATES_PREFIX);
    for (0..board.DIMENSION_SIZE) |k| {
        if (marks & (@as(board.MarkSet, 1) << @intCast(k)) == 0) continue;
        try w.writeAll(DIGIT_SEPARATOR);
        try w.print("{d}", .{k + 1});
    }
}

/// A plain empty cell: the facts tests start from and change one field of.
fn blank(row: u4, col: u4) CellFacts {
    return .{
        .row = row,
        .col = col,
        .value = 0,
        .given = false,
        .conflict = false,
        .selected = false,
        .in_region = false,
        .hilight = false,
        .marks = 0,
    };
}

fn expectLabel(expected: []const u8, facts: CellFacts) !void {
    var buf: [128]u8 = undefined;
    var w = std.Io.Writer.fixed(&buf);
    try write(&w, facts);
    try std.testing.expectEqualStrings(expected, w.buffered());
}

test "an empty cell names its position and that it is empty" {
    try expectLabel("B3, empty", blank(2, 1));
}

test "a filled cell names its digit" {
    var facts = blank(0, 0);
    facts.value = 5;
    try expectLabel("A1, 5", facts);
}

test "every state that applies follows, in the fixed order" {
    var facts = blank(2, 1);
    facts.value = 5;
    facts.given = true;
    facts.conflict = true;
    facts.selected = true;
    facts.in_region = true;
    facts.hilight = true;
    try expectLabel("B3, 5, given, conflict, selected, in region, highlighted", facts);
}

test "an empty cell with marks lists them ascending" {
    var facts = blank(2, 1);
    facts.marks = 0b001001001;
    try expectLabel("B3, empty, candidates 1 4 7", facts);
}

test "a state and candidates share one label" {
    var facts = blank(8, 8);
    facts.selected = true;
    facts.marks = 1 << 8;
    try expectLabel("I9, empty, selected, candidates 9", facts);
}
