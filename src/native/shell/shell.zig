// Sudoku facade: owns the command loop — prompt, parse, dispatch to the
// game engine, and render each resulting event back through the renderer.
const std = @import("std");
const facade_mod = @import("../../core/renderer/facade.zig");
const snapshot_mod = @import("../../core/snapshot.zig");
const styler = @import("../ascii/styler.zig");
const game_engine = @import("../../core/engine/game_engine.zig");
const file_transport = @import("file_transport.zig");
const config = @import("../../core/config.zig");
const config_table = @import("../../core/config_table.zig");
const puzzle_gen = @import("../../core/puzzle_gen/mod.zig");
const command = @import("../../core/command.zig");
const game_info = @import("../../core/game_info.zig");
const startup_policy = @import("../../core/startup/policy.zig");
const startup_engine = @import("../../core/startup/engine.zig");
const startup_config = @import("../../core/startup/config.zig");
const file_policy = @import("../../core/file_policy.zig");
const flow_mod = @import("../../core/flow/mod.zig");
const save_handle = @import("../../core/save_handle.zig");
const SaveHandle = save_handle.SaveHandle;
const legend = @import("../../core/renderer/legend.zig");

const host_mod = @import("../host.zig");
const gen_progress = @import("gen_progress.zig");
const storage_mod = @import("storage.zig");
const clipboard_mod = @import("clipboard.zig");
const replace_question = @import("replace_question.zig");
const logger = @import("../../core/logger.zig");

const log = logger.Logger(.shell);

pub const Error = error{ System, UnsupportedRenderer, NoFallbackConfigured };
/// `Error` under a name the nested step handler can use without shadowing it.
const StepError = Error;

const NAME_TOO_LONG_REASON: []const u8 = "save as: the file name is too long";
const CLIPBOARD_EMPTY_REASON: []const u8 = "paste: nothing was copied";

/// Where a `generate_game` step gets its puzzle: production runs the in-process generator, a parity run stages
/// the cancelled and failed answers the real generator cannot produce.
pub const Generator = struct {
    /// Passed back to `run`; the staged generator keeps its scenario here.
    ctx: ?*anyopaque = null,
    /// Answer one `generate_game` step for `difficulty`.
    run: *const fn (ctx: ?*anyopaque, difficulty: puzzle_gen.Difficulty) flow_mod.step.Generated = generateInProcess,
};

/// The production generator: always a puzzle, since `generateForPlay` retries until it finds one.
fn generateInProcess(_: ?*anyopaque, difficulty: puzzle_gen.Difficulty) flow_mod.step.Generated {
    return .{ .line = puzzle_gen.PuzzleGen.generate(difficulty) };
}

