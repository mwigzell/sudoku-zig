// SaveFlow: one write of the saved game to a named target — write it, and when the
// platform reports the file is already there, replace it or ask first; then update the
// FileSession. Save, Save As and autosave all use it.
const std = @import("std");
const file_policy = @import("../file_policy.zig");
const startup_config = @import("../startup/config.zig");
const step_mod = @import("step.zig");
const file_session_mod = @import("file_session.zig");
const forget_mod = @import("forget.zig");
const logger = @import("../logger.zig");
const save_handle = @import("../save_handle.zig");
const save_defaults = @import("../save_defaults.zig");
const SaveHandle = save_handle.SaveHandle;
const SavePolicy = file_policy.SavePolicy;

const log = logger.Logger(.flow);

const Step = step_mod.Step;
const Input = step_mod.Input;
const GameWrite = step_mod.GameWrite;
const FileSession = file_session_mod.FileSession;
const MAX_NAME_LEN = file_session_mod.MAX_NAME_LEN;

/// Shown when the save handle name cannot be kept by the flow.
pub const NAME_TOO_LONG_MSG = "The file name is too long to save.";
/// Shown when the platform could not write the game; its reason goes to the log.
pub const SAVE_FAILED_MSG = "The game could not be saved.";

/// The lead-in of a save whose pointer write was refused: the bytes landed, which the player must
/// know first, and the session kept the file it had, so the words never call the save current.
const WRITTEN_NOT_CURRENT_LEAD = "The game file was written, but the game did not make it the current file. ";

/// Core's sentence for a save whose pointer write the settings read refused: the game file is on
/// disk, and the repair is the one an unreadable settings file needs.
pub const WRITTEN_SETTINGS_REFUSED_MSG = WRITTEN_NOT_CURRENT_LEAD ++ startup_config.SETTINGS_REFUSED_MSG;

/// Core's sentence for a save whose pointer write the store could not write: the game file is on
/// disk, and the repair is the space or the permission the settings write needs.
pub const WRITTEN_SETTINGS_WRITE_FAILED_MSG = WRITTEN_NOT_CURRENT_LEAD ++ startup_config.SETTINGS_WRITE_FAILED_MSG;

/// Core's sentence for a save the settings store refused to record, one per cause so the repair
/// the player reads is the one that applies.
pub fn writtenNotCurrentMsg(reason: forget_mod.Refusal) []const u8 {
    return switch (reason) {
        .settings_unreadable => WRITTEN_SETTINGS_REFUSED_MSG,
        .settings_unwritable => WRITTEN_SETTINGS_WRITE_FAILED_MSG,
    };
}

