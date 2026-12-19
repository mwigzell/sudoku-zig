// The step-handler interface: one method per step, checked at compile time for each
// implementer; `dispatch` turns a step into the call and the call's answer into the `Input`.
// `METHODS` is the one list: it drives the checks, the dispatch and the table served to the page.
const std = @import("std");
const step_mod = @import("step.zig");

const Step = step_mod.Step;
const Input = step_mod.Input;
const Wrote = step_mod.Wrote;
const Read = step_mod.Read;
const GameWrite = step_mod.GameWrite;

/// What a step hands its handler method.
pub const Arg = enum {
    /// The step's `GameWrite`.
    game_write,
    /// The step's file name.
    file_name,
    /// The step's path.
    path,
    /// The step's path, which may be absent: the player chooses the file.
    optional_path,
    /// The step's own payload, as the page receives it: the step itself.
    step,
    /// Nothing.
    none,
};

/// The `Input` a method's result becomes; the name is the `Input` tag the page sends back.
pub const Answer = enum {
    /// A write's outcome (`Wrote`).
    wrote,
    /// A read's outcome (`Read`).
    read,
    /// The index of the button the player pressed.
    pressed,
    /// The step was carried out; there is nothing to report.
    ack,
};

/// One step in the interface.
pub const StepMethod = struct {
    /// The `Step` tag, which is also the step name on the wire.
    step: []const u8,
    /// The handler method that carries it out; the page's handler uses the same name.
    name: []const u8,
    /// What the method receives.
    arg: Arg,
    /// How its result answers core.
    answer: Answer,
};

/// Every step the interface covers, in the order the table lists them.
pub const METHODS = [_]StepMethod{
    .{ .step = "save", .name = "save", .arg = .game_write, .answer = .wrote },
    .{ .step = "save_as", .name = "saveAs", .arg = .game_write, .answer = .wrote },
    .{ .step = "autosave", .name = "autosave", .arg = .game_write, .answer = .wrote },
    .{ .step = "export_puzzle", .name = "exportPuzzle", .arg = .file_name, .answer = .wrote },
    .{ .step = "reclaim_file", .name = "reclaimFile", .arg = .none, .answer = .wrote },
    .{ .step = "restore", .name = "restore", .arg = .path, .answer = .read },
    .{ .step = "open", .name = "open", .arg = .optional_path, .answer = .read },
    .{ .step = "import_puzzle", .name = "importPuzzle", .arg = .optional_path, .answer = .read },
    .{ .step = "paste_puzzle", .name = "pastePuzzle", .arg = .none, .answer = .read },
    .{ .step = "prompt_message", .name = "promptMessage", .arg = .step, .answer = .pressed },
    .{ .step = "generated_ready", .name = "generatedReady", .arg = .step, .answer = .pressed },
    .{ .step = "show_game", .name = "showGame", .arg = .step, .answer = .ack },
};

/// What a method returns for `answer`, before `dispatch` wraps it as the `Input`.
fn AnswerType(comptime answer: Answer) type {
    return switch (answer) {
        .wrote => Wrote,
        .read => Read,
        .pressed => usize,
        .ack => void,
    };
}

/// The type `H`'s method for `m` must have.
fn MethodFn(comptime H: type, comptime m: StepMethod) type {
    const Result = H.Error!AnswerType(m.answer);
    return switch (m.arg) {
        .game_write => fn (*H, GameWrite) Result,
        .file_name, .path => fn (*H, []const u8) Result,
        .optional_path => fn (*H, ?[]const u8) Result,
        .step => fn (*H, @FieldType(Step, m.step)) Result,
        .none => fn (*H) Result,
    };
}

/// Compile-time check that `H` implements the interface, so a missing or misshapen method
/// fails the build of that handler instead of a player reaching the step.
///
/// `H` declares `pub const Error` (what its methods may fail with) and, for each entry of
/// `METHODS`, a method of the type `MethodFn` gives, taking `*H` first.
pub fn requireHandler(comptime H: type) void {
    if (!@hasDecl(H, "Error")) @compileError(@typeName(H) ++ " must declare `pub const Error`");
    inline for (METHODS) |m| requireMethod(H, m.name, MethodFn(H, m));
}

