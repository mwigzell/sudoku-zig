//! The native stopwatch clock: core's `Clock` over the process's `std.Io` monotonic clock.

// Core's clock seam and the Io clock that backs it.
const std = @import("std");
const stopwatch = @import("../core/stopwatch.zig");

/// The OS time source. It must outlive the `Clock` it hands out.
pub const IoClock = struct {
    /// The process's Io, which reads the clock.
    io: std.Io,

    /// The core clock reading this source; the clock points at `self`.
    pub fn clock(self: *IoClock) stopwatch.Clock {
        return .{ .context = self, .read_fn = read };
    }

    /// Milliseconds on the awake clock: it does not count while the machine sleeps.
    fn read(context: ?*anyopaque) u64 {
        const self: *IoClock = @ptrCast(@alignCast(context.?));
        const stamp = std.Io.Timestamp.now(self.io, .awake);
        return @intCast(stamp.toMilliseconds());
    }
};

test "the io clock never reads backwards" {
    var source: IoClock = .{ .io = std.testing.io };
    const clock = source.clock();
    const first = clock.now();
    const second = clock.now();
    try std.testing.expect(second >= first);
}