pub const SaveFlow = struct {
    session: *FileSession,
    intent: file_policy.WriteIntent,
    /// The write step this flow issues; after a `taken` answer, New name switches it to `save_as`.
    write_step: WriteStep,
    text_buf: [MAX_NAME_LEN + 128]u8 = undefined,
    phase: Phase = .start,
    refused: bool = false,
    /// The save settings this write obeys.
    policy: SavePolicy = SavePolicy.off,
    /// Report the outcome in core's words: a new game's write does, a move's autosave does not.
    report: bool = false,
    taken_text_len: usize = 0,
    /// Core's sentence when the bytes landed but could not be made the current file; null otherwise.
    warning: ?[]const u8 = null,

    const Phase = enum { start, naming, writing, asking, asking_taken, picking, finished };
    const WriteStep = enum { save, save_as, autosave };

    /// A flow writing `target`; the first `next(.start)` writes without replacing.
    pub fn init(session: *FileSession, intent: file_policy.WriteIntent, target: SaveHandle, policy: SavePolicy) SaveFlow {
        var flow = SaveFlow{ .session = session, .intent = intent, .write_step = writeStepFor(intent), .policy = policy };
        flow.setTarget(target);
        return flow;
    }

    /// The new game's first write: an autosave to `target` (never a picker) that reports where it
    /// landed, since starting a game is the player's action and not a move's automatic write.
    pub fn newGame(session: *FileSession, target: SaveHandle, policy: SavePolicy) SaveFlow {
        var flow = SaveFlow{ .session = session, .intent = .auto_save, .write_step = .autosave, .report = true, .policy = policy };
        flow.setTarget(target);
        return flow;
    }

    /// The Save or Save As the player asked for, to `path`, else the current file, else the
    /// platform's default target. A manual Save while autosave is on is refused, since every
    /// change is already written.
    pub fn forCommand(session: *FileSession, intent: file_policy.WriteIntent, path: ?[]const u8, policy: SavePolicy) SaveFlow {
        var flow = SaveFlow{
            .session = session,
            .intent = intent,
            .write_step = writeStepFor(intent),
            .refused = intent == .save and policy.auto_save,
            .policy = policy,
        };
        if (path) |typed| {
            flow.setTarget(SaveHandle.other(typed));
        } else if (session.saveHandle()) |current| {
            flow.setTarget(current);
        } else {
            flow.phase = .naming;
        }
        return flow;
    }

    fn writeStepFor(intent: file_policy.WriteIntent) WriteStep {
        return switch (intent) {
            .save => .save,
            .save_as => .save_as,
            .auto_save => .autosave,
        };
    }

    /// Name the file this flow writes: it is the session's pending file until the write lands.
    fn setTarget(self: *SaveFlow, target: SaveHandle) void {
        self.session.setPendingFile(target);
    }

    /// The locator being written, or empty when none is named.
    fn targetName(self: *const SaveFlow) []const u8 {
        const pending = self.session.pendingFile() orelse return "";
        return pending.locator;
    }

    /// Answer the last step; returns the next step (`.start` first).
    pub fn next(self: *SaveFlow, input: Input) Step {
        switch (self.phase) {
            .start => {
                if (input != .start) return self.fail(step_mod.UNEXPECTED_INPUT_MSG);
                if (self.refused) return self.finish(.{ .show_status = file_policy.SAVE_WHILE_AUTO_SAVE_MSG });
                return self.write(false);
            },
            .naming => {
                if (input == .start) {
                    if (self.refused) return self.finish(.{ .show_status = file_policy.SAVE_WHILE_AUTO_SAVE_MSG });
                    return .resolve_default_target;
                }
                const resolved = switch (input) {
                    .default_target => |t| t,
                    else => return self.fail(step_mod.UNEXPECTED_INPUT_MSG),
                };
                self.setTarget(resolved);
                return self.write(false);
            },
            .writing => {
                const wrote = switch (input) {
                    .wrote => |w| w,
                    else => return self.fail(step_mod.UNEXPECTED_INPUT_MSG),
                };
                return switch (wrote) {
                    .ok => |written| self.succeeded(written),
                    .unbound => |name| self.storedElsewhere(name),
                    .written_not_current => |reason| self.writtenNotCurrent(reason),
                    .exists => self.replaceOrAsk(),
                    .cancelled => self.finish(.done),
                    .taken => |taken| self.askTaken(taken),
                    .failed => |reason| self.writeFailed(reason),
                };
            },
            .asking => {
                const yes = switch (input) {
                    .pressed => |i| i == step_mod.QUESTION_OK,
                    else => return self.fail(step_mod.UNEXPECTED_INPUT_MSG),
                };
                if (yes) return self.write(true);
                return self.finish(self.declinedStep());
            },
            .asking_taken => {
                const reclaim = switch (input) {
                    .pressed => |i| i == step_mod.QUESTION_OK,
                    else => return self.fail(step_mod.UNEXPECTED_INPUT_MSG),
                };
                self.phase = .picking;
                if (reclaim) return .reclaim_file;
                self.write_step = .save_as;
                const pending = self.session.pendingFile() orelse return self.fail(NAME_TOO_LONG_MSG);
                return .{ .save_as = GameWrite.init(pending, false) };
            },
            .picking => {
                const wrote = switch (input) {
                    .wrote => |w| w,
                    else => return self.fail(step_mod.UNEXPECTED_INPUT_MSG),
                };
                return switch (wrote) {
                    .ok => |written| self.succeeded(written),
                    .unbound => |name| self.storedElsewhere(name),
                    .written_not_current => |reason| self.writtenNotCurrent(reason),
                    .exists => self.replaceOrAsk(),
                    .cancelled, .taken => self.repeatTakenAsk(),
                    .failed => |reason| self.writeFailed(reason),
                };
            },
            .finished => return .done,
        }
    }

    /// Issue this flow's write step; `replace` lets it overwrite a file that is already there.
    fn write(self: *SaveFlow, replace: bool) Step {
        const pending = self.session.pendingFile() orelse return self.fail(NAME_TOO_LONG_MSG);
        self.phase = .writing;
        const request = GameWrite.init(pending, replace);
        return switch (self.write_step) {
            .save => .{ .save = request },
            .save_as => .{ .save_as = request },
            .autosave => .{ .autosave = request },
        };
    }

    /// The file is already there: the replace policy writes over it or asks first.
    fn replaceOrAsk(self: *SaveFlow) Step {
        const pending = self.session.pendingFile() orelse SaveHandle.other("");
        log.debug("replace policy: target={s} context={s} is_default={} always_replace={} intent={s}", .{
            pending.locator,
            @tagName(self.session.write_context),
            pending.is_default,
            self.policy.always_replace,
            @tagName(self.intent),
        });
        const decision = file_policy.evaluateOverwritePolicy(.{
            .intent = self.intent,
            .target_exists = true,
            .write_context = self.session.write_context,
            .is_default_file = pending.is_default,
            .always_replace = self.policy.always_replace,
        });
        return switch (decision) {
            .write => self.write(true),
            .require_replace_confirm => self.askReplace(),
        };
    }

    /// This install may not write the platform's file: ask whether to choose it again or save under a new name.
    fn askTaken(self: *SaveFlow, taken: step_mod.Taken) Step {
        // A refused write reports only a name, so the kinds are unknown here; the retry's `wrote ok` carries the real target.
        if (taken.name.len > 0) self.setTarget(SaveHandle.other(taken.name));
        log.warn("write of {s}: this install may not write it; asking the player to choose it again", .{self.targetName()});
        const text = std.fmt.bufPrint(&self.text_buf, file_policy.TAKEN_FMT, .{self.targetName()}) catch
            return self.fail(NAME_TOO_LONG_MSG);
        self.taken_text_len = text.len;
        return self.repeatTakenAsk();
    }

    /// Until a picker writes a file there is nowhere to autosave, so a closed picker asks again.
    fn repeatTakenAsk(self: *SaveFlow) Step {
        self.phase = .asking_taken;
        return step_mod.makeQuestion(.@"error", file_policy.TAKEN_TITLE, self.text_buf[0..self.taken_text_len], file_policy.TAKEN_PICK_LABEL, file_policy.TAKEN_NEW_NAME_LABEL);
    }

    fn askReplace(self: *SaveFlow) Step {
        self.phase = .asking;
        const text = std.fmt.bufPrint(&self.text_buf, file_policy.REPLACE_CONFIRM_FMT, .{std.fs.path.basename(self.targetName())}) catch
            return self.fail(NAME_TOO_LONG_MSG);
        return step_mod.makeQuestion(.warning, file_policy.REPLACE_CONFIRM_TITLE, text, file_policy.REPLACE_CONFIRM_OK_LABEL, file_policy.REPLACE_CONFIRM_CANCEL_LABEL);
    }

    fn declinedStep(self: *const SaveFlow) Step {
        if (self.report) return .{ .show_status = file_policy.WRITE_CANCELLED_MSG };
        return switch (self.intent) {
            .save, .save_as => .{ .show_status = file_policy.WRITE_CANCELLED_MSG },
            .auto_save => .done,
        };
    }

    fn succeeded(self: *SaveFlow, written: SaveHandle) Step {
        self.session.setSaveHandle(written);
        self.session.apply(switch (self.intent) {
            .save => .save_success,
            .save_as => .save_as_success,
            .auto_save => .auto_save_success,
        });
        // A new game's autosave reports where it landed; a move's autosave stays silent.
        if (self.intent == .auto_save and !self.report) return self.finish(.done);
        const text = std.fmt.bufPrint(&self.text_buf, file_policy.SAVED_TO_FMT, .{written.locator}) catch
            return self.finish(.{ .show_status = written.locator });
        return self.finish(.{ .show_status = text });
    }

    /// The player's own file was written and the current file stays as it is: only the status names it.
    fn storedElsewhere(self: *SaveFlow, name: []const u8) Step {
        self.session.markClean();
        const text = std.fmt.bufPrint(&self.text_buf, file_policy.SAVED_TO_FMT, .{name}) catch
            return self.finish(.{ .show_status = name });
        return self.finish(.{ .show_status = text });
    }

    fn writeFailed(self: *SaveFlow, reason: []const u8) Step {
        log.err("write of {s} failed: {s}", .{ self.targetName(), reason });
        return self.fail(SAVE_FAILED_MSG);
    }

    /// The bytes landed but the settings store refused to name them the current file: the session
    /// keeps the file it had, and core's sentence says the game file was written and what to
    /// repair, so no front end words this itself. The store's own line carries the reason.
    fn writtenNotCurrent(self: *SaveFlow, reason: forget_mod.Refusal) Step {
        self.session.markClean();
        const text = writtenNotCurrentMsg(reason);
        self.warning = text;
        return self.finish(.{ .show_status = text });
    }

    fn fail(self: *SaveFlow, msg: []const u8) Step {
        return self.finish(step_mod.promptError(msg));
    }

    fn finish(self: *SaveFlow, terminal: Step) Step {
        self.phase = .finished;
        return terminal;
    }
};

