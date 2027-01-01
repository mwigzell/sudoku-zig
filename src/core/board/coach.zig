//! The sudoku.coach "Current State" string (`SCv7_32_…`): decoded here and nowhere else, so every
//! front end reads it the same way. Text in, a `Board` out; no allocation, no logging.

const std = @import("std");
const board = @import("board.zig");
const conflict = @import("conflict.zig");
const serial = @import("serial.zig");

const flate = std.compress.flate;

/// Every coach string starts with this: format version, then the base32 radix.
pub const PREFIX = "SCv7_32_";

/// Longest base32 payload read; a real 9x9 string is under 500 characters.
const MAX_TOKEN_LEN: usize = 4096;
/// Bits one base32 character carries.
const BITS_PER_CHAR: u3 = 5;
/// Largest inflated JSON read; a real 9x9 state is under 2 KiB.
const MAX_JSON_LEN: usize = 16 * 1024;
/// Working memory for the JSON parser (its strings are copied here, never to a heap).
const JSON_SCRATCH_LEN: usize = 32 * 1024;
/// The only grid size the game plays.
const GRID_SIZE: i64 = 9;
/// Coach's candidate mask has bit d set for digit d, so bit 0 is never used.
const COACH_MASK_MAX: u16 = 0b11_1111_1110;

/// Why a string is not a coach board the game can load.
pub const Error = error{
    /// No `SCv7_32_` string in the text.
    NotCoach,
    /// The payload is longer than any real state (`find` ends a token at a non-base32 character).
    BadBase32,
    /// The payload does not inflate as zlib.
    BadZlib,
    /// The inflated text is not the JSON the format defines.
    BadJson,
    /// The grid is not 9x9 or a digit string is not 81 digits.
    WrongSize,
    /// The candidate list is not 81 valid masks.
    BadCandidates,
    /// The givens repeat a digit in a row, column or box, or a digit contradicts a given.
    Clash,
};

/// What `decode` reads from the JSON.
const Wire = struct {
    gridSize: i64,
    givenDigits: []const u8,
    userDigits: []const u8,
    userCellCandidates: []const u8,
};

/// The string as text, found inside anything around it, or null when there is none.
/// A link such as `https://sudoku.coach/en/play/SCv7_32_…` and a bare string both work.
pub fn find(text: []const u8) ?[]const u8 {
    const start = std.mem.indexOf(u8, text, PREFIX) orelse return null;
    const rest = text[start + PREFIX.len ..];
    var len: usize = 0;
    while (len < rest.len and base32Value(rest[len]) != null) : (len += 1) {}
    return text[start .. start + PREFIX.len + len];
}

/// Load the coach string in `text` as a board: givens fixed, the player's digits placed, and the
/// player's candidate marks set. Returns an error and builds nothing when the text is not valid.
pub fn decodeBoard(text: []const u8) Error!board.Board {
    const token = find(text) orelse return Error.NotCoach;
    var bytes: [MAX_TOKEN_LEN * BITS_PER_CHAR / 8 + 1]u8 = undefined;
    const packed_bytes = try unpackBase32(token[PREFIX.len..], &bytes);
    var json: [MAX_JSON_LEN]u8 = undefined;
    const inflated = try inflate(packed_bytes, &json);
    var scratch: [JSON_SCRATCH_LEN]u8 = undefined;
    var fba = std.heap.FixedBufferAllocator.init(&scratch);
    // leak-checked-by: the fixed buffer is on the stack; nothing reaches a heap.
    const parsed = std.json.parseFromSlice(Wire, fba.allocator(), inflated, .{
        .ignore_unknown_fields = true,
    }) catch return Error.BadJson;
    return boardFromWire(parsed.value);
}

/// Base32 (`0-9a-v`) character value, or null for any other character.
fn base32Value(ch: u8) ?u8 {
    return switch (ch) {
        '0'...'9' => ch - '0',
        'a'...'v' => ch - 'a' + 10,
        else => null,
    };
}

/// Pack base32 characters, five bits each and most significant first, into whole bytes in `out`.
/// Bits left over after the last whole byte are padding and dropped.
fn unpackBase32(chars: []const u8, out: []u8) Error![]const u8 {
    if (chars.len > MAX_TOKEN_LEN) return Error.BadBase32;
    var acc: u16 = 0;
    var have: u4 = 0;
    var len: usize = 0;
    for (chars) |ch| {
        const value = base32Value(ch) orelse return Error.BadBase32;
        acc = (acc << BITS_PER_CHAR) | value;
        have += BITS_PER_CHAR;
        if (have >= 8) {
            have -= 8;
            out[len] = @truncate(acc >> have);
            len += 1;
        }
    }
    return out[0..len];
}

/// Inflate a zlib stream into `out`; the result is the filled prefix.
fn inflate(zipped: []const u8, out: []u8) Error![]const u8 {
    var input: std.Io.Reader = .fixed(zipped);
    var window: [flate.max_window_len]u8 = undefined;
    var inflater: flate.Decompress = .init(&input, .zlib, &window);
    var sink: std.Io.Writer = .fixed(out);
    _ = inflater.reader.streamRemaining(&sink) catch return Error.BadZlib;
    return sink.buffered();
}

