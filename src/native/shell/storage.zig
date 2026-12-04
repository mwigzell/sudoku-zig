// Native storage: carries out the file and settings steps core flows ask for,
// through the file transport and the settings store.
const std = @import("std");
const game_engine = @import("../../core/engine/game_engine.zig");
const config = @import("../../core/config.zig");
const config_store = @import("../../core/config_store.zig");
const flow_mod = @import("../../core/flow/mod.zig");
const save_target = @import("../../core/save_target.zig");
const SaveTarget = save_target.SaveTarget;
const file_transport = @import("file_transport.zig");
const path_mod = @import("../../core/path.zig");
const save_defaults = @import("../../core/save_defaults.zig");
const logger = @import("../../core/logger.zig");
const forget_mod = @import("../../core/flow/forget.zig");

const GameWrite = flow_mod.step.GameWrite;

const log = logger.Logger(.storage);

const OPEN_NO_FILE_MSG: []const u8 = "open: no file specified";
const IMPORT_NO_FILE_MSG: []const u8 = "import: no file specified";
const SYSTEM_ERROR_MSG: []const u8 = "system error";
const RESOLVE_STAGE: []const u8 = "resolve";
const READ_STAGE: []const u8 = "readAll";

/// Where config.json and the current-file pointer live, and the folder for the default save file.
pub const ConfigPersist = struct {
    io: std.Io,
    data_dir: []const u8,
    /// User-visible folder for the default autosave file when there is no current file.
    visible_save_dir: []const u8,
};

/// What a settings-store pointer write did. A refusal is a cause the player can repair; a failure
/// is any other store error, and the name is all that can be said about it.
pub const PointerWrite = union(enum) {
    /// The pointer is stored as asked.
    ok,
    /// The store refused the pointer write, for a cause core words.
    refused: forget_mod.Refusal,
    /// The store failed for a reason that is not a settings refusal, carrying its error name.
    failed: []const u8,
};

/// What a store error means to a pointer write: a refusal core words, or a failure carrying the
/// error's name. Pure — the one line for a failure is the caller's, so nothing is logged twice.
fn pointerWriteFor(err: config_store.Error) PointerWrite {
    return if (forget_mod.refusalFor(err)) |reason| .{ .refused = reason } else .{ .failed = @errorName(err) };
}

/// A file read through the transport; free both buffers with the transport.
pub const ReadResult = struct {
    /// The path the transport resolved the name to.
    resolved: []u8,
    bytes: []u8,
};

