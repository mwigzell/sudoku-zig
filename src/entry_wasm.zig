// Wasm deploy entry — structured JSON exports for the browser shell.
// Boundary failures propagate to JS only via out_buf JSON, never stderr.
const builtin = @import("builtin");
const std = @import("std");
const board = @import("core/board/board.zig");
const game_engine = @import("core/engine/game_engine.zig");
const snapshot_mod = @import("core/snapshot.zig");
const puzzle_gen = @import("core/puzzle_gen/mod.zig");
const logger = @import("core/logger.zig");
const boundary = @import("wasm/boundary.zig");
const wasm_clock = @import("wasm/clock.zig");
const cancel_flag = @import("wasm/cancel_flag.zig");
const cancel = @import("core/cancel.zig");
const CancelPoll = cancel.CancelPoll;
const config_store = @import("core/config_store.zig");
const config = @import("core/config.zig");
const startup_config = @import("core/startup/config.zig");
const flow = @import("core/flow/mod.zig");
const SaveHandle = @import("core/save_handle.zig").SaveHandle;

const log = logger.Logger(.wasm);
const FrontEnd = @import("core/front_end.zig").FrontEnd;

const OutCap = 65536;
var out_buf: [OutCap]u8 = undefined;
var out_len: u32 = 0;

var engine: game_engine.GameEngine = undefined;
var have_engine: bool = false;
var host_debug_build: bool = false;
/// Which front end this page is; the web shell is the default until the Android bridge says otherwise.
var host_front_end: FrontEnd = .web;
var gen_abort_requested: bool = false;

/// The player's Config, held beside the engine; the command flow changes it.
var cfg: config.Config = config.Config.default();
/// Web write context and current file; resets on page reload.
var file_session: flow.FileSession = .{};
/// The one flow in progress; the JS step runner never overlaps flows.
var active_flow: flow.Flow = undefined;
var have_flow: bool = false;

fn outBuffer() boundary.OutBuffer {
    return .{ .buf = &out_buf, .len = &out_len };
}

fn returnJson(out: boundary.OutBuffer) u32 {
    return @intFromPtr(out.finishJson().ptr);
}

fn writeErrorBestEffort(out: boundary.OutBuffer, msg: []const u8) void {
    boundary.writeErrorJson(out, msg) catch |err| {
        log.err("error reply did not fit ({s}): {s}", .{ @errorName(err), msg });
        boundary.writeSystemErrorJson(out);
    };
}

fn exportError(out: boundary.OutBuffer, msg: []const u8) u32 {
    writeErrorBestEffort(out, msg);
    return returnJson(out);
}

/// An error reply naming what failed and the Zig error behind it.
fn exportFailure(out: boundary.OutBuffer, comptime what: []const u8, err: anyerror) u32 {
    var buf: [128]u8 = undefined;
    return exportError(out, logger.fitLine(&buf, "{s}: {s}", .{ what, @errorName(err) }));
}

fn exportWriteFailed(out: boundary.OutBuffer, err: anyerror) u32 {
    return exportFailure(out, "response write failed", err);
}

fn engineOrError(out: boundary.OutBuffer) ?*game_engine.GameEngine {
    if (!have_engine) {
        writeErrorBestEffort(out, "not initialized");
        return null;
    }
    return &engine;
}

const empty_puzzle_line: [81]u8 = blk: {
    var line: [81]u8 = undefined;
    @memset(&line, '0');
    break :blk line;
};

fn deinitEngineIfAny() void {
    if (have_engine) {
        engine.deinit();
        have_engine = false;
    }
}

