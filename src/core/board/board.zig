const std = @import("std");
const CellValue = @import("cell.zig").CellValue;
const Cell = @import("cell.zig").Cell;
const rawToCellValue = @import("cell.zig").rawToCellValue;
const puzzle_gen = @import("../puzzle_gen/mod.zig");
const validator = @import("validator.zig");

const conflict = @import("conflict.zig");

pub const Error = error{
    /// A cell value outside the 0–9 range.
    BadCellValue,
    /// The one-line string is not exactly 81 characters.
    WrongLength,
    /// An unrecognised character appeared in the one-line string.
    InvalidCharacter,
    /// Attempted to modify a puzzle clue cell.
    IsGiven,
    /// Upward coercion catch-all for any future fallible ops (I/O, alloc).
    System,
};
pub const DIMENSION_SIZE: u8 = 9;
pub const CELL_COUNT = DIMENSION_SIZE * DIMENSION_SIZE;

/// One bit per cell: a set of cells, such as the givens or the cells in conflict.
/// `cellBit` and `indexBit` are the only places that compute a cell's bit.
pub const CellMask = u81;
comptime {
    std.debug.assert(@bitSizeOf(CellMask) == CELL_COUNT);
}
/// Every cell.
pub const ALL_CELLS: CellMask = ~@as(CellMask, 0);

/// The bit for the cell at flat index `idx` (row * 9 + col).
pub fn indexBit(idx: usize) CellMask {
    return @as(CellMask, 1) << @intCast(idx);
}

/// The bit for the cell at (row, col), both 0-based.
pub fn cellBit(row: u4, col: u4) CellMask {
    return indexBit(@as(usize, row) * DIMENSION_SIZE + @as(usize, col));
}
/// One cell's pencil marks: bit `k` is set when digit `k + 1` is marked.
pub const MarkSet = u9;

/// The player's Auto Pencil edits to the computed candidates, one mask plane per digit as
/// `Board.mark_bits`: `struck` hides a candidate, `added` shows a non-candidate.
pub const AutoEdits = struct {
    struck: [DIMENSION_SIZE]CellMask = @splat(0),
    added: [DIMENSION_SIZE]CellMask = @splat(0),
};

/// One cell's Auto Pencil edits: the digits struck and the digits added.
pub const CellAutoEdits = struct {
    struck: MarkSet = 0,
    added: MarkSet = 0,
};

/// Every digit 1–9 marked: all nine bits of a `MarkSet`.
pub const ALL_DIGITS: MarkSet = ~@as(MarkSet, 0);

/// The mark plane for a digit 1..9: its index in `Board.mark_bits`, which is also
/// the mark's spot in the cell's 3×3 grid (0 top left through 8 bottom right).
pub fn markPlane(digit: CellValue) usize {
    std.debug.assert(digit != .zero);
    return @as(usize, @backingInt(digit)) - 1;
}

// Box dimension: a standard Sudoku box is 3x3.
pub const BOX_DIMENSION: u4 = 3;
// Cells per box = 9.
pub const BoxCellCount = BOX_DIMENSION * BOX_DIMENSION;

/// Chess-style coordinate label (e.g. A1) into `buf` (two ASCII bytes).
pub fn formatCellLabel(buf: *[2]u8, row: u4, col: u4) []const u8 {
    buf[0] = 'A' + @as(u8, @intCast(col));
    buf[1] = '1' + @as(u8, @intCast(row));
    return buf[0..2];
}

