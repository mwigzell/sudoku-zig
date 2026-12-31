// Cross-front-end parity, native side: every shared scenario runs through the real `Sudoku`
// loop (startup flow, then `turn` per step) with a scripted renderer and an in-memory folder.
// Each run records the steps core issued and the shell's answers; the transcripts are written
// for the web and Android runs (`src/wasm/flows/parity.test.mjs`) to compare against. Inside a
// declared parity window the arms differ on purpose, so the run stops and says why.
// Every allocation here runs under `std.testing.allocator`.
// leak-checked-by: parity scenarios: native shell meets every shared scenario and writes its transcripts
const std = @import("std");
const shell = @import("../../native/shell/shell.zig");
const facade_mod = @import("../../core/renderer/facade.zig");
const snapshot_mod = @import("../../core/snapshot.zig");
const flow_mod = @import("../../core/flow/mod.zig");
const command = @import("../../core/command.zig");
const config = @import("../../core/config.zig");
const config_table = @import("../../core/config_table.zig");
const legend_mod = @import("../../core/renderer/legend.zig");
const stopwatch_mod = @import("../../core/stopwatch.zig");
const board = @import("../../core/board/board.zig");
const cell = @import("../../core/board/cell.zig");
const puzzle_gen = @import("../../core/puzzle_gen/mod.zig");
const game_engine = @import("../../core/engine/game_engine.zig");
const config_store = @import("../../core/config_store.zig");
const SaveHandle = @import("../../core/save_handle.zig").SaveHandle;
const test_defaults = @import("../config_defaults.zig");
const MemoryTransport = @import("../support/memory_transport.zig").MemoryTransport;
const save_defaults = @import("../../core/save_defaults.zig");
const storage = @import("../../native/shell/storage.zig");

const SCENARIOS_PATH = "src/test/fixtures/parity_scenarios.json";
const TRANSCRIPTS_DIR = ".zig-cache/parity";
const TRANSCRIPTS_FILE = "native.json";
/// The variable a parity window sets to its issue number; the build sets it only for a window it accepted.
const PARITY_OFF_ENV = "SUDOKU_PARITY_OFF";
const FOLDER_PREFIX = MemoryTransport.DIR ++ "/";
/// A settings folder no write can create, for scenarios where storing settings fails.
const UNWRITABLE_DATA_DIR = "/dev/null/sudoku";
/// The file an `import` step's text is read from.
const IMPORT_NAME = "puzzle.txt";
/// The file Export's picker suggests, and so the one a scenario's Export writes.
const EXPORT_NAME = "puzzle.txt";

/// The issue whose declared parity window turns this run off, or null when parity is on.
/// The value is the issue number as text: the build's guard already refused a window that is not live.
fn parityWindowIssue() ?[:0]const u8 {
    const raw = std.c.getenv(PARITY_OFF_ENV) orelse return null;
    const issue = std.mem.sliceTo(raw, 0);
    return if (issue.len == 0) null else issue;
}

const Move = struct { row: u8, col: u8, digit: u8 };
const CellAt = struct { row: u8, col: u8 };
/// A navigate step: a direction name and its unit (`cell` when absent).
const MoveAt = struct { direction: []const u8, unit: ?[]const u8 = null };
/// One cell's expected value; `marks` (bit `k` = digit `k + 1`) is checked when given.
const Probe = struct { row: u8, col: u8, value: u8, given: bool, marks: ?board.MarkSet = null };
/// One cell's expected marks in the final state's `marks` array: a literal golden, independent of
/// the cross-arm diff, so the field is proven populated and not only carried.
const FinalMark = struct { row: u8, col: u8, marks: board.MarkSet };

/// A saved game: `puzzle_line` with the player's `moves` on top. `corrupt` stores bytes that are no saved game.
const SavedFile = struct {
    name: []const u8,
    puzzle_line: []const u8 = "",
    moves: []const Move = &.{},
    corrupt: bool = false,
    missing: bool = false,
};

const World = struct {
    fail_writes: []const []const u8 = &.{},
    fail_reads: []const []const u8 = &.{},
    /// A settings folder no read can use (a file taken by a directory, or a path no file lives at).
    settings_fail: bool = false,
    /// A settings file that reads and refuses writes: the pointer write fails on the file itself,
    /// the cause a full disk or a folder this user may not write leaves behind.
    settings_unwritable: bool = false,
    /// `cancelled` or `failed`: what the staged generator answers instead of a puzzle.
    generate: ?[]const u8 = null,
};

const Step = struct {
    fill: ?Move = null,
    clear: ?CellAt = null,
    fill_first_empty: ?bool = null,
    undo: ?bool = null,
    redo: ?bool = null,
    hint: ?bool = null,
    hint_at: ?CellAt = null,
    bookmark: ?bool = null,
    rewind: ?bool = null,
    reset: ?bool = null,
    solve: ?bool = null,
    paste: ?[]const u8 = null,
    open: ?SavedFile = null,
    import: ?[]const u8 = null,
    save: ?bool = null,
    save_as: ?[]const u8 = null,
    copy: ?bool = null,
    help: ?bool = null,
    game_info: ?bool = null,
    time: ?bool = null,
    /// `pause` or `play`: the stopwatch command.
    stopwatch: ?[]const u8 = null,
    /// Moves the scenario's fake clock on; it is not a command.
    advance_ms: ?u64 = null,
    /// The button the next prompt presses, whatever its default (the Time dialog's Pause).
    press: ?usize = null,
    /// Time the clock moves on while the dialog stays up: the one that button opens, or, with no press, the
    /// one the command opens.
    then_ms: u64 = 0,
    new: ?[]const u8 = null,
    @"export": ?bool = null,
    toggle_auto_save: ?bool = null,
    toggle_region: ?bool = null,
    set_theme: ?[]const u8 = null,
    toggle_warn_solvability: ?bool = null,
    set_difficulty: ?[]const u8 = null,
    set_log_level: ?[]const u8 = null,
    toggle_auto_restore: ?bool = null,
    toggle_auto_new: ?bool = null,
    toggle_pencil_mode: ?bool = null,
    toggle_auto_pencil: ?bool = null,
    navigate_absolute: ?CellAt = null,
    navigate_relative: ?MoveAt = null,
    navigate_end: ?bool = null,
    relaunch: ?bool = null,
    // Steps where the player backs out or the clipboard fails: every arm carries them out.
    open_cancel: ?bool = null,
    import_cancel: ?bool = null,
    save_as_cancel: ?bool = null,
    export_cancel: ?bool = null,
    paste_fails: ?bool = null,
    copy_fails: ?bool = null,
};

/// A scenario's Config overrides: a JSON object of saved Config members (see `scenarioConfig`).
const ScenarioConfig = std.json.Value;

const Settings = struct { auto_save: ?bool = null, show_region: ?bool = null, theme: ?[]const u8 = null, auto_pencil: ?bool = null };
const Legend = struct { undo: ?bool = null, redo: ?bool = null, rewind: ?bool = null };

