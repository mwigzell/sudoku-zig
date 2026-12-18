// The step-handler interface: one method per step, checked at compile time for each
// implementer; `dispatch` turns a step into the call and the call's answer into the `Input`.
// `METHODS` is the one list: it drives the checks, the dispatch and the table served to the page.
const std = @import("std");
const step_mod = @import("step.zig");

const Step = step_mod.Step;
const Input = step_mod.Input;
const Wrote = step_mod.Wrote;
const GameWrite = step_mod.GameWrite;

/// What a step hands its handler method.
pub const Arg = enum {
    /// The step's `GameWrite`.
    game_write,
    /// The step's file name.
    file_name,
    /// Nothing.
    none,
};

/// The `Input` a method's result becomes; the name is the `Input` tag the page sends back.
pub const Answer = enum { wrote };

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
};

/// What a method returns for `answer`, before `dispatch` wraps it as the `Input`.
fn AnswerType(comptime answer: Answer) type {
    return switch (answer) {
        .wrote => Wrote,
    };
}

/// The type `H`'s method for `m` must have.
fn MethodFn(comptime H: type, comptime m: StepMethod) type {
    const Result = H.Error!AnswerType(m.answer);
    return switch (m.arg) {
        .game_write => fn (*H, GameWrite) Result,
        .file_name => fn (*H, []const u8) Result,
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
    inline for (METHODS) |m| {
        if (!@hasDecl(H, m.name)) @compileError(@typeName(H) ++ " is missing step handler method `" ++ m.name ++ "`");
        const Expected = MethodFn(H, m);
        const Actual = @TypeOf(@field(H, m.name));
        if (Actual != Expected) {
            @compileError(@typeName(H) ++ "." ++ m.name ++ " must be `" ++ @typeName(Expected) ++ "` but is `" ++ @typeName(Actual) ++ "`");
        }
    }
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
                .game_write, .file_name => try method(handler, @field(step, m.step)),
                .none => try method(handler),
            };
            return @unionInit(Input, @tagName(m.answer), answer);
        }
    }
    return null;
}

/// A handler that records which method ran and answers each with a fixed `Wrote`.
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

    fn note(self: *RecordingHandler, name: []const u8, write: GameWrite) Wrote {
        self.called = name;
        self.written = write;
        return .cancelled;
    }
};

test "dispatch routes each write step to its method and wraps the answer as wrote" {
    var handler = RecordingHandler{};
    const write = GameWrite.named("a.sud", true);
    const cases = [_]struct { step: Step, method: []const u8 }{
        .{ .step = .{ .save = write }, .method = "save" },
        .{ .step = .{ .save_as = write }, .method = "saveAs" },
        .{ .step = .{ .autosave = write }, .method = "autosave" },
        .{ .step = .{ .export_puzzle = "p.txt" }, .method = "exportPuzzle" },
        .{ .step = .reclaim_file, .method = "reclaimFile" },
    };
    for (cases) |case| {
        const input = try dispatch(RecordingHandler, &handler, case.step);
        try std.testing.expect(input.? == .wrote);
        try std.testing.expectEqualStrings(case.method, handler.called);
    }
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