/// The canonical 9×9 Sudoku board state, backed by flat storage + a given-bitmask.
pub const Board = struct {
    cells: [CELL_COUNT]Cell,
    given_bits: CellMask, // the puzzle's clues, which never change
    conflict_bits: CellMask, // cells that repeat a digit in their row, column or box
    digit_bits: [BoxCellCount]u32, // bitmask per box; bit k=0..8 -> digit D(k)=1..9
    mark_bits: [DIMENSION_SIZE]CellMask, // plane markPlane(d): the cells marked with digit d
    auto_edits: AutoEdits, // the player's Auto Pencil strikes and additions
    hilight_bits: CellMask, // the cells Hilight Digit marks; transient, never saved
    hilight_memory: CellValue, // the digit last hilighted, `.zero` when none; transient, never saved

    /// Read-only borrowed lens over Board flat storage.
    pub const BoardView = struct {
        _board: *const Board,

        /// Return the value at (row, col).
        pub fn get(self: BoardView, row: u4, col: u4) CellValue {
            return self._board.getCellValue(row, col);
        }

        /// Is this cell a puzzle clue (immutable)?
        pub fn isGiven(self: BoardView, row: u4, col: u4) bool {
            return self._board.isGiven(row, col);
        }

        /// Is this cell marked by Hilight Digit?
        pub fn isHilighted(self: BoardView, row: u4, col: u4) bool {
            return self._board.isHilighted(row, col);
        }

        /// Is this cell flagged in conflict?
        pub fn isConflictingRowCol(self: BoardView, row: u4, col: u4) bool {
            const idx: usize = @as(usize, @intCast(row)) * DIMENSION_SIZE + @as(usize, @intCast(col));
            return self._board.isConflicting(idx);
        }

        /// The pencil marks in (row, col).
        pub fn marks(self: BoardView, row: u4, col: u4) MarkSet {
            return self._board.marksAt(row, col);
        }

        /// The Auto Pencil marks drawn in (row, col): candidates less strikes, plus additions.
        pub fn autoMarks(self: BoardView, row: u4, col: u4) MarkSet {
            return self._board.autoMarksAt(row, col);
        }

        /// The digits not placed in (row, col)'s row, column or box: the cell's simple candidates.
        pub fn candidates(self: BoardView, row: u4, col: u4) MarkSet {
            return self._board.candidates(row, col);
        }

        /// Bulk resolve against flat storage by index list.
        pub fn resolve(self: BoardView, indices: []const usize) [9]CellValue {
            var vals: [9]CellValue = undefined;
            for (indices, 0..) |idx, i| {
                vals[i] = self._board.cells[idx].value;
            }
            return vals;
        }
    };

    /// Horizontal row lens — carries contiguous flat-storage indices for one row.
    pub const RowView = struct {
        rowNum: u4,
        indices: [9]usize,

        fn getValues(self: RowView, bv: BoardView) [9]CellValue {
            return bv.resolve(&self.indices);
        }
    };

    /// Vertical column lens — carries strided flat-storage indices for one column.
    pub const ColView = struct {
        colNum: u4,
        indices: [9]usize,

        fn getValues(self: ColView, bv: BoardView) [9]CellValue {
            return bv.resolve(&self.indices);
        }
    };

    /// 3x3 box lens — carries scattered flat-storage indices for one box.
    pub const BoxView = struct {
        boxRow: u2,
        boxCol: u2,
        indices: [9]usize,

        fn getValues(self: BoxView, bv: BoardView) [9]CellValue {
            return bv.resolve(&self.indices);
        }
    };

    /// Create an empty Board (all zeros, no givens).
    pub fn init() Board {
        var b: Board = undefined;
        for (0..CELL_COUNT) |i| {
            b.cells[i] = Cell.init(.zero);
        }
        b.given_bits = 0;
        b.conflict_bits = 0;
        @memset(&b.digit_bits, 0);
        @memset(&b.mark_bits, 0);
        b.auto_edits = .{};
        b.hilight_bits = 0;
        b.hilight_memory = .zero;
        return b;
    }

    /// Read-only accessor for the raw digit-bitmask of a box at (box_row, box_col).
    pub fn getBoxDigitBits(self: Board, box_row: u2, box_col: u2) u32 {
        const box_idx: usize = @as(usize, @intCast(box_row)) * BOX_DIMENSION + @as(usize, @intCast(box_col));
        return self.digit_bits[box_idx];
    }

    /// The digits that appear in all nine boxes, as a mask (bit k = digit k + 1). Nothing is left to
    /// place for such a digit: a further copy would repeat one. Reads `digit_bits`, no cell scan.
    pub fn completeDigits(self: Board) u32 {
        var complete: u32 = ALL_DIGITS;
        for (self.digit_bits) |box_bits| complete &= box_bits;
        return complete;
    }

    /// Returns bit mask (1 << (digit - 1)) for a CellValue (skip .zero).
    fn digitToBit(val: CellValue) u32 {
        return if (val == .zero) 0 else @as(u32, 1) << @intCast(@backingInt(val) - 1);
    }

    /// Return the box index (0..8) for a cell at (row, col).
    fn cellToBoxIndex(row: u4, col: u4) u4 {
        return @as(u4, @intCast(@divTrunc(@as(usize, @intCast(row)), BOX_DIMENSION))) * BOX_DIMENSION +
            @as(u4, @intCast(@divTrunc(@as(usize, @intCast(col)), BOX_DIMENSION)));
    }

    /// Recompute the digit bitmask of the box holding (row, col) from its cells. Call after the cell
    /// changed: a box may hold a digit twice (a conflict), so removing one copy must keep the bit.
    pub fn updateDigitBits(self: *Board, row: u4, col: u4) void {
        const box_idx: usize = @intCast(Board.cellToBoxIndex(row, col));
        const first_row = (row / BOX_DIMENSION) * BOX_DIMENSION;
        const first_col = (col / BOX_DIMENSION) * BOX_DIMENSION;
        var bits: u32 = 0;
        for (0..BOX_DIMENSION) |dr| {
            for (0..BOX_DIMENSION) |dc| {
                const r = first_row + @as(u4, @intCast(dr));
                const c = first_col + @as(u4, @intCast(dc));
                bits |= Board.digitToBit(self.getCellValue(r, c));
            }
        }
        self.digit_bits[box_idx] = bits;
    }

    /// Return the value at (row, col).
    pub fn getCellValue(self: Board, row: u4, col: u4) CellValue {
        const idx: usize = @as(usize, @intCast(row)) * DIMENSION_SIZE + @as(usize, @intCast(col));
        return self.cells[idx].value;
    }

    /// Is this cell a puzzle clue (immutable)?
    pub fn isGiven(self: Board, row: u4, col: u4) bool {
        return (self.given_bits & cellBit(row, col)) != 0;
    }

    /// Is this cell marked by Hilight Digit?
    pub fn isHilighted(self: Board, row: u4, col: u4) bool {
        return (self.hilight_bits & cellBit(row, col)) != 0;
    }

    /// Mark every cell holding `digit` and drop any earlier hilight. `.zero` marks nothing.
    /// Returns whether any cell is now marked.
    pub fn hilightDigit(self: *Board, digit: CellValue) bool {
        self.hilight_bits = 0;
        if (digit == .zero) return false;
        self.hilight_memory = digit;
        for (self.cells, 0..) |c, idx| {
            if (c.value == digit) self.hilight_bits |= indexBit(idx);
        }
        return self.hilight_bits != 0;
    }

    /// The digit now hilighted, or null when nothing is.
    pub fn hilightedDigit(self: Board) ?CellValue {
        if (self.hilight_bits == 0) return null;
        for (self.cells, 0..) |c, idx| {
            if ((self.hilight_bits & indexBit(idx)) != 0) return c.value;
        }
        return null;
    }

    /// Drop the hilight. The digit stays remembered (`hilight_memory`).
    pub fn clearHilight(self: *Board) void {
        self.hilight_bits = 0;
    }

    /// A cell now holds `digit` (`.zero` when emptied). Entering the remembered digit lights every
    /// cell holding it again, the new one included; a lit hilight is recomputed so a cell that lost
    /// its digit drops out; any other digit makes the board forget the remembered one.
    pub fn followEdit(self: *Board, digit: CellValue) void {
        if (digit != .zero and digit == self.hilight_memory) {
            _ = self.hilightDigit(digit);
        } else if (self.hilight_bits != 0) {
            _ = self.hilightDigit(self.hilight_memory);
        } else if (digit != .zero) {
            self.hilight_memory = .zero;
        }
    }

    /// Is this cell flagged in conflict with another cell?
    pub fn isConflicting(self: Board, idx: usize) bool {
        return (self.conflict_bits & indexBit(idx)) != 0;
    }

    /// Mark cell at flat index `idx` as conflicting.
    pub fn setConflictBit(self: *Board, idx: usize) void {
        self.conflict_bits |= indexBit(idx);
    }

    /// Clear all conflict bits (called before re-validation).
    pub fn clearConflicts(self: *Board) void {
        self.conflict_bits = 0;
    }

    /// Return a RowView for row n (0..8).
    /// Create a borrowed read-only view of this board's cells.
    pub fn asRow(n: u4) RowView {
        var rv = RowView{
            .rowNum = n,
            .indices = undefined,
        };
        const base: usize = @as(usize, @intCast(n)) * DIMENSION_SIZE;
        for (0..9) |i| {
            rv.indices[i] = base + i;
        }
        return rv;
    }

    /// Return a ColView for column n (0..8).
    pub fn asCol(n: u4) ColView {
        var cv = ColView{
            .colNum = n,
            .indices = undefined,
        };
        const offset: usize = @intCast(n);
        for (0..9) |i| {
            cv.indices[i] = offset + @as(usize, @intCast(i)) * DIMENSION_SIZE;
        }
        return cv;
    }

    /// Return a BoxView for the 3x3 box at (box_row, box_col).
    pub fn asBox(br: u2, bc: u2) BoxView {
        var xv = BoxView{
            .boxRow = br,
            .boxCol = bc,
            .indices = undefined,
        };
        var ci: usize = 0;
        for (0..BOX_DIMENSION) |r| {
            for (0..BOX_DIMENSION) |c| {
                const row: usize = @as(usize, br) * BOX_DIMENSION + r;
                const col: usize = @as(usize, bc) * BOX_DIMENSION + c;
                xv.indices[ci] = row * DIMENSION_SIZE + col;
                ci += 1;
            }
        }
        return xv;
    }

    /// Return the BoxView for the 3x3 box holding cell (row, col).
    pub fn asBoxOf(row: u4, col: u4) BoxView {
        return asBox(@intCast(row / BOX_DIMENSION), @intCast(col / BOX_DIMENSION));
    }

    /// Return a borrowed read-only view of this board's cells.
    pub fn asView(self: *const Board) BoardView {
        return BoardView{ ._board = self };
    }

    /// Set the value at (row, col). Returns error.IsGiven if the cell is a puzzle clue.
    pub fn setCell(self: *Board, row: u4, col: u4, val: CellValue) Error!void {
        if (self.isGiven(row, col)) return error.IsGiven;
        const idx: usize = @as(usize, @intCast(row)) * DIMENSION_SIZE + @as(usize, @intCast(col));
        self.cells[idx].value = val;
        self.updateDigitBits(row, col);
    }
    /// Reset a cell at (row, col) to empty and clear its given-bit.
    fn clearCell(self: *Board, row: u4, col: u4) void {
        const idx: usize = @as(usize, @intCast(row)) * DIMENSION_SIZE + @as(usize, @intCast(col));
        self.cells[idx].value = .zero;
        self.given_bits &= ~cellBit(row, col);
        self.updateDigitBits(row, col);
    }

    /// The pencil marks in (row, col), one bit per digit.
    pub fn marksAt(self: Board, row: u4, col: u4) MarkSet {
        return planesAt(self.mark_bits, cellBit(row, col));
    }

    /// The Auto Pencil marks drawn in (row, col): the candidates minus the player's strikes,
    /// plus the player's additions.
    pub fn autoMarksAt(self: Board, row: u4, col: u4) MarkSet {
        const edits = self.autoEditsAt(row, col);
        return (self.candidates(row, col) & ~edits.struck) | edits.added;
    }

    /// Flip digit's Auto Pencil mark in (row, col): a candidate is struck or un-struck, a
    /// non-candidate is added or un-added, so a digit is never both struck and added.
    pub fn toggleAutoMark(self: *Board, row: u4, col: u4, digit: CellValue) void {
        const is_candidate = self.candidates(row, col) & digitMark(digit) != 0;
        const planes = if (is_candidate) &self.auto_edits.struck else &self.auto_edits.added;
        planes[markPlane(digit)] ^= cellBit(row, col);
    }

    /// The digits whose plane in `planes` holds `bit`: one cell's `MarkSet`.
    fn planesAt(planes: [DIMENSION_SIZE]CellMask, bit: CellMask) MarkSet {
        var set: MarkSet = 0;
        for (planes, 0..) |plane, k| {
            if (plane & bit != 0) set |= @as(MarkSet, 1) << @intCast(k);
        }
        return set;
    }

    /// Turn digit's mark in (row, col) on when it is off, and off when it is on.
    pub fn toggleMark(self: *Board, row: u4, col: u4, digit: CellValue) void {
        self.mark_bits[markPlane(digit)] ^= cellBit(row, col);
    }

    /// Give (row, col) exactly the marks in `marks`.
    pub fn setMarks(self: *Board, row: u4, col: u4, marks: MarkSet) void {
        setPlanes(&self.mark_bits, cellBit(row, col), marks);
    }

    /// Set `bit` in each plane whose digit is in `set`, and clear it in the others.
    fn setPlanes(planes: *[DIMENSION_SIZE]CellMask, bit: CellMask, set: MarkSet) void {
        for (planes, 0..) |*plane, k| {
            if (set & (@as(MarkSet, 1) << @intCast(k)) != 0) plane.* |= bit else plane.* &= ~bit;
        }
    }

    /// Remove digit's mark from every cell in the row, column and box of (row, col).
    /// Returns the cells that lost the mark.
    pub fn clearPeerMarks(self: *Board, row: u4, col: u4, digit: CellValue) CellMask {
        return clearPeers(&self.mark_bits[markPlane(digit)], row, col);
    }

    /// Remove `plane`'s bit from every peer of (row, col); returns the cells that lost it.
    fn clearPeers(plane: *CellMask, row: u4, col: u4) CellMask {
        const cleared = plane.* & conflict.unitsMask(row, col) & ~cellBit(row, col);
        plane.* &= ~cleared;
        return cleared;
    }

    /// One cell's Auto Pencil edits.
    pub fn autoEditsAt(self: Board, row: u4, col: u4) CellAutoEdits {
        const bit = cellBit(row, col);
        return .{
            .struck = planesAt(self.auto_edits.struck, bit),
            .added = planesAt(self.auto_edits.added, bit),
        };
    }

    /// Give (row, col) exactly the Auto Pencil edits in `edits`.
    pub fn setAutoEdits(self: *Board, row: u4, col: u4, edits: CellAutoEdits) void {
        setPlanes(&self.auto_edits.struck, cellBit(row, col), edits.struck);
        setPlanes(&self.auto_edits.added, cellBit(row, col), edits.added);
    }

    /// Drop digit's added mark from every peer of (row, col); returns the cells that lost it.
    /// A peer's strike stays: it is inert while the digit is no candidate, and Undo needs it.
    pub fn clearPeerAdded(self: *Board, row: u4, col: u4, digit: CellValue) CellMask {
        return clearPeers(&self.auto_edits.added[markPlane(digit)], row, col);
    }

    /// Add digit back in every cell of `cells`: the inverse of `clearPeerAdded`.
    pub fn restoreAdded(self: *Board, digit: CellValue, cells: CellMask) void {
        self.auto_edits.added[markPlane(digit)] |= cells;
    }

    /// Mark digit in every cell of `cells`: the inverse of `clearPeerMarks`.
    pub fn restoreMarks(self: *Board, digit: CellValue, cells: CellMask) void {
        self.mark_bits[markPlane(digit)] |= cells;
    }

    /// The digit in (row, col) as its `MarkSet` bit, or 0 for an empty cell.
    fn digitMark(value: CellValue) MarkSet {
        return if (value == .zero) 0 else @as(MarkSet, 1) << @intCast(markPlane(value));
    }

    /// The digits not placed in (row, col)'s row, column or box — its simple
    /// candidates, read from the cells so a conflicting board still answers.
    /// Answering for a filled cell is allowed; no caller draws it.
    pub fn candidates(self: Board, row: u4, col: u4) MarkSet {
        const scopes = [_][DIMENSION_SIZE]usize{
            asRow(row).indices,
            asCol(col).indices,
            asBoxOf(row, col).indices,
        };
        var placed: MarkSet = 0;
        for (scopes) |indices| {
            for (indices) |idx| placed |= digitMark(self.cells[idx].value);
        }
        return ALL_DIGITS & ~placed;
    }

    /// Full-board conflict recompute after broad state changes.
    pub fn validate(self: *Board) void {
        conflict.validate(self);
    }

    /// Search-speed conflict refresh: only the flag of the cell at (row, col) is right afterwards;
    /// see `conflict.refreshPlacedCell`. Anything that draws or reports conflicts calls `validate`.
    pub fn refreshPlacedCell(self: *Board, row: u4, col: u4) void {
        conflict.refreshPlacedCell(self, row, col);
    }

    /// True when every cell is filled and no conflict bits are set.
    pub fn isSolved(self: *const Board) bool {
        if (self.conflict_bits != 0) return false;
        for (self.cells) |c| {
            if (c.value == .zero) return false;
        }
        return true;
    }
};