/// Outcomes every front end that runs the scenario must meet, on top of matching each other.
const Expect = struct {
    questions: ?usize = null,
    errors: ?usize = null,
    /// The stopwatch labels the game was drawn with, in order.
    stopwatch_labels: ?[]const []const u8 = null,
    solved_after_startup: ?bool = null,
    written: ?[]const []const u8 = null,
    /// What the scenario's forget step answered: `forgotten`, `refused:<reason>`, or `failed`.
    forget: ?[]const u8 = null,
    settings: ?Settings = null,
    legend: ?Legend = null,
    probes: []const Probe = &.{},
    /// Cells whose marks the final state's `marks` array must report: a literal golden, independent
    /// of the cross-arm diff, so the field is proven populated and not only carried.
    final_marks: []const FinalMark = &.{},
    /// The cell drawn as selected after the steps.
    selected: ?CellAt = null,
    /// The Help entry id the last `show_help` step carried; a literal golden, independent of the cross-arm diff.
    help_focus: ?[]const u8 = null,
    /// Nothing is drawn as selected after the steps.
    nothing_selected: ?bool = null,
    /// The Pencil switch drawn after the steps.
    is_pencil: ?bool = null,
    /// The shaded region (cell indices, board order) drawn after the steps; a golden literal so
    /// the scenario pins that Show Region re-shades the right cells, not only that it shades some.
    region: ?[]const usize = null,
    /// The cells (indices, board order) drawn hilighted after the steps; a golden literal.
    hilight: ?[]const usize = null,
    /// Nothing is drawn hilighted after the steps.
    nothing_hilighted: ?bool = null,
    /// The cells (indices, board order) drawn as conflicting after the steps, givens included; a golden literal.
    conflicts: ?[]const usize = null,
    /// The cell drawn as the fill that killed the board after the steps; a golden literal.
    dead_cell: ?CellAt = null,
    /// No cell is drawn as the fill that killed the board after the steps.
    no_dead_cell: ?bool = null,
};

/// What a scenario presses on the generated-puzzle offer; the offer's buttons are not a yes/no question.
const OfferAnswer = enum {
    cancel,
    retry,
    @"continue",

    /// The label of the offer button this answer presses.
    fn label(self: OfferAnswer) []const u8 {
        return switch (self) {
            .cancel => flow_mod.step.GENERATED_CANCEL_LABEL,
            .retry => flow_mod.step.GENERATED_RETRY_LABEL,
            .@"continue" => flow_mod.step.GENERATED_CONTINUE_LABEL,
        };
    }
};

const Scenario = struct {
    name: []const u8,
    summary: []const u8,
    config: ?ScenarioConfig = null,
    current_file: ?SavedFile = null,
    files: []const SavedFile = &.{},
    puzzle_line: ?[]const u8 = null,
    world: World = .{},
    /// The button each question presses, in order: `default`, `dismiss`, or a button's label in lower case.
    answers: []const []const u8 = &.{},
    /// The presses on each generated-puzzle offer in order; Continue once they run out.
    offer_answers: []const OfferAnswer = &.{},
    steps: []const Step = &.{},
    expect: Expect = .{},
};

const Scenarios = struct {
    flowless_commands: std.json.ArrayHashMap([]const u8),
    scenarios: []const Scenario,
};

/// One step core issued and the shell's answer; null fields are left out of the transcript.
const Event = struct {
    step: []const u8,
    type: ?[]const u8 = null,
    title: ?[]const u8 = null,
    text: ?[]const u8 = null,
    buttons: ?[]const []const u8 = null,
    /// The Generating dialog's enabled buttons, by label.
    enabled: ?[]const []const u8 = null,
    /// The button dismissing the prompt answers, if any.
    dismiss: ?usize = null,
    /// The shape of each button, when the prompt has shapes.
    icons: ?[]const []const u8 = null,
    /// True when the prompt's text changes while it is open.
    live: ?bool = null,
    name: ?[]const u8 = null,
    replace: ?bool = null,
    delete: ?bool = null,
    status: ?[]const u8 = null,
    loaded: ?bool = null,
    /// The stopwatch label core drew with the game.
    stopwatch: ?[]const u8 = null,
    difficulty: ?[]const u8 = null,
    answer: ?Answer = null,
};

const Answer = struct {
    pressed: ?usize = null,
    wrote: ?[]const u8 = null,
    read: ?[]const u8 = null,
    generated: ?[]const u8 = null,
    outcome: ?[]const u8 = null,
    /// What a forget did: `forgotten`, `refused:<reason>`, or `failed`.
    forgot: ?[]const u8 = null,
    name: ?[]const u8 = null,
};

/// The transcript's event, under the name `StepDescriber` declares it by.
const TranscriptEvent = Event;

/// What the native recorder writes into the transcript for each step in core's interface: the fields the
/// step carries, in the transcript's terms. A step that carries nothing the transcript compares has an empty method.
const StepDescriber = struct {
    recorder: *Recorder,

    pub const Error = std.mem.Allocator.Error;
    pub const Event = TranscriptEvent;

    /// `save`: the file's base name and whether replacing it was allowed.
    pub fn describeSave(self: *StepDescriber, event: *TranscriptEvent, write: flow_mod.step.GameWrite) Error!void {
        event.name = try self.recorder.baseName(write.target.locator);
        event.replace = write.replace;
    }

    /// `save_as`: the terminal types Save As's file where a picker suggests one, so only `replace` is compared.
    pub fn describeSaveAs(_: *StepDescriber, event: *TranscriptEvent, write: flow_mod.step.GameWrite) Error!void {
        event.replace = write.replace;
    }

    /// `autosave`: described as `save` is.
    pub fn describeAutosave(self: *StepDescriber, event: *TranscriptEvent, write: flow_mod.step.GameWrite) Error!void {
        return self.describeSave(event, write);
    }

    /// `export_puzzle`: the file's base name.
    pub fn describeExportPuzzle(self: *StepDescriber, event: *TranscriptEvent, name: []const u8) Error!void {
        event.name = try self.recorder.baseName(name);
    }

    /// `restore`: the web host serves the current file at a fixed address, so it compares without its path.
    pub fn describeRestore(_: *StepDescriber, _: *TranscriptEvent, _: []const u8) Error!void {}

    /// `open`: carries nothing the transcript compares.
    pub fn describeOpen(_: *StepDescriber, _: *TranscriptEvent, _: ?[]const u8) Error!void {}

    /// `import_puzzle`: carries nothing the transcript compares.
    pub fn describeImportPuzzle(_: *StepDescriber, _: *TranscriptEvent, _: ?[]const u8) Error!void {}

    /// `paste_puzzle`: carries nothing the transcript compares.
    pub fn describePastePuzzle(_: *StepDescriber, _: *TranscriptEvent) Error!void {}

    /// `prompt_message`: the prompt as the player reads it.
    pub fn describePromptMessage(self: *StepDescriber, event: *TranscriptEvent, prompt: flow_mod.PromptMessage) Error!void {
        const recorder = self.recorder;
        event.type = @tagName(prompt.type);
        event.title = try recorder.text(prompt.title);
        event.text = try recorder.text(prompt.text);
        const buttons = try recorder.arena.alloc([]const u8, prompt.buttons.len);
        for (prompt.buttons, buttons) |label, *out| out.* = try recorder.arena.dupe(u8, label);
        event.buttons = buttons;
        event.dismiss = prompt.dismissAnswer();
        if (prompt.icons.len > 0) event.icons = prompt.icons;
        if (prompt.live) event.live = true;
    }

    /// `generated_ready`: the buttons the dialog enables, by label.
    pub fn describeGeneratedReady(self: *StepDescriber, event: *TranscriptEvent, ready: flow_mod.step.GeneratedReady) Error!void {
        var labels: [flow_mod.step.GENERATING_BUTTON_COUNT][]const u8 = undefined;
        event.enabled = try self.recorder.arena.dupe([]const u8, ready.dialog.enabledLabels(&labels));
    }

    /// `show_game`: the status line and whether the game was replaced. The file it is bound to is a platform's.
    pub fn describeShowGame(self: *StepDescriber, event: *TranscriptEvent, game: flow_mod.step.ShowGame) Error!void {
        const recorder = self.recorder;
        event.status = if (game.snapshot.status().text) |s| (if (s.len == 0) null else try recorder.text(s)) else null;
        event.loaded = if (game.loaded) true else null;
        const label = game.snapshot.stopwatch().label.slice();
        event.stopwatch = if (label.len == 0) null else try recorder.text(label);
    }

    /// `resolve_default_target`: carries nothing the transcript compares.
    pub fn describeResolveDefaultTarget(_: *StepDescriber, _: *TranscriptEvent) Error!void {}

    /// `generate_game`: the difficulty.
    pub fn describeGenerateGame(_: *StepDescriber, event: *TranscriptEvent, difficulty: puzzle_gen.Difficulty) Error!void {
        event.difficulty = @tagName(difficulty);
    }

    /// `forget_locator`: whether the file is deleted too. The web host serves the current file at a fixed
    /// address, so forgetting it compares without its name.
    pub fn describeForgetLocator(_: *StepDescriber, event: *TranscriptEvent, forget: flow_mod.step.ForgetLocator) Error!void {
        event.delete = forget.delete;
    }

    /// `persist_config`: carries nothing the transcript compares.
    pub fn describePersistConfig(_: *StepDescriber, _: *TranscriptEvent, _: config.Config) Error!void {}

    /// `copy_puzzle`: carries nothing the transcript compares.
    pub fn describeCopyPuzzle(_: *StepDescriber, _: *TranscriptEvent) Error!void {}

    /// `show_help`: the entry id core asks the viewer to list first, when it names one.
    pub fn describeShowHelp(self: *StepDescriber, event: *TranscriptEvent, focus: ?[]const u8) Error!void {
        self.recorder.last_help_focus = if (focus) |id| try self.recorder.text(id) else null;
        if (focus) |id| event.text = try self.recorder.text(id);
    }

    /// `show_game_info`: the sentences as the player reads them.
    pub fn describeShowGameInfo(self: *StepDescriber, event: *TranscriptEvent, text: []const u8) Error!void {
        event.text = try self.recorder.text(text);
    }

    /// `show_status`: the sentence as the player reads it.
    pub fn describeShowStatus(self: *StepDescriber, event: *TranscriptEvent, status: []const u8) Error!void {
        event.text = try self.recorder.text(status);
    }

    /// `done`: carries nothing the transcript compares.
    pub fn describeDone(_: *StepDescriber, _: *TranscriptEvent) Error!void {}
};