pub const Storage = struct {
    transport: file_transport.FileTransport,
    /// Null when the run has nowhere to keep settings; settings and pointer writes are then skipped.
    config_persist: ?ConfigPersist = null,
    /// Allocator the settings store's own buffers come from: the process allocator unless a caller
    /// supplies its own.
    gpa: std.mem.Allocator = std.heap.page_allocator,

    /// The target the last run saved (pointer and both kinds), its locator owned by `gpa`; null
    /// when there is none.
    pub fn loadSaveTarget(self: *const @This(), gpa: std.mem.Allocator) ?SaveTarget {
        const sp = self.config_persist orelse return null;
        return config_store.loadSaveTarget(gpa, sp.io, sp.data_dir) catch |err| {
            log.warn("current file setting unreadable: {s}", .{@errorName(err)});
            return null;
        };
    }

    /// Carry out the write half of a `persist_config` step.
    pub fn persistConfig(self: *const @This(), cfg: config.Config) flow_mod.step.Outcome {
        const sp = self.config_persist orelse return .ok;
        config_store.save(self.gpa, sp.io, sp.data_dir, cfg) catch |err| return .{ .failed = @errorName(err) };
        return .ok;
    }

    /// Whether `path` is there; a file this user may not read still counts as there.
    pub fn exists(self: *const @This(), path: []const u8) bool {
        const resolved = self.transport.resolve(self.transport.context, path) catch |err| {
            log.warn("could not resolve {s}: {s}", .{ path, @errorName(err) });
            return false;
        };
        defer self.transport.free(self.transport.context, resolved);
        const bytes = self.transport.readAll(self.transport.context, resolved) catch |err| switch (err) {
            file_transport.TransportError.FileNotFound => {
                log.info("expected: {s} is not there yet ({s})", .{ resolved, @errorName(err) });
                return false;
            },
            file_transport.TransportError.AccessDenied => {
                log.info("expected: {s} is there but not readable by this user ({s})", .{ resolved, @errorName(err) });
                return true;
            },
            else => {
                log.warn("could not check {s}: {s}", .{ resolved, @errorName(err) });
                return false;
            },
        };
        self.transport.free(self.transport.context, bytes);
        return true;
    }

    /// Carry out a `resolve_default_target` step: `<visible_save_dir>/sudoku.sud` (kind `default`),
    /// or the bare default name without config persistence (kind `other`). Only the default folder
    /// is created on demand; a missing current-file folder must still fail the write.
    pub fn resolveDefaultTarget(self: *const @This(), scratch: []u8) SaveTarget {
        const bare_default = copyInto(scratch, save_defaults.DEFAULT_SAVE_FILE);
        const sp = self.config_persist orelse return self.classify(bare_default);
        std.Io.Dir.cwd().createDirPath(sp.io, sp.visible_save_dir) catch |err| {
            log.warn("could not create save folder {s}: {s}", .{ sp.visible_save_dir, @errorName(err) });
        };
        const path = path_mod.resolveSavePath(std.heap.page_allocator, sp.visible_save_dir, save_defaults.DEFAULT_SAVE_FILE) catch |err| {
            log.err("default save path failed, using the bare name: {s}", .{@errorName(err)});
            return self.classify(bare_default);
        };
        defer std.heap.page_allocator.free(path);
        const resolved = copyInto(scratch, path);
        return self.classify(resolved);
    }

    /// Remember `target` (pointer and both kinds) as the file the next launch restores. A refusal says which
    /// settings repair applies, so the caller shows core's words; any other store error carries its
    /// name, because no repair sentence is true of it.
    pub fn persistCurrentFile(self: *const @This(), target: SaveTarget) PointerWrite {
        const sp = self.config_persist orelse return .ok;
        config_store.setSaveTarget(self.gpa, sp.io, sp.data_dir, target) catch |err|
            return pointerWriteFor(err);
        return .ok;
    }

    /// Carry out a `save`, `save_as` or `autosave` step: the terminal has no picker, so all three
    /// write the named file. Without `replace` a file already there is left alone and answers `exists`.
    /// The written file becomes the current file; a pointer write the store refuses answers
    /// `written_not_current`, since the bytes are on disk either way, and one that failed for another
    /// reason answers `failed` with the store's error name.
    pub fn saveGame(self: *const @This(), engine: *game_engine.GameEngine, target: GameWrite, scratch: []u8) flow_mod.Wrote {
        if (!target.replace and self.exists(target.target.locator)) return .exists;
        const save_buf = engine.toSaveFormat(std.heap.page_allocator) catch |err| return .{ .failed = @errorName(err) };
        defer std.heap.page_allocator.free(save_buf);
        const wrote = self.writeNamed(target.target.locator, save_buf, scratch);
        if (wrote != .ok) return wrote;
        return switch (self.persistCurrentFile(wrote.ok)) {
            .ok => wrote,
            .refused => |reason| .{ .written_not_current = reason },
            .failed => |reason| .{ .failed = reason },
        };
    }

    /// Carry out an `export_puzzle` step; the current file is unchanged.
    pub fn exportPuzzle(self: *const @This(), engine: *game_engine.GameEngine, name: []const u8, scratch: []u8) flow_mod.Wrote {
        const line = engine.toPuzzle();
        return self.writeNamed(name, &line, scratch);
    }

    /// Carry out a `restore` step; on success the bytes are owned by the caller (free with the transport).
    pub fn restore(self: *const @This(), path: []const u8, scratch: []u8) flow_mod.step.Read {
        switch (self.readNamed(path, scratch)) {
            .ok => |read| {
                self.transport.free(self.transport.context, read.resolved);
                return .{ .file = .{ .bytes = read.bytes } };
            },
            .failed => |text| return .{ .failed = text },
        }
    }

    /// Carry out an `open` step: the terminal has no picker, so read the path typed with the command.
    /// On success `read` owns the bytes and resolved path until the flow takes the next step.
    pub fn open(self: *const @This(), path: ?[]const u8, scratch: []u8, read: *?ReadResult) flow_mod.step.Read {
        return self.readTyped(path orelse return .{ .failed = OPEN_NO_FILE_MSG }, scratch, read);
    }

    /// Carry out an `import_puzzle` step: read the path typed with the command, as for `open`.
    pub fn importPuzzle(self: *const @This(), path: ?[]const u8, scratch: []u8, read: *?ReadResult) flow_mod.step.Read {
        return self.readTyped(path orelse return .{ .failed = IMPORT_NO_FILE_MSG }, scratch, read);
    }

    fn readTyped(self: *const @This(), path: []const u8, scratch: []u8, read: *?ReadResult) flow_mod.step.Read {
        switch (self.readNamed(path, scratch)) {
            .ok => |got| {
                read.* = got;
                return .{ .file = .{ .bytes = got.bytes, .target = self.classify(got.resolved) } };
            },
            .failed => |text| return .{ .failed = text },
        }
    }

    /// Resolve `name` and write `bytes` there; answers the resolved path.
    fn writeNamed(self: *const @This(), name: []const u8, bytes: []const u8, scratch: []u8) flow_mod.Wrote {
        const resolved = self.transport.resolve(self.transport.context, name) catch |err|
            return .{ .failed = failedAt(scratch, RESOLVE_STAGE, err) };
        defer self.transport.free(self.transport.context, resolved);
        self.transport.write(self.transport.context, resolved, bytes) catch |err| return .{ .failed = @errorName(err) };
        const written = copyInto(scratch, resolved);
        return .{ .ok = self.classify(written) };
    }

    /// The target for a resolved path: `default` when its directory is the visible save folder
    /// (compared as strings, trailing `/` ignored, links not followed), else `other`. Native has
    /// no bound file, and without a visible save folder (tests) every path is `other`.
    fn classify(self: *const @This(), path: []const u8) SaveTarget {
        const sp = self.config_persist orelse return SaveTarget.other(path);
        const dir = std.fs.path.dirname(path) orelse return SaveTarget.other(path);
        const visible = std.mem.trimEnd(u8, sp.visible_save_dir, "/");
        const folder: save_target.Folder = if (std.mem.eql(u8, dir, visible)) .default else .other;
        return SaveTarget.init(folder, path, null);
    }

    /// Carry out a `forget_current_file` step: core orders the two writes (clear the pointer, then
    /// delete), so a refused clear leaves the save on disk and the shell reports the reason.
    pub fn forgetCurrentFile(self: *const @This(), forget: flow_mod.step.ForgetCurrentFile) flow_mod.step.Forgot {
        const settings: ?forget_mod.Settings = if (self.config_persist) |sp|
            .{ .gpa = self.gpa, .io = sp.io, .data_dir = sp.data_dir }
        else
            null;
        var delete = CurrentFileDelete{ .storage = self };
        return switch (forget_mod.forget(settings, forget.path, forget.delete, delete.deleter())) {
            .forgotten => .forgotten,
            .refused => |reason| .{ .refused = reason },
            .failed => |reason| .{ .failed = reason },
        };
    }

    const NamedRead = union(enum) {
        ok: ReadResult,
        /// Text naming the stage that failed, in `scratch`.
        failed: []const u8,
    };

    /// Resolve and read `path`; on success the caller owns both buffers (free with the transport).
    fn readNamed(self: *const @This(), path: []const u8, scratch: []u8) NamedRead {
        const resolved = self.transport.resolve(self.transport.context, path) catch |err|
            return .{ .failed = failedAt(scratch, RESOLVE_STAGE, err) };
        const bytes = self.transport.readAll(self.transport.context, resolved) catch |err| {
            self.transport.free(self.transport.context, resolved);
            return .{ .failed = failedAt(scratch, READ_STAGE, err) };
        };
        return .{ .ok = .{ .resolved = resolved, .bytes = bytes } };
    }
};

