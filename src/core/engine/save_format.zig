// Save-file wire format: the sectioned SUD0 codec for `State`. File I/O lives in the platform session handlers.
//
// Layout (little-endian):
//   header   magic "SUD0" (4), version u16, section_count u16
//   section  tag u8, len u32, payload[len]        — repeated section_count times
//   history payload: pointer u16, then entries: tag u8, len u8, payload[len]
// A reader skips sections and history entries whose tag it does not know, so new data needs no version bump.
// An entry may grow: later fields are appended, and a reader reads the fields it knows and ignores the rest.
const std = @import("std");
const mutation_history = @import("mutation_history.zig");
const state_mod = @import("state.zig");
const board = @import("../board/board.zig");
const cell = @import("../board/cell.zig");
const _puzzle_gen = @import("../puzzle_gen/mod.zig");
const event = @import("../event.zig");

/// First four bytes of every save file.
pub const SaveFileMagic = [_]u8{ 'S', 'U', 'D', '0' };
/// Wire-format version. Changes only when an existing section or entry changes meaning; new data is a new tag.
pub const SaveFileVersion: u16 = 1;
/// Longest status text kept in a save; longer text is cut to this.
pub const MAX_STATUS_BYTES: usize = 256;

/// Header: magic, version, section count.
pub const HEADER_SIZE: usize = SaveFileMagic.len + @sizeOf(u16) + @sizeOf(u16);
/// Before each section's payload: tag and payload length.
pub const SECTION_PREFIX_SIZE: usize = @sizeOf(u8) + @sizeOf(u32);
/// Before each history entry's payload: tag and payload length.
pub const ENTRY_PREFIX_SIZE: usize = @sizeOf(u8) + @sizeOf(u8);

/// What a section holds. Unknown values are skipped on read.
pub const SectionTag = enum(u8) {
    board = 1,
    givens = 2,
    history = 3,
    status = 4,
    marks = 5,
    bookmark = 6,
    selection = 7,
    play = 8,
    _,
};

/// What a history entry holds. Unknown values are skipped on read.
pub const EntryTag = enum(u8) {
    cell = 1,
    solve = 2,
    mark = 3,
    _,
};

/// Ways a save file is refused. The engine shows one message for all of them.
pub const Error = error{ InvalidSaveFile, IncompatibleVersion, OutOfMemory };

const GIVENS_SIZE: usize = @sizeOf(u128);
const BOARD_SIZE: usize = board.CELL_COUNT;
const POINTER_SIZE: usize = @sizeOf(u16);
/// Selection section: the selected cell (row<<4|col, or NO_SELECTION when none) then the pencil flag.
const SELECTION_SIZE: usize = 2;
/// Stored cell byte for "no selection"; row/col are 0..8 so 0xFF never collides.
const NO_SELECTION: u8 = 0xFF;
/// Cell entry: row<<4|col, old<<4|new.
const CELL_ENTRY_SIZE: usize = 2;
/// Appended to a cell entry: the cell's marks before (u16), then the cells that lost a mark.
const CELL_MARKS_SIZE: usize = @sizeOf(u16) + GIVENS_SIZE;
/// Appended after the marks of a cell entry: the cell's own struck (u16) and added (u16) Auto Pencil
/// marks before the edit, then the peers that lost the added mark.
const CELL_AUTO_SIZE: usize = 2 * @sizeOf(u16) + GIVENS_SIZE;
/// Solve entry: givens, then the board before; the marks before are appended (`MARKS_SIZE`).
const SOLVE_ENTRY_SIZE: usize = GIVENS_SIZE + BOARD_SIZE;
/// Mark entry: row<<4|col, digit<<4|old value.
const MARK_ENTRY_SIZE: usize = 2;
/// Appended to a mark entry: one byte, nonzero for an Auto Pencil edit.
const MARK_AUTO_SIZE: usize = 1;
/// Marks section, and the marks appended to a solve entry: one cell mask per digit, each stored like the givens mask.
const MARKS_SIZE: usize = board.DIMENSION_SIZE * GIVENS_SIZE;
comptime {
    std.debug.assert(SOLVE_ENTRY_SIZE + MARKS_SIZE <= std.math.maxInt(u8));
}
const NIBBLE_BITS: u3 = 4;
const NIBBLE_MASK: u8 = 0x0F;
const MAX_CELL_VALUE: u8 = 9;
/// Play section, first field: one byte, the `GameSource` value.
const SOURCE_SIZE: usize = 1;
/// Play section, second field: one byte of flags.
const PLAY_FLAGS_SIZE: usize = 1;
/// Play section, third field: the committed play time in milliseconds, one u64.
const ELAPSED_SIZE: usize = @sizeOf(u64);
/// Play flag: the Time dialog holds the stopwatch paused.
const PLAY_FLAG_TIMER_DIALOG: u8 = 0b01;
/// Play flag: the Auto Pencil struck and added planes follow the fixed fields.
const PLAY_FLAG_AUTO_EDITS: u8 = 0b10;
/// Bytes every play section holds before its optional Auto Pencil planes.
const PLAY_FIXED_SIZE: usize = SOURCE_SIZE + PLAY_FLAGS_SIZE + ELAPSED_SIZE;
/// The Auto Pencil planes a play section may add: struck, then added.
const PLAY_AUTO_SIZE: usize = 2 * MARKS_SIZE;
/// Sections every file holds: board, givens, history, status, marks and selection.
const REQUIRED_SECTION_COUNT: u16 = 6;

/// Whether the player made an Auto Pencil edit: either plane set holds a bit.
fn hasAutoEdits(self: *const state_mod.State) bool {
    const edits = self.board.auto_edits;
    for (edits.struck) |plane| {
        if (plane != 0) return true;
    }
    for (edits.added) |plane| {
        if (plane != 0) return true;
    }
    return false;
}

/// Whether the file holds a play section: written only when the game has a known source, play time,
/// a pause or Auto Pencil edits to say.
fn hasPlay(self: *const state_mod.State) bool {
    if (self.source != .unknown) return true;
    if (self.stopwatch.committed_ms != 0) return true;
    return self.is_timer_dialog or hasAutoEdits(self);
}

/// Bytes of the play section's payload.
fn playPayloadSize(self: *const state_mod.State) usize {
    const auto_size: usize = if (hasAutoEdits(self)) PLAY_AUTO_SIZE else 0;
    return PLAY_FIXED_SIZE + auto_size;
}

/// Write the play section: source, flags, committed time, then the Auto Pencil planes when there are edits.
fn writePlay(w: *ByteWriter, self: *const state_mod.State) void {
    const has_auto = hasAutoEdits(self);
    var flags: u8 = 0;
    if (self.is_timer_dialog) flags |= PLAY_FLAG_TIMER_DIALOG;
    if (has_auto) flags |= PLAY_FLAG_AUTO_EDITS;
    w.sectionPrefix(.play, playPayloadSize(self));
    w.int(u8, @backingInt(self.source));
    w.int(u8, flags);
    w.int(u64, self.stopwatch.committed_ms);
    if (!has_auto) return;
    writeMarks(w, self.board.auto_edits.struck);
    writeMarks(w, self.board.auto_edits.added);
}

/// Sections this state's file holds: the six every file has, plus the bookmark when the player pinned one
/// and the play section when the game has something to say.
fn sectionCount(self: *const state_mod.State) u16 {
    var count = REQUIRED_SECTION_COUNT;
    if (self.bookmark != null) count += 1;
    if (hasPlay(self)) count += 1;
    return count;
}

// ---------------------------------------------------------------------------
// Byte cursors
// ---------------------------------------------------------------------------