const FinalConfig = struct {
    difficulty: []const u8,
    log_level: []const u8,
    theme: []const u8,
    show_region: bool,
    warn_solvability: bool,
    auto_restore: bool,
    auto_new: bool,
    auto_save: bool,
};

/// The game once the steps are done.
const Final = struct {
    cells: []const u8,
    givens: []const u8,
    /// The marks drawn in every cell, row by row: core's drawing rule, not the player's own planes.
    marks: []const board.MarkSet,
    undo: bool,
    redo: bool,
    /// Rewind to Bookmark: offered only while a bookmark sits behind the current move.
    rewind: bool,
    status: ?[]const u8,
    /// The selected cell the board was last drawn with.
    selected: ?CellAt,
    /// The shaded cells' indices (row * 9 + col) the board was last drawn with.
    region: ?[]const usize,
    /// The indices of the cells the board was last drawn hilighted; null when none.
    hilight: ?[]const usize,
    /// The Pencil switch the board was last drawn with.
    is_pencil: bool,
    /// The cell the board was last drawn as the fill that killed it; null when none.
    dead_cell: ?CellAt,
    config: FinalConfig,
};

const Transcript = struct { name: []const u8, events: []const Event, final: Final };

/// Scenario answer naming the rightmost button, the one Enter chooses.
const ANSWER_DEFAULT: []const u8 = "default";
/// Scenario answer naming the button that dismissing the prompt presses (the first when none does).
const ANSWER_DISMISS: []const u8 = "dismiss";

/// The index of the button a scenario answer names: `default`, `dismiss`, or a button's label in lower case.
fn pressNamed(prompt: flow_mod.PromptMessage, name: []const u8) !usize {
    if (std.mem.eql(u8, name, ANSWER_DEFAULT)) return prompt.defaultAnswer();
    if (std.mem.eql(u8, name, ANSWER_DISMISS)) return prompt.dismissAnswer() orelse 0;
    for (prompt.buttons, 0..) |label, i| {
        if (std.ascii.eqlIgnoreCase(label, name)) return i;
    }
    return error.UnknownAnswer;
}

test "pressNamed picks default, dismiss and any button by its label" {
    const three: flow_mod.PromptMessage = .{
        .type = .warning,
        .title = "t",
        .text = "x",
        .buttons = &.{ "Cancel", "Skip it", "Save" },
        .cancel = 0,
    };
    try std.testing.expectEqual(@as(usize, 2), try pressNamed(three, ANSWER_DEFAULT));
    try std.testing.expectEqual(@as(usize, 0), try pressNamed(three, ANSWER_DISMISS));
    try std.testing.expectEqual(@as(usize, 1), try pressNamed(three, "skip it"));
    try std.testing.expectError(error.UnknownAnswer, pressNamed(three, "nope"));
}