/// The terminal's delete for core's forget: resolve the name against this arm's store, then remove
/// the file; a file already gone is what the forget asked for.
const CurrentFileDelete = struct {
    storage: *const Storage,

    fn deleter(self: *@This()) forget_mod.Deleter {
        return forget_mod.Deleter.make(self, remove);
    }

    fn remove(context: *anyopaque, path: []const u8) anyerror!void {
        const self: *@This() = @ptrCast(@alignCast(context));
        const store = self.storage;
        // The delete goes through the transport, so a run with no settings location still removes
        // the file: the pointer it could not clear never existed, and the step asked for the file.
        const resolved = try store.transport.resolve(store.transport.context, path);
        defer store.transport.free(store.transport.context, resolved);
        try store.transport.delete(store.transport.context, resolved);
    }
};

/// `<stage>: <error>` in `scratch`, naming the transport call that failed.
fn failedAt(scratch: []u8, stage: []const u8, err: anyerror) []const u8 {
    return std.fmt.bufPrint(scratch, "{s}: {s}", .{ stage, @errorName(err) }) catch SYSTEM_ERROR_MSG;
}

fn copyInto(scratch: []u8, text: []const u8) []const u8 {
    const len = @min(text.len, scratch.len);
    std.mem.copyForwards(u8, scratch[0..len], text[0..len]);
    return scratch[0..len];
}