/// Appends little-endian fields to a buffer sized up front.
const ByteWriter = struct {
    buf: []u8,
    pos: usize = 0,

    fn bytes(self: *ByteWriter, data: []const u8) void {
        @memcpy(self.buf[self.pos..][0..data.len], data);
        self.pos += data.len;
    }

    fn int(self: *ByteWriter, comptime T: type, value: T) void {
        std.mem.writeInt(T, self.buf[self.pos..][0..@sizeOf(T)], value, .little);
        self.pos += @sizeOf(T);
    }

    fn sectionPrefix(self: *ByteWriter, tag: SectionTag, len: usize) void {
        self.int(u8, @backingInt(tag));
        self.int(u32, @intCast(len));
    }
};

/// Reads little-endian fields; running past the end is `InvalidSaveFile`, never a crash.
const ByteReader = struct {
    buf: []const u8,
    pos: usize = 0,

    fn take(self: *ByteReader, n: usize) Error![]const u8 {
        if (n > self.buf.len - self.pos) return error.InvalidSaveFile;
        const out = self.buf[self.pos..][0..n];
        self.pos += n;
        return out;
    }

    fn int(self: *ByteReader, comptime T: type) Error!T {
        const raw = try self.take(@sizeOf(T));
        return std.mem.readInt(T, raw[0..@sizeOf(T)], .little);
    }

    fn atEnd(self: ByteReader) bool {
        return self.pos == self.buf.len;
    }
};

// ---------------------------------------------------------------------------
// Write
// ---------------------------------------------------------------------------

/// Serialize full game state to a heap-allocated SUD0 buffer. Caller owns and frees it with `gpa`.
pub fn toSaveFormat(self: *const state_mod.State, gpa: std.mem.Allocator) ![]u8 {
    const status = statusBytes(self);
    const history_len = historyPayloadSize(&self.history);
    const total = HEADER_SIZE +
        SECTION_PREFIX_SIZE + BOARD_SIZE +
        SECTION_PREFIX_SIZE + GIVENS_SIZE +
        SECTION_PREFIX_SIZE + history_len +
        SECTION_PREFIX_SIZE + status.len +
        SECTION_PREFIX_SIZE + MARKS_SIZE +
        SECTION_PREFIX_SIZE + SELECTION_SIZE +
        (if (self.bookmark == null) 0 else SECTION_PREFIX_SIZE + POINTER_SIZE) +
        (if (hasPlay(self)) SECTION_PREFIX_SIZE + playPayloadSize(self) else 0);
    const buf = try gpa.alloc(u8, total);
    var w = ByteWriter{ .buf = buf };

    w.bytes(&SaveFileMagic);
    w.int(u16, SaveFileVersion);
    w.int(u16, sectionCount(self));

    w.sectionPrefix(.board, BOARD_SIZE);
    w.bytes(&board.toFlat(self.board));

    w.sectionPrefix(.givens, GIVENS_SIZE);
    w.int(u128, self.board.given_bits);

    w.sectionPrefix(.history, history_len);
    w.int(u16, @intCast(self.history.pointer));
    for (self.history.entries.items) |entry| writeEntry(&w, entry);

    w.sectionPrefix(.status, status.len);
    w.bytes(status);

    w.sectionPrefix(.marks, MARKS_SIZE);
    writeMarks(&w, self.board.mark_bits);

    w.sectionPrefix(.selection, SELECTION_SIZE);
    w.int(u8, if (self.selected) |s| packNibbles(s.row, s.col) else NO_SELECTION);
    w.int(u8, @intFromBool(self.is_pencil));

    // The bookmark is a file-space history position; the reader renumbers it as it skips entries.
    if (self.bookmark) |bookmark| {
        w.sectionPrefix(.bookmark, POINTER_SIZE);
        w.int(u16, bookmark);
    }

    if (hasPlay(self)) writePlay(&w, self);

    std.debug.assert(w.pos == total);
    return buf;
}

fn statusBytes(self: *const state_mod.State) []const u8 {
    const text = self.status.slice();
    return text[0..@min(text.len, MAX_STATUS_BYTES)];
}

fn entryPayloadSize(entry: mutation_history.MutationEntry) usize {
    return switch (entry) {
        .cell => CELL_ENTRY_SIZE + CELL_MARKS_SIZE + CELL_AUTO_SIZE,
        .solve_batch => SOLVE_ENTRY_SIZE + MARKS_SIZE,
        .mark => MARK_ENTRY_SIZE + MARK_AUTO_SIZE,
    };
}

fn historyPayloadSize(history: *const mutation_history.MutationHistory) usize {
    var size: usize = POINTER_SIZE;
    for (history.entries.items) |entry| size += ENTRY_PREFIX_SIZE + entryPayloadSize(entry);
    return size;
}

fn writeEntry(w: *ByteWriter, entry: mutation_history.MutationEntry) void {
    switch (entry) {
        .cell => |c| {
            w.int(u8, @backingInt(EntryTag.cell));
            w.int(u8, @intCast(entryPayloadSize(entry)));
            w.int(u8, packNibbles(c.row, c.col));
            w.int(u8, packNibbles(@backingInt(c.old_value), @backingInt(c.new_value)));
            w.int(u16, c.old_marks);
            w.int(u128, c.cleared_peers);
            w.int(u16, c.old_auto.struck);
            w.int(u16, c.old_auto.added);
            w.int(u128, c.cleared_added_peers);
        },
        .solve_batch => |snap| {
            w.int(u8, @backingInt(EntryTag.solve));
            w.int(u8, @intCast(entryPayloadSize(entry)));
            w.int(u128, snap.given_bits);
            w.bytes(&snap.flat);
            writeMarks(w, snap.mark_bits);
        },
        .mark => |m| {
            w.int(u8, @backingInt(EntryTag.mark));
            w.int(u8, @intCast(entryPayloadSize(entry)));
            w.int(u8, packNibbles(m.row, m.col));
            w.int(u8, packNibbles(@backingInt(m.digit), @backingInt(m.old_value)));
            w.int(u8, @intFromBool(m.auto));
        },
    }
}

fn writeMarks(w: *ByteWriter, planes: [board.DIMENSION_SIZE]board.CellMask) void {
    for (planes) |plane| w.int(u128, plane);
}

fn packNibbles(high: u4, low: u4) u8 {
    return (@as(u8, high) << NIBBLE_BITS) | @as(u8, low);
}

// ---------------------------------------------------------------------------
// Read
// ---------------------------------------------------------------------------

/// Sections found while reading; board and givens are required, history and status are optional.
const ReadSections = struct {
    flat: ?[BOARD_SIZE]u8 = null,
    given_bits: ?board.CellMask = null,
    history: ?[]const u8 = null,
    status: []const u8 = &.{},
    marks: [board.DIMENSION_SIZE]board.CellMask = @splat(0),
    /// The Auto Pencil edits; empty when the play section is absent (old files) or holds none.
    auto_edits: board.AutoEdits = .{},
    /// The bookmark's position in the file's entry list; renumbered once the entries are read.
    bookmark: ?u16 = null,
    /// The selected cell and pencil flag; defaults when the section is absent (old files).
    selected: ?event.CellCoord = null,
    is_pencil: bool = false,
    /// Where the puzzle came from; unknown when the play section is absent (old files) or holds a value this app lacks.
    source: state_mod.GameSource = .unknown,
    /// The committed play time; zero when the play section is absent (old files, or a game never played).
    elapsed_ms: u64 = 0,
    /// The Time dialog held the stopwatch paused when the game was saved; false when the play section is absent.
    is_timer_dialog: bool = false,
};