/// Records what one run showed and answers its prompts from the scenario.
const Recorder = struct {
    arena: std.mem.Allocator,
    events: std.ArrayListUnmanaged(Event) = .empty,
    answers: []const []const u8 = &.{},
    answered: usize = 0,
    offer_answers: []const OfferAnswer = &.{},
    offers_answered: usize = 0,
    /// The command the next `turn` reads.
    pending: ?command.Command = null,
    last_status: ?[]const u8 = null,
    last_selected: ?CellAt = null,
    last_region: ?[]const usize = null,
    last_hilight: ?[]const usize = null,
    last_conflicts: ?[]const usize = null,
    last_dead_cell: ?CellAt = null,
    last_is_pencil: bool = false,
    /// The entry id the last `show_help` step named, null when it named none.
    last_help_focus: ?[]const u8 = null,
    recording: bool = true,
    /// What the player types when the shell asks for text: null cancels, as a `*_cancel` step does.
    text_reply: ?[]const u8 = null,
    /// A button the next question presses in place of the scenario's answer; spent by that question.
    press_next: ?usize = null,
    /// Clock time that passes after `press_next` is pressed, while the dialog it opens is up.
    press_then_ms: u64 = 0,
    /// The time owed to the prompt now showing.
    dialog_ms: u64 = 0,
    /// The scenario's clock, which `press_then_ms` moves on.
    clock: ?*stopwatch_mod.FakeClock = null,

    fn asFacade(self: *Recorder) facade_mod.Facade {
        return facade_mod.Make(Recorder).make(self);
    }

    fn observer(self: *Recorder) shell.Sudoku.StepObserver {
        return .{ .ctx = @ptrCast(self), .onStep = onStep };
    }

    /// Keeps the status line, selection and region the board was last drawn with, for the final state.
    pub fn render(self: *Recorder, snapshot: facade_mod.GameSnapshot) !void {
        self.last_status = if (snapshot.status().text) |m| (if (m.len == 0) null else self.text(m) catch return error.System) else null;
        self.last_selected = if (snapshot.selected()) |s| .{ .row = s.row, .col = s.col } else null;
        self.last_region = self.regionCells(snapshot) catch return error.System;
        self.last_hilight = self.hilightCells(snapshot) catch return error.System;
        self.last_conflicts = self.conflictCells(snapshot) catch return error.System;
        self.last_is_pencil = snapshot.isPencil();
        self.last_dead_cell = if (snapshot.deadCell()) |d| .{ .row = d.row, .col = d.col } else null;
    }

    /// The indices of the cells `snapshot` draws as conflicting, in board order; null when none.
    fn conflictCells(self: *Recorder, snapshot: facade_mod.GameSnapshot) !?[]const usize {
        var cells: std.ArrayListUnmanaged(usize) = .empty;
        for (0..board.CELL_COUNT) |i| {
            const row: u4 = @intCast(i / board.DIMENSION_SIZE);
            const col: u4 = @intCast(i % board.DIMENSION_SIZE);
            if (snapshot.isConflicting(row, col)) try cells.append(self.arena, i);
        }
        return if (cells.items.len == 0) null else cells.items;
    }

    /// The indices of the cells `snapshot` draws hilighted, in board order; null when none.
    fn hilightCells(self: *Recorder, snapshot: facade_mod.GameSnapshot) !?[]const usize {
        var cells: std.ArrayListUnmanaged(usize) = .empty;
        for (0..board.CELL_COUNT) |i| {
            const row: u4 = @intCast(i / board.DIMENSION_SIZE);
            const col: u4 = @intCast(i % board.DIMENSION_SIZE);
            if (snapshot.isHilighted(row, col)) try cells.append(self.arena, i);
        }
        return if (cells.items.len == 0) null else cells.items;
    }

    /// The indices of the cells `snapshot` shades as the selected cell's region, in board order; null when none.
    fn regionCells(self: *Recorder, snapshot: facade_mod.GameSnapshot) !?[]const usize {
        var cells: std.ArrayListUnmanaged(usize) = .empty;
        for (0..board.CELL_COUNT) |i| {
            const row: u4 = @intCast(i / board.DIMENSION_SIZE);
            const col: u4 = @intCast(i % board.DIMENSION_SIZE);
            if (snapshot.inRegion(row, col)) try cells.append(self.arena, i);
        }
        return if (cells.items.len == 0) null else cells.items;
    }

    /// A question is answered from the scenario (the default button when the answers run out); an error is acknowledged.
    pub fn promptMessage(self: *Recorder, prompt: flow_mod.PromptMessage) !usize {
        // Time passes while the dialog the last press opened stays up.
        if (self.clock) |clock| clock.ms += self.dialog_ms;
        self.dialog_ms = 0;
        if (self.press_next) |pressed| {
            self.press_next = null;
            self.dialog_ms = self.press_then_ms;
            return pressed;
        }
        if (prompt.buttons.len == 1) return 0;
        if (std.mem.eql(u8, prompt.title, puzzle_gen.GENERATING_TITLE)) return self.pressOffer(prompt);
        var name: []const u8 = ANSWER_DEFAULT;
        if (self.answered < self.answers.len) {
            name = self.answers[self.answered];
            self.answered += 1;
        }
        return pressNamed(prompt, name);
    }

    /// The offer's button the scenario presses next (Continue once its list runs out).
    fn pressOffer(self: *Recorder, prompt: flow_mod.PromptMessage) usize {
        var pressed: OfferAnswer = .@"continue";
        if (self.offers_answered < self.offer_answers.len) {
            pressed = self.offer_answers[self.offers_answered];
            self.offers_answered += 1;
        }
        for (prompt.buttons, 0..) |label, i| {
            if (std.mem.eql(u8, label, pressed.label())) return i;
        }
        return prompt.defaultAnswer();
    }

    /// Help has no transcript of its own: the `show_help` step is recorded, and the player reads nothing.
    pub fn showHelp(_: *Recorder, _: ?[]const u8) !void {}

    /// The player's reply to a text question: the scenario's `text_reply`, null when it cancels.
    pub fn askText(self: *Recorder, _: []const u8) !?[]const u8 {
        return self.text_reply;
    }

    /// The scenario step being run, once; then quit, so `turn()` returns.
    pub fn getCommandInput(
        self: *Recorder,
        _: []const []const u8,
        _: config.Config,
    ) !command.ParseCommandResult {
        const cmd = self.pending orelse return .{ .valid = .{ .quit = {} } };
        self.pending = null;
        return .{ .valid = cmd };
    }

    /// Generation progress is not a flow step, so it is not recorded.
    pub fn reportGenProgress(_: *Recorder, _: puzzle_gen.GenProgressEvent) !void {}

    /// The recorder's text lives in the run's arena.
    pub fn deinit(_: *Recorder) void {}

    /// Text as the player reads it, without the folder the in-memory transport puts names in.
    fn text(self: *Recorder, raw: []const u8) ![]const u8 {
        return std.mem.replaceOwned(u8, self.arena, raw, FOLDER_PREFIX, "");
    }

    fn baseName(self: *Recorder, path: []const u8) ![]const u8 {
        return self.arena.dupe(u8, std.fs.path.basename(path));
    }

    fn onStep(ctx: *anyopaque, step: flow_mod.Step, answer: ?flow_mod.Input) void {
        const self: *Recorder = @ptrCast(@alignCast(ctx));
        if (!self.recording) return;
        const event = self.describe(step, answer) catch @panic("parity: out of memory recording a step");
        self.events.append(self.arena, event) catch @panic("parity: out of memory recording a step");
    }

    fn describe(self: *Recorder, step: flow_mod.Step, answer: ?flow_mod.Input) !Event {
        var event: Event = .{ .step = @tagName(step) };
        var describer = StepDescriber{ .recorder = self };
        try flow_mod.step_handler.describe(StepDescriber, &describer, &event, step);
        if (answer) |a| event.answer = try self.describeAnswer(a);
        return event;
    }

    /// The answer to a write step: its outcome, and for a success the base name of the file written.
    fn describeWrote(self: *Recorder, wrote: flow_mod.Wrote) !Answer {
        switch (wrote) {
            .ok => |written| {
                const name = try self.baseName(written.locator);
                return .{ .wrote = "ok", .name = name };
            },
            else => return .{ .wrote = @tagName(wrote) },
        }
    }

    fn describeAnswer(self: *Recorder, input: flow_mod.Input) !?Answer {
        return switch (input) {
            .start, .ack => null,
            .default_target => |target| .{ .name = try self.baseName(target.locator) },
            .pressed => |i| .{ .pressed = i },
            .wrote => |wrote| try self.describeWrote(wrote),
            .read => |r| .{ .read = @tagName(r) },
            .generated => |g| .{ .generated = @tagName(g) },
            .persisted, .copied => |o| .{ .outcome = @tagName(o) },
            // What a forget did, so a front end that forgets differently fails parity here.
            .forgot => |forgot| .{ .forgot = switch (forgot) {
                .forgotten => "forgotten",
                .refused => |reason| try std.fmt.allocPrint(self.arena, "refused:{s}", .{@tagName(reason)}),
                .failed => "failed",
            } },
        };
    }
};