const puzzle_gen = @import("../../core/puzzle_gen/mod.zig");
/// A temp folder with an absolute path, and a `Storage` whose settings live in it.
const TestRoot = struct {
    tmp: std.testing.TmpDir,
    /// Absolute path of the temp folder.
    dir: []u8,

    fn init() !@This() {
        const io = std.testing.io;
        var tmp = std.testing.tmpDir(.{});
        errdefer tmp.cleanup();
        const rel = try std.fmt.allocPrint(std.testing.allocator, ".zig-cache/tmp/{s}", .{tmp.sub_path});
        defer std.testing.allocator.free(rel);
        const abs_z = try std.Io.Dir.cwd().realPathFileAlloc(io, rel, std.testing.allocator);
        defer std.testing.allocator.free(abs_z);
        const dir = try std.testing.allocator.dupe(u8, abs_z);
        return .{ .tmp = tmp, .dir = dir };
    }

    fn deinit(self: *@This()) void {
        std.testing.allocator.free(self.dir);
        self.tmp.cleanup();
        file_transport.NativeTransport.deinitSession();
    }

    /// Absolute path of `name` inside the temp folder, owned by the testing allocator.
    fn path(self: *const @This(), name: []const u8) ![]u8 {
        return std.fmt.allocPrint(std.testing.allocator, "{s}/{s}", .{ self.dir, name });
    }

    /// Storage on the native transport; settings and the visible save folder use `visible`.
    fn storage(self: *const @This(), visible: []const u8) Storage {
        return .{
            .transport = file_transport.NativeTransport.make(std.testing.io),
            .config_persist = .{ .io = std.testing.io, .data_dir = self.dir, .visible_save_dir = visible },
        };
    }

    fn currentFile(self: *const @This()) !?[]u8 {
        return config_store.loadCurrentFile(std.testing.allocator, std.testing.io, self.dir);
    }
};

test "exists: a written file is there and a missing one is not" {
    var root = try TestRoot.init();
    defer root.deinit();
    const store = root.storage(root.dir);
    const there = try root.path("there.sud");
    defer std.testing.allocator.free(there);
    try store.transport.write(store.transport.context, there, "x");
    const missing = try root.path("missing.sud");
    defer std.testing.allocator.free(missing);

    try std.testing.expect(store.exists(there));
    try std.testing.expect(!store.exists(missing));
}

