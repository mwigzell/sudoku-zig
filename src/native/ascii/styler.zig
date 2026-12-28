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
    pub fn formatLargeLine(self: *PlainStyler, row_idx: usize, line: usize, snapshot: GameSnapshot, buf: []u8) ![]u8 {
        _ = self;
        return largeLine(row_idx, line, snapshot, false, buf);
    }
};

// ============================================================================
/// ANSI constants — Dim ON (givens) / Reset
const DIM_ON = "\x1b[2m";
/// Reverse video: the style of a conflicting player digit in the standard palette.
pub const CONFLICT_ON = "\x1b[7m";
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

/// The codes whose hue carries meaning: Hilight Digit and a conflict. The greys, marks and
/// dimming are the same in both palettes.
const Palette = struct {
    /// Background of a cell holding the hilighted digit.
    hilight_bg: []const u8,
    /// Foreground of a hilighted digit.
    hilight_fg: []const u8,
    /// Background of the selected cell when it holds the hilighted digit: the hilight with a light blend of the selection grey.
    hilight_selected_bg: []const u8,
    /// Style of a conflicting player digit.
    conflict: []const u8,
    /// Foreground of the `!` on the fill that killed the board.
    dead: []const u8,

    /// The standard palette: olive hilight with a yellow digit, a conflict in reverse video.
    const standard = Palette{
        .hilight_bg = HILIGHT_ON,
        .hilight_fg = HILIGHT_FG,
        .hilight_selected_bg = "\x1b[48;5;101m",
        .conflict = CONFLICT_ON,
        .dead = DEAD_RED,
    };

    /// The Color Blind palette: Wong blue hilight with a white digit, a Wong orange conflict, so
    /// the two stay apart from each other and from the selection grey by lightness as well as hue.
    /// The dead-fill `!` is Wong yellow: light where the conflict orange is dark, and no red.
    const color_blind = Palette{
        .hilight_bg = "\x1b[48;5;25m",
        .hilight_fg = "\x1b[38;5;231m",
        .hilight_selected_bg = "\x1b[48;5;67m",
        .conflict = "\x1b[48;5;166m",
        .dead = DEAD_YELLOW,
    };

    /// The palette `snapshot` asks for: the Color Blind setting in its Config picks it.
    fn of(snapshot: GameSnapshot) Palette {
        return if (snapshot.config().color_blind) color_blind else standard;
    }

    /// Bytes of the longest hilight background over both palettes.
    const HILIGHT_BG_MAX: usize = @max(
        @max(standard.hilight_bg.len, color_blind.hilight_bg.len),
        @max(standard.hilight_selected_bg.len, color_blind.hilight_selected_bg.len),
    );
    /// Bytes of the longest hilight foreground over both palettes.
    const HILIGHT_FG_MAX: usize = @max(standard.hilight_fg.len, color_blind.hilight_fg.len);
};