/// Empty-grid engine from host-resolved startup config (disk + CLI via serve — same contract as native).
/// The payload is the host's Config object in `config.json`'s shape.
export fn bootstrapHostConfig(in_ptr: u32, in_len: u32) callconv(.c) u32 {
    const out = outBuffer();
    const json = @as([*]const u8, @ptrFromInt(in_ptr))[0..in_len];
    var game_cfg = config.Config.default();
    config_store.applyConfigJson(std.heap.page_allocator, &game_cfg, json) catch |err| return exportFailure(out, "invalid host startup config", err);

    startup_config.applyLoggerFromStartup(game_cfg);
    deinitEngineIfAny();

    cfg = game_cfg;
    engine = game_engine.GameEngine.init(empty_puzzle_line[0..], cfg) catch |err| {
        return exportFailure(out, "engine init failed", err);
    };
    engine.clock = wasm_clock.clock;
    have_engine = true;

    boundary.writeOkMsgJson(out, "engine ready") catch |err| return exportWriteFailed(out, err);
    return returnJson(out);
}

/// Worker / sync gen: request cooperative abort (polled during puzzle_gen progress).
export fn requestGenAbort() callconv(.c) void {
    gen_abort_requested = true;
}

/// The generation's cancel poll: the page's direct request, or the player's Cancel on the host's flag.
fn wasmPlayAbortCheck(_: ?*anyopaque) bool {
    return gen_abort_requested or cancel_flag.poll.requested();
}

/// Generate a puzzle line off the main engine (Web Worker entry); the payload is `{difficulty, log_level, seed}`.
export fn generatePuzzle(in_ptr: u32, in_len: u32) callconv(.c) u32 {
    const out = outBuffer();
    const json = @as([*]const u8, @ptrFromInt(in_ptr))[0..in_len];
    const req = boundary.parseGenRequest(json) catch |err| return exportFailure(out, "invalid generate request", err);

    logger.min_level = req.log_level;
    puzzle_gen.PuzzleGen.addEntropy(@as(u64, req.seed));

    gen_abort_requested = false;
    if (builtin.cpu.arch == .wasm32) {
        puzzle_gen.PuzzleGen.setPlayProgress(wasmGenProgress, null);
        cancel.install(CancelPoll.init(wasmPlayAbortCheck, null));
    }
    defer {
        if (builtin.cpu.arch == .wasm32) {
            puzzle_gen.PuzzleGen.setPlayProgress(null, null);
            cancel.install(.{});
        }
    }

    const puzzle_str = puzzle_gen.PuzzleGen.generate(req.difficulty);
    if (cancel.takeCancelled()) {
        return exportError(out, "cancelled");
    }
    boundary.writeOkLineJson(out, puzzle_str) catch |err| return exportWriteFailed(out, err);
    return returnJson(out);
}

/// Start a fresh game at the Config's difficulty.
export fn init() callconv(.c) u32 {
    const out = outBuffer();
    logger.min_level = cfg.log_level;
    deinitEngineIfAny();

    if (builtin.cpu.arch == .wasm32) {
        puzzle_gen.PuzzleGen.setPlayProgress(wasmGenProgress, null);
    }
    defer if (builtin.cpu.arch == .wasm32) puzzle_gen.PuzzleGen.setPlayProgress(null, null);

    const puzzle_str = puzzle_gen.PuzzleGen.generate(cfg.difficulty);
    engine = game_engine.GameEngine.init(puzzle_str, cfg) catch |err| {
        return exportFailure(out, "engine init failed", err);
    };
    engine.clock = wasm_clock.clock;
    engine.beginPlay();
    have_engine = true;
    file_session.noteLoad(.new_game);

    boundary.writeOkMsgJson(out, game_engine.NEW_GAME_STARTED_MSG) catch |err| return exportWriteFailed(out, err);
    return returnJson(out);
}

/// Run one gameplay action described by a JSON payload in wasm memory.
export fn exec(in_ptr: u32, in_len: u32) callconv(.c) u32 {
    const out = outBuffer();
    const eng = engineOrError(out) orelse return returnJson(out);

    const json = @as([*]const u8, @ptrFromInt(in_ptr))[0..in_len];
    const cmd = boundary.parseAction(json) catch |err| {
        return exportFailure(out, "invalid action", err);
    };

    const ev = eng.exec(cmd);
    boundary.writeEventJson(out, ev, eng, cfg) catch |err| return exportWriteFailed(out, err);
    return returnJson(out);
}

