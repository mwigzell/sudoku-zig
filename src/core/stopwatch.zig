//! Stopwatch — how long the game has been played: the committed time the file keeps, the segment now
//! running, and the pause rules. Time comes only through a `Clock` the platform supplies, so core
//! stays deterministic and tests inject a fake.

// Formatting buffers and the fake clock the tests drive.
const std = @import("std");

/// Milliseconds in one second.
const MS_PER_SECOND: u64 = 1000;
/// Seconds in one minute.
const SECONDS_PER_MINUTE: u64 = 60;
/// Minutes in one hour.
const MINUTES_PER_HOUR: u64 = 60;
/// The label wraps the time in brackets: `[23:04]`.
pub const LABEL_FMT = "[{s}]";
/// Time shown under one hour.
const MINUTES_FMT = "{d:0>2}:{d:0>2}";
/// Time shown from one hour on.
const HOURS_FMT = "{d}:{d:0>2}:{d:0>2}";
/// Longest time text: a u64 of hours, two colons and four digits, with room to spare.
const TIME_TEXT_CAP = 48;

/// The platform's time source: milliseconds on a monotonic scale. The platform supplies it once, native from
/// the OS clock, wasm from a host import, tests from a counter they step by hand.
pub const Clock = struct {
    /// Passed back to `read_fn`; whatever the platform's clock needs.
    context: ?*anyopaque = null,
    /// Returns the current time in milliseconds.
    read_fn: *const fn (?*anyopaque) u64,

    /// A clock that always reads zero: what an engine has until a platform installs its own, so a game
    /// built without one shows 0:00 and never changes.
    pub const frozen: Clock = .{ .read_fn = readFrozen };

    fn readFrozen(_: ?*anyopaque) u64 {
        return 0;
    }

    /// The current time in milliseconds.
    pub fn now(self: Clock) u64 {
        return self.read_fn(self.context);
    }
};

/// A formatted time, held in a buffer so building it allocates nothing.
pub const TimeText = struct {
    buf: [TIME_TEXT_CAP]u8 = undefined,
    len: usize = 0,

    /// `mm:ss`, or `h:mm:ss` from one hour on, for `elapsed_ms`.
    pub fn of(elapsed_ms: u64) TimeText {
        const total_seconds = elapsed_ms / MS_PER_SECOND;
        const seconds = total_seconds % SECONDS_PER_MINUTE;
        const total_minutes = total_seconds / SECONDS_PER_MINUTE;
        const minutes = total_minutes % MINUTES_PER_HOUR;
        const hours = total_minutes / MINUTES_PER_HOUR;
        var text: TimeText = .{};
        const written = if (hours == 0)
            std.fmt.bufPrint(&text.buf, MINUTES_FMT, .{ total_minutes, seconds })
        else
            std.fmt.bufPrint(&text.buf, HOURS_FMT, .{ hours, minutes, seconds });
        // TIME_TEXT_CAP holds the widest u64 time, so the write cannot run out.
        text.len = (written catch unreachable).len;
        return text;
    }

    /// The text.
    pub fn slice(self: *const TimeText) []const u8 {
        return self.buf[0..self.len];
    }
};

/// A label's text: the time in brackets, the one string every front end draws beside the file name.
pub const LabelText = struct {
    buf: [TIME_TEXT_CAP + LABEL_FMT.len]u8 = undefined,
    len: usize = 0,

    /// `[mm:ss]` for `time`.
    pub fn of(time: *const TimeText) LabelText {
        var text: LabelText = .{};
        const written = std.fmt.bufPrint(&text.buf, LABEL_FMT, .{time.slice()});
        // The buffer holds the bracketed widest time, so the write cannot run out.
        text.len = (written catch unreachable).len;
        return text;
    }

    /// The text.
    pub fn slice(self: *const LabelText) []const u8 {
        return self.buf[0..self.len];
    }
};

