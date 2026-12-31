// StartupFlow: what the game shows when the app starts — restore the current
// file, start a new game, or wait for the player — decided once for every platform.
const std = @import("std");
const startup_policy = @import("../startup/policy.zig");
const game_engine = @import("../engine/game_engine.zig");
const puzzle_gen = @import("../puzzle_gen/mod.zig");
const config = @import("../config.zig");
const step_mod = @import("step.zig");
const Status = @import("../event.zig").Status;
const file_session_mod = @import("file_session.zig");
const save_mod = @import("save.zig");
const forget_mod = @import("forget.zig");
const startup_config = @import("../startup/config.zig");
const save_handle = @import("../save_handle.zig");
const SaveHandle = save_handle.SaveHandle;
const logger = @import("../logger.zig");
const SavePolicy = @import("../file_policy.zig").SavePolicy;
const AutosaveFlow = @import("autosave.zig").AutosaveFlow;

const log = logger.Logger(.startup);
const stopwatch_mod = @import("../stopwatch.zig");
const time_dialog = @import("time_dialog.zig");

const Step = step_mod.Step;
const Input = step_mod.Input;
const FileSession = file_session_mod.FileSession;
const MAX_NAME_LEN = file_session_mod.MAX_NAME_LEN;

pub const UNEXPECTED_INPUT_MSG = "Startup could not finish because the app sent an unexpected answer.";
pub const RESTORE_FAILED_TITLE = "Restore failed";
pub const RESTORE_FAILED_FMT = "The file {s} could not be restored. Do you want to delete it?";
pub const RESTORE_FAILED_OK_LABEL = "Delete";
pub const RESTORE_FAILED_CANCEL_LABEL = "Keep";
/// Logged when the platform reports the restore read as cancelled; nobody picks the restored file.
const RESTORE_CANCELLED_REASON = "the restore read was cancelled";

/// The file startup may restore: where to read it and the target the FileSession follows
/// afterwards (a path natively, a host name on the web); its display name is derived from the
/// target. `current` is only borrowed for `init`, which hands it to the session to copy.
pub const CurrentFile = struct {
    path: []const u8,
    current: SaveHandle,
};

/// Fixed-size copy of a string the flow hands out in later steps.
const Text = struct {
    buf: [MAX_NAME_LEN]u8 = undefined,
    len: usize = 0,

    fn set(self: *Text, value: []const u8) void {
        const n = @min(value.len, self.buf.len);
        std.mem.copyForwards(u8, self.buf[0..n], value[0..n]);
        self.len = n;
    }

    fn get(self: *const Text) []const u8 {
        return self.buf[0..self.len];
    }
};