const testing = std.testing;

test "a save whose pointer write was refused says the game file was written, with that cause's repair" {
    const sentence = @import("../../test/sentence.zig");
    try sentence.expectSentence(WRITTEN_SETTINGS_REFUSED_MSG);
    try testing.expect(std.mem.indexOf(u8, WRITTEN_SETTINGS_REFUSED_MSG, "The game file was written") != null);
    // The cause's own repair travels with the news that the bytes landed.
    try testing.expect(std.mem.indexOf(u8, WRITTEN_SETTINGS_REFUSED_MSG, "Repair or delete") != null);
    try sentence.expectSentence(WRITTEN_SETTINGS_WRITE_FAILED_MSG);
    try testing.expect(std.mem.indexOf(u8, WRITTEN_SETTINGS_WRITE_FAILED_MSG, "The game file was written") != null);
    try testing.expect(std.mem.indexOf(u8, WRITTEN_SETTINGS_WRITE_FAILED_MSG, "disk has space") != null);
    try testing.expect(std.mem.indexOf(u8, WRITTEN_SETTINGS_WRITE_FAILED_MSG, "Repair or delete") == null);
    try testing.expectEqualStrings(WRITTEN_SETTINGS_REFUSED_MSG, writtenNotCurrentMsg(.settings_unreadable));
    try testing.expectEqualStrings(WRITTEN_SETTINGS_WRITE_FAILED_MSG, writtenNotCurrentMsg(.settings_unwritable));
}