const serial = @import("serial.zig");

// Flat-grid codec lives in serial.zig; re-exported here for @import("board/board.zig") callers.
pub const FlatOpts = serial.FlatOpts;
pub const fromFlat = serial.fromFlat;
pub const fromPuzzle = serial.fromPuzzle;
pub const toPuzzle = serial.toPuzzle;
pub const toGivens = serial.toGivens;
pub const toFlat = serial.toFlat;
pub const equal = serial.equal;

// ---------------------------------------------------------------------------

// ---------------------------------------------------------------------------
// Tests (co-located)
// ---------------------------------------------------------------------------

test "Board: init produces 81 empty cells and no givens" {
    const b = Board.init();

    for (0..CELL_COUNT) |i| {
        try std.testing.expectEqual(CellValue.zero, b.cells[i].value);
    }
}

test "Board: isSolved is false for an empty board" {
    const b = Board.init();
    try std.testing.expect(!b.isSolved());
}

test "Board: isSolved is false with one empty cell on an otherwise complete grid" {
    const full = "483921657967345821251876493548132976729564138136798245372689514814253769695417382";
    var line: [81]u8 = undefined;
    @memcpy(&line, full);
    line[40] = '0';
    var b = try fromPuzzle(&line);
    b.validate();
    try std.testing.expect(!b.isSolved());
}