/// One running game: engine, Config and file session side by side, plus the renderer; each entry shows the game, then turns it.
pub const Sudoku = struct {
    engine: game_engine.GameEngine,
    /// The player's Config; the command flow changes it and hands the engine its fields.
    cfg: config.Config,
    renderer: facade_mod.Facade,
    storage: storage_mod.Storage,
    out: *std.Io.Writer,
    file_session: flow_mod.FileSession = .{},
    /// Copy's slot, read by Paste; a parity run presets it the way web sets its clipboard text.
    clipboard: clipboard_mod.Clipboard = clipboard_mod.Clipboard.init(std.heap.page_allocator),
    /// Answers `generate_game`; replaced by the parity run.
    generator: Generator = .{},
    /// The one flow in progress; terminal step text points into it until the next flow starts.
    flow: flow_mod.Flow = undefined,
    /// Sees every step core issues and this shell's answer; the parity tests record transcripts with it.
    step_observer: ?StepObserver = null,

    /// Called once per step: with the answer before core takes it, or with null for the step that ends the flow.
    pub const StepObserver = struct {
        ctx: *anyopaque,
        onStep: *const fn (ctx: *anyopaque, step: flow_mod.Step, answer: ?flow_mod.Input) void,
    };

    /// Assemble a fresh game from the shared user-choices, a renderer facade,
    /// and the file transport arm the deployment selected.
    pub fn init(
        cfg: config.Config,
        facade: facade_mod.Facade,
        transport: file_transport.FileTransport,
        out: *std.Io.Writer,
        config_persist: ?storage_mod.ConfigPersist,
    ) Error!@This() {
        // Startup policy owns if/when puzzle generation occurs.
        var renderer_facade = facade;
        puzzle_gen.PuzzleGen.setPlayProgress(gen_progress.playProgressToFacade, @ptrCast(&renderer_facade));
        defer puzzle_gen.PuzzleGen.setPlayProgress(null, null);
        var sudoku = @This(){
            .cfg = cfg,
            .renderer = facade,
            .storage = .{ .transport = transport, .config_persist = config_persist },
            .out = out,
            .engine = try startup_engine.initEngineFromStartup(cfg),
        };
        const current = sudoku.storage.loadSaveHandle(std.heap.page_allocator);
        defer if (current) |t| t.deinit(std.heap.page_allocator);
        sudoku.file_session.setSaveHandle(current);
        return sudoku;
    }

    /// The terminal's handlers for the steps in core's interface: the shell's storage and typed-name prompts.
    const NativeSteps = struct {
        shell: *Sudoku,
        /// Room for the name a write reports back; owned by `runFlow`.
        scratch: []u8,
        /// The bytes a `restore` read, until `release`.
        read_bytes: ?[]u8 = null,
        /// The file an `open` or `import_puzzle` read, until `release`.
        opened: ?storage_mod.ReadResult = null,

        pub const Error = StepError;

        /// `save`: the bound or default file.
        pub fn save(self: *NativeSteps, write: flow_mod.step.GameWrite) StepError!flow_mod.Wrote {
            return self.shell.storage.saveGame(&self.shell.engine, write, self.scratch);
        }

        /// `save_as`: the player types the file name, as a picker would choose it.
        pub fn saveAs(self: *NativeSteps, write: flow_mod.step.GameWrite) StepError!flow_mod.Wrote {
            return self.shell.saveAsNamed(write, self.scratch);
        }

        /// `autosave`: the bound or default file, never asking.
        pub fn autosave(self: *NativeSteps, write: flow_mod.step.GameWrite) StepError!flow_mod.Wrote {
            return self.shell.storage.saveGame(&self.shell.engine, write, self.scratch);
        }

        /// `export_puzzle`: the player types the file name; core's suggestion is not used.
        pub fn exportPuzzle(self: *NativeSteps, _: []const u8) StepError!flow_mod.Wrote {
            return self.shell.exportNamed(self.scratch);
        }

        /// `restore`: read the path core named; the bytes stay owned until `release`.
        pub fn restore(self: *NativeSteps, path: []const u8) StepError!flow_mod.step.Read {
            const read = self.shell.storage.restore(path, self.scratch);
            if (read == .file) self.read_bytes = @constCast(read.file.bytes);
            return read;
        }

        /// `open`: the terminal has no picker, so read the path the command named or the player types.
        pub fn open(self: *NativeSteps, path: ?[]const u8) StepError!flow_mod.step.Read {
            const typed = try self.shell.typedPath(path, flow_mod.ask_text.OPEN_PROMPT);
            const name = typed orelse return .cancelled;
            return self.shell.storage.open(name, self.scratch, &self.opened);
        }

        /// `import_puzzle`: read the path the command named or the player types, as `open` does.
        pub fn importPuzzle(self: *NativeSteps, path: ?[]const u8) StepError!flow_mod.step.Read {
            const typed = try self.shell.typedPath(path, flow_mod.ask_text.IMPORT_PROMPT);
            const name = typed orelse return .cancelled;
            return self.shell.storage.importPuzzle(name, self.scratch, &self.opened);
        }

        /// `paste_puzzle`: the puzzle Copy stored, or a failure when nothing was copied.
        pub fn pastePuzzle(self: *NativeSteps) StepError!flow_mod.step.Read {
            return self.shell.pasteFromSlot();
        }

        /// `prompt_message`: the renderer shows it and reports the button pressed.
        pub fn promptMessage(self: *NativeSteps, prompt: flow_mod.PromptMessage) StepError!usize {
            return self.shell.renderer.promptMessage(prompt);
        }

        /// `generated_ready`: the terminal has no Generating modal, so core's offer is a prompt, and the
        /// button pressed is mapped to the dialog's answer.
        pub fn generatedReady(self: *NativeSteps, _: flow_mod.step.GeneratedReady) StepError!usize {
            const index = try self.shell.renderer.promptMessage(flow_mod.step.GeneratedReady.prompt());
            return flow_mod.step.GeneratedReady.answerFor(index);
        }

        /// `show_game`: draw what core reports.
        pub fn showGame(self: *NativeSteps, game: flow_mod.step.ShowGame) StepError!void {
            try self.shell.showStep(game);
        }

        /// `show_help`: the terminal shows the contents, listing the entry core names first.
        pub fn showHelp(self: *NativeSteps, focus: ?[]const u8) StepError!void {
            try self.shell.renderer.showHelp(focus);
        }

        /// `show_game_info`: core's sentences as an information prompt; its one button returns to the board.
        pub fn showGameInfo(self: *NativeSteps, text: []const u8) StepError!void {
            _ = try self.shell.renderer.promptMessage(game_info.prompt(text));
        }

        /// `resolve_default_target`: the default file the terminal writes to.
        pub fn resolveDefaultTarget(self: *NativeSteps) StepError!SaveHandle {
            return self.shell.storage.resolveDefaultTarget(self.scratch);
        }

        /// `generate_game`: generate in process.
        pub fn generateGame(self: *NativeSteps, difficulty: puzzle_gen.Difficulty) StepError!flow_mod.step.Generated {
            return self.shell.generate(difficulty);
        }

        /// `forget_locator`: clear the stored current file through storage.
        pub fn forgetLocator(self: *NativeSteps, forget: flow_mod.step.ForgetLocator) StepError!flow_mod.step.Forgot {
            return self.shell.storage.forgetLocator(forget);
        }

        /// `persist_config`: store the Config through storage.
        pub fn persistConfig(self: *NativeSteps, cfg: config.Config) StepError!flow_mod.step.Outcome {
            return self.shell.storage.persistConfig(cfg);
        }

        /// `copy_puzzle`: the terminal prints the puzzle.
        pub fn copyPuzzle(self: *NativeSteps) StepError!flow_mod.step.Outcome {
            return self.shell.printPuzzle();
        }

        /// Free what the last read step left; core has taken its answer by the time this runs.
        fn release(self: *NativeSteps) void {
            const transport = self.shell.storage.transport;
            if (self.read_bytes) |bytes| transport.free(transport.context, bytes);
            if (self.opened) |read| {
                transport.free(transport.context, read.resolved);
                transport.free(transport.context, read.bytes);
            }
            self.read_bytes = null;
            self.opened = null;
        }
    };

    /// Drive `self.flow` to its terminal step, carrying out each step on this platform.
    fn runFlow(self: *@This()) Error!flow_mod.Step {
        var scratch: [flow_mod.file_session.MAX_NAME_LEN]u8 = undefined;
        var steps = NativeSteps{ .shell = self, .scratch = &scratch };
        var step = self.flow.next(.start);
        while (true) {
            defer steps.release();
            // A step that ends the flow answers null: the observer sees it and the flow is over.
            const dispatched = try flow_mod.step_handler.dispatch(NativeSteps, &steps, step);
            const input = dispatched orelse {
                if (self.step_observer) |o| o.onStep(o.ctx, step, null);
                return step;
            };
            if (self.step_observer) |o| o.onStep(o.ctx, step, input);
            step = self.flow.next(input);
        }
    }

    /// The file name a read step works on: the one the command carried, else what the player types
    /// at `prompt`. Null means the player gave none, which cancels the read.
    fn typedPath(self: *@This(), path: ?[]const u8, prompt: []const u8) Error!?[]const u8 {
        if (path) |given| return given;
        return self.renderer.askText(prompt);
    }

    /// Carry out a `save_as` step the way a picker does: the player names the file, and is asked
    /// before a file already there is replaced. Core's suggested target is not used; an empty name cancels.
    fn saveAsNamed(self: *@This(), write: flow_mod.step.GameWrite, scratch: []u8) Error!flow_mod.Wrote {
        const typed = try self.renderer.askText(flow_mod.ask_text.SAVE_AS_PROMPT) orelse return .cancelled;
        const first = self.storage.saveGame(&self.engine, flow_mod.step.GameWrite.named(typed, write.replace), scratch);
        if (first != .exists) return first;
        var text_buf: [flow_mod.file_session.MAX_NAME_LEN + 128]u8 = undefined;
        const prompt = replace_question.forFile(&text_buf, typed) orelse return .{ .failed = NAME_TOO_LONG_REASON };
        const pressed = try self.renderer.promptMessage(prompt);
        if (pressed != flow_mod.step.QUESTION_OK) return .cancelled;
        return self.storage.saveGame(&self.engine, flow_mod.step.GameWrite.named(typed, true), scratch);
    }

    /// Carry out an `export_puzzle` step the way a picker does: the player names the file; an empty name cancels.
    fn exportNamed(self: *@This(), scratch: []u8) Error!flow_mod.Wrote {
        const typed = try self.renderer.askText(flow_mod.ask_text.EXPORT_PROMPT) orelse return .cancelled;
        return self.storage.exportPuzzle(&self.engine, typed, scratch);
    }

    /// Carry out a `generate_game` step, reporting progress through the renderer.
    fn generate(self: *@This(), difficulty: puzzle_gen.Difficulty) flow_mod.step.Generated {
        puzzle_gen.PuzzleGen.setPlayProgress(gen_progress.playProgressToFacade, @ptrCast(&self.renderer));
        defer puzzle_gen.PuzzleGen.setPlayProgress(null, null);
        return self.generator.run(self.generator.ctx, difficulty);
    }

    /// Carry out a `paste_puzzle` step: the puzzle Copy stored, or a failure when nothing was copied.
    fn pasteFromSlot(self: *@This()) flow_mod.step.Read {
        const text = self.clipboard.get() orelse return .{ .failed = CLIPBOARD_EMPTY_REASON };
        return .{ .file = .{ .bytes = text } };
    }

    /// Carry out a `copy_puzzle` step: store the puzzle in the slot Paste reads, and print it too.
    fn printPuzzle(self: *@This()) flow_mod.step.Outcome {
        const line = self.engine.toPuzzle();
        self.clipboard.set(&line) catch |err| return .{ .failed = @errorName(err) };
        self.out.writeAll(&line) catch |err| return .{ .failed = @errorName(err) };
        self.out.writeAll("\n") catch |err| return .{ .failed = @errorName(err) };
        return .ok;
    }

    /// Run one player command through the core command flow.
    fn runCommandFlow(self: *@This(), cmd: command.Command) Error!void {
        self.flow = .{ .command = flow_mod.CommandFlow.init(&self.engine, &self.file_session, &self.cfg, cmd) };
        switch (try self.runFlow()) {
            .show_status => |text| try self.showGameWithStatus(text),
            else => {},
        }
    }

    /// Carry out a `show_game` step: draw what core reports.
    /// A loaded game's file is also remembered for the next launch; a store that refuses that
    /// pointer write is shown core's sentence, since the next launch will not reopen the game.
    fn showStep(self: *@This(), game: flow_mod.step.ShowGame) Error!void {
        const not_remembered: ?[]const u8 = blk: {
            if (!game.loaded) break :blk null;
            const file = game.file orelse break :blk null;
            break :blk switch (self.storage.persistCurrentFile(file)) {
                .ok => null,
                .refused => |reason| flow_mod.command.loadedNotRememberedMsg(reason),
                // Not a settings repair: the game still shows, and the store's error name is recorded
                // here because no sentence would be true of it.
                .failed => |reason| logged: {
                    log.err("could not remember {s}: {s}", .{ file.locator, reason });
                    break :logged null;
                },
            };
        };
        // The sentence takes the status slot: what the player loses at the next launch matters more
        // than the load's own words.
        if (not_remembered) |text| return self.showGameWithStatus(text);
        try self.renderer.render(game.snapshot.withFile(game.file));
    }

    /// The snapshot of the engine's game as it stands, labelled with the file the session is bound to.
    fn currentSnapshot(self: *@This(), status: game_engine.Status) facade_mod.GameSnapshot {
        const snapshot = snapshot_mod.build(&self.engine, self.cfg, status);
        return snapshot.withFile(self.file_session.saveHandle());
    }

    /// Dispatch one engine event to the renderer; returns true when the loop should end.
    /// `.ok.status` rides the status slot (null shows none); `.error_msg` is core's error prompt.
    fn handleEvent(self: *@This(), event: game_engine.Event) Error!bool {
        switch (event) {
            .ok => |ev| {
                if (ev.is_quit) return true;
                try self.renderer.render(self.currentSnapshot(ev.status));
                return false;
            },
            .error_msg => |msg| {
                _ = try self.renderer.promptMessage(flow_mod.step.makeErrorPrompt(msg));
                return false;
            },
        }
    }

    /// Handle one parsed result. Returns true when the command loop should end.
    fn handleResult(self: *@This(), result: command.ParseCommandResult) Error!bool {
        switch (result) {
            .error_msg => |msg| {
                _ = try self.handleEvent(game_engine.Event{ .error_msg = msg });
                return false;
            },
            // Back from the Menu: draw the game as it is, keeping the status line.
            .menu => {
                try self.showGameWithStatus(self.engine.durableStatus());
                return false;
            },
            // AutoPencil is the Settings row's flip, sent as the same set_config the web pad sends.
            .auto_pencil => {
                const flip = config_table.toggle(self.cfg, config_table.row("auto_pencil"));
                try self.runCommandFlow(.{ .set_config = flip });
                return false;
            },
            .valid => |cmd| {
                try self.runCommandFlow(cmd);
                // Quit's flow ends only once core's guard let it go: saved, or Don't save.
                if (cmd == .quit) return try self.handleEvent(self.engine.exec(cmd));
                return false;
            },
        }
    }

    /// One command, end to end: getCommandInput → parse/dispatch → render.
    /// Return: true when the command signals session over (quit);
    /// error: input failed at the facade (renderer-level errors are already
    /// folded to error.System one level down) or dispatch/render failed.
    pub fn turn(self: *@This()) Error!bool {
        const avail = self.engine.getLegend(self.cfg.auto_save);
        var names: [command.Commands.len][]const u8 = undefined;
        const count = avail.getNames(&names);
        const result = self.renderer.getCommandInput(names[0..count], self.cfg) catch return error.System;
        return try self.handleResult(result);
    }

    /// The first screen: the current board + legend.
    pub fn showGame(self: *@This()) Error!void {
        return self.showGameWithStatus(null);
    }

    /// First-screen render variant that allows a startup status line.
    pub fn showGameWithStatus(self: *@This(), status_msg: ?[]const u8) Error!void {
        try self.renderer.render(self.currentSnapshot(game_engine.Status.set(status_msg)));
    }

    /// Run the shared startup flow: restore `current_file`, start a new game, or show the idle board.
    pub fn runStartupFlow(self: *@This(), remembered: ?SaveHandle) Error!void {
        const current: ?flow_mod.startup.CurrentFile = if (remembered) |target| .{
            .path = target.locator,
            .current = target,
        } else null;
        self.flow = .{ .startup = flow_mod.StartupFlow.init(&self.engine, &self.file_session, &self.cfg, current) };
        switch (try self.runFlow()) {
            // A refused forget ends startup on core's sentence, the same line the web host answers with.
            .show_status => |text| try self.showGameWithStatus(text),
            else => {},
        }
    }

    /// Release the engine and native transport session state.
    pub fn deinit(self: *@This()) void {
        self.engine.deinit();
        self.clipboard.deinit();
        file_transport.NativeTransport.deinitSession();
    }
};

const board = @import("../../core/board/board.zig");
const cell = @import("../../core/board/cell.zig");
const styler_t = @import("../ascii/styler.zig");
const ascii_renderer = @import("../ascii/renderer.zig");
const menuPick = @import("../ascii/menu_entry.zig").menuPick;

const config_store = @import("../../core/config_store.zig");
const save_defaults = @import("../../core/save_defaults.zig");
const discard_guard = @import("../../core/flow/discard_guard.zig");

/// Scripted renderer: feeds preset commands and yes/no answers, records what the shell showed.
const DeterministicFacade = struct {
    steps: []const command.ParseCommandResult,
    idx: usize = 0,
    render_calls: usize = 0,
    legend_calls: usize = 0,
    error_calls: usize = 0,
    help_shown: usize = 0,
    replace_prompts: usize = 0,
    last_render_msg: ?[]const u8 = null,
    last_legend: ?legend.Legend = null,
    replace_answers: []const bool = &[_]bool{},
    replace_idx: usize = 0,
    /// What the player types at each text question, in order; a null answers nothing (cancel).
    text_answers: []const ?[]const u8 = &.{},
    text_idx: usize = 0,
    /// The prompts the shell asked text questions with, last one.
    last_text_prompt: ?[]const u8 = null,

    /// Renderer seam backed by this scripted facade.
    pub fn asFacade(self: *@This()) facade_mod.Facade {
        return facade_mod.Make(@This()).make(self);
    }

    /// Records render calls from Sudoku.handleEvent for deterministic branch tests.
    pub fn render(self: *@This(), snapshot: facade_mod.GameSnapshot) !void {
        self.render_calls += 1;
        self.last_render_msg = snapshot.status().text;
        // The legend rides in the snapshot, so every draw refreshes it.
        self.legend_calls += 1;
        self.last_legend = snapshot.legend();
    }

    /// Records prompts: a one-button prompt is an acknowledged error, more buttons a question
    /// answered from the scripted yes/no answers (yes when they run out).
    pub fn promptMessage(self: *@This(), prompt: flow_mod.PromptMessage) !usize {
        if (prompt.buttons.len == 1) {
            self.error_calls += 1;
            return 0;
        }
        // Quit on an unsaved game asks first; these tests are about other questions, so it is Don't save.
        if (std.mem.eql(u8, prompt.text, discard_guard.NOT_SAVED_TEXT)) return discard_guard.Answer.dont_save.index();
        self.replace_prompts += 1;
        var yes = true;
        if (self.replace_idx < self.replace_answers.len) {
            yes = self.replace_answers[self.replace_idx];
            self.replace_idx += 1;
        }
        return if (yes) prompt.defaultAnswer() else prompt.dismissAnswer() orelse 0;
    }

    /// Records that Help was shown; the scripted player reads nothing there.
    pub fn showHelp(self: *@This(), _: ?[]const u8) !void {
        self.help_shown += 1;
    }

    /// Records the prompt and answers from the scripted text answers (nothing once they run out).
    pub fn askText(self: *@This(), prompt: []const u8) !?[]const u8 {
        self.last_text_prompt = prompt;
        if (self.text_idx >= self.text_answers.len) return null;
        defer self.text_idx += 1;
        return self.text_answers[self.text_idx];
    }

    /// Feeds pre-scripted command results into Sudoku.turn for deterministic flow tests.
    pub fn getCommandInput(
        self: *@This(),
        _: []const []const u8,
        _: config.Config,
    ) !command.ParseCommandResult {
        if (self.idx >= self.steps.len) return .{ .valid = .{ .quit = {} } };
        const step = self.steps[self.idx];
        self.idx += 1;
        return step;
    }

    /// No-op progress sink for deterministic tests that do not assert gen progress output.
    pub fn reportGenProgress(_: *@This(), _: puzzle_gen.GenProgressEvent) !void {}

    /// No-op lifecycle hook to satisfy the Facade contract in tests.
    pub fn deinit(_: *@This()) void {}
};