const AUTO_ON = SavePolicy{ .auto_save = true, .always_replace = false };

test "a refused pointer write keeps the session's file and shows the sentence that says the bytes landed" {
    var session = FileSession{};
    session.setSaveHandle(SaveHandle.other("kept.sud"));
    var flow = SaveFlow.init(&session, .save, SaveHandle.other("written.sud"), SavePolicy.off);
    _ = flow.next(.start);
    const end = flow.next(.{ .wrote = .{ .written_not_current = .settings_unwritable } });
    try testing.expectEqualStrings(WRITTEN_SETTINGS_WRITE_FAILED_MSG, end.show_status);
    // The pointer write was refused, so the save never became the session's file.
    try testing.expectEqualStrings("kept.sud", session.saveHandle().?.locator);
}

test "save to a new file writes without replacing and reports where it saved" {
    var session = FileSession{};
    var flow = SaveFlow.init(&session, .save, SaveHandle.other("/docs/game.sud"), SavePolicy.off);
    const write = flow.next(.start).save;
    try testing.expectEqualStrings("/docs/game.sud", write.target.locator);
    try testing.expect(!write.replace);
    const end = flow.next(.{ .wrote = .{ .ok = SaveHandle.other("/docs/game.sud") } });
    try testing.expectEqualStrings(std.fmt.comptimePrint(file_policy.SAVED_TO_FMT, .{"/docs/game.sud"}), end.show_status);
    try testing.expectEqualStrings("/docs/game.sud", session.saveHandle().?.locator);
    try testing.expectEqual(file_policy.WriteContext.continuation, session.write_context);
}