/// Deserialize a SUD0 buffer into a fresh State; the caller owns its history.
pub fn fromSaveFormat(gpa: std.mem.Allocator, buf: []const u8) Error!state_mod.State {
    var r = ByteReader{ .buf = buf };
    const magic = try r.take(SaveFileMagic.len);
    if (!std.mem.eql(u8, magic, &SaveFileMagic)) return error.InvalidSaveFile;
    if (try r.int(u16) != SaveFileVersion) return error.IncompatibleVersion;
    const section_count = try r.int(u16);

    var found = ReadSections{};
    for (0..section_count) |_| try readSection(&r, &found);

    const flat = found.flat orelse return error.InvalidSaveFile;
    const given_bits = found.given_bits orelse return error.InvalidSaveFile;
    var state = state_mod.State{
        .board = board.fromFlat(flat, .{ .given_bits = given_bits }) catch return error.InvalidSaveFile,
        .history = mutation_history.MutationHistory.init(gpa),
    };
    state.board.mark_bits = found.marks;
    state.board.auto_edits = found.auto_edits;
    errdefer state.history.deinit();
    if (found.history) |payload| {
        state.bookmark = try readHistory(&state.history, payload, found.bookmark);
    } else if (found.bookmark) |bookmark| {
        // Without a history section nothing is behind a move, so only move 0 can be placed.
        state.bookmark = if (bookmark == 0) 0 else null;
    }
    state.status.reset();
    if (found.status.len > 0) state.status.append(found.status[0..@min(found.status.len, MAX_STATUS_BYTES)]);
    state.selected = found.selected;
    state.is_pencil = found.is_pencil;
    state.source = found.source;
    state.stopwatch.committed_ms = found.elapsed_ms;
    // A game saved behind the Time dialog loads paused; any other loads to play from its time.
    state.is_timer_dialog = found.is_timer_dialog;
    state.stopwatch.paused = found.is_timer_dialog;
    return state;
}

fn readSection(r: *ByteReader, found: *ReadSections) Error!void {
    const tag: SectionTag = @fromBackingInt(@intCast(try r.int(u8)));
    const len = try r.int(u32);
    const payload = try r.take(len);
    switch (tag) {
        .board => {
            if (payload.len != BOARD_SIZE) return error.InvalidSaveFile;
            found.flat = payload[0..BOARD_SIZE].*;
        },
        .givens => {
            if (payload.len != GIVENS_SIZE) return error.InvalidSaveFile;
            found.given_bits = try readMask(payload[0..GIVENS_SIZE]);
        },
        .history => found.history = payload,
        .status => found.status = payload,
        .marks => {
            if (payload.len != MARKS_SIZE) return error.InvalidSaveFile;
            found.marks = try readMarks(payload[0..MARKS_SIZE]);
        },
        .bookmark => {
            if (payload.len != POINTER_SIZE) return error.InvalidSaveFile;
            found.bookmark = std.mem.readInt(u16, payload[0..POINTER_SIZE], .little);
        },
        .selection => {
            if (payload.len != SELECTION_SIZE) return error.InvalidSaveFile;
            const cell_byte = payload[0];
            if (cell_byte != NO_SELECTION) {
                const row = highNibble(cell_byte);
                const col = lowNibble(cell_byte);
                if (row >= board.DIMENSION_SIZE or col >= board.DIMENSION_SIZE) return error.InvalidSaveFile;
                found.selected = .{ .row = row, .col = col };
            }
            found.is_pencil = payload[1] != 0;
        },
        .play => try readPlay(payload, found),
        // Written by a newer app: skip it so the rest of the game still opens.
        _ => {},
    }
}

/// The play section: source, flags, committed time, and the Auto Pencil planes when the flags say they follow.
fn readPlay(payload: []const u8, found: *ReadSections) Error!void {
    if (payload.len < PLAY_FIXED_SIZE) return error.InvalidSaveFile;
    const flags = payload[SOURCE_SIZE];
    const has_auto = flags & PLAY_FLAG_AUTO_EDITS != 0;
    const auto_size: usize = if (has_auto) PLAY_AUTO_SIZE else 0;
    if (payload.len != PLAY_FIXED_SIZE + auto_size) return error.InvalidSaveFile;
    // A source value a newer app wrote reads as unknown rather than refusing the game.
    found.source = std.enums.fromInt(state_mod.GameSource, payload[0]) orelse .unknown;
    found.is_timer_dialog = flags & PLAY_FLAG_TIMER_DIALOG != 0;
    const elapsed = payload[SOURCE_SIZE + PLAY_FLAGS_SIZE ..][0..ELAPSED_SIZE];
    found.elapsed_ms = std.mem.readInt(u64, elapsed, .little);
    if (!has_auto) return;
    const planes = payload[PLAY_FIXED_SIZE..];
    found.auto_edits.struck = try readMarks(planes[0..MARKS_SIZE]);
    found.auto_edits.added = try readMarks(planes[MARKS_SIZE..][0..MARKS_SIZE]);
}

/// Rebuild history from its section and renumber the bookmark, if any, the same way as the undo
/// pointer: both count the known entries before their file position and ignore skipped ones.
/// A bookmark past the file's entries or past the undo pointer cannot be placed and is dropped.
fn readHistory(history: *mutation_history.MutationHistory, payload: []const u8, file_bookmark: ?u16) Error!?u16 {
    var r = ByteReader{ .buf = payload };
    const file_pointer = try r.int(u16);
    var file_index: usize = 0;
    var pointer: usize = 0;
    var known_before_bookmark: usize = 0;
    while (!r.atEnd()) : (file_index += 1) {
        const tag: EntryTag = @fromBackingInt(@intCast(try r.int(u8)));
        const len = try r.int(u8);
        const entry = try r.take(len);
        const known = try readEntry(history, tag, entry);
        if (!known) continue;
        if (file_index < file_pointer) pointer += 1;
        if (file_bookmark) |bookmark| {
            if (file_index < bookmark) known_before_bookmark += 1;
        }
    }
    if (file_pointer > file_index) return error.InvalidSaveFile;
    history.pointer = pointer;
    const bookmark = file_bookmark orelse return null;
    if (bookmark > file_index or known_before_bookmark > pointer) return null;
    return @intCast(known_before_bookmark);
}