/// Fails the build when `T` lacks method `name` or declares it with a type other than `Expected`.
fn requireMethod(comptime T: type, comptime name: []const u8, comptime Expected: type) void {
    if (!@hasDecl(T, name)) @compileError(@typeName(T) ++ " is missing step method `" ++ name ++ "`");
    const Actual = @TypeOf(@field(T, name));
    if (Actual != Expected) {
        @compileError(@typeName(T) ++ "." ++ name ++ " must be `" ++ @typeName(Expected) ++ "` but is `" ++ @typeName(Actual) ++ "`");
    }
}

/// The describer method for `m`: "describe" and the handler method's name, capitalised (`describeSaveAs`).
pub fn describeName(comptime m: StepMethod) []const u8 {
    return "describe" ++ &[_]u8{std.ascii.toUpper(m.name[0])} ++ m.name[1..];
}

/// The type `D`'s describer method for `m` must have: it fills `event` from the step's argument.
fn DescribeFn(comptime D: type, comptime m: StepMethod) type {
    const Result = D.Error!void;
    return switch (m.arg) {
        .game_write => fn (*D, *D.Event, GameWrite) Result,
        .file_name, .path => fn (*D, *D.Event, []const u8) Result,
        .optional_path => fn (*D, *D.Event, ?[]const u8) Result,
        .step => fn (*D, *D.Event, @FieldType(Step, m.step)) Result,
        .none => fn (*D, *D.Event) Result,
    };
}

/// Compile-time check that `D` describes every step in `METHODS`: the second interface, for a recorder
/// that writes what each step carries into its own `Event` instead of carrying the step out.
///
/// `D` declares `pub const Error` and `pub const Event`, and for each entry a method named
/// `describeName` of the type `DescribeFn` gives, taking `*D` and `*D.Event` first.
pub fn requireDescriber(comptime D: type) void {
    if (!@hasDecl(D, "Error")) @compileError(@typeName(D) ++ " must declare `pub const Error`");
    if (!@hasDecl(D, "Event")) @compileError(@typeName(D) ++ " must declare `pub const Event`");
    inline for (METHODS) |m| requireMethod(D, describeName(m), DescribeFn(D, m));
}

/// Describe `step` into `event` through `describer`. Returns false for a step the interface does not
/// cover yet (the caller's own switch still describes those).
pub fn describe(comptime D: type, describer: *D, event: *D.Event, step: Step) D.Error!bool {
    comptime requireDescriber(D);
    inline for (METHODS) |m| {
        if (std.mem.eql(u8, @tagName(step), m.step)) {
            const method = @field(D, describeName(m));
            switch (m.arg) {
                .none => try method(describer, event),
                else => try method(describer, event, @field(step, m.step)),
            }
            return true;
        }
    }
    return false;
}

/// Carry out `step` through `handler` and return the `Input` that answers it. Returns null for a
/// step the interface does not cover yet (the caller's own switch still handles those).
/// Errors are whatever `H.Error` says its methods may fail with.
pub fn dispatch(comptime H: type, handler: *H, step: Step) H.Error!?Input {
    comptime requireHandler(H);
    inline for (METHODS) |m| {
        if (std.mem.eql(u8, @tagName(step), m.step)) {
            const method = @field(H, m.name);
            const answer = switch (m.arg) {
                .none => try method(handler),
                else => try method(handler, @field(step, m.step)),
            };
            return @unionInit(Input, @tagName(m.answer), answer);
        }
    }
    return null;
}