test "each intent issues its own write step" {
    var session = FileSession{};
    var save_as = SaveFlow.init(&session, .save_as, SaveHandle.other("a.sud"), SavePolicy.off);
    try testing.expectEqualStrings("a.sud", save_as.next(.start).save_as.target.locator);
    var autosave = SaveFlow.init(&session, .auto_save, SaveHandle.other("b.sud"), SavePolicy.off);
    try testing.expectEqualStrings("b.sud", autosave.next(.start).autosave.target.locator);
}

test "a manual save while autosave is on writes nothing and says why" {
    var session = FileSession{};
    var flow = SaveFlow.forCommand(&session, .save, "game.sud", AUTO_ON);
    try testing.expectEqualStrings(file_policy.SAVE_WHILE_AUTO_SAVE_MSG, flow.next(.start).show_status);
    try testing.expect(session.saveHandle() == null);
}

test "save as while autosave is on still writes" {
    var session = FileSession{};
    var flow = SaveFlow.forCommand(&session, .save_as, "game.sud", AUTO_ON);
    try testing.expectEqualStrings("game.sud", flow.next(.start).save_as.target.locator);
}

test "a save with no path writes the current file, else asks for the default target" {
    var session = FileSession{};
    var fresh = SaveFlow.forCommand(&session, .save, null, SavePolicy.off);
    try testing.expect(fresh.next(.start) == .resolve_default_target);
    const default_target = SaveHandle.defaultFile("sudoku.sud");
    const write = fresh.next(.{ .default_target = default_target }).save;
    try testing.expectEqualStrings("sudoku.sud", write.target.locator);
    try testing.expect(write.target.is_default);

    session.setSaveHandle(SaveHandle.other("game.sud"));
    var continued = SaveFlow.forCommand(&session, .save_as, null, SavePolicy.off);
    try testing.expectEqualStrings("game.sud", continued.next(.start).save_as.target.locator);
}

test "a write the platform keeps off the session names the file in the status and leaves the current file" {
    var session = FileSession{ .write_context = .continuation };
    session.setSaveHandle(SaveHandle.other("sudoku.sud"));
    var flow = SaveFlow.forCommand(&session, .save_as, "puzzle1.sud", SavePolicy.off);
    _ = flow.next(.start);
    const end = flow.next(.{ .wrote = .{ .unbound = "puzzle1.sud" } });
    const expected = std.fmt.comptimePrint(file_policy.SAVED_TO_FMT, .{"puzzle1.sud"});
    try testing.expectEqualStrings(expected, end.show_status);
    try testing.expectEqualStrings("sudoku.sud", session.saveHandle().?.locator);
    try testing.expectEqual(file_policy.WriteContext.continuation, session.write_context);
}

test "a refused save does not ask for a target" {
    var session = FileSession{};
    var flow = SaveFlow.forCommand(&session, .save, null, AUTO_ON);
    try testing.expectEqualStrings(file_policy.SAVE_WHILE_AUTO_SAVE_MSG, flow.next(.start).show_status);
}

const taken_ask_text = "Can't save: Sudoku no longer has permission to save to sudoku.sud. Choose the file again to keep saving there, or save it under a new name.";

fn takenAsk(flow: *SaveFlow) !void {
    _ = flow.next(.start);
    const ask = flow.next(.{ .wrote = .{ .taken = .{ .name = "sudoku.sud" } } }).prompt_message;
    try testing.expectEqual(step_mod.MessageType.@"error", ask.type);
    try testing.expectEqualStrings(file_policy.TAKEN_TITLE, ask.title);
    try testing.expectEqualStrings(taken_ask_text, ask.text);
    try testing.expectEqualStrings(file_policy.TAKEN_PICK_LABEL, ask.buttons[step_mod.QUESTION_OK]);
    try testing.expectEqualStrings(file_policy.TAKEN_NEW_NAME_LABEL, ask.buttons[step_mod.QUESTION_CANCEL]);
}

test "a file this install may not write asks, and Choose file reclaims the file" {
    var session = FileSession{};
    var flow = SaveFlow.init(&session, .auto_save, SaveHandle.other("sudoku.sud"), SavePolicy.off);
    try takenAsk(&flow);
    try testing.expect(flow.next(.{ .pressed = step_mod.QUESTION_OK }) == .reclaim_file);
    try testing.expect(flow.next(.{ .wrote = .{ .ok = SaveHandle.other("sudoku.sud") } }) == .done);
    try testing.expectEqualStrings("sudoku.sud", session.saveHandle().?.locator);
    try testing.expectEqual(file_policy.WriteContext.continuation, session.write_context);
}