/// Append one entry; false when the tag is unknown and the entry was skipped.
fn readEntry(history: *mutation_history.MutationHistory, tag: EntryTag, entry: []const u8) Error!bool {
    switch (tag) {
        .cell => {
            if (entry.len < CELL_ENTRY_SIZE) return error.InvalidSaveFile;
            const row = highNibble(entry[0]);
            const col = lowNibble(entry[0]);
            if (row >= board.DIMENSION_SIZE or col >= board.DIMENSION_SIZE) return error.InvalidSaveFile;
            var m: mutation_history.CellMutation = .{ .row = row, .col = col, .old_value = try cellValue(highNibble(entry[1])), .new_value = try cellValue(lowNibble(entry[1])) };
            // An entry written before marks has no marks fields; it reads as an edit that removed none.
            if (entry.len >= CELL_ENTRY_SIZE + CELL_MARKS_SIZE) {
                const marks = entry[CELL_ENTRY_SIZE..][0..CELL_MARKS_SIZE];
                m.old_marks = std.math.cast(board.MarkSet, std.mem.readInt(u16, marks[0..@sizeOf(u16)], .little)) orelse return error.InvalidSaveFile;
                m.cleared_peers = try readMask(marks[@sizeOf(u16)..][0..GIVENS_SIZE]);
            }
            // An entry written before Auto Pencil has no auto fields; it reads as an edit that cleared none.
            const auto_at = CELL_ENTRY_SIZE + CELL_MARKS_SIZE;
            if (entry.len >= auto_at + CELL_AUTO_SIZE) try readCellAuto(&m, entry[auto_at..][0..CELL_AUTO_SIZE]);
            try history.pushCell(m);
            return true;
        },
        .solve => {
            if (entry.len < SOLVE_ENTRY_SIZE) return error.InvalidSaveFile;
            var snap: mutation_history.BoardSnapshot = .{ .given_bits = try readMask(entry[0..GIVENS_SIZE]), .flat = undefined };
            @memcpy(&snap.flat, entry[GIVENS_SIZE..][0..BOARD_SIZE]);
            for (snap.flat) |v| _ = try cellValue(v);
            if (entry.len >= SOLVE_ENTRY_SIZE + MARKS_SIZE) snap.mark_bits = try readMarks(entry[SOLVE_ENTRY_SIZE..][0..MARKS_SIZE]);
            try history.pushSolve(snap);
            return true;
        },
        .mark => {
            if (entry.len < MARK_ENTRY_SIZE) return error.InvalidSaveFile;
            const row = highNibble(entry[0]);
            const col = lowNibble(entry[0]);
            if (row >= board.DIMENSION_SIZE or col >= board.DIMENSION_SIZE) return error.InvalidSaveFile;
            const digit = try cellValue(highNibble(entry[1]));
            if (digit == .zero) return error.InvalidSaveFile;
            // An entry written before Auto Pencil has no flag byte; it is a manual mark.
            const auto = entry.len >= MARK_ENTRY_SIZE + MARK_AUTO_SIZE and entry[MARK_ENTRY_SIZE] != 0;
            const old_value = try cellValue(lowNibble(entry[1]));
            try history.pushMark(.{ .row = row, .col = col, .digit = digit, .old_value = old_value, .auto = auto });
            return true;
        },
        _ => return false,
    }
}

/// Read a cell entry's Auto Pencil fields into `m`.
fn readCellAuto(m: *mutation_history.CellMutation, bytes: *const [CELL_AUTO_SIZE]u8) Error!void {
    const struck = std.mem.readInt(u16, bytes[0..@sizeOf(u16)], .little);
    const added = std.mem.readInt(u16, bytes[@sizeOf(u16)..][0..@sizeOf(u16)], .little);
    m.old_auto = .{
        .struck = std.math.cast(board.MarkSet, struck) orelse return error.InvalidSaveFile,
        .added = std.math.cast(board.MarkSet, added) orelse return error.InvalidSaveFile,
    };
    m.cleared_added_peers = try readMask(bytes[2 * @sizeOf(u16) ..][0..GIVENS_SIZE]);
}

/// A stored cell mask (givens or a mark plane), refused when a bit beyond the last cell is set.
fn readMask(bytes: *const [GIVENS_SIZE]u8) Error!board.CellMask {
    return std.math.cast(board.CellMask, std.mem.readInt(u128, bytes, .little)) orelse error.InvalidSaveFile;
}

/// The nine stored mark planes.
fn readMarks(bytes: *const [MARKS_SIZE]u8) Error![board.DIMENSION_SIZE]board.CellMask {
    var planes: [board.DIMENSION_SIZE]board.CellMask = undefined;
    for (&planes, 0..) |*plane, k| plane.* = try readMask(bytes[k * GIVENS_SIZE ..][0..GIVENS_SIZE]);
    return planes;
}

fn highNibble(byte: u8) u4 {
    return @intCast(byte >> NIBBLE_BITS);
}

fn lowNibble(byte: u8) u4 {
    return @intCast(byte & NIBBLE_MASK);
}

fn cellValue(raw: u8) Error!cell.CellValue {
    if (raw > MAX_CELL_VALUE) return error.InvalidSaveFile;
    return cell.rawToCellValue(raw);
}

// ---------------------------------------------------------------------------
// Tests (co-located)
// ---------------------------------------------------------------------------

/// A default-puzzle state with three cell edits, the pointer after the second, and a status.
fn sampleState(hist: *mutation_history.MutationHistory) !state_mod.State {
    var b = try board.fromPuzzle(_puzzle_gen.PuzzleGen.default());
    try b.setCell(0, 2, .seven);
    try hist.pushCell(.{ .row = 0, .col = 2, .old_value = .zero, .new_value = .seven });
    try b.setCell(1, 1, .three);
    try hist.pushCell(.{ .row = 1, .col = 1, .old_value = .zero, .new_value = .three });
    try b.setCell(4, 4, .one);
    try hist.pushCell(.{ .row = 4, .col = 4, .old_value = .zero, .new_value = .one });
    hist.pointer = 2;
    var st = state_mod.State{ .board = b, .history = hist.* };
    st.status.append("status line 1");
    return st;
}

fn expectSameHistory(want: mutation_history.MutationHistory, got: mutation_history.MutationHistory) !void {
    try std.testing.expectEqual(want.pointer, got.pointer);
    try std.testing.expectEqual(want.entries.items.len, got.entries.items.len);
    for (want.entries.items, got.entries.items) |w, g| {
        try std.testing.expectEqualDeep(w, g);
    }
}

/// Bytes of a section: tag, little-endian length, payload.
fn appendSection(list: *std.ArrayList(u8), tag: u8, payload: []const u8) !void {
    try list.append(std.testing.allocator, tag);
    var len: [4]u8 = undefined;
    std.mem.writeInt(u32, &len, @intCast(payload.len), .little);
    try list.appendSlice(std.testing.allocator, &len);
    try list.appendSlice(std.testing.allocator, payload);
}

test "save round-trip keeps board, givens, history with pointer, and status" {
    var hist = mutation_history.MutationHistory.init(std.testing.allocator);
    defer hist.deinit();
    const st = try sampleState(&hist);
    const buf = try toSaveFormat(&st, std.testing.allocator);
    defer std.testing.allocator.free(buf);

    var loaded = try fromSaveFormat(std.testing.allocator, buf);
    defer loaded.history.deinit();
    try std.testing.expect(board.equal(st.board, loaded.board));
    try expectSameHistory(st.history, loaded.history);
    try std.testing.expectEqualStrings("status line 1", loaded.status.optional().?);
}

test "save round-trip keeps a solve entry" {
    var b = try board.fromPuzzle(_puzzle_gen.PuzzleGen.easy());
    var hist = mutation_history.MutationHistory.init(std.testing.allocator);
    defer hist.deinit();
    try b.setCell(0, 0, .four);
    try hist.pushCell(.{ .row = 0, .col = 0, .old_value = .zero, .new_value = .four });
    try hist.pushSolve(.{ .given_bits = b.given_bits, .flat = board.toFlat(b) });
    const st = state_mod.State{ .board = b, .history = hist };

    const buf = try toSaveFormat(&st, std.testing.allocator);
    defer std.testing.allocator.free(buf);
    var loaded = try fromSaveFormat(std.testing.allocator, buf);
    defer loaded.history.deinit();
    try expectSameHistory(st.history, loaded.history);
}

test "header is magic, version 1 and the section count" {
    var hist = mutation_history.MutationHistory.init(std.testing.allocator);
    defer hist.deinit();
    const st = state_mod.State{ .board = try board.fromPuzzle(_puzzle_gen.PuzzleGen.easy()), .history = hist, .bookmark = 0 };
    const buf = try toSaveFormat(&st, std.testing.allocator);
    defer std.testing.allocator.free(buf);

    try std.testing.expectEqualStrings("SUD0", buf[0..4]);
    try std.testing.expectEqual(@as(u16, 1), std.mem.readInt(u16, buf[4..6], .little));
    try std.testing.expectEqual(REQUIRED_SECTION_COUNT + 1, std.mem.readInt(u16, buf[6..8], .little));
}