/// A scenario's `config` object is applied over the test defaults by core's own config reader, so a
/// new Config field needs no change here.
fn scenarioConfig(overrides: ?std.json.Value) !config.Config {
    var cfg = test_defaults.testConfigDefaults();
    const object = (overrides orelse return cfg).object;
    try rejectUnknownFields(object);
    try config_store.applyObject(&cfg, object);
    return cfg;
}

/// `applyObject` ignores members it does not know (a newer app's), which would let a typo in a
/// fixture pass silently; a scenario names only real config table rows.
fn rejectUnknownFields(object: std.json.ObjectMap) !void {
    for (object.keys()) |key| {
        if (!isConfigRow(key)) return error.UnknownConfigField;
    }
}

fn isConfigRow(key: []const u8) bool {
    for (config_table.rows) |r| {
        if (std.mem.eql(u8, r.field, key)) return true;
    }
    return false;
}

/// Bytes of a saved game file, owned by `gpa`.
fn savedGame(gpa: std.mem.Allocator, cfg: config.Config, file: SavedFile) ![]u8 {
    if (file.corrupt) return gpa.dupe(u8, "this is not a saved game");
    var engine = try game_engine.GameEngine.init(puzzle_gen.PuzzleGen.default(), cfg);
    defer engine.deinit();
    _ = engine.newFromOneLinePuzzle(file.puzzle_line);
    for (file.moves) |m| {
        const event = engine.exec(.{ .fill = .{ .row = @intCast(m.row), .col = @intCast(m.col), .digit = cell.rawToCellValue(m.digit) } });
        if (event != .ok) return error.SetupMoveRejected;
    }
    return engine.toSaveFormat(gpa);
}

/// Stores a scenario file where the shell finds it by name. Native keeps the default file in the
/// data dir, so a file with the default name is stored there too.
fn putFile(gpa: std.mem.Allocator, cfg: config.Config, transport: *MemoryTransport, data_dir: []const u8, file: SavedFile) !void {
    if (file.missing) return;
    const bytes = try savedGame(gpa, cfg, file);
    defer gpa.free(bytes);
    const path = try std.fmt.allocPrint(gpa, FOLDER_PREFIX ++ "{s}", .{file.name});
    defer gpa.free(path);
    try transport.put(path, bytes);
    if (!std.mem.eql(u8, file.name, save_defaults.DEFAULT_SAVE_FILE)) return;
    const default_path = try std.fmt.allocPrint(gpa, "{s}/{s}", .{ data_dir, file.name });
    defer gpa.free(default_path);
    try transport.put(default_path, bytes);
}

/// First empty cell and the lowest digit that does not repeat in its row, column or box.
fn firstEmptyLegalFill(view: board.Board.BoardView) !command.FillData {
    for (0..9) |r| for (0..9) |c| {
        const row: u4 = @intCast(r);
        const col: u4 = @intCast(c);
        if (view.get(row, col) != .zero) continue;
        digit: for (1..10) |d| {
            const value = cell.rawToCellValue(@intCast(d));
            for (0..9) |i| {
                const k: u4 = @intCast(i);
                const box_row: u4 = @intCast(r / 3 * 3 + i / 3);
                const box_col: u4 = @intCast(c / 3 * 3 + i % 3);
                if (view.get(row, k) == value or view.get(k, col) == value or view.get(box_row, box_col) == value) continue :digit;
            }
            return .{ .row = row, .col = col, .digit = value };
        }
    };
    return error.NoLegalFill;
}

/// The command a scenario step issues; `view` picks the cell for `fill_first_empty`, and a
/// config step is the `set_config` the menus send from `cfg`.
fn stepCommand(step: Step, view: ?board.Board.BoardView, cfg: config.Config) !command.Command {
    if (configChange(step, cfg)) |change| return .{ .set_config = change };
    if (step.fill) |m| return .{ .fill = .{ .row = @intCast(m.row), .col = @intCast(m.col), .digit = cell.rawToCellValue(m.digit) } };
    if (step.clear) |at| return .{ .clear = .{ .row = @intCast(at.row), .col = @intCast(at.col) } };
    if (step.fill_first_empty != null) return .{ .fill = if (view) |v| try firstEmptyLegalFill(v) else .{ .row = 0, .col = 0, .digit = .zero } };
    if (step.undo != null) return .{ .undo = {} };
    if (step.redo != null) return .{ .redo = {} };
    if (step.bookmark != null) return .{ .bookmark = {} };
    if (step.rewind != null) return .{ .rewind = {} };
    if (step.hint != null) return .{ .hint = .{} };
    if (step.hint_at) |at| return .{ .hint = .{ .row = @intCast(at.row), .col = @intCast(at.col) } };
    if (step.reset != null) return .{ .reset = {} };
    if (step.solve != null) return .{ .solve = {} };
    if (step.paste != null) return .{ .paste = .{ .line = null } };
    if (step.open) |file| return .{ .open = .{ .path = file.name } };
    if (step.import != null) return .{ .import = .{ .path = IMPORT_NAME } };
    if (step.save != null) return .{ .save = .{ .path = null } };
    if (step.save_as != null) return .{ .save_as = .{ .path = null } };
    if (step.copy != null) return .{ .copy = {} };
    if (step.help != null) return .{ .help = {} };
    if (step.game_info != null) return .{ .game_info = {} };
    if (step.time != null) return .{ .time = {} };
    if (step.stopwatch) |name| {
        const action = std.meta.stringToEnum(command.StopwatchAction, name) orelse return error.UnknownStopwatchAction;
        return .{ .stopwatch = action };
    }
    if (step.new) |name| return .{ .new = .{ .difficulty = std.meta.stringToEnum(config.Difficulty, name) orelse return error.UnknownDifficulty } };
    if (step.@"export" != null) return .{ .@"export" = .{ .path = null } };
    if (step.toggle_pencil_mode != null) return .{ .toggle_pencil_mode = {} };
    if (step.navigate_absolute) |at| return .{ .navigate = cellTarget(at) };
    if (step.navigate_relative) |m| return .{ .navigate = try navigateMove(m) };
    if (step.navigate_end != null) return .{ .navigate = .{ .none = {} } };
    if (step.open_cancel != null) return .{ .open = .{ .path = null } };
    if (step.import_cancel != null) return .{ .import = .{ .path = null } };
    if (step.save_as_cancel != null) return .{ .save_as = .{ .path = null } };
    if (step.export_cancel != null) return .{ .@"export" = .{ .path = null } };
    if (step.paste_fails != null) return .{ .paste = .{ .line = null } };
    if (step.copy_fails != null) return .{ .copy = {} };
    return error.UnknownScenarioStep;
}

/// A navigate step's target cell, as core's type.
fn cellTarget(at: CellAt) command.NavigateData {
    const cell_data: command.SelectData = .{ .row = @intCast(at.row), .col = @intCast(at.col) };
    return .{ .cell = cell_data };
}

/// The move a navigate step names, as core's types.
fn navigateMove(m: MoveAt) !command.NavigateData {
    const direction = std.meta.stringToEnum(command.Direction, m.direction) orelse return error.UnknownDirection;
    const unit = if (m.unit) |name| std.meta.stringToEnum(command.MoveUnit, name) orelse return error.UnknownUnit else .cell;
    return .{ .move = .{ .direction = direction, .unit = unit } };
}