test "Board: isSolved is true when all cells are filled and conflict-free" {
    const full = "483921657967345821251876493548132976729564138136798245372689514814253769695417382";
    var b = try fromPuzzle(full);
    b.validate();
    try std.testing.expect(b.isSolved());
}

test "Board: isSolved is false when every cell is filled but a conflict exists" {
    const full = "483921657967345821251876493548132976729564138136798245372689514814253769695417382";
    var b = try fromPuzzle(full);
    b.cells[0].value = .one;
    b.cells[1].value = .one;
    b.validate();
    try std.testing.expect(!b.isSolved());
}

test "Board: setCell places a digit on an empty cell" {
    var b = Board.init();

    // Set a cell to value 3 at row 0, col 2
    try b.setCell(0, 2, .three);

    try std.testing.expectEqual(.three, b.getCellValue(0, 2));
}

test "Board: clearCell resets value and clears given bit" {
    var flat: [CELL_COUNT]u8 = undefined;
    @memset(&flat, 0);
    flat[10] = 7; // row 1, col 1 — index 10

    var b = try fromFlat(flat, .{});

    try std.testing.expectEqual(.seven, b.getCellValue(1, 1));
    try std.testing.expect(b.isGiven(1, 1));

    // Clear it — both value AND given bit must be reset
    b.clearCell(1, 1);

    try std.testing.expectEqual(.zero, b.getCellValue(1, 1));
    try std.testing.expect(!b.isGiven(1, 1));
}