/// Serving host's build facts: one wasm ships in every host, so its own build mode says nothing.
/// debug_build: 1 when the host is a Debug build (shown in About; lets debug log lines run).
export fn setHostBuildInfo(debug_build: u32) callconv(.c) void {
    host_debug_build = debug_build != 0;
    logger.host_allows_debug_logs = host_debug_build;
}

/// Whether core emits a log line at `level` (`logger.Severity` rank); the JS shell asks before logging its own lines.
export fn logEnabled(level: u32) callconv(.c) u32 {
    const sev = std.enums.fromInt(logger.Severity, level) orelse return 0;
    return @intFromBool(logger.shouldEmit(sev));
}

/// Product metadata for Help/About as JSON.
export fn getAbout() callconv(.c) u32 {
    const out = outBuffer();
    boundary.writeAboutJson(out, host_debug_build) catch |err| return exportWriteFailed(out, err);
    return returnJson(out);
}

/// Register this page's front end by name ("web" or "android"); an unknown name keeps the current one.
export fn setFrontEnd(in_ptr: u32, in_len: u32) callconv(.c) void {
    const name = @as([*]const u8, @ptrFromInt(in_ptr))[0..in_len];
    const found = std.meta.stringToEnum(FrontEnd, name) orelse {
        log.warn("unknown front end name: {s}", .{name});
        return;
    };
    host_front_end = found;
}

/// Answer one Help query (payload is JSON: contents, or one entry by id) for the registered front end.
export fn helpQuery(in_ptr: u32, in_len: u32) callconv(.c) u32 {
    const out = outBuffer();
    const json = @as([*]const u8, @ptrFromInt(in_ptr))[0..in_len];
    boundary.writeHelpQueryJson(out, host_front_end, json) catch |err| return exportWriteFailed(out, err);
    return returnJson(out);
}

/// Generating dialog text from core as JSON.
export fn getGenText() callconv(.c) u32 {
    const out = outBuffer();
    boundary.writeGenTextJson(out) catch |err| return exportWriteFailed(out, err);
    return returnJson(out);
}

/// Core's dialog and status text by constant name as JSON.
export fn getCoreText() callconv(.c) u32 {
    const out = outBuffer();
    boundary.writeCoreTextJson(out) catch |err| return exportWriteFailed(out, err);
    return returnJson(out);
}

/// Core's config table as JSON: the rows the page builds its Settings dialog and labels from.
export fn getConfigTable() callconv(.c) u32 {
    const out = outBuffer();
    boundary.writeConfigTableJson(out) catch |err| return exportWriteFailed(out, err);
    return returnJson(out);
}

/// Core's command table as JSON: each command's typed word, label, icon id, aria name and Help link.
export fn getCommandTable() callconv(.c) u32 {
    const out = outBuffer();
    boundary.writeCommandTableJson(out) catch |err| return exportWriteFailed(out, err);
    return returnJson(out);
}

/// Core's step table as JSON: the steps the handler interface covers, which the page's handlers must implement.
export fn getStepTable() callconv(.c) u32 {
    const out = outBuffer();
    boundary.writeStepTableJson(out) catch |err| return exportWriteFailed(out, err);
    return returnJson(out);
}

/// Current game snapshot as JSON (`wire.writeSnapshotJson`).
export fn getSnapshot() callconv(.c) u32 {
    const out = outBuffer();
    const eng = engineOrError(out) orelse return returnJson(out);
    const snapshot = snapshot_mod.build(eng, cfg, game_engine.Status.none);
    boundary.writeSnapshotJson(out, snapshot.withFile(file_session.saveHandle())) catch |err| return exportWriteFailed(out, err);
    return returnJson(out);
}

/// The stopwatch alone as JSON, for the page's per-second tick: no board is built or written.
export fn getStopwatch() callconv(.c) u32 {
    const out = outBuffer();
    const eng = engineOrError(out) orelse return returnJson(out);
    boundary.writeStopwatchJson(out, snapshot_mod.build(eng, cfg, game_engine.Status.none)) catch |err| return exportWriteFailed(out, err);
    return returnJson(out);
}