/// What a stopwatch is doing; the Time dialog's buttons and the label's look follow it.
pub const Phase = enum {
    /// Not counting and not paused: before play starts, and after a win.
    stopped,
    /// Counting.
    running,
    /// The player paused it in the Time dialog; it stays so until Play.
    paused,
};

/// The stopwatch of one game. `committed_ms` is saved with the game; the rest describes the present run
/// and is never saved, so a loaded game starts fresh from its committed time.
pub const Stopwatch = struct {
    /// Time counted up to the last pause, background, win or save; the file keeps it.
    committed_ms: u64 = 0,
    /// The clock reading the running segment began at; null when nothing is counting.
    running_since: ?u64 = null,
    /// The player paused it in the Time dialog.
    paused: bool = false,
    /// It was counting when the app went to the background, so coming back resumes it.
    resume_on_foreground: bool = false,

    /// What the stopwatch is doing now.
    pub fn phase(self: Stopwatch) Phase {
        if (self.running_since != null) return .running;
        return if (self.paused) .paused else .stopped;
    }

    /// Time counted so far at clock reading `now`: the committed time plus the running segment.
    pub fn elapsedMs(self: Stopwatch, now: u64) u64 {
        const since = self.running_since orelse return self.committed_ms;
        return self.committed_ms + (now -| since);
    }

    /// Fold the running segment into `committed_ms` and keep counting from `now`; a stopped or paused
    /// stopwatch has nothing to fold.
    pub fn commit(self: *Stopwatch, now: u64) void {
        self.committed_ms = self.elapsedMs(now);
        if (self.running_since != null) self.running_since = now;
    }

    /// Start counting from `now`, from the committed time. Play starts this way, and so does Play in the
    /// Time dialog and an undo of the win.
    pub fn start(self: *Stopwatch, now: u64) void {
        self.running_since = now;
        self.paused = false;
        self.resume_on_foreground = false;
    }

    /// Stop counting at `now`, keeping the time: a win.
    pub fn stop(self: *Stopwatch, now: u64) void {
        self.commit(now);
        self.running_since = null;
        self.paused = false;
        self.resume_on_foreground = false;
    }

    /// The player's Pause: stop counting at `now` and hold until Play. Only a running stopwatch pauses.
    pub fn pause(self: *Stopwatch, now: u64) void {
        if (self.running_since == null) return;
        self.commit(now);
        self.running_since = null;
        self.paused = true;
    }

    /// The app went to the background: stop counting at `now`, and remember to resume if it was counting.
    pub fn background(self: *Stopwatch, now: u64) void {
        if (self.running_since == null) return;
        self.commit(now);
        self.running_since = null;
        self.resume_on_foreground = true;
    }

    /// The app came back: resume from `now` only if the background pause interrupted a count.
    pub fn foreground(self: *Stopwatch, now: u64) void {
        if (!self.resume_on_foreground) return;
        self.start(now);
    }

    /// Forget all time: a new game begins at zero.
    pub fn reset(self: *Stopwatch) void {
        self.* = .{};
    }
};

/// The stopwatch as a front end draws it at one clock reading.
pub const View = struct {
    /// Time counted so far.
    elapsed_ms: u64,
    /// Whether it is counting, paused or stopped.
    phase: Phase,
    /// The time as `mm:ss` or `h:mm:ss`.
    time: TimeText,
    /// The time in brackets, drawn beside the file name; empty before play has begun.
    label: LabelText,

    /// The view of `stopwatch` at clock reading `now`.
    pub fn of(stopwatch: Stopwatch, now: u64) View {
        const elapsed = stopwatch.elapsedMs(now);
        const time = TimeText.of(elapsed);
        const phase = stopwatch.phase();
        // No game has begun play: nothing to show beside the file name.
        const unstarted = phase == .stopped and elapsed == 0;
        return .{
            .elapsed_ms = elapsed,
            .phase = phase,
            .time = time,
            .label = if (unstarted) .{} else LabelText.of(&time),
        };
    }
};