test "Board: fromFlat derives given bits dynamically per cell" {
    var flat: [CELL_COUNT]u8 = undefined;
    @memset(&flat, 0);
    flat[5] = 6; // row 0, col 5
    flat[67] = 3; // row 7, col 4

    const b = try fromFlat(flat, .{});

    // Every cell's given flag must match its data: non-zero → bit set, zero → clear
    for (flat, 0..) |v, i| {
        const expected_bit_set = v != 0;
        const bit_set = (b.given_bits & indexBit(i)) != 0;
        try std.testing.expectEqual(expected_bit_set, bit_set);
    }

    // Values also correct at known positions via seam
    try std.testing.expectEqual(CellValue.six, b.getCellValue(0, 5));
    try std.testing.expectEqual(CellValue.three, b.getCellValue(7, 4));
}

test "Board: setCell errors when modifying a given cell" {
    var flat: [CELL_COUNT]u8 = undefined;
    @memset(&flat, 0);
    flat[5] = 6; // row 0, col 5 is a given

    var b = try fromFlat(flat, .{});

    try std.testing.expect(b.isGiven(0, 5));

    // Attempting to overwrite a given must fail
    try std.testing.expectError(error.IsGiven, b.setCell(0, 5, .nine));

    // The given cell's value is unchanged, read via seam
    try std.testing.expectEqual(CellValue.six, b.getCellValue(0, 5));
}

test "Board: completeDigits names the digits present in all nine boxes" {
    var b = Board.init();
    try std.testing.expectEqual(@as(u32, 0), b.completeDigits());

    // One 5 in each box, none in the same row or column: 5 is complete, 1 is in one box only.
    const diagonal_free = [BoxCellCount][2]u4{
        .{ 0, 0 }, .{ 1, 3 }, .{ 2, 6 }, .{ 3, 1 }, .{ 4, 4 }, .{ 5, 7 }, .{ 6, 2 }, .{ 7, 5 }, .{ 8, 8 },
    };
    for (diagonal_free) |rc| try b.setCell(rc[0], rc[1], .five);
    try b.setCell(0, 1, .one);
    const want: u32 = @as(u32, 1) << (@backingInt(CellValue.five) - 1);
    try std.testing.expectEqual(want, b.completeDigits());

    // Clearing one 5 makes the digit incomplete again.
    try b.setCell(8, 8, .zero);
    try std.testing.expectEqual(@as(u32, 0), b.completeDigits());
}

test "Board: removing one of two copies of a digit in a box keeps the box's bit" {
    var b = Board.init();
    try b.setCell(0, 0, .six);
    try b.setCell(0, 1, .six);
    try b.setCell(0, 1, .zero);
    const six_bit = @as(u32, 1) << (@backingInt(CellValue.six) - 1);
    try std.testing.expectEqual(six_bit, b.digit_bits[0]);
    try b.setCell(0, 0, .zero);
    try std.testing.expectEqual(@as(u32, 0), b.digit_bits[0]);
}

test "Board: init sets all box digit bitmasks to zero" {
    const b = Board.init();
    for (0..BoxCellCount) |box_idx| {
        try std.testing.expectEqual(@as(u32, 0), b.digit_bits[box_idx]);
    }
}

