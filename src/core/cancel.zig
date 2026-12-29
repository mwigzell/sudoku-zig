//! Cooperative cancel: the one question a long-running core task asks, "did the player cancel?". Core cannot
//! run a thread, so the platform supplies the answer (a flag it sets from the context that hears the player)
//! and every slow loop polls it between small steps.
//!
//! One cancelable task runs at a time. A poll carries no task identity, so a Cancel stops whatever polls the
//! flag, and the end of one run clears it. Two concurrent cancelable tasks need one `CancelPoll` (and one
//! platform flag) each; that is not built.

/// The platform's flag, installed by the adapter; `.{}` means nothing can cancel.
threadlocal var installed: CancelPoll = .{};
/// Whether a task holds the one task slot.
threadlocal var running: bool = false;
/// Set when a poll saw the player's Cancel; read once by `takeCancelled`.
threadlocal var cancelled: bool = false;

/// Answers "did the player cancel the running task?". The default never cancels.
pub const CancelPoll = struct {
    /// Passed back to `check_fn`; whatever the platform's flag needs.
    ctx: ?*anyopaque = null,
    /// The platform's answer; null means nothing can cancel the task.
    check_fn: ?*const fn (ctx: ?*anyopaque) bool = null,

    /// A poll that reads the platform's flag through `check_fn`.
    pub fn init(check_fn: *const fn (ctx: ?*anyopaque) bool, ctx: ?*anyopaque) CancelPoll {
        return .{ .ctx = ctx, .check_fn = check_fn };
    }

    /// Whether the player has cancelled.
    pub fn requested(self: CancelPoll) bool {
        const check_fn = self.check_fn orelse return false;
        return check_fn(self.ctx);
    }
};

/// Install the platform's cancel flag for the tasks that follow, and clear the cancelled latch.
pub fn install(poll: CancelPoll) void {
    installed = poll;
    cancelled = false;
}

/// The one poll every slow loop calls: whether the player cancelled. Latches a yes for `takeCancelled`.
pub fn requested() bool {
    if (!installed.requested()) return false;
    cancelled = true;
    return true;
}

/// Whether a poll saw Cancel since the last call; reading clears it.
pub fn takeCancelled() bool {
    const seen = cancelled;
    cancelled = false;
    return seen;
}

/// The holder of the one task slot: `begin` fails while another task runs, `end` frees the slot.
pub const Task = struct {
    /// Take the slot and clear the cancelled latch; `error.TaskBusy` when a task already runs.
    pub fn begin() error{TaskBusy}!Task {
        if (running) return error.TaskBusy;
        running = true;
        cancelled = false;
        return .{};
    }

    /// Free the slot. The cancelled latch stays for `takeCancelled`.
    pub fn end(_: Task) void {
        running = false;
    }
};

const std = @import("std");

fn alwaysCancelled(_: ?*anyopaque) bool {
    return true;
}

fn flagCancelled(ctx: ?*anyopaque) bool {
    const flag: *const bool = @ptrCast(@alignCast(ctx.?));
    return flag.*;
}

test "a default poll never cancels" {
    try std.testing.expect(!(CancelPoll{}).requested());
}

test "requested latches a cancel until it is taken" {
    install(CancelPoll.init(alwaysCancelled, null));
    defer install(.{});
    try std.testing.expect(requested());
    try std.testing.expect(takeCancelled());
    try std.testing.expect(!takeCancelled());
}

test "nothing installed never cancels" {
    install(.{});
    try std.testing.expect(!requested());
    try std.testing.expect(!takeCancelled());
}

test "a second task is refused while one runs" {
    const first = try Task.begin();
    try std.testing.expectError(error.TaskBusy, Task.begin());
    first.end();
    const second = try Task.begin();
    second.end();
}

test "a poll asks the platform's check" {
    try std.testing.expect(CancelPoll.init(alwaysCancelled, null).requested());
    var flag = false;
    const poll = CancelPoll.init(flagCancelled, &flag);
    try std.testing.expect(!poll.requested());
    flag = true;
    try std.testing.expect(poll.requested());
}