pub const StartupFlow = struct {
    engine: *game_engine.GameEngine,
    session: *FileSession,
    /// The player's Config: Auto Restore, Auto New and the difficulty shape startup.
    cfg: *const config.Config,
    has_current: bool = false,
    path: Text = .{},
    /// Status of the game just shown, or the question / error text still to come.
    text: Text = .{},
    restored: bool = false,
    /// The new game's write once its board has been acknowledged, if Auto Save is on.
    write: save_mod.SaveFlow = undefined,
    phase: Phase = .start,
    /// The generated puzzle on offer in the Generating dialog.
    offer: step_mod.GeneratedOffer = .{},
    /// The time the Time dialog shows, held until the player answers it.
    time_text: stopwatch_mod.TimeText = .{},
    /// The write that follows Play, so the file no longer says paused.
    play_write: AutosaveFlow = undefined,

    const Phase = enum {
        start,
        reading,
        showing_restored,
        waiting_for_play,
        play_saving,
        play_reported,
        asking_solved,
        generating,
        offering_generated,
        showing_new,
        resolving_new,
        saving_new,
        showing_idle,
        showing_idle_then_ask_delete,
        asking_delete,
        forgetting,
        showing_idle_then_error,
        finished,
    };

    /// A flow for this launch; `current` is the file the platform remembers, if any.
    pub fn init(engine: *game_engine.GameEngine, session: *FileSession, cfg: *const config.Config, current: ?CurrentFile) StartupFlow {
        var flow = StartupFlow{ .engine = engine, .session = session, .cfg = cfg };
        if (current) |file| {
            flow.has_current = true;
            flow.path.set(file.path);
            // The remembered file is the lane autosave follows, even when Auto Restore skips the read.
            flow.session.setSaveHandle(file.current);
            log.debug("remembered file: {s} is_default={}", .{ file.current.locator, file.current.is_default });
        }
        return flow;
    }

    /// Answer the last step; returns the next step (`.start` first).
    pub fn next(self: *StartupFlow, input: Input) Step {
        switch (self.phase) {
            .start => {
                if (input != .start) return self.fail(UNEXPECTED_INPUT_MSG);
                const decision = startup_policy.evaluate(.{
                    .auto_restore = self.cfg.auto_restore,
                    .auto_new = self.cfg.auto_new,
                    .has_current_file = self.has_current,
                });
                return switch (decision.action) {
                    .restore => blk: {
                        self.phase = .reading;
                        break :blk .{ .restore = self.path.get() };
                    },
                    .new => self.generate(),
                    .idle => self.showIdle(.showing_idle),
                };
            },
            .reading => {
                const read = switch (input) {
                    .read => |r| r,
                    else => return self.fail(UNEXPECTED_INPUT_MSG),
                };
                const bytes = switch (read) {
                    .file => |f| f.bytes,
                    .cancelled => return self.restoreFailed(RESTORE_CANCELLED_REASON),
                    .failed => |msg| return self.restoreFailed(msg),
                };
                return switch (self.engine.restoreFromSave(bytes)) {
                    .error_msg => |msg| self.restoreFailed(msg),
                    .ok => |ok| blk: {
                        self.restored = true;
                        self.session.apply(.startup_restore);
                        break :blk self.showGame(.showing_restored, ok.status.text);
                    },
                };
            },
            .showing_restored => {
                if (input != .ack) return self.fail(UNEXPECTED_INPUT_MSG);
                if (self.engine.stopwatchView().phase == .paused) return self.askPlay();
                return self.askSolved();
            },
            .waiting_for_play => {
                if (input != .pressed) return self.fail(UNEXPECTED_INPUT_MSG);
                return self.playAndSave();
            },
            .play_saving => return self.continuePlaySave(input),
            .play_reported => {
                if (input != .pressed) return self.fail(UNEXPECTED_INPUT_MSG);
                return self.askSolved();
            },
            .asking_solved => {
                const yes = switch (input) {
                    .pressed => |i| i == step_mod.QUESTION_OK,
                    else => return self.fail(UNEXPECTED_INPUT_MSG),
                };
                return if (yes) self.generate() else self.finish(.done);
            },
            .generating => {
                const generated = switch (input) {
                    .generated => |g| g,
                    else => return self.fail(UNEXPECTED_INPUT_MSG),
                };
                const line = switch (generated) {
                    .line => |l| l,
                    .cancelled => return self.cancelGenerated(),
                    .failed => |msg| return self.generateFailed(msg),
                };
                self.phase = .offering_generated;
                return self.offer.make(line);
            },
            .offering_generated => {
                const pressed = switch (input) {
                    .pressed => |p| p,
                    else => return self.fail(UNEXPECTED_INPUT_MSG),
                };
                if (pressed == step_mod.GENERATED_RETRY) return self.generate();
                if (pressed == step_mod.GENERATED_CANCEL) return self.cancelGenerated();
                if (pressed != step_mod.GENERATED_CONTINUE) return self.fail(UNEXPECTED_INPUT_MSG);
                return switch (self.engine.newFromOneLinePuzzle(self.offer.line())) {
                    .error_msg => |msg| self.generateFailed(msg),
                    .ok => |ok| self.showGame(.showing_new, ok.status.text),
                };
            },
            .showing_new, .showing_idle => {
                if (input != .ack) return self.fail(UNEXPECTED_INPUT_MSG);
                if (self.phase != .showing_new) return self.finish(.done);
                // A generated game is written when it exists, not when the player first moves.
                // With Auto Save off the app writes nothing and the load stays detached.
                if (!SavePolicy.fromConfig(self.cfg).auto_save) {
                    self.session.apply(.startup_new);
                    return self.finish(.done);
                }
                self.phase = .resolving_new;
                return self.startNewGameWrite();
            },
            .resolving_new => {
                const resolved = switch (input) {
                    .default_target => |t| t,
                    else => return self.fail(UNEXPECTED_INPUT_MSG),
                };
                return self.beginNewGameWrite(resolved);
            },
            .saving_new => {
                const step = self.write.next(input);
                return if (step_mod.isTerminal(step)) self.finish(step) else step;
            },
            .showing_idle_then_ask_delete => {
                if (input != .ack) return self.fail(UNEXPECTED_INPUT_MSG);
                self.phase = .asking_delete;
                return step_mod.makeQuestion(.@"error", RESTORE_FAILED_TITLE, self.text.get(), RESTORE_FAILED_OK_LABEL, RESTORE_FAILED_CANCEL_LABEL);
            },
            .asking_delete => {
                const yes = switch (input) {
                    .pressed => |i| i == step_mod.QUESTION_OK,
                    else => return self.fail(UNEXPECTED_INPUT_MSG),
                };
                self.phase = .forgetting;
                return .{ .forget_locator = .{ .path = self.path.get(), .delete = yes } };
            },
            .forgetting => return switch (input) {
                .forgot => |forgot| switch (forgot) {
                    .forgotten => self.finish(.done),
                    // A refused clear touched nothing; the player repairs or deletes the settings file
                    // and relaunches, so the flow ends on core's sentence instead of carrying on.
                    .refused => |reason| self.finish(.{ .show_status = reason.sentence() }),
                    .failed => |reason| blk: {
                        // The one log site for a forget that failed: every cause arrives here, a core
                        // store error and an adapter-reported one alike.
                        log.err("forget of {s} failed: {s}", .{ self.path.get(), reason });
                        break :blk self.finish(.{ .show_status = forget_mod.FAILED_MSG });
                    },
                },
                else => return self.fail(UNEXPECTED_INPUT_MSG),
            },
            .showing_idle_then_error => {
                if (input != .ack) return self.fail(UNEXPECTED_INPUT_MSG);
                return self.finish(step_mod.promptError(self.text.get()));
            },
            .finished => return .done,
        }
    }

    /// The player gave up on the new game: a restored game stays, otherwise the idle board shows.
    fn cancelGenerated(self: *StartupFlow) Step {
        return if (self.restored) self.finish(.done) else self.showIdle(.showing_idle);
    }

    fn generate(self: *StartupFlow) Step {
        self.phase = .generating;
        return .{ .generate_game = self.cfg.difficulty };
    }

    /// The new game's first write: its current file, else the platform's default target.
    fn startNewGameWrite(self: *StartupFlow) Step {
        if (self.session.saveHandle()) |current| return self.beginNewGameWrite(current);
        return .resolve_default_target;
    }

    fn beginNewGameWrite(self: *StartupFlow, target: SaveHandle) Step {
        self.write = save_mod.SaveFlow.newGame(self.session, target, SavePolicy.fromConfig(self.cfg));
        self.phase = .saving_new;
        const step = self.write.next(.start);
        return if (step_mod.isTerminal(step)) self.finish(step) else step;
    }

    /// Resume the stopwatch and, with Auto Save on, write the game so the file no longer says paused: a game
    /// killed while counting comes back counting.
    fn playAndSave(self: *StartupFlow) Step {
        self.engine.setTimerDialog(false);
        self.engine.playStopwatch();
        const policy = SavePolicy.fromConfig(self.cfg);
        if (!policy.auto_save) return self.askSolved();
        self.play_write = AutosaveFlow.afterCommand(self.session, policy, .time, true);
        self.phase = .play_saving;
        return self.continuePlaySave(.start);
    }

    /// Carry the play's write; the restore-solved question follows it. A failed write is told as an error first.
    fn continuePlaySave(self: *StartupFlow, input: Input) Step {
        const step = self.play_write.next(input);
        switch (step) {
            .done => return self.askSolved(),
            .show_status => |text| {
                self.phase = .play_reported;
                return step_mod.promptError(text);
            },
            else => return step,
        }
    }

    /// A game saved paused comes up behind the Time dialog, which blocks the board until Play.
    fn askPlay(self: *StartupFlow) Step {
        self.phase = .waiting_for_play;
        const view = self.engine.stopwatchView();
        return .{ .prompt_message = time_dialog.prompt(view, &self.time_text) };
    }

    /// The restore-solved question is how auto_new manifests when the win happened in a prior session:
    /// with auto_new off the win is already over, so just show the board.
    fn askSolved(self: *StartupFlow) Step {
        if (!self.cfg.auto_new or !self.engine.state.board.isSolved()) return self.finish(.done);
        self.phase = .asking_solved;
        return step_mod.makeQuestion(
            .information,
            startup_policy.RESTORE_SOLVED_TITLE,
            startup_policy.RESTORE_SOLVED_PROMPT,
            startup_policy.RESTORE_SOLVED_OK_LABEL,
            startup_policy.RESTORE_SOLVED_CANCEL_LABEL,
        );
    }

    fn showGame(self: *StartupFlow, phase: Phase, status: ?[]const u8) Step {
        self.phase = phase;
        const shown: ?[]const u8 = if (status) |s| blk: {
            self.text.set(s);
            break :blk self.text.get();
        } else null;
        const label: ?SaveHandle = if (self.restored) self.session.saveHandle() else null;
        // A game the startup flow shows is always news: the bar has nothing of an earlier game to keep.
        return step_mod.showGame(self.engine, self.cfg.*, Status.set(shown), label);
    }

    /// Idle board with the welcome line; `phase` says what follows once it is drawn.
    fn showIdle(self: *StartupFlow, phase: Phase) Step {
        self.session.setSaveHandle(null);
        self.session.apply(.startup_idle);
        self.phase = phase;
        return step_mod.showGame(self.engine, self.cfg.*, Status.set(startup_policy.IDLE_STARTUP_STATUS), null);
    }

    fn restoreFailed(self: *StartupFlow, reason: []const u8) Step {
        // Read the name before `showIdle` clears the session's file.
        const followed = self.session.saveHandle() orelse SaveHandle.other("");
        const name = followed.displayName();
        log.err("restore of {s} failed: {s}", .{ name, reason });
        const text = std.fmt.bufPrint(&self.text.buf, RESTORE_FAILED_FMT, .{name}) catch RESTORE_FAILED_TITLE;
        if (text.ptr == &self.text.buf) self.text.len = text.len else self.text.set(text);
        return self.showIdle(.showing_idle_then_ask_delete);
    }

    fn generateFailed(self: *StartupFlow, reason: []const u8) Step {
        log.err("generate failed: {s}", .{reason});
        if (self.restored) return self.finish(step_mod.promptError(step_mod.GENERATE_FAILED_MSG));
        self.text.set(step_mod.GENERATE_FAILED_MSG);
        return self.showIdle(.showing_idle_then_error);
    }

    fn fail(self: *StartupFlow, msg: []const u8) Step {
        return self.finish(step_mod.promptError(msg));
    }

    fn finish(self: *StartupFlow, terminal: Step) Step {
        self.phase = .finished;
        return terminal;
    }
};