test "resolveDefaultTarget: the default file in the visible folder, creating the folder; the bare name without config persistence" {
    var root = try TestRoot.init();
    defer root.deinit();
    const visible = try root.path("Documents/Sudoku");
    defer std.testing.allocator.free(visible);
    var scratch: [flow_mod.file_session.MAX_NAME_LEN]u8 = undefined;

    const target = root.storage(visible).resolveDefaultTarget(&scratch);
    const expected = try std.fmt.allocPrint(std.testing.allocator, "{s}/{s}", .{ visible, save_defaults.DEFAULT_SAVE_FILE });
    defer std.testing.allocator.free(expected);
    try std.testing.expectEqualStrings(expected, target.locator);
    try std.testing.expectEqual(save_target.Folder.default, target.folder);
    _ = try std.Io.Dir.cwd().statFile(std.testing.io, visible, .{});

    const bare: Storage = .{ .transport = file_transport.NativeTransport.make(std.testing.io) };
    const bare_target = bare.resolveDefaultTarget(&scratch);
    try std.testing.expectEqualStrings(save_defaults.DEFAULT_SAVE_FILE, bare_target.locator);
    try std.testing.expectEqual(save_target.Folder.other, bare_target.folder);
}

test "saveGame makes the target the current file; exportPuzzle leaves it alone" {
    var root = try TestRoot.init();
    defer root.deinit();
    const store = root.storage(root.dir);
    var engine = try game_engine.GameEngine.init(puzzle_gen.PuzzleGen.default(), config.Config.default());
    defer engine.deinit();
    var scratch: [flow_mod.file_session.MAX_NAME_LEN]u8 = undefined;

    const game = try root.path("game.sud");
    defer std.testing.allocator.free(game);
    const wrote = store.saveGame(&engine, GameWrite.named(game, false), &scratch);
    try std.testing.expectEqualStrings(game, wrote.ok.locator);
    const current = (try root.currentFile()) orelse return error.TestFailed;
    defer std.testing.allocator.free(current);
    try std.testing.expectEqualStrings(game, current);
    const saved = try store.transport.readAll(store.transport.context, game);
    defer store.transport.free(store.transport.context, saved);
    var reloaded = try game_engine.GameEngine.init(puzzle_gen.PuzzleGen.default(), config.Config.default());
    defer reloaded.deinit();
    try reloaded.fromSaveFormat(saved);
    try std.testing.expectEqualSlices(u8, &engine.toPuzzle(), &reloaded.toPuzzle());
    try std.testing.expectEqualDeep(engine.state.status.optional(), reloaded.state.status.optional());

    const line = try root.path("puzzle.txt");
    defer std.testing.allocator.free(line);
    _ = store.persistCurrentFile(SaveTarget.other(game));
    try std.testing.expectEqualStrings(line, store.exportPuzzle(&engine, line, &scratch).ok.locator);
    const bytes = try store.transport.readAll(store.transport.context, line);
    defer store.transport.free(store.transport.context, bytes);
    try std.testing.expectEqualSlices(u8, &engine.toPuzzle(), bytes);
    const after = (try root.currentFile()) orelse return error.TestFailed;
    defer std.testing.allocator.free(after);
    try std.testing.expectEqualStrings(game, after);
}

test "a written file is reported default in the visible save folder and other anywhere else" {
    var root = try TestRoot.init();
    defer root.deinit();
    const visible = try root.path("Documents/Sudoku");
    defer std.testing.allocator.free(visible);
    const store = root.storage(visible);
    var engine = try game_engine.GameEngine.init(puzzle_gen.PuzzleGen.default(), config.Config.default());
    defer engine.deinit();
    var scratch: [flow_mod.file_session.MAX_NAME_LEN]u8 = undefined;
    try std.Io.Dir.cwd().createDirPath(std.testing.io, visible);

    const in_visible = try root.path("Documents/Sudoku/game.sud");
    defer std.testing.allocator.free(in_visible);
    const default_wrote = store.saveGame(&engine, GameWrite.named(in_visible, false), &scratch);
    try std.testing.expectEqual(save_target.Folder.default, default_wrote.ok.folder);
    try std.testing.expectEqual(@as(?save_target.Folder, null), default_wrote.ok.bound_folder);

    const elsewhere = try root.path("game.sud");
    defer std.testing.allocator.free(elsewhere);
    const other_wrote = store.saveGame(&engine, GameWrite.named(elsewhere, false), &scratch);
    try std.testing.expectEqual(save_target.Folder.other, other_wrote.ok.folder);
}