test "status is stored at its own length, not padded" {
    var hist = mutation_history.MutationHistory.init(std.testing.allocator);
    defer hist.deinit();
    var st = state_mod.State{ .board = try board.fromPuzzle(_puzzle_gen.PuzzleGen.easy()), .history = hist };
    const empty = try toSaveFormat(&st, std.testing.allocator);
    defer std.testing.allocator.free(empty);
    st.status.append("abc");
    const with_text = try toSaveFormat(&st, std.testing.allocator);
    defer std.testing.allocator.free(with_text);
    try std.testing.expectEqual(empty.len + 3, with_text.len);
}

test "an unknown section is skipped and the rest of the game opens" {
    var hist = mutation_history.MutationHistory.init(std.testing.allocator);
    defer hist.deinit();
    const st = try sampleState(&hist);
    const buf = try toSaveFormat(&st, std.testing.allocator);
    defer std.testing.allocator.free(buf);

    var list: std.ArrayList(u8) = .empty;
    defer list.deinit(std.testing.allocator);
    try list.appendSlice(std.testing.allocator, buf[0..HEADER_SIZE]);
    std.mem.writeInt(u16, list.items[6..8], std.mem.readInt(u16, list.items[6..8], .little) + 1, .little);
    try appendSection(&list, 200, "from a newer app");
    try list.appendSlice(std.testing.allocator, buf[HEADER_SIZE..]);

    var loaded = try fromSaveFormat(std.testing.allocator, list.items);
    defer loaded.history.deinit();
    try std.testing.expect(board.equal(st.board, loaded.board));
    try expectSameHistory(st.history, loaded.history);
}

/// Bytes of a history entry: tag, length, payload.
fn appendEntry(list: *std.ArrayList(u8), tag: EntryTag, payload: []const u8) !void {
    try list.appendSlice(std.testing.allocator, &.{ @backingInt(tag), @as(u8, @intCast(payload.len)) });
    try list.appendSlice(std.testing.allocator, payload);
}

/// A save of the default puzzle with board, givens, the given history payload, and the given
/// file-space bookmark (null writes no bookmark section).
fn appendSaveWithHistory(file: *std.ArrayList(u8), history: []const u8, bookmark: ?u16) !void {
    const b = try board.fromPuzzle(_puzzle_gen.PuzzleGen.default());
    try file.appendSlice(std.testing.allocator, &SaveFileMagic);
    const sections: u16 = if (bookmark == null) 3 else 4;
    try file.appendSlice(std.testing.allocator, &.{ 1, 0, @intCast(sections), 0 });
    try appendSection(file, @backingInt(SectionTag.board), &board.toFlat(b));
    var givens: [GIVENS_SIZE]u8 = undefined;
    std.mem.writeInt(u128, &givens, b.given_bits, .little);
    try appendSection(file, @backingInt(SectionTag.givens), &givens);
    try appendSection(file, @backingInt(SectionTag.history), history);
    if (bookmark) |value| {
        var payload: [POINTER_SIZE]u8 = undefined;
        std.mem.writeInt(u16, &payload, value, .little);
        try appendSection(file, @backingInt(SectionTag.bookmark), &payload);
    }
}

test "an unknown history entry is skipped and does not count toward the pointer" {
    var history: std.ArrayList(u8) = .empty;
    defer history.deinit(std.testing.allocator);
    // pointer 2 covers the unknown entry and the cell entry after it
    try history.appendSlice(std.testing.allocator, &.{ 2, 0 });
    try history.appendSlice(std.testing.allocator, &.{ 99, 3, 'x', 'y', 'z' });
    try appendEntry(&history, .cell, &.{ packNibbles(0, 2), packNibbles(0, 7) });

    var file: std.ArrayList(u8) = .empty;
    defer file.deinit(std.testing.allocator);
    try appendSaveWithHistory(&file, history.items, null);

    var loaded = try fromSaveFormat(std.testing.allocator, file.items);
    defer loaded.history.deinit();
    try std.testing.expectEqual(@as(usize, 1), loaded.history.entries.items.len);
    try std.testing.expectEqual(@as(usize, 1), loaded.history.pointer);
    try std.testing.expectEqual(cell.CellValue.seven, loaded.history.entries.items[0].cell.new_value);
}

test "every truncation of a save is refused, never a crash" {
    var hist = mutation_history.MutationHistory.init(std.testing.allocator);
    defer hist.deinit();
    const st = try sampleState(&hist);
    const buf = try toSaveFormat(&st, std.testing.allocator);
    defer std.testing.allocator.free(buf);
    for (0..buf.len) |cut| {
        try std.testing.expectError(error.InvalidSaveFile, fromSaveFormat(std.testing.allocator, buf[0..cut]));
    }
}

test "a section whose length runs past the end is refused" {
    var hist = mutation_history.MutationHistory.init(std.testing.allocator);
    defer hist.deinit();
    const st = try sampleState(&hist);
    const buf = try toSaveFormat(&st, std.testing.allocator);
    defer std.testing.allocator.free(buf);
    const len_at = HEADER_SIZE + @sizeOf(u8);
    std.mem.writeInt(u32, buf[len_at..][0..4], std.math.maxInt(u32), .little);
    try std.testing.expectError(error.InvalidSaveFile, fromSaveFormat(std.testing.allocator, buf));
}

test "an unknown version is refused, including old files that read as version 0" {
    var hist = mutation_history.MutationHistory.init(std.testing.allocator);
    defer hist.deinit();
    const st = try sampleState(&hist);
    const buf = try toSaveFormat(&st, std.testing.allocator);
    defer std.testing.allocator.free(buf);

    std.mem.writeInt(u16, buf[4..6], 2, .little);
    try std.testing.expectError(error.IncompatibleVersion, fromSaveFormat(std.testing.allocator, buf));
    // A pre-section file: magic, major 0, minor 0, patch 3, ...
    const old_header = SaveFileMagic ++ [_]u8{ 0, 0, 3, 0, 0, 0, 0 };
    try std.testing.expectError(error.IncompatibleVersion, fromSaveFormat(std.testing.allocator, &old_header));
}

test "a cell entry with an out-of-range value is refused" {
    var hist = mutation_history.MutationHistory.init(std.testing.allocator);
    defer hist.deinit();
    try std.testing.expectError(error.InvalidSaveFile, readEntry(&hist, .cell, &.{ packNibbles(0, 0), packNibbles(0, 12) }));
    try std.testing.expectError(error.InvalidSaveFile, readEntry(&hist, .cell, &.{ packNibbles(9, 0), packNibbles(0, 1) }));
}

test "a givens mask with a bit beyond the last cell is refused" {
    const b = try board.fromPuzzle(_puzzle_gen.PuzzleGen.default());
    var file: std.ArrayList(u8) = .empty;
    defer file.deinit(std.testing.allocator);
    try file.appendSlice(std.testing.allocator, &SaveFileMagic);
    try file.appendSlice(std.testing.allocator, &.{ 1, 0, 2, 0 });
    try appendSection(&file, @backingInt(SectionTag.board), &board.toFlat(b));
    var givens: [GIVENS_SIZE]u8 = undefined;
    std.mem.writeInt(u128, &givens, @as(u128, b.given_bits) | (@as(u128, 1) << board.CELL_COUNT), .little);
    try appendSection(&file, @backingInt(SectionTag.givens), &givens);

    try std.testing.expectError(error.InvalidSaveFile, fromSaveFormat(std.testing.allocator, file.items));
}