test "a Save to a file this install may not write asks the same, and Choose file saves there" {
    var session = FileSession{ .write_context = .continuation };
    session.setSaveHandle(SaveHandle.other("sudoku.sud"));
    var flow = SaveFlow.forCommand(&session, .save, null, SavePolicy.off);
    try takenAsk(&flow);
    try testing.expect(flow.next(.{ .pressed = step_mod.QUESTION_OK }) == .reclaim_file);
    const end = flow.next(.{ .wrote = .{ .ok = SaveHandle.other("sudoku.sud") } });
    try testing.expectEqualStrings(std.fmt.comptimePrint(file_policy.SAVED_TO_FMT, .{"sudoku.sud"}), end.show_status);
    try testing.expectEqualStrings("sudoku.sud", session.saveHandle().?.locator);
}

test "New name saves as the taken file's name, and the new file becomes the current file" {
    var session = FileSession{};
    var flow = SaveFlow.init(&session, .auto_save, SaveHandle.other("sudoku.sud"), SavePolicy.off);
    try takenAsk(&flow);
    const save_as = flow.next(.{ .pressed = step_mod.QUESTION_CANCEL }).save_as;
    try testing.expectEqualStrings("sudoku.sud", save_as.target.locator);
    try testing.expect(!save_as.replace);
    try testing.expect(flow.next(.{ .wrote = .{ .ok = SaveHandle.other("mine.sud") } }) == .done);
    try testing.expectEqualStrings("mine.sud", session.saveHandle().?.locator);
}

test "closing the picker asks again, since there is nowhere else to autosave" {
    var session = FileSession{};
    var flow = SaveFlow.init(&session, .auto_save, SaveHandle.other("sudoku.sud"), SavePolicy.off);
    try takenAsk(&flow);
    _ = flow.next(.{ .pressed = step_mod.QUESTION_OK });
    try testing.expectEqualStrings(taken_ask_text, flow.next(.{ .wrote = .cancelled }).prompt_message.text);
    const cancelled = flow.next(.{ .pressed = step_mod.QUESTION_CANCEL }).save_as;
    try testing.expectEqualStrings("sudoku.sud", cancelled.target.locator);
    try testing.expectEqualStrings(SAVE_FAILED_MSG, flow.next(.{ .wrote = .{ .failed = "disk full" } }).prompt_message.text);
    try testing.expect(session.saveHandle() == null);
}

test "save onto an existing file while detached asks, then replaces it" {
    var session = FileSession{};
    var flow = SaveFlow.init(&session, .save, SaveHandle.other("/docs/game.sud"), SavePolicy.off);
    _ = flow.next(.start);
    const ask = flow.next(.{ .wrote = .exists }).prompt_message;
    try testing.expectEqual(step_mod.MessageType.warning, ask.type);
    try testing.expectEqualStrings(file_policy.REPLACE_CONFIRM_TITLE, ask.title);
    try testing.expectEqualStrings(std.fmt.comptimePrint(file_policy.REPLACE_CONFIRM_FMT, .{"game.sud"}), ask.text);
    try testing.expectEqualStrings(file_policy.REPLACE_CONFIRM_OK_LABEL, ask.buttons[step_mod.QUESTION_OK]);
    try testing.expectEqualStrings(file_policy.REPLACE_CONFIRM_CANCEL_LABEL, ask.buttons[step_mod.QUESTION_CANCEL]);
    const write = flow.next(.{ .pressed = step_mod.QUESTION_OK }).save;
    try testing.expectEqualStrings("/docs/game.sud", write.target.locator);
    try testing.expect(write.replace);
}

test "declining the replace question cancels the save without writing" {
    var session = FileSession{};
    var flow = SaveFlow.init(&session, .save_as, SaveHandle.other("game.sud"), SavePolicy.off);
    _ = flow.next(.start);
    _ = flow.next(.{ .wrote = .exists });
    try testing.expectEqualStrings(file_policy.WRITE_CANCELLED_MSG, flow.next(.{ .pressed = step_mod.QUESTION_CANCEL }).show_status);
    try testing.expect(session.saveHandle() == null);
    try testing.expectEqual(file_policy.WriteContext.detached, session.write_context);
}