const MemoryTransport = @import("../../test/support/memory_transport.zig").MemoryTransport;

test "backing out of the Menu draws the game again and changes nothing" {
    const steps = [_]command.ParseCommandResult{
        .{ .valid = .{ .fill = .{ .row = 2, .col = 0, .digit = .seven } } },
        .menu,
    };
    var facade_impl = DeterministicFacade{ .steps = &steps };
    var transport_impl = MemoryTransport.init(std.testing.allocator);
    defer transport_impl.deinit();
    var out = std.Io.Writer.Allocating.init(std.testing.allocator);
    defer out.deinit();
    var app = try Sudoku.init(config.Config.default(), facade_impl.asFacade(), transport_impl.asTransport(), &out.writer, null);
    defer app.deinit();

    _ = try app.turn();
    const renders_before = facade_impl.render_calls;
    const history_before = app.engine.state.history.count();
    _ = try app.turn();
    try std.testing.expectEqual(renders_before + 1, facade_impl.render_calls);
    try std.testing.expectEqual(history_before, app.engine.state.history.count());
}

test "typing AutoPencil flips the Auto Pencil setting through set_config, each time" {
    const steps = [_]command.ParseCommandResult{ .auto_pencil, .auto_pencil };
    var facade_impl = DeterministicFacade{ .steps = &steps };
    var transport_impl = MemoryTransport.init(std.testing.allocator);
    defer transport_impl.deinit();
    var out = std.Io.Writer.Allocating.init(std.testing.allocator);
    defer out.deinit();
    var cfg = config.Config.default();
    cfg.auto_pencil = true;
    var app = try Sudoku.init(cfg, facade_impl.asFacade(), transport_impl.asTransport(), &out.writer, null);
    defer app.deinit();

    _ = try app.turn();
    try std.testing.expect(!app.cfg.auto_pencil);
    _ = try app.turn();
    try std.testing.expect(app.cfg.auto_pencil);
}

/// Runs `cmd` with no path through a scripted shell whose player answers nothing at the text question;
/// returns the prompt the shell asked with, after checking the board and errors are untouched.
fn expectCancelledAsk(cmd: command.Command) ![]const u8 {
    const steps = [_]command.ParseCommandResult{.{ .valid = cmd }};
    var facade_impl = DeterministicFacade{ .steps = &steps, .text_answers = &.{null} };
    var transport_impl = MemoryTransport.init(std.testing.allocator);
    defer transport_impl.deinit();
    var out = std.Io.Writer.Allocating.init(std.testing.allocator);
    defer out.deinit();
    var app = try Sudoku.init(config.Config.default(), facade_impl.asFacade(), transport_impl.asTransport(), &out.writer, null);
    defer app.deinit();
    const before = app.engine.toPuzzle();

    _ = try app.turn();

    try std.testing.expectEqualSlices(u8, &before, &app.engine.toPuzzle());
    try std.testing.expectEqual(@as(usize, 0), facade_impl.error_calls);
    return facade_impl.last_text_prompt.?;
}

test "open without a path asks core's prompt; an empty answer cancels and leaves the board" {
    const asked = try expectCancelledAsk(.{ .open = .{ .path = null } });
    try std.testing.expectEqualStrings(flow_mod.ask_text.OPEN_PROMPT, asked);
}

test "import without a path asks core's prompt; an empty answer cancels and leaves the board" {
    const asked = try expectCancelledAsk(.{ .import = .{ .path = null } });
    try std.testing.expectEqualStrings(flow_mod.ask_text.IMPORT_PROMPT, asked);
}

/// One scripted turn of `cmd`, run with `slot` preloaded in the clipboard; the check sees the app and what it drew.
fn runWithSlot(cmd: command.Command, slot: ?[]const u8, check: *const fn (*Sudoku, *DeterministicFacade, []const u8) anyerror!void) !void {
    const steps = [_]command.ParseCommandResult{.{ .valid = cmd }};
    var facade_impl = DeterministicFacade{ .steps = &steps };
    var transport_impl = MemoryTransport.init(std.testing.allocator);
    defer transport_impl.deinit();
    var out = std.Io.Writer.Allocating.init(std.testing.allocator);
    defer out.deinit();
    var app = try Sudoku.init(config.Config.default(), facade_impl.asFacade(), transport_impl.asTransport(), &out.writer, null);
    defer app.deinit();
    app.clipboard = clipboard_mod.Clipboard.init(std.testing.allocator);
    if (slot) |text| try app.clipboard.set(text);

    _ = try app.turn();

    try check(&app, &facade_impl, out.writer.buffered());
}

const SLOT_PUZZLE = "003020600900305001001806400008102900700000008006708200002609500800203009005010300";

fn expectSlotHoldsBoard(app: *Sudoku, _: *DeterministicFacade, printed: []const u8) !void {
    const board_line = app.engine.toPuzzle();
    try std.testing.expectEqualStrings(&board_line, app.clipboard.get().?);
    try std.testing.expect(std.mem.indexOf(u8, printed, &board_line) != null);
}

test "copy stores the puzzle in the slot and still prints it" {
    try runWithSlot(.{ .copy = {} }, null, expectSlotHoldsBoard);
}

fn expectBoardIsSlotPuzzle(app: *Sudoku, facade_impl: *DeterministicFacade, _: []const u8) !void {
    try std.testing.expectEqualStrings(SLOT_PUZZLE, &app.engine.toPuzzle());
    try std.testing.expectEqual(@as(usize, 0), facade_impl.error_calls);
}

test "paste without a line loads the puzzle in the slot" {
    try runWithSlot(.{ .paste = .{ .line = null } }, SLOT_PUZZLE, expectBoardIsSlotPuzzle);
}

fn expectPasteFailedKeepsBoard(app: *Sudoku, facade_impl: *DeterministicFacade, _: []const u8) !void {
    try std.testing.expect(!std.mem.eql(u8, SLOT_PUZZLE, &app.engine.toPuzzle()));
    try std.testing.expectEqual(@as(usize, 1), facade_impl.error_calls);
    try std.testing.expect(app.clipboard.get() == null);
}

test "paste with an empty slot shows core's error and keeps the board" {
    try runWithSlot(.{ .paste = .{ .line = null } }, null, expectPasteFailedKeepsBoard);
}

/// What a scripted Save As or Export left behind.
const NamedWrite = struct {
    /// Base names of the files written, in order.
    written: []const []const u8,
    /// How many replace questions the shell asked.
    replace_prompts: usize,
    /// Errors shown.
    errors: usize,
};

/// Runs `cmd` with the player typing `typed` at the text question and answering `replace` at the
/// replace question; `existing` is a file already in the folder. Calls `check` with what happened.
fn runNamedWrite(
    cmd: command.Command,
    typed: ?[]const u8,
    replace: bool,
    existing: ?[]const u8,
    check: *const fn (NamedWrite, *MemoryTransport) anyerror!void,
) !void {
    const steps = [_]command.ParseCommandResult{.{ .valid = cmd }};
    const texts = [_]?[]const u8{typed};
    const replies = [_]bool{replace};
    var facade_impl = DeterministicFacade{ .steps = &steps, .text_answers = &texts, .replace_answers = &replies };
    var transport_impl = MemoryTransport.init(std.testing.allocator);
    defer transport_impl.deinit();
    if (existing) |name| try transport_impl.put(MemoryTransport.DIR ++ "/" ++ "other.sud", name);
    var out = std.Io.Writer.Allocating.init(std.testing.allocator);
    defer out.deinit();
    var cfg = config.Config.default();
    cfg.auto_save = false;
    var app = try Sudoku.init(cfg, facade_impl.asFacade(), transport_impl.asTransport(), &out.writer, null);
    defer app.deinit();
    const before = transport_impl.written.items.len;

    _ = try app.turn();

    var names: [4][]const u8 = undefined;
    const wrote = transport_impl.written.items[before..];
    for (wrote, 0..) |path, i| names[i] = std.fs.path.basename(path);
    const result = NamedWrite{ .written = names[0..wrote.len], .replace_prompts = facade_impl.replace_prompts, .errors = facade_impl.error_calls };
    try check(result, &transport_impl);
}

fn expectWroteOther(result: NamedWrite, _: *MemoryTransport) !void {
    try std.testing.expectEqual(@as(usize, 1), result.written.len);
    try std.testing.expectEqualStrings("other.sud", result.written[0]);
    try std.testing.expectEqual(@as(usize, 0), result.replace_prompts);
}

fn expectNothingWritten(result: NamedWrite, _: *MemoryTransport) !void {
    try std.testing.expectEqual(@as(usize, 0), result.written.len);
    try std.testing.expectEqual(@as(usize, 0), result.errors);
}

fn expectAskedThenNothingWritten(result: NamedWrite, transport: *MemoryTransport) !void {
    try expectNothingWritten(result, transport);
    try std.testing.expectEqual(@as(usize, 1), result.replace_prompts);
}

fn expectAskedThenReplaced(result: NamedWrite, _: *MemoryTransport) !void {
    try std.testing.expectEqual(@as(usize, 1), result.replace_prompts);
    try std.testing.expectEqual(@as(usize, 1), result.written.len);
    try std.testing.expectEqualStrings("other.sud", result.written[0]);
}

test "save as writes the file the player names, without asking when it is new" {
    try runNamedWrite(.{ .save_as = .{ .path = null } }, "other.sud", true, null, expectWroteOther);
}

test "save as with an empty name cancels and writes nothing" {
    try runNamedWrite(.{ .save_as = .{ .path = null } }, null, true, null, expectNothingWritten);
}

