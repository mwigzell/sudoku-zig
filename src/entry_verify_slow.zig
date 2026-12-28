// Verify-slow entry: aggregates costly suites outside the fast verify path.
const _puzzle_gen_live = @import("test/slow/puzzle_gen_live.zig");
const _core_e2e = @import("test/slow/core_e2e.zig");
const _rating_baseline = @import("test/slow/rating_baseline.zig");

test {
    _ = _puzzle_gen_live;
    _ = _core_e2e;
    _ = _rating_baseline;
}
