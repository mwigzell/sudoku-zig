// Wasm stopwatch clock: core's `Clock` over the JS shell's time (`glue.js` `sudoku_now_ms`), since
// freestanding wasm has no OS clock.
const stopwatch = @import("../core/stopwatch.zig");

/// Milliseconds from the JS shell as a double: a wasm i64 would reach JS as a BigInt.
extern "env" fn sudoku_now_ms() f64;

fn read(_: ?*anyopaque) u64 {
    return @intFromFloat(sudoku_now_ms());
}

/// The clock every wasm engine plays by.
pub const clock: stopwatch.Clock = .{ .read_fn = read };