/// A handler that records which method ran and answers each with a fixed result.
const RecordingHandler = struct {
    pub const Error = error{Never};
    called: []const u8 = "",
    written: ?GameWrite = null,

    /// Records `save`.
    pub fn save(self: *RecordingHandler, write: GameWrite) Error!Wrote {
        return self.note("save", write);
    }

    /// Records `saveAs`.
    pub fn saveAs(self: *RecordingHandler, write: GameWrite) Error!Wrote {
        return self.note("saveAs", write);
    }

    /// Records `autosave`.
    pub fn autosave(self: *RecordingHandler, write: GameWrite) Error!Wrote {
        return self.note("autosave", write);
    }

    /// Records `exportPuzzle`, answering failed with the path.
    pub fn exportPuzzle(self: *RecordingHandler, path: []const u8) Error!Wrote {
        self.called = "exportPuzzle";
        return .{ .failed = path };
    }

    /// Records `reclaimFile`.
    pub fn reclaimFile(self: *RecordingHandler) Error!Wrote {
        self.called = "reclaimFile";
        return .cancelled;
    }

    /// Records `restore`, answering failed with the path.
    pub fn restore(self: *RecordingHandler, path: []const u8) Error!Read {
        self.called = "restore";
        return .{ .failed = path };
    }

    /// Records `open`.
    pub fn open(self: *RecordingHandler, _: ?[]const u8) Error!Read {
        self.called = "open";
        return .cancelled;
    }

    /// Records `importPuzzle`.
    pub fn importPuzzle(self: *RecordingHandler, _: ?[]const u8) Error!Read {
        self.called = "importPuzzle";
        return .cancelled;
    }

    /// Records `pastePuzzle`.
    pub fn pastePuzzle(self: *RecordingHandler) Error!Read {
        self.called = "pastePuzzle";
        return .cancelled;
    }

    /// Records `promptMessage`, pressing button 1.
    pub fn promptMessage(self: *RecordingHandler, _: step_mod.PromptMessage) Error!usize {
        self.called = "promptMessage";
        return 1;
    }

    /// Records `generatedReady`, pressing button 2.
    pub fn generatedReady(self: *RecordingHandler, _: step_mod.GeneratedReady) Error!usize {
        self.called = "generatedReady";
        return 2;
    }

    /// Records `showGame`.
    pub fn showGame(self: *RecordingHandler, _: step_mod.ShowGame) Error!void {
        self.called = "showGame";
    }

    fn note(self: *RecordingHandler, name: []const u8, write: GameWrite) Wrote {
        self.called = name;
        self.written = write;
        return .cancelled;
    }
};

test "dispatch routes each step to its method and wraps the answer as its input" {
    var handler = RecordingHandler{};
    const write = GameWrite.named("a.sud", true);
    const Case = struct { step: Step, method: []const u8, input: std.meta.Tag(Input) };
    const cases = [_]Case{
        .{ .step = .{ .save = write }, .method = "save", .input = .wrote },
        .{ .step = .{ .save_as = write }, .method = "saveAs", .input = .wrote },
        .{ .step = .{ .autosave = write }, .method = "autosave", .input = .wrote },
        .{ .step = .{ .export_puzzle = "p.txt" }, .method = "exportPuzzle", .input = .wrote },
        .{ .step = .reclaim_file, .method = "reclaimFile", .input = .wrote },
        .{ .step = .{ .restore = "r.sud" }, .method = "restore", .input = .read },
        .{ .step = .{ .open = null }, .method = "open", .input = .read },
        .{ .step = .{ .import_puzzle = "p.txt" }, .method = "importPuzzle", .input = .read },
        .{ .step = .paste_puzzle, .method = "pastePuzzle", .input = .read },
        .{ .step = step_mod.promptError("e"), .method = "promptMessage", .input = .pressed },
        .{ .step = .{ .generated_ready = undefined }, .method = "generatedReady", .input = .pressed },
        // The recording handler reads nothing from the game it is shown.
        .{ .step = .{ .show_game = undefined }, .method = "showGame", .input = .ack },
    };
    for (cases) |case| {
        const input = try dispatch(RecordingHandler, &handler, case.step);
        try std.testing.expectEqual(case.input, std.meta.activeTag(input.?));
        try std.testing.expectEqualStrings(case.method, handler.called);
    }
}