/// A config step's change: toggles flip the field's value in `cfg`, choices go by name.
fn configChange(step: Step, cfg: config.Config) ?config_table.Change {
    const row = config_table.row;
    if (step.toggle_auto_save != null) return config_table.toggle(cfg, row("auto_save"));
    if (step.toggle_region != null) return config_table.toggle(cfg, row("show_region"));
    if (step.toggle_auto_pencil != null) return config_table.toggle(cfg, row("auto_pencil"));
    if (step.toggle_warn_solvability != null) return config_table.toggle(cfg, row("warn_solvability"));
    if (step.toggle_auto_restore != null) return config_table.toggle(cfg, row("auto_restore"));
    if (step.toggle_auto_new != null) return config_table.toggle(cfg, row("auto_new"));
    if (step.set_theme) |name| return .{ .field = row("theme").field, .value = .{ .choice = name } };
    if (step.set_difficulty) |name| return .{ .field = row("difficulty").field, .value = .{ .choice = name } };
    if (step.set_log_level) |name| return .{ .field = row("log_level").field, .value = .{ .choice = name } };
    return null;
}

/// The file name the player types when the shell asks for one at Save As or Export, as the web run's
/// picker answers it; null is the player backing out. Other steps never ask.
fn typedName(step: Step) ?[]const u8 {
    if (step.save_as) |name| return name;
    if (step.@"export" != null) return EXPORT_NAME;
    return null;
}

/// The reason a staged failed generation reports; the transcript records only that it failed.
const STAGED_GENERATION_FAILURE = "parity: the staged generator failed on purpose";

/// A generator that answers what the scenario's world says (`cancelled` or `failed`) instead of a puzzle.
const StagedGeneration = struct {
    /// The world's `generate` value; null leaves the shell's own generator.
    mode: ?[]const u8,

    /// The shell's generator seam for this scenario.
    fn generator(self: *StagedGeneration) shell.Generator {
        return .{ .ctx = self, .run = answer };
    }

    fn answer(ctx: ?*anyopaque, difficulty: puzzle_gen.Difficulty) flow_mod.step.Generated {
        const self: *StagedGeneration = @ptrCast(@alignCast(ctx.?));
        const mode = self.mode.?;
        if (std.mem.eql(u8, mode, "cancelled")) return .cancelled;
        if (std.mem.eql(u8, mode, "failed")) return .{ .failed = STAGED_GENERATION_FAILURE };
        return .{ .line = puzzle_gen.PuzzleGen.generate(difficulty) };
    }
};

/// What one launch of the shell runs against; a relaunch keeps all of it.
const Rig = struct {
    io: std.Io,
    data_dir: []const u8,
    recorder: *Recorder,
    transport: *MemoryTransport,
    out: *std.Io.Writer,
    staged_generation: *StagedGeneration,
    clock: *stopwatch_mod.FakeClock,

    fn launch(self: Rig, cfg: config.Config) !shell.Sudoku {
        const persist = storage.ConfigPersist.init(self.io, self.data_dir);
        var app = try shell.Sudoku.init(cfg, self.recorder.asFacade(), self.transport.asTransport(), self.out, persist);
        app.engine.clock = self.clock.clock();
        app.step_observer = self.recorder.observer();
        if (self.staged_generation.mode != null) app.generator = self.staged_generation.generator();
        return app;
    }

    fn run(app: *shell.Sudoku, recorder: *Recorder, cmd: command.Command) !void {
        recorder.pending = cmd;
        _ = try app.turn();
    }
};

/// A generator that hands back one fixed puzzle line, for the setup New that loads a scenario's puzzle.
const FixedGeneration = struct {
    line: []const u8,

    fn generator(self: *FixedGeneration) shell.Generator {
        return .{ .ctx = self, .run = answer };
    }

    fn answer(ctx: ?*anyopaque, _: puzzle_gen.Difficulty) flow_mod.step.Generated {
        const self: *FixedGeneration = @ptrCast(@alignCast(ctx.?));
        return .{ .line = self.line };
    }
};

/// Loads a scenario's puzzle the way the web run does: a New whose generator returns `line`. The setup
/// is not part of the scenario, so it records nothing and consumes none of the scenario's answers.
fn loadSetupPuzzle(app: *shell.Sudoku, recorder: *Recorder, line: []const u8) !void {
    const scenario_answers = recorder.answers;
    const scenario_answered = recorder.answered;
    const scenario_offers = recorder.offer_answers;
    const scenario_offers_answered = recorder.offers_answered;
    recorder.answers = &.{};
    recorder.answered = 0;
    recorder.offer_answers = &.{};
    recorder.offers_answered = 0;
    recorder.recording = false;
    var fixed = FixedGeneration{ .line = line };
    const previous = app.generator;
    // Restored on every exit, so a failed setup New leaves neither the fixed generator nor the
    // emptied answers behind.
    defer {
        app.generator = previous;
        recorder.recording = true;
        recorder.answers = scenario_answers;
        recorder.answered = scenario_answered;
        recorder.offer_answers = scenario_offers;
        recorder.offers_answered = scenario_offers_answered;
    }
    app.generator = fixed.generator();
    try Rig.run(app, recorder, .{ .new = .{ .difficulty = .easy } });
}

fn finalState(arena: std.mem.Allocator, app: *shell.Sudoku, recorder: *Recorder) !Final {
    const view = app.engine.eventBoard();
    const cells = try arena.alloc(u8, board.CELL_COUNT);
    const givens = try arena.alloc(u8, board.CELL_COUNT);
    const line = app.engine.toPuzzle();
    for (0..9) |r| for (0..9) |c| {
        const i = r * 9 + c;
        cells[i] = line[i];
        givens[i] = if (view.isGiven(@intCast(r), @intCast(c))) '1' else '0';
    };
    const legend = app.engine.getLegend(app.cfg.auto_save);
    const cfg = app.cfg;
    // The marks the board is drawn with: one source for the whole board, so a divergence in the
    // drawing rule cannot hide in a cell no probe names.
    const drawn = snapshot_mod.build(&app.engine, cfg, game_engine.Status.none);
    const marks = try arena.alloc(board.MarkSet, board.CELL_COUNT);
    for (marks, 0..) |*out, i| {
        const row: u4 = @intCast(i / board.DIMENSION_SIZE);
        const col: u4 = @intCast(i % board.DIMENSION_SIZE);
        out.* = drawn.marks(row, col);
    }
    return .{
        .cells = cells,
        .givens = givens,
        .marks = marks,
        .undo = legend.undo,
        .redo = legend.redo,
        .rewind = legend.rewind,
        .status = recorder.last_status,
        .selected = recorder.last_selected,
        .region = recorder.last_region,
        .hilight = recorder.last_hilight,
        .is_pencil = recorder.last_is_pencil,
        .dead_cell = recorder.last_dead_cell,
        .config = .{
            .difficulty = @tagName(cfg.difficulty),
            .log_level = @tagName(cfg.log_level),
            .theme = @tagName(cfg.theme),
            .show_region = cfg.show_region,
            .warn_solvability = cfg.warn_solvability,
            .auto_restore = cfg.auto_restore,
            .auto_new = cfg.auto_new,
            .auto_save = cfg.auto_save,
        },
    };
}

