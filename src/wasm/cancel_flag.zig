// Wasm cancel flag: the Worker is blocked inside one wasm call, so core's cancel poll reads the player's
// Cancel through a JS import (`glue.js` `sudoku_cancel_requested`) that the Worker backs with the host's flag.
const cancel = @import("../core/cancel.zig");

/// Nonzero when the player asked to stop the task that is running.
extern "env" fn sudoku_cancel_requested() u32;

fn read(_: ?*anyopaque) bool {
    return sudoku_cancel_requested() != 0;
}

/// The cancel poll every wasm task obeys.
pub const poll: cancel.CancelPoll = .{ .check_fn = read };