/// A clock the tests step by hand.
pub const FakeClock = struct {
    /// The reading `clock()` returns.
    ms: u64 = 0,

    /// The `Clock` over this fake; the fake must outlive it.
    pub fn clock(self: *FakeClock) Clock {
        return .{ .context = self, .read_fn = read };
    }

    fn read(context: ?*anyopaque) u64 {
        const self: *FakeClock = @ptrCast(@alignCast(context.?));
        return self.ms;
    }
};

test "time text is mm:ss under an hour and h:mm:ss from an hour" {
    const zero = TimeText.of(0);
    try std.testing.expectEqualStrings("00:00", zero.slice());
    const minutes = TimeText.of(23 * 60_000 + 4_000);
    try std.testing.expectEqualStrings("23:04", minutes.slice());
    const hour = TimeText.of(60 * 60_000);
    try std.testing.expectEqualStrings("1:00:00", hour.slice());
    const long = TimeText.of((2 * 60 * 60 + 5 * 60 + 9) * 1000);
    try std.testing.expectEqualStrings("2:05:09", long.slice());
}

test "a stopwatch that never started has no label, and a running one has" {
    var sw: Stopwatch = .{};
    try std.testing.expectEqualStrings("", View.of(sw, 0).label.slice());
    sw.start(0);
    try std.testing.expectEqualStrings("[00:00]", View.of(sw, 0).label.slice());
}

test "the label brackets the time" {
    const time = TimeText.of(23 * 60_000 + 4_000);
    const label = LabelText.of(&time);
    try std.testing.expectEqualStrings("[23:04]", label.slice());
}

test "a started stopwatch counts the clock's progress and a stopped one holds" {
    var sw: Stopwatch = .{};
    try std.testing.expectEqual(Phase.stopped, sw.phase());
    sw.start(1_000);
    try std.testing.expectEqual(Phase.running, sw.phase());
    try std.testing.expectEqual(@as(u64, 5_000), sw.elapsedMs(6_000));
    sw.stop(6_000);
    try std.testing.expectEqual(Phase.stopped, sw.phase());
    try std.testing.expectEqual(@as(u64, 5_000), sw.elapsedMs(99_000));
}

test "pause holds the time and start resumes from it" {
    var sw: Stopwatch = .{};
    sw.start(0);
    sw.pause(4_000);
    try std.testing.expectEqual(Phase.paused, sw.phase());
    try std.testing.expectEqual(@as(u64, 4_000), sw.elapsedMs(50_000));
    sw.start(50_000);
    try std.testing.expectEqual(@as(u64, 7_000), sw.elapsedMs(53_000));
}

test "background resumes only a count it interrupted" {
    var counting: Stopwatch = .{};
    counting.start(0);
    counting.background(2_000);
    try std.testing.expectEqual(@as(u64, 2_000), counting.elapsedMs(30_000));
    counting.foreground(30_000);
    try std.testing.expectEqual(@as(u64, 3_000), counting.elapsedMs(31_000));

    var paused: Stopwatch = .{};
    paused.start(0);
    paused.pause(2_000);
    paused.background(3_000);
    paused.foreground(9_000);
    try std.testing.expectEqual(Phase.paused, paused.phase());

    var stopped: Stopwatch = .{};
    stopped.foreground(1_000);
    try std.testing.expectEqual(Phase.stopped, stopped.phase());
}

test "commit folds the running segment and keeps counting" {
    var sw: Stopwatch = .{};
    sw.start(1_000);
    sw.commit(4_000);
    try std.testing.expectEqual(@as(u64, 3_000), sw.committed_ms);
    try std.testing.expectEqual(Phase.running, sw.phase());
    try std.testing.expectEqual(@as(u64, 5_000), sw.elapsedMs(6_000));
}

test "the fake clock reads what it was set to and the frozen clock reads zero" {
    var fake: FakeClock = .{ .ms = 12 };
    try std.testing.expectEqual(@as(u64, 12), fake.clock().now());
    try std.testing.expectEqual(@as(u64, 0), Clock.frozen.now());
}