/// A settings file that reads but refuses writes, staged where the run keeps its settings.
fn stageUnwritableSettings(gpa: std.mem.Allocator, io: std.Io, data_dir: []const u8) !void {
    try config_store.save(gpa, io, data_dir, config.Config.default());
    const config_path = try std.fmt.allocPrint(gpa, "{s}/{s}", .{ data_dir, config_store.file_name });
    defer gpa.free(config_path);
    try std.Io.Dir.cwd().setFilePermissions(io, config_path, .fromMode(0o444), .{});
    // Root writes into a read-only file anyway, so a scenario that needs the refusal says it could
    // not stage itself rather than assert one it never earned.
    const probe = std.Io.Dir.writeFile(std.Io.Dir.cwd(), io, .{ .sub_path = config_path, .data = "", .flags = .{ .truncate = false } });
    if (probe) |_| return error.CannotStageUnwritableSettings else |_| {}
}

fn runScenario(arena: std.mem.Allocator, io: std.Io, data_dir: []const u8, scenario: Scenario) !Transcript {
    const gpa = std.testing.allocator;
    const cfg = try scenarioConfig(scenario.config);
    var recorder = Recorder{ .arena = arena, .answers = scenario.answers, .offer_answers = scenario.offer_answers };
    var transport = MemoryTransport.init(gpa);
    defer transport.deinit();
    transport.fail_writes = scenario.world.fail_writes;
    transport.fail_reads = scenario.world.fail_reads;
    var out = std.Io.Writer.Allocating.init(gpa);
    defer out.deinit();
    if (scenario.world.settings_unwritable) try stageUnwritableSettings(gpa, io, data_dir);
    const settings_dir = if (scenario.world.settings_fail) UNWRITABLE_DATA_DIR else data_dir;
    var staged_generation = StagedGeneration{ .mode = scenario.world.generate };
    // The stopwatch reads this clock, so every arm counts the same milliseconds.
    var fake_clock = stopwatch_mod.FakeClock{};
    recorder.clock = &fake_clock;
    const rig = Rig{
        .io = io,
        .data_dir = settings_dir,
        .recorder = &recorder,
        .transport = &transport,
        .out = &out.writer,
        .staged_generation = &staged_generation,
        .clock = &fake_clock,
    };

    for (scenario.files) |file| try putFile(gpa, cfg, &transport, settings_dir, file);
    if (scenario.current_file) |file| try putFile(gpa, cfg, &transport, settings_dir, file);

    var app = try rig.launch(cfg);
    defer app.deinit();
    const remembered: ?SaveHandle = if (scenario.current_file) |f| SaveHandle.other(f.name) else null;
    try app.runStartupFlow(remembered);
    if (scenario.expect.solved_after_startup) |solved| {
        try std.testing.expectEqual(solved, app.engine.state.board.isSolved());
    }
    if (scenario.puzzle_line) |line| {
        try loadSetupPuzzle(&app, &recorder, line);
        transport.clearWritten();
    }

    for (scenario.steps) |step| {
        if (step.relaunch != null) {
            const written = transport.written.items;
            if (written.len == 0) return error.NothingToRelaunch;
            const path = try gpa.dupe(u8, written[written.len - 1]);
            defer gpa.free(path);
            const next = try rig.launch(app.cfg);
            app.deinit();
            app = next;
            try app.runStartupFlow(SaveHandle.other(path));
            continue;
        }
        if (step.advance_ms) |ms| {
            fake_clock.ms += ms;
            continue;
        }
        if (step.open) |file| try putFile(gpa, cfg, &transport, settings_dir, file);
        if (step.import) |text| try transport.put(FOLDER_PREFIX ++ IMPORT_NAME, text);
        // The shell answers core's paste step from its slot; web sets its clipboard text the same way.
        if (step.paste) |text| try app.clipboard.set(text);
        // A clipboard that cannot be written is, on the terminal, a stdout that refuses the printed puzzle.
        var failing_out: std.Io.Writer = .failing;
        const kept_out = app.out;
        if (step.copy_fails != null) app.out = &failing_out;
        defer app.out = kept_out;
        recorder.text_reply = typedName(step);
        recorder.press_next = step.press;
        recorder.press_then_ms = step.then_ms;
        recorder.dialog_ms = if (step.press == null) step.then_ms else 0;
        try Rig.run(&app, &recorder, try stepCommand(step, app.engine.eventBoard(), app.cfg));
    }

    const written = try arena.alloc([]const u8, transport.written.items.len);
    for (transport.written.items, written) |path, *name| name.* = try arena.dupe(u8, std.fs.path.basename(path));
    const final = try finalState(arena, &app, &recorder);
    try checkExpect(io, settings_dir, scenario.expect, recorder.events.items, written, &app, &recorder, final);
    return .{ .name = scenario.name, .events = recorder.events.items, .final = final };
}

/// The stopwatch labels the events carry, in order, are `want`.
fn expectStopwatchLabels(want: []const []const u8, events: []const Event) !void {
    var next: usize = 0;
    for (events) |e| {
        const label = e.stopwatch orelse continue;
        try std.testing.expect(next < want.len);
        try std.testing.expectEqualStrings(want[next], label);
        next += 1;
    }
    try std.testing.expectEqual(want.len, next);
}

/// The scenario's own expectations, checked here as the web and Android runs check them.
fn checkExpect(io: std.Io, data_dir: []const u8, expect: Expect, events: []const Event, written: []const []const u8, app: *shell.Sudoku, recorder: *const Recorder, final: Final) !void {
    var questions: usize = 0;
    var errors: usize = 0;
    for (events) |e| {
        // The generated-puzzle offer is a question: it carries its enabled buttons, not a prompt's.
        if (e.enabled != null) questions += 1;
        const b = e.buttons orelse continue;
        if (b.len == 1) errors += 1 else questions += 1;
    }
    if (expect.questions) |want| try std.testing.expectEqual(want, questions);
    if (expect.errors) |want| try std.testing.expectEqual(want, errors);
    if (expect.stopwatch_labels) |want| try expectStopwatchLabels(want, events);
    if (expect.written) |want| {
        try std.testing.expectEqual(want.len, written.len);
        for (want, written) |w, got| try std.testing.expectEqualStrings(w, got);
    }
    // The forget's answer is the scenario's expectation too, so a front end that records the step
    // but not what it did fails here and not only in the transcript comparison.
    if (expect.forget) |want| {
        const kind = @tagName(@as(std.meta.Tag(flow_mod.Step), .forget_locator));
        var answered: usize = 0;
        for (events) |e| {
            if (!std.mem.eql(u8, e.step, kind)) continue;
            answered += 1;
            const answer = e.answer orelse return error.ForgetAnswerNotRecorded;
            try std.testing.expectEqualStrings(want, answer.forgot orelse return error.ForgetAnswerNotRecorded);
        }
        try std.testing.expectEqual(@as(usize, 1), answered);
    }
    if (expect.settings) |want| {
        const saved = try config_store.loadOrDefault(std.testing.allocator, io, data_dir);
        if (want.auto_save) |on| try std.testing.expectEqual(on, saved.auto_save);
        if (want.show_region) |on| try std.testing.expectEqual(on, saved.show_region);
        if (want.theme) |name| try std.testing.expectEqualStrings(name, @tagName(saved.theme));
        if (want.auto_pencil) |on| try std.testing.expectEqual(on, saved.auto_pencil);
    }
    if (expect.legend) |want| {
        const got = app.engine.getLegend(app.cfg.auto_save);
        if (want.undo) |on| try std.testing.expectEqual(on, got.undo);
        if (want.redo) |on| try std.testing.expectEqual(on, got.redo);
        if (want.rewind) |on| try std.testing.expectEqual(on, got.rewind);
    }
    const view = app.engine.eventBoard();
    // Probes read the marks the board is drawn with, the same source `final` reports, so a probe
    // and the final state can never mean two different rules.
    const drawn = snapshot_mod.build(&app.engine, app.cfg, game_engine.Status.none);
    for (expect.probes) |p| {
        const row: u4 = @intCast(p.row);
        const col: u4 = @intCast(p.col);
        try std.testing.expectEqual(cell.rawToCellValue(p.value), view.get(row, col));
        try std.testing.expectEqual(p.given, view.isGiven(row, col));
        if (p.marks) |want| try std.testing.expectEqual(want, drawn.marks(row, col));
    }
    // The final state's own `marks` array is the field the transcript carries; pin a literal value
    // so the field is proven populated, not only compared arm against arm.
    for (expect.final_marks) |fm| {
        const row: u4 = @intCast(fm.row);
        const col: u4 = @intCast(fm.col);
        try std.testing.expectEqual(fm.marks, final.marks[@as(usize, row) * board.DIMENSION_SIZE + @as(usize, col)]);
    }
    if (expect.help_focus) |want| try std.testing.expectEqualStrings(want, recorder.last_help_focus orelse return error.NoHelpFocus);
    if (expect.selected) |want| try std.testing.expectEqual(@as(?CellAt, want), recorder.last_selected);
    if (expect.nothing_selected != null) try std.testing.expectEqual(@as(?CellAt, null), recorder.last_selected);
    if (expect.is_pencil) |want| try std.testing.expectEqual(want, recorder.last_is_pencil);
    if (expect.region) |want| try std.testing.expectEqualSlices(usize, want, recorder.last_region orelse return error.RegionNotShaded);
    if (expect.hilight) |want| try std.testing.expectEqualSlices(usize, want, recorder.last_hilight orelse return error.NothingHilighted);
    if (expect.nothing_hilighted != null) try std.testing.expectEqual(@as(?[]const usize, null), recorder.last_hilight);
    if (expect.conflicts) |want| try std.testing.expectEqualSlices(usize, want, recorder.last_conflicts orelse return error.NothingConflicting);
    if (expect.dead_cell) |want| try std.testing.expectEqual(@as(?CellAt, want), recorder.last_dead_cell);
    if (expect.no_dead_cell != null) try std.testing.expectEqual(@as(?CellAt, null), recorder.last_dead_cell);
}

