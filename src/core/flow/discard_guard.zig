// DiscardGuard: before a command throws the game away, ask "Your game is not saved." when the game
// is dirty, and say whether the command may run. Every front end shows the same question.
const std = @import("std");
const file_policy = @import("../file_policy.zig");
const step_mod = @import("step.zig");
const file_session_mod = @import("file_session.zig");
const save_mod = @import("save.zig");
const logger = @import("../logger.zig");

const Step = step_mod.Step;
const Input = step_mod.Input;
const FileSession = file_session_mod.FileSession;
const SaveFlow = save_mod.SaveFlow;
const SavePolicy = file_policy.SavePolicy;
const log = logger.Logger(.flow);

/// The question's title.
pub const NOT_SAVED_TITLE = "Unsaved game";
/// The question the player answers before a discarding command runs.
pub const NOT_SAVED_TEXT = "Your game is not saved.";
/// Button labels, left to right; the rightmost is the default.
pub const DONT_SAVE_LABEL = "Don't save";
pub const SAVE_LABEL = "Save";

/// The question's answers, in the order the buttons are shown. The enum builds the labels and reads the
/// pressed index, so the two cannot drift apart.
pub const Answer = enum(usize) {
    dont_save,
    save,

    /// The button's position in the prompt; what the player's press reports.
    pub fn index(self: Answer) usize {
        return @backingInt(self);
    }

    /// The answer a pressed button index stands for; null when the question offers no such button.
    pub fn fromIndex(pressed: usize) ?Answer {
        return std.enums.fromInt(Answer, pressed);
    }

    /// The label on this answer's button.
    pub fn label(self: Answer) []const u8 {
        return switch (self) {
            .dont_save => DONT_SAVE_LABEL,
            .save => SAVE_LABEL,
        };
    }
};

/// The button labels, indexed by `Answer`.
const BUTTONS = blk: {
    var labels: [std.enums.values(Answer).len][]const u8 = undefined;
    for (std.enums.values(Answer)) |answer| labels[answer.index()] = answer.label();
    break :blk labels;
};

/// What the guard tells the flow that asked it.
pub const Verdict = union(enum) {
    /// Show this step and answer it; the guard is not finished.
    ask: Step,
    /// The command may run: the game was clean, was saved, or the player chose not to save it.
    proceed,
};

/// The question as a prompt: Don't save, Save. Dismissing it answers nothing, so only a button leaves it.
pub fn makePrompt() Step {
    return .{ .prompt_message = .{
        .type = .warning,
        .title = NOT_SAVED_TITLE,
        .text = NOT_SAVED_TEXT,
        .buttons = &BUTTONS,
    } };
}

/// One run of the guard: asks when the session is dirty, runs the normal Save on Save, and reads the
/// dirty flag afterwards to learn whether the write landed.
pub const DiscardGuard = struct {
    session: *FileSession,
    policy: SavePolicy,
    phase: Phase = .start,
    save: SaveFlow = undefined,

    const Phase = enum { start, asking, saving, warning };

    /// A guard over `session`; `policy` is the Save's own policy.
    pub fn init(session: *FileSession, policy: SavePolicy) DiscardGuard {
        return .{ .session = session, .policy = policy };
    }

    /// Answer the last step; returns what the asking flow does next (`.start` first).
    pub fn next(self: *DiscardGuard, input: Input) Verdict {
        switch (self.phase) {
            .start => {
                if (input != .start) return self.unexpected();
                if (!self.session.isDirty()) return .proceed;
                return self.askAgain();
            },
            .asking => return self.answered(input),
            .saving => return self.saved(self.save.next(input)),
            // The warning was acknowledged: the Save is done and the command may run.
            .warning => return if (input == .ack) .proceed else self.unexpected(),
        }
    }

    fn answered(self: *DiscardGuard, input: Input) Verdict {
        const pressed = switch (input) {
            .pressed => |i| i,
            else => return self.unexpected(),
        };
        const answer = Answer.fromIndex(pressed) orelse return self.unexpected();
        return switch (answer) {
            .dont_save => .proceed,
            .save => self.startSave(),
        };
    }

    fn startSave(self: *DiscardGuard) Verdict {
        self.save = SaveFlow.forCommand(self.session, .save, null, self.policy);
        self.phase = .saving;
        return self.saved(self.save.next(.start));
    }

    /// A Save step that is not terminal goes on to the adapter; when the Save ends, the flag says whether
    /// it landed, and a game still dirty is asked about again.
    fn saved(self: *DiscardGuard, step: Step) Verdict {
        if (!step_mod.isTerminal(step)) return .{ .ask = step };
        if (self.session.isDirty()) return self.askAgain();
        // The game was written but core has a warning about it: the player reads it before the command runs.
        if (self.save.warning) |text| {
            self.phase = .warning;
            return .{ .ask = step_mod.promptError(text) };
        }
        return .proceed;
    }

    fn askAgain(self: *DiscardGuard) Verdict {
        self.phase = .asking;
        return .{ .ask = makePrompt() };
    }

    /// An answer the question does not offer is logged and the question is asked again.
    fn unexpected(self: *DiscardGuard) Verdict {
        log.warn("discard guard got an answer it did not ask for", .{});
        return self.askAgain();
    }
};

