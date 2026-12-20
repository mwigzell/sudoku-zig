const std = @import("std");
const command = @import("command.zig");
const Config = @import("config.zig").Config;

/// Shared write-intent categories for save persistence paths.
pub const WriteIntent = enum {
    save,
    save_as,
    auto_save,
};

/// Shared overwrite decision returned to platform adapters.
pub const OverwriteDecision = enum {
    write,
    require_replace_confirm,
};

/// Shared write-lane state:
/// - continuation: writing the current active lane (no replace prompt for existing target)
/// - detached: first write after lane reset/new context (existing target requires confirm)
pub const WriteContext = enum {
    continuation,
    detached,
};

/// Lifecycle events that drive overwrite-context transitions across seams.
pub const WriteContextEvent = enum {
    startup_restore,
    startup_new,
    startup_idle,
    open_success,
    open_unbound_success,
    save_success,
    save_as_success,
    auto_save_success,
    new_game_success,
    import_success,
    paste_success,
};

/// Replace question asked before overwriting an existing file; `{s}` is the file name.
pub const REPLACE_CONFIRM_TITLE: []const u8 = "Replace file?";
pub const REPLACE_CONFIRM_FMT = "The file {s} already exists. Do you want to replace it?";
pub const REPLACE_CONFIRM_OK_LABEL: []const u8 = "Replace";
pub const REPLACE_CONFIRM_CANCEL_LABEL: []const u8 = "Cancel";

/// Status after the user declines to replace a file on Save / Save As.
pub const WRITE_CANCELLED_MSG: []const u8 = "The game was not saved.";
/// Status after a successful Save / Save As; `{s}` is the written target.
pub const SAVED_TO_FMT = "The game was saved to {s}.";
/// Question when this install may not write the target (an earlier install created it, or its permission is gone); `{s}` is the file.
pub const TAKEN_TITLE: []const u8 = "Can't save";
pub const TAKEN_FMT = "Can't save: Sudoku no longer has permission to save to {s}. Choose the file again to keep saving there, or save it under a new name.";
pub const TAKEN_PICK_LABEL: []const u8 = "Choose file";
pub const TAKEN_NEW_NAME_LABEL: []const u8 = "New name";

/// Status when the player asks to Save while autosave is on.
pub const SAVE_WHILE_AUTO_SAVE_MSG: []const u8 = "Auto Save is on, so your game is already saved.";

/// Shared overwrite-policy inputs:
pub const OverwriteInput = struct {
    intent: WriteIntent,
    target_exists: bool,
    write_context: WriteContext,
    /// The file to replace is the platform's own default file (`SaveHandle.is_default`).
    is_default_file: bool,
    /// The always_replace setting: replace the default file without asking.
    always_replace: bool,
};

/// The save settings the flows consult, read from `Config` in one place.
pub const SavePolicy = struct {
    /// Write successful state-changing commands automatically.
    auto_save: bool,
    /// Replace the app's own default file without asking.
    always_replace: bool,

    /// Both settings off: for writes that never ask and never autosave.
    pub const off = SavePolicy{ .auto_save = false, .always_replace = false };

    /// The policy `cfg` currently holds; the only place the save fields of Config are read.
    pub fn fromConfig(cfg: *const Config) SavePolicy {
        return .{ .auto_save = cfg.auto_save, .always_replace = cfg.always_replace };
    }
};

/// Central overwrite policy:
/// - writes to missing targets never prompt
/// - Save As onto an existing target always asks
/// - Save and autosave continuing an existing target do not prompt
/// - detached writes to existing targets require explicit replace confirm
pub fn evaluateOverwritePolicy(input: OverwriteInput) OverwriteDecision {
    if (!input.target_exists) return .write;
    if (input.intent == .save_as) return .require_replace_confirm;
    if (input.write_context == .continuation) return .write;
    if (input.is_default_file and input.always_replace) return .write;
    return .require_replace_confirm;
}

