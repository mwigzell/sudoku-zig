// Wasm JSON boundary — parse action payloads and serialize engine responses.
const std = @import("std");
const board = @import("../core/board/board.zig");
const cell = @import("../core/board/cell.zig");
const command = @import("../core/command.zig");
const config = @import("../core/config.zig");
const config_table = @import("../core/config_table.zig");
const Face = @import("../core/face.zig").Face;
const Icon = @import("../core/icons.zig").Icon;
const logger = @import("../core/logger.zig");
const log = logger.Logger(.wasm);
const event_mod = @import("../core/event.zig");
const game_engine = @import("../core/engine/game_engine.zig");
const hint_command = @import("../core/engine/hint.zig");
const frame_mod = @import("../core/frame.zig");
const puzzle_gen = @import("../core/puzzle_gen/mod.zig");
const about = @import("../core/about.zig");
const game_info = @import("../core/game_info.zig");
const help_catalog = @import("../core/help/catalog.zig");
const FrontEnd = @import("../core/front_end.zig").FrontEnd;
const help_markdown = @import("../core/help/markdown.zig");
const legend_mod = @import("../core/renderer/legend.zig");
const wire = @import("wire.zig");
const flow = @import("../core/flow/mod.zig");
const config_store = @import("../core/config_store.zig");
const file_policy = @import("../core/file_policy.zig");
const save_handle = @import("../core/save_handle.zig");
const save_defaults = @import("../core/save_defaults.zig");
const SaveHandle = save_handle.SaveHandle;
const startup_policy = @import("../core/startup/policy.zig");
const flow_command = @import("../core/flow/command.zig");
const flow_config = @import("../core/flow/config.zig");
const flow_discard = @import("../core/flow/discard_guard.zig");
const flow_export = @import("../core/flow/export.zig");
const flow_forget = @import("../core/flow/forget.zig");
const bookmark_command = @import("../core/engine/bookmark.zig");
const cell_label = @import("../core/cell_label.zig");

const system_error_json = "{\"ok\":false,\"error\":\"system\"}";

pub const OutBuffer = struct {
    buf: []u8,
    len: *u32,

    pub fn reset(self: OutBuffer) void {
        self.len.* = 0;
        if (self.buf.len > 0) self.buf[0] = 0;
    }

    pub fn finishJson(self: OutBuffer) [:0]const u8 {
        if (self.len.* >= self.buf.len) self.len.* = @intCast(self.buf.len - 1);
        self.buf[self.len.*] = 0;
        return self.buf[0..self.len.* :0];
    }

    pub fn finishBytes(self: OutBuffer) []const u8 {
        return self.buf[0..self.len.*];
    }
};

fn appendChunk(ctx: *OutBuffer, chunk: []const u8) std.Io.Writer.Error!void {
    const room = ctx.buf.len - ctx.len.*;
    if (chunk.len > room) return error.WriteFailed;
    @memcpy(ctx.buf[ctx.len.*..][0..chunk.len], chunk);
    ctx.len.* += @intCast(chunk.len);
}

const JsonWriter = struct {
    out: *OutBuffer,
    stack: [512]u8 = undefined,
    writer: std.Io.Writer = undefined,

    fn init(out: *OutBuffer, self: *JsonWriter) void {
        self.out = out;
        self.writer = .{
            .vtable = &.{ .drain = drain },
            .buffer = self.stack[0..],
        };
    }

    fn drain(w: *std.Io.Writer, data: []const []const u8, splat: usize) std.Io.Writer.Error!usize {
        const self: *JsonWriter = @alignCast(@fieldParentPtr("writer", w));
        try appendChunk(self.out, w.buffered());
        w.end = 0;

        var data_bytes: usize = 0;
        if (data.len > 0) {
            for (data[0 .. data.len - 1]) |s| {
                try appendChunk(self.out, s);
                data_bytes += s.len;
            }
            const pattern = data[data.len - 1];
            for (0..splat) |_| {
                try appendChunk(self.out, pattern);
                data_bytes += pattern.len;
            }
        }
        return data_bytes;
    }
};

fn writeJsonString(w: *std.Io.Writer, text: []const u8) !void {
    try std.json.Stringify.encodeJsonString(text, .{}, w);
}

const JsonAction = struct {
    action: []const u8,
    row: ?u8 = null,
    col: ?u8 = null,
    digit: ?u8 = null,
    difficulty: ?[]const u8 = null,
    /// `set_config`: the Config field's name and its new value (a bool, or a choice's name).
    field: ?[]const u8 = null,
    value: ?std.json.Value = null,
    /// `navigate`: a direction name (up, down, left, right) and its unit (cell or box; default cell).
    direction: ?[]const u8 = null,
    unit: ?[]const u8 = null,
    /// `open`: the file the host already holds (a file another app handed over); absent when core asks the player.
    path: ?[]const u8 = null,
    /// `help`: the Help entry id of the control the player last used, when there is one.
    focus: ?[]const u8 = null,
};

/// Longest file reference an `open` action may carry (a content URI).
const OPEN_PATH_CAP = 1024;
// An `open` path is read by the command flow after `parseAction` frees its JSON, so its text is kept here.
var open_path_buf: [OPEN_PATH_CAP]u8 = undefined;

/// Longest Help entry id a `help` action may carry.
const HELP_FOCUS_CAP = 64;
// A `help` focus is read by the command flow after `parseAction` frees its JSON, so its text is kept here.
var help_focus_buf: [HELP_FOCUS_CAP]u8 = undefined;

/// Longest field or choice name a `set_config` action may carry.
const CHANGE_TEXT_CAP = 64;
// A `set_config` change is read by the command flow after `parseAction` frees its JSON, so its text is kept here.
var change_field_buf: [CHANGE_TEXT_CAP]u8 = undefined;
var change_choice_buf: [CHANGE_TEXT_CAP]u8 = undefined;

fn keepText(buf: []u8, text: []const u8) ![]const u8 {
    if (text.len > buf.len) return error.TextTooLong;
    @memcpy(buf[0..text.len], text);
    return buf[0..text.len];
}

/// The change a `set_config` action names; core checks the field and value.
fn parseChange(action: JsonAction) !config_table.Change {
    const field = try keepText(&change_field_buf, action.field orelse return error.MissingField);
    const value = config_table.valueFromJson(action.value orelse return error.MissingField) orelse return error.InvalidValue;
    return .{ .field = field, .value = switch (value) {
        .on => value,
        .choice => |name| .{ .choice = try keepText(&change_choice_buf, name) },
    } };
}

fn parseDifficulty(name: []const u8) !config.Difficulty {
    return config_table.parseChoice(config.Difficulty, "difficulty", name) catch error.InvalidDifficulty;
}

/// A `navigate` action names a cell (`row` and `col`) or one move (`direction`, optionally `unit`).
fn parseNavigate(action: JsonAction, row: ?u4, col: ?u4) !command.NavigateData {
    if (action.direction) |name| {
        const direction = std.meta.stringToEnum(command.Direction, name) orelse return error.InvalidDirection;
        const unit = if (action.unit) |u| std.meta.stringToEnum(command.MoveUnit, u) orelse return error.InvalidUnit else .cell;
        return .{ .move = .{ .direction = direction, .unit = unit } };
    }
    if (row == null and col == null) return .{ .none = {} };
    const r = row orelse return error.MissingField;
    const c = col orelse return error.MissingField;
    return .{ .cell = .{ .row = r, .col = c } };
}

/// The command a payload-less action names: every `void` command in `Command` answers to its own tag name,
/// so a new one needs no arm here. Null when `action` names a command that carries data, or none.
fn payloadless(action: []const u8) ?command.Command {
    inline for (@typeInfo(command.CommandTag).@"enum".field_names) |name| {
        const is_bare = @FieldType(command.Command, name) == void;
        if (is_bare and std.ascii.eqlIgnoreCase(action, name)) return @unionInit(command.Command, name, {});
    }
    return null;
}

/// Load actions carry no line: core asks the page for the clipboard text. `open` carries a path only when the
/// host already holds the file; otherwise core asks the page for the file.
pub fn parseAction(json_text: []const u8) !command.Command {
    const parsed = try std.json.parseFromSlice(JsonAction, std.heap.page_allocator, json_text, .{});
    defer parsed.deinit();
    if (std.ascii.eqlIgnoreCase(parsed.value.action, "set_config")) return .{ .set_config = try parseChange(parsed.value) };
    if (payloadless(parsed.value.action)) |cmd| return cmd;

    const row: ?u4 = if (parsed.value.row) |r| blk: {
        if (r > 8) return error.InvalidCoordinate;
        break :blk @intCast(r);
    } else null;
    const col: ?u4 = if (parsed.value.col) |c| blk: {
        if (c > 8) return error.InvalidCoordinate;
        break :blk @intCast(c);
    } else null;

    if (std.ascii.eqlIgnoreCase(parsed.value.action, "fill")) {
        const r = row orelse return error.MissingField;
        const c = col orelse return error.MissingField;
        const d = parsed.value.digit orelse return error.MissingField;
        if (d < 1 or d > 9) return error.InvalidDigit;
        return .{ .fill = .{
            .row = r,
            .col = c,
            .digit = cell.rawToCellValue(d),
        } };
    }
    if (std.ascii.eqlIgnoreCase(parsed.value.action, "clear")) {
        const r = row orelse return error.MissingField;
        const c = col orelse return error.MissingField;
        return .{ .clear = .{ .row = r, .col = c } };
    }
    if (std.ascii.eqlIgnoreCase(parsed.value.action, "hilight_digit")) {
        const r = row orelse return error.MissingField;
        const c = col orelse return error.MissingField;
        return .{ .hilight_digit = .{ .row = r, .col = c } };
    }
    if (std.ascii.eqlIgnoreCase(parsed.value.action, "navigate")) return .{ .navigate = try parseNavigate(parsed.value, row, col) };
    if (std.ascii.eqlIgnoreCase(parsed.value.action, "new")) {
        const difficulty = if (parsed.value.difficulty) |name| try parseDifficulty(name) else null;
        return .{ .new = .{ .difficulty = difficulty } };
    }
    if (std.ascii.eqlIgnoreCase(parsed.value.action, "open")) {
        const path = if (parsed.value.path) |text| try keepText(&open_path_buf, text) else null;
        return .{ .open = .{ .path = path } };
    }
    if (std.ascii.eqlIgnoreCase(parsed.value.action, "import")) return .{ .import = .{ .path = null } };
    if (std.ascii.eqlIgnoreCase(parsed.value.action, "paste")) return .{ .paste = .{ .line = null } };
    if (std.ascii.eqlIgnoreCase(parsed.value.action, "save")) return .{ .save = .{ .path = null } };
    if (std.ascii.eqlIgnoreCase(parsed.value.action, "save_as")) return .{ .save_as = .{ .path = null } };
    if (std.ascii.eqlIgnoreCase(parsed.value.action, "export")) return .{ .@"export" = .{ .path = null } };
    if (std.ascii.eqlIgnoreCase(parsed.value.action, "help")) {
        const focus = if (parsed.value.focus) |text| try keepText(&help_focus_buf, text) else null;
        return .{ .help = .{ .focus = focus } };
    }
    if (std.ascii.eqlIgnoreCase(parsed.value.action, "game_info")) return .{ .game_info = {} };
    if (std.ascii.eqlIgnoreCase(parsed.value.action, "hint")) {
        if ((row == null) != (col == null)) return error.MissingField;
        return .{ .hint = .{ .row = row, .col = col } };
    }

    return error.UnknownAction;
}