test "save as onto an existing file asks first; Replace writes it" {
    try runNamedWrite(.{ .save_as = .{ .path = null } }, "other.sud", true, "old", expectAskedThenReplaced);
}

test "save as onto an existing file asks first; Cancel writes nothing" {
    try runNamedWrite(.{ .save_as = .{ .path = null } }, "other.sud", false, "old", expectAskedThenNothingWritten);
}

test "export writes the file the player names" {
    try runNamedWrite(.{ .@"export" = .{ .path = null } }, "other.sud", true, null, expectWroteOther);
}

test "export with an empty name cancels and writes nothing" {
    try runNamedWrite(.{ .@"export" = .{ .path = null } }, null, true, null, expectNothingWritten);
}

test "new shows core's generation progress through the renderer" {
    const cfg: config.Config = .{
        .difficulty = .easy,
        .renderers = .{ .preferred = .ascii, .fallback = .ascii },
        .log_level = .info,
    };
    // The empty answer takes the Continue default on the generated-puzzle offer.
    const responses = [_][]const u8{ "m", menuPick(.new, ""), "1", "", "quit" };
    var host = host_mod.Host.createForTest(cfg, &responses);
    defer host.deinit();
    var facade = try host.facade();
    defer facade.deinit();
    const transport = file_transport.NativeTransport.make(std.testing.io);
    var sudoku_instance = try Sudoku.init(cfg, facade, transport, host.writer(), null);
    defer sudoku_instance.deinit();
    try sudoku_instance.showGame();
    while (true) if (try sudoku_instance.turn()) break;

    var want_buf: [96]u8 = undefined;
    const want = puzzle_gen.formatProgressEvent(.round, &want_buf).?;
    try std.testing.expect(std.mem.indexOf(u8, host.writer().buffered(), want) != null);
}

test "new command with auto_save enabled does not print saved-to status" {
    var cfg = config.Config.default();
    cfg.auto_save = true;
    cfg.difficulty = .hard;
    cfg.renderers.preferred = .ansi;
    cfg.renderers.fallback = .ansi;
    cfg.log_level = .info;

    const responses = [_][]const u8{
        "m",
        menuPick(.new, ""),
        "2",
        "",
        "quit",
    };
    var host = host_mod.Host.createForTest(cfg, &responses);
    defer host.deinit();
    var facade = try host.facade();
    defer facade.deinit();
    const transport = file_transport.NativeTransport.make(std.testing.io);
    var app = try Sudoku.init(cfg, facade, transport, host.writer(), null);
    defer app.deinit();

    try app.showGame();
    while (true) if (try app.turn()) break;

    const output = std.Io.Writer.buffered(&host.session.writer.mock.writer);
    try std.testing.expect(std.mem.indexOf(u8, output, "saved to:") == null);
}

test "save as to a typed path shows its saved-to status after the later flows run" {
    const io = std.testing.io;
    const tmp_path = "/tmp/sudoku_save_status_test.sud";
    defer std.Io.Dir.deleteFileAbsolute(io, tmp_path) catch {};

    const cfg = config.Config.default();
    const responses = [_][]const u8{ "m", menuPick(.save_as, ""), tmp_path ++ "\n", "quit" };
    var host = host_mod.Host.createForTest(cfg, &responses);
    defer host.deinit();
    var facade = try host.facade();
    defer facade.deinit();
    const transport = file_transport.NativeTransport.make(io);
    var app = try Sudoku.init(cfg, facade, transport, host.writer(), null);
    defer app.deinit();

    try app.showGame();
    while (true) if (try app.turn()) break;

    const output = std.Io.Writer.buffered(&host.session.writer.mock.writer);
    try std.testing.expect(std.mem.indexOf(u8, output, std.fmt.comptimePrint(file_policy.SAVED_TO_FMT, .{tmp_path})) != null);
}

test "menu save while autosave is on is greyed, writes nothing and offers the Menu again" {
    var cfg = config.Config.default();
    cfg.auto_save = true;
    const responses = [_][]const u8{ "m", menuPick(.save, ""), "", "quit" };
    var host = host_mod.Host.createForTest(cfg, &responses);
    defer host.deinit();
    var facade = try host.facade();
    defer facade.deinit();
    const transport = file_transport.NativeTransport.make(std.testing.io);
    var app = try Sudoku.init(cfg, facade, transport, host.writer(), null);
    defer app.deinit();

    try app.showGame();
    while (true) if (try app.turn()) break;

    const output = std.Io.Writer.buffered(&host.session.writer.mock.writer);
    try std.testing.expect(std.mem.indexOf(u8, output, "Save (unavailable)") != null);
    try std.testing.expect(std.mem.indexOf(u8, output, "saved to:") == null);
}

test "autosave does not clobber undo win status with saved-to message" {
    var cfg = config.Config.default();
    cfg.auto_save = true;
    cfg.difficulty = .hard;
    cfg.renderers.preferred = .ansi;
    cfg.renderers.fallback = .ansi;
    cfg.log_level = .info;

    const responses = [_][]const u8{
        "fill E5 6",
        "",
        "clear E5",
        "undo",
        "",
        "quit",
    };
    var host = host_mod.Host.createForTest(cfg, &responses);
    defer host.deinit();
    var facade = try host.facade();
    defer facade.deinit();
    const transport = file_transport.NativeTransport.make(std.testing.io);
    var app = try Sudoku.init(cfg, facade, transport, host.writer(), null);
    defer app.deinit();

    const almost = "483921657967345821251876493548132976729504138136798245372689514814253769695417382";
    _ = app.engine.newFromOneLinePuzzle(almost);

    try app.showGame();
    while (true) if (try app.turn()) break;

    const output = std.Io.Writer.buffered(&host.session.writer.mock.writer);
    try std.testing.expect(std.mem.indexOf(u8, output, "You win!") != null);
    try std.testing.expect(std.mem.indexOf(u8, output, "saved to:") == null);
}
// Full end-to-end run through the host-built ansi facade
test "integrated e2e - run: host-built ansi facade processes quit cleanly" {
    const cfg: config.Config = .{
        .difficulty = .hard,
        .renderers = .{ .preferred = .ansi, .fallback = .ansi },
        .log_level = .info,
    };

    const responses = [_][]const u8{
        "quit",
    };
    var host = host_mod.Host.createForTest(cfg, &responses);
    defer host.deinit();
    var facade = try host.facade();
    defer facade.deinit();
    const transport = file_transport.NativeTransport.make(std.testing.io);
    var sudoku = try Sudoku.init(cfg, facade, transport, host.writer(), null);

    defer sudoku.deinit();

    // Act: run through the host-built facade end-to-end
    try sudoku.showGame();
    while (true) if (try sudoku.turn()) break;
}

test "integrated e2e - .ascii renderer kind renders plain unstyled grid" {
    const cfg: config.Config = .{
        .difficulty = .easy,
        .renderers = .{ .preferred = .ascii, .fallback = .ascii },
        .log_level = .info,
    };
    // The host's mock output buffer keeps the rendered grid observable.
    var host = host_mod.Host.createForTest(cfg, &[0][]const u8{});
    defer host.deinit();
    var facade = try host.facade();
    defer facade.deinit();
    const transport = file_transport.NativeTransport.make(std.testing.io);
    var sudoku = try Sudoku.init(cfg, facade, transport, host.writer(), null);
    defer sudoku.deinit();
    try sudoku.renderer.render(snapshot_mod.build(&sudoku.engine, cfg, game_engine.Status.none));

    const contents = std.Io.Writer.buffered(&host.session.writer.mock.writer);
    try std.testing.expect(std.mem.indexOf(u8, contents, "A    B    C  │  D    E    F") != null);
    // PlainStyler: no CSI escapes anywhere in the rendered output.
    try std.testing.expect(std.mem.indexOf(u8, contents, "\x1b[") == null);
}
test "startup policy: auto_restore false and auto_new false keeps manual startup" {
    const test_defaults = @import("../../test/config_defaults.zig");
    var cfg = test_defaults.testConfigDefaults();
    cfg.difficulty = .hard;
    cfg.auto_restore = false;
    cfg.auto_new = false;
    var host = host_mod.Host.createForTest(cfg, &[0][]const u8{});
    defer host.deinit();
    var facade = try host.facade();
    defer facade.deinit();

    var app = try Sudoku.init(cfg, facade, file_transport.NativeTransport.make(std.testing.io), host.writer(), null);
    defer app.deinit();

    var expected_idle: [81]u8 = undefined;
    @memset(&expected_idle, '0');
    const before = app.engine.toPuzzle();
    try app.runStartupFlow(null);
    const after = app.engine.toPuzzle();

    try std.testing.expectEqualSlices(u8, &expected_idle, &before);
    try std.testing.expectEqualSlices(u8, &before, &after);
    const output = std.Io.Writer.buffered(&host.session.writer.mock.writer);
    try std.testing.expect(std.mem.indexOf(u8, output, startup_policy.IDLE_STARTUP_STATUS) != null);
}

test "startup: an accepted new game is written and shows core's saved-to line before the first turn" {
    const test_defaults = @import("../../test/config_defaults.zig");
    const solved_line = "534678912672195348198342567859761423426853791713924856961537284287419635345286179";
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const data_path = try std.fmt.allocPrint(std.testing.allocator, ".zig-cache/tmp/{s}", .{tmp.sub_path});
    defer std.testing.allocator.free(data_path);

    var transport = MemoryTransport.init(std.testing.allocator);
    defer transport.deinit();
    var solved = try game_engine.GameEngine.init(solved_line, test_defaults.testConfigDefaults());
    defer solved.deinit();
    const bytes = try solved.toSaveFormat(std.testing.allocator);
    defer std.testing.allocator.free(bytes);
    try transport.put(MemoryTransport.DIR ++ "/startup.sud", bytes);

    var cfg = test_defaults.testConfigDefaults();
    cfg.auto_restore = true;
    cfg.auto_new = true;
    cfg.auto_save = true;
    var facade_impl = DeterministicFacade{ .steps = &[_]command.ParseCommandResult{}, .replace_answers = &[_]bool{true} };
    var out = std.Io.Writer.Allocating.init(std.testing.allocator);
    defer out.deinit();
    var app = try Sudoku.init(cfg, facade_impl.asFacade(), transport.asTransport(), &out.writer, storage_mod.ConfigPersist.init(io, data_path));
    defer app.deinit();

    try app.runStartupFlow(SaveHandle.other("startup.sud"));

    // Two questions (the solved prompt, then the generated-puzzle offer); the write itself is a continuation and does not ask.
    try std.testing.expectEqual(@as(usize, 2), facade_impl.replace_prompts);
    try std.testing.expectEqualStrings(std.fmt.comptimePrint(file_policy.SAVED_TO_FMT, .{MemoryTransport.DIR ++ "/startup.sud"}), facade_impl.last_render_msg.?);
    try std.testing.expect(!app.engine.state.board.isSolved());
    // Play began when the generated game was loaded, so the stopwatch counts from the first turn.
    try std.testing.expect(app.engine.stopwatchView().phase == .running);
}