/// Maps a lifecycle event to the next overwrite context used by save policy.
pub fn nextWriteContext(current: WriteContext, event: WriteContextEvent) WriteContext {
    _ = current;
    return switch (event) {
        .startup_restore, .open_success, .save_success, .save_as_success, .auto_save_success => .continuation,
        .startup_new, .startup_idle, .new_game_success, .open_unbound_success, .import_success, .paste_success => .detached,
    };
}

/// What a command does to the saved game and the settings; every front end reads it from `commandTraits`, so a
/// new `CommandTag` is classified once, in one place.
pub const CommandTraits = struct {
    /// The command changes what the saved game holds, so autosave writes it afterwards.
    triggers_autosave: bool = false,
    /// The command throws the current game away (a load, a new game, or exit; Android's Back is
    /// `save_guard`), so every front end's guard asks before running it while the game holds unsaved changes.
    discards_game: bool = false,
    /// The command's change belongs in `config.json`.
    persists_config: bool = false,
};

/// The traits of `tag`: the one table that classifies every command.
pub fn commandTraits(tag: command.CommandTag) CommandTraits {
    return switch (tag) {
        .fill, .clear, .undo, .redo, .hint, .solve_for_me, .pencil => .{ .triggers_autosave = true },
        // A bookmark is saved data too, so pinning or rewinding writes what the game now holds.
        .bookmark, .rewind => .{ .triggers_autosave = true },
        // The saved game holds the selected cell and the pencil flag, so changing them is written
        // at once: nothing is left for a closing app to flush.
        .select, .deselect, .press, .toggle_pencil_mode => .{ .triggers_autosave = true },
        // A load writes nothing: the loaded bytes are the game; autosave runs after the player's next change.
        .open, .import, .paste => .{ .discards_game = true },
        .new, .quit, .save_guard => .{ .discards_game = true },
        .set_config => .{ .persists_config = true },
        // The hilight is view state that is never saved, so it writes nothing.
        .menu, .save, .@"export", .copy, .save_as, .settings, .hilight_digit => .{},
    };
}

test "overwrite policy requires confirm for every intent when target exists" {
    const intents = [_]WriteIntent{ .save, .save_as, .auto_save };
    for (intents) |intent| {
        try std.testing.expectEqual(OverwriteDecision.require_replace_confirm, evaluateOverwritePolicy(.{
            .intent = intent,
            .target_exists = true,
            .write_context = .detached,
            .is_default_file = false,
            .always_replace = false,
        }));
    }
}

test "overwrite policy allows write for every intent when target does not exist" {
    const intents = [_]WriteIntent{ .save, .save_as, .auto_save };
    for (intents) |intent| {
        try std.testing.expectEqual(OverwriteDecision.write, evaluateOverwritePolicy(.{
            .intent = intent,
            .target_exists = false,
            .write_context = .detached,
            .is_default_file = false,
            .always_replace = false,
        }));
    }
}

test "save as onto an existing file always asks, even when continuing it" {
    try std.testing.expectEqual(OverwriteDecision.require_replace_confirm, evaluateOverwritePolicy(.{
        .intent = .save_as,
        .target_exists = true,
        .write_context = .continuation,
        .is_default_file = false,
        .always_replace = false,
    }));
}

test "save and autosave continue an existing file without asking" {
    const intents = [_]WriteIntent{ .save, .auto_save };
    for (intents) |intent| {
        try std.testing.expectEqual(OverwriteDecision.write, evaluateOverwritePolicy(.{
            .intent = intent,
            .target_exists = true,
            .write_context = .continuation,
            .is_default_file = false,
            .always_replace = false,
        }));
    }
}

test "nextWriteContext maps restore/open/save events to continuation" {
    const continuation_events = [_]WriteContextEvent{
        .startup_restore,
        .open_success,
        .save_success,
        .save_as_success,
        .auto_save_success,
    };
    for (continuation_events) |event| {
        try std.testing.expectEqual(WriteContext.continuation, nextWriteContext(.detached, event));
    }
}