// --- tests ---

const solved_line = "534678912672195348198342567859761423426853791713924856961537284287419635345286179";
/// Test helper: the platform reports a generated puzzle and the player presses Continue.
fn generatedThenContinue(f: *StartupFlow, line: []const u8) Step {
    const offered = f.next(.{ .generated = .{ .line = line } });
    std.debug.assert(offered == .generated_ready);
    return f.next(.{ .pressed = step_mod.GENERATED_CONTINUE });
}

const open_line = "530070000600195000098000060800060003400803001700020006060000280000419005000080079";

/// The Config fields startup reads, set per test.
const Options = struct {
    auto_restore: bool,
    auto_new: bool,
    auto_save: bool = true,
    difficulty: puzzle_gen.Difficulty,
};

const Harness = struct {
    engine: game_engine.GameEngine,
    session: FileSession = .{},
    cfg: config.Config = config.Config.default(),

    fn init() !Harness {
        return .{ .engine = try game_engine.GameEngine.init(open_line, config.Config.default()) };
    }

    fn deinit(self: *Harness) void {
        self.engine.deinit();
    }

    fn flow(self: *Harness, options: Options, current: ?CurrentFile) StartupFlow {
        self.cfg.auto_restore = options.auto_restore;
        self.cfg.auto_new = options.auto_new;
        self.cfg.auto_save = options.auto_save;
        self.cfg.difficulty = options.difficulty;
        return StartupFlow.init(&self.engine, &self.session, &self.cfg, current);
    }

    fn saveBytes(line: []const u8) ![]u8 {
        var source = try game_engine.GameEngine.init(line, config.Config.default());
        defer source.deinit();
        return source.toSaveFormat(std.testing.allocator);
    }
};