/// Success JSON with an 81-char puzzle line (`generatePuzzle` worker handoff).
pub fn writeOkLineJson(out: OutBuffer, line: []const u8) !void {
    var mutable = out;
    out.reset();
    var jw: JsonWriter = undefined;
    JsonWriter.init(&mutable, &jw);
    try std.Io.Writer.writeAll(&jw.writer, "{\"ok\":true,\"line\":");
    try writeJsonString(&jw.writer, line);
    try std.Io.Writer.writeAll(&jw.writer, "}");
    try std.Io.Writer.flush(&jw.writer);
}

pub fn writeOkMsgJson(out: OutBuffer, msg: []const u8) !void {
    var mutable = out;
    out.reset();
    var jw: JsonWriter = undefined;
    JsonWriter.init(&mutable, &jw);
    try std.Io.Writer.writeAll(&jw.writer, "{\"ok\":true,\"msg\":");
    try writeJsonString(&jw.writer, msg);
    try std.Io.Writer.writeAll(&jw.writer, "}");
    try std.Io.Writer.flush(&jw.writer);
}

fn writeErrorJsonTo(w: *std.Io.Writer, msg: []const u8) !void {
    try std.Io.Writer.writeAll(w, "{\"ok\":false,\"error\":");
    try writeJsonString(w, msg);
    try std.Io.Writer.writeAll(w, "}");
}

pub fn writeErrorJson(out: OutBuffer, msg: []const u8) !void {
    var mutable = out;
    out.reset();
    var jw: JsonWriter = undefined;
    JsonWriter.init(&mutable, &jw);
    try writeErrorJsonTo(&jw.writer, msg);
    try std.Io.Writer.flush(&jw.writer);
}

/// Last-resort JSON when structured encoding fails; fits any nonempty out buffer.
pub fn writeSystemErrorJson(out: OutBuffer) void {
    out.reset();
    const n = @min(system_error_json.len, out.buf.len);
    @memcpy(out.buf[0..n], system_error_json[0..n]);
    out.len.* = @intCast(n);
    if (n < out.buf.len) out.buf[n] = 0;
}

/// Writes Event JSON: `{ok, is_quit, msg, state}` or an error object; `state` is `engine`'s frame under `cfg`.
pub fn writeEventJson(out: OutBuffer, ev: event_mod.Event, engine: *game_engine.GameEngine, cfg: config.Config) !void {
    var mutable = out;
    out.reset();
    var jw: JsonWriter = undefined;
    JsonWriter.init(&mutable, &jw);
    switch (ev) {
        .error_msg => |msg| try writeErrorJsonTo(&jw.writer, msg),
        .ok => |data| {
            const frame = frame_mod.build(engine, cfg, data.status);
            try std.Io.Writer.writeAll(&jw.writer, "{\"ok\":true,\"is_quit\":");
            try std.Io.Writer.print(&jw.writer, "{any},\"hilighted\":{any},\"msg\":", .{ data.is_quit, data.hilighted });
            if (frame.status.text) |m| {
                try writeJsonString(&jw.writer, m);
                try std.Io.Writer.writeAll(&jw.writer, ",");
            } else {
                try std.Io.Writer.writeAll(&jw.writer, "null,");
            }
            try std.Io.Writer.writeAll(&jw.writer, "\"state\":");
            try wire.writeGameSnapshotJson(&jw.writer, wire.GameSnapshot.fromFrame(frame));
            try std.Io.Writer.writeAll(&jw.writer, "}");
        },
    }
    try std.Io.Writer.flush(&jw.writer);
}

/// Flow the web runs outside a player command (`flowStart` payload): startup.
pub const FlowStart = union(enum) {
    /// The host's current file, or null when it has none.
    startup: ?StartupFile,
};

/// Where the host serves its current file, and the stored target (locator, default flag, scheme)
/// the session restores it as.
pub const StartupFile = struct {
    path: []const u8,
    target: SaveHandle,
};

const JsonFlowStart = struct {
    flow: []const u8,
    path: ?[]const u8 = null,
    target: ?JsonSaveHandle = null,
};

/// Parse `{flow, path?, target?}`; slices live in `arena`.
pub fn parseFlowStart(arena: std.mem.Allocator, json_text: []const u8) !FlowStart {
    const v = try std.json.parseFromSliceLeaky(JsonFlowStart, arena, json_text, .{});
    const kind = std.meta.stringToEnum(std.meta.Tag(FlowStart), v.flow) orelse return error.UnknownFlow;
    return switch (kind) {
        .startup => {
            const path = v.path orelse return .{ .startup = null };
            const wire_target = v.target orelse return error.MissingField;
            const file: StartupFile = .{ .path = path, .target = wire_target.toTarget() };
            return .{ .startup = file };
        },
    };
}

/// A `SaveHandle` on the wire: `{locator, is_default, scheme?, uri?}`.
const JsonSaveHandle = struct {
    locator: []const u8,
    is_default: bool = false,
    scheme: ?[]const u8 = null,
    uri: ?[]const u8 = null,

    fn toTarget(self: JsonSaveHandle) SaveHandle {
        const scheme = SaveHandle.fromWire(self.scheme, self.uri);
        return SaveHandle.init(self.locator, self.is_default).withScheme(scheme);
    }
};

/// `flowRead`'s payload: the tagged source of the read, `{kind, target?, name?}`.
const JsonReadSource = struct {
    kind: []const u8,
    target: ?JsonSaveHandle = null,
    name: ?[]const u8 = null,
};

/// Parse `flowRead`'s payload `{kind: "adopted", target} | {kind: "named", name} | {kind: "unlabelled"}`;
/// slices live in `arena`. A kind without its field, or an unknown kind, is an error.
pub fn parseReadSource(arena: std.mem.Allocator, json_text: []const u8) !flow.step.ReadSource {
    const v = try std.json.parseFromSliceLeaky(JsonReadSource, arena, json_text, .{});
    const Kind = std.meta.Tag(flow.step.ReadSource);
    const kind = std.meta.stringToEnum(Kind, v.kind) orelse return error.UnknownReadSource;
    return switch (kind) {
        .adopted => adopted: {
            const wire_target = v.target orelse return error.MissingField;
            break :adopted .{ .adopted = wire_target.toTarget() };
        },
        .named => .{ .named = v.name orelse return error.MissingField },
        .unlabelled => .unlabelled,
    };
}

const JsonFlowInput = struct {
    input: []const u8,
    name: ?[]const u8 = null,
    /// The file a step reports, with the kinds it lives in; a write that names only `name` is `other`.
    target: ?JsonSaveHandle = null,
    exists: ?bool = null,
    index: ?usize = null,
    ok: ?bool = null,
    cancelled: ?bool = null,
    /// Set when the bytes landed but the store refused to name them the current file; `reason` then
    /// says which repair applies.
    written_not_current: ?bool = null,
    line: ?[]const u8 = null,
    /// Which refusal the step's outcome names (`settings_unreadable`, `settings_unwritable`): a
    /// forget's stopped clear, or a save's refused pointer write. Absent when the platform could not
    /// say, and core then only logs its reason.
    reason: ?[]const u8 = null,
    @"error": ?[]const u8 = null,
};

/// Parse one step result (`flowNext` payload); slices live in `arena`.
pub fn parseFlowInput(arena: std.mem.Allocator, json_text: []const u8) !flow.Input {
    const v = try std.json.parseFromSliceLeaky(JsonFlowInput, arena, json_text, .{});
    const kind = std.meta.stringToEnum(std.meta.Tag(flow.Input), v.input) orelse return error.UnknownInput;
    return switch (kind) {
        .start => .start,
        .default_target => blk: {
            const target = v.target orelse return error.MissingField;
            break :blk .{ .default_target = target.toTarget() };
        },
        .pressed => .{ .pressed = v.index orelse return error.MissingField },
        .wrote => .{ .wrote = if (v.ok == true)
            try wroteFile(v)
        else if (v.exists == true)
            .exists
        else if (v.cancelled == true)
            .cancelled
        else if (v.written_not_current == true)
            .{ .written_not_current = std.meta.stringToEnum(flow_forget.Refusal, v.reason orelse return error.MissingField) orelse return error.UnknownInput }
        else
            .{ .failed = v.@"error" orelse return error.MissingField } },
        // A successful read carries bytes, so it arrives through `flowRead`, not as JSON.
        .read => if (v.cancelled == true)
            .{ .read = .cancelled }
        else if (v.ok == false)
            .{ .read = .{ .failed = v.@"error" orelse return error.MissingField } }
        else
            error.MissingField,
        .generated => .{ .generated = if (v.ok == true)
            .{ .line = v.line orelse return error.MissingField }
        else if (v.cancelled == true)
            .cancelled
        else
            .{ .failed = v.@"error" orelse return error.MissingField } },
        .persisted => .{ .persisted = try parseOutcome(v) },
        .copied => .{ .copied = try parseOutcome(v) },
        .forgot => .{ .forgot = if (v.ok == true)
            .forgotten
        else if (v.reason) |reason|
            .{ .refused = std.meta.stringToEnum(flow_forget.Refusal, reason) orelse return error.UnknownInput }
        else
            .{ .failed = v.@"error" orelse return error.MissingField } },
        .ack => .ack,
    };
}

/// A landed write: with a `target` the session adopts it; with only a `name` (an export, or a file
/// the page keeps off the session) the name is for the status line alone.
fn wroteFile(v: JsonFlowInput) !flow.step.Wrote {
    if (v.target) |target| return .{ .ok = target.toTarget() };
    return .{ .unbound = v.name orelse return error.MissingField };
}

fn parseOutcome(v: JsonFlowInput) !flow.step.Outcome {
    if (v.ok == true) return .ok;
    return .{ .failed = v.@"error" orelse return error.MissingField };
}

/// The members of a message step: type, title, text, buttons, and core's rules for which button
/// Enter (`default`) and dismissing (`dismiss`) answer.
fn writePromptFields(w: *std.Io.Writer, p: flow.PromptMessage) !void {
    try std.Io.Writer.writeAll(w, ",\"type\":");
    try writeJsonString(w, @tagName(p.type));
    try std.Io.Writer.writeAll(w, ",\"title\":");
    try writeJsonString(w, p.title);
    try std.Io.Writer.writeAll(w, ",\"text\":");
    try writeJsonString(w, p.text);
    try std.Io.Writer.writeAll(w, ",\"buttons\":[");
    for (p.buttons, 0..) |label, i| {
        if (i > 0) try std.Io.Writer.writeAll(w, ",");
        try writeJsonString(w, label);
    }
    try std.Io.Writer.print(w, "],\"default\":{d},\"dismiss\":", .{p.defaultAnswer()});
    if (p.dismissAnswer()) |d| try std.Io.Writer.print(w, "{d}", .{d}) else try std.Io.Writer.writeAll(w, "null");
}