test "a file read from the visible save folder is reported default, one elsewhere other" {
    var root = try TestRoot.init();
    defer root.deinit();
    const visible = try root.path("Documents/Sudoku");
    defer std.testing.allocator.free(visible);
    const store = root.storage(visible);
    var scratch: [flow_mod.file_session.MAX_NAME_LEN]u8 = undefined;
    var read: ?ReadResult = null;
    defer if (read) |r| {
        store.transport.free(store.transport.context, r.resolved);
        store.transport.free(store.transport.context, r.bytes);
    };
    try std.Io.Dir.cwd().createDirPath(std.testing.io, visible);

    const in_visible = try root.path("Documents/Sudoku/game.sud");
    defer std.testing.allocator.free(in_visible);
    try store.transport.write(store.transport.context, in_visible, "x");
    const default_read = store.open(in_visible, &scratch, &read).file;
    try std.testing.expectEqual(save_target.Folder.default, default_read.target.?.folder);

    store.transport.free(store.transport.context, read.?.resolved);
    store.transport.free(store.transport.context, read.?.bytes);
    read = null;
    const elsewhere = try root.path("puzzle.sud");
    defer std.testing.allocator.free(elsewhere);
    try store.transport.write(store.transport.context, elsewhere, "x");
    const other_read = store.importPuzzle(elsewhere, &scratch, &read).file;
    try std.testing.expectEqual(save_target.Folder.other, other_read.target.?.folder);
}

test "saveGame stores the file's kind beside the pointer, so the next launch finds both" {
    var root = try TestRoot.init();
    defer root.deinit();
    const visible = try root.path("Documents/Sudoku");
    defer std.testing.allocator.free(visible);
    const store = root.storage(visible);
    var engine = try game_engine.GameEngine.init(puzzle_gen.PuzzleGen.default(), config.Config.default());
    defer engine.deinit();
    var scratch: [flow_mod.file_session.MAX_NAME_LEN]u8 = undefined;
    try std.Io.Dir.cwd().createDirPath(std.testing.io, visible);

    const game = try root.path("Documents/Sudoku/game.sud");
    defer std.testing.allocator.free(game);
    _ = store.saveGame(&engine, GameWrite.named(game, false), &scratch);
    const stored = (try config_store.loadSaveTarget(std.testing.allocator, std.testing.io, root.dir)) orelse
        return error.TestFailed;
    defer std.testing.allocator.free(stored.locator);
    try std.testing.expectEqualStrings(game, stored.locator);
    try std.testing.expectEqual(save_target.Folder.default, stored.folder);
}

test "saveGame: a file already there answers exists unless replacing is allowed" {
    var root = try TestRoot.init();
    defer root.deinit();
    const store = root.storage(root.dir);
    var engine = try game_engine.GameEngine.init(puzzle_gen.PuzzleGen.default(), config.Config.default());
    defer engine.deinit();
    var scratch: [flow_mod.file_session.MAX_NAME_LEN]u8 = undefined;
    const game = try root.path("game.sud");
    defer std.testing.allocator.free(game);
    try store.transport.write(store.transport.context, game, "old");

    const first = store.saveGame(&engine, GameWrite.named(game, false), &scratch);
    try std.testing.expect(first == .exists);
    const kept = try store.transport.readAll(store.transport.context, game);
    defer store.transport.free(store.transport.context, kept);
    try std.testing.expectEqualStrings("old", kept);
    const second = store.saveGame(&engine, GameWrite.named(game, true), &scratch);
    try std.testing.expectEqualStrings(game, second.ok.locator);
}