const restore_opts = Options{ .auto_restore = true, .auto_new = false, .difficulty = .easy };
const test_file = CurrentFile{
    .path = "/data/game.sud",
    .current = SaveHandle.other("/data/game.sud"),
};

test "startup with nothing to restore and no auto new shows the idle board" {
    var h = try Harness.init();
    defer h.deinit();
    var f = h.flow(.{ .auto_restore = true, .auto_new = false, .difficulty = .easy }, null);
    const shown = f.next(.start);
    try std.testing.expectEqualStrings(startup_policy.IDLE_STARTUP_STATUS, shown.show_game.snapshot.status().text.?);
    try std.testing.expect(shown.show_game.file == null);
    try std.testing.expectEqual(Step.done, f.next(.ack));
}

test "startup restore reads the file, shows the game and continues it" {
    var h = try Harness.init();
    defer h.deinit();
    const bytes = try Harness.saveBytes(open_line);
    defer std.testing.allocator.free(bytes);
    var f = h.flow(restore_opts, test_file);
    try std.testing.expectEqualStrings("/data/game.sud", f.next(.start).restore);
    const shown = f.next(.{ .read = .{ .file = .{ .bytes = bytes } } });
    try std.testing.expectEqualStrings("/data/game.sud", shown.show_game.file.?.locator);
    try std.testing.expectEqual(Step.done, f.next(.ack));
    try std.testing.expectEqualStrings("/data/game.sud", h.session.saveHandle().?.locator);
    try std.testing.expectEqual(@import("../file_policy.zig").WriteContext.continuation, h.session.write_context);
}