test "save round-trip keeps pencil marks and a mark toggle" {
    var hist = mutation_history.MutationHistory.init(std.testing.allocator);
    defer hist.deinit();
    var state = try sampleState(&hist);
    state.board.toggleMark(0, 3, .two);
    state.board.toggleMark(8, 8, .nine);
    try state.history.pushMark(.{ .row = 0, .col = 3, .digit = .two, .old_value = .zero });
    try state.history.pushMark(.{ .row = 4, .col = 4, .digit = .nine, .old_value = .one });

    const buf = try toSaveFormat(&state, std.testing.allocator);
    defer std.testing.allocator.free(buf);
    var loaded = try fromSaveFormat(std.testing.allocator, buf);
    defer loaded.history.deinit();

    try std.testing.expectEqual(state.board.mark_bits, loaded.board.mark_bits);
    try expectSameHistory(state.history, loaded.history);
}

test "a save without a marks section opens with no marks" {
    const b = try board.fromPuzzle(_puzzle_gen.PuzzleGen.default());
    var file: std.ArrayList(u8) = .empty;
    defer file.deinit(std.testing.allocator);
    try file.appendSlice(std.testing.allocator, &SaveFileMagic);
    try file.appendSlice(std.testing.allocator, &.{ 1, 0, 2, 0 });
    try appendSection(&file, @backingInt(SectionTag.board), &board.toFlat(b));
    var givens: [GIVENS_SIZE]u8 = undefined;
    std.mem.writeInt(u128, &givens, b.given_bits, .little);
    try appendSection(&file, @backingInt(SectionTag.givens), &givens);

    var loaded = try fromSaveFormat(std.testing.allocator, file.items);
    defer loaded.history.deinit();
    for (loaded.board.mark_bits) |plane| try std.testing.expectEqual(@as(board.CellMask, 0), plane);
}

/// A cell edit that removed marks and a solve with marks before it, as the engine records them.
fn pushMarkedEdits(hist: *mutation_history.MutationHistory) !void {
    try hist.pushCell(.{
        .row = 0,
        .col = 2,
        .old_value = .zero,
        .new_value = .seven,
        .old_marks = 0b1_0100_0001,
        .cleared_peers = board.cellBit(0, 3) | board.cellBit(5, 2) | board.cellBit(1, 1),
    });
    var marks: [board.DIMENSION_SIZE]board.CellMask = @splat(0);
    marks[board.markPlane(.four)] = board.cellBit(8, 8) | board.cellBit(3, 3);
    try hist.pushSolve(.{ .given_bits = 1, .flat = @splat(0), .mark_bits = marks });
}

test "save round-trip keeps the marks a cell edit removed and the marks before a solve" {
    var hist = mutation_history.MutationHistory.init(std.testing.allocator);
    defer hist.deinit();
    try pushMarkedEdits(&hist);
    const st = state_mod.State{ .board = try board.fromPuzzle(_puzzle_gen.PuzzleGen.default()), .history = hist };

    const buf = try toSaveFormat(&st, std.testing.allocator);
    defer std.testing.allocator.free(buf);
    var loaded = try fromSaveFormat(std.testing.allocator, buf);
    defer loaded.history.deinit();
    try expectSameHistory(st.history, loaded.history);
}

test "save round-trip keeps the Auto Pencil edits and the auto fields of history entries" {
    var hist = mutation_history.MutationHistory.init(std.testing.allocator);
    defer hist.deinit();
    try hist.pushCell(.{
        .row = 0,
        .col = 2,
        .old_value = .zero,
        .new_value = .seven,
        .old_auto = .{ .struck = 0b0_0000_0110, .added = 0b1_0000_0000 },
        .cleared_added_peers = board.cellBit(0, 3) | board.cellBit(5, 2),
    });
    try hist.pushMark(.{ .row = 2, .col = 4, .digit = .six, .old_value = .three, .auto = true });
    var b = try board.fromPuzzle(_puzzle_gen.PuzzleGen.default());
    b.toggleAutoMark(0, 2, .four);
    b.toggleAutoMark(0, 3, .seven);
    const st = state_mod.State{ .board = b, .history = hist };

    const buf = try toSaveFormat(&st, std.testing.allocator);
    defer std.testing.allocator.free(buf);
    var loaded = try fromSaveFormat(std.testing.allocator, buf);
    defer loaded.history.deinit();
    try expectSameHistory(st.history, loaded.history);
    try std.testing.expectEqualDeep(st.board.auto_edits, loaded.board.auto_edits);
}

test "a save with no Auto Pencil edit writes no auto section" {
    var hist = mutation_history.MutationHistory.init(std.testing.allocator);
    defer hist.deinit();
    const st = state_mod.State{ .board = try board.fromPuzzle(_puzzle_gen.PuzzleGen.easy()), .history = hist };
    const buf = try toSaveFormat(&st, std.testing.allocator);
    defer std.testing.allocator.free(buf);
    try std.testing.expectEqual(REQUIRED_SECTION_COUNT, std.mem.readInt(u16, buf[6..8], .little));
}

/// A real save written by the app before the Auto Pencil sections existed.
const OLD_SAVE = @embedFile("../../test/fixtures/old_save_mark1.sud");

test "a real save from before Auto Pencil opens with no auto edits and keeps its game" {
    var loaded = try fromSaveFormat(std.testing.allocator, OLD_SAVE);
    defer loaded.history.deinit();
    const none = board.AutoEdits{};
    try std.testing.expectEqual(none, loaded.board.auto_edits);
    try std.testing.expect(loaded.history.entries.items.len > 0);
    try std.testing.expect(loaded.board.given_bits != 0);
    // Saving it again writes no auto section, so an older app reads the new file the same way.
    const again = try toSaveFormat(&loaded, std.testing.allocator);
    defer std.testing.allocator.free(again);
    var reloaded = try fromSaveFormat(std.testing.allocator, again);
    defer reloaded.history.deinit();
    try std.testing.expectEqual(board.toFlat(loaded.board), board.toFlat(reloaded.board));
    try std.testing.expectEqual(loaded.board.mark_bits, reloaded.board.mark_bits);
    try std.testing.expectEqual(none, reloaded.board.auto_edits);
}

test "an entry longer than this reader knows is read up to what it knows" {
    var want = mutation_history.MutationHistory.init(std.testing.allocator);
    defer want.deinit();
    try pushMarkedEdits(&want);
    try want.pushMark(.{ .row = 2, .col = 4, .digit = .six, .old_value = .three });
    want.pointer = 3;

    // Each entry as this app writes it, then bytes a newer app appended.
    const appended = [_]u8{ 0xAA, 0xBB, 0xCC };
    var history: std.ArrayList(u8) = .empty;
    defer history.deinit(std.testing.allocator);
    try history.appendSlice(std.testing.allocator, &.{ 3, 0 });
    for (want.entries.items) |entry| {
        var payload: [std.math.maxInt(u8)]u8 = undefined;
        var w = ByteWriter{ .buf = &payload };
        writeEntry(&w, entry);
        const known = payload[ENTRY_PREFIX_SIZE..w.pos];
        try history.appendSlice(std.testing.allocator, &.{ payload[0], @as(u8, @intCast(known.len + appended.len)) });
        try history.appendSlice(std.testing.allocator, known);
        try history.appendSlice(std.testing.allocator, &appended);
    }
    var file: std.ArrayList(u8) = .empty;
    defer file.deinit(std.testing.allocator);
    try appendSaveWithHistory(&file, history.items, null);

    var loaded = try fromSaveFormat(std.testing.allocator, file.items);
    defer loaded.history.deinit();
    try expectSameHistory(want, loaded.history);
}