test "saveGame: a refused pointer write reports its cause and leaves the game file written" {
    var root = try TestRoot.init();
    defer root.deinit();
    // A config.json taken by a directory: no read of it succeeds, for root or an ordinary user.
    const settings_dir = try root.path("settings");
    defer std.testing.allocator.free(settings_dir);
    try std.Io.Dir.cwd().createDirPath(std.testing.io, settings_dir);
    const config_as_dir = try std.fmt.allocPrint(std.testing.allocator, "{s}/{s}", .{ settings_dir, config_store.file_name });
    defer std.testing.allocator.free(config_as_dir);
    try std.Io.Dir.cwd().createDirPath(std.testing.io, config_as_dir);
    const store: Storage = .{
        .transport = file_transport.NativeTransport.make(std.testing.io),
        .config_persist = .{ .io = std.testing.io, .data_dir = settings_dir, .visible_save_dir = root.dir },
    };
    var engine = try game_engine.GameEngine.init(puzzle_gen.PuzzleGen.default(), config.Config.default());
    defer engine.deinit();
    var scratch: [flow_mod.file_session.MAX_NAME_LEN]u8 = undefined;
    const game = try root.path("game.sud");
    defer std.testing.allocator.free(game);

    const wrote = store.saveGame(&engine, GameWrite.named(game, false), &scratch);
    switch (wrote) {
        .written_not_current => |reason| try std.testing.expectEqual(forget_mod.Refusal.settings_unreadable, reason),
        else => return error.TestFailed,
    }
    // The pointer write was refused after the bytes landed, so the save is there and reloads.
    const saved = try store.transport.readAll(store.transport.context, game);
    defer store.transport.free(store.transport.context, saved);
    var reloaded = try game_engine.GameEngine.init(puzzle_gen.PuzzleGen.default(), config.Config.default());
    defer reloaded.deinit();
    try reloaded.fromSaveFormat(saved);
    try std.testing.expectEqualSlices(u8, &engine.toPuzzle(), &reloaded.toPuzzle());
}

test "a failed write reports why and keeps the current file" {
    var root = try TestRoot.init();
    defer root.deinit();
    const store = root.storage(root.dir);
    var engine = try game_engine.GameEngine.init(puzzle_gen.PuzzleGen.default(), config.Config.default());
    defer engine.deinit();
    var scratch: [flow_mod.file_session.MAX_NAME_LEN]u8 = undefined;
    const kept = try root.path("kept.sud");
    defer std.testing.allocator.free(kept);
    _ = store.persistCurrentFile(SaveTarget.other(kept));
    const unwritable = try root.path("no-such-folder/game.sud");
    defer std.testing.allocator.free(unwritable);

    const wrote = store.saveGame(&engine, GameWrite.named(unwritable, true), &scratch);
    try std.testing.expect(wrote == .failed);
    try std.testing.expect(store.exportPuzzle(&engine, unwritable, &scratch) == .failed);
    const current = (try root.currentFile()) orelse return error.TestFailed;
    defer std.testing.allocator.free(current);
    try std.testing.expectEqualStrings(kept, current);
}

test "forgetCurrentFile: deletes the file only when asked, and forgets it either way" {
    var root = try TestRoot.init();
    defer root.deinit();
    const store = root.storage(root.dir);
    const file = try root.path("restore.sud");
    defer std.testing.allocator.free(file);

    for ([_]bool{ false, true }) |delete| {
        try store.transport.write(store.transport.context, file, "x");
        _ = store.persistCurrentFile(SaveTarget.other(file));
        try std.testing.expect(store.forgetCurrentFile(.{ .path = file, .delete = delete }) == .forgotten);
        try std.testing.expectEqual(!delete, store.exists(file));
        try std.testing.expect((try root.currentFile()) == null);
    }
}

test "forgetCurrentFile: without a settings location the delete still happens when asked" {
    var root = try TestRoot.init();
    defer root.deinit();
    const store: Storage = .{ .transport = file_transport.NativeTransport.make(std.testing.io) };
    const file = try root.path("restore.sud");
    defer std.testing.allocator.free(file);

    for ([_]bool{ false, true }) |delete| {
        try store.transport.write(store.transport.context, file, "x");
        try std.testing.expect(store.forgetCurrentFile(.{ .path = file, .delete = delete }) == .forgotten);
        try std.testing.expectEqual(!delete, store.exists(file));
    }
}