test "startup restore of a game saved paused shows the Time dialog and Play resumes it" {
    var h = try Harness.init();
    defer h.deinit();
    var source = try game_engine.GameEngine.init(open_line, config.Config.default());
    defer source.deinit();
    source.beginPlay();
    source.pauseStopwatch();
    source.setTimerDialog(true);
    const bytes = try source.toSaveFormat(std.testing.allocator);
    defer std.testing.allocator.free(bytes);
    var f = h.flow(restore_opts, test_file);
    _ = f.next(.start);
    try std.testing.expect(f.next(.{ .read = .{ .file = .{ .bytes = bytes } } }) == .show_game);
    const dialog = f.next(.ack);
    try std.testing.expect(dialog == .prompt_message);
    try std.testing.expectEqual(@import("../stopwatch.zig").Phase.paused, h.engine.stopwatchView().phase);
    // Play writes the game, so the file no longer says paused.
    try std.testing.expect(f.next(.{ .pressed = 0 }) == .autosave);
    try std.testing.expectEqual(@import("../stopwatch.zig").Phase.running, h.engine.stopwatchView().phase);
    try std.testing.expectEqual(Step.done, f.next(.{ .wrote = .{ .ok = SaveHandle.other("/data/game.sud") } }));
}

test "startup restore keeps the default flag the platform remembered for the file" {
    var h = try Harness.init();
    defer h.deinit();
    const bytes = try Harness.saveBytes(open_line);
    defer std.testing.allocator.free(bytes);
    const remembered = CurrentFile{
        .path = "/current-file",
        .current = SaveHandle.defaultFile("game.sud"),
    };
    var f = h.flow(restore_opts, remembered);
    // The remembered file is the lane autosave follows, even before the read.
    try std.testing.expect(h.session.saveHandle().?.is_default);
    _ = f.next(.start);
    const shown = f.next(.{ .read = .{ .file = .{ .bytes = bytes } } }).show_game;
    try std.testing.expect(shown.file.?.is_default);
    const current = h.session.saveHandle().?;
    try std.testing.expect(current.is_default);
    try std.testing.expectEqualStrings("game.sud", current.locator);
}

test "startup restore keeps the bookmark, so Rewind is offered again" {
    var h = try Harness.init();
    defer h.deinit();

    // A game the player bookmarked and then moved past, saved as the file startup reads.
    var source = try game_engine.GameEngine.init(open_line, config.Config.default());
    defer source.deinit();
    _ = source.exec(.{ .fill = .{ .row = 0, .col = 2, .digit = .four } });
    _ = source.exec(.{ .bookmark = {} });
    _ = source.exec(.{ .fill = .{ .row = 0, .col = 3, .digit = .eight } });
    const bytes = try source.toSaveFormat(std.testing.allocator);
    defer std.testing.allocator.free(bytes);

    var f = h.flow(restore_opts, test_file);
    _ = f.next(.start);
    const shown = f.next(.{ .read = .{ .file = .{ .bytes = bytes } } }).show_game;
    try std.testing.expectEqual(@as(?u16, 1), h.engine.state.bookmark);
    try std.testing.expect(shown.snapshot.legend().rewind);
    try std.testing.expectEqual(Step.done, f.next(.ack));

    // The restored bookmark is usable, not just present: Rewind returns the bookmarked board.
    const rewound = h.engine.exec(.{ .rewind = {} });
    const cell = @import("../board/cell.zig");
    try std.testing.expectEqual(cell.CellValue.four, rewound.ok.board_view.get(0, 2));
    try std.testing.expectEqual(cell.CellValue.zero, rewound.ok.board_view.get(0, 3));
}

test "startup restore of a solved game asks, and New game writes the new game" {
    const policy = @import("../file_policy.zig");
    var h = try Harness.init();
    defer h.deinit();
    const bytes = try Harness.saveBytes(solved_line);
    defer std.testing.allocator.free(bytes);
    var f = h.flow(.{ .auto_restore = true, .auto_new = true, .difficulty = .easy }, test_file);
    _ = f.next(.start);
    _ = f.next(.{ .read = .{ .file = .{ .bytes = bytes } } });
    const asked = f.next(.ack);
    try std.testing.expectEqualStrings(startup_policy.RESTORE_SOLVED_TITLE, asked.prompt_message.title);
    try std.testing.expectEqual(puzzle_gen.Difficulty.easy, f.next(.{ .pressed = step_mod.QUESTION_OK }).generate_game);
    const shown = generatedThenContinue(&f, open_line);
    try std.testing.expect(shown.show_game.snapshot.status().text != null);
    // The generated game is written when its board is acknowledged, before any move.
    const first = f.next(.ack).autosave;
    try std.testing.expectEqualStrings("/data/game.sud", first.target.locator);
    try std.testing.expect(!first.replace);
    const replace = f.next(.{ .wrote = .exists }).autosave;
    try std.testing.expect(replace.replace);
    const wrote = f.next(.{ .wrote = .{ .ok = SaveHandle.other("/data/game.sud") } });
    try std.testing.expectEqualStrings(std.fmt.comptimePrint(policy.SAVED_TO_FMT, .{"/data/game.sud"}), wrote.show_status);
    try std.testing.expect(!h.engine.state.board.isSolved());
    try std.testing.expectEqual(policy.WriteContext.continuation, h.session.write_context);
}