/// Step JSON: `{"step": <tag>, ...payload}`.
pub fn writeStepJson(out: OutBuffer, step: flow.Step) !void {
    var mutable = out;
    out.reset();
    var jw: JsonWriter = undefined;
    JsonWriter.init(&mutable, &jw);
    const w = &jw.writer;
    try std.Io.Writer.writeAll(w, "{\"step\":");
    try writeJsonString(w, @tagName(step));
    switch (step) {
        .resolve_default_target, .done, .copy_puzzle, .paste_puzzle => {},
        .save, .save_as, .autosave => |target| {
            try std.Io.Writer.writeAll(w, ",\"target\":");
            try std.json.Stringify.value(target.target, .{}, w);
            try std.Io.Writer.print(w, ",\"replace\":{any}", .{target.replace});
        },
        .export_puzzle => |name| {
            try std.Io.Writer.writeAll(w, ",\"name\":");
            try writeJsonString(w, name);
        },
        .show_help => |focus| {
            try std.Io.Writer.writeAll(w, ",\"focus\":");
            try writeOptionalJsonString(w, focus);
        },
        .show_game_info => |text| try writePromptFields(w, game_info.prompt(text)),
        .show_status => |text| {
            try std.Io.Writer.writeAll(w, ",\"text\":");
            try writeJsonString(w, text);
        },
        .prompt_message => |p| try writePromptFields(w, p),
        .restore => |path| {
            try std.Io.Writer.writeAll(w, ",\"path\":");
            try writeJsonString(w, path);
        },
        .open, .import_puzzle => |path| {
            try std.Io.Writer.writeAll(w, ",\"path\":");
            try writeOptionalJsonString(w, path);
        },
        .show_game => |g| {
            try std.Io.Writer.writeAll(w, ",\"text\":");
            try writeOptionalJsonString(w, g.frame.status.text);
            try std.Io.Writer.writeAll(w, ",\"file\":");
            const file_locator = if (g.file) |f| f.locator else null;
            try writeOptionalJsonString(w, file_locator);
            try std.Io.Writer.writeAll(w, ",\"state\":");
            try wire.writeGameSnapshotJson(w, wire.GameSnapshot.fromFrame(g.frame));
            try std.Io.Writer.writeAll(w, ",\"legend\":");
            try writeLegendTo(w, g.legend);
            try std.Io.Writer.writeAll(w, ",\"config\":");
            try config_store.writeConfigJson(w, g.config);
            if (g.loaded) try std.Io.Writer.writeAll(w, ",\"loaded\":true");
            if (g.hilighted) try std.Io.Writer.writeAll(w, ",\"hilighted\":true");
            if (g.frame.status.life == .preserve) {
                try std.Io.Writer.writeAll(w, ",\"status_life\":\"preserve\"");
            }
        },
        .generate_game => |d| {
            try std.Io.Writer.writeAll(w, ",\"difficulty\":");
            try writeJsonString(w, @tagName(d));
        },
        .generated_ready => |ready| {
            try std.Io.Writer.writeAll(w, ",\"enabled\":[");
            var labels: [flow.step.GENERATING_BUTTON_COUNT][]const u8 = undefined;
            for (ready.dialog.enabledLabels(&labels), 0..) |label, i| {
                if (i > 0) try std.Io.Writer.writeAll(w, ",");
                try writeJsonString(w, label);
            }
            try std.Io.Writer.print(w, "],\"cancel\":{d},\"retry\":{d},\"continue\":{d}", .{ flow.step.GENERATED_CANCEL, flow.step.GENERATED_RETRY, flow.step.GENERATED_CONTINUE });
        },
        .forget_locator => |f| {
            try std.Io.Writer.writeAll(w, ",\"path\":");
            try writeJsonString(w, f.path);
            try std.Io.Writer.print(w, ",\"delete\":{any}", .{f.delete});
        },
        .persist_config => |cfg| {
            try std.Io.Writer.writeAll(w, ",\"config\":");
            try config_store.writeConfigJson(w, cfg);
        },
    }
    try std.Io.Writer.writeAll(w, "}");
    try std.Io.Writer.flush(w);
}

fn writeOptionalJsonString(w: *std.Io.Writer, value: ?[]const u8) !void {
    if (value) |v| try writeJsonString(w, v) else try std.Io.Writer.writeAll(w, "null");
}

/// About metadata JSON; `debug_build` is the serving host's build mode.
pub fn writeAboutJson(out: OutBuffer, debug_build: bool) !void {
    const info = about.get(debug_build);
    var mutable = out;
    mutable.reset();
    var jw: JsonWriter = undefined;
    JsonWriter.init(&mutable, &jw);
    try std.Io.Writer.writeAll(&jw.writer, "{\"name\":");
    try writeJsonString(&jw.writer, info.name);
    try std.Io.Writer.writeAll(&jw.writer, ",\"version\":");
    try writeJsonString(&jw.writer, info.version);
    try std.Io.Writer.writeAll(&jw.writer, ",\"commit\":");
    try writeJsonString(&jw.writer, info.commit);
    try std.Io.Writer.writeAll(&jw.writer, ",\"build_date\":");
    try writeJsonString(&jw.writer, info.build_date);
    try std.Io.Writer.writeAll(&jw.writer, ",\"copyright\":");
    try writeJsonString(&jw.writer, info.copyright);
    try std.Io.Writer.writeAll(&jw.writer, ",\"licence\":");
    try writeJsonString(&jw.writer, info.licence);
    try std.Io.Writer.writeAll(&jw.writer, ",\"summary\":");
    try writeJsonString(&jw.writer, info.summary);
    try std.Io.Writer.writeAll(&jw.writer, ",\"logo\":[");
    for (info.logo, 0..) |line, i| {
        if (i > 0) try std.Io.Writer.writeAll(&jw.writer, ",");
        try writeJsonString(&jw.writer, line);
    }
    try std.Io.Writer.writeAll(&jw.writer, "]}");
    try std.Io.Writer.flush(&jw.writer);
}

/// Room for one rendered Help entry before it is JSON-escaped into the out buffer.
const HELP_HTML_CAP = 32768;
var help_html: [HELP_HTML_CAP]u8 = undefined;

const help_unknown_entry_json = "{\"ok\":false,\"error\":\"unknown_entry\"}";

/// Help contents as JSON: `{"focus":null|{"id","title"},"sections":[{"id","title","entries":[{"id","title"}]}]}`.
/// `focus` is the entry for the control the player named, which the contents list first; null when the
/// front end named none or the id is not an entry.
fn writeHelpContentsJson(out: OutBuffer, front_end: FrontEnd, focus: ?[]const u8) !void {
    var mutable = out;
    mutable.reset();
    var jw: JsonWriter = undefined;
    JsonWriter.init(&mutable, &jw);
    const w = &jw.writer;
    try std.Io.Writer.writeAll(w, "{\"focus\":");
    try writeHelpFocus(w, front_end, focus);
    try std.Io.Writer.writeAll(w, ",\"sections\":[");
    for (help_catalog.sections(front_end), 0..) |section, i| {
        if (i > 0) try std.Io.Writer.writeAll(w, ",");
        try writeHelpSection(w, section);
    }
    try std.Io.Writer.writeAll(w, "]}");
    try std.Io.Writer.flush(w);
}

/// Writes the focus entry as `{"id","title"}`, or null when there is none.
fn writeHelpFocus(w: *std.Io.Writer, front_end: FrontEnd, focus: ?[]const u8) !void {
    const id = focus orelse return std.Io.Writer.writeAll(w, "null");
    const entry = help_catalog.findEntry(front_end, id) orelse return std.Io.Writer.writeAll(w, "null");
    try std.Io.Writer.writeAll(w, "{\"id\":");
    try writeJsonString(w, entry.id);
    try std.Io.Writer.writeAll(w, ",\"title\":");
    try writeJsonString(w, entry.title);
    try std.Io.Writer.writeAll(w, "}");
}

/// The Help questions the shell can ask; one wasm export carries them all.
const HelpQuery = struct {
    query: []const u8,
    id: []const u8 = "",
    /// `contents`: the entry id to list first, when the front end names a control.
    focus: ?[]const u8 = null,
};

const HELP_QUERY_CONTENTS = "contents";
const HELP_QUERY_ENTRY = "entry";
const HELP_QUERY_PARSE_BYTES = 512;
const help_bad_query_json = "{\"ok\":false,\"error\":\"bad_query\"}";

/// Answer one Help query (`{"query":"contents"}` or `{"query":"entry","id":"..."}`) as JSON.
pub fn writeHelpQueryJson(out: OutBuffer, front_end: FrontEnd, json_text: []const u8) !void {
    var parse_bytes: [HELP_QUERY_PARSE_BYTES]u8 = undefined;
    var fixed = std.heap.FixedBufferAllocator.init(&parse_bytes);
    const parsed = std.json.parseFromSliceLeaky(HelpQuery, fixed.allocator(), json_text, .{}) catch |err| {
        log.warn("help query rejected: {s}", .{@errorName(err)});
        var mutable = out;
        mutable.reset();
        return appendChunk(&mutable, help_bad_query_json);
    };
    if (std.mem.eql(u8, parsed.query, HELP_QUERY_CONTENTS)) return writeHelpContentsJson(out, front_end, parsed.focus);
    if (std.mem.eql(u8, parsed.query, HELP_QUERY_ENTRY)) return writeHelpEntryJson(out, front_end, parsed.id);
    log.warn("help query unknown: {s}", .{parsed.query});
    var mutable = out;
    mutable.reset();
    try appendChunk(&mutable, help_bad_query_json);
}
fn writeHelpSection(w: *std.Io.Writer, section: help_catalog.Section) !void {
    try std.Io.Writer.writeAll(w, "{\"id\":");
    try writeJsonString(w, section.id);
    try std.Io.Writer.writeAll(w, ",\"title\":");
    try writeJsonString(w, section.title);
    try std.Io.Writer.writeAll(w, ",\"entries\":[");
    for (section.entries, 0..) |entry, i| {
        if (i > 0) try std.Io.Writer.writeAll(w, ",");
        try std.Io.Writer.writeAll(w, "{\"id\":");
        try writeJsonString(w, entry.id);
        try std.Io.Writer.writeAll(w, ",\"title\":");
        try writeJsonString(w, entry.title);
        try std.Io.Writer.writeAll(w, "}");
    }
    try std.Io.Writer.writeAll(w, "]}");
}

/// One Help entry as JSON `{"ok":true,"id","title","html"}`; an unknown id answers `ok:false`.
fn writeHelpEntryJson(out: OutBuffer, front_end: FrontEnd, id: []const u8) !void {
    var mutable = out;
    mutable.reset();
    const entry = help_catalog.findEntry(front_end, id) orelse {
        try appendChunk(&mutable, help_unknown_entry_json);
        return;
    };
    var html = std.Io.Writer.fixed(&help_html);
    try help_markdown.renderHtml(entry.body, &.{}, &html);
    var jw: JsonWriter = undefined;
    JsonWriter.init(&mutable, &jw);
    const w = &jw.writer;
    try std.Io.Writer.writeAll(w, "{\"ok\":true,\"id\":");
    try writeJsonString(w, entry.id);
    try std.Io.Writer.writeAll(w, ",\"title\":");
    try writeJsonString(w, entry.title);
    try std.Io.Writer.writeAll(w, ",\"html\":");
    try writeJsonString(w, html.buffered());
    try std.Io.Writer.writeAll(w, "}");
    try std.Io.Writer.flush(w);
}

const TextEntry = struct { key: []const u8, text: []const u8 };

fn writeTextTableJson(out: OutBuffer, entries: []const TextEntry) !void {
    var mutable = out;
    mutable.reset();
    var jw: JsonWriter = undefined;
    JsonWriter.init(&mutable, &jw);
    for (entries, 0..) |e, i| {
        try std.Io.Writer.writeAll(&jw.writer, if (i == 0) "{" else ",");
        try writeJsonString(&jw.writer, e.key);
        try std.Io.Writer.writeAll(&jw.writer, ":");
        try writeJsonString(&jw.writer, e.text);
    }
    try std.Io.Writer.writeAll(&jw.writer, "}");
    try std.Io.Writer.flush(&jw.writer);
}