/// Build the board a parsed state describes, or say why it cannot be one.
fn boardFromWire(wire: Wire) Error!board.Board {
    if (wire.gridSize != GRID_SIZE) return Error.WrongSize;
    if (wire.givenDigits.len != board.CELL_COUNT) return Error.WrongSize;
    if (wire.userDigits.len != board.CELL_COUNT) return Error.WrongSize;
    const givens = try digitsOf(wire.givenDigits);
    const entered = try digitsOf(wire.userDigits);
    try requireNoClash(givens);

    var flat: [board.CELL_COUNT]u8 = undefined;
    var given_mask: board.CellMask = 0;
    for (&flat, givens, entered, 0..) |*cell_value, given, user, i| {
        if (given != 0 and user != 0 and given != user) return Error.Clash;
        cell_value.* = if (given != 0) given else user;
        if (given != 0) given_mask |= board.indexBit(i);
    }
    var result = serial.fromFlat(flat, .{ .given_bits = given_mask }) catch return Error.WrongSize;
    try setMarks(&result, wire.userCellCandidates);
    return result;
}

/// The digit 0 to 9 of each character of an 81-character string.
fn digitsOf(chars: []const u8) Error![board.CELL_COUNT]u8 {
    var digits: [board.CELL_COUNT]u8 = undefined;
    for (&digits, chars) |*digit, ch| {
        if (ch < '0' or ch > '9') return Error.WrongSize;
        digit.* = ch - '0';
    }
    return digits;
}

/// The givens alone must not repeat a digit in a row, column or box.
fn requireNoClash(givens: [board.CELL_COUNT]u8) Error!void {
    var only_givens = serial.fromFlat(givens, .{}) catch return Error.WrongSize;
    conflict.validate(&only_givens);
    if (only_givens.conflict_bits != 0) return Error.Clash;
}

/// Give each empty cell the marks in `list`: 81 masks joined by `-`, bit d set for digit d.
fn setMarks(result: *board.Board, list: []const u8) Error!void {
    var masks = std.mem.splitScalar(u8, list, '-');
    for (0..board.CELL_COUNT) |i| {
        const item = masks.next() orelse return Error.BadCandidates;
        const mask = std.fmt.parseInt(u16, item, 10) catch return Error.BadCandidates;
        if (mask > COACH_MASK_MAX or mask & 1 != 0) return Error.BadCandidates;
        const row: u4 = @intCast(i / board.DIMENSION_SIZE);
        const col: u4 = @intCast(i % board.DIMENSION_SIZE);
        const marks: board.MarkSet = @intCast(mask >> 1);
        if (result.cells[i].value == .zero) result.setMarks(row, col, marks);
    }
    if (masks.next() != null) return Error.BadCandidates;
}

// ---------------------------------------------------------------------------
// Tests (co-located)
// ---------------------------------------------------------------------------

/// A real sudoku.coach state, for tests: 25 givens, the player's digits and candidate marks.
pub const FIXTURE = "SCv7_32_f2ebakiddf1j037t5uv3c1npbfkjapfcnrhtg89k4o2440j9afccdvnr4j3uiegqfbd9tc95bcfuuaf4aeq57ltsegfl3r6b88ecevksku9thfuife6c6stc5vnq442jdgbffb8gdlrojgt1detj7p89c1s07o104jft5llkgf3p5329hs33019iri9c5mf4e8egcl30n50691jaikh8kfo6676aee6tho84g1g9u2mb9l302h1cjki8ta6uo32ih4j4r9kme74sroqg0fmko9nous4qlm7nakuj8najjshv6e75kk3eid2an1dtloflfiu3p9t8q95ev99ib834g1l4m4ef1r5qg395n6r22oiucej5qoj2tu452oopvan489nnvhs1b6sdn1kipksnuflb64traoqlp5cbsab9v6j75pejf2eauvv96ra8k1ppus85vnrctiqqc";
const FIXTURE_GIVENS = "000006300507000004000200076890003000003080400000000005002000000450070008781049000";
const FIXTURE_BOARD = "000756381567030924318294576895403000003080400000900835032010040450372008781649253";

test "decodeBoard loads the fixture's givens as fixed and the player's digits" {
    const loaded = try decodeBoard(FIXTURE);
    const expected_board = try serial.fromPuzzle(FIXTURE_BOARD);
    for (loaded.cells, expected_board.cells) |actual, expected| {
        try std.testing.expectEqual(expected.value, actual.value);
    }
    const givens = try serial.fromPuzzle(FIXTURE_GIVENS);
    try std.testing.expectEqual(givens.given_bits, loaded.given_bits);
}