test "startup new with auto save off writes nothing and leaves the load detached" {
    var h = try Harness.init();
    defer h.deinit();
    var f = h.flow(.{ .auto_restore = false, .auto_new = true, .auto_save = false, .difficulty = .easy }, test_file);
    _ = f.next(.start);
    _ = generatedThenContinue(&f, open_line);
    try std.testing.expectEqual(Step.done, f.next(.ack));
    try std.testing.expectEqualStrings("/data/game.sud", h.session.saveHandle().?.locator);
    try std.testing.expectEqual(@import("../file_policy.zig").WriteContext.detached, h.session.write_context);
}

test "startup restore of a solved game with auto save off writes nothing" {
    const policy = @import("../file_policy.zig");
    var h = try Harness.init();
    defer h.deinit();
    const bytes = try Harness.saveBytes(solved_line);
    defer std.testing.allocator.free(bytes);
    var f = h.flow(.{ .auto_restore = true, .auto_new = true, .auto_save = false, .difficulty = .easy }, test_file);
    _ = f.next(.start);
    _ = f.next(.{ .read = .{ .file = .{ .bytes = bytes } } });
    _ = f.next(.ack);
    _ = f.next(.{ .pressed = step_mod.QUESTION_OK });
    _ = generatedThenContinue(&f, open_line);
    // Auto Save off: startup ends on the generated board with no write and a detached load, so
    // the solved file on disk still asks on the next launch.
    try std.testing.expectEqual(Step.done, f.next(.ack));
    try std.testing.expectEqual(policy.WriteContext.detached, h.session.write_context);
}

test "a generated game onto a remembered file asks before replacing, and Keep stops following it" {
    const policy = @import("../file_policy.zig");
    var h = try Harness.init();
    defer h.deinit();
    var f = h.flow(.{ .auto_restore = false, .auto_new = true, .difficulty = .easy }, test_file);
    _ = f.next(.start);
    _ = generatedThenContinue(&f, open_line);
    const write = f.next(.ack).autosave;
    try std.testing.expectEqualStrings("/data/game.sud", write.target.locator);
    try std.testing.expect(!write.replace);
    try std.testing.expect(f.next(.{ .wrote = .exists }) == .prompt_message);
    const ended = f.next(.{ .pressed = step_mod.QUESTION_CANCEL });
    try std.testing.expectEqualStrings(policy.WRITE_CANCELLED_MSG, ended.show_status);
    try std.testing.expectEqualStrings("/data/game.sud", h.session.saveHandle().?.locator);
    try std.testing.expectEqual(policy.WriteContext.detached, h.session.write_context);
}

test "startup restore of a solved game keeps it when the player says Keep" {
    var h = try Harness.init();
    defer h.deinit();
    const bytes = try Harness.saveBytes(solved_line);
    defer std.testing.allocator.free(bytes);
    var f = h.flow(.{ .auto_restore = true, .auto_new = true, .difficulty = .easy }, test_file);
    _ = f.next(.start);
    _ = f.next(.{ .read = .{ .file = .{ .bytes = bytes } } });
    _ = f.next(.ack);
    try std.testing.expectEqual(Step.done, f.next(.{ .pressed = step_mod.QUESTION_CANCEL }));
    try std.testing.expect(h.engine.state.board.isSolved());
}

test "startup restore of a solved game with auto_new off shows the board with no question" {
    var h = try Harness.init();
    defer h.deinit();
    const bytes = try Harness.saveBytes(solved_line);
    defer std.testing.allocator.free(bytes);
    var f = h.flow(restore_opts, test_file);
    _ = f.next(.start);
    _ = f.next(.{ .read = .{ .file = .{ .bytes = bytes } } });
    // The win already happened in a prior session; auto_new off means no question, just the board.
    try std.testing.expectEqual(Step.done, f.next(.ack));
    try std.testing.expect(h.engine.state.board.isSolved());
}

test "startup restore failure shows idle, asks to delete, then forgets the file" {
    inline for (.{ true, false }) |delete| {
        var h = try Harness.init();
        defer h.deinit();
        var f = h.flow(restore_opts, test_file);
        _ = f.next(.start);
        const shown = f.next(.{ .read = .{ .failed = "readAll: FileNotFound" } });
        try std.testing.expectEqualStrings(startup_policy.IDLE_STARTUP_STATUS, shown.show_game.snapshot.status().text.?);
        const asked = f.next(.ack);
        try std.testing.expectEqualStrings(RESTORE_FAILED_TITLE, asked.prompt_message.title);
        try std.testing.expectEqualStrings(std.fmt.comptimePrint(RESTORE_FAILED_FMT, .{"game.sud"}), asked.prompt_message.text);
        const forget = f.next(.{ .pressed = if (delete) step_mod.QUESTION_OK else step_mod.QUESTION_CANCEL });
        try std.testing.expectEqualStrings("/data/game.sud", forget.forget_locator.path);
        try std.testing.expectEqual(delete, forget.forget_locator.delete);
        try std.testing.expectEqual(Step.done, f.next(.{ .forgot = .forgotten }));
        try std.testing.expect(h.session.saveHandle() == null);
    }
}

