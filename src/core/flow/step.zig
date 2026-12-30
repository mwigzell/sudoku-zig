// Flow protocol: core issues steps, adapters carry each one out on their
// platform and report the result back as the next input.
const std = @import("std");
const puzzle_gen = @import("../puzzle_gen/mod.zig");
const config = @import("../config.zig");
const game_engine = @import("../engine/game_engine.zig");
const snapshot_mod = @import("../snapshot.zig");
const forget_mod = @import("forget.zig");
const SaveHandle = @import("../save_handle.zig").SaveHandle;
const board_mod = @import("../board/board.zig");

/// What a prompt is about; front ends mark it with its icon.
pub const MessageType = enum { information, warning, @"error" };

/// A message the player must acknowledge or answer; answered with `pressed`, the index of the button.
pub const PromptMessage = struct {
    type: MessageType,
    title: []const u8,
    text: []const u8,
    /// Left to right; the rightmost is the default.
    buttons: []const []const u8,
    /// The button that dismissing the prompt (Escape, Back, a tap outside) answers; null when only a button press answers.
    cancel: ?usize = null,
    /// A shape for each button, an SVG path in a 24 x 24 box drawn in place of its label; "" for a button with none.
    /// Empty when no button has one. Native has no shapes and shows the label.
    icons: []const []const u8 = &.{},
    /// True when the text changes while the dialog is open: a front end that can redraw reads it again
    /// (`Flow.dialogText`) and shows it large. A front end that cannot shows the text it was given.
    live: bool = false,

    /// The shape of button `index` (an SVG path), or "" when it has none.
    pub fn icon(self: PromptMessage, index: usize) []const u8 {
        return if (index < self.icons.len) self.icons[index] else "";
    }

    /// The button dismissing answers: the named cancel button, or the only button; null when dismissing does nothing.
    pub fn dismissAnswer(self: PromptMessage) ?usize {
        if (self.cancel) |c| return c;
        if (self.buttons.len == 1) return 0;
        return null;
    }

    /// The rightmost button: focused, and chosen by Enter.
    pub fn defaultAnswer(self: PromptMessage) usize {
        return self.buttons.len - 1;
    }
};

pub const ERROR_TITLE: []const u8 = "Error";
pub const OK_LABEL: []const u8 = "OK";

/// The prompt for an error core reports: its title, the text, one OK button.
pub fn makeErrorPrompt(text: []const u8) PromptMessage {
    return .{ .type = .@"error", .title = ERROR_TITLE, .text = text, .buttons = &.{OK_LABEL} };
}

/// A message that only informs: `title`, the text, one OK button.
pub fn makeInfoPrompt(title: []const u8, text: []const u8) PromptMessage {
    return .{ .type = .information, .title = title, .text = text, .buttons = &.{OK_LABEL} };
}

/// The step that shows an error; the flow ends once the player acknowledges it.
pub fn promptError(text: []const u8) Step {
    return .{ .prompt_message = makeErrorPrompt(text) };
}

/// Button indices of a `makeQuestion` prompt.
pub const QUESTION_CANCEL: usize = 0;
pub const QUESTION_OK: usize = 1;

/// A two-button question: `cancel_label` on the left (also what dismissing answers), `ok_label` on the right.
pub fn makeQuestion(
    message_type: MessageType,
    title: []const u8,
    text: []const u8,
    comptime ok_label: []const u8,
    comptime cancel_label: []const u8,
) Step {
    return .{ .prompt_message = .{
        .type = message_type,
        .title = title,
        .text = text,
        .buttons = &.{ cancel_label, ok_label },
        .cancel = QUESTION_CANCEL,
    } };
}

