// Startup matrix: every Auto Restore / Auto New / Auto Save combination at launch, driven
// through StartupFlow with outcomes written as literals from the spec, not from the code.
const std = @import("std");
const game_engine = @import("../../core/engine/game_engine.zig");
const config = @import("../../core/config.zig");
const step_mod = @import("../../core/flow/step.zig");
const file_session_mod = @import("../../core/flow/file_session.zig");
const startup = @import("../../core/flow/startup.zig");
const file_policy = @import("../../core/file_policy.zig");
const SaveHandle = @import("../../core/save_handle.zig").SaveHandle;

const Step = step_mod.Step;
const StartupFlow = startup.StartupFlow;

const solved_line = "534678912672195348198342567859761423426853791713924856961537284287419635345286179";
const open_line = "530070000600195000098000060800060003400803001700020006060000280000419005000080079";
const BOOL = [_]bool{ true, false };

const saved_file = startup.CurrentFile{
    .path = "/data/game.sud",
    .current = SaveHandle.other("/data/game.sud"),
};

/// One launch: the engine, session and Config the flow runs against.
const Launch = struct {
    engine: game_engine.GameEngine,
    session: file_session_mod.FileSession = .{},
    cfg: config.Config = config.Config.default(),

    fn init() !Launch {
        return .{ .engine = try game_engine.GameEngine.init(open_line, config.Config.default()) };
    }

    fn deinit(self: *Launch) void {
        self.engine.deinit();
    }

    fn flow(self: *Launch, restore: bool, new: bool, save: bool, current: ?startup.CurrentFile) StartupFlow {
        self.cfg.auto_restore = restore;
        self.cfg.auto_new = new;
        self.cfg.auto_save = save;
        return StartupFlow.init(&self.engine, &self.session, &self.cfg, current);
    }
};

fn saveBytes(line: []const u8) ![]u8 {
    var source = try game_engine.GameEngine.init(line, config.Config.default());
    defer source.deinit();
    return source.toSaveFormat(std.testing.allocator);
}

/// Drives a restore of `line` up to and including the restored board's acknowledgement.
fn restoreAndAck(f: *StartupFlow, line: []const u8) !Step {
    const bytes = try saveBytes(line);
    defer std.testing.allocator.free(bytes);
    try std.testing.expectEqualStrings("/data/game.sud", f.next(.start).restore);
    const shown = f.next(.{ .read = .{ .file = .{ .bytes = bytes } } });
    try std.testing.expectEqualStrings("/data/game.sud", shown.show_game.file.?.locator);
    return f.next(.ack);
}

test "matrix 1: no file, auto_new on, auto_save on: new game written to the default target" {
    for (BOOL) |restore| {
        var l = try Launch.init();
        defer l.deinit();
        var f = l.flow(restore, true, true, null);
        try std.testing.expect(f.next(.start) == .generate_game);
        _ = generatedThenContinue(&f, open_line);
        try std.testing.expect(f.next(.ack) == .resolve_default_target);
        const write = f.next(.{ .default_target = SaveHandle.other("sudoku.sud") }).autosave;
        try std.testing.expectEqualStrings("sudoku.sud", write.target.locator);
    }
}

test "matrix 2: no file, auto_new on, auto_save off: new game, nothing written, detached" {
    for (BOOL) |restore| {
        var l = try Launch.init();
        defer l.deinit();
        var f = l.flow(restore, true, false, null);
        try std.testing.expect(f.next(.start) == .generate_game);
        _ = generatedThenContinue(&f, open_line);
        try std.testing.expectEqual(Step.done, f.next(.ack));
        try std.testing.expectEqual(file_policy.WriteContext.detached, l.session.write_context);
    }
}

test "matrix 3: no file, auto_new off: idle board with the welcome line, no write" {
    for (BOOL) |restore| for (BOOL) |save| {
        var l = try Launch.init();
        defer l.deinit();
        var f = l.flow(restore, false, save, null);
        const shown = f.next(.start);
        try std.testing.expectEqualStrings(
            "Welcome to sudoku-zig! Choose New or Open to play.",
            shown.show_game.snapshot.status().text.?,
        );
        try std.testing.expectEqual(Step.done, f.next(.ack));
    };
}

test "matrix 4: saved unsolved, auto_restore on: restored board, no new game, no write" {
    for (BOOL) |new| for (BOOL) |save| {
        var l = try Launch.init();
        defer l.deinit();
        var f = l.flow(true, new, save, saved_file);
        try std.testing.expectEqual(Step.done, try restoreAndAck(&f, open_line));
        try std.testing.expectEqual(file_policy.WriteContext.continuation, l.session.write_context);
    };
}