test "Board: fromFlat initializes digit_bits for given cells" {
    var flat: [CELL_COUNT]u8 = undefined;
    @memset(&flat, 0);
    // All in box 0 (rows 0..2, cols 0..2)
    flat[1] = 3; // row 0, col 1 -> digit bit 2 set
    flat[11] = 7; // row 1, col 2 -> digit bit 6 set

    const b = try fromFlat(flat, .{});

    // Box 0 should have bits for digits 3 and 7 set
    const box0_bits = b.getBoxDigitBits(0, 0);
    try std.testing.expect((box0_bits & (@as(u32, 1) << (@backingInt(CellValue.three) - 1))) != 0);
    try std.testing.expect((box0_bits & (@as(u32, 1) << (@backingInt(CellValue.seven) - 1))) != 0);
    // No other bits set in box 0
    try std.testing.expectEqual(@as(u32, (1 << (@backingInt(CellValue.three) - 1)) |
        (1 << (@backingInt(CellValue.seven) - 1))), box0_bits);

    // All other boxes should be zero
    for (0..BoxCellCount) |box_idx| {
        const br: u2 = @intCast(box_idx / BOX_DIMENSION);
        const bc: u2 = @intCast(box_idx % BOX_DIMENSION);
        if (br != 0 or bc != 0) {
            try std.testing.expectEqual(@as(u32, 0), b.getBoxDigitBits(br, bc));
        }
    }
}

test "Board: setCell updates box digit bitmask when changing a value" {
    var b = Board.init();

    // Place digit 3 in a cell inside box 0
    try b.setCell(0, 1, .three);
    try std.testing.expect((b.getBoxDigitBits(0, 0) & (@as(u32, 1) << (@backingInt(CellValue.three) - 1))) != 0);

    // Change the same cell to digit 7 — bit 3 should disappear, bit 7 appear
    try b.setCell(0, 1, .seven);
    const box0_bits = b.getBoxDigitBits(0, 0);
    try std.testing.expect((box0_bits & (@as(u32, 1) << (@backingInt(CellValue.three) - 1))) == 0); // three gone
    try std.testing.expect((box0_bits & (@as(u32, 1) << (@backingInt(CellValue.seven) - 1))) != 0); // seven present
}

test "Board: clearCell clears the digit bit from the owning box" {
    var flat: [CELL_COUNT]u8 = undefined;
    @memset(&flat, 0);
    flat[3] = 5; // row 0, col 3 -> inside box 1

    var b = try fromFlat(flat, .{});
    try std.testing.expect((b.getBoxDigitBits(0, 1) & (@as(u32, 1) << (@backingInt(CellValue.five) - 1))) != 0);

    // Clear it — clearCell resets value AND clears the given bit; must also strip digit bit
    b.clearCell(0, 3);
    try std.testing.expectEqual(@as(u32, 0), b.getBoxDigitBits(0, 1));
}

test "Board.BoardView.resolve() resolves same values as getCellValue" {
    var flat: [CELL_COUNT]u8 = undefined;
    @memset(&flat, 0);
    flat[0] = 5; // A1 (row 0, col 0) = 5
    flat[1] = 6; // A2 (row 0, col 1) = 6
    flat[9 + 4] = 3; // J5 (row 1, col 4) = 3

    var b = try fromFlat(flat, .{});
    const view = b.asView();

    // Point resolution through Board.BoardView delegates to Board's own seam
    try std.testing.expectEqual(CellValue.five, view.get(0, 0));
    try std.testing.expectEqual(CellValue.three, view.get(1, 4));
    try std.testing.expectEqual(CellValue.zero, view.get(8, 8));

    // isGiven consistency: same as Board.isGiven(row, col)
    try std.testing.expect(view.isGiven(0, 0));
    try std.testing.expect(!view.isGiven(1, 5));

    // Bulk resolve row 0 indices against flat storage -> matches individual gets
    const row_0_indices: [9]usize = .{ 0, 1, 2, 3, 4, 5, 6, 7, 8 };
    const vals = view.resolve(&row_0_indices);
    try std.testing.expectEqual(CellValue.five, vals[0]); // flat[0] has value 5
    try std.testing.expectEqual(CellValue.six, vals[1]); // flat[1] has value 6
    try std.testing.expectEqual(CellValue.zero, vals[2]); // empty cell in row 0

    // Bulk resolve matches individual get() calls for every position in the range
    for (vals, 0..) |val, i| {
        const col: u4 = @intCast(i);
        try std.testing.expectEqual(val, view.get(0, col));
    }
}

test "Board: asRow produces contiguous indices for row n" {
    var flat: [CELL_COUNT]u8 = undefined;
    @memset(&flat, 0);
    flat[2 * 9 + 1] = 9; // row 2, col 1 = nine
    flat[2 * 9 + 2] = 8; // row 2, col 2 = eight

    var b = try fromFlat(flat, .{});
    const view = b.asView();
    const row = Board.asRow(2);

    // Identity field
    try std.testing.expectEqual(@as(u4, 2), row.rowNum);

    // Contiguous indices: base = n * CELL_COUNT -> {18, 19, ..., 26}
    const expected_indices: [9]usize = .{ 18, 19, 20, 21, 22, 23, 24, 25, 26 };
    for (row.indices, expected_indices, 0..) |got, expected, i| {
        _ = i;
        try std.testing.expectEqual(expected, got);
    }

    // Resolution through BoardView: row 2 values [0, 9, 8, 0, 0, 0, 0, 0, 0]
    const vals = row.getValues(view);
    try std.testing.expectEqual(CellValue.zero, vals[0]);
    try std.testing.expectEqual(CellValue.nine, vals[1]);
    try std.testing.expectEqual(CellValue.eight, vals[2]);
    for (3..9) |i| {
        try std.testing.expectEqual(CellValue.zero, vals[i]);
    }
}

