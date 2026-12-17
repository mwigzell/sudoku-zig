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

/// Button indices of the question, in the order the labels are shown.
pub const ANSWER_DONT_SAVE: usize = 0;
pub const ANSWER_SAVE: usize = 1;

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
        .buttons = &.{ DONT_SAVE_LABEL, SAVE_LABEL },
    } };
}

/// One run of the guard: asks when the session is dirty, runs the normal Save on Save, and reads the
/// dirty flag afterwards to learn whether the write landed.
pub const DiscardGuard = struct {
    session: *FileSession,
    policy: SavePolicy,
    phase: Phase = .start,
    save: SaveFlow = undefined,

    const Phase = enum { start, asking, saving };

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
        }
    }

    fn answered(self: *DiscardGuard, input: Input) Verdict {
        const pressed = switch (input) {
            .pressed => |i| i,
            else => return self.unexpected(),
        };
        return switch (pressed) {
            ANSWER_DONT_SAVE => .proceed,
            ANSWER_SAVE => self.startSave(),
            else => self.unexpected(),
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

fn dirtySession() FileSession {
    var session = FileSession{};
    session.markDirty();
    return session;
}

/// Run the guard through Save up to the write step; returns the guard after the write was asked for.
fn saveUpToWrite(guard: *DiscardGuard) !void {
    _ = guard.next(.start);
    const naming = guard.next(.{ .pressed = ANSWER_SAVE });
    try testing.expect(naming.ask == .resolve_default_target);
    const writing = guard.next(.{ .default_target = SaveHandle.other("sudoku.sud") });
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
    try testing.expect(guard.next(.{ .pressed = ANSWER_DONT_SAVE }) == .proceed);
    try testing.expect(session.isDirty());
}

test "Save that lands lets the command run" {
    var session = dirtySession();
    var guard = DiscardGuard.init(&session, SavePolicy.off);
    try saveUpToWrite(&guard);
    try testing.expect(guard.next(.{ .wrote = .{ .ok = SaveHandle.other("sudoku.sud") } }) == .proceed);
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
    _ = guard.next(.{ .pressed = ANSWER_SAVE });
    _ = guard.next(.{ .default_target = SaveHandle.other("sudoku.sud") });
    try testing.expect(guard.next(.{ .wrote = .{ .ok = SaveHandle.other("sudoku.sud") } }) == .proceed);
}

test "an answer the question does not offer asks it again" {
    var session = dirtySession();
    var guard = DiscardGuard.init(&session, SavePolicy.off);
    _ = guard.next(.start);
    const again = guard.next(.{ .pressed = ANSWER_SAVE + 1 }).ask.prompt_message;
    try testing.expectEqualStrings(NOT_SAVED_TEXT, again.text);
}