test "matrix 5: saved solved, auto_restore and auto_new on: asks, New game writes per auto_save" {
    for (BOOL) |save| {
        var l = try Launch.init();
        defer l.deinit();
        var f = l.flow(true, true, save, saved_file);
        const asked = try restoreAndAck(&f, solved_line);
        try std.testing.expectEqualStrings("Puzzle solved", asked.prompt_message.title);
        try std.testing.expect(f.next(.{ .pressed = step_mod.QUESTION_OK }) == .generate_game);
        _ = generatedThenContinue(&f, open_line);
        const after = f.next(.ack);
        if (save) {
            try std.testing.expectEqualStrings("/data/game.sud", after.autosave.target.locator);
        } else {
            try std.testing.expectEqual(Step.done, after);
        }
    }
}

test "matrix 5: saved solved, Keep leaves the restored board" {
    var l = try Launch.init();
    defer l.deinit();
    var f = l.flow(true, true, true, saved_file);
    _ = try restoreAndAck(&f, solved_line);
    try std.testing.expectEqual(Step.done, f.next(.{ .pressed = step_mod.QUESTION_CANCEL }));
    try std.testing.expect(l.engine.state.board.isSolved());
}

test "matrix 6: saved solved, auto_restore on, auto_new off: restored board, no question, no write" {
    for (BOOL) |save| {
        var l = try Launch.init();
        defer l.deinit();
        var f = l.flow(true, false, save, saved_file);
        try std.testing.expectEqual(Step.done, try restoreAndAck(&f, solved_line));
        try std.testing.expect(l.engine.state.board.isSolved());
    }
}

test "matrix 7 and 8: auto_restore off, auto_new on: file not read, new game, write per auto_save" {
    for (BOOL) |save| {
        var l = try Launch.init();
        defer l.deinit();
        var f = l.flow(false, true, save, saved_file);
        try std.testing.expect(f.next(.start) == .generate_game);
        _ = generatedThenContinue(&f, open_line);
        const after = f.next(.ack);
        if (save) {
            try std.testing.expectEqualStrings("/data/game.sud", after.autosave.target.locator);
        } else {
            try std.testing.expectEqual(Step.done, after);
        }
    }
}

test "matrix 9: auto_restore off, auto_new off: idle board, current file forgotten by the session" {
    for (BOOL) |save| {
        var l = try Launch.init();
        defer l.deinit();
        var f = l.flow(false, false, save, saved_file);
        const shown = f.next(.start);
        try std.testing.expectEqualStrings(
            "Welcome to sudoku-zig! Choose New or Open to play.",
            shown.show_game.snapshot.status().text.?,
        );
        try std.testing.expect(l.session.saveHandle() == null);
        try std.testing.expectEqual(Step.done, f.next(.ack));
    }
}

test "matrix 10: saved unreadable, auto_restore on: idle, Restore failed, Delete or Keep" {
    for (BOOL) |new| for (BOOL) |delete| {
        var l = try Launch.init();
        defer l.deinit();
        var f = l.flow(true, new, true, saved_file);
        _ = f.next(.start);
        const shown = f.next(.{ .read = .{ .file = .{ .bytes = "not a save" } } });
        try std.testing.expect(shown.show_game.snapshot.status().text != null);
        const asked = f.next(.ack);
        try std.testing.expectEqualStrings("Restore failed", asked.prompt_message.title);
        const answer = if (delete) step_mod.QUESTION_OK else step_mod.QUESTION_CANCEL;
        const forget = f.next(.{ .pressed = answer }).forget_locator;
        try std.testing.expectEqual(delete, forget.delete);
    };
}

test "matrix 11: generator cancelled: restored board stays, else idle" {
    var fresh = try Launch.init();
    defer fresh.deinit();
    var idle = fresh.flow(false, true, true, null);
    _ = idle.next(.start);
    const shown = idle.next(.{ .generated = .cancelled });
    try std.testing.expectEqualStrings(
        "Welcome to sudoku-zig! Choose New or Open to play.",
        shown.show_game.snapshot.status().text.?,
    );

    var l = try Launch.init();
    defer l.deinit();
    var f = l.flow(true, true, true, saved_file);
    _ = try restoreAndAck(&f, solved_line);
    _ = f.next(.{ .pressed = step_mod.QUESTION_OK });
    try std.testing.expectEqual(Step.done, f.next(.{ .generated = .cancelled }));
    try std.testing.expect(l.engine.state.board.isSolved());
}

/// The platform reports a generated puzzle and the player presses Continue on the offer.
fn generatedThenContinue(f: *StartupFlow, line: []const u8) Step {
    const offered = f.next(.{ .generated = .{ .line = line } });
    std.debug.assert(offered == .generated_ready);
    return f.next(.{ .pressed = step_mod.GENERATED_CONTINUE });
}