/// The open dialog's text as core words it now, `{"text"}`, or `null` when no dialog is open or its text stands still.
export fn getDialogText() callconv(.c) u32 {
    const out = outBuffer();
    const text: ?[]const u8 = if (have_flow) active_flow.dialogText() else null;
    boundary.writeDialogTextJson(out, text) catch |err| return exportWriteFailed(out, err);
    return returnJson(out);
}

/// The session's current file as a `SaveHandle` on the wire, or `null` when there is none: the one
/// value the page reads back instead of keeping its own copy.
export fn getCurrentTarget() callconv(.c) u32 {
    const out = outBuffer();
    boundary.writeCurrentTargetJson(out, file_session.saveHandle()) catch |err| return exportWriteFailed(out, err);
    return returnJson(out);
}

/// Serialize full game state to SUD0 bytes in the shared out buffer.
/// Success: byte length. Failure: JSON status ptr (same convention as other exports).
export fn toSaveFormat() callconv(.c) u32 {
    const out = outBuffer();
    const eng = engineOrError(out) orelse return returnJson(out);

    const bytes = eng.toSaveFormat(std.heap.page_allocator) catch |err| {
        return exportFailure(out, "toSaveFormat failed", err);
    };
    defer std.heap.page_allocator.free(bytes);

    if (bytes.len > out.buf.len) {
        return exportError(out, "toSaveFormat buffer overflow");
    }
    out.reset();
    @memcpy(out.buf[0..bytes.len], bytes);
    out.len.* = @intCast(bytes.len);
    return @intCast(bytes.len);
}

/// Export the current board as an 81-byte one-line puzzle string (same codec as native export).
/// Success: byte length at outPtr. Failure: JSON error (same convention as toSaveFormat).
export fn toPuzzle() callconv(.c) u32 {
    const out = outBuffer();
    const eng = engineOrError(out) orelse return returnJson(out);
    const line = eng.toPuzzle();
    if (line.len > out.buf.len) return exportError(out, "export buffer overflow");
    out.reset();
    @memcpy(out.buf[0..line.len], &line);
    out.len.* = @intCast(line.len);
    return @intCast(line.len);
}

fn returnStep(out: boundary.OutBuffer, step: flow.Step) u32 {
    if (flow.isTerminal(step)) have_flow = false;
    boundary.writeStepJson(out, step) catch |err| return exportWriteFailed(out, err);
    return returnJson(out);
}

/// End the running flow (if any) with core's error prompt; the press that acknowledges it ends with `done`.
fn returnUnexpected(out: boundary.OutBuffer) u32 {
    have_flow = false;
    return returnStep(out, flow.step.promptError(flow.step.UNEXPECTED_INPUT_MSG));
}

/// Start the startup or final-snapshot flow from `{flow, name?, path?}`; returns the first step JSON.
export fn flowStart(in_ptr: u32, in_len: u32) callconv(.c) u32 {
    const out = outBuffer();
    const eng = engineOrError(out) orelse return returnJson(out);
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const json = @as([*]const u8, @ptrFromInt(in_ptr))[0..in_len];
    const start = boundary.parseFlowStart(arena.allocator(), json) catch |err| return exportFailure(out, "invalid flow start", err);
    active_flow = switch (start) {
        .startup => |file| blk: {
            const current: ?flow.startup.CurrentFile = if (file) |f| .{
                .path = f.path,
                .current = f.target,
            } else null;
            break :blk .{ .startup = flow.StartupFlow.init(eng, &file_session, &cfg, current) };
        },
    };
    have_flow = true;
    return returnStep(out, active_flow.next(.start));
}

/// Run one player command (`exec` action JSON) end to end; returns the first step JSON.
export fn commandStart(in_ptr: u32, in_len: u32) callconv(.c) u32 {
    const out = outBuffer();
    const eng = engineOrError(out) orelse return returnJson(out);
    const json = @as([*]const u8, @ptrFromInt(in_ptr))[0..in_len];
    const cmd = boundary.parseAction(json) catch |err| return exportFailure(out, "invalid action", err);
    active_flow = .{ .command = flow.CommandFlow.init(eng, &file_session, &cfg, cmd) };
    have_flow = true;
    return returnStep(out, active_flow.next(.start));
}

