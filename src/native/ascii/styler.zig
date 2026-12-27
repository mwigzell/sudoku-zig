const cell = @import("../../core/board/cell.zig");
const board = @import("../../core/board/board.zig");
const snapshot_mod = @import("../../core/snapshot.zig");
const std = @import("std");

/// Core's snapshot: the board plus the selected cell and its region.
const GameSnapshot = snapshot_mod.GameSnapshot;

// ---------------------------------------------------------------------------
/// Plain styler — the large board's lines with no escapes.
pub const PlainStyler = struct {
    /// No escapes: the plain styler shows no shade before a lit legend entry.
    pub const TOGGLE_ON = "";
    /// No escapes: nothing to switch off after a lit legend entry.
    pub const TOGGLE_OFF = "";

    /// One text line of board row `row_idx` in the large board (the marks core draws).
    pub fn formatLargeLine(self: *PlainStyler, row_idx: usize, line: usize, frame: GameSnapshot, buf: []u8) ![]u8 {
        _ = self;
        const drawn = frame.drawnMarks();
        return largeLine(row_idx, line, frame, &drawn, false, buf);
    }
};

// ============================================================================
/// ANSI constants — Dim ON (givens) / Reset
const DIM_ON = "\x1b[2m";
const CONFLICT_ON = "\x1b[7m";
const RESET = "\x1b[0m";
/// Back to the default background, keeping the foreground.
const BACKGROUND_OFF = "\x1b[49m";

// Background greys on the 256-colour ramp (232 darkest … 255 lightest).
/// The selected cell's row, column and box.
const GREY_REGION: u8 = 238;
/// The selected cell, lighter than its region.
const GREY_SELECTED: u8 = 242;

fn background(comptime grey: u8) []const u8 {
    return std.fmt.comptimePrint("\x1b[48;5;{d}m", .{grey});
}

/// Foreground of a pencil mark: a muted cyan, readable on every background and unlike a
/// player's digit (default) or a given (dim).
const MARK_ON = "\x1b[38;5;109m";
/// Back to the default foreground, keeping the cell's background.
const MARK_OFF = "\x1b[39m";

/// Background of the selected cell's region.
pub const REGION_ON = background(GREY_REGION);
/// Background of the selected cell.
pub const SELECT_ON = background(GREY_SELECTED);
/// Background of a cell holding the hilighted digit: an olive tint, unlike the greys of the region.
pub const HILIGHT_ON = "\x1b[48;5;58m";
/// Foreground of a hilighted digit: bright yellow, readable on every background.
const HILIGHT_FG = "\x1b[38;5;227m";

/// Is (row, col) shaded as the selected cell? Always, as on web and Android; Show Region only
/// adds the region around it.
fn shadesSelected(frame: GameSnapshot, row: u4, col: u4) bool {
    return frame.isSelected(row, col);
}

/// What shades one cell besides its own value: the selected cell's region, the selection
/// itself, and Hilight Digit. Core decides each; the styler only colours them.
const Shading = struct {
    region: bool,
    selected: bool,
    hilight: bool,

    /// The background code: the selection wins over the region, and both over the hilight.
    fn background(self: Shading) []const u8 {
        if (self.selected) return SELECT_ON;
        if (self.region) return REGION_ON;
        if (self.hilight) return HILIGHT_ON;
        return "";
    }

    /// The shading of the cell at (row, col) in `frame`.
    fn at(frame: GameSnapshot, row: u4, col: u4) Shading {
        return .{
            .region = frame.inRegion(row, col),
            .selected = shadesSelected(frame, row, col),
            .hilight = frame.isHilighted(row, col),
        };
    }
};