/// Every command reaches core in some scenario, or is named as one no flow runs for.
fn checkEveryCommandCovered(parsed: Scenarios) !void {
    var seen = std.EnumSet(command.CommandTag).empty;
    for (parsed.scenarios) |scenario| for (scenario.steps) |step| {
        if (step.relaunch != null or step.advance_ms != null) continue;
        seen.insert(std.meta.activeTag(try stepCommand(step, null, config.Config.default())));
    };
    for (std.meta.tags(command.CommandTag)) |tag| {
        if (seen.contains(tag) or parsed.flowless_commands.map.contains(@tagName(tag))) continue;
        std.debug.print("parity: command {s} has no scenario\n", .{@tagName(tag)});
        return error.CommandWithoutScenario;
    }
}

fn writeTranscripts(io: std.Io, arena: std.mem.Allocator, transcripts: []const Transcript) !void {
    const kinds = std.meta.tags(std.meta.Tag(flow_mod.Step));
    const names = try arena.alloc([]const u8, kinds.len);
    for (kinds, names) |k, *n| n.* = @tagName(k);
    const doc = .{
        .step_kinds = names,
        .generated_lines = .{
            .easy = puzzle_gen.PuzzleGen.generate(.easy),
            .medium = puzzle_gen.PuzzleGen.generate(.medium),
            .hard = puzzle_gen.PuzzleGen.generate(.hard),
        },
        .scenarios = transcripts,
    };
    const json = try std.json.Stringify.valueAlloc(arena, doc, .{ .emit_null_optional_fields = false, .whitespace = .indent_1 });
    const cwd = std.Io.Dir.cwd();
    try cwd.createDirPath(io, TRANSCRIPTS_DIR);
    // The coverage run writes the same file while the glue tests may be reading it: replace it whole.
    var tmp_name: [64]u8 = undefined;
    const tmp = try std.fmt.bufPrint(&tmp_name, TRANSCRIPTS_DIR ++ "/" ++ TRANSCRIPTS_FILE ++ ".{d}.tmp", .{std.c.getpid()});
    try cwd.writeFile(io, .{ .sub_path = tmp, .data = json });
    try cwd.rename(tmp, cwd, TRANSCRIPTS_DIR ++ "/" ++ TRANSCRIPTS_FILE, io);
}

test "parity scenarios: native shell meets every shared scenario and writes its transcripts" {
    // A window's arms speak different contracts while they migrate, so a run here would fail on the
    // arm still to move. The run stops before reading the fixture, and the host log carries the reason.
    if (parityWindowIssue()) |issue| {
        std.debug.print("expected: parity off (#{s})\n", .{issue});
        return error.SkipZigTest;
    }
    const io = std.testing.io;
    const gpa = std.testing.allocator;
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const bytes = try std.Io.Dir.readFileAlloc(std.Io.Dir.cwd(), io, SCENARIOS_PATH, gpa, .unlimited);
    defer gpa.free(bytes);
    const parsed = try std.json.parseFromSlice(Scenarios, gpa, bytes, .{});
    defer parsed.deinit();
    try std.testing.expect(parsed.value.scenarios.len > 0);
    try checkEveryCommandCovered(parsed.value);

    var transcripts: std.ArrayListUnmanaged(Transcript) = .empty;
    for (parsed.value.scenarios) |scenario| {
        var tmp = std.testing.tmpDir(.{});
        defer tmp.cleanup();
        const rel = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}", .{tmp.sub_path});
        defer gpa.free(rel);
        const data_dir = try std.Io.Dir.cwd().realPathFileAlloc(io, rel, gpa);
        defer gpa.free(data_dir);
        const transcript = runScenario(arena, io, data_dir, scenario) catch |err| switch (err) {
            // A run this user can write into cannot stage the refusal the scenario is about.
            error.CannotStageUnwritableSettings => {
                std.debug.print("parity: this user writes a read-only settings file; {s} not staged\n", .{scenario.name});
                return error.SkipZigTest;
            },
            else => {
                std.debug.print("parity scenario failed on native: {s}\n", .{scenario.name});
                return err;
            },
        };
        try transcripts.append(arena, transcript);
    }
    try writeTranscripts(io, arena, transcripts.items);
}

test "parity record: a forget's answer is what the step did, not the step it was asked" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    var recorder = Recorder{ .arena = arena_state.allocator() };

    const forgotten = try recorder.describeAnswer(.{ .forgot = .forgotten });
    try std.testing.expectEqualStrings("forgotten", forgotten.?.forgot.?);
    const refused = try recorder.describeAnswer(.{ .forgot = .{ .refused = .settings_unwritable } });
    try std.testing.expectEqualStrings("refused:settings_unwritable", refused.?.forgot.?);
    const failed = try recorder.describeAnswer(.{ .forgot = .{ .failed = "connection dropped" } });
    try std.testing.expectEqualStrings("failed", failed.?.forgot.?);
}

test "a scenario config key that is no config table row is rejected, not ignored" {
    const gpa = std.testing.allocator;
    const parsed = try std.json.parseFromSlice(std.json.Value, gpa, "{\"always_replce\": false}", .{});
    defer parsed.deinit();
    try std.testing.expectError(error.UnknownConfigField, scenarioConfig(parsed.value));
}