/// Generating dialog text from core, keyed for the web dialog.
pub fn writeGenTextJson(out: OutBuffer) !void {
    try writeTextTableJson(out, &.{
        .{ .key = "title", .text = puzzle_gen.GENERATING_TITLE },
        .{ .key = "busy", .text = puzzle_gen.GENERATING_MSG },
        .{ .key = "done", .text = puzzle_gen.GENERATING_DONE_MSG },
        .{ .key = "cancelling", .text = puzzle_gen.GENERATING_CANCELLING_MSG },
        .{ .key = "fast_strip", .text = puzzle_gen.FAST_STRIP_MSG },
        .{ .key = "dig_hole", .text = puzzle_gen.DIG_HOLE_MSG },
    });
}

/// Core's dialog and status text keyed by constant name, so JS tests compare against core rather than copies.
pub fn writeCoreTextJson(out: OutBuffer) !void {
    try writeTextTableJson(out, &.{
        .{ .key = "DEFAULT_SAVE_FILE", .text = save_defaults.DEFAULT_SAVE_FILE },
        .{ .key = "UNSAVED_FILE_LABEL", .text = save_defaults.UNSAVED_FILE_LABEL },
        .{ .key = "GAME_INFO_UNSAVED_TEXT", .text = game_info.UNSAVED_TEXT },
        .{ .key = "ERROR_TITLE", .text = flow.step.ERROR_TITLE },
        .{ .key = "OK_LABEL", .text = flow.step.OK_LABEL },
        .{ .key = "SAVED_TO_FMT", .text = file_policy.SAVED_TO_FMT },
        .{ .key = "WRITE_CANCELLED_MSG", .text = file_policy.WRITE_CANCELLED_MSG },
        .{ .key = "REPLACE_CONFIRM_TITLE", .text = file_policy.REPLACE_CONFIRM_TITLE },
        .{ .key = "REPLACE_CONFIRM_FMT", .text = file_policy.REPLACE_CONFIRM_FMT },
        .{ .key = "REPLACE_CONFIRM_OK_LABEL", .text = file_policy.REPLACE_CONFIRM_OK_LABEL },
        .{ .key = "REPLACE_CONFIRM_CANCEL_LABEL", .text = file_policy.REPLACE_CONFIRM_CANCEL_LABEL },
        .{ .key = "SAVE_FAILED_MSG", .text = flow.save.SAVE_FAILED_MSG },
        .{ .key = "RESTORE_FAILED_FMT", .text = flow.startup.RESTORE_FAILED_FMT },
        .{ .key = "SETTINGS_REFUSED_MSG", .text = flow_forget.Refusal.settings_unreadable.sentence() },
        .{ .key = "SETTINGS_WRITE_FAILED_MSG", .text = flow_forget.Refusal.settings_unwritable.sentence() },
        .{ .key = "WRITTEN_SETTINGS_REFUSED_MSG", .text = flow.save.WRITTEN_SETTINGS_REFUSED_MSG },
        .{ .key = "WRITTEN_SETTINGS_WRITE_FAILED_MSG", .text = flow.save.WRITTEN_SETTINGS_WRITE_FAILED_MSG },
        .{ .key = "FORGET_FAILED_MSG", .text = flow_forget.FAILED_MSG },
        .{ .key = "UNEXPECTED_INPUT_MSG", .text = flow.step.UNEXPECTED_INPUT_MSG },
        .{ .key = "GENERATE_FAILED_MSG", .text = flow.step.GENERATE_FAILED_MSG },
        .{ .key = "IMPORT_FAILED_MSG", .text = flow_command.IMPORT_FAILED_MSG },
        .{ .key = "PASTE_FAILED_MSG", .text = flow_command.PASTE_FAILED_MSG },
        .{ .key = "LOAD_ENDED_STATUS", .text = flow_command.LOAD_ENDED_STATUS },
        .{ .key = "WIN_TITLE", .text = flow_command.WIN_TITLE },
        .{ .key = "WIN_TEXT", .text = flow_command.WIN_TEXT },
        .{ .key = "NOT_SAVED_TITLE", .text = flow_discard.NOT_SAVED_TITLE },
        .{ .key = "NOT_SAVED_TEXT", .text = flow_discard.NOT_SAVED_TEXT },
        .{ .key = "NOT_SAVED_DONT_SAVE_LABEL", .text = flow_discard.DONT_SAVE_LABEL },
        .{ .key = "NOT_SAVED_SAVE_LABEL", .text = flow_discard.SAVE_LABEL },
        .{ .key = "PERSIST_FAILED_MSG", .text = flow_config.PERSIST_FAILED_MSG },
        .{ .key = "UNKNOWN_FIELD_MSG", .text = config_table.UNKNOWN_FIELD_MSG },
        .{ .key = "BAD_VALUE_MSG", .text = config_table.BAD_VALUE_MSG },
        .{ .key = "EXPORTED_TO_FMT", .text = flow_export.EXPORTED_TO_FMT },
        .{ .key = "EXPORT_FAILED_MSG", .text = flow_export.EXPORT_FAILED_MSG },
        .{ .key = "COPIED_MSG", .text = flow_export.COPIED_MSG },
        .{ .key = "COPY_FAILED_MSG", .text = flow_export.COPY_FAILED_MSG },
        .{ .key = "IDLE_STARTUP_STATUS", .text = startup_policy.IDLE_STARTUP_STATUS },
        .{ .key = "NEW_GAME_STARTED_MSG", .text = game_engine.NEW_GAME_STARTED_MSG },
        .{ .key = "RESTORE_SOLVED_TITLE", .text = startup_policy.RESTORE_SOLVED_TITLE },
        .{ .key = "RESTORE_SOLVED_PROMPT", .text = startup_policy.RESTORE_SOLVED_PROMPT },
        .{ .key = "RESTORE_SOLVED_OK_LABEL", .text = startup_policy.RESTORE_SOLVED_OK_LABEL },
        .{ .key = "RESTORE_SOLVED_CANCEL_LABEL", .text = startup_policy.RESTORE_SOLVED_CANCEL_LABEL },
        // What a command did to the board: the sentences a page draws for a move, a mark and their undo.
        .{ .key = "FILLED_FMT", .text = game_engine.FILLED_FMT },
        // Why a hint says a cell takes a digit.
        .{ .key = "HINT_NAKED_SINGLE_FMT", .text = hint_command.NAKED_SINGLE_FMT },
        .{ .key = "HINT_HIDDEN_ROW_FMT", .text = hint_command.HIDDEN_ROW_FMT },
        .{ .key = "HINT_HIDDEN_COL_FMT", .text = hint_command.HIDDEN_COL_FMT },
        .{ .key = "HINT_HIDDEN_BOX_FMT", .text = hint_command.HIDDEN_BOX_FMT },
        .{ .key = "HINT_SOLVE_FMT", .text = hint_command.SOLVE_FMT },
        .{ .key = "CLEARED_FMT", .text = game_engine.CLEARED_FMT },
        .{ .key = "MARKED_FMT", .text = game_engine.MARKED_FMT },
        .{ .key = "UNDID_MOVE_FMT", .text = game_engine.UNDID_MOVE_FMT },
        .{ .key = "OPENED_FMT", .text = game_engine.OPENED_FMT },
        .{ .key = "PASTED_MSG", .text = game_engine.PASTED_MSG },
        .{ .key = "PUZZLE_LENGTH_MSG", .text = game_engine.PUZZLE_LENGTH_MSG },
        .{ .key = "PUZZLE_CELL_MSG", .text = game_engine.PUZZLE_CELL_MSG },
        .{ .key = "BOOKMARK_SET_FMT", .text = bookmark_command.BOOKMARK_SET_FMT },
        .{ .key = "REWOUND_FMT", .text = bookmark_command.REWOUND_FMT },
        // The words of a cell's spoken label (the label itself travels in the snapshot).
        .{ .key = "CELL_GIVEN_TEXT", .text = cell_label.GIVEN_TEXT },
        .{ .key = "CELL_CONFLICT_TEXT", .text = cell_label.CONFLICT_TEXT },
        .{ .key = "CELL_CANDIDATES_PREFIX", .text = cell_label.CANDIDATES_PREFIX },
    });
}

pub fn writeLegendJson(out: OutBuffer, legend: legend_mod.Legend) !void {
    var mutable = out;
    out.reset();
    var jw: JsonWriter = undefined;
    JsonWriter.init(&mutable, &jw);
    try writeLegendTo(&jw.writer, legend);
    try std.Io.Writer.flush(&jw.writer);
}

fn writeLegendTo(w: *std.Io.Writer, legend: legend_mod.Legend) !void {
    try std.Io.Writer.print(
        w,
        "{{\"fill\":{any},\"clear\":{any},\"hint\":{any},\"quit\":{any},\"undo\":{any},\"redo\":{any},\"rewind\":{any},\"save\":{any},\"open\":{any},\"new\":{any},\"import\":{any},\"export\":{any},\"copy\":{any},\"paste\":{any},\"save_as\":{any},\"solve\":{any},\"game_info\":{any}}}",
        .{
            legend.fill,
            legend.clear,
            legend.hint,
            legend.quit,
            legend.undo,
            legend.redo,
            legend.rewind,
            legend.save,
            legend.open,
            legend.new,
            legend.import,
            legend.@"export",
            legend.copy,
            legend.paste,
            legend.save_as,
            legend.solve,
            legend.game_info,
        },
    );
}

/// The player's Config as JSON, in `config.json`'s shape (`getConfig`).
pub fn writeConfigJson(out: OutBuffer, cfg: config.Config) !void {
    var mutable = out;
    out.reset();
    var jw: JsonWriter = undefined;
    JsonWriter.init(&mutable, &jw);
    try config_store.writeConfigJson(&jw.writer, cfg);
    try std.Io.Writer.flush(&jw.writer);
}

/// Core's step table as JSON (`getStepTable`): `{steps}`, one `{step, method, arg, answer}` per step the
/// handler interface covers. The page checks its handlers against it and dispatches those steps through it.
pub fn writeStepTableJson(out: OutBuffer) !void {
    var mutable = out;
    out.reset();
    var jw: JsonWriter = undefined;
    JsonWriter.init(&mutable, &jw);
    var s: std.json.Stringify = .{ .writer = &jw.writer };
    try s.beginObject();
    try s.objectField("steps");
    try s.beginArray();
    for (flow.step_handler.METHODS) |m| {
        try s.beginObject();
        try s.objectField("step");
        try s.write(m.step);
        try s.objectField("method");
        try s.write(m.name);
        try s.objectField("arg");
        try s.write(@tagName(m.arg));
        try s.objectField("answer");
        try s.write(@tagName(m.answer));
        try s.endObject();
    }
    try s.endArray();
    try s.endObject();
    try std.Io.Writer.flush(&jw.writer);
}

/// Writes `icon` as `{id, shapes}`, or null when the row has none.
fn writeIcon(s: *std.json.Stringify, icon: ?Icon) !void {
    const drawn = icon orelse return s.write(null);
    try s.beginObject();
    try s.objectField("id");
    try s.write(drawn.id);
    try s.objectField("shapes");
    try s.write(drawn.shapes);
    try s.endObject();
}

/// Writes a face's fields into the open object `s`: `label`, `icon`, `aria`, `help` (null when the face has none).
fn writeFaceFields(s: *std.json.Stringify, face: Face) !void {
    try s.objectField("label");
    try s.write(face.label);
    try s.objectField("icon");
    try writeIcon(s, face.icon);
    try s.objectField("aria");
    try s.write(face.aria);
    try s.objectField("help");
    try s.write(face.help);
}