/// A describer that records which method ran.
const RecordingDescriber = struct {
    pub const Error = error{Never};
    pub const Event = struct { called: []const u8 = "" };

    /// Records `describeSave`.
    pub fn describeSave(_: *RecordingDescriber, event: *Event, _: GameWrite) Error!void {
        event.called = "describeSave";
    }

    /// Records `describeSaveAs`.
    pub fn describeSaveAs(_: *RecordingDescriber, event: *Event, _: GameWrite) Error!void {
        event.called = "describeSaveAs";
    }

    /// Records `describeAutosave`.
    pub fn describeAutosave(_: *RecordingDescriber, event: *Event, _: GameWrite) Error!void {
        event.called = "describeAutosave";
    }

    /// Records `describeExportPuzzle`.
    pub fn describeExportPuzzle(_: *RecordingDescriber, event: *Event, _: []const u8) Error!void {
        event.called = "describeExportPuzzle";
    }

    /// Records `describeReclaimFile`.
    pub fn describeReclaimFile(_: *RecordingDescriber, event: *Event) Error!void {
        event.called = "describeReclaimFile";
    }

    /// Records `describeRestore`.
    pub fn describeRestore(_: *RecordingDescriber, event: *Event, _: []const u8) Error!void {
        event.called = "describeRestore";
    }

    /// Records `describeOpen`.
    pub fn describeOpen(_: *RecordingDescriber, event: *Event, _: ?[]const u8) Error!void {
        event.called = "describeOpen";
    }

    /// Records `describeImportPuzzle`.
    pub fn describeImportPuzzle(_: *RecordingDescriber, event: *Event, _: ?[]const u8) Error!void {
        event.called = "describeImportPuzzle";
    }

    /// Records `describePastePuzzle`.
    pub fn describePastePuzzle(_: *RecordingDescriber, event: *Event) Error!void {
        event.called = "describePastePuzzle";
    }

    /// Records `describePromptMessage`.
    pub fn describePromptMessage(_: *RecordingDescriber, event: *Event, _: step_mod.PromptMessage) Error!void {
        event.called = "describePromptMessage";
    }

    /// Records `describeGeneratedReady`.
    pub fn describeGeneratedReady(_: *RecordingDescriber, event: *Event, _: step_mod.GeneratedReady) Error!void {
        event.called = "describeGeneratedReady";
    }

    /// Records `describeShowGame`.
    pub fn describeShowGame(_: *RecordingDescriber, event: *Event, _: step_mod.ShowGame) Error!void {
        event.called = "describeShowGame";
    }
};

test "describe routes each step to its describer method" {
    var describer = RecordingDescriber{};
    const write = GameWrite.named("a.sud", true);
    const cases = [_]struct { step: Step, method: []const u8 }{
        .{ .step = .{ .save = write }, .method = "describeSave" },
        .{ .step = .{ .save_as = write }, .method = "describeSaveAs" },
        .{ .step = .{ .autosave = write }, .method = "describeAutosave" },
        .{ .step = .{ .export_puzzle = "p.txt" }, .method = "describeExportPuzzle" },
        .{ .step = .reclaim_file, .method = "describeReclaimFile" },
        .{ .step = .{ .restore = "r.sud" }, .method = "describeRestore" },
        .{ .step = .{ .open = null }, .method = "describeOpen" },
        .{ .step = .{ .import_puzzle = "p.txt" }, .method = "describeImportPuzzle" },
        .{ .step = .paste_puzzle, .method = "describePastePuzzle" },
        .{ .step = step_mod.promptError("e"), .method = "describePromptMessage" },
        .{ .step = .{ .generated_ready = undefined }, .method = "describeGeneratedReady" },
        .{ .step = .{ .show_game = undefined }, .method = "describeShowGame" },
    };
    for (cases) |case| {
        var event: RecordingDescriber.Event = .{};
        try std.testing.expect(try describe(RecordingDescriber, &describer, &event, case.step));
        try std.testing.expectEqualStrings(case.method, event.called);
    }
}

test "describe answers false for a step outside the interface and fills nothing" {
    var describer = RecordingDescriber{};
    var event: RecordingDescriber.Event = .{};
    try std.testing.expect(!try describe(RecordingDescriber, &describer, &event, .done));
    try std.testing.expectEqualStrings("", event.called);
}

test "dispatch passes the write to the method unchanged" {
    var handler = RecordingHandler{};
    const write = GameWrite.named("a.sud", true);
    _ = try dispatch(RecordingHandler, &handler, .{ .save_as = write });
    try std.testing.expectEqualDeep(write, handler.written.?);
}

test "dispatch answers null for a step outside the interface and calls nothing" {
    var handler = RecordingHandler{};
    const input = try dispatch(RecordingHandler, &handler, .done);
    try std.testing.expect(input == null);
    try std.testing.expectEqualStrings("", handler.called);
}