test "startup: cancelling the offered new game keeps the restored game and writes nothing" {
    const test_defaults = @import("../../test/config_defaults.zig");
    const solved_line = "534678912672195348198342567859761423426853791713924856961537284287419635345286179";
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const data_path = try std.fmt.allocPrint(std.testing.allocator, ".zig-cache/tmp/{s}", .{tmp.sub_path});
    defer std.testing.allocator.free(data_path);

    var transport = MemoryTransport.init(std.testing.allocator);
    defer transport.deinit();
    var solved = try game_engine.GameEngine.init(solved_line, test_defaults.testConfigDefaults());
    defer solved.deinit();
    const bytes = try solved.toSaveFormat(std.testing.allocator);
    defer std.testing.allocator.free(bytes);
    try transport.put(MemoryTransport.DIR ++ "/startup.sud", bytes);

    var cfg = test_defaults.testConfigDefaults();
    cfg.auto_restore = true;
    cfg.auto_new = true;
    cfg.auto_save = true;
    // Yes to "start a new game" on the solved restore; then no (dismiss) on the offer is Cancel.
    var facade_impl = DeterministicFacade{ .steps = &[_]command.ParseCommandResult{}, .replace_answers = &[_]bool{ true, false } };
    var out = std.Io.Writer.Allocating.init(std.testing.allocator);
    defer out.deinit();
    var app = try Sudoku.init(cfg, facade_impl.asFacade(), transport.asTransport(), &out.writer, storage_mod.ConfigPersist.init(io, data_path));
    defer app.deinit();

    try app.runStartupFlow(SaveHandle.other("startup.sud"));

    try std.testing.expectEqual(@as(usize, 2), facade_impl.replace_prompts);
    try std.testing.expect(app.engine.state.board.isSolved());
    const saved_to = std.fmt.comptimePrint(file_policy.SAVED_TO_FMT, .{MemoryTransport.DIR ++ "/startup.sud"});
    try std.testing.expect(!std.mem.eql(u8, saved_to, facade_impl.last_render_msg orelse ""));
}

test "startup restores the game and follows the kinds stored in config.json" {
    const test_defaults = @import("../../test/config_defaults.zig");
    const solved_line = "534678912672195348198342567859761423426853791713924856961537284287419635345286179";
    const io = std.testing.io;
    const gpa = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const data_path = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}", .{tmp.sub_path});
    defer gpa.free(data_path);

    var transport = MemoryTransport.init(gpa);
    defer transport.deinit();
    var saved = try game_engine.GameEngine.init(solved_line, test_defaults.testConfigDefaults());
    defer saved.deinit();
    const bytes = try saved.toSaveFormat(gpa);
    defer gpa.free(bytes);
    const locator = MemoryTransport.DIR ++ "/startup.sud";
    try transport.put(locator, bytes);
    const stored = SaveHandle.other(locator);
    try config_store.setSaveHandle(gpa, io, data_path, stored);

    var cfg = test_defaults.testConfigDefaults();
    cfg.auto_restore = true;
    cfg.auto_new = false;
    var facade_impl = DeterministicFacade{ .steps = &[_]command.ParseCommandResult{} };
    var out = std.Io.Writer.Allocating.init(gpa);
    defer out.deinit();
    var app = try Sudoku.init(cfg, facade_impl.asFacade(), transport.asTransport(), &out.writer, storage_mod.ConfigPersist.init(io, data_path));
    defer app.deinit();

    const remembered = app.storage.loadSaveHandle(gpa);
    defer if (remembered) |t| t.deinit(gpa);
    try app.runStartupFlow(remembered);

    const followed = app.file_session.saveHandle().?;
    try std.testing.expect(!followed.is_default);
    try std.testing.expectEqualStrings(locator, followed.locator);
}

test "startup restores the game an older app's config.json names under current_file" {
    const test_defaults = @import("../../test/config_defaults.zig");
    const solved_line = "534678912672195348198342567859761423426853791713924856961537284287419635345286179";
    const io = std.testing.io;
    const gpa = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const data_path = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}", .{tmp.sub_path});
    defer gpa.free(data_path);

    var transport = MemoryTransport.init(gpa);
    defer transport.deinit();
    var saved = try game_engine.GameEngine.init(solved_line, test_defaults.testConfigDefaults());
    defer saved.deinit();
    const bytes = try saved.toSaveFormat(gpa);
    defer gpa.free(bytes);
    const locator = MemoryTransport.DIR ++ "/startup.sud";
    try transport.put(locator, bytes);
    // Written by hand as an older app wrote it: the `current_file` member, no `locator`.
    const older = "{\"config\":{\"theme\":\"light\"},\"current_file\":\"" ++ locator ++ "\"}";
    try tmp.dir.writeFile(io, .{ .sub_path = config_store.file_name, .data = older });

    var cfg = test_defaults.testConfigDefaults();
    cfg.auto_restore = true;
    cfg.auto_new = false;
    var facade_impl = DeterministicFacade{ .steps = &[_]command.ParseCommandResult{} };
    var out = std.Io.Writer.Allocating.init(gpa);
    defer out.deinit();
    var app = try Sudoku.init(cfg, facade_impl.asFacade(), transport.asTransport(), &out.writer, storage_mod.ConfigPersist.init(io, data_path));
    defer app.deinit();

    const remembered = app.storage.loadSaveHandle(gpa);
    defer if (remembered) |t| t.deinit(gpa);
    try app.runStartupFlow(remembered);

    const followed = app.file_session.saveHandle() orelse return error.TestFailed;
    try std.testing.expectEqualStrings(locator, followed.locator);
}

test "showGameWithStatus forwards startup status to renderer" {
    const test_defaults = @import("../../test/config_defaults.zig");
    const cfg = test_defaults.testConfigDefaults();
    var facade_impl = DeterministicFacade{ .steps = &[_]command.ParseCommandResult{} };
    var transport_impl = MemoryTransport.init(std.testing.allocator);
    defer transport_impl.deinit();
    var out = std.Io.Writer.Allocating.init(std.testing.allocator);
    defer out.deinit();

    var app = try Sudoku.init(cfg, facade_impl.asFacade(), transport_impl.asTransport(), &out.writer, null);
    defer app.deinit();

    try app.showGameWithStatus("engine ready");
    try std.testing.expectEqual(@as(usize, 1), facade_impl.render_calls);
    try std.testing.expectEqualStrings("engine ready", facade_impl.last_render_msg.?);
}

test "manual startup does not print generation progress when both auto flags are false" {
    const test_defaults = @import("../../test/config_defaults.zig");
    var cfg = test_defaults.testConfigDefaults();
    cfg.difficulty = .hard;
    cfg.auto_restore = false;
    cfg.auto_new = false;
    const responses = [_][]const u8{"quit"};
    var host = host_mod.Host.createForTest(cfg, &responses);
    defer host.deinit();
    var facade = try host.facade();
    defer facade.deinit();

    var app = try Sudoku.init(cfg, facade, file_transport.NativeTransport.make(std.testing.io), host.writer(), null);
    defer app.deinit();

    try app.runStartupFlow(null);
    while (true) if (try app.turn()) break;

    const output = std.Io.Writer.buffered(&host.session.writer.mock.writer);
    var round_buf: [96]u8 = undefined;
    const round_line = puzzle_gen.formatProgressEvent(.round, &round_buf).?;
    try std.testing.expect(std.mem.indexOf(u8, output, round_line) == null);
}

test "win state stays manual: no automatic transition after You win" {
    const test_defaults = @import("../../test/config_defaults.zig");
    var cfg = test_defaults.testConfigDefaults();
    cfg.auto_new = true;

    const responses = [_][]const u8{
        "fill E5 6",
        "1",
        "quit",
        "1", // the fill left the game unsaved: Don't save
    };
    var host = host_mod.Host.createForTest(cfg, &responses);
    defer host.deinit();
    var facade = try host.facade();
    defer facade.deinit();

    var app = try Sudoku.init(cfg, facade, file_transport.NativeTransport.make(std.testing.io), host.writer(), null);
    defer app.deinit();

    const almost = "483921657967345821251876493548132976729504138136798245372689514814253769695417382";
    _ = app.engine.newFromOneLinePuzzle(almost);

    try app.showGame();
    while (true) if (try app.turn()) break;

    const output = std.Io.Writer.buffered(&host.session.writer.mock.writer);
    try std.testing.expect(std.mem.indexOf(u8, output, "You win!") != null);
    // The win shows three times: the solved board's status line (drawn before the dialog), the
    // win dialog's title, and the solved board drawn again after the dialog is answered.
    try std.testing.expectEqual(@as(usize, 3), std.mem.count(u8, output, "You win!"));

    const solved = app.engine.toPuzzle();
    const expected =
        "483921657967345821251876493548132976729564138136798245372689514814253769695417382";
    try std.testing.expectEqualSlices(u8, expected, &solved);
}

fn restoreFailureScenario(delete: bool) !void {
    const test_defaults = @import("../../test/config_defaults.zig");
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const data_rel = try std.fmt.allocPrint(std.testing.allocator, ".zig-cache/tmp/{s}", .{tmp.sub_path});
    defer std.testing.allocator.free(data_rel);
    const tmp_abs_z = try std.Io.Dir.cwd().realPathFileAlloc(io, data_rel, std.testing.allocator);
    defer std.testing.allocator.free(tmp_abs_z);
    const data_path = try std.fmt.allocPrint(std.testing.allocator, "{s}/data", .{tmp_abs_z});
    defer std.testing.allocator.free(data_path);
    try std.Io.Dir.cwd().createDirPath(io, data_path);
    const broken_path = try std.fmt.allocPrint(std.testing.allocator, "{s}/broken.sud", .{data_path});
    defer std.testing.allocator.free(broken_path);
    const transport = file_transport.NativeTransport.make(io);
    try transport.write(transport.context, broken_path, "not a save");
    const handle = SaveHandle.other(broken_path);
    try config_store.setSaveHandle(std.testing.allocator, io, data_path, handle);

    var cfg = test_defaults.testConfigDefaults();
    cfg.auto_restore = true;
    cfg.auto_new = true;
    var facade_impl = DeterministicFacade{
        .steps = &[_]command.ParseCommandResult{},
        .replace_answers = &[_]bool{delete},
    };
    var out = std.Io.Writer.Allocating.init(std.testing.allocator);
    defer out.deinit();
    var app = try Sudoku.init(cfg, facade_impl.asFacade(), transport, &out.writer, storage_mod.ConfigPersist.init(io, data_path));
    defer app.deinit();
    const before = app.engine.toPuzzle();

    try app.runStartupFlow(SaveHandle.other(broken_path));

    const after = app.engine.toPuzzle();
    try std.testing.expectEqualSlices(u8, &before, &after);
    try std.testing.expectEqualStrings(startup_policy.IDLE_STARTUP_STATUS, facade_impl.last_render_msg.?);
    try std.testing.expectEqual(@as(usize, 1), facade_impl.replace_prompts);
    try std.testing.expect(app.file_session.saveHandle() == null);
    const pointer = try config_store.loadSaveHandle(std.testing.allocator, io, data_path);
    defer if (pointer) |h| h.deinit(std.testing.allocator);
    try std.testing.expect(pointer == null);
    const still_there = if (std.Io.Dir.cwd().statFile(io, broken_path, .{})) |_| true else |_| false;
    try std.testing.expectEqual(!delete, still_there);
}