/// One row of the command table JSON: `key` names the row, `typed` is null for a row nobody types.
fn writeCommandRow(s: *std.json.Stringify, key: []const u8, typed: ?[]const u8, face: Face) !void {
    try s.beginObject();
    try s.objectField("tag");
    try s.write(key);
    try s.objectField("typed");
    try s.write(typed);
    try writeFaceFields(s, face);
    try s.endObject();
}

/// Core's command table as JSON (`getCommandTable`): `{rows}`, one `{tag, typed, label, icon, aria, help}`
/// per command row, then per menu-only entry (`typed` null); `tag` is `menu` for the terminal's tagless Menu word.
pub fn writeCommandTableJson(out: OutBuffer) !void {
    var mutable = out;
    out.reset();
    var jw: JsonWriter = undefined;
    JsonWriter.init(&mutable, &jw);
    var s: std.json.Stringify = .{ .writer = &jw.writer };
    try s.beginObject();
    try s.objectField("rows");
    try s.beginArray();
    for (command.Commands ++ command.SessionCommands) |entry| {
        const key = if (entry.tag) |tag| @tagName(tag) else "menu";
        try writeCommandRow(&s, key, entry.typed(), entry.face);
    }
    for (command.MenuOnly) |entry| try writeCommandRow(&s, entry.key, null, entry.face);
    try s.endArray();
    try s.endObject();
    try std.Io.Writer.flush(&jw.writer);
}

/// Core's config table as JSON (`getConfigTable`): `{on, off, rows}` — the words for an on/off value,
/// then one row per saved field in Settings order, `{field, label, icon, aria, help, choices}`
/// (`choices` null for on/off).
pub fn writeConfigTableJson(out: OutBuffer) !void {
    var mutable = out;
    out.reset();
    var jw: JsonWriter = undefined;
    JsonWriter.init(&mutable, &jw);
    var s: std.json.Stringify = .{ .writer = &jw.writer };
    try s.beginObject();
    try s.objectField("on");
    try s.write(config_table.ON_LABEL);
    try s.objectField("off");
    try s.write(config_table.OFF_LABEL);
    try s.objectField("rows");
    try s.beginArray();
    for (config_table.rows) |row| {
        try s.beginObject();
        try s.objectField("field");
        try s.write(row.field);
        try writeFaceFields(&s, row.face);
        try s.objectField("choices");
        switch (row.kind) {
            .on_off => try s.write(null),
            .choices => |choices| try s.write(choices),
        }
        try s.endObject();
    }
    try s.endArray();
    try s.endObject();
    try std.Io.Writer.flush(&jw.writer);
}

/// What the generation worker asks for: the difficulty, the log level it runs at and its entropy.
pub const GenRequest = struct {
    difficulty: config.Difficulty,
    log_level: logger.Severity,
    seed: u32,
};

/// Parse a `generatePuzzle` request; choices are named as in `config.json`.
pub fn parseGenRequest(json_text: []const u8) !GenRequest {
    const parsed = try std.json.parseFromSlice(GenRequest, std.heap.page_allocator, json_text, .{});
    defer parsed.deinit();
    return parsed.value;
}

/// Writes the snapshot JSON of `frame` (`getState`).
pub fn writeStateJson(out: OutBuffer, frame: frame_mod.Frame) !void {
    var mutable = out;
    out.reset();
    var jw: JsonWriter = undefined;
    JsonWriter.init(&mutable, &jw);
    try wire.writeGameSnapshotJson(&jw.writer, wire.GameSnapshot.fromFrame(frame));
    try std.Io.Writer.flush(&jw.writer);
}

/// The session's current file as JSON (`getCurrentTarget`): the `SaveHandle` in its wire shape
/// (`{locator, is_default, scheme[, uri]}`), or `null` when the session has no current file.
pub fn writeCurrentTargetJson(out: OutBuffer, target: ?SaveHandle) !void {
    var mutable = out;
    out.reset();
    var jw: JsonWriter = undefined;
    JsonWriter.init(&mutable, &jw);
    try std.json.Stringify.value(target, .{}, &jw.writer);
    try std.Io.Writer.flush(&jw.writer);
}

test "parseAction fill maps row col digit" {
    const cmd = try parseAction("{\"action\":\"fill\",\"row\":2,\"col\":0,\"digit\":3}");
    switch (cmd) {
        .fill => |f| {
            try std.testing.expectEqual(@as(u4, 2), f.row);
            try std.testing.expectEqual(@as(u4, 0), f.col);
            try std.testing.expectEqual(cell.CellValue.three, f.digit);
        },
        else => return error.TestFailed,
    }
}

test "parseAction rejects unknown action" {
    const result = parseAction("{\"action\":\"xyzzy\"}");
    try std.testing.expectError(error.UnknownAction, result);
}

test "parseAction hint maps optional row col" {
    const bare = try parseAction("{\"action\":\"hint\"}");
    try std.testing.expect(bare == .hint);
    try std.testing.expect(bare.hint.row == null and bare.hint.col == null);

    const targeted = try parseAction("{\"action\":\"hint\",\"row\":2,\"col\":4}");
    try std.testing.expect(targeted == .hint);
    try std.testing.expectEqual(@as(?u4, 2), targeted.hint.row);
    try std.testing.expectEqual(@as(?u4, 4), targeted.hint.col);

    const d1 = try parseAction("{\"action\":\"hint\",\"row\":0,\"col\":3}");
    try std.testing.expectEqual(@as(?u4, 0), d1.hint.row);
    try std.testing.expectEqual(@as(?u4, 3), d1.hint.col);
}

test "parseAction writes carry no path; core chooses the name" {
    try std.testing.expect((try parseAction("{\"action\":\"save\"}")).save.path == null);
    try std.testing.expect((try parseAction("{\"action\":\"save_as\"}")).save_as.path == null);
    try std.testing.expect((try parseAction("{\"action\":\"export\"}")).@"export".path == null);
    try std.testing.expect((try parseAction("{\"action\":\"copy\"}")) == .copy);
}

test "parseAction open carries the path the host holds, else none; import has no path" {
    try std.testing.expect((try parseAction("{\"action\":\"open\"}")).open.path == null);
    const received = (try parseAction("{\"action\":\"open\",\"path\":\"content://p/a.sud\"}")).open.path.?;
    try std.testing.expectEqualStrings("content://p/a.sud", received);
    const overlong: [OPEN_PATH_CAP + 1]u8 = @splat('x');
    const too_long = "{\"action\":\"open\",\"path\":\"" ++ overlong ++ "\"}";
    try std.testing.expectError(error.TextTooLong, parseAction(too_long));
}

test "parseAction loads carry no line; new takes an optional difficulty" {
    try std.testing.expect((try parseAction("{\"action\":\"import\"}")).import.path == null);
    try std.testing.expect((try parseAction("{\"action\":\"paste\"}")).paste.line == null);
    try std.testing.expect((try parseAction("{\"action\":\"new\"}")).new.difficulty == null);
    try std.testing.expectEqual(config.Difficulty.hard, (try parseAction("{\"action\":\"new\",\"difficulty\":\"hard\"}")).new.difficulty.?);
    try std.testing.expectError(error.InvalidDifficulty, parseAction("{\"action\":\"new\",\"difficulty\":\"wild\"}"));
}

test "parseAction solve maps to solve" {
    const cmd = try parseAction("{\"action\":\"solve\"}");
    try std.testing.expect(cmd == .solve);
}

test "parseAction bookmark and rewind carry no fields" {
    try std.testing.expect(try parseAction("{\"action\":\"bookmark\"}") == .bookmark);
    try std.testing.expect(try parseAction("{\"action\":\"rewind\"}") == .rewind);
}

test "writeLegendJson carries the rewind flag" {
    var buf: [512]u8 = undefined;
    var len: u32 = 0;
    const out: OutBuffer = .{ .buf = &buf, .len = &len };
    try writeLegendJson(out, .{
        .fill = true,
        .clear = true,
        .quit = true,
        .undo = true,
        .redo = false,
        .rewind = true,
        .menu = true,
        .save = true,
        .open = true,
        .new = true,
        .save_as = true,
    });
    const json = out.finishJson();
    try std.testing.expect(std.mem.indexOf(u8, json, "\"rewind\":true") != null);
}

test "writeEventJson ok embeds state snapshot" {
    var engine = try game_engine.GameEngine.init(@import("../core/puzzle_gen/mod.zig").PuzzleGen.default(), @import("../core/config.zig").Config.default());
    defer engine.deinit();
    _ = engine.exec(.{ .fill = .{ .row = 0, .col = 2, .digit = .seven } });

    var buf: [16384]u8 = undefined;
    var len: u32 = 0;
    const out: OutBuffer = .{ .buf = &buf, .len = &len };
    const undone = engine.exec(.{ .undo = {} });
    try writeEventJson(out, undone, &engine, config.Config.default());

    const json = out.finishJson();
    try std.testing.expect(std.mem.indexOf(u8, json, "\"ok\":true") != null);
    try std.testing.expect(std.mem.indexOf(u8, json, "\"state\"") != null);
}

test "parseAction hilight_digit carries its cell; navigate carries a cell, a move or neither" {
    const lit = (try parseAction("{\"action\":\"hilight_digit\",\"row\":2,\"col\":5}")).hilight_digit;
    try std.testing.expectEqual(@as(u4, 2), lit.row);
    try std.testing.expectEqual(@as(u4, 5), lit.col);
    try std.testing.expectError(error.MissingField, parseAction("{\"action\":\"hilight_digit\",\"row\":2}"));
    const away = (try parseAction("{\"action\":\"navigate\"}")).navigate;
    try std.testing.expect(away == .none);
    const on = (try parseAction("{\"action\":\"navigate\",\"row\":1,\"col\":7}")).navigate;
    try std.testing.expectEqual(@as(u4, 7), on.cell.col);
    try std.testing.expectError(error.MissingField, parseAction("{\"action\":\"navigate\",\"row\":1}"));
}

test "writeEventJson says whether the command hilighted a digit" {
    var engine = try game_engine.GameEngine.init(puzzle_gen.PuzzleGen.default(), config.Config.default());
    defer engine.deinit();
    var buf: [16384]u8 = undefined;
    var len: u32 = 0;
    const out: OutBuffer = .{ .buf = &buf, .len = &len };
    const lit = engine.exec(.{ .hilight_digit = .{ .row = 0, .col = 0 } });
    try writeEventJson(out, lit, &engine, config.Config.default());
    try std.testing.expect(std.mem.indexOf(u8, out.finishJson(), "\"hilighted\":true") != null);
    const cleared = engine.exec(.{ .navigate = .{ .none = {} } });
    try writeEventJson(out, cleared, &engine, config.Config.default());
    try std.testing.expect(std.mem.indexOf(u8, out.finishJson(), "\"hilighted\":false") != null);
}

test "parseAction set_config carries the field and a bool or a choice name" {
    const region = (try parseAction("{\"action\":\"set_config\",\"field\":\"show_region\",\"value\":true}")).set_config;
    try std.testing.expectEqualStrings("show_region", region.field);
    try std.testing.expect(region.value.on);
    const theme = (try parseAction("{\"action\":\"set_config\",\"field\":\"theme\",\"value\":\"light\"}")).set_config;
    try std.testing.expectEqualStrings("theme", theme.field);
    try std.testing.expectEqualStrings("light", theme.value.choice);
    try std.testing.expect(try parseAction("{\"action\":\"toggle_pencil_mode\"}") == .toggle_pencil_mode);
    try std.testing.expectError(error.MissingField, parseAction("{\"action\":\"set_config\",\"field\":\"theme\"}"));
    try std.testing.expectError(error.InvalidValue, parseAction("{\"action\":\"set_config\",\"field\":\"theme\",\"value\":3}"));
}