/// One thing for the adapter to do, named for the operation. `show_status` and `done` end the flow.
pub const Step = union(enum) {
    /// Report the platform's default save handle name.
    resolve_default_target,
    /// Show this message and report the button the player pressed; answered with `pressed`.
    prompt_message: PromptMessage,
    /// Write the saved game to the current file (or a picker when none is bound), keep the restore copy, bind it; answered with `wrote`.
    save: GameWrite,
    /// Write the saved game to a file the player picks, suggesting this name (native: the typed path); answered with `wrote`.
    save_as: GameWrite,
    /// Write the saved game to the bound or default file, never through a picker; answered with `wrote`.
    autosave: GameWrite,
    /// Write the puzzle to this file; the current file is unchanged; answered with `wrote`.
    export_puzzle: []const u8,
    /// Copy the puzzle to the clipboard (native: print it); answered with `copied`.
    copy_puzzle,
    /// Read the puzzle from the clipboard; answered with `read`.
    paste_puzzle,
    /// Read the saved game to restore at startup from this path; answered with `read`.
    restore: []const u8,
    /// Let the player choose a saved game, or read the path the command named; answered with `read`.
    open: ?[]const u8,
    /// Let the player choose a puzzle file, or read the path the command named; answered with `read`.
    import_puzzle: ?[]const u8,
    /// Draw the current game with this status line; answered with `ack`.
    show_game: ShowGame,
    /// Generate a puzzle at this difficulty and report it.
    generate_game: puzzle_gen.Difficulty,
    /// A generated puzzle is ready; offer Retry or Continue; answered with `pressed` (`GENERATED_RETRY`, `GENERATED_CONTINUE`).
    generated_ready: GeneratedReady,
    /// Stop restoring this current file at startup; answered with `forgot`.
    forget_locator: ForgetLocator,
    /// Store this Config in `config.json`.
    persist_config: config.Config,
    /// Open the Help viewer on its contents; the payload is the Help entry id the front end named, if any. Answered with `ack`.
    show_help: ?[]const u8,
    /// Show the Game Info sentences (one per line) in a modal or as plain text. Answered with `ack`.
    show_game_info: []const u8,
    show_status: []const u8,
    done,
};

/// A saved-game write. Without `replace`, a write to a fixed file that is already there
/// answers `exists` and writes nothing; core then decides whether to replace it.
pub const GameWrite = struct {
    /// The file to write.
    target: SaveHandle,
    /// Whether a file already there may be overwritten.
    replace: bool,

    /// The one place a write is built: `target`, replacing a file already there or not.
    pub fn init(target: SaveHandle, replace: bool) GameWrite {
        return .{ .target = target, .replace = replace };
    }

    /// A write to a name core cannot classify (typed, suggested or kept), so its target is `other`.
    pub fn named(name: []const u8, replace: bool) GameWrite {
        return init(SaveHandle.other(name), replace);
    }
};

/// True once the flow has nothing more for the adapter to do.
pub fn isTerminal(s: Step) bool {
    return switch (s) {
        .show_status, .done => true,
        else => false,
    };
}

/// Everything the adapter draws for `show_game`, so it needs nothing else from the engine.
pub const ShowGame = struct {
    /// The board, status line, selection and mark display to draw.
    snapshot: snapshot_mod.GameSnapshot,
    /// The current file to label the game with; null for an unsaved game.
    file: ?SaveHandle,
    /// The game was replaced (new, open, import, paste): rebind to `file`.
    loaded: bool = false,
};

/// The `show_game` step for the engine's current game under the player's Config.
pub fn showGame(engine: *game_engine.GameEngine, cfg: config.Config, status: game_engine.Status, file: ?SaveHandle) Step {
    return .{ .show_game = .{
        .snapshot = snapshot_mod.build(engine, cfg, status).withFile(file),
        .file = file,
    } };
}

/// Outcome of a step that reads something (`open`, `import_puzzle`, `restore`, `paste_puzzle`).
pub const Read = union(enum) {
    file: ReadFile,
    /// The player backed out of the picker.
    cancelled,
    failed: []const u8,
};

/// Which file a read came from, as one value: the cases cannot be combined.
pub const ReadSource = union(enum) {
    /// A saved game the session adopts as its current file.
    adopted: SaveHandle,
    /// A file the platform keeps off the session: the name labels it in the status and the
    /// current file stays as it is.
    named: []const u8,
    /// Bytes with no file behind them (a paste, a plain read).
    unlabelled,
};

/// What was read and where it came from.
pub const ReadFile = struct {
    bytes: []const u8,
    source: ReadSource = .unlabelled,
};

/// The current file to forget, and whether to delete it from disk too.
pub const ForgetLocator = struct {
    path: []const u8,
    delete: bool,
};

/// What a `forget_locator` step did. The adapter reports the outcome core's seam produced;
/// core owns the order of the writes and the sentence a refusal shows.
pub const Forgot = union(enum) {
    /// The pointer is clear; the file was deleted when the step asked for it, or left on disk
    /// when the delete could not run (logged once, the step still succeeds).
    forgotten,
    /// The settings store refused to clear the pointer, so nothing was touched.
    refused: forget_mod.Refusal,
    /// The platform could not carry the forget out and named no refusal; core logs the reason.
    failed: []const u8,
};

