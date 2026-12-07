// Bound-file matrix: Save, Save As, Open and Restore for each kind of file the player sees
// (`Folder`), with always_replace on and off; outcomes are literals written from the spec.
const std = @import("std");
const config = @import("../../core/config.zig");
const game_engine = @import("../../core/engine/game_engine.zig");
const file_policy = @import("../../core/file_policy.zig");
const save_target = @import("../../core/save_target.zig");
const step_mod = @import("../../core/flow/step.zig");
const file_session_mod = @import("../../core/flow/file_session.zig");
const command_mod = @import("../../core/flow/command.zig");
const save_mod = @import("../../core/flow/save.zig");
const startup = @import("../../core/flow/startup.zig");

const Folder = save_target.Folder;
const SaveTarget = save_target.SaveTarget;
const SavePolicy = file_policy.SavePolicy;
const FileSession = file_session_mod.FileSession;
const SaveFlow = save_mod.SaveFlow;
const Step = step_mod.Step;

const open_line = "530070000600195000098000060800060003400803001700020006060000280000419005000080079";
const DEFAULT_NAME = "sudoku.sud";
const OTHER_NAME = "mine.sud";
const BOOL = [_]bool{ true, false };

/// A file of each kind the player can see, named `name`, with the bound kind beside it.
const Case = struct {
    folder: Folder,
    bound: ?Folder,
    /// Does Save onto an existing file ask while detached and always_replace is on?
    asks_when_replace_on: bool,
};

/// Visible kind decides: default (real or bound) replaces silently when always_replace is on;
/// data_dir and other always ask.
const CASES = [_]Case{
    .{ .folder = .default, .bound = null, .asks_when_replace_on = false },
    .{ .folder = .data_dir, .bound = null, .asks_when_replace_on = true },
    .{ .folder = .other, .bound = null, .asks_when_replace_on = true },
    .{ .folder = .data_dir, .bound = .default, .asks_when_replace_on = false },
    .{ .folder = .data_dir, .bound = .other, .asks_when_replace_on = true },
    .{ .folder = .default, .bound = .other, .asks_when_replace_on = true },
};

fn policyOf(always_replace: bool) SavePolicy {
    return .{ .auto_save = false, .always_replace = always_replace };
}

/// A write onto a file that already exists: the step the flow answers with.
fn existsAnswer(flow: *SaveFlow) Step {
    _ = flow.next(.start);
    return flow.next(.{ .wrote = .exists });
}

test "Save onto an existing file while detached: only the default file with always_replace on skips the question" {
    for (CASES) |c| for (BOOL) |replace_on| {
        var session = FileSession{};
        const target = SaveTarget.init(c.folder, DEFAULT_NAME, c.bound);
        var flow = SaveFlow.init(&session, .save, target, policyOf(replace_on));
        const answer = existsAnswer(&flow);
        const asks = !replace_on or c.asks_when_replace_on;
        if (asks) {
            try std.testing.expectEqualStrings("Replace file?", answer.prompt_message.title);
        } else {
            try std.testing.expect(answer.save.replace);
        }
    };
}

test "Save onto an existing file under another name always asks" {
    for (CASES) |c| for (BOOL) |replace_on| {
        var session = FileSession{};
        const target = SaveTarget.init(c.folder, OTHER_NAME, c.bound);
        var flow = SaveFlow.init(&session, .save, target, policyOf(replace_on));
        try std.testing.expectEqualStrings("Replace file?", existsAnswer(&flow).prompt_message.title);
    };
}

test "Save onto an existing file while continuing replaces without asking, for every kind" {
    for (CASES) |c| for (BOOL) |replace_on| {
        var session = FileSession{ .write_context = .continuation };
        const target = SaveTarget.init(c.folder, DEFAULT_NAME, c.bound);
        var flow = SaveFlow.init(&session, .save, target, policyOf(replace_on));
        try std.testing.expect(existsAnswer(&flow).save.replace);
    };
}

test "Save As onto an existing file always asks, for every kind and setting" {
    for (CASES) |c| for (BOOL) |replace_on| for ([_]file_policy.WriteContext{ .continuation, .detached }) |context| {
        var session = FileSession{ .write_context = context };
        const target = SaveTarget.init(c.folder, DEFAULT_NAME, c.bound);
        var flow = SaveFlow.init(&session, .save_as, target, policyOf(replace_on));
        try std.testing.expectEqualStrings("Replace file?", existsAnswer(&flow).prompt_message.title);
    };
}

test "Open keeps the reported kinds, and a Save then continues the file without asking" {
    for (CASES) |c| for (BOOL) |replace_on| {
        var cfg = config.Config.default();
        cfg.auto_save = false;
        cfg.always_replace = replace_on;
        var engine = try game_engine.GameEngine.init(open_line, cfg);
        defer engine.deinit();
        const saved = try engine.toSaveFormat(std.testing.allocator);
        defer std.testing.allocator.free(saved);
        var session = FileSession{};

        var open = command_mod.CommandFlow.init(&engine, &session, &cfg, .{ .open = .{ .path = null } });
        _ = open.next(.start);
        const reported = SaveTarget.init(c.folder, DEFAULT_NAME, c.bound);
        const picked: step_mod.Read = .{ .file = .{ .bytes = saved, .target = reported } };
        _ = open.next(.{ .read = picked });

        const current = session.currentFile().?;
        try std.testing.expectEqual(c.folder, current.folder);
        try std.testing.expectEqual(c.bound, current.bound_folder);
        try std.testing.expectEqual(file_policy.WriteContext.continuation, session.write_context);
        var save = SaveFlow.forCommand(&session, .save, null, policyOf(replace_on));
        try std.testing.expect(existsAnswer(&save).save.replace);
    };
}

test "Restore keeps the remembered kinds, and a Save then continues the file without asking" {
    for (CASES) |c| for (BOOL) |replace_on| {
        var cfg = config.Config.default();
        cfg.auto_save = false;
        cfg.always_replace = replace_on;
        var engine = try game_engine.GameEngine.init(open_line, cfg);
        defer engine.deinit();
        const saved = try engine.toSaveFormat(std.testing.allocator);
        defer std.testing.allocator.free(saved);
        var session = FileSession{};

        const remembered = startup.CurrentFile{
            .path = "remembered",
            .current = SaveTarget.init(c.folder, DEFAULT_NAME, c.bound),
        };
        var flow = startup.StartupFlow.init(&engine, &session, &cfg, remembered);
        try std.testing.expectEqualStrings("remembered", flow.next(.start).restore);
        _ = flow.next(.{ .read = .{ .file = .{ .bytes = saved } } });

        const current = session.currentFile().?;
        try std.testing.expectEqual(c.folder, current.folder);
        try std.testing.expectEqual(c.bound, current.bound_folder);
        var save = SaveFlow.forCommand(&session, .save, null, policyOf(replace_on));
        try std.testing.expect(existsAnswer(&save).save.replace);
    };
}
