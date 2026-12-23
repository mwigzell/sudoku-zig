const std = @import("std");
const board = @import("board/board.zig");
const logger = @import("logger.zig");

const log = logger.Logger(.event);

/// Scratch buffer for assembling optional `.ok.status` text during one exec step.
/// Start empty; append from any number of sources; pass `optional()` into Event.
pub const EventMsg = struct {
    buf: [256]u8 = undefined,
    len: usize = 0,

    /// Clear the message buffer for the next exec step.
    pub fn reset(self: *EventMsg) void {
        self.len = 0;
    }

    /// Append one sentence, joining multiple sentences with a space.
    pub fn append(self: *EventMsg, part: []const u8) void {
        if (part.len == 0) return;
        if (self.len > 0) {
            const sep = " ";
            const sep_take = @min(sep.len, self.buf.len - self.len);
            if (sep_take == 0) return;
            @memcpy(self.buf[self.len..][0..sep_take], sep[0..sep_take]);
            self.len += sep_take;
        }
        const take = @min(part.len, self.buf.len - self.len);
        if (take == 0) return;
        @memcpy(self.buf[self.len..][0..take], part[0..take]);
        self.len += take;
    }

    /// Format and append one message fragment.
    pub fn appendFmt(self: *EventMsg, comptime fmt: []const u8, args: anytype) void {
        var stack: [128]u8 = undefined;
        const part = std.fmt.bufPrint(&stack, fmt, args) catch |err| {
            log.err("event message fragment does not fit its buffer: {s}", .{@errorName(err)});
            return;
        };
        self.append(part);
    }

    /// Return null when empty; otherwise return the assembled message slice.
    pub fn optional(self: *const EventMsg) ?[]const u8 {
        if (self.len == 0) return null;
        return self.buf[0..self.len];
    }

    /// Return the raw message slice (possibly empty).
    pub fn slice(self: *const EventMsg) []const u8 {
        return self.buf[0..self.len];
    }
};

/// A cell on the board, by row and column.
pub const CellCoord = struct {
    row: u4,
    col: u4,
};

/// Whether a status line is news. `set` is a message this command wrote (or an empty line it
/// cleared): a front end that speaks its status says it again. `preserve` is the durable status
/// the command left as it was: a front end keeps what it shows and says nothing.
pub const StatusLife = enum { set, preserve };

/// The status line one result shows: its words and whether they are news. It travels as one value
/// from the engine to every front end, so a front end never pairs text with a flag of its own.
pub const Status = struct {
    /// The sentence to show; null shows none.
    text: ?[]const u8,
    /// Whether `text` is news or the durable line left standing; see `StatusLife`.
    life: StatusLife,

    /// No status line, as news: the bar is emptied.
    pub const none: Status = .{ .text = null, .life = .set };

    /// `text` as news: a front end that speaks its status says it.
    pub fn set(text: ?[]const u8) Status {
        return .{ .text = text, .life = .set };
    }

    /// `text` as the durable line a command left standing: a front end keeps what it shows.
    pub fn preserve(text: ?[]const u8) Status {
        return .{ .text = text, .life = .preserve };
    }
};

/// Event union type — public output contract of GameEngine.exec().
pub const Event = union(enum) {
    ok: struct {
        board_view: board.Board.BoardView,
        /// The status line this command leaves, and whether it is news.
        status: Status,
        is_quit: bool,
        /// The board just became solved on this command: the flow shows the You-win dialog.
        just_won: bool = false,
        /// The command left a digit hilighted (`hilight_digit` on a placed digit); the Android
        /// shell buzzes on it.
        hilighted: bool = false,
    },
    error_msg: []const u8,
};
const puzzle_gen = @import("puzzle_gen/mod.zig");

test "EventMsg append joins sentences with a space" {
    var msg: EventMsg = .{};
    msg.append("First sentence.");
    msg.append("Second sentence.");
    try std.testing.expectEqualStrings("First sentence. Second sentence.", msg.slice());
    try std.testing.expectEqualStrings("First sentence. Second sentence.", msg.optional().?);
}

test "EventMsg optional is null when empty" {
    const msg: EventMsg = .{};
    try std.testing.expect(msg.optional() == null);
}

test "Event.ok is_quit defaults false" {
    var board_inst = try board.fromPuzzle(puzzle_gen.PuzzleGen.default());
    const view = board_inst.asView();

    const e: Event = .{ .ok = .{
        .board_view = view,
        .status = Status.none,
        .is_quit = false,
    } };
    switch (e) {
        .ok => |data| try std.testing.expect(!data.is_quit),
        .error_msg => return error.TestFailed,
    }
}

test "Event.ok is_quit can be set true" {
    var board_inst = try board.fromPuzzle(puzzle_gen.PuzzleGen.default());
    const view = board_inst.asView();

    const e: Event = .{ .ok = .{
        .board_view = view,
        .status = Status.none,
        .is_quit = true,
    } };
    switch (e) {
        .ok => |data| try std.testing.expect(data.is_quit),
        .error_msg => return error.TestFailed,
    }
}