/// Button indices of the Generating dialog: Cancel, Retry, Continue.
pub const GENERATED_CANCEL: usize = 0;
pub const GENERATED_RETRY: usize = 1;
pub const GENERATED_CONTINUE: usize = 2;

/// Which Generating dialog buttons the player can press; core decides, every arm draws it.
pub const GeneratingDialog = struct {
    /// Whether Cancel can be pressed.
    cancel: bool,
    /// Whether Retry can be pressed.
    retry: bool,
    /// Whether Continue can be pressed.
    @"continue": bool,

    /// While a puzzle is generating only Cancel works.
    pub fn running() GeneratingDialog {
        return .{ .cancel = true, .retry = false, .@"continue" = false };
    }

    /// Once a puzzle is ready all three work: Cancel drops the puzzle, Retry generates another, Continue loads it.
    pub fn ready() GeneratingDialog {
        return .{ .cancel = true, .retry = true, .@"continue" = true };
    }

    /// The labels of the enabled buttons, in dialog order, written into `out`; returns the used part.
    pub fn enabledLabels(self: GeneratingDialog, out: *[GENERATING_BUTTON_COUNT][]const u8) []const []const u8 {
        var n: usize = 0;
        if (self.cancel) {
            out[n] = GENERATED_CANCEL_LABEL;
            n += 1;
        }
        if (self.retry) {
            out[n] = GENERATED_RETRY_LABEL;
            n += 1;
        }
        if (self.@"continue") {
            out[n] = GENERATED_CONTINUE_LABEL;
            n += 1;
        }
        return out[0..n];
    }
};

/// How many buttons the Generating dialog has: Cancel, Retry, Continue.
pub const GENERATING_BUTTON_COUNT: usize = 3;
/// Label of the Generating dialog's Cancel button.
pub const GENERATED_CANCEL_LABEL: []const u8 = "Cancel";
/// Label of the Generating dialog's Retry button.
pub const GENERATED_RETRY_LABEL: []const u8 = "Retry";
/// Label of the Generating dialog's Continue button.
pub const GENERATED_CONTINUE_LABEL: []const u8 = "Continue";

/// The ready dialog's enabled buttons' labels in dialog order, filled at compile time for `GeneratedReady.prompt()`;
/// only the first `READY_LABEL_COUNT` are set.
const READY_LABELS: [GENERATING_BUTTON_COUNT][]const u8 = blk: {
    var out: [GENERATING_BUTTON_COUNT][]const u8 = undefined;
    _ = GeneratingDialog.ready().enabledLabels(&out);
    break :blk out;
};
/// How many of `READY_LABELS` the ready dialog enables.
const READY_LABEL_COUNT: usize = blk: {
    var out: [GENERATING_BUTTON_COUNT][]const u8 = undefined;
    break :blk GeneratingDialog.ready().enabledLabels(&out).len;
};

/// The puzzle on offer after generation, with the dialog's enabled buttons.
pub const GeneratedReady = struct {
    /// The generated puzzle, one line.
    line: []const u8,
    /// The buttons the player can press.
    dialog: GeneratingDialog,

    /// The offer as a prompt for a front end with no Generating modal: the buttons `GeneratingDialog.ready`
    /// enables, in dialog order (Cancel, Retry, Continue); dismissing answers Cancel.
    pub fn prompt() PromptMessage {
        return .{
            .type = .information,
            .title = puzzle_gen.GENERATING_TITLE,
            .text = puzzle_gen.GENERATING_DONE_MSG,
            .buttons = READY_LABELS[0..READY_LABEL_COUNT],
            .cancel = GENERATED_CANCEL,
        };
    }

    /// The dialog answer (`GENERATED_CANCEL`, `GENERATED_RETRY` or `GENERATED_CONTINUE`) for the button index pressed on `prompt()`.
    pub fn answerFor(pressed_index: usize) usize {
        const dialog = GeneratingDialog.ready();
        const enabled = [GENERATING_BUTTON_COUNT]bool{ dialog.cancel, dialog.retry, dialog.@"continue" };
        var seen: usize = 0;
        for (enabled, 0..) |on, answer| {
            if (!on) continue;
            if (seen == pressed_index) return answer;
            seen += 1;
        }
        return GENERATED_CONTINUE;
    }
};

