/// Desktop terminal play: Host substrate, renderer facade, native `Sudoku` command loop.
const std = @import("std");
const config = @import("../core/config.zig");
const logger = @import("../core/logger.zig");
const host_mod = @import("host.zig");
const sudoku = @import("shell/shell.zig");
const clock_mod = @import("clock.zig");
const storage = @import("shell/storage.zig");
const file_transport = @import("shell/file_transport.zig");

const log = logger.Logger(.sudoku);

pub fn run(io: std.Io, gpa: std.mem.Allocator, cfg: config.Config, data_dir: []const u8) sudoku.Error!void {
    var host = host_mod.Host.create(cfg, io, gpa);
    defer host.deinit();
    var facade_f = host.facade() catch |err| {
        if (err == error.UnsupportedRenderer) {
            log.fatal(
                "renderer '{s}' is not available in this build.\nAvailable renderers: ansi, ascii.",
                .{@tagName(cfg.renderers.preferred)},
            );
        }
        if (err == error.NoFallbackConfigured) {
            log.fatal(
                "renderer '{s}' is unavailable and no fallback renderer is configured.",
                .{@tagName(cfg.renderers.preferred)},
            );
        }
        return err;
    };
    defer facade_f.deinit();

    const config_persist: ?storage.ConfigPersist = if (std.mem.eql(u8, data_dir, "."))
        null
    else
        storage.ConfigPersist.init(io, data_dir);

    var game = try sudoku.Sudoku.init(cfg, facade_f, file_transport.NativeTransport.make(host.io), host.writer(), config_persist);
    defer game.deinit();
    // The stopwatch reads the OS clock; it is installed before the startup flow loads a game.
    var io_clock: clock_mod.IoClock = .{ .io = io };
    game.engine.clock = io_clock.clock();

    const remembered = game.storage.loadSaveHandle(gpa);
    defer if (remembered) |target| target.deinit(gpa);

    try game.runStartupFlow(remembered);
    while (true) if (try game.turn()) break;

    log.debug("Ending sudoku game.", .{});
}
