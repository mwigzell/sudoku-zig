// Manual trials entry: long, random-cost checks that no gate runs. `zig build trials`.
const _puzzle_gen_trials = @import("test/trials/puzzle_gen_trials.zig");

test {
    _ = _puzzle_gen_trials;
}