test "startup: restore failure shows the idle board, deletes the file on Delete and forgets it" {
    try restoreFailureScenario(true);
}

test "startup: restore failure keeps the file on Keep but still forgets it" {
    try restoreFailureScenario(false);
}

test "startup: a refused forget leaves the save, shows core's sentence and ends" {
    const test_defaults = @import("../../test/config_defaults.zig");
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const data_rel = try std.fmt.allocPrint(std.testing.allocator, ".zig-cache/tmp/{s}", .{tmp.sub_path});
    defer std.testing.allocator.free(data_rel);
    const tmp_abs_z = try std.Io.Dir.cwd().realPathFileAlloc(io, data_rel, std.testing.allocator);
    defer std.testing.allocator.free(tmp_abs_z);
    const data_path = try std.fmt.allocPrint(std.testing.allocator, "{s}/data", .{tmp_abs_z});
    defer std.testing.allocator.free(data_path);
    try std.Io.Dir.cwd().createDirPath(io, data_path);
    const broken_path = try std.fmt.allocPrint(std.testing.allocator, "{s}/broken.sud", .{data_path});
    defer std.testing.allocator.free(broken_path);
    const transport = file_transport.NativeTransport.make(io);
    try transport.write(transport.context, broken_path, "not a save");
    const handle = SaveHandle.other(broken_path);
    try config_store.setSaveHandle(std.testing.allocator, io, data_path, handle);

    // Settings that read and refuse writes: the pointer cannot be cleared, which is the whole point.
    const config_path = try std.fmt.allocPrint(std.testing.allocator, "{s}/{s}", .{ data_path, config_store.file_name });
    defer std.testing.allocator.free(config_path);
    try std.Io.Dir.cwd().setFilePermissions(io, config_path, .fromMode(0o444), .{});
    defer std.Io.Dir.cwd().setFilePermissions(io, config_path, .fromMode(0o644), .{}) catch {};
    const probe = std.Io.Dir.writeFile(std.Io.Dir.cwd(), io, .{ .sub_path = config_path, .data = "", .flags = .{ .truncate = false } });
    if (probe) |_| return error.SkipZigTest else |_| {}

    var cfg = test_defaults.testConfigDefaults();
    cfg.auto_restore = true;
    cfg.auto_new = true;
    var facade_impl = DeterministicFacade{
        .steps = &[_]command.ParseCommandResult{},
        .replace_answers = &[_]bool{true},
    };
    var out = std.Io.Writer.Allocating.init(std.testing.allocator);
    defer out.deinit();
    var app = try Sudoku.init(cfg, facade_impl.asFacade(), transport, &out.writer, storage_mod.ConfigPersist.init(io, data_path));
    defer app.deinit();

    try app.runStartupFlow(SaveHandle.other(broken_path));

    // The clear was refused before the file was touched, so Delete left it in place.
    _ = try std.Io.Dir.cwd().statFile(io, broken_path, .{});
    try std.testing.expectEqualStrings(startup_config.SETTINGS_WRITE_FAILED_MSG, facade_impl.last_render_msg.?);
    try std.testing.expectEqual(@as(usize, 1), facade_impl.replace_prompts);
    const pointer = try config_store.loadSaveHandle(std.testing.allocator, io, data_path);
    defer if (pointer) |h| h.deinit(std.testing.allocator);
    try std.testing.expectEqualStrings(broken_path, (pointer orelse return error.TestFailed).locator);
}

test "startup: a forget the adapter could not complete shows core's generic failure and keeps the save" {
    const test_defaults = @import("../../test/config_defaults.zig");
    const forget_mod = @import("../../core/flow/forget.zig");
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const data_rel = try std.fmt.allocPrint(std.testing.allocator, ".zig-cache/tmp/{s}", .{tmp.sub_path});
    defer std.testing.allocator.free(data_rel);
    const tmp_abs_z = try std.Io.Dir.cwd().realPathFileAlloc(io, data_rel, std.testing.allocator);
    defer std.testing.allocator.free(tmp_abs_z);
    const data_path = try std.fmt.allocPrint(std.testing.allocator, "{s}/data", .{tmp_abs_z});
    defer std.testing.allocator.free(data_path);
    try std.Io.Dir.cwd().createDirPath(io, data_path);
    const broken_path = try std.fmt.allocPrint(std.testing.allocator, "{s}/broken.sud", .{data_path});
    defer std.testing.allocator.free(broken_path);
    const transport = file_transport.NativeTransport.make(io);
    try transport.write(transport.context, broken_path, "not a save");

    var cfg = test_defaults.testConfigDefaults();
    cfg.auto_restore = true;
    cfg.auto_new = true;
    var facade_impl = DeterministicFacade{
        .steps = &[_]command.ParseCommandResult{},
        .replace_answers = &[_]bool{true},
    };
    var out = std.Io.Writer.Allocating.init(std.testing.allocator);
    defer out.deinit();
    var app = try Sudoku.init(cfg, facade_impl.asFacade(), transport, &out.writer, storage_mod.ConfigPersist.init(io, data_path));
    defer app.deinit();
    // A store that fails inside its own path work: neither an unreadable nor an unwritable
    // settings file, so no repair sentence is true of it.
    var failing = std.testing.FailingAllocator.init(std.testing.allocator, .{ .fail_index = 2 });
    app.storage.gpa = failing.allocator();

    try app.runStartupFlow(SaveHandle.other(broken_path));

    // The clear failed before the delete, so the file Delete asked for is still on disk.
    _ = try std.Io.Dir.cwd().statFile(io, broken_path, .{});
    try std.testing.expectEqualStrings(forget_mod.FAILED_MSG, facade_impl.last_render_msg.?);
    try std.testing.expectEqual(@as(usize, 1), facade_impl.replace_prompts);
}

test "save: a refused pointer write shows core's sentence and leaves the game file written" {
    const test_defaults = @import("../../test/config_defaults.zig");
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const data_rel = try std.fmt.allocPrint(std.testing.allocator, ".zig-cache/tmp/{s}", .{tmp.sub_path});
    defer std.testing.allocator.free(data_rel);
    const tmp_abs_z = try std.Io.Dir.cwd().realPathFileAlloc(io, data_rel, std.testing.allocator);
    defer std.testing.allocator.free(tmp_abs_z);
    const data_path = try std.fmt.allocPrint(std.testing.allocator, "{s}/data", .{tmp_abs_z});
    defer std.testing.allocator.free(data_path);
    try std.Io.Dir.cwd().createDirPath(io, data_path);
    // A config.json taken by a directory: no read of it succeeds, for root or an ordinary user.
    const config_as_dir = try std.fmt.allocPrint(std.testing.allocator, "{s}/{s}", .{ data_path, config_store.file_name });
    defer std.testing.allocator.free(config_as_dir);
    try std.Io.Dir.cwd().createDirPath(io, config_as_dir);
    const save_dir = try std.fmt.allocPrint(std.testing.allocator, "{s}/saves", .{tmp_abs_z});
    defer std.testing.allocator.free(save_dir);
    try std.Io.Dir.cwd().createDirPath(io, save_dir);
    const game = try std.fmt.allocPrint(std.testing.allocator, "{s}/game.sud", .{save_dir});
    defer std.testing.allocator.free(game);

    const steps = [_]command.ParseCommandResult{.{ .valid = .{ .save = .{ .path = game } } }};
    var facade_impl = DeterministicFacade{ .steps = &steps };
    const transport = file_transport.NativeTransport.make(io);
    var out = std.Io.Writer.Allocating.init(std.testing.allocator);
    defer out.deinit();
    var cfg = test_defaults.testConfigDefaults();
    cfg.auto_save = false;
    var app = try Sudoku.init(cfg, facade_impl.asFacade(), transport, &out.writer, storage_mod.ConfigPersist.init(io, data_path));
    defer app.deinit();

    try app.showGame();
    try std.testing.expect(!try app.turn());

    // The bytes landed before the pointer write was refused, so core's sentence says the game
    // file was written and the save is on disk.
    try std.testing.expectEqualStrings(flow_mod.save.WRITTEN_SETTINGS_REFUSED_MSG, facade_impl.last_render_msg.?);
    _ = try std.Io.Dir.cwd().statFile(io, game, .{});
}

test "open: a refused pointer write draws the loaded game and shows core's sentence" {
    const test_defaults = @import("../../test/config_defaults.zig");
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const tmp_rel = try std.fmt.allocPrint(std.testing.allocator, ".zig-cache/tmp/{s}", .{tmp.sub_path});
    defer std.testing.allocator.free(tmp_rel);
    const tmp_abs_z = try std.Io.Dir.cwd().realPathFileAlloc(io, tmp_rel, std.testing.allocator);
    defer std.testing.allocator.free(tmp_abs_z);
    const data_path = try std.fmt.allocPrint(std.testing.allocator, "{s}/data", .{tmp_abs_z});
    defer std.testing.allocator.free(data_path);
    try std.Io.Dir.cwd().createDirPath(io, data_path);
    // A config.json taken by a directory: no read of it succeeds, for root or an ordinary user.
    const config_as_dir = try std.fmt.allocPrint(std.testing.allocator, "{s}/{s}", .{ data_path, config_store.file_name });
    defer std.testing.allocator.free(config_as_dir);
    try std.Io.Dir.cwd().createDirPath(io, config_as_dir);

    const puzzle = "530070000600195000098000060800060003400803001700020006060000280000419005000080079";
    const save_dir = try std.fmt.allocPrint(std.testing.allocator, "{s}/saves", .{tmp_abs_z});
    defer std.testing.allocator.free(save_dir);
    try std.Io.Dir.cwd().createDirPath(io, save_dir);
    const game = try std.fmt.allocPrint(std.testing.allocator, "{s}/game.sud", .{save_dir});
    defer std.testing.allocator.free(game);
    var source = try game_engine.GameEngine.init(puzzle_gen.PuzzleGen.default(), test_defaults.testConfigDefaults());
    defer source.deinit();
    _ = source.newFromOneLinePuzzle(puzzle);
    const saved = try source.toSaveFormat(std.testing.allocator);
    defer std.testing.allocator.free(saved);
    try std.Io.Dir.writeFile(std.Io.Dir.cwd(), io, .{ .sub_path = game, .data = saved });

    var cfg = test_defaults.testConfigDefaults();
    cfg.auto_restore = false;
    cfg.auto_new = false;
    cfg.auto_save = false;
    const steps = [_]command.ParseCommandResult{.{ .valid = .{ .open = .{ .path = game } } }};
    var facade_impl = DeterministicFacade{ .steps = &steps };
    var out = std.Io.Writer.Allocating.init(std.testing.allocator);
    defer out.deinit();
    var app = try Sudoku.init(cfg, facade_impl.asFacade(), file_transport.NativeTransport.make(io), &out.writer, storage_mod.ConfigPersist.init(io, data_path));
    defer app.deinit();
    try app.showGame();
    try std.testing.expect(!try app.turn());

    // The game is on screen, and core says the next launch will not reopen it.
    try std.testing.expectEqualStrings(puzzle, &app.engine.toPuzzle());
    try std.testing.expectEqualStrings(flow_mod.command.LOADED_SETTINGS_REFUSED_MSG, facade_impl.last_render_msg.?);
}

