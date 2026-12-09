// AutosaveFlow: after a state-changing command, write the game to the current
// file (or the platform default) through the same steps as Save.
const std = @import("std");
const file_policy = @import("../file_policy.zig");
const command = @import("../command.zig");
const step_mod = @import("step.zig");
const file_session_mod = @import("file_session.zig");
const save_mod = @import("save.zig");
const SaveHandle = @import("../save_handle.zig").SaveHandle;

const Step = step_mod.Step;
const Input = step_mod.Input;
const FileSession = file_session_mod.FileSession;
const SaveFlow = save_mod.SaveFlow;
const SavePolicy = file_policy.SavePolicy;

pub const AutosaveFlow = struct {
    session: *FileSession,
    policy: SavePolicy,
    /// Whether the command changed the game; a no-op result must not write or bind a file.
    changed: bool = true,
    tag: command.CommandTag,
    phase: Phase = .start,
    save: SaveFlow = undefined,

    const Phase = enum { start, resolving, saving, finished };

    /// Autosave after `tag` ran; skipped when autosave is off, the command changed nothing, or
    /// the tag never changes the game.
    pub fn afterCommand(session: *FileSession, policy: SavePolicy, tag: command.CommandTag, changed: bool) AutosaveFlow {
        return .{ .session = session, .policy = policy, .changed = changed, .tag = tag };
    }

    /// Answer the last step; returns the next step (`.start` first).
    pub fn next(self: *AutosaveFlow, input: Input) Step {
        switch (self.phase) {
            .start => {
                if (input != .start) return self.finish(step_mod.promptError(step_mod.UNEXPECTED_INPUT_MSG));
                if (!self.policy.auto_save) return self.finish(.done);
                return self.startAfterCommand(self.tag);
            },
            .resolving => {
                const resolved = switch (input) {
                    .default_target => |t| t,
                    else => return self.finish(step_mod.promptError(step_mod.UNEXPECTED_INPUT_MSG)),
                };
                return self.saveTo(resolved);
            },
            .saving => {
                const step = self.save.next(input);
                return if (step_mod.isTerminal(step)) self.finish(step) else step;
            },
            .finished => return .done,
        }
    }

    fn startAfterCommand(self: *AutosaveFlow, tag: command.CommandTag) Step {
        if (!self.changed) return self.finish(.done);
        if (!file_policy.commandTriggersAutoSave(tag)) return self.finish(.done);
        if (self.session.currentFile()) |current| return self.saveTo(current);
        self.phase = .resolving;
        return .resolve_default_target;
    }

    fn saveTo(self: *AutosaveFlow, target: SaveHandle) Step {
        self.save = SaveFlow.init(self.session, .auto_save, target, self.policy);
        self.phase = .saving;
        return self.next(.start);
    }

    fn finish(self: *AutosaveFlow, terminal: Step) Step {
        self.phase = .finished;
        return terminal;
    }
};

const testing = std.testing;
const AUTO_ON = SavePolicy{ .auto_save = true, .always_replace = false };

test "autosave off does nothing" {
    var session = FileSession{};
    var flow = AutosaveFlow.afterCommand(&session, SavePolicy.off, .fill, true);
    try testing.expect(flow.next(.start) == .done);
}

test "commands that do not change the game do not autosave" {
    var session = FileSession{};
    var flow = AutosaveFlow.afterCommand(&session, AUTO_ON, .set_config, true);
    try testing.expect(flow.next(.start) == .done);
}

test "with no current file autosave asks the platform for its default target" {
    var session = FileSession{};
    var flow = AutosaveFlow.afterCommand(&session, AUTO_ON, .fill, true);
    try testing.expect(flow.next(.start) == .resolve_default_target);
    const default_answer: step_mod.Input = .{ .default_target = SaveHandle.other("sudoku.sud") };
    const written = flow.next(default_answer).autosave;
    try testing.expectEqualStrings("sudoku.sud", written.target.locator);
    try testing.expect(flow.next(.{ .wrote = .{ .ok = SaveHandle.other("sudoku.sud") } }) == .done);
    try testing.expectEqualStrings("sudoku.sud", session.currentFile().?.locator);
    try testing.expectEqual(file_policy.WriteContext.continuation, session.write_context);
}

test "autosave follows the current file" {
    var session = FileSession{ .write_context = .continuation };
    session.setCurrentFile(SaveHandle.other("/docs/game.sud"));
    var flow = AutosaveFlow.afterCommand(&session, AUTO_ON, .undo, true);
    const first = flow.next(.start).autosave;
    try testing.expectEqualStrings("/docs/game.sud", first.target.locator);
    const write = flow.next(.{ .wrote = .exists }).autosave;
    try testing.expectEqualStrings("/docs/game.sud", write.target.locator);
    try testing.expect(write.replace);
    try testing.expect(flow.next(.{ .wrote = .{ .ok = SaveHandle.other("/docs/game.sud") } }) == .done);
}

test "autosave onto an existing file after New asks first and keeps it when declined" {
    var session = FileSession{};
    session.setCurrentFile(SaveHandle.other("game.sud"));
    session.apply(.new_game_success);
    var flow = AutosaveFlow.afterCommand(&session, AUTO_ON, .paste, true);
    _ = flow.next(.start);
    try testing.expectEqualStrings(std.fmt.comptimePrint(file_policy.REPLACE_CONFIRM_FMT, .{"game.sud"}), flow.next(.{ .wrote = .exists }).prompt_message.text);
    try testing.expect(flow.next(.{ .pressed = step_mod.QUESTION_CANCEL }) == .done);
    try testing.expectEqual(file_policy.WriteContext.detached, session.write_context);
}

test "autosave write failure is shown" {
    var session = FileSession{};
    session.setCurrentFile(SaveHandle.other("game.sud"));
    var flow = AutosaveFlow.afterCommand(&session, AUTO_ON, .fill, true);
    _ = flow.next(.start);
    try testing.expectEqualStrings(save_mod.SAVE_FAILED_MSG, flow.next(.{ .wrote = .{ .failed = "AccessDenied" } }).prompt_message.text);
}