test "save onto an existing file while continuing replaces it without asking" {
    var session = FileSession{ .write_context = .continuation };
    var flow = SaveFlow.init(&session, .save, SaveHandle.other("game.sud"), SavePolicy.off);
    _ = flow.next(.start);
    const write = flow.next(.{ .wrote = .exists }).save;
    try testing.expectEqualStrings("game.sud", write.target.locator);
    try testing.expect(write.replace);
}

test "write failure shows the error and leaves the session alone" {
    var session = FileSession{};
    var flow = SaveFlow.init(&session, .save, SaveHandle.other("game.sud"), SavePolicy.off);
    _ = flow.next(.start);
    try testing.expectEqualStrings(SAVE_FAILED_MSG, flow.next(.{ .wrote = .{ .failed = "disk full" } }).prompt_message.text);
    try testing.expect(session.saveHandle() == null);
    try testing.expectEqual(file_policy.WriteContext.detached, session.write_context);
}

test "a cancelled platform picker ends the save silently" {
    var session = FileSession{};
    var flow = SaveFlow.init(&session, .save_as, SaveHandle.other("game.sud"), SavePolicy.off);
    _ = flow.next(.start);
    try testing.expect(flow.next(.{ .wrote = .cancelled }) == .done);
}

test "the platform's written name becomes the current file" {
    var session = FileSession{};
    var flow = SaveFlow.init(&session, .save_as, SaveHandle.other("game.sud"), SavePolicy.off);
    _ = flow.next(.start);
    const expected = std.fmt.comptimePrint(file_policy.SAVED_TO_FMT, .{"game (1).sud"});
    const wrote: step_mod.Wrote = .{ .ok = SaveHandle.other("game (1).sud") };
    try testing.expectEqualStrings(expected, flow.next(.{ .wrote = wrote }).show_status);
    try testing.expectEqualStrings("game (1).sud", session.saveHandle().?.locator);
}

test "the default flag the platform reported for the written file becomes the session's" {
    var session = FileSession{};
    var flow = SaveFlow.init(&session, .save_as, SaveHandle.other("game.sud"), SavePolicy.off);
    _ = flow.next(.start);
    const reported = SaveHandle.defaultFile("game.sud");
    _ = flow.next(.{ .wrote = .{ .ok = reported } });
    const current = session.saveHandle().?;
    try testing.expect(current.is_default);
}

test "save and save as record their own success events" {
    var session = FileSession{};
    var save = SaveFlow.init(&session, .save, SaveHandle.other("a.sud"), SavePolicy.off);
    _ = save.next(.start);
    _ = save.next(.{ .wrote = .{ .ok = SaveHandle.other("a.sud") } });
    try testing.expectEqual(file_policy.WriteContext.continuation, session.write_context);

    session.apply(.new_game_success);
    var save_as = SaveFlow.init(&session, .save_as, SaveHandle.other("b.sud"), SavePolicy.off);
    _ = save_as.next(.start);
    _ = save_as.next(.{ .wrote = .{ .ok = SaveHandle.other("b.sud") } });
    try testing.expectEqual(file_policy.WriteContext.continuation, session.write_context);
    try testing.expectEqualStrings("b.sud", session.saveHandle().?.locator);
}

test "an unexpected input ends the flow with an error" {
    var session = FileSession{};
    var flow = SaveFlow.init(&session, .save, SaveHandle.other("game.sud"), SavePolicy.off);
    _ = flow.next(.start);
    try testing.expectEqualStrings(step_mod.UNEXPECTED_INPUT_MSG, flow.next(.{ .pressed = step_mod.QUESTION_OK }).prompt_message.text);
    try testing.expect(flow.next(.start) == .done);
}