// ---------------------------------------------------------------------------
/// The large board, drawn while pencil marks are shown: each cell is a block of
/// LARGE_CELL_LINES lines of LARGE_CELL_COLS columns holding its 3×3 marks.
pub const LARGE_CELL_LINES = board.BOX_DIMENSION;
/// Columns of a large cell: a space, one slot per mark on the line, a space.
pub const LARGE_CELL_COLS = board.BOX_DIMENSION + 2;
/// An unset mark's slot on the plain board, where marks have no colour to tell them from digits.
const UNSET_MARK = "·";
/// An unset mark's slot on the styled board, where marks are coloured.
const UNSET_MARK_STYLED = " ";
/// Bytes of the longest slot: an unset `·`, or a coloured mark.
const LARGE_SLOT_MAX = @max(UNSET_MARK.len, MARK_ON.len + 1 + MARK_OFF.len);
/// Bytes of one line of a large cell's text.
const LARGE_CELL_TEXT_MAX = 2 + @as(usize, board.BOX_DIMENSION) * LARGE_SLOT_MAX;

/// Line `line` of the cell at (row, col): the `marks` core draws there, for that line of the 3×3
/// grid; when `styled` a mark is coloured and an unset one blank, when plain an unset one is `·`.
/// A filled cell shows only its digit, in the middle of the middle line.
fn largeCellText(view: board.Board.BoardView, marks: board.MarkSet, row: u4, col: u4, line: usize, styled: bool, out: *[LARGE_CELL_TEXT_MAX]u8) []const u8 {
    const unset = if (styled) UNSET_MARK_STYLED else UNSET_MARK;
    const value = view.get(row, col);
    if (value != .zero) {
        const shown: u8 = if (line == LARGE_CELL_LINES / 2) cell.displayChar(value) else ' ';
        return std.fmt.bufPrint(out, "  {c}  ", .{shown}) catch unreachable;
    }
    var len: usize = 0;
    out[len] = ' ';
    len += 1;
    for (0..board.BOX_DIMENSION) |slot| {
        const plane = line * board.BOX_DIMENSION + slot;
        if (marks & (@as(board.MarkSet, 1) << @intCast(plane)) != 0) {
            const digit = '1' + @as(u8, @intCast(plane));
            const written = if (styled)
                std.fmt.bufPrint(out[len..], MARK_ON ++ "{c}" ++ MARK_OFF, .{digit}) catch unreachable
            else
                std.fmt.bufPrint(out[len..], "{c}", .{digit}) catch unreachable;
            len += written.len;
        } else {
            @memcpy(out[len..][0..unset.len], unset);
            len += unset.len;
        }
    }
    out[len] = ' ';
    return out[0 .. len + 1];
}

/// Bytes of the longest style prefix: a background, the hilight foreground and dim.
const STYLE_MAX = SELECT_ON.len + HILIGHT_FG.len + DIM_ON.len;
/// ANSI codes for a whole large cell: a conflicting entry is reversed,
/// otherwise the selection, region or hilight shading, a hilighted digit's foreground, and
/// givens dimmed. The result lives in `out`.
fn largeCellStyle(frame: GameSnapshot, row: u4, col: u4, out: *[STYLE_MAX]u8) []const u8 {
    const view = frame.board;
    const value = view.get(row, col);
    const given = view.isGiven(row, col) and value != .zero;
    if (!given and value != .zero and view.isConflictingRowCol(row, col)) return CONFLICT_ON;
    const shading = Shading.at(frame, row, col);
    var w: std.Io.Writer = .fixed(out);
    // The writer's buffer holds the longest prefix, so these writes cannot run out of room.
    w.writeAll(shading.background()) catch unreachable;
    if (shading.hilight) w.writeAll(HILIGHT_FG) catch unreachable;
    if (given) w.writeAll(DIM_ON) catch unreachable;
    return w.buffered();
}

/// Bytes the longest large-board line can take: the row prefix, nine cells each with every
/// style, its text and the reset, the box borders and the newline.
pub const LARGE_LINE_MAX = LINE_PREFIX_MAX + 9 * (STYLE_MAX + LARGE_CELL_TEXT_MAX + RESET.len) +
    3 * BORDER.len + 1;
/// Bytes of a row prefix: a row number and the border, or a space and the border.
const LINE_PREFIX_MAX = 1 + BORDER.len;
/// The vertical box border, as drawn.
const BORDER = "│";