test "the step table JSON lists every step the handler interface covers" {
    var buf: [4096]u8 = undefined;
    var len: u32 = 0;
    const out: OutBuffer = .{ .buf = &buf, .len = &len };
    try writeStepTableJson(out);
    const parsed = try std.json.parseFromSlice(std.json.Value, std.testing.allocator, out.finishJson(), .{});
    defer parsed.deinit();
    const entries = parsed.value.object.get("steps").?.array.items;
    try std.testing.expectEqual(flow.step_handler.METHODS.len, entries.len);
    for (flow.step_handler.METHODS, entries) |want, got| {
        try std.testing.expectEqualStrings(want.step, got.object.get("step").?.string);
        try std.testing.expectEqualStrings(want.name, got.object.get("method").?.string);
        try std.testing.expectEqualStrings(@tagName(want.arg), got.object.get("arg").?.string);
        try std.testing.expectEqualStrings(@tagName(want.answer), got.object.get("answer").?.string);
    }
}

test "the config table JSON lists every row with its label and choices" {
    var buf: [2048]u8 = undefined;
    var len: u32 = 0;
    const out: OutBuffer = .{ .buf = &buf, .len = &len };
    try writeConfigTableJson(out);
    const json = out.finishJson();
    const parsed = try std.json.parseFromSlice(std.json.Value, std.testing.allocator, json, .{});
    defer parsed.deinit();
    try std.testing.expectEqualStrings(config_table.ON_LABEL, parsed.value.object.get("on").?.string);
    const rows = parsed.value.object.get("rows").?.array.items;
    try std.testing.expectEqual(config_table.rows.len, rows.len);
    for (config_table.rows, rows) |want, got| {
        try std.testing.expectEqualStrings(want.field, got.object.get("field").?.string);
        try std.testing.expectEqualStrings(want.label(), got.object.get("label").?.string);
        const choices = got.object.get("choices").?;
        switch (want.kind) {
            .on_off => try std.testing.expect(choices == .null),
            .choices => |c| try std.testing.expectEqualStrings(c[0].name, choices.array.items[0].object.get("name").?.string),
        }
    }
}

test "the command table JSON lists every command row with its typed word, label and icon" {
    var buf: [16384]u8 = undefined;
    var len: u32 = 0;
    const out: OutBuffer = .{ .buf = &buf, .len = &len };
    try writeCommandTableJson(out);
    const parsed = try std.json.parseFromSlice(std.json.Value, std.testing.allocator, out.finishJson(), .{});
    defer parsed.deinit();
    const rows = parsed.value.object.get("rows").?.array.items;
    try std.testing.expectEqual(command.Commands.len + command.SessionCommands.len + command.MenuOnly.len, rows.len);
    var saw_clear = false;
    for (rows) |row| {
        if (!std.mem.eql(u8, row.object.get("tag").?.string, "clear")) continue;
        saw_clear = true;
        try std.testing.expectEqualStrings("Clear", row.object.get("label").?.string);
        const icon = row.object.get("icon").?.object;
        try std.testing.expectEqualStrings("eraser", icon.get("id").?.string);
        try std.testing.expect(icon.get("shapes").?.string.len > 0);
        try std.testing.expectEqualStrings("Clear selected cell", row.object.get("aria").?.string);
    }
    try std.testing.expect(saw_clear);
}

test "the test-only Config field crosses the wire: in the table, set by set_config, written and read back" {
    const field = "test_probe";
    var buf: [2048]u8 = undefined;
    var len: u32 = 0;
    const out: OutBuffer = .{ .buf = &buf, .len = &len };
    try writeConfigTableJson(out);
    try std.testing.expect(std.mem.indexOf(u8, out.finishJson(), "\"field\":\"" ++ field ++ "\"") != null);

    var cfg = config.Config.default();
    try config_table.apply(&cfg, (try parseAction("{\"action\":\"set_config\",\"field\":\"" ++ field ++ "\",\"value\":true}")).set_config);
    len = 0;
    try writeConfigJson(out, cfg);
    const json = out.finishJson();
    try std.testing.expect(std.mem.indexOf(u8, json, "\"" ++ field ++ "\":true") != null);

    var read_back = config.Config.default();
    try config_store.applyConfigJson(std.testing.allocator, &read_back, json);
    try std.testing.expect(read_back.test_probe);
}

test "writeCurrentTargetJson writes the session's target as the wire carries it, null when none" {
    var buf: [256]u8 = undefined;
    var len: u32 = 0;
    const out: OutBuffer = .{ .buf = &buf, .len = &len };

    try writeCurrentTargetJson(out, null);
    try std.testing.expectEqualStrings("null", out.finishJson());

    len = 0;
    const picked = SaveHandle.other("picked.sud");
    try writeCurrentTargetJson(out, picked);
    const expected = "{\"locator\":\"picked.sud\",\"is_default\":false,\"scheme\":\"path\"}";
    try std.testing.expectEqualStrings(expected, out.finishJson());
}

test "parseGenRequest reads the difficulty and log level by name" {
    const req = try parseGenRequest("{\"difficulty\":\"hard\",\"log_level\":\"warn\",\"seed\":7}");
    try std.testing.expectEqual(config.Difficulty.hard, req.difficulty);
    try std.testing.expectEqual(logger.Severity.warn, req.log_level);
    try std.testing.expectEqual(@as(u32, 7), req.seed);
}

test "writeConfigJson writes the Config as config.json does: bools, choices by name" {
    var buf: [512]u8 = undefined;
    var len: u32 = 0;
    const out: OutBuffer = .{ .buf = &buf, .len = &len };
    var cfg = config.Config.default();
    cfg.difficulty = .medium;
    cfg.show_region = true;
    try writeConfigJson(out, cfg);
    const json = out.finishJson();
    try std.testing.expect(std.mem.indexOf(u8, json, "\"difficulty\":\"medium\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, json, "\"log_level\":\"info\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, json, "\"show_region\":true") != null);
    try std.testing.expect(std.mem.indexOf(u8, json, "renderers") == null);
}

const ErrorWire = struct {
    ok: bool,
    @"error": []const u8,
};

const OkLineWire = struct {
    ok: bool,
    line: []const u8,
};

const OkEventWire = struct {
    ok: bool,
    is_quit: bool,
    msg: ?[]const u8 = null,
};

test "writeSystemErrorJson emits parseable system error" {
    var buf: [64]u8 = undefined;
    var len: u32 = 0;
    const out: OutBuffer = .{ .buf = &buf, .len = &len };
    writeSystemErrorJson(out);

    const parsed = try std.json.parseFromSlice(ErrorWire, std.testing.allocator, out.finishJson(), .{});
    defer parsed.deinit();
    try std.testing.expect(!parsed.value.ok);
    try std.testing.expectEqualStrings("system", parsed.value.@"error");
}

test "writeErrorJson failure leaves room for system fallback json" {
    var buf: [32]u8 = undefined;
    var len: u32 = 0;
    const out: OutBuffer = .{ .buf = &buf, .len = &len };
    try std.testing.expectError(error.WriteFailed, writeErrorJson(
        out,
        "this message cannot fit in thirty two bytes of json output",
    ));
    writeSystemErrorJson(out);

    const parsed = try std.json.parseFromSlice(ErrorWire, std.testing.allocator, out.finishJson(), .{});
    defer parsed.deinit();
    try std.testing.expect(!parsed.value.ok);
    try std.testing.expectEqualStrings("system", parsed.value.@"error");
}

test "writeOkLineJson emits parseable puzzle line" {
    var buf: [256]u8 = undefined;
    var len: u32 = 0;
    const out: OutBuffer = .{ .buf = &buf, .len = &len };
    const line = "003020600900305001001806400008102900700000008006708200002609500800203009005010300";
    try writeOkLineJson(out, line);

    const parsed = try std.json.parseFromSlice(OkLineWire, std.testing.allocator, out.finishJson(), .{});
    defer parsed.deinit();
    try std.testing.expect(parsed.value.ok);
    try std.testing.expectEqualStrings(line, parsed.value.line);
}

test "writeErrorJson escapes quotes and newlines" {
    var buf: [512]u8 = undefined;
    var len: u32 = 0;
    const out: OutBuffer = .{ .buf = &buf, .len = &len };
    try writeErrorJson(out, "say \"hello\"\nline2");

    const parsed = try std.json.parseFromSlice(ErrorWire, std.testing.allocator, out.finishJson(), .{});
    defer parsed.deinit();
    try std.testing.expect(!parsed.value.ok);
    try std.testing.expectEqualStrings("say \"hello\"\nline2", parsed.value.@"error");
}

test "writeEventJson error_msg escapes special characters" {
    var engine = try game_engine.GameEngine.init(puzzle_gen.PuzzleGen.default(), config.Config.default());
    defer engine.deinit();
    var buf: [512]u8 = undefined;
    var len: u32 = 0;
    const out: OutBuffer = .{ .buf = &buf, .len = &len };
    try writeEventJson(out, .{ .error_msg = "bad \"input\"\nretry" }, &engine, config.Config.default());

    const parsed = try std.json.parseFromSlice(ErrorWire, std.testing.allocator, out.finishJson(), .{});
    defer parsed.deinit();
    try std.testing.expect(!parsed.value.ok);
    try std.testing.expectEqualStrings("bad \"input\"\nretry", parsed.value.@"error");
}

test "writeEventJson ok msg escapes special characters" {
    var engine = try game_engine.GameEngine.init(@import("../core/puzzle_gen/mod.zig").PuzzleGen.default(), @import("../core/config.zig").Config.default());
    defer engine.deinit();

    var buf: [16384]u8 = undefined;
    var len: u32 = 0;
    const out: OutBuffer = .{ .buf = &buf, .len = &len };
    const ev = event_mod.Event{ .ok = .{
        .board_view = engine.eventBoard(),
        .is_quit = false,
        .status = game_engine.Status.set("saved \"game\"\nok"),
    } };
    try writeEventJson(out, ev, &engine, config.Config.default());

    const parsed = try std.json.parseFromSlice(OkEventWire, std.testing.allocator, out.finishJson(), .{
        .ignore_unknown_fields = true,
    });
    defer parsed.deinit();
    try std.testing.expect(parsed.value.ok);
    try std.testing.expectEqualStrings("saved \"game\"\nok", parsed.value.msg.?);
}

const AboutWire = struct {
    name: []const u8,
    version: []const u8,
    commit: []const u8,
    build_date: []const u8,
    copyright: []const u8,
    licence: []const u8,
    summary: []const u8,
    logo: []const []const u8,
};

test "writeAboutJson exposes product metadata" {
    var buf: [1024]u8 = undefined;
    var len: u32 = 0;
    const out: OutBuffer = .{ .buf = &buf, .len = &len };
    try writeAboutJson(out, true);

    const parsed = try std.json.parseFromSlice(AboutWire, std.testing.allocator, out.finishJson(), .{});
    defer parsed.deinit();
    const info = about.get(true);
    try std.testing.expectEqualStrings(info.name, parsed.value.name);
    try std.testing.expectEqualStrings(info.version, parsed.value.version);
    try std.testing.expectEqualStrings(info.commit, parsed.value.commit);
    try std.testing.expectEqualStrings(info.build_date, parsed.value.build_date);
    try std.testing.expectEqualStrings(info.copyright, parsed.value.copyright);
    try std.testing.expectEqualStrings(info.licence, parsed.value.licence);
    try std.testing.expectEqualStrings(info.summary, parsed.value.summary);
    try std.testing.expect(parsed.value.logo.len > 0);
}