/// What shades one cell besides its own value: the selected cell's region, the selection
/// itself, and Hilight Digit. Core decides each; the styler only colours them.
const Shading = struct {
    region: bool,
    selected: bool,
    hilight: bool,

    /// The background code: the selection wins over the region, and both over the hilight,
    /// except that a selected hilighted cell shows the two blended so it still reads as lit.
    fn background(self: Shading, palette: Palette) []const u8 {
        if (self.selected and self.hilight) return palette.hilight_selected_bg;
        if (self.selected) return SELECT_ON;
        if (self.region) return REGION_ON;
        if (self.hilight) return palette.hilight_bg;
        return "";
    }

    /// The shading of the cell at (row, col) in `snapshot`.
    fn at(snapshot: GameSnapshot, row: u4, col: u4) Shading {
        return .{
            .region = snapshot.inRegion(row, col),
            // The selected cell is always shaded, as on web and Android; Show Region only adds its region.
            .selected = snapshot.isSelected(row, col),
            .hilight = snapshot.isHilighted(row, col),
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

/// Top line of a filled cell core says killed the board: a `!` in the top-right slot, clear of the digit.
const DEAD_CORNER = "   ! ";
/// Foreground of the dead-fill `!` in the standard palette: red.
const DEAD_RED = "\x1b[38;5;196m";
/// Foreground of the dead-fill `!` in the Color Blind palette: Wong yellow.
const DEAD_YELLOW = "\x1b[38;5;226m";
/// The styled corner: the `!` in the palette's dead colour, so the shape carries it where colour does not.
const DEAD_CORNER_STYLED_FMT = "   {s}!" ++ MARK_OFF ++ " ";

/// The colour code the dead-fill `!` is drawn in, for the Color Blind setting `color_blind`.
pub fn deadMarkColor(color_blind: bool) []const u8 {
    return if (color_blind) Palette.color_blind.dead else Palette.standard.dead;
}

/// Line `line` of the cell at (row, col): the `marks` core draws there, for that line of the 3×3
/// grid; when `styled` a mark is coloured and an unset one blank, when plain an unset one is `·`.
/// A filled cell shows only its digit, in the middle of the middle line. `dead_color` is non-null on
/// the fill that killed the board: its top line then carries the `!`, in that code when `styled`.
fn largeCellText(
    value: cell.CellValue,
    marks: board.MarkSet,
    dead_color: ?[]const u8,
    line: usize,
    styled: bool,
    out: *[LARGE_CELL_TEXT_MAX]u8,
) []const u8 {
    const unset = if (styled) UNSET_MARK_STYLED else UNSET_MARK;
    if (value != .zero) {
        if (dead_color) |color| {
            if (line == 0) {
                if (!styled) return DEAD_CORNER;
                return std.fmt.bufPrint(out, DEAD_CORNER_STYLED_FMT, .{color}) catch unreachable;
            }
        }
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

/// The code the `!` takes on (row, col) when that cell is the fill core says killed the board;
/// null for every other cell.
fn deadColorAt(snapshot: GameSnapshot, row: u4, col: u4) ?[]const u8 {
    if (!snapshot.isDeadCell(row, col)) return null;
    return Palette.of(snapshot).dead;
}

/// Bytes of the longest background: the greys or the longest hilight.
const BACKGROUND_MAX: usize = @max(@max(SELECT_ON.len, REGION_ON.len), Palette.HILIGHT_BG_MAX);
/// Bytes of the longest style prefix: the longest background, the hilight foreground and dim.
const STYLE_MAX: usize = BACKGROUND_MAX + Palette.HILIGHT_FG_MAX + DIM_ON.len;
/// ANSI codes for a whole large cell: a conflicting digit, given or not, takes the palette's conflict
/// style, otherwise the selection, region or hilight shading, a hilighted digit's foreground, and
/// givens dimmed. The result lives in `out`.
fn largeCellStyle(snapshot: GameSnapshot, row: u4, col: u4, out: *[STYLE_MAX]u8) []const u8 {
    const palette = Palette.of(snapshot);
    const value = snapshot.value(row, col);
    const given = snapshot.isGiven(row, col) and value != .zero;
    if (value != .zero and snapshot.isConflicting(row, col)) return palette.conflict;
    const shading = Shading.at(snapshot, row, col);
    var w: std.Io.Writer = .fixed(out);
    // The writer's buffer holds the longest prefix, so these writes cannot run out of room.
    w.writeAll(shading.background(palette)) catch unreachable;
    if (shading.hilight) w.writeAll(palette.hilight_fg) catch unreachable;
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
/// middle line. `styled` adds the ANSI cell styling; the marks are the ones core draws.
fn largeLine(row_idx: usize, line: usize, snapshot: GameSnapshot, styled: bool, buf: []u8) ![]u8 {
    var w: std.Io.Writer = .fixed(buf);
    const row: u4 = @intCast(row_idx);
    if (line == LARGE_CELL_LINES / 2) try w.print("{d}│", .{row_idx + 1}) else try w.writeAll(" │");
    for (0..board.DIMENSION_SIZE) |c| {
        const col: u4 = @intCast(c);
        var text_buf: [LARGE_CELL_TEXT_MAX]u8 = undefined;
        var style_buf: [STYLE_MAX]u8 = undefined;
        const style = if (styled) largeCellStyle(snapshot, row, col, &style_buf) else "";
        try w.writeAll(style);
        const marks = snapshot.marks(row, col);
        const dead_color = deadColorAt(snapshot, row, col);
        try w.writeAll(largeCellText(snapshot.value(row, col), marks, dead_color, line, styled, &text_buf));
        if (style.len > 0) try w.writeAll(RESET);
        if (c % board.BOX_DIMENSION == board.BOX_DIMENSION - 1) try w.writeAll("│");
    }
    try w.writeAll("\n");
    return w.buffered();
}

const fixture_mod = @import("../../test/support/snapshot_fixture.zig");
const config_mod = @import("../../core/config.zig");

/// A fixture over a blank board; Show Region as given, the player's own marks drawn.
fn blankFixture(show_region: bool) !fixture_mod.Fixture {
    var cfg = config_mod.Config.default();
    cfg.show_region = show_region;
    cfg.auto_pencil = false;
    return fixture_mod.Fixture.init(cfg);
}

test "large board: a marked empty cell shows its marks in place, a filled cell only its digit" {
    var fx = try blankFixture(false);
    defer fx.deinit();
    fx.board().toggleMark(0, 0, .one);
    fx.board().toggleMark(0, 0, .five);
    fx.board().toggleMark(0, 0, .nine);
    try fx.board().setCell(0, 1, .seven);
    const snap = fx.snapshot();
    var buf: [512]u8 = undefined;
    var plain = PlainStyler{};
    const empty_box = " ···  ···  ··· │";
    try std.testing.expectEqualStrings(
        " │ 1··       ··· │" ++ empty_box ++ empty_box ++ "\n",
        try plain.formatLargeLine(0, 0, snap, &buf),
    );
    try std.testing.expectEqualStrings(
        "1│ ·5·   7   ··· │" ++ empty_box ++ empty_box ++ "\n",
        try plain.formatLargeLine(0, 1, snap, &buf),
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
    pub fn formatLargeLine(self: *AnsiStyler, row_idx: usize, line: usize, snapshot: GameSnapshot, buf: []u8) ![]u8 {
        _ = self;
        return largeLine(row_idx, line, snapshot, true, buf);
    }
};

// ============================================================================
// Tests — AnsiStyler wraps given digits in dim CSI codes
// ---------------------------------------------------------------------------

test "AnsiStyler wraps given digits in dim CSI codes" {
    var flat: [81]u8 = undefined;
    @memset(&flat, 0);
    const givens_row = [_]u8{ 5, 3, 0, 0, 7, 0, 0, 0, 0 };
    @memcpy(flat[0..9], &givens_row);

    var fx = try blankFixture(false);
    defer fx.deinit();
    fx.board().* = try board.fromFlat(flat, .{});

    var buf: [1024]u8 = undefined;
    var styler = AnsiStyler{};
    const line = try styler.formatLargeLine(0, 1, fx.snapshot(), &buf);

    const dim_count = std.mem.count(u8, line, DIM_ON);
    const reset_count = std.mem.count(u8, line, RESET);
    try std.testing.expectEqual(@as(usize, 3), dim_count);
    try std.testing.expectEqual(@as(usize, 3), reset_count);
}

test "the dead fill shows a ! in the top-right of its block, clear of the digit, only with the warning on" {
    var cfg = config_mod.Config.default();
    cfg.warn_solvability = true;
    cfg.auto_pencil = false;
    var fx = try fixture_mod.Fixture.init(cfg);
    defer fx.deinit();
    try fx.board().setCell(0, 1, .seven);
    fx.engine.state.dead_cell = .{ .row = 0, .col = 1 };

    var buf: [LARGE_LINE_MAX]u8 = undefined;
    var plain = PlainStyler{};
    const top = try plain.formatLargeLine(0, 0, fx.snapshot(), &buf);
    try std.testing.expect(std.mem.indexOf(u8, top, DEAD_CORNER) != null);
    const middle = try plain.formatLargeLine(0, 1, fx.snapshot(), &buf);
    try std.testing.expect(std.mem.indexOf(u8, middle, "  7  ") != null);

    var ansi = AnsiStyler{};
    const red = try ansi.formatLargeLine(0, 0, fx.snapshot(), &buf);
    try std.testing.expectEqual(@as(usize, 1), std.mem.count(u8, red, Palette.standard.dead));
    try std.testing.expectEqual(@as(usize, 0), std.mem.count(u8, red, Palette.color_blind.dead));

    fx.cfg.warn_solvability = false;
    const off = try plain.formatLargeLine(0, 0, fx.snapshot(), &buf);
    try std.testing.expect(std.mem.indexOf(u8, off, "!") == null);
}

test "AnsiStyler: conflicting non-given cell gets distinct ANSI wrapping" {
    var fx = try blankFixture(false);
    defer fx.deinit();
    // Put same digit in two non-given cells on row 0 -> conflict
    try fx.board().setCell(0, 1, .five); // index 1
    try fx.board().setCell(0, 5, .five); // index 5 — duplicates with index 1
    fx.board().validate();

    var buf: [1024]u8 = undefined;
    var styler = AnsiStyler{};
    const line = try styler.formatLargeLine(0, 1, fx.snapshot(), &buf);

    // Row 0 should contain reverse-video (CONFLICT_ON) markers for the conflicting cells.
    const conflict_count = std.mem.count(u8, line, CONFLICT_ON);
    try std.testing.expectEqual(@as(usize, 2), conflict_count);
}

test "AnsiStyler: peer region cells get region background when selection set" {
    var fx = try blankFixture(true);
    defer fx.deinit();
    fx.select(4, 4);

    var buf: [1024]u8 = undefined;
    var ansi = AnsiStyler{};
    const line = try ansi.formatLargeLine(4, 1, fx.snapshot(), &buf);

    const region_count = std.mem.count(u8, line, REGION_ON);
    try std.testing.expect(region_count >= 5);
    const select_count = std.mem.count(u8, line, SELECT_ON);
    try std.testing.expectEqual(@as(usize, 1), select_count);
}

/// A fixture with a 7 in A1 and C1 and a conflict-free 3 in B1.
fn hilightFixture(show_region: bool) !fixture_mod.Fixture {
    var fx = try blankFixture(show_region);
    try fx.board().setCell(0, 0, .seven);
    try fx.board().setCell(0, 2, .seven);
    try fx.board().setCell(0, 1, .three);
    return fx;
}

test "AnsiStyler: hilighted digits get the hilight background and foreground, other cells none" {
    var fx = try hilightFixture(false);
    defer fx.deinit();
    _ = fx.board().hilightDigit(.seven);
    // Conflict flags are not refreshed, so the sevens draw as plain player digits.
    var buf: [1024]u8 = undefined;
    var ansi = AnsiStyler{};
    const line = try ansi.formatLargeLine(0, 1, fx.snapshot(), &buf);
    try std.testing.expectEqual(@as(usize, 2), std.mem.count(u8, line, HILIGHT_ON));
    try std.testing.expectEqual(@as(usize, 2), std.mem.count(u8, line, HILIGHT_FG));
    fx.board().clearHilight();
    const none = try ansi.formatLargeLine(0, 1, fx.snapshot(), &buf);
    try std.testing.expectEqual(@as(usize, 0), std.mem.count(u8, none, HILIGHT_ON));
}

test "AnsiStyler: a selected hilighted cell blends the hilight with the selection grey" {
    var fx = try hilightFixture(false);
    defer fx.deinit();
    _ = fx.board().hilightDigit(.seven);
    fx.select(0, 0);
    var buf: [1024]u8 = undefined;
    var ansi = AnsiStyler{};
    const line = try ansi.formatLargeLine(0, 1, fx.snapshot(), &buf);
    try std.testing.expectEqual(@as(usize, 1), std.mem.count(u8, line, Palette.standard.hilight_selected_bg));
    try std.testing.expectEqual(@as(usize, 1), std.mem.count(u8, line, HILIGHT_ON));
    try std.testing.expectEqual(@as(usize, 0), std.mem.count(u8, line, SELECT_ON));
    try std.testing.expectEqual(@as(usize, 2), std.mem.count(u8, line, HILIGHT_FG));
}

test "Color Blind: the blend of hilight and selection differs from the standard one" {
    const standard = Palette.standard.hilight_selected_bg;
    const blind = Palette.color_blind.hilight_selected_bg;
    try std.testing.expect(!std.mem.eql(u8, standard, blind));
    try std.testing.expect(!std.mem.eql(u8, blind, Palette.color_blind.hilight_bg));
    try std.testing.expect(!std.mem.eql(u8, blind, SELECT_ON));
}

test "large board, styled: hilighted cells carry the hilight style" {
    var fx = try hilightFixture(false);
    defer fx.deinit();
    _ = fx.board().hilightDigit(.seven);
    var buf: [1024]u8 = undefined;
    var ansi = AnsiStyler{};
    const top = try ansi.formatLargeLine(0, 0, fx.snapshot(), &buf);
    try std.testing.expectEqual(@as(usize, 2), std.mem.count(u8, top, HILIGHT_ON));
}

/// A fixture over a blank board whose Config asks for the Color Blind palette.
fn colorBlindFixture() !fixture_mod.Fixture {
    var cfg = config_mod.Config.default();
    cfg.color_blind = true;
    cfg.auto_pencil = false;
    return fixture_mod.Fixture.init(cfg);
}

test "Color Blind: hilighted cells take the blue hilight, not the olive one" {
    var fx = try colorBlindFixture();
    defer fx.deinit();
    try fx.board().setCell(0, 0, .seven);
    try fx.board().setCell(0, 2, .seven);
    _ = fx.board().hilightDigit(.seven);
    var buf: [1024]u8 = undefined;
    var ansi = AnsiStyler{};
    const line = try ansi.formatLargeLine(0, 1, fx.snapshot(), &buf);
    try std.testing.expectEqual(@as(usize, 2), std.mem.count(u8, line, Palette.color_blind.hilight_bg));
    try std.testing.expectEqual(@as(usize, 2), std.mem.count(u8, line, Palette.color_blind.hilight_fg));
    try std.testing.expectEqual(@as(usize, 0), std.mem.count(u8, line, HILIGHT_ON));
    try std.testing.expectEqual(@as(usize, 0), std.mem.count(u8, line, HILIGHT_FG));
}

test "Color Blind: a conflict is orange instead of reverse video" {
    var fx = try colorBlindFixture();
    defer fx.deinit();
    try fx.board().setCell(0, 1, .five);
    try fx.board().setCell(0, 5, .five);
    fx.board().validate();
    var buf: [1024]u8 = undefined;
    var ansi = AnsiStyler{};
    const line = try ansi.formatLargeLine(0, 1, fx.snapshot(), &buf);
    try std.testing.expectEqual(@as(usize, 2), std.mem.count(u8, line, Palette.color_blind.conflict));
    try std.testing.expectEqual(@as(usize, 0), std.mem.count(u8, line, CONFLICT_ON));
}

test "Color Blind: the dead-fill ! takes the Color Blind colour, not red, and stays a ! shape" {
    var fx = try colorBlindFixture();
    defer fx.deinit();
    fx.cfg.warn_solvability = true;
    try fx.board().setCell(0, 1, .seven);
    fx.engine.state.dead_cell = .{ .row = 0, .col = 1 };
    var buf: [1024]u8 = undefined;
    var ansi = AnsiStyler{};
    const top = try ansi.formatLargeLine(0, 0, fx.snapshot(), &buf);
    try std.testing.expectEqual(@as(usize, 1), std.mem.count(u8, top, Palette.color_blind.dead));
    try std.testing.expectEqual(@as(usize, 0), std.mem.count(u8, top, Palette.standard.dead));
    try std.testing.expectEqual(@as(usize, 1), std.mem.count(u8, top, "!"));
    try std.testing.expect(!std.mem.eql(u8, deadMarkColor(true), deadMarkColor(false)));
    try std.testing.expect(!std.mem.eql(u8, Palette.color_blind.dead, Palette.color_blind.conflict));
    try std.testing.expect(!std.mem.eql(u8, Palette.color_blind.dead, Palette.color_blind.hilight_fg));
}

test "Color Blind: the plain styler draws the same text for both settings" {
    var on = try colorBlindFixture();
    defer on.deinit();
    var off = try blankFixture(false);
    defer off.deinit();
    for ([_]*fixture_mod.Fixture{ &on, &off }) |fx| {
        try fx.board().setCell(0, 0, .seven);
        try fx.board().setCell(0, 2, .seven);
        _ = fx.board().hilightDigit(.seven);
    }
    var buf_on: [1024]u8 = undefined;
    var buf_off: [1024]u8 = undefined;
    var plain = PlainStyler{};
    const drawn_on = try plain.formatLargeLine(0, 1, on.snapshot(), &buf_on);
    const drawn_off = try plain.formatLargeLine(0, 1, off.snapshot(), &buf_off);
    try std.testing.expectEqualStrings(drawn_off, drawn_on);
}

test "Color Blind: hilight, conflict and selection codes are three different styles" {
    const palette = Palette.color_blind;
    try std.testing.expect(!std.mem.eql(u8, palette.hilight_bg, palette.conflict));
    try std.testing.expect(!std.mem.eql(u8, palette.hilight_bg, SELECT_ON));
    try std.testing.expect(!std.mem.eql(u8, palette.conflict, SELECT_ON));
}

test "the region and selected-cell greys are clearly apart, the selected cell lighter" {
    // Ramp steps that keep two neighbouring greys clearly apart.
    const min_step = 3;
    try std.testing.expect(GREY_SELECTED - GREY_REGION >= min_step);
}

test "large board, styled, Show Region off: only the selected cell is shaded" {
    var fx = try blankFixture(false);
    defer fx.deinit();
    fx.select(0, 0);
    var buf: [1024]u8 = undefined;
    var ansi = AnsiStyler{};
    const top = try ansi.formatLargeLine(0, 0, fx.snapshot(), &buf);
    try std.testing.expect(std.mem.count(u8, top, SELECT_ON) > 0);
    try std.testing.expectEqual(@as(usize, 0), std.mem.count(u8, top, REGION_ON));
}

test "large board, styled: marks in their own colour, no dots, empty and filled cells unshaded outside the region" {
    // Auto Pencil is off in this fixture, so core draws the board's own marks.
    var fx = try blankFixture(true);
    defer fx.deinit();
    fx.board().toggleMark(0, 0, .one);
    try fx.board().setCell(0, 1, .seven);
    fx.select(4, 4);
    const snapshot = fx.snapshot();
    var buf: [1024]u8 = undefined;
    var ansi = AnsiStyler{};

    const top = try ansi.formatLargeLine(0, 0, snapshot, &buf);
    try std.testing.expectEqual(@as(usize, 0), std.mem.count(u8, top, UNSET_MARK));
    try std.testing.expect(std.mem.startsWith(u8, top, " │ " ++ MARK_ON ++ "1" ++ MARK_OFF ++ "   " ++ "     "));
    try std.testing.expectEqual(@as(usize, 1), std.mem.count(u8, top, REGION_ON));

    const middle = try ansi.formatLargeLine(0, 1, snapshot, &buf);
    try std.testing.expect(std.mem.indexOf(u8, middle, "  7  ") != null);
    try std.testing.expectEqual(@as(usize, 0), std.mem.count(u8, middle, MARK_ON));

    const selected_row = try ansi.formatLargeLine(4, 0, snapshot, &buf);
    try std.testing.expectEqual(@as(usize, 1), std.mem.count(u8, selected_row, SELECT_ON));
    try std.testing.expectEqual(@as(usize, 8), std.mem.count(u8, selected_row, REGION_ON));
}

test "AnsiStyler: a conflicting given is marked like a conflicting player digit" {
    var flat: [81]u8 = undefined;
    @memset(&flat, 0);
    // Row 0: givens at col 0 and col 5 both with value 5, so they conflict.
    flat[0] = 5;
    flat[5] = 5;

    var fx = try blankFixture(false);
    defer fx.deinit();
    fx.board().* = try board.fromFlat(flat, .{});
    fx.board().validate();

    const snap = fx.snapshot();
    try std.testing.expect(snap.isConflicting(0, 0));
    try std.testing.expect(snap.isConflicting(0, 5));

    var buf: [1024]u8 = undefined;
    var styler = AnsiStyler{};
    const line = try styler.formatLargeLine(0, 1, snap, &buf);

    // The terminal marks a conflict as web does: core flags the cell, the given or not.
    const conflict_count = std.mem.count(u8, line, CONFLICT_ON);
    try std.testing.expectEqual(@as(usize, 2), conflict_count);
}