/// One text line of board row `row_idx` in the large board; the row number sits on the
/// middle line. `drawn` is core's `GameSnapshot.drawnMarks`; `styled` adds the ANSI cell styling.
fn largeLine(row_idx: usize, line: usize, frame: GameSnapshot, drawn: []const board.MarkSet, styled: bool, buf: []u8) ![]u8 {
    var w: std.Io.Writer = .fixed(buf);
    const row: u4 = @intCast(row_idx);
    if (line == LARGE_CELL_LINES / 2) try w.print("{d}│", .{row_idx + 1}) else try w.writeAll(" │");
    for (0..board.DIMENSION_SIZE) |c| {
        const col: u4 = @intCast(c);
        var text_buf: [LARGE_CELL_TEXT_MAX]u8 = undefined;
        var style_buf: [STYLE_MAX]u8 = undefined;
        const style = if (styled) largeCellStyle(frame, row, col, &style_buf) else "";
        try w.writeAll(style);
        try w.writeAll(largeCellText(frame.board, drawn[@as(usize, @intCast(row)) * board.DIMENSION_SIZE + c], row, col, line, styled, &text_buf));
        if (style.len > 0) try w.writeAll(RESET);
        if (c % board.BOX_DIMENSION == board.BOX_DIMENSION - 1) try w.writeAll("│");
    }
    try w.writeAll("\n");
    return w.buffered();
}

test "large board: a marked empty cell shows its marks in place, a filled cell only its digit" {
    var b = board.Board.init();
    b.toggleMark(0, 0, .one);
    b.toggleMark(0, 0, .five);
    b.toggleMark(0, 0, .nine);
    try b.setCell(0, 1, .seven);
    const view = b.asView();
    var buf: [512]u8 = undefined;
    var plain = PlainStyler{};
    const empty_box = " ···  ···  ··· │";
    try std.testing.expectEqualStrings(
        " │ 1··       ··· │" ++ empty_box ++ empty_box ++ "\n",
        try plain.formatLargeLine(0, 0, .{ .board = view }, &buf),
    );
    try std.testing.expectEqualStrings(
        "1│ ·5·   7   ··· │" ++ empty_box ++ empty_box ++ "\n",
        try plain.formatLargeLine(0, 1, .{ .board = view }, &buf),
    );
}

// ---------------------------------------------------------------------------
/// AnsiStyler — the large board's lines with ANSI shading, dimming and mark colours.
pub const AnsiStyler = struct {
    /// Written before a legend entry whose toggle is on: the selected cell's grey.
    pub const TOGGLE_ON = SELECT_ON;
    /// Back to the default background after that entry.
    pub const TOGGLE_OFF = BACKGROUND_OFF;

    /// One text line of board row `row_idx` in the large board, styled like formatRow's cells.
    pub fn formatLargeLine(self: *AnsiStyler, row_idx: usize, line: usize, frame: GameSnapshot, buf: []u8) ![]u8 {
        _ = self;
        const drawn = frame.drawnMarks();
        return largeLine(row_idx, line, frame, &drawn, true, buf);
    }
};

// ============================================================================
// Tests — AnsiStyler wraps given digits in dim CSI codes
// ---------------------------------------------------------------------------

test "AnsiStyler wraps given digits in dim CSI codes" {
    var givens_row = [_]u8{
        5, 3, 0, 0, 7, 0, 0, 0, 0,
    };
    var rest: [72]u8 = undefined;
    @memset(&rest, 0);

    var flat: [81]u8 = undefined;
    @memcpy(flat[0..9], &givens_row);
    @memcpy(flat[9..], &rest);

    var b = try board.fromFlat(flat, .{});
    const view = b.asView();

    var buf: [1024]u8 = undefined;
    var styler = AnsiStyler{};
    const line = try styler.formatLargeLine(0, 1, .{ .board = view }, &buf);

    const dim_count = std.mem.count(u8, line, DIM_ON);
    const reset_count = std.mem.count(u8, line, RESET);
    try std.testing.expectEqual(@as(usize, 3), dim_count);
    try std.testing.expectEqual(@as(usize, 3), reset_count);
}