test "cell and solve entries written before marks read as removing no marks" {
    var history: std.ArrayList(u8) = .empty;
    defer history.deinit(std.testing.allocator);
    try history.appendSlice(std.testing.allocator, &.{ 2, 0 });
    try appendEntry(&history, .cell, &.{ packNibbles(0, 2), packNibbles(0, 7) });
    var solve: [SOLVE_ENTRY_SIZE]u8 = @splat(0);
    solve[0] = 1;
    try appendEntry(&history, .solve, &solve);
    var file: std.ArrayList(u8) = .empty;
    defer file.deinit(std.testing.allocator);
    try appendSaveWithHistory(&file, history.items, null);

    var loaded = try fromSaveFormat(std.testing.allocator, file.items);
    defer loaded.history.deinit();
    const edit = loaded.history.entries.items[0].cell;
    try std.testing.expectEqual(cell.CellValue.seven, edit.new_value);
    try std.testing.expectEqual(@as(board.MarkSet, 0), edit.old_marks);
    try std.testing.expectEqual(@as(board.CellMask, 0), edit.cleared_peers);
    const no_marks: [board.DIMENSION_SIZE]board.CellMask = @splat(0);
    try std.testing.expectEqual(no_marks, loaded.history.entries.items[1].solve_batch.mark_bits);
}

test "an entry shorter than the fields every reader knows is refused" {
    var hist = mutation_history.MutationHistory.init(std.testing.allocator);
    defer hist.deinit();
    try std.testing.expectError(error.InvalidSaveFile, readEntry(&hist, .cell, &.{packNibbles(0, 2)}));
    try std.testing.expectError(error.InvalidSaveFile, readEntry(&hist, .mark, &.{packNibbles(0, 2)}));
    const short_solve: [SOLVE_ENTRY_SIZE - 1]u8 = @splat(0);
    try std.testing.expectError(error.InvalidSaveFile, readEntry(&hist, .solve, &short_solve));
}

test "save round-trip keeps the bookmark" {
    var hist = mutation_history.MutationHistory.init(std.testing.allocator);
    defer hist.deinit();
    var st = try sampleState(&hist);
    st.bookmark = 1;
    const buf = try toSaveFormat(&st, std.testing.allocator);
    defer std.testing.allocator.free(buf);

    var loaded = try fromSaveFormat(std.testing.allocator, buf);
    defer loaded.history.deinit();
    try std.testing.expectEqual(@as(?u16, 1), loaded.bookmark);
}

test "a save with no bookmark writes no bookmark section" {
    var hist = mutation_history.MutationHistory.init(std.testing.allocator);
    defer hist.deinit();
    const st = state_mod.State{ .board = try board.fromPuzzle(_puzzle_gen.PuzzleGen.easy()), .history = hist };
    const buf = try toSaveFormat(&st, std.testing.allocator);
    defer std.testing.allocator.free(buf);

    try std.testing.expectEqual(REQUIRED_SECTION_COUNT, std.mem.readInt(u16, buf[6..8], .little));
    var loaded = try fromSaveFormat(std.testing.allocator, buf);
    defer loaded.history.deinit();
    try std.testing.expectEqual(@as(?u16, null), loaded.bookmark);
}

test "save round-trip keeps the selected cell and pencil mode" {
    var hist = mutation_history.MutationHistory.init(std.testing.allocator);
    defer hist.deinit();
    var st = try sampleState(&hist);
    st.selected = .{ .row = 4, .col = 7 };
    st.is_pencil = true;
    const buf = try toSaveFormat(&st, std.testing.allocator);
    defer std.testing.allocator.free(buf);

    var loaded = try fromSaveFormat(std.testing.allocator, buf);
    defer loaded.history.deinit();
    try std.testing.expectEqual(@as(?event.CellCoord, .{ .row = 4, .col = 7 }), loaded.selected);
    try std.testing.expect(loaded.is_pencil);
}

test "a save without a selection section opens with nothing selected and pencil off" {
    const b = try board.fromPuzzle(_puzzle_gen.PuzzleGen.default());
    var file: std.ArrayList(u8) = .empty;
    defer file.deinit(std.testing.allocator);
    try file.appendSlice(std.testing.allocator, &SaveFileMagic);
    try file.appendSlice(std.testing.allocator, &.{ 1, 0, 2, 0 });
    try appendSection(&file, @backingInt(SectionTag.board), &board.toFlat(b));
    var givens: [GIVENS_SIZE]u8 = undefined;
    std.mem.writeInt(u128, &givens, b.given_bits, .little);
    try appendSection(&file, @backingInt(SectionTag.givens), &givens);

    var loaded = try fromSaveFormat(std.testing.allocator, file.items);
    defer loaded.history.deinit();
    try std.testing.expectEqual(@as(?event.CellCoord, null), loaded.selected);
    try std.testing.expect(!loaded.is_pencil);
}

test "a bookmark is renumbered by the known history entries before it" {
    var history: std.ArrayList(u8) = .empty;
    defer history.deinit(std.testing.allocator);
    // file pointer 3 over an unknown entry, a cell edit and a mark toggle
    try history.appendSlice(std.testing.allocator, &.{ 3, 0 });
    try history.appendSlice(std.testing.allocator, &.{ 99, 3, 'x', 'y', 'z' });
    try appendEntry(&history, .cell, &.{ packNibbles(0, 2), packNibbles(0, 7) });
    try appendEntry(&history, .mark, &.{ packNibbles(1, 1), packNibbles(4, 0) });

    var file: std.ArrayList(u8) = .empty;
    defer file.deinit(std.testing.allocator);
    try appendSaveWithHistory(&file, history.items, 3);

    var loaded = try fromSaveFormat(std.testing.allocator, file.items);
    defer loaded.history.deinit();
    try std.testing.expectEqual(@as(usize, 2), loaded.history.pointer);
    try std.testing.expectEqual(@as(?u16, 2), loaded.bookmark);
}

test "a bookmark at move 0 is kept and one past the file's history is dropped" {
    var history: std.ArrayList(u8) = .empty;
    defer history.deinit(std.testing.allocator);
    // pointer 0 with one entry still ahead of it: redo is available after a rewind.
    try history.appendSlice(std.testing.allocator, &.{ 0, 0 });
    try appendEntry(&history, .cell, &.{ packNibbles(0, 2), packNibbles(0, 7) });

    var kept: std.ArrayList(u8) = .empty;
    defer kept.deinit(std.testing.allocator);
    try appendSaveWithHistory(&kept, history.items, 0);
    var loaded = try fromSaveFormat(std.testing.allocator, kept.items);
    defer loaded.history.deinit();
    try std.testing.expectEqual(@as(?u16, 0), loaded.bookmark);

    // A bookmark ahead of everything the file holds cannot be placed; the game still opens.
    var dropped: std.ArrayList(u8) = .empty;
    defer dropped.deinit(std.testing.allocator);
    try appendSaveWithHistory(&dropped, history.items, 5);
    var unplaced = try fromSaveFormat(std.testing.allocator, dropped.items);
    defer unplaced.history.deinit();
    try std.testing.expectEqual(@as(?u16, null), unplaced.bookmark);
}

/// A play section carrying source `value`, no flags and no time, appended to `file`.
fn appendSourceSection(file: *std.ArrayList(u8), value: u8) !void {
    var payload: [PLAY_FIXED_SIZE]u8 = @splat(0);
    payload[0] = value;
    try appendSection(file, @backingInt(SectionTag.play), &payload);
}