/// Feed one step result `{input, ...}` to the running flow; returns the next step JSON.
export fn flowNext(in_ptr: u32, in_len: u32) callconv(.c) u32 {
    const out = outBuffer();
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const json = @as([*]const u8, @ptrFromInt(in_ptr))[0..in_len];
    const input = boundary.parseFlowInput(arena.allocator(), json) catch |err| {
        log.err("unreadable flow input ({s}): {s}", .{ @errorName(err), json });
        return returnUnexpected(out);
    };
    if (!have_flow) return if (input == .pressed) returnStep(out, .done) else returnUnexpected(out);
    return returnStep(out, active_flow.next(input));
}

/// The adapter could not carry the running flow on: logs its reason and ends the flow with core's error step.
export fn flowFail(reason_ptr: u32, reason_len: u32) callconv(.c) u32 {
    const reason = if (reason_len == 0) "" else @as([*]const u8, @ptrFromInt(reason_ptr))[0..reason_len];
    log.err("flow_failed: {s}", .{reason});
    return returnUnexpected(outBuffer());
}

/// Answer a reading step (`open`, `import_puzzle`, `restore`, `paste_puzzle`) with what was
/// read and its tagged source as JSON (`boundary.parseReadSource`); returns the next step JSON.
export fn flowRead(in_ptr: u32, in_len: u32, source_ptr: u32, source_len: u32) callconv(.c) u32 {
    const out = outBuffer();
    if (!have_flow) return returnUnexpected(out);
    const bytes = if (in_len == 0) "" else @as([*]const u8, @ptrFromInt(in_ptr))[0..in_len];
    const source_bytes: [*]const u8 = @ptrFromInt(source_ptr);
    const source_json = source_bytes[0..source_len];
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const source = boundary.parseReadSource(arena.allocator(), source_json) catch |err| {
        log.err("unreadable read source ({s}): {s}", .{ @errorName(err), source_json });
        return returnUnexpected(out);
    };
    const file: flow.step.ReadFile = .{ .bytes = bytes, .source = source };
    return returnStep(out, active_flow.next(.{ .read = .{ .file = file } }));
}

/// Pointer to the shared out buffer (JSON NUL-terminated or SUD0 bytes from toSaveFormat).
export fn outPtr() callconv(.c) u32 {
    return @intFromPtr(&out_buf);
}

const wasm_gen_progress_host = if (builtin.cpu.arch == .wasm32) struct {
    extern "env" fn sudoku_gen_progress(phase: u32, text_ptr: u32, text_len: u32) void;

    threadlocal var last_uniqueness_givens: u32 = 0;
    threadlocal var last_uniqueness_nodes: u32 = 0;
    threadlocal var text_buf: [96]u8 = undefined;

    fn callback(event: puzzle_gen.GenProgressEvent, ctx: ?*anyopaque) void {
        _ = ctx;
        const w = puzzle_gen.encodeProgressWire(event);
        // Dedupe hot uniqueness_check during dig-hole; keep other phases for the status bar.
        if (w.phase == 5) {
            if (last_uniqueness_givens == w.a and last_uniqueness_nodes == w.b) return;
            last_uniqueness_givens = w.a;
            last_uniqueness_nodes = w.b;
        } else if (w.phase == 0) {
            last_uniqueness_givens = 0;
            last_uniqueness_nodes = 0;
        }
        const text = puzzle_gen.formatProgressEvent(event, &text_buf) orelse return;
        sudoku_gen_progress(w.phase, @intFromPtr(text.ptr), text.len);
    }
} else struct {
    fn callback(_: puzzle_gen.GenProgressEvent, _: ?*anyopaque) void {}
};

const wasmGenProgress = wasm_gen_progress_host.callback;

/// Zig entrypoint placeholder for wasm builds; exports are the real public API.
pub fn main() void {}