// Conflicts live in board.conflict_bits which is accessible via Board.isConflicting(idx).
// BoardView will need isConflictingRowCol(row, col) to expose that through the read-only seam.

test "AnsiStyler: conflicting non-given cell gets distinct ANSI wrapping" {
    var b = board.Board.init();
    // Put same digit in two non-given cells on row 0 -> conflict
    try b.setCell(0, 1, .five); // index 1
    try b.setCell(0, 5, .five); // index 5 — duplicates with index 1
    b.validate();
    const view = b.asView();

    var buf: [1024]u8 = undefined;
    var styler = AnsiStyler{};
    const line = try styler.formatLargeLine(0, 1, .{ .board = view }, &buf);

    // Row 0 should contain reverse-video (CONFLICT_ON) markers for the conflicting cells.
    const conflict_count = std.mem.count(u8, line, CONFLICT_ON);
    try std.testing.expectEqual(@as(usize, 2), conflict_count);
}

const conflict = @import("../../core/board/conflict.zig");

test "AnsiStyler: peer region cells get region background when selection set" {
    var b = board.Board.init();
    const view = b.asView();
    const frame = GameSnapshot{ .board = view, .selected = .{ .row = 4, .col = 4 }, .region = conflict.unitsMask(4, 4) };

    var buf: [1024]u8 = undefined;
    var ansi = AnsiStyler{};
    const line = try ansi.formatLargeLine(4, 1, frame, &buf);

    const region_count = std.mem.count(u8, line, REGION_ON);
    try std.testing.expect(region_count >= 5);
    const select_count = std.mem.count(u8, line, SELECT_ON);
    try std.testing.expectEqual(@as(usize, 1), select_count);
}

/// A board with a 7 in A1 and C1 and a conflict-free 3 in B1, hilighting 7.
fn hilightBoard() !board.Board {
    var b = board.Board.init();
    try b.setCell(0, 0, .seven);
    try b.setCell(0, 2, .seven);
    try b.setCell(0, 1, .three);
    return b;
}

test "AnsiStyler: hilighted digits get the hilight background and foreground, other cells none" {
    var b = try hilightBoard();
    _ = b.hilightDigit(.seven);
    // Conflict flags are not refreshed, so the sevens draw as plain player digits.
    const frame = GameSnapshot{ .board = b.asView() };
    var buf: [1024]u8 = undefined;
    var ansi = AnsiStyler{};
    const line = try ansi.formatLargeLine(0, 1, frame, &buf);
    try std.testing.expectEqual(@as(usize, 2), std.mem.count(u8, line, HILIGHT_ON));
    try std.testing.expectEqual(@as(usize, 2), std.mem.count(u8, line, HILIGHT_FG));
    b.clearHilight();
    const none = try ansi.formatLargeLine(0, 1, .{ .board = b.asView() }, &buf);
    try std.testing.expectEqual(@as(usize, 0), std.mem.count(u8, none, HILIGHT_ON));
}

test "AnsiStyler: the selection shade covers the hilight tint, the digit keeps its hilight foreground" {
    var b = try hilightBoard();
    _ = b.hilightDigit(.seven);
    const frame = GameSnapshot{
        .board = b.asView(),
        .selected = .{ .row = 0, .col = 0 },
        .region = conflict.unitsMask(0, 0),
    };
    var buf: [1024]u8 = undefined;
    var ansi = AnsiStyler{};
    const line = try ansi.formatLargeLine(0, 1, frame, &buf);
    try std.testing.expectEqual(@as(usize, 1), std.mem.count(u8, line, SELECT_ON));
    try std.testing.expectEqual(@as(usize, 0), std.mem.count(u8, line, HILIGHT_ON));
    try std.testing.expectEqual(@as(usize, 2), std.mem.count(u8, line, HILIGHT_FG));
}