// --- tests ---

const testing = std.testing;
const SaveHandle = @import("../save_handle.zig").SaveHandle;
const forget_mod = @import("forget.zig");

/// The default save file the tests name.
fn defaultFile() SaveHandle {
    return SaveHandle.other("sudoku.sud");
}

fn dirtySession() FileSession {
    var session = FileSession{};
    session.markDirty();
    return session;
}

/// Run the guard through Save up to the write step; returns the guard after the write was asked for.
fn saveUpToWrite(guard: *DiscardGuard) !void {
    _ = guard.next(.start);
    const naming = guard.next(.{ .pressed = Answer.save.index() });
    try testing.expect(naming.ask == .resolve_default_target);
    const writing = guard.next(.{ .default_target = defaultFile() });
    try testing.expect(writing.ask == .save);
}

test "a clean game is not asked about" {
    var session = FileSession{};
    var guard = DiscardGuard.init(&session, SavePolicy.off);
    try testing.expect(guard.next(.start) == .proceed);
}

test "a dirty game is asked Don't save, Save" {
    var session = dirtySession();
    var guard = DiscardGuard.init(&session, SavePolicy.off);
    const asked = guard.next(.start).ask.prompt_message;
    try testing.expectEqualStrings(NOT_SAVED_TEXT, asked.text);
    const labels = [_][]const u8{ DONT_SAVE_LABEL, SAVE_LABEL };
    try testing.expectEqual(labels.len, asked.buttons.len);
    for (labels, asked.buttons) |label, shown| try testing.expectEqualStrings(label, shown);
    try testing.expect(asked.dismissAnswer() == null);
}

test "Don't save lets the command run and leaves the game dirty" {
    var session = dirtySession();
    var guard = DiscardGuard.init(&session, SavePolicy.off);
    _ = guard.next(.start);
    try testing.expect(guard.next(.{ .pressed = Answer.dont_save.index() }) == .proceed);
    try testing.expect(session.isDirty());
}

test "Save that lands lets the command run" {
    var session = dirtySession();
    var guard = DiscardGuard.init(&session, SavePolicy.off);
    try saveUpToWrite(&guard);
    try testing.expect(guard.next(.{ .wrote = .{ .ok = defaultFile() } }) == .proceed);
    try testing.expect(!session.isDirty());
}

test "Save whose picker is cancelled asks the question again" {
    var session = dirtySession();
    var guard = DiscardGuard.init(&session, SavePolicy.off);
    try saveUpToWrite(&guard);
    const again = guard.next(.{ .wrote = .cancelled }).ask.prompt_message;
    try testing.expectEqualStrings(NOT_SAVED_TEXT, again.text);
    try testing.expect(session.isDirty());
}

test "Save that fails shows the Save's error, then asks the question again until a Save lands" {
    var session = dirtySession();
    var guard = DiscardGuard.init(&session, SavePolicy.off);
    try saveUpToWrite(&guard);
    const shown = guard.next(.{ .wrote = .{ .failed = "AccessDenied" } });
    try testing.expectEqualStrings(save_mod.SAVE_FAILED_MSG, shown.ask.prompt_message.text);
    // The error is acknowledged, the Save ends, and the flag says it did not land.
    const again = guard.next(.ack).ask.prompt_message;
    try testing.expectEqualStrings(NOT_SAVED_TEXT, again.text);
    try testing.expect(session.isDirty());

    // The second try lands.
    _ = guard.next(.{ .pressed = Answer.save.index() });
    _ = guard.next(.{ .default_target = defaultFile() });
    try testing.expect(guard.next(.{ .wrote = .{ .ok = defaultFile() } }) == .proceed);
}

test "an answer the question does not offer asks it again" {
    var session = dirtySession();
    var guard = DiscardGuard.init(&session, SavePolicy.off);
    _ = guard.next(.start);
    const again = guard.next(.{ .pressed = Answer.save.index() + 1 }).ask.prompt_message;
    try testing.expectEqualStrings(NOT_SAVED_TEXT, again.text);
}

test "a Save that landed with a warning shows it, and the command runs once it is acknowledged" {
    var session = dirtySession();
    var guard = DiscardGuard.init(&session, SavePolicy.off);
    try saveUpToWrite(&guard);
    const refusal = forget_mod.Refusal.settings_unwritable;
    const warned = guard.next(.{ .wrote = .{ .written_not_current = refusal } });
    try testing.expectEqualStrings(save_mod.writtenNotCurrentMsg(refusal), warned.ask.prompt_message.text);
    try testing.expect(!session.isDirty());
    try testing.expect(guard.next(.ack) == .proceed);
}