test "autosave: first autosave with no current file writes the visible save folder and makes it the current file" {
    const test_defaults = @import("../../test/config_defaults.zig");
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const tmp_rel = try std.fmt.allocPrint(std.testing.allocator, ".zig-cache/tmp/{s}", .{tmp.sub_path});
    defer std.testing.allocator.free(tmp_rel);
    const tmp_abs_z = try std.Io.Dir.cwd().realPathFileAlloc(io, tmp_rel, std.testing.allocator);
    defer std.testing.allocator.free(tmp_abs_z);
    const tmp_abs = tmp_abs_z;
    const data_path = try std.fmt.allocPrint(std.testing.allocator, "{s}/data", .{tmp_abs});
    defer std.testing.allocator.free(data_path);
    try std.Io.Dir.cwd().createDirPath(io, data_path);

    var cfg = test_defaults.testConfigDefaults();
    cfg.auto_save = true;

    const responses = [_][]const u8{ "fill A3 7", "quit" };
    var host = host_mod.Host.createForTest(cfg, &responses);
    defer host.deinit();
    var facade = try host.facade();
    defer facade.deinit();

    var app = try Sudoku.init(cfg, facade, file_transport.NativeTransport.make(io), host.writer(), storage_mod.ConfigPersist.init(io, data_path));
    defer app.deinit();
    try app.showGame();
    while (true) if (try app.turn()) break;

    const expected = try std.fmt.allocPrint(std.testing.allocator, "{s}/{s}", .{ data_path, save_defaults.DEFAULT_SAVE_FILE });
    defer std.testing.allocator.free(expected);
    const current = try config_store.loadSaveHandle(std.testing.allocator, io, data_path);
    defer if (current) |h| h.deinit(std.testing.allocator);
    try std.testing.expectEqualStrings(expected, (current orelse return error.TestFailed).locator);

    const bytes = app.storage.transport.readAll(app.storage.transport.context, expected) catch return error.TestFailed;
    defer app.storage.transport.free(app.storage.transport.context, bytes);
    try std.testing.expect(bytes.len > 0);

    const output = std.Io.Writer.buffered(&host.session.writer.mock.writer);
    try std.testing.expect(std.mem.indexOf(u8, output, file_policy.REPLACE_CONFIRM_TITLE) == null);
}

test "autosave: successful open updates current_file pointer" {
    const test_defaults = @import("../../test/config_defaults.zig");
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const data_path = try std.fmt.allocPrint(std.testing.allocator, ".zig-cache/tmp/{s}", .{tmp.sub_path});
    defer std.testing.allocator.free(data_path);

    var cfg = test_defaults.testConfigDefaults();
    cfg.auto_save = false;

    var original = try game_engine.GameEngine.init(puzzle_gen.PuzzleGen.hard(), test_defaults.testConfigDefaults());
    defer original.deinit();
    const tmp_path = "/tmp/sudoku_autosave_open_pointer.sud";
    defer std.Io.Dir.deleteFileAbsolute(io, tmp_path) catch {};
    const setup_transport = file_transport.NativeTransport.make(io);
    const save_buf = try original.toSaveFormat(std.heap.page_allocator);
    defer std.heap.page_allocator.free(save_buf);
    try setup_transport.write(setup_transport.context, tmp_path, save_buf);

    const responses = [_][]const u8{ "m", menuPick(.open, ""), tmp_path, "quit" };
    var host = host_mod.Host.createForTest(cfg, &responses);
    defer host.deinit();
    var facade = try host.facade();
    defer facade.deinit();

    var app = try Sudoku.init(cfg, facade, file_transport.NativeTransport.make(io), host.writer(), storage_mod.ConfigPersist.init(io, data_path));
    defer app.deinit();
    try app.showGame();
    while (true) if (try app.turn()) break;

    const current = try config_store.loadSaveHandle(std.testing.allocator, io, data_path);
    defer if (current) |h| h.deinit(std.testing.allocator);
    try std.testing.expect(current != null);
    try std.testing.expectEqualStrings(tmp_path, current.?.locator);
}

test "autosave: save failure surfaces error and keeps existing current_file pointer" {
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const data_path = try std.fmt.allocPrint(std.testing.allocator, ".zig-cache/tmp/{s}", .{tmp.sub_path});
    defer std.testing.allocator.free(data_path);
    const bad_path = "/tmp/sudoku_missing_parent_dir/autosave_fail.sud";

    var cfg = config.Config.default();
    cfg.auto_save = true;
    const handle = SaveHandle.other(bad_path);
    try config_store.setSaveHandle(std.testing.allocator, io, data_path, handle);

    // The failed autosave's error is acknowledged with Enter and leaves the game unsaved, so Quit asks; "1" is Don't save.
    const responses = [_][]const u8{ "fill A3 7", "", "quit", "1" };
    var host = host_mod.Host.createForTest(cfg, &responses);
    defer host.deinit();
    var facade = try host.facade();
    defer facade.deinit();

    var app = try Sudoku.init(cfg, facade, file_transport.NativeTransport.make(io), host.writer(), storage_mod.ConfigPersist.init(io, data_path));
    defer app.deinit();
    try app.showGame();
    while (true) if (try app.turn()) break;

    const current = try config_store.loadSaveHandle(std.testing.allocator, io, data_path);
    defer if (current) |h| h.deinit(std.testing.allocator);
    try std.testing.expect(current != null);
    try std.testing.expectEqualStrings(bad_path, current.?.locator);
    const output = std.Io.Writer.buffered(&host.session.writer.mock.writer);
    try std.testing.expect(std.mem.indexOf(u8, output, flow_mod.save.SAVE_FAILED_MSG) != null);
    try std.testing.expect(std.mem.indexOf(u8, output, "System") == null);
}

/// Absolute path of a tmpDir's folder: the in-memory transport keeps absolute paths as given, so
/// the default file's path is the same string the test puts and reads. Owned; caller frees.
fn absoluteTmpPath(io: std.Io, sub_path: []const u8) ![:0]u8 {
    const relative = try std.fmt.allocPrint(std.testing.allocator, ".zig-cache/tmp/{s}", .{sub_path});
    defer std.testing.allocator.free(relative);
    return std.Io.Dir.cwd().realPathFileAlloc(io, relative, std.testing.allocator);
}

/// The default file inside `data_path`. Owned; caller frees.
fn memoryDefaultFile(data_path: []const u8) ![]u8 {
    return std.fmt.allocPrint(std.testing.allocator, "{s}/{s}", .{ data_path, save_defaults.DEFAULT_SAVE_FILE });
}

test "replace confirm: autosave cancel leaves existing target unchanged" {
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const data_path = try absoluteTmpPath(io, &tmp.sub_path);
    defer std.testing.allocator.free(data_path);

    const steps = [_]command.ParseCommandResult{
        .{ .valid = .{ .paste = .{ .line = puzzle_gen.PuzzleGen.easy() } } },
        .{ .valid = .{ .quit = {} } },
    };
    const replace_answers = [_]bool{false};
    var facade_impl = DeterministicFacade{ .steps = &steps, .replace_answers = &replace_answers };
    var transport_impl = MemoryTransport.init(std.testing.allocator);
    defer transport_impl.deinit();
    const default_virtual = try memoryDefaultFile(data_path);
    defer std.testing.allocator.free(default_virtual);
    try transport_impl.put(default_virtual, "OLD");
    var out = std.Io.Writer.Allocating.init(std.testing.allocator);
    defer out.deinit();

    var cfg = config.Config.default();
    cfg.auto_save = true;
    cfg.always_replace = false;

    var app = try Sudoku.init(cfg, facade_impl.asFacade(), transport_impl.asTransport(), &out.writer, storage_mod.ConfigPersist.init(io, data_path));
    defer app.deinit();

    try app.showGame();
    while (true) if (try app.turn()) break;

    const bytes = transport_impl.files.get(default_virtual) orelse return error.TestFailed;
    try std.testing.expectEqualSlices(u8, "OLD", bytes);
    try std.testing.expectEqual(@as(usize, 1), facade_impl.replace_prompts);
}

test "replace confirm: paste detaches and requires replace confirm before autosave overwrite" {
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const data_path = try absoluteTmpPath(io, &tmp.sub_path);
    defer std.testing.allocator.free(data_path);

    const steps = [_]command.ParseCommandResult{
        .{ .valid = .{ .paste = .{ .line = puzzle_gen.PuzzleGen.easy() } } },
        .{ .valid = .{ .quit = {} } },
    };
    const replace_answers = [_]bool{false};
    var facade_impl = DeterministicFacade{ .steps = &steps, .replace_answers = &replace_answers };
    var transport_impl = MemoryTransport.init(std.testing.allocator);
    defer transport_impl.deinit();
    const default_virtual = try memoryDefaultFile(data_path);
    defer std.testing.allocator.free(default_virtual);
    try transport_impl.put(default_virtual, "OLD");
    const handle = SaveHandle.other(default_virtual);
    try config_store.setSaveHandle(std.testing.allocator, io, data_path, handle);
    var out = std.Io.Writer.Allocating.init(std.testing.allocator);
    defer out.deinit();

    var cfg = config.Config.default();
    cfg.auto_save = true;
    cfg.always_replace = false;
    var app = try Sudoku.init(cfg, facade_impl.asFacade(), transport_impl.asTransport(), &out.writer, storage_mod.ConfigPersist.init(io, data_path));
    defer app.deinit();
    app.file_session.write_context = .continuation;

    try app.showGame();
    while (true) if (try app.turn()) break;

    const bytes = transport_impl.files.get(default_virtual) orelse return error.TestFailed;
    try std.testing.expectEqualSlices(u8, "OLD", bytes);
    try std.testing.expectEqual(@as(usize, 1), facade_impl.replace_prompts);
}

test "replace confirm: undo autosave in detached context requires prompt before overwrite" {
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const data_path = try absoluteTmpPath(io, &tmp.sub_path);
    defer std.testing.allocator.free(data_path);

    const steps = [_]command.ParseCommandResult{
        .{ .valid = .{ .undo = {} } },
        .{ .valid = .{ .quit = {} } },
    };
    const replace_answers = [_]bool{false};
    var facade_impl = DeterministicFacade{ .steps = &steps, .replace_answers = &replace_answers };
    var transport_impl = MemoryTransport.init(std.testing.allocator);
    defer transport_impl.deinit();
    const default_virtual = try memoryDefaultFile(data_path);
    defer std.testing.allocator.free(default_virtual);
    try transport_impl.put(default_virtual, "OLD");
    const handle = SaveHandle.other(default_virtual);
    try config_store.setSaveHandle(std.testing.allocator, io, data_path, handle);
    var out = std.Io.Writer.Allocating.init(std.testing.allocator);
    defer out.deinit();

    var cfg = config.Config.default();
    cfg.auto_save = true;
    cfg.always_replace = false;
    var app = try Sudoku.init(cfg, facade_impl.asFacade(), transport_impl.asTransport(), &out.writer, storage_mod.ConfigPersist.init(io, data_path));
    defer app.deinit();
    const almost = "483921657967345821251876493548132976729504138136798245372689514814253769695417382";
    _ = app.engine.newFromOneLinePuzzle(almost);
    _ = app.engine.exec(.{ .fill = .{ .row = 4, .col = 4, .digit = cell.CellValue.six } });
    app.file_session.write_context = .detached;

    try app.showGame();
    while (true) if (try app.turn()) break;

    const bytes = transport_impl.files.get(default_virtual) orelse return error.TestFailed;
    try std.testing.expectEqualSlices(u8, "OLD", bytes);
    try std.testing.expectEqual(@as(usize, 1), facade_impl.replace_prompts);
}