test "writeLegendJson reflects undo availability" {
    var buf: [512]u8 = undefined;
    var len: u32 = 0;
    const out: OutBuffer = .{ .buf = &buf, .len = &len };
    try writeLegendJson(out, .{
        .fill = true,
        .clear = true,
        .quit = true,
        .undo = false,
        .redo = false,
        .menu = true,
        .save = true,
        .open = true,
        .new = true,
        .save_as = true,
    });
    const json = out.finishJson();
    try std.testing.expect(std.mem.indexOf(u8, json, "\"undo\":false") != null);
}

test "writeLegendJson maps Legend export flag to wire export key" {
    var buf: [512]u8 = undefined;
    var len: u32 = 0;
    const out: OutBuffer = .{ .buf = &buf, .len = &len };
    try writeLegendJson(out, .{
        .fill = true,
        .clear = true,
        .quit = true,
        .undo = false,
        .redo = false,
        .menu = true,
        .save = true,
        .open = true,
        .new = true,
        .@"export" = true,
        .save_as = true,
    });
    const json = out.finishJson();
    const wire_key = legend_mod.wire_export_json_key;
    try std.testing.expectEqualStrings("export", wire_key);
    try std.testing.expect(std.mem.indexOf(u8, json, "\"export\":true") != null);
}

test "writeLegendJson includes paste flag" {
    var buf: [512]u8 = undefined;
    var len: u32 = 0;
    const out: OutBuffer = .{ .buf = &buf, .len = &len };
    try writeLegendJson(out, .{
        .fill = true,
        .clear = true,
        .quit = true,
        .undo = false,
        .redo = false,
        .menu = true,
        .save = true,
        .open = true,
        .new = true,
        .paste = true,
        .save_as = true,
    });
    const json = out.finishJson();
    try std.testing.expect(std.mem.indexOf(u8, json, "\"paste\":true") != null);
}

test "flow start parses each web flow" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try std.testing.expectError(error.UnknownFlow, parseFlowStart(a, "{\"flow\":\"save\",\"path\":\"game.sud\"}"));
    try std.testing.expectError(error.UnknownFlow, parseFlowStart(a, "{\"flow\":\"autosave\"}"));
    try std.testing.expectError(error.UnknownFlow, parseFlowStart(a, "{\"flow\":\"autosave_flush\"}"));
    try std.testing.expect((try parseFlowStart(a, "{\"flow\":\"startup\"}")).startup == null);
    const startup_json = "{\"flow\":\"startup\",\"path\":\"/current-file\",\"target\":{\"locator\":\"g.sud\",\"is_default\":true}}";
    const startup = (try parseFlowStart(a, startup_json)).startup.?;
    try std.testing.expectEqualStrings("/current-file", startup.path);
    try std.testing.expectEqualStrings("g.sud", startup.target.locator);
    try std.testing.expect(startup.target.is_default);
    try std.testing.expectError(error.MissingField, parseFlowStart(a, "{\"flow\":\"startup\",\"path\":\"/current-file\"}"));
    try std.testing.expectError(error.UnknownFlow, parseFlowStart(a, "{\"flow\":\"copy\"}"));
    try std.testing.expectError(error.UnknownFlow, parseFlowStart(a, "{\"flow\":\"nope\"}"));
}

test "flow input parses every step result" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try std.testing.expectEqual(@as(usize, 2), (try parseFlowInput(a, "{\"input\":\"pressed\",\"index\":2}")).pressed);
    const default_input = "{\"input\":\"default_target\",\"target\":{\"locator\":\"d.sud\",\"is_default\":true}}";
    const default_target = (try parseFlowInput(a, default_input)).default_target;
    try std.testing.expectEqualStrings("d.sud", default_target.locator);
    try std.testing.expect(default_target.is_default);
    try std.testing.expectError(error.MissingField, parseFlowInput(a, "{\"input\":\"default_target\",\"name\":\"d.sud\"}"));
    const hosted = "{\"input\":\"wrote\",\"ok\":true,\"name\":\"w.sud\",\"target\":{\"locator\":\"w.sud\",\"is_default\":false}}";
    const hosted_target = (try parseFlowInput(a, hosted)).wrote.ok;
    try std.testing.expect(!hosted_target.is_default);
    const bad_flag = "{\"input\":\"default_target\",\"target\":{\"is_default\":\"nope\",\"locator\":\"x\"}}";
    try std.testing.expectError(error.UnexpectedToken, parseFlowInput(a, bad_flag));
    const written = (try parseFlowInput(a, "{\"input\":\"wrote\",\"ok\":true,\"name\":\"w.sud\"}")).wrote;
    try std.testing.expectEqualStrings("w.sud", written.unbound);
    const adopted_json = "{\"kind\":\"adopted\",\"target\":{\"locator\":\"r.sud\"}}";
    const read_target = try parseReadSource(a, adopted_json);
    try std.testing.expectEqualStrings("r.sud", read_target.adopted.locator);
    const read_name = try parseReadSource(a, "{\"kind\":\"named\",\"name\":\"r.sud\"}");
    try std.testing.expectEqualStrings("r.sud", read_name.named);
    const plain = try parseReadSource(a, "{\"kind\":\"unlabelled\"}");
    try std.testing.expect(plain == .unlabelled);
    try std.testing.expectError(error.MissingField, parseReadSource(a, "{\"kind\":\"named\"}"));
    try std.testing.expectError(error.MissingField, parseReadSource(a, "{\"kind\":\"adopted\"}"));
    try std.testing.expectError(error.UnknownReadSource, parseReadSource(a, "{\"kind\":\"both\"}"));
    const not_current = (try parseFlowInput(a, "{\"input\":\"wrote\",\"ok\":false,\"written_not_current\":true,\"reason\":\"settings_unwritable\"}")).wrote.written_not_current;
    try std.testing.expectEqual(flow_forget.Refusal.settings_unwritable, not_current);
    try std.testing.expectError(error.UnknownInput, parseFlowInput(a, "{\"input\":\"wrote\",\"ok\":false,\"written_not_current\":true,\"reason\":\"no_such_cause\"}"));
    try std.testing.expectError(error.MissingField, parseFlowInput(a, "{\"input\":\"wrote\",\"ok\":false,\"written_not_current\":true}"));
    try std.testing.expect((try parseFlowInput(a, "{\"input\":\"wrote\",\"ok\":false,\"cancelled\":true}")).wrote == .cancelled);
    try std.testing.expect((try parseFlowInput(a, "{\"input\":\"wrote\",\"ok\":false,\"exists\":true}")).wrote == .exists);
    try std.testing.expectEqualStrings("boom", (try parseFlowInput(a, "{\"input\":\"wrote\",\"ok\":false,\"error\":\"boom\"}")).wrote.failed);
    try std.testing.expectEqualStrings("123", (try parseFlowInput(a, "{\"input\":\"generated\",\"ok\":true,\"line\":\"123\"}")).generated.line);
    try std.testing.expect((try parseFlowInput(a, "{\"input\":\"generated\",\"ok\":false,\"cancelled\":true}")).generated == .cancelled);
    try std.testing.expectEqualStrings("x", (try parseFlowInput(a, "{\"input\":\"generated\",\"ok\":false,\"error\":\"x\"}")).generated.failed);
    try std.testing.expect((try parseFlowInput(a, "{\"input\":\"persisted\",\"ok\":true}")).persisted == .ok);
    try std.testing.expectEqualStrings("503", (try parseFlowInput(a, "{\"input\":\"persisted\",\"ok\":false,\"error\":\"503\"}")).persisted.failed);
    try std.testing.expect((try parseFlowInput(a, "{\"input\":\"copied\",\"ok\":true}")).copied == .ok);
    try std.testing.expectEqualStrings("denied", (try parseFlowInput(a, "{\"input\":\"copied\",\"ok\":false,\"error\":\"denied\"}")).copied.failed);
    try std.testing.expect((try parseFlowInput(a, "{\"input\":\"ack\"}")) == .ack);
    try std.testing.expect((try parseFlowInput(a, "{\"input\":\"read\",\"ok\":false,\"cancelled\":true}")).read == .cancelled);
    try std.testing.expectEqualStrings("no", (try parseFlowInput(a, "{\"input\":\"read\",\"ok\":false,\"error\":\"no\"}")).read.failed);
    try std.testing.expectError(error.MissingField, parseFlowInput(a, "{\"input\":\"read\",\"ok\":true}"));
    try std.testing.expect((try parseFlowInput(a, "{\"input\":\"forgot\",\"ok\":true}")).forgot == .forgotten);
    const refused_clear = (try parseFlowInput(a, "{\"input\":\"forgot\",\"ok\":false,\"reason\":\"settings_unreadable\"}")).forgot.refused;
    try std.testing.expectEqual(flow_forget.Refusal.settings_unreadable, refused_clear);
    try std.testing.expectError(error.UnknownInput, parseFlowInput(a, "{\"input\":\"forgot\",\"ok\":false,\"reason\":\"store_said_no\"}"));
    try std.testing.expectEqualStrings("dropped", (try parseFlowInput(a, "{\"input\":\"forgot\",\"ok\":false,\"error\":\"dropped\"}")).forgot.failed);
}