test "decodeBoard loads the fixture's candidate marks" {
    const loaded = try decodeBoard(FIXTURE);
    // Coach mask 516 = digits 2 and 9 on cell A1 (bit d = digit d).
    const two_and_nine = (@as(board.MarkSet, 1) << 1) | (@as(board.MarkSet, 1) << 8);
    try std.testing.expectEqual(two_and_nine, loaded.candidates(0, 0));
}

test "find takes the string out of a link and out of surrounding text" {
    const link = "https://sudoku.coach/en/play/" ++ FIXTURE ++ "?x=1";
    try std.testing.expectEqualStrings(FIXTURE, find(link).?);
    try std.testing.expectEqualStrings(FIXTURE, find("  " ++ FIXTURE ++ "\n").?);
    try std.testing.expect(find(FIXTURE_BOARD) == null);
}

test "decodeBoard refuses text that is not a coach string" {
    try std.testing.expectError(Error.NotCoach, decodeBoard(FIXTURE_BOARD));
}

test "decodeBoard refuses a payload that is not zlib" {
    try std.testing.expectError(Error.BadZlib, decodeBoard("SCv7_32_abcdefabcdef"));
}

test "decodeBoard refuses a damaged payload" {
    const damaged = FIXTURE[0 .. FIXTURE.len / 2];
    try std.testing.expectError(Error.BadZlib, decodeBoard(damaged));
}

test "decodeBoard refuses a payload longer than any real state" {
    const too_long = PREFIX ++ @as([]const u8, &@as([MAX_TOKEN_LEN + 1]u8, @splat('0')));
    try std.testing.expectError(Error.BadBase32, decodeBoard(too_long));
}

// The strings below are deflated JSON made to break one rule each.
const NOT_JSON = "SCv7_32_f2ecnipfa742ljmf0c00s9g35g";
const GRID_SIZE_4 = "SCv7_32_f2eamlia5v54o2eelh55bchiq58kljpc9f6n7iacpsm2illia8p0009jcc1g6ko3ecodm148hm0dhn6co894g6c30m6gqb60298602ih0990qp42uhcpgmoo3ac80d18t4k9a5l72qglkg2d02qs0e9l4v3jic9f4kpibc942lm93rh0gt5ba03hk59qo";
const SHORT_DIGITS = "SCv7_32_f2eamlia5v54o2eelh55bcliqh8kljpc9f6n7iacpsm2illia8p0009jcc1g6ko3ecodm148hm0dhn6co894g6c30m6gqb60298602ih0990qp42uhcpgmoo3ac80d18t4k9a5l72ogip00a72judp1o4vjaap564iba90h5eg3jil5a0k08lbi4m4";
/// A state whose givens repeat a digit, for tests.
pub const GIVENS_CLASH = "SCv7_32_f2eamlia5v54o2eelh55bcliqh8kljpc9f6n7iacpsm2illia8p3ad9g60o36dhg60qj0do0049i0dg2c9pj62qb41igo5hk6qo00iq0g4kk82a86m80jkj7c5n62q300b9a1953ahd9omg4mv081mg0da0n6qiehppm4niacp564i9ar0hdqg8eill031qkaetg";
const DIGIT_OVER_GIVEN = "SCv7_32_f2eamlia5v54o2eelh55bcliqh8kljpc9f6n7iacpsm2illia8p3a0026dhg60qj0dph1ku00i48r06orj6c44i8361gb38d5j014k30198g4kgdci1f8mcobcc1l6406gkeia4l2qjhdg9d8394c780mn03id97ossj2bp56cir290lci8o3rh0gt5ba044d19rk";
const SHORT_CANDIDATES = "SCv7_32_f2eamlia5v54o2eelh55bcliqh8kljpc9f6n7iacpsm2illia8p0009jcc1g6ko3ecodm148hm0dhn6co894g6c30m6gqb60298602ih0990qp42uhcpgmoo3ac80d18t4k9a5l72qglkg2d02qs0e9l4v3jic9f4kpibc942lm93bk1a8mg1hba6rv0";
const MASK_BIT_ZERO = "SCv7_32_f2eamlia5v54o2eelh55bcliqh8kljpc9f6n7iacpsm2illia8p0009jcc1g6ko3ecodm148hm0dhn6co894g6c30m6gqb60298602ih0990qp42uhcpgmoo3ac80d18t4k9a5l72qglkg2d02qs0e9l4v3jic9f4kpibc942li938deo7g8cill01srkkti";

test "decodeBoard names each way the JSON can be wrong" {
    try std.testing.expectError(Error.BadJson, decodeBoard(NOT_JSON));
    try std.testing.expectError(Error.WrongSize, decodeBoard(GRID_SIZE_4));
    try std.testing.expectError(Error.WrongSize, decodeBoard(SHORT_DIGITS));
    try std.testing.expectError(Error.Clash, decodeBoard(GIVENS_CLASH));
    try std.testing.expectError(Error.Clash, decodeBoard(DIGIT_OVER_GIVEN));
    try std.testing.expectError(Error.BadCandidates, decodeBoard(SHORT_CANDIDATES));
    try std.testing.expectError(Error.BadCandidates, decodeBoard(MASK_BIT_ZERO));
}