test "replace confirm: redo autosave in detached context requires prompt before overwrite" {
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const data_path = try absoluteTmpPath(io, &tmp.sub_path);
    defer std.testing.allocator.free(data_path);

    const steps = [_]command.ParseCommandResult{
        .{ .valid = .{ .redo = {} } },
        .{ .valid = .{ .quit = {} } },
    };
    const replace_answers = [_]bool{false};
    var facade_impl = DeterministicFacade{ .steps = &steps, .replace_answers = &replace_answers };
    var transport_impl = MemoryTransport.init(std.testing.allocator);
    defer transport_impl.deinit();
    const default_virtual = try memoryDefaultFile(data_path);
    defer std.testing.allocator.free(default_virtual);
    try transport_impl.put(default_virtual, "OLD");
    const handle = SaveHandle.other(default_virtual);
    try config_store.setSaveHandle(std.testing.allocator, io, data_path, handle);
    var out = std.Io.Writer.Allocating.init(std.testing.allocator);
    defer out.deinit();

    var cfg = config.Config.default();
    cfg.auto_save = true;
    cfg.always_replace = false;
    // The win dialog on the redo re-solve is a single OK here, so it is acknowledged without
    // consuming a scripted answer; the replace prompt below is the one the test drives.
    cfg.auto_new = false;
    var app = try Sudoku.init(cfg, facade_impl.asFacade(), transport_impl.asTransport(), &out.writer, storage_mod.ConfigPersist.init(io, data_path));
    defer app.deinit();
    const almost = "483921657967345821251876493548132976729504138136798245372689514814253769695417382";
    _ = app.engine.newFromOneLinePuzzle(almost);
    _ = app.engine.exec(.{ .fill = .{ .row = 4, .col = 4, .digit = cell.CellValue.six } });
    _ = app.engine.exec(.{ .undo = {} });
    app.file_session.write_context = .detached;

    try app.showGame();
    while (true) if (try app.turn()) break;

    const bytes = transport_impl.files.get(default_virtual) orelse return error.TestFailed;
    try std.testing.expectEqualSlices(u8, "OLD", bytes);
    try std.testing.expectEqual(@as(usize, 1), facade_impl.replace_prompts);
}

test "replace confirm: save cancel leaves existing target unchanged" {
    const steps = [_]command.ParseCommandResult{
        .{ .valid = .{ .save = .{ .path = "/virtual/existing.sud" } } },
        .{ .valid = .{ .quit = {} } },
    };
    const replace_answers = [_]bool{false};
    var facade_impl = DeterministicFacade{ .steps = &steps, .replace_answers = &replace_answers };
    var transport_impl = MemoryTransport.init(std.testing.allocator);
    defer transport_impl.deinit();
    try transport_impl.put("/virtual/existing.sud", "OLD");
    var out = std.Io.Writer.Allocating.init(std.testing.allocator);
    defer out.deinit();
    var cfg = config.Config.default();
    cfg.auto_save = false;

    var app = try Sudoku.init(cfg, facade_impl.asFacade(), transport_impl.asTransport(), &out.writer, null);
    defer app.deinit();

    try app.showGame();
    while (true) if (try app.turn()) break;

    const bytes = transport_impl.files.get("/virtual/existing.sud") orelse return error.TestFailed;
    try std.testing.expectEqualSlices(u8, "OLD", bytes);
    try std.testing.expectEqual(@as(usize, 1), facade_impl.replace_prompts);
}

test "replace confirm: save_as cancel leaves existing target unchanged" {
    const steps = [_]command.ParseCommandResult{
        .{ .valid = .{ .save_as = .{ .path = null } } },
        .{ .valid = .{ .quit = {} } },
    };
    const replace_answers = [_]bool{false};
    const typed = [_]?[]const u8{"/virtual/existing.sud"};
    var facade_impl = DeterministicFacade{ .steps = &steps, .replace_answers = &replace_answers, .text_answers = &typed };
    var transport_impl = MemoryTransport.init(std.testing.allocator);
    defer transport_impl.deinit();
    try transport_impl.put("/virtual/existing.sud", "OLD");
    var out = std.Io.Writer.Allocating.init(std.testing.allocator);
    defer out.deinit();

    var app = try Sudoku.init(config.Config.default(), facade_impl.asFacade(), transport_impl.asTransport(), &out.writer, null);
    defer app.deinit();

    try app.showGame();
    while (true) if (try app.turn()) break;

    const bytes = transport_impl.files.get("/virtual/existing.sud") orelse return error.TestFailed;
    try std.testing.expectEqualSlices(u8, "OLD", bytes);
    try std.testing.expectEqual(@as(usize, 1), facade_impl.replace_prompts);
}

/// Whether the legend the shell last showed listed `name`.
fn legendOffers(facade_impl: *const DeterministicFacade, name: []const u8) bool {
    const shown = facade_impl.last_legend orelse return false;
    var names: [command.Commands.len][]const u8 = undefined;
    const count = shown.getNames(&names);
    for (names[0..count]) |offered| if (std.mem.eql(u8, offered, name)) return true;
    return false;
}

test "bookmark, rewind, redo: the shell shows core's move numbers and Rewind only while it can act" {
    const test_defaults = @import("../../test/config_defaults.zig");
    const bookmark_command = @import("../../core/engine/bookmark.zig");
    // A classic puzzle: A3, A4 and A6 are empty, so each fill is a legal move.
    const puzzle = "530070000600195000098000060800060003400803001700020006060000280000419005000080079";
    const steps = [_]command.ParseCommandResult{
        .{ .valid = .{ .fill = .{ .row = 0, .col = 2, .digit = .four } } }, // move 1
        .{ .valid = .{ .bookmark = {} } },
        .{ .valid = .{ .fill = .{ .row = 0, .col = 3, .digit = .six } } }, // move 2
        .{ .valid = .{ .fill = .{ .row = 0, .col = 5, .digit = .eight } } }, // move 3
        .{ .valid = .{ .rewind = {} } },
        .{ .valid = .{ .redo = {} } },
        .{ .valid = .{ .undo = {} } }, // lands on the bookmark: kept
        .{ .valid = .{ .undo = {} } }, // below it: forgotten
        .{ .valid = .{ .redo = {} } },
        .{ .valid = .{ .quit = {} } },
    };
    var facade_impl = DeterministicFacade{ .steps = &steps };
    var transport_impl = MemoryTransport.init(std.testing.allocator);
    defer transport_impl.deinit();
    var out = std.Io.Writer.Allocating.init(std.testing.allocator);
    defer out.deinit();
    var cfg = test_defaults.testConfigDefaults();
    cfg.auto_save = false;

    var app = try Sudoku.init(cfg, facade_impl.asFacade(), transport_impl.asTransport(), &out.writer, null);
    defer app.deinit();
    // A known puzzle keeps the moves below about the board, not about what the generator chose.
    _ = app.engine.newFromOneLinePuzzle(puzzle);
    try app.showGame();

    // Move 1, no bookmark: Bookmark is always on the line, Rewind is not.
    try std.testing.expect(!try app.turn());
    try std.testing.expect(facade_impl.legend_calls > 0);
    try std.testing.expect(legendOffers(&facade_impl, "Bookmark"));
    try std.testing.expect(!legendOffers(&facade_impl, "Rewind"));

    // Bookmark names the move it pins.
    try std.testing.expect(!try app.turn());
    try std.testing.expectEqualStrings(std.fmt.comptimePrint(bookmark_command.BOOKMARK_SET_FMT, .{1}), facade_impl.last_render_msg.?);

    // Two fills leave the bookmark behind the pointer, so Rewind joins the line.
    try std.testing.expect(!try app.turn());
    try std.testing.expect(!try app.turn());
    try std.testing.expectEqual(@as(usize, 3), app.engine.state.history.pointer);
    try std.testing.expect(legendOffers(&facade_impl, "Rewind"));

    // Rewind returns to the bookmarked move in one step.
    try std.testing.expect(!try app.turn());
    try std.testing.expectEqualStrings(std.fmt.comptimePrint(bookmark_command.REWOUND_FMT, .{1}), facade_impl.last_render_msg.?);
    try std.testing.expectEqual(@as(usize, 1), app.engine.state.history.pointer);
    try std.testing.expectEqual(cell.CellValue.four, app.engine.state.board.getCellValue(0, 2));
    try std.testing.expectEqual(cell.CellValue.zero, app.engine.state.board.getCellValue(0, 3));
    try std.testing.expectEqual(cell.CellValue.zero, app.engine.state.board.getCellValue(0, 5));
    // At the bookmark there is nothing to rewind to, and Redo still has work.
    try std.testing.expect(!legendOffers(&facade_impl, "Rewind"));
    try std.testing.expect(app.engine.getLegend(cfg.auto_save).redo);

    // Redo replays one undone move, which leaves Rewind able to act again.
    try std.testing.expect(!try app.turn());
    try std.testing.expectEqual(@as(usize, 2), app.engine.state.history.pointer);
    try std.testing.expectEqual(cell.CellValue.six, app.engine.state.board.getCellValue(0, 3));
    try std.testing.expectEqual(cell.CellValue.zero, app.engine.state.board.getCellValue(0, 5));
    try std.testing.expect(legendOffers(&facade_impl, "Rewind"));

    // An undo that lands on the bookmark keeps it; the next undo is below it, so it is forgotten.
    try std.testing.expect(!try app.turn());
    try std.testing.expectEqual(@as(?u16, 1), app.engine.state.bookmark);
    try std.testing.expect(!legendOffers(&facade_impl, "Rewind"));
    try std.testing.expect(!try app.turn());
    try std.testing.expectEqual(@as(?u16, null), app.engine.state.bookmark);
    try std.testing.expect(!legendOffers(&facade_impl, "Rewind"));

    // Redo past where the bookmark sat does not bring it back.
    try std.testing.expect(!try app.turn());
    try std.testing.expectEqual(@as(usize, 1), app.engine.state.history.pointer);
    try std.testing.expectEqual(@as(?u16, null), app.engine.state.bookmark);
    try std.testing.expect(!legendOffers(&facade_impl, "Rewind"));
    try std.testing.expectEqual(@as(usize, 0), facade_impl.error_calls);
}

test {
    _ = @import("../../test/parity/native.zig");
}