test "Board: asCol produces strided indices for column n" {
    var flat: [CELL_COUNT]u8 = undefined;
    @memset(&flat, 0);
    flat[0 * 9 + 4] = 7; // row 0, col 4 = seven
    flat[2 * 9 + 4] = 3; // row 2, col 4 = three
    flat[5 * 9 + 4] = 1; // row 5, col 4 = one

    var b = try fromFlat(flat, .{});
    const view = b.asView();
    const col = Board.asCol(4);

    // Identity field
    try std.testing.expectEqual(@as(u4, 4), col.colNum);

    // Strided indices: offset = col index, stride = CELL_COUNT -> {4, 13, 22, 31, 40, 49, 58, 67, 76}
    const expected_indices: [9]usize = .{ 4, 13, 22, 31, 40, 49, 58, 67, 76 };
    for (col.indices, expected_indices, 0..) |got, expected, i| {
        _ = i;
        try std.testing.expectEqual(expected, got);
    }

    // Resolution through BoardView: column 4 values [7, 0, 3, 0, 0, 1, 0, 0, 0]
    const vals = col.getValues(view);
    try std.testing.expectEqual(CellValue.seven, vals[0]);
    try std.testing.expectEqual(CellValue.zero, vals[1]);
    try std.testing.expectEqual(CellValue.three, vals[2]);
    for (3..5) |i| {
        try std.testing.expectEqual(CellValue.zero, vals[i]);
    }
    try std.testing.expectEqual(CellValue.one, vals[5]);
    for (6..9) |i| {
        try std.testing.expectEqual(CellValue.zero, vals[i]);
    }
}

test "Board: asBox(0, 1) produces correct scattered indices for top-middle box" {
    var flat: [CELL_COUNT]u8 = undefined;
    @memset(&flat, 0);
    // Top-middle box covers rows 0..2 × cols 3..5 (indices 3,4,5 / 12,13,14 / 21,22,23)
    flat[0 * 9 + 4] = 6; // row 0, col 4 = six
    flat[1 * 9 + 3] = 2; // row 1, col 3 = two
    flat[1 * 9 + 5] = 8; // row 1, col 5 = eight
    flat[2 * 9 + 3] = 4; // row 2, col 3 = four

    var b = try fromFlat(flat, .{});
    const view = b.asView();
    const box = Board.asBox(0, 1);

    // Identity fields
    try std.testing.expectEqual(@as(u2, 0), box.boxRow);
    try std.testing.expectEqual(@as(u2, 1), box.boxCol);

    // Scattered indices: rows 0..2 × cols 3..5 -> {3,4,5,12,13,14,21,22,23}
    const expected_indices: [9]usize = .{ 3, 4, 5, 12, 13, 14, 21, 22, 23 };
    for (box.indices, expected_indices, 0..) |got, expected, i| {
        _ = i;
        try std.testing.expectEqual(expected, got);
    }

    // Resolution through BoardView: [0,6,0, 2,0,8, 4,0,0]
    const vals = box.getValues(view);
    try std.testing.expectEqual(CellValue.zero, vals[0]); // (0,3)
    try std.testing.expectEqual(CellValue.six, vals[1]); // (0,4)
    try std.testing.expectEqual(CellValue.zero, vals[2]); // (0,5)
    try std.testing.expectEqual(CellValue.two, vals[3]); // (1,3)
    try std.testing.expectEqual(CellValue.zero, vals[4]); // (1,4)
    try std.testing.expectEqual(CellValue.eight, vals[5]); // (1,5)
    try std.testing.expectEqual(CellValue.four, vals[6]); // (2,3)
    try std.testing.expectEqual(CellValue.zero, vals[7]); // (2,4)
    try std.testing.expectEqual(CellValue.zero, vals[8]); // (2,5)
}

test "Board: BoardView reflects mutation on reborrow" {
    var b = Board.init();

    // Place a value — setCell (non-given cell)
    try b.setCell(3, 4, .five);

    // Capture view before mutation
    const v1 = b.asView();
    try std.testing.expectEqual(CellValue.five, v1.get(3, 4));
    try std.testing.expect(!v1.isGiven(3, 4));

    // Mutate: overwrite the cell with a different value
    try b.setCell(3, 4, .nine);
    // Clear another cell first to have something non-zero then zeroed
    try b.setCell(7, 0, .three);
    b.clearCell(7, 0);

    // Fresh view after mutation sees updated state
    const v2 = b.asView();
    try std.testing.expectEqual(CellValue.nine, v2.get(3, 4));
    try std.testing.expect(!v2.isGiven(3, 4));

    // Cleared cell is zero on fresh view
    try std.testing.expectEqual(CellValue.zero, v2.get(7, 0));
    try std.testing.expect(!v2.isGiven(7, 0));
}

test "cellBit is the bit of the cell's flat index, row by row" {
    try std.testing.expectEqual(indexBit(0), cellBit(0, 0));
    try std.testing.expectEqual(indexBit(DIMENSION_SIZE), cellBit(1, 0));
    try std.testing.expectEqual(indexBit(CELL_COUNT - 1), cellBit(8, 8));
    try std.testing.expectEqual(ALL_CELLS, (indexBit(CELL_COUNT - 1) << 1) -% 1);
}