/// The puzzle a flow is offering, copied because the adapter's slice may not outlive its step.
pub const GeneratedOffer = struct {
    /// The puzzle's bytes, one line, owned by the offer.
    buf: [board_mod.CELL_COUNT]u8 = undefined,
    /// How many bytes of `buf` are the puzzle.
    len: usize = 0,

    /// Keep `puzzle` and return the `generated_ready` step that offers it.
    pub fn make(self: *GeneratedOffer, puzzle: []const u8) Step {
        self.len = @min(puzzle.len, self.buf.len);
        @memcpy(self.buf[0..self.len], puzzle[0..self.len]);
        return .{ .generated_ready = .{ .line = self.line(), .dialog = GeneratingDialog.ready() } };
    }

    /// The puzzle on offer.
    pub fn line(self: *const GeneratedOffer) []const u8 {
        return self.buf[0..self.len];
    }
};

/// Outcome of a `generate` step.
pub const Generated = union(enum) {
    line: []const u8,
    /// The user stopped generation.
    cancelled,
    failed: []const u8,
};

/// Outcome of a step that either worked or failed with a reason (`persist_config`, `copy_puzzle`).
pub const Outcome = union(enum) {
    ok,
    failed: []const u8,
};

/// Outcome of a write step (`save`, `save_as`, `autosave`, `export_puzzle`).
pub const Wrote = union(enum) {
    /// The target actually written (the platform may rename it).
    ok: SaveHandle,
    /// The player's own file was written, and the platform keeps the current file where it is: the
    /// name is for the status line only, and core adopts nothing.
    unbound: []const u8,
    /// The bytes landed, but the settings store refused to make them the current file. The cause
    /// is the refusal whose sentence core shows; the session keeps the file it had.
    written_not_current: forget_mod.Refusal,
    /// Nothing written: the fixed file is already there and the step did not allow replacing it.
    exists,
    /// The user backed out of a platform picker.
    cancelled,
    failed: []const u8,
};

/// Adapter report for the step it just carried out.
pub const Input = union(enum) {
    start,
    default_target: SaveHandle,
    /// Index of the button the player pressed on a `prompt_message`.
    pressed: usize,
    wrote: Wrote,
    read: Read,
    generated: Generated,
    /// The current file stopped being the one startup restores, or why it still is.
    forgot: Forgot,
    persisted: Outcome,
    copied: Outcome,
    /// The adapter finished a step that has no result.
    ack,
};

/// Shown when an adapter answers a step with the wrong kind of input.
pub const UNEXPECTED_INPUT_MSG = "The command could not finish because the app sent an unexpected answer.";
/// Shown when the platform could not generate a puzzle; its reason goes to the log.
pub const GENERATE_FAILED_MSG = "A new game could not be generated.";

test "a prompt's default is the rightmost button, and dismissing answers its cancel button or its only button" {
    const three: PromptMessage = .{ .type = .warning, .title = "T", .text = "Q?", .buttons = &.{ "A", "B", "C" } };
    try std.testing.expectEqual(@as(usize, 2), three.defaultAnswer());
    try std.testing.expectEqual(@as(?usize, null), three.dismissAnswer());
    var named = three;
    named.cancel = 0;
    try std.testing.expectEqual(@as(?usize, 0), named.dismissAnswer());
    try std.testing.expectEqual(@as(?usize, 0), makeErrorPrompt("x").dismissAnswer());
}

test "the ready offer's prompt lists Cancel, Retry, Continue; each button answers its dialog button; dismissing cancels" {
    const prompt = GeneratedReady.prompt();
    try std.testing.expectEqual(@as(usize, 3), prompt.buttons.len);
    try std.testing.expectEqualStrings(GENERATED_CANCEL_LABEL, prompt.buttons[GENERATED_CANCEL]);
    try std.testing.expectEqualStrings(GENERATED_RETRY_LABEL, prompt.buttons[GENERATED_RETRY]);
    try std.testing.expectEqualStrings(GENERATED_CONTINUE_LABEL, prompt.buttons[GENERATED_CONTINUE]);
    try std.testing.expectEqual(GENERATED_CANCEL, GeneratedReady.answerFor(0));
    try std.testing.expectEqual(GENERATED_RETRY, GeneratedReady.answerFor(1));
    try std.testing.expectEqual(GENERATED_CONTINUE, GeneratedReady.answerFor(prompt.defaultAnswer()));
    try std.testing.expectEqual(@as(?usize, GENERATED_CANCEL), prompt.dismissAnswer());
}