test "a new game's autosave reports where it landed, or that it was not saved" {
    var session = FileSession{};
    var flow = SaveFlow.newGame(&session, SaveHandle.other("mine.sud"), SavePolicy.off);
    _ = flow.next(.start);
    const expected = std.fmt.comptimePrint(file_policy.SAVED_TO_FMT, .{"mine.sud"});
    const wrote: step_mod.Wrote = .{ .ok = SaveHandle.other("mine.sud") };
    try testing.expectEqualStrings(expected, flow.next(.{ .wrote = wrote }).show_status);
    try testing.expectEqual(file_policy.WriteContext.continuation, session.write_context);

    var declined_session = FileSession{};
    var declined = SaveFlow.newGame(&declined_session, SaveHandle.other("mine.sud"), SavePolicy.off);
    _ = declined.next(.start);
    try testing.expectEqualStrings(file_policy.REPLACE_CONFIRM_TITLE, declined.next(.{ .wrote = .exists }).prompt_message.title);
    const ended = declined.next(.{ .pressed = step_mod.QUESTION_CANCEL });
    try testing.expectEqualStrings(file_policy.WRITE_CANCELLED_MSG, ended.show_status);
    try testing.expectEqual(file_policy.WriteContext.detached, declined_session.write_context);
}

const REPLACE_ON = SavePolicy{ .auto_save = true, .always_replace = true };

/// The platform's own default file, as its adapter builds it.
fn defaultFileTarget() SaveHandle {
    return SaveHandle.defaultFile(save_defaults.DEFAULT_SAVE_FILE);
}

/// True when the flow asks "Replace file?" after the host says the target exists.
fn asksReplace(flow: *SaveFlow) bool {
    _ = flow.next(.start);
    const step = flow.next(.{ .wrote = .exists });
    return step == .prompt_message and
        std.mem.eql(u8, step.prompt_message.title, file_policy.REPLACE_CONFIRM_TITLE);
}

test "a new game onto an existing default file replaces it without asking" {
    var session = FileSession{};
    var flow = SaveFlow.newGame(&session, defaultFileTarget(), REPLACE_ON);
    _ = flow.next(.start);
    const write = flow.next(.{ .wrote = .exists }).autosave;
    try testing.expectEqualStrings(save_defaults.DEFAULT_SAVE_FILE, write.target.locator);
    try testing.expect(write.replace);
}

test "a new game onto an existing file with another name asks" {
    var session = FileSession{};
    var flow = SaveFlow.newGame(&session, SaveHandle.other("mine.sud"), REPLACE_ON);
    try testing.expect(asksReplace(&flow));
}

test "a new game onto a file the platform did not mark as its default asks, even over the default name" {
    var session = FileSession{};
    const target = SaveHandle.other(save_defaults.DEFAULT_SAVE_FILE);
    var flow = SaveFlow.newGame(&session, target, REPLACE_ON);
    try testing.expect(asksReplace(&flow));
}

test "save as onto the default file asks even with always replace on" {
    var session = FileSession{ .write_context = .continuation };
    var flow = SaveFlow.init(&session, .save_as, defaultFileTarget(), REPLACE_ON);
    try testing.expect(asksReplace(&flow));
}

test "a new game onto the default file asks when always replace is off" {
    var session = FileSession{};
    var flow = SaveFlow.newGame(&session, defaultFileTarget(), SavePolicy.off);
    try testing.expect(asksReplace(&flow));
}

test "a save clears the dirty flag whichever way the write lands, and a failed or cancelled one keeps it" {
    const landed = [_]step_mod.Wrote{
        .{ .ok = SaveHandle.other("game.sud") },
        .{ .unbound = "game.sud" },
        .{ .written_not_current = .settings_unreadable },
    };
    for (landed) |wrote| {
        var session = FileSession{};
        session.markDirty();
        var flow = SaveFlow.forCommand(&session, .save_as, "game.sud", SavePolicy.off);
        _ = flow.next(.start);
        _ = flow.next(.{ .wrote = wrote });
        try testing.expect(!session.isDirty());
    }
    const unwritten = [_]step_mod.Wrote{ .cancelled, .{ .failed = "AccessDenied" } };
    for (unwritten) |wrote| {
        var session = FileSession{};
        session.markDirty();
        var flow = SaveFlow.forCommand(&session, .save_as, "game.sud", SavePolicy.off);
        _ = flow.next(.start);
        _ = flow.next(.{ .wrote = wrote });
        try testing.expect(session.isDirty());
    }
}