test "a refused forget ends startup on core's sentence for that refusal" {
    inline for (.{
        .{ forget_mod.Refusal.settings_unreadable, startup_config.SETTINGS_REFUSED_MSG },
        .{ forget_mod.Refusal.settings_unwritable, startup_config.SETTINGS_WRITE_FAILED_MSG },
    }) |case| {
        var h = try Harness.init();
        defer h.deinit();
        var f = h.flow(restore_opts, test_file);
        _ = f.next(.start);
        _ = f.next(.{ .read = .{ .failed = "readAll: FileNotFound" } });
        _ = f.next(.ack);
        const forget = f.next(.{ .pressed = step_mod.QUESTION_OK });
        try std.testing.expect(forget == .forget_locator);
        const ended = f.next(.{ .forgot = .{ .refused = case[0] } });
        try std.testing.expectEqualStrings(case[1], ended.show_status);
        try std.testing.expect(step_mod.isTerminal(ended));
    }
}

test "a forget that failed for another reason shows core's generic failure, with one log line" {
    // A core-mapped store error and an adapter-reported one arrive the same way; neither is a
    // settings refusal, so the player gets the generic sentence and the log carries the reason.
    inline for (.{ "OutOfMemory", "current-file forget failed: 500 (OutOfMemory)" }) |reason| {
        var h = try Harness.init();
        defer h.deinit();

        var logged: [256]u8 = undefined;
        var sink: std.Io.Writer = .fixed(&logged);
        logger.test_sink = &sink;
        defer logger.test_sink = null;
        logger.min_level = .err;
        defer logger.min_level = .info;

        var f = h.flow(restore_opts, test_file);
        _ = f.next(.start);
        _ = f.next(.{ .read = .{ .failed = "readAll: FileNotFound" } });
        _ = f.next(.ack);
        _ = f.next(.{ .pressed = step_mod.QUESTION_OK });
        const ended = f.next(.{ .forgot = .{ .failed = reason } });

        try std.testing.expectEqualStrings(forget_mod.FAILED_MSG, ended.show_status);
        try std.testing.expect(step_mod.isTerminal(ended));
        const said = sink.buffered();
        // One line for the forget itself; the restore failure above has its own.
        try std.testing.expectEqual(@as(usize, 1), std.mem.count(u8, said, "forget of "));
        try std.testing.expect(std.mem.indexOf(u8, said, "/data/game.sud") != null);
        try std.testing.expect(std.mem.indexOf(u8, said, reason) != null);
    }
}

test "startup restore of unreadable bytes is a restore failure" {
    var h = try Harness.init();
    defer h.deinit();
    var f = h.flow(restore_opts, test_file);
    _ = f.next(.start);
    _ = f.next(.{ .read = .{ .file = .{ .bytes = "not a save" } } });
    try std.testing.expectEqualStrings(RESTORE_FAILED_TITLE, f.next(.ack).prompt_message.title);
}

test "startup new generates at the saved difficulty, shows the game and writes it" {
    var h = try Harness.init();
    defer h.deinit();
    var f = h.flow(.{ .auto_restore = false, .auto_new = true, .difficulty = .hard }, null);
    try std.testing.expectEqual(puzzle_gen.Difficulty.hard, f.next(.start).generate_game);
    const shown = generatedThenContinue(&f, open_line);
    try std.testing.expect(shown.show_game.file == null);
    try std.testing.expect(f.next(.ack) == .resolve_default_target);
    const write = f.next(.{ .default_target = SaveHandle.other("sudoku.sud") }).autosave;
    try std.testing.expectEqualStrings("sudoku.sud", write.target.locator);
    try std.testing.expect(!write.replace);
    const wrote = f.next(.{ .wrote = .{ .ok = SaveHandle.other("sudoku.sud") } });
    try std.testing.expectEqualStrings(std.fmt.comptimePrint(@import("../file_policy.zig").SAVED_TO_FMT, .{"sudoku.sud"}), wrote.show_status);
}

test "startup new: a generated puzzle is offered; Retry generates again, Continue shows it" {
    var h = try Harness.init();
    defer h.deinit();
    var f = h.flow(.{ .auto_restore = false, .auto_new = true, .difficulty = .hard }, null);
    try std.testing.expectEqual(puzzle_gen.Difficulty.hard, f.next(.start).generate_game);
    const offered = f.next(.{ .generated = .{ .line = open_line } });
    try std.testing.expectEqualStrings(open_line, offered.generated_ready.line);
    try std.testing.expectEqual(step_mod.GeneratingDialog.ready(), offered.generated_ready.dialog);
    const again = f.next(.{ .pressed = step_mod.GENERATED_RETRY });
    try std.testing.expectEqual(puzzle_gen.Difficulty.hard, again.generate_game);
    const shown = generatedThenContinue(&f, open_line);
    try std.testing.expect(shown.show_game.file == null);
}

