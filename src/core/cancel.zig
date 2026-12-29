//! Cooperative cancel: the one question a long-running core task asks, "did the player cancel?". Core cannot
//! run a thread, so the platform supplies the answer (a flag it sets from the context that hears the player)
//! and every slow loop polls it between small steps.
//!
//! One cancelable task runs at a time. A poll carries no task identity, so a Cancel stops whatever polls the
//! flag, and the end of one run clears it. Two concurrent cancelable tasks need one `CancelPoll` (and one
//! platform flag) each; that is not built.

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

test "a poll asks the platform's check" {
    try std.testing.expect(CancelPoll.init(alwaysCancelled, null).requested());
    var flag = false;
    const poll = CancelPoll.init(flagCancelled, &flag);
    try std.testing.expect(!poll.requested());
    flag = true;
    try std.testing.expect(poll.requested());
}