test "large board, styled: hilighted cells carry the hilight style" {
    var b = try hilightBoard();
    _ = b.hilightDigit(.seven);
    const frame = GameSnapshot{ .board = b.asView() };
    var buf: [1024]u8 = undefined;
    var ansi = AnsiStyler{};
    const top = try ansi.formatLargeLine(0, 0, frame, &buf);
    try std.testing.expectEqual(@as(usize, 2), std.mem.count(u8, top, HILIGHT_ON));
}

test "the region and selected-cell greys are clearly apart, the selected cell lighter" {
    // Ramp steps that keep two neighbouring greys clearly apart.
    const min_step = 3;
    try std.testing.expect(GREY_SELECTED - GREY_REGION >= min_step);
}

test "large board, styled, Show Region off: only the selected cell is shaded" {
    var b = board.Board.init();
    const frame = GameSnapshot{ .board = b.asView(), .selected = .{ .row = 0, .col = 0 } };
    var buf: [1024]u8 = undefined;
    var ansi = AnsiStyler{};
    const top = try ansi.formatLargeLine(0, 0, frame, &buf);
    try std.testing.expect(std.mem.count(u8, top, SELECT_ON) > 0);
    try std.testing.expectEqual(@as(usize, 0), std.mem.count(u8, top, REGION_ON));
}

test "large board, styled: marks in their own colour, no dots, empty and filled cells unshaded outside the region" {
    var b = board.Board.init();
    b.toggleMark(0, 0, .one);
    try b.setCell(0, 1, .seven);
    // Auto Pencil is off in this frame, so core draws the board's own marks.
    const frame = GameSnapshot{ .board = b.asView(), .selected = .{ .row = 4, .col = 4 }, .region = conflict.unitsMask(4, 4) };
    var buf: [1024]u8 = undefined;
    var ansi = AnsiStyler{};

    const top = try ansi.formatLargeLine(0, 0, frame, &buf);
    try std.testing.expectEqual(@as(usize, 0), std.mem.count(u8, top, UNSET_MARK));
    try std.testing.expect(std.mem.startsWith(u8, top, " │ " ++ MARK_ON ++ "1" ++ MARK_OFF ++ "   " ++ "     "));
    try std.testing.expectEqual(@as(usize, 1), std.mem.count(u8, top, REGION_ON));

    const middle = try ansi.formatLargeLine(0, 1, frame, &buf);
    try std.testing.expect(std.mem.indexOf(u8, middle, "  7  ") != null);
    try std.testing.expectEqual(@as(usize, 0), std.mem.count(u8, middle, MARK_ON));

    const selected_row = try ansi.formatLargeLine(4, 0, frame, &buf);
    try std.testing.expectEqual(@as(usize, 1), std.mem.count(u8, selected_row, SELECT_ON));
    try std.testing.expectEqual(@as(usize, 8), std.mem.count(u8, selected_row, REGION_ON));
}

test "AnsiStyler: given cell takes precedence over conflict styling" {
    var flat: [81]u8 = undefined;
    @memset(&flat, 0);
    // Row 0: givens at col 0 and col 5 both with value 5 — they conflict but are givens.
    flat[0] = 5; // row 0, col 0 — given
    flat[5] = 5; // row 0, col 5 — given (conflicts with col 0)

    var b = try board.fromFlat(flat, .{});
    b.validate();

    // Both should be flagged as conflicting by Board.
    try std.testing.expect(b.isConflicting(0));
    try std.testing.expect(b.isConflicting(5));

    const view = b.asView();
    var buf: [1024]u8 = undefined;
    var styler = AnsiStyler{};
    const line = try styler.formatLargeLine(0, 1, .{ .board = view }, &buf);

    // Since both cells are givens, they should be styled with DIM_ON (not CONFLICT_ON).
    const dim_count = std.mem.count(u8, line, DIM_ON);
    try std.testing.expectEqual(@as(usize, 2), dim_count);

    // No conflict markers — given-cell styling takes precedence.
    const conflict_count = std.mem.count(u8, line, CONFLICT_ON);
    try std.testing.expectEqual(@as(usize, 0), conflict_count);
}