test "forgetCurrentFile: a refused clear leaves the save on disk and answers the refusal" {
    var root = try TestRoot.init();
    defer root.deinit();
    const settings_dir = try root.path("settings");
    defer std.testing.allocator.free(settings_dir);
    try std.Io.Dir.cwd().createDirPath(std.testing.io, settings_dir);
    // A config.json taken by a directory: no read of it succeeds, for root or an ordinary user.
    const config_as_dir = try std.fmt.allocPrint(std.testing.allocator, "{s}/{s}", .{ settings_dir, config_store.file_name });
    defer std.testing.allocator.free(config_as_dir);
    try std.Io.Dir.cwd().createDirPath(std.testing.io, config_as_dir);

    const store: Storage = .{
        .transport = file_transport.NativeTransport.make(std.testing.io),
        .config_persist = .{ .io = std.testing.io, .data_dir = settings_dir, .visible_save_dir = root.dir },
    };
    const file = try root.path("restore.sud");
    defer std.testing.allocator.free(file);
    try store.transport.write(store.transport.context, file, "x");

    const outcome = store.forgetCurrentFile(.{ .path = file, .delete = true });
    switch (outcome) {
        .refused => |reason| try std.testing.expectEqual(forget_mod.Refusal.settings_unreadable, reason),
        else => return error.TestFailed,
    }
    try std.testing.expect(store.exists(file));
}

test "a store error maps to a refusal only for the two causes core knows" {
    switch (pointerWriteFor(config_store.Error.System)) {
        .refused => |reason| try std.testing.expectEqual(forget_mod.Refusal.settings_unreadable, reason),
        else => return error.TestFailed,
    }
    switch (pointerWriteFor(config_store.Error.WriteFailed)) {
        .refused => |reason| try std.testing.expectEqual(forget_mod.Refusal.settings_unwritable, reason),
        else => return error.TestFailed,
    }
    // Nothing about an unexplained store error is repairable, so it carries its name instead.
    const failed = pointerWriteFor(config_store.Error.OutOfMemory);
    try std.testing.expectEqualStrings("OutOfMemory", failed.failed);
}

test "open and importPuzzle: no typed path fails with the command's message; a missing file names the failing stage" {
    var root = try TestRoot.init();
    defer root.deinit();
    const store = root.storage(root.dir);
    var scratch: [flow_mod.file_session.MAX_NAME_LEN]u8 = undefined;
    var read: ?ReadResult = null;

    try std.testing.expectEqualStrings(OPEN_NO_FILE_MSG, store.open(null, &scratch, &read).failed);
    try std.testing.expectEqualStrings(IMPORT_NO_FILE_MSG, store.importPuzzle(null, &scratch, &read).failed);
    const missing = try root.path("missing.txt");
    defer std.testing.allocator.free(missing);
    try std.testing.expectEqualStrings("readAll: FileNotFound", store.importPuzzle(missing, &scratch, &read).failed);
    try std.testing.expect(read == null);
}

test "importPuzzle and restore: a typed path's bytes come back, with the resolved name" {
    var root = try TestRoot.init();
    defer root.deinit();
    const store = root.storage(root.dir);
    var scratch: [flow_mod.file_session.MAX_NAME_LEN]u8 = undefined;
    const file = try root.path("puzzle.txt");
    defer std.testing.allocator.free(file);
    const payload = "one-line payload";
    try store.transport.write(store.transport.context, file, payload);

    var read: ?ReadResult = null;
    const picked = store.importPuzzle(file, &scratch, &read).file;
    defer if (read) |r| {
        store.transport.free(store.transport.context, r.resolved);
        store.transport.free(store.transport.context, r.bytes);
    };
    try std.testing.expectEqualSlices(u8, payload, picked.bytes);
    try std.testing.expectEqualStrings(file, picked.target.?.locator);

    const bytes = store.restore(file, &scratch).file.bytes;
    defer store.transport.free(store.transport.context, @constCast(bytes));
    try std.testing.expectEqualSlices(u8, payload, bytes);
}

test "persistConfig: writes config.json; without config persistence there is nothing to write" {
    var root = try TestRoot.init();
    defer root.deinit();
    var cfg = config.Config.default();
    cfg.difficulty = .hard;

    try std.testing.expect(root.storage(root.dir).persistConfig(cfg) == .ok);
    const saved = try config_store.loadOrDefault(std.testing.allocator, std.testing.io, root.dir);
    try std.testing.expectEqual(config.Difficulty.hard, saved.difficulty);

    const bare: Storage = .{ .transport = file_transport.NativeTransport.make(std.testing.io) };
    try std.testing.expect(bare.persistConfig(cfg) == .ok);
}