test "startup new cancelled shows the idle board" {
    var h = try Harness.init();
    defer h.deinit();
    var f = h.flow(.{ .auto_restore = false, .auto_new = true, .difficulty = .easy }, null);
    _ = f.next(.start);
    const shown = f.next(.{ .generated = .cancelled });
    try std.testing.expectEqualStrings(startup_policy.IDLE_STARTUP_STATUS, shown.show_game.snapshot.status().text.?);
    try std.testing.expectEqual(Step.done, f.next(.ack));
}

test "startup new: Cancel on the ready puzzle shows the idle board" {
    var h = try Harness.init();
    defer h.deinit();
    var f = h.flow(.{ .auto_restore = false, .auto_new = true, .difficulty = .easy }, null);
    _ = f.next(.start);
    const offered = f.next(.{ .generated = .{ .line = open_line } });
    try std.testing.expect(offered.generated_ready.dialog.cancel);
    const shown = f.next(.{ .pressed = step_mod.GENERATED_CANCEL });
    try std.testing.expectEqualStrings(startup_policy.IDLE_STARTUP_STATUS, shown.show_game.snapshot.status().text.?);
    try std.testing.expectEqual(Step.done, f.next(.ack));
}

test "startup new after a solved restore: Cancel on the ready puzzle keeps the restored game" {
    var h = try Harness.init();
    defer h.deinit();
    const bytes = try Harness.saveBytes(solved_line);
    defer std.testing.allocator.free(bytes);
    var f = h.flow(.{ .auto_restore = true, .auto_new = true, .difficulty = .easy }, test_file);
    _ = f.next(.start);
    _ = f.next(.{ .read = .{ .file = .{ .bytes = bytes } } });
    _ = f.next(.ack);
    _ = f.next(.{ .pressed = step_mod.QUESTION_OK });
    _ = f.next(.{ .generated = .{ .line = open_line } });
    try std.testing.expectEqual(Step.done, f.next(.{ .pressed = step_mod.GENERATED_CANCEL }));
    try std.testing.expect(h.engine.state.board.isSolved());
}

test "startup new failure shows the idle board, then the error" {
    var h = try Harness.init();
    defer h.deinit();
    var f = h.flow(.{ .auto_restore = false, .auto_new = true, .difficulty = .easy }, null);
    _ = f.next(.start);
    _ = f.next(.{ .generated = .{ .failed = "worker crashed" } });
    try std.testing.expectEqualStrings(step_mod.GENERATE_FAILED_MSG, f.next(.ack).prompt_message.text);
}

test "startup new with an invalid generated line is a generation failure" {
    var h = try Harness.init();
    defer h.deinit();
    var f = h.flow(.{ .auto_restore = false, .auto_new = true, .difficulty = .easy }, null);
    _ = f.next(.start);
    _ = generatedThenContinue(&f, "123");
    try std.testing.expect(f.next(.ack) == .prompt_message);
}

test "startup ends with an error on an unexpected answer" {
    var h = try Harness.init();
    defer h.deinit();
    var f = h.flow(restore_opts, test_file);
    _ = f.next(.start);
    try std.testing.expectEqualStrings(UNEXPECTED_INPUT_MSG, f.next(.ack).prompt_message.text);
}

test "startup prompts read as sentences that start with words, not the file name" {
    const sentence = @import("../../test/sentence.zig");
    var buf: [256]u8 = undefined;
    try sentence.expectSentence(try std.fmt.bufPrint(&buf, RESTORE_FAILED_FMT, .{"game.sud"}));
    try sentence.expectSentence(UNEXPECTED_INPUT_MSG);
}

test "startup new over an existing default file replaces it without asking" {
    const save_defaults = @import("../save_defaults.zig");
    var h = try Harness.init();
    defer h.deinit();
    const target = SaveHandle.defaultFile(save_defaults.DEFAULT_SAVE_FILE);
    const current = CurrentFile{ .path = save_defaults.DEFAULT_SAVE_FILE, .current = target };
    var f = h.flow(.{ .auto_restore = false, .auto_new = true, .difficulty = .easy }, current);
    _ = f.next(.start);
    _ = generatedThenContinue(&f, open_line);
    const first = f.next(.ack).autosave;
    try std.testing.expect(!first.replace);
    const replace = f.next(.{ .wrote = .exists }).autosave;
    try std.testing.expectEqualStrings(save_defaults.DEFAULT_SAVE_FILE, replace.target.locator);
    try std.testing.expect(replace.replace);
}