test "save round-trip keeps the game source" {
    var hist = mutation_history.MutationHistory.init(std.testing.allocator);
    defer hist.deinit();
    for ([_]state_mod.GameSource{ .generated, .imported }) |source| {
        const st = state_mod.State{
            .board = try board.fromPuzzle(_puzzle_gen.PuzzleGen.easy()),
            .history = hist,
            .source = source,
        };
        const buf = try toSaveFormat(&st, std.testing.allocator);
        defer std.testing.allocator.free(buf);
        try std.testing.expectEqual(REQUIRED_SECTION_COUNT + 1, std.mem.readInt(u16, buf[6..8], .little));
        var loaded = try fromSaveFormat(std.testing.allocator, buf);
        defer loaded.history.deinit();
        try std.testing.expectEqual(source, loaded.source);
    }
}

test "an unknown source writes no section and a file with none reads as unknown" {
    var hist = mutation_history.MutationHistory.init(std.testing.allocator);
    defer hist.deinit();
    const st = state_mod.State{ .board = try board.fromPuzzle(_puzzle_gen.PuzzleGen.easy()), .history = hist };
    const buf = try toSaveFormat(&st, std.testing.allocator);
    defer std.testing.allocator.free(buf);
    try std.testing.expectEqual(REQUIRED_SECTION_COUNT, std.mem.readInt(u16, buf[6..8], .little));
    var loaded = try fromSaveFormat(std.testing.allocator, buf);
    defer loaded.history.deinit();
    try std.testing.expectEqual(state_mod.GameSource.unknown, loaded.source);
}

test "a source value this app lacks reads as unknown and the game still opens" {
    const b = try board.fromPuzzle(_puzzle_gen.PuzzleGen.easy());
    var file: std.ArrayList(u8) = .empty;
    defer file.deinit(std.testing.allocator);
    try file.appendSlice(std.testing.allocator, &SaveFileMagic);
    try file.appendSlice(std.testing.allocator, &.{ 1, 0, 3, 0 });
    try appendSection(&file, @backingInt(SectionTag.board), &board.toFlat(b));
    var givens: [GIVENS_SIZE]u8 = undefined;
    std.mem.writeInt(u128, &givens, b.given_bits, .little);
    try appendSection(&file, @backingInt(SectionTag.givens), &givens);
    try appendSourceSection(&file, 200);

    var loaded = try fromSaveFormat(std.testing.allocator, file.items);
    defer loaded.history.deinit();
    try std.testing.expectEqual(state_mod.GameSource.unknown, loaded.source);
}

test "save round-trip keeps the committed play time" {
    var hist = mutation_history.MutationHistory.init(std.testing.allocator);
    defer hist.deinit();
    var st = state_mod.State{ .board = try board.fromPuzzle(_puzzle_gen.PuzzleGen.easy()), .history = hist };
    st.stopwatch.committed_ms = 23 * 60_000 + 4_000;
    const buf = try toSaveFormat(&st, std.testing.allocator);
    defer std.testing.allocator.free(buf);
    try std.testing.expectEqual(REQUIRED_SECTION_COUNT + 1, std.mem.readInt(u16, buf[6..8], .little));
    var loaded = try fromSaveFormat(std.testing.allocator, buf);
    defer loaded.history.deinit();
    try std.testing.expectEqual(st.stopwatch.committed_ms, loaded.stopwatch.committed_ms);
}

test "a stopwatch the Time dialog holds is saved with its time and loads paused" {
    var hist = mutation_history.MutationHistory.init(std.testing.allocator);
    defer hist.deinit();
    var st = state_mod.State{ .board = try board.fromPuzzle(_puzzle_gen.PuzzleGen.easy()), .history = hist };
    st.stopwatch.committed_ms = 7_000;
    st.is_timer_dialog = true;
    const buf = try toSaveFormat(&st, std.testing.allocator);
    defer std.testing.allocator.free(buf);
    var loaded = try fromSaveFormat(std.testing.allocator, buf);
    defer loaded.history.deinit();
    try std.testing.expect(loaded.is_timer_dialog);
    try std.testing.expect(loaded.stopwatch.paused);
    try std.testing.expectEqual(@as(u64, 7_000), loaded.stopwatch.committed_ms);
}

test "a stopwatch paused with no dialog saves its time and loads to play" {
    var hist = mutation_history.MutationHistory.init(std.testing.allocator);
    defer hist.deinit();
    var st = state_mod.State{ .board = try board.fromPuzzle(_puzzle_gen.PuzzleGen.easy()), .history = hist };
    st.stopwatch.committed_ms = 7_000;
    st.stopwatch.paused = true;
    const buf = try toSaveFormat(&st, std.testing.allocator);
    defer std.testing.allocator.free(buf);
    var loaded = try fromSaveFormat(std.testing.allocator, buf);
    defer loaded.history.deinit();
    try std.testing.expect(!loaded.is_timer_dialog);
    try std.testing.expect(!loaded.stopwatch.paused);
    try std.testing.expectEqual(@as(u64, 7_000), loaded.stopwatch.committed_ms);
}

test "a stopwatch the Time dialog holds, with no time, still writes the play section" {
    var hist = mutation_history.MutationHistory.init(std.testing.allocator);
    defer hist.deinit();
    var st = state_mod.State{ .board = try board.fromPuzzle(_puzzle_gen.PuzzleGen.easy()), .history = hist };
    st.is_timer_dialog = true;
    const buf = try toSaveFormat(&st, std.testing.allocator);
    defer std.testing.allocator.free(buf);
    try std.testing.expectEqual(REQUIRED_SECTION_COUNT + 1, std.mem.readInt(u16, buf[6..8], .little));
}

test "the game source, time, pause and Auto Pencil edits share one play section" {
    var hist = mutation_history.MutationHistory.init(std.testing.allocator);
    defer hist.deinit();
    var st = state_mod.State{
        .board = try board.fromPuzzle(_puzzle_gen.PuzzleGen.easy()),
        .history = hist,
        .source = .imported,
    };
    st.stopwatch.committed_ms = 1_000;
    st.board.auto_edits.struck[0] = 0b10;
    const buf = try toSaveFormat(&st, std.testing.allocator);
    defer std.testing.allocator.free(buf);
    try std.testing.expectEqual(REQUIRED_SECTION_COUNT + 1, std.mem.readInt(u16, buf[6..8], .little));
    var loaded = try fromSaveFormat(std.testing.allocator, buf);
    defer loaded.history.deinit();
    try std.testing.expectEqual(state_mod.GameSource.imported, loaded.source);
    try std.testing.expectEqual(@as(u64, 1_000), loaded.stopwatch.committed_ms);
    try std.testing.expectEqualDeep(st.board.auto_edits, loaded.board.auto_edits);
}

test "a game with no play time writes no elapsed section and a file with none reads as zero" {
    var hist = mutation_history.MutationHistory.init(std.testing.allocator);
    defer hist.deinit();
    const st = state_mod.State{ .board = try board.fromPuzzle(_puzzle_gen.PuzzleGen.easy()), .history = hist };
    const buf = try toSaveFormat(&st, std.testing.allocator);
    defer std.testing.allocator.free(buf);
    try std.testing.expectEqual(REQUIRED_SECTION_COUNT, std.mem.readInt(u16, buf[6..8], .little));
    var loaded = try fromSaveFormat(std.testing.allocator, buf);
    defer loaded.history.deinit();
    try std.testing.expectEqual(@as(u64, 0), loaded.stopwatch.committed_ms);
}