test "step JSON carries the tag and its payload" {
    var buf: [16384]u8 = undefined;
    var len: u32 = 0;
    const out = OutBuffer{ .buf = &buf, .len = &len };
    try writeStepJson(out, .{ .prompt_message = .{ .type = .warning, .title = "T", .text = "Q?", .buttons = &.{ "A", "B", "C" }, .cancel = 0 } });
    try std.testing.expectEqualStrings("{\"step\":\"prompt_message\",\"type\":\"warning\",\"title\":\"T\",\"text\":\"Q?\",\"buttons\":[\"A\",\"B\",\"C\"],\"default\":2,\"dismiss\":0}", out.finishJson());
    try writeStepJson(out, .{ .prompt_message = .{ .type = .information, .title = "T", .text = "Q?", .buttons = &.{ "A", "B" } } });
    try std.testing.expectEqualStrings("{\"step\":\"prompt_message\",\"type\":\"information\",\"title\":\"T\",\"text\":\"Q?\",\"buttons\":[\"A\",\"B\"],\"default\":1,\"dismiss\":null}", out.finishJson());
    try writeStepJson(out, .{ .save_as = flow.step.GameWrite.named("a.sud", false) });
    try std.testing.expectEqualStrings("{\"step\":\"save_as\",\"target\":{\"locator\":\"a.sud\",\"is_default\":false,\"scheme\":\"path\"},\"replace\":false}", out.finishJson());
    try writeStepJson(out, .{ .autosave = flow.step.GameWrite.named("a.sud", true) });
    try std.testing.expectEqualStrings("{\"step\":\"autosave\",\"target\":{\"locator\":\"a.sud\",\"is_default\":false,\"scheme\":\"path\"},\"replace\":true}", out.finishJson());
    try writeStepJson(out, .{ .export_puzzle = "p.txt" });
    try std.testing.expectEqualStrings("{\"step\":\"export_puzzle\",\"name\":\"p.txt\"}", out.finishJson());
    var offer = flow.step.GeneratedOffer{};
    try writeStepJson(out, offer.make("p"));
    try std.testing.expect(std.mem.indexOf(u8, out.finishJson(), "\"enabled\":[\"Cancel\",\"Retry\",\"Continue\"],\"cancel\":0,\"retry\":1,\"continue\":2") != null);
    try writeStepJson(out, .copy_puzzle);
    try std.testing.expectEqualStrings("{\"step\":\"copy_puzzle\"}", out.finishJson());
    try writeStepJson(out, .done);
    try std.testing.expectEqualStrings("{\"step\":\"done\"}", out.finishJson());
    try writeStepJson(out, .{ .restore = "/current-file" });
    try std.testing.expectEqualStrings("{\"step\":\"restore\",\"path\":\"/current-file\"}", out.finishJson());
    var shown_engine = try game_engine.GameEngine.init(puzzle_gen.PuzzleGen.easy(), config.Config.default());
    defer shown_engine.deinit();
    shown_engine.setSelected(.{ .row = 1, .col = 2 });
    var shown = flow.step.showGame(&shown_engine, config.Config.default(), game_engine.Status.none, SaveHandle.other("g.sud"));
    try writeStepJson(out, shown);
    const shown_json = out.finishJson();
    try std.testing.expect(std.mem.startsWith(u8, shown_json, "{\"step\":\"show_game\",\"text\":null,\"file\":\"g.sud\",\"state\":{"));
    try std.testing.expect(std.mem.indexOf(u8, shown_json, ",\"legend\":{\"fill\":true") != null);
    try std.testing.expect(std.mem.indexOf(u8, shown_json, ",\"config\":{\"difficulty\":") != null);
    try std.testing.expect(std.mem.indexOf(u8, shown_json, "\"selected\":{\"row\":1,\"col\":2}") != null);
    shown.show_game.loaded = true;
    try writeStepJson(out, shown);
    try std.testing.expect(std.mem.endsWith(u8, out.finishJson(), ",\"loaded\":true}"));
    shown.show_game.hilighted = true;
    try writeStepJson(out, shown);
    try std.testing.expect(std.mem.endsWith(u8, out.finishJson(), ",\"hilighted\":true}"));
    shown.show_game.frame.status.life = .preserve;
    try writeStepJson(out, shown);
    try std.testing.expect(std.mem.endsWith(u8, out.finishJson(), ",\"status_life\":\"preserve\"}"));
    try writeStepJson(out, .{ .import_puzzle = null });
    try std.testing.expectEqualStrings("{\"step\":\"import_puzzle\",\"path\":null}", out.finishJson());
    try writeStepJson(out, .{ .open = "g.sud" });
    try std.testing.expectEqualStrings("{\"step\":\"open\",\"path\":\"g.sud\"}", out.finishJson());
    try writeStepJson(out, .paste_puzzle);
    try std.testing.expectEqualStrings("{\"step\":\"paste_puzzle\"}", out.finishJson());
    try writeStepJson(out, .{ .generate_game = .hard });
    try std.testing.expectEqualStrings("{\"step\":\"generate_game\",\"difficulty\":\"hard\"}", out.finishJson());
    try writeStepJson(out, .{ .forget_locator = .{ .path = "/current-file", .delete = true } });
    try std.testing.expectEqualStrings("{\"step\":\"forget_locator\",\"path\":\"/current-file\",\"delete\":true}", out.finishJson());
    var cfg = config.Config.default();
    cfg.theme = .light;
    try writeStepJson(out, .{ .persist_config = cfg });
    const json = out.finishJson();
    try std.testing.expect(std.mem.startsWith(u8, json, "{\"step\":\"persist_config\",\"config\":{\"difficulty\":"));
    try std.testing.expect(std.mem.indexOf(u8, json, "\"theme\":\"light\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, json, "current_file") == null);
}

test "a target on the wire carries its scheme and a media store uri" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const media = "{\"flow\":\"startup\",\"path\":\"/current-file\",\"target\":{\"locator\":\"g.sud\",\"is_default\":false,\"scheme\":\"media_store\",\"uri\":\"content://media/external/file/42\"}}";
    const startup = (try parseFlowStart(a, media)).startup.?;
    try std.testing.expectEqualStrings("content://media/external/file/42", startup.target.scheme.media_store);

    const path = "{\"flow\":\"startup\",\"path\":\"/current-file\",\"target\":{\"locator\":\"g.sud\",\"is_default\":false,\"scheme\":\"path\"}}";
    const path_startup = (try parseFlowStart(a, path)).startup.?;
    try std.testing.expectEqual(save_handle.Scheme.path, path_startup.target.scheme);
}

test "the core text table carries the unsaved-game question and its labels" {
    var buf: [16384]u8 = undefined;
    var len: u32 = 0;
    const out: OutBuffer = .{ .buf = &buf, .len = &len };
    try writeCoreTextJson(out);
    const json = out.finishJson();
    const expected = [_]struct { key: []const u8, text: []const u8 }{
        .{ .key = "NOT_SAVED_TITLE", .text = flow_discard.NOT_SAVED_TITLE },
        .{ .key = "NOT_SAVED_TEXT", .text = flow_discard.NOT_SAVED_TEXT },
        .{ .key = "NOT_SAVED_DONT_SAVE_LABEL", .text = flow_discard.DONT_SAVE_LABEL },
        .{ .key = "NOT_SAVED_SAVE_LABEL", .text = flow_discard.SAVE_LABEL },
        .{ .key = "UNSAVED_FILE_LABEL", .text = save_defaults.UNSAVED_FILE_LABEL },
    };
    for (expected) |entry| {
        const pair = try std.fmt.allocPrint(std.testing.allocator, "\"{s}\":\"{s}\"", .{ entry.key, entry.text });
        defer std.testing.allocator.free(pair);
        try std.testing.expect(std.mem.indexOf(u8, json, pair) != null);
    }
}

test "parseAction reads save_guard as the meta command" {
    const parsed = try parseAction("{\"action\":\"save_guard\"}");
    try std.testing.expect(parsed == .save_guard);
}

const HelpContentsWire = struct {
    focus: ?struct { id: []const u8, title: []const u8 } = null,
    sections: []const struct {
        id: []const u8,
        title: []const u8,
        entries: []const struct { id: []const u8, title: []const u8 },
    },
};

test "writeHelpContentsJson lists every section and entry of the catalog" {
    var buf: [4096]u8 = undefined;
    var len: u32 = 0;
    const out: OutBuffer = .{ .buf = &buf, .len = &len };
    try writeHelpContentsJson(out, .web, null);

    const parsed = try std.json.parseFromSlice(HelpContentsWire, std.testing.allocator, out.finishJson(), .{});
    defer parsed.deinit();
    try std.testing.expect(parsed.value.focus == null);
    const expected = help_catalog.sections(.web);
    try std.testing.expectEqual(expected.len, parsed.value.sections.len);
    for (expected, parsed.value.sections) |section, wire_section| {
        try std.testing.expectEqualStrings(section.title, wire_section.title);
        try std.testing.expectEqual(section.entries.len, wire_section.entries.len);
    }
}

test "writeHelpContentsJson lists the named control's entry first, and none for an unknown id" {
    var buf: [4096]u8 = undefined;
    var len: u32 = 0;
    const out: OutBuffer = .{ .buf = &buf, .len = &len };
    try writeHelpContentsJson(out, .web, "pencil");
    const known = try std.json.parseFromSlice(HelpContentsWire, std.testing.allocator, out.finishJson(), .{});
    defer known.deinit();
    const expected = help_catalog.findEntry(.web, "pencil").?;
    try std.testing.expectEqualStrings(expected.id, known.value.focus.?.id);
    try std.testing.expectEqualStrings(expected.title, known.value.focus.?.title);

    try writeHelpContentsJson(out, .web, "no_such_entry");
    const unknown = try std.json.parseFromSlice(HelpContentsWire, std.testing.allocator, out.finishJson(), .{});
    defer unknown.deinit();
    try std.testing.expect(unknown.value.focus == null);
}

const HelpEntryWire = struct { ok: bool, @"error": []const u8 = "", id: []const u8 = "", title: []const u8 = "", html: []const u8 = "" };

test "writeHelpEntryJson carries the entry's rendered HTML" {
    var buf: [8192]u8 = undefined;
    var len: u32 = 0;
    const out: OutBuffer = .{ .buf = &buf, .len = &len };
    try writeHelpEntryJson(out, .web, "pencil");

    const parsed = try std.json.parseFromSlice(HelpEntryWire, std.testing.allocator, out.finishJson(), .{});
    defer parsed.deinit();
    try std.testing.expect(parsed.value.ok);
    try std.testing.expectEqualStrings("Pencil", parsed.value.title);
    try std.testing.expect(std.mem.startsWith(u8, parsed.value.html, "<p>"));
}

test "writeHelpEntryJson answers ok:false for an unknown entry id" {
    var buf: [256]u8 = undefined;
    var len: u32 = 0;
    const out: OutBuffer = .{ .buf = &buf, .len = &len };
    try writeHelpEntryJson(out, .web, "nope");

    const parsed = try std.json.parseFromSlice(HelpEntryWire, std.testing.allocator, out.finishJson(), .{});
    defer parsed.deinit();
    try std.testing.expect(!parsed.value.ok);
}

test "writeHelpQueryJson answers contents and entry queries and rejects others" {
    var buf: [8192]u8 = undefined;
    var len: u32 = 0;
    const out: OutBuffer = .{ .buf = &buf, .len = &len };

    try writeHelpQueryJson(out, .web, "{\"query\":\"contents\"}");
    try std.testing.expect(std.mem.startsWith(u8, out.finishJson(), "{\"focus\":null,\"sections\":"));

    try writeHelpQueryJson(out, .web, "{\"query\":\"entry\",\"id\":\"menu_edit\"}");
    try std.testing.expect(std.mem.indexOf(u8, out.finishJson(), "\"ok\":true") != null);

    try writeHelpQueryJson(out, .web, "{\"query\":\"nope\"}");
    try std.testing.expectEqualStrings(help_bad_query_json, out.finishJson());

    try writeHelpQueryJson(out, .web, "not json");
    try std.testing.expectEqualStrings(help_bad_query_json, out.finishJson());
}

test "parseAction navigate carries a cell, or a direction with an optional unit" {
    const named = (try parseAction("{\"action\":\"navigate\",\"row\":2,\"col\":5}")).navigate.cell;
    try std.testing.expectEqual(@as(u4, 2), named.row);
    try std.testing.expectEqual(@as(u4, 5), named.col);
    const step = (try parseAction("{\"action\":\"navigate\",\"direction\":\"up\"}")).navigate.move;
    try std.testing.expectEqual(command.Direction.up, step.direction);
    try std.testing.expectEqual(command.MoveUnit.cell, step.unit);
    const jump = (try parseAction("{\"action\":\"navigate\",\"direction\":\"left\",\"unit\":\"box\"}")).navigate.move;
    try std.testing.expectEqual(command.MoveUnit.box, jump.unit);
    try std.testing.expectError(error.MissingField, parseAction("{\"action\":\"navigate\",\"row\":2}"));
    try std.testing.expectError(error.InvalidDirection, parseAction("{\"action\":\"navigate\",\"direction\":\"north\"}"));
    try std.testing.expectError(error.InvalidUnit, parseAction("{\"action\":\"navigate\",\"direction\":\"up\",\"unit\":\"row\"}"));
}