test "nextWriteContext maps new/import/paste/idle events to detached" {
    const detached_events = [_]WriteContextEvent{
        .startup_new,
        .startup_idle,
        .new_game_success,
        .open_unbound_success,
        .import_success,
        .paste_success,
    };
    for (detached_events) |event| {
        try std.testing.expectEqual(WriteContext.detached, nextWriteContext(.continuation, event));
    }
}

test "game-changing commands trigger autosave; saves and settings do not" {
    for ([_]command.CommandTag{ .fill, .undo, .hint, .solve_for_me }) |tag| {
        try std.testing.expect(commandTraits(tag).triggers_autosave);
    }
    for ([_]command.CommandTag{ .open, .import, .paste, .save, .save_as, .@"export", .set_config }) |tag| {
        try std.testing.expect(!commandTraits(tag).triggers_autosave);
    }
}

test "selecting a cell and the pencil flag trigger autosave: the saved game holds both" {
    for ([_]command.CommandTag{ .select, .deselect, .press, .toggle_pencil_mode }) |tag| {
        try std.testing.expect(commandTraits(tag).triggers_autosave);
    }
}

test "file prompts read as sentences that start with words, not the file name" {
    const sentence = @import("../test/sentence.zig");
    var buf: [256]u8 = undefined;
    try sentence.expectSentence(try std.fmt.bufPrint(&buf, REPLACE_CONFIRM_FMT, .{"game.sud"}));
    try sentence.expectSentence(try std.fmt.bufPrint(&buf, TAKEN_FMT, .{"sudoku.sud"}));
    try sentence.expectSentence(SAVE_WHILE_AUTO_SAVE_MSG);
}

test "overwrite policy follows the always-replace table" {
    const Row = struct {
        intent: WriteIntent,
        exists: bool,
        context: WriteContext,
        is_default: bool,
        always: bool,
        expected: OverwriteDecision,
    };
    const rows = [_]Row{
        .{ .intent = .auto_save, .exists = true, .context = .detached, .is_default = true, .always = true, .expected = .write },
        .{ .intent = .auto_save, .exists = true, .context = .detached, .is_default = true, .always = false, .expected = .require_replace_confirm },
        .{ .intent = .auto_save, .exists = true, .context = .detached, .is_default = false, .always = true, .expected = .require_replace_confirm },
        .{ .intent = .save_as, .exists = true, .context = .detached, .is_default = true, .always = true, .expected = .require_replace_confirm },
        .{ .intent = .save, .exists = true, .context = .continuation, .is_default = false, .always = false, .expected = .write },
        .{ .intent = .save, .exists = false, .context = .detached, .is_default = false, .always = false, .expected = .write },
    };
    for (rows) |row| {
        const actual = evaluateOverwritePolicy(.{
            .intent = row.intent,
            .target_exists = row.exists,
            .write_context = row.context,
            .is_default_file = row.is_default,
            .always_replace = row.always,
        });
        try std.testing.expectEqual(row.expected, actual);
    }
}

test "SavePolicy reads both save settings from the config" {
    var cfg = Config.default();
    cfg.auto_save = false;
    cfg.always_replace = true;
    const policy = SavePolicy.fromConfig(&cfg);
    try std.testing.expect(!policy.auto_save);
    try std.testing.expect(policy.always_replace);
}

test "commandTraits.discards_game names New, Open, Import, Paste, Quit and save_guard, and no other command" {
    const discarding = [_]command.CommandTag{ .new, .open, .import, .paste, .quit, .save_guard };
    for (std.enums.values(command.CommandTag)) |tag| {
        const expected = std.mem.indexOfScalar(command.CommandTag, &discarding, tag) != null;
        try std.testing.expectEqual(expected, commandTraits(tag).discards_game);
    }
}