test "toggleMark sets and removes one digit's mark in one cell" {
    var b = Board.init();
    b.toggleMark(2, 4, .one);
    b.toggleMark(2, 4, .nine);
    try std.testing.expectEqual(@as(MarkSet, 0b1_0000_0001), b.marksAt(2, 4));
    try std.testing.expectEqual(@as(MarkSet, 0), b.marksAt(2, 5));
    try std.testing.expectEqual(cellBit(2, 4), b.mark_bits[markPlane(.nine)]);

    b.toggleMark(2, 4, .one);
    try std.testing.expectEqual(@as(MarkSet, 0b1_0000_0000), b.asView().marks(2, 4));
}

test "setMarks replaces one cell's marks; clearPeerMarks and restoreMarks undo each other" {
    var b = Board.init();
    b.setMarks(0, 0, 0b0_0001_0010);
    try std.testing.expectEqual(@as(MarkSet, 0b0_0001_0010), b.marksAt(0, 0));
    b.setMarks(0, 0, 0b0_0000_0100);
    try std.testing.expectEqual(@as(MarkSet, 0b0_0000_0100), b.marksAt(0, 0));

    b.toggleMark(0, 8, .five);
    b.toggleMark(8, 0, .five);
    b.toggleMark(1, 1, .five);
    b.toggleMark(4, 4, .five);
    const cleared = b.clearPeerMarks(0, 0, .five);
    try std.testing.expectEqual(cellBit(0, 8) | cellBit(8, 0) | cellBit(1, 1), cleared);
    try std.testing.expectEqual(cellBit(4, 4), b.mark_bits[markPlane(.five)]);

    b.restoreMarks(.five, cleared);
    try std.testing.expectEqual(cellBit(4, 4) | cleared, b.mark_bits[markPlane(.five)]);
}

test "striking a candidate hides it and un-striking shows it" {
    var b = Board.init();
    const five_bit = @as(MarkSet, 1) << @intCast(markPlane(.five));
    try std.testing.expectEqual(ALL_DIGITS, b.autoMarksAt(0, 0));

    b.toggleAutoMark(0, 0, .five);
    try std.testing.expectEqual(ALL_DIGITS & ~five_bit, b.autoMarksAt(0, 0));
    try std.testing.expectEqual(ALL_DIGITS, b.autoMarksAt(0, 1));

    b.toggleAutoMark(0, 0, .five);
    try std.testing.expectEqual(ALL_DIGITS, b.autoMarksAt(0, 0));
}

test "adding a non-candidate shows it and un-adding hides it; never struck and added" {
    var b = Board.init();
    try b.setCell(0, 8, .five); // five is no longer a candidate in row 0
    const five_bit = @as(MarkSet, 1) << @intCast(markPlane(.five));
    try std.testing.expectEqual(@as(MarkSet, 0), b.autoMarksAt(0, 0) & five_bit);

    b.toggleAutoMark(0, 0, .five);
    try std.testing.expectEqual(five_bit, b.autoMarksAt(0, 0) & five_bit);
    try std.testing.expectEqual(@as(CellMask, 0), b.auto_edits.struck[markPlane(.five)]);

    b.toggleAutoMark(0, 0, .five);
    try std.testing.expectEqual(@as(MarkSet, 0), b.autoMarksAt(0, 0) & five_bit);
    try std.testing.expectEqual(@as(CellMask, 0), b.auto_edits.added[markPlane(.five)]);
}

test "candidates of an empty board are every digit" {
    const b = Board.init();
    for (0..DIMENSION_SIZE) |r| {
        for (0..DIMENSION_SIZE) |c| {
            try std.testing.expectEqual(ALL_DIGITS, b.candidates(@intCast(r), @intCast(c)));
        }
    }
}

test "candidates drop a digit placed in the row, the column and the box" {
    var b = Board.init();
    // Row 4, column 4 — the cell under test is the box's centre.
    try b.setCell(4, 0, .one); // same row
    try b.setCell(0, 4, .two); // same column
    try b.setCell(3, 3, .three); // same box, neither the row nor the column
    try b.setCell(8, 8, .four); // none of them: a different row, column and box

    const digit = struct {
        fn bit(v: CellValue) MarkSet {
            return @as(MarkSet, 1) << @intCast(markPlane(v));
        }
    }.bit;

    const expected = ALL_DIGITS & ~(digit(.one) | digit(.two) | digit(.three));
    try std.testing.expectEqual(expected, b.candidates(4, 4));
    try std.testing.expect(b.candidates(4, 4) & digit(.four) != 0);
}

test "hilightDigit marks every cell holding the digit, and nothing for an empty target" {
    var b = Board.init();
    try b.setCell(0, 0, .seven);
    try b.setCell(4, 4, .seven);
    try b.setCell(8, 8, .three);
    try std.testing.expect(b.hilightDigit(.seven));
    try std.testing.expect(b.isHilighted(0, 0) and b.isHilighted(4, 4));
    try std.testing.expect(!b.isHilighted(8, 8) and !b.isHilighted(0, 1));
    try std.testing.expect(!b.hilightDigit(.zero));
    try std.testing.expect(!b.isHilighted(0, 0));
    _ = b.hilightDigit(.three);
    b.clearHilight();
    try std.testing.expect(!b.isHilighted(8, 8));
}
