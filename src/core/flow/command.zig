// CommandFlow: one player command end to end — gather what a load needs or change the Config, apply it, show
// the result, then persist settings and autosave as the command needs, in that order on every platform.
// Save, Save As, Export and Copy run their write flow instead.
const std = @import("std");
const command = @import("../command.zig");
const config = @import("../config.zig");
const config_table = @import("../config_table.zig");
const game_engine = @import("../engine/game_engine.zig");
const game_info = @import("../game_info.zig");
const hint_command = @import("../engine/hint.zig");
const time_dialog = @import("time_dialog.zig");
const stopwatch_mod = @import("../stopwatch.zig");
const board = @import("../board/board.zig");
const step_mod = @import("step.zig");
const Status = @import("../event.zig").Status;
const StatusLife = @import("../event.zig").StatusLife;
const file_session_mod = @import("file_session.zig");
const config_flow = @import("config.zig");
const autosave_mod = @import("autosave.zig");
const discard_guard = @import("discard_guard.zig");
const save_mod = @import("save.zig");
const export_mod = @import("export.zig");
const forget_mod = @import("forget.zig");
const startup_config = @import("../startup/config.zig");
const startup_policy = @import("../startup/policy.zig");
const logger = @import("../logger.zig");
const file_policy = @import("../file_policy.zig");
const SavePolicy = file_policy.SavePolicy;

const log = logger.Logger(.flow);

const Step = step_mod.Step;
const Input = step_mod.Input;
const FileSession = file_session_mod.FileSession;
const ConfigFlow = config_flow.ConfigFlow;
const AutosaveFlow = autosave_mod.AutosaveFlow;
const DiscardGuard = discard_guard.DiscardGuard;
const SaveFlow = save_mod.SaveFlow;
const ExportFlow = export_mod.ExportFlow;

/// Shown when the platform could not read the chosen game; its reason goes to the log.
pub const OPEN_FAILED_MSG = "The game could not be opened.";
/// Shown when the platform could not read the chosen puzzle file; its reason goes to the log.
pub const IMPORT_FAILED_MSG = "The puzzle could not be imported.";
/// Shown when the platform could not read a puzzle from the clipboard; its reason goes to the log.
pub const PASTE_FAILED_MSG = "There is no puzzle on the clipboard to paste.";
/// Status a load that shows no game ends with: the last status no longer describes the board.
pub const LOAD_ENDED_STATUS = "";

/// The Reset question's title.
pub const RESET_TITLE = "Reset game";
/// The Reset question's text: what the player gives up.
pub const RESET_TEXT = "Restart the game from the beginning? Your moves and the time are lost.";
/// The Reset question's buttons: the right one restarts the game.
pub const RESET_OK_LABEL = "Yes";
pub const RESET_CANCEL_LABEL = "No";

/// The You-win dialog's title: the reward moment, distinct from the durable status line.
pub const WIN_TITLE = "You win!";
/// The You-win dialog's text: what the player just did.
pub const WIN_TEXT = "You solved the puzzle.";

/// The You-win dialog: the reward and the next-game decision in one place. `auto_new` only
/// changes the buttons — a single OK (acknowledge and stay) or "Keep"/"New game" (advance).
pub fn makeWinPrompt(auto_new: bool) step_mod.PromptMessage {
    if (auto_new) {
        return .{
            .type = .information,
            .title = WIN_TITLE,
            .text = WIN_TEXT,
            .buttons = &.{ startup_policy.RESTORE_SOLVED_CANCEL_LABEL, startup_policy.RESTORE_SOLVED_OK_LABEL },
            .cancel = step_mod.QUESTION_CANCEL,
        };
    }
    return .{
        .type = .information,
        .title = WIN_TITLE,
        .text = WIN_TEXT,
        .buttons = &.{step_mod.OK_LABEL},
    };
}

/// The lead-in of a load whose pointer write the settings store refused: the game is on screen,
/// so what the player learns first is that the next launch will not reopen it.
const LOADED_NOT_REMEMBERED_LEAD = "The game was loaded, but the next launch will not reopen it. ";

/// Core's sentence for a load the settings read refused to remember: the game is loaded, and the
/// repair is the one an unreadable settings file needs.
pub const LOADED_SETTINGS_REFUSED_MSG = LOADED_NOT_REMEMBERED_LEAD ++ startup_config.SETTINGS_REFUSED_MSG;

/// Core's sentence for a load the store could not write the pointer for: the game is loaded, and
/// the repair is the space or the permission its settings write needs.
pub const LOADED_SETTINGS_WRITE_FAILED_MSG = LOADED_NOT_REMEMBERED_LEAD ++ startup_config.SETTINGS_WRITE_FAILED_MSG;

/// Core's sentence for a loaded game the settings store would not record as the current file, one
/// per cause so the repair the player reads is the one that applies.
pub fn loadedNotRememberedMsg(reason: forget_mod.Refusal) []const u8 {
    return switch (reason) {
        .settings_unreadable => LOADED_SETTINGS_REFUSED_MSG,
        .settings_unwritable => LOADED_SETTINGS_WRITE_FAILED_MSG,
    };
}

pub const CommandFlow = struct {
    engine: *game_engine.GameEngine,
    session: *FileSession,
    /// The player's Config, held beside the engine; `set_config` changes it here.
    cfg: *config.Config,
    cmd: command.Command,
    phase: Phase = .start,
    persist: ConfigFlow = undefined,
    /// The question asked before a command that throws the game away runs.
    guard: DiscardGuard = undefined,
    autosave: AutosaveFlow = undefined,
    write: Write = undefined,
    /// The new game's first write, run when Auto Save is on; reports where it landed.
    new_game: SaveFlow = undefined,
    /// The status line the solved board shows once the win dialog is answered; set on the win.
    won_msg: ?[]const u8 = null,
    /// The win dialog's New game was chosen: the next game writes like a New command, not a move autosave.
    after_win_new: bool = false,
    /// An Open whose file the session does not hold (web): the loaded game is in no file, so it is written like a new game.
    opened_unfiled: bool = false,
    /// The generated puzzle on offer in the Generating dialog.
    offer: step_mod.GeneratedOffer = .{},
    /// The Game Info sentences the `show_game_info` step carries, held until the player answers it.
    info_text: [game_info.MAX_TEXT_LEN]u8 = undefined,
    /// The time the Time dialog shows, held until the player answers it.
    time_text: stopwatch_mod.TimeText = .{},
    /// The session's `rebinds` count when the game was last shown: a different count at the end of the flow
    /// means a write bound the game to a file after it was shown.
    shown_rebinds: u32 = 0,
    /// The status line of the last show, kept for the show that follows a late file binding.
    shown_status: Status = Status.none,
    /// The step that ends the flow, held while the game is shown again with its new file.
    pending_end: Step = .done,

    const Phase = enum { start, guarding, confirming_reset, rebinding, gathering, writing, showing, won_showing, won, generating_after_win, offering, viewing, timing, pause_saving, pause_reported, play_saving, play_reported, resolving_new, writing_new, persisting, autosaving, clearing, finished };
    const Write = union(enum) { save: SaveFlow, @"export": ExportFlow };

    /// Run `cmd` on `engine` under `cfg`; `session` is the file the follow-up autosave writes.
    pub fn init(engine: *game_engine.GameEngine, session: *FileSession, cfg: *config.Config, cmd: command.Command) CommandFlow {
        return .{
            .engine = engine,
            .session = session,
            .cfg = cfg,
            .cmd = cmd,
            .shown_rebinds = session.rebinds,
        };
    }

    /// Answer the last step; returns the next step (`.start` first).
    pub fn next(self: *CommandFlow, input: Input) Step {
        switch (self.phase) {
            .start => {
                if (input != .start) return self.finish(step_mod.promptError(step_mod.UNEXPECTED_INPUT_MSG));
                self.engine.noteHelpSubject(self.cmd);
                if (self.cmd == .reset) return self.askReset();
                if (!command.facts(self.cmd).discards_game) return self.gather();
                return self.startGuard();
            },
            .guarding => return self.continueGuard(input),
            .confirming_reset => return self.answeredReset(input),
            .rebinding => {
                if (input != .ack) return self.finish(step_mod.promptError(step_mod.UNEXPECTED_INPUT_MSG));
                return self.end(self.pending_end);
            },
            .viewing => {
                if (input != .ack) return self.finish(step_mod.promptError(step_mod.UNEXPECTED_INPUT_MSG));
                return self.show(self.engine.unchanged());
            },
            .gathering => return self.gathered(input),
            .timing => return self.timed(input),
            .pause_saving => return self.continuePauseSave(input),
            .play_saving => return self.continuePlaySave(input),
            .play_reported => {
                if (input != .pressed) return self.finish(step_mod.promptError(step_mod.UNEXPECTED_INPUT_MSG));
                return self.show(self.engine.unchanged());
            },
            .pause_reported => {
                if (input != .pressed) return self.finish(step_mod.promptError(step_mod.UNEXPECTED_INPUT_MSG));
                return self.timeDialog();
            },
            .writing => return self.continueWrite(input),
            .showing => {
                if (input != .ack) return self.finish(step_mod.promptError(step_mod.UNEXPECTED_INPUT_MSG));
                // A game that is in no file yet is written when it exists, not when the player first moves;
                // with Auto Save off the app writes nothing and the load stays detached.
                if (self.startsUnfiledGame() and SavePolicy.fromConfig(self.cfg).auto_save) {
                    self.phase = .resolving_new;
                    return self.startNewGameWrite();
                }
                self.persist = ConfigFlow.afterCommand(self.cfg.*, self.cmd);
                self.phase = .persisting;
                return self.continuePersist(.start);
            },
            .won_showing => {
                // The board was just drawn solved; now show the win dialog over it.
                if (input != .ack) return self.finish(step_mod.promptError(step_mod.UNEXPECTED_INPUT_MSG));
                self.phase = .won;
                return .{ .prompt_message = makeWinPrompt(self.cfg.auto_new) };
            },
            .won => {
                const pressed = switch (input) {
                    .pressed => |i| i,
                    else => return self.finish(step_mod.promptError(step_mod.UNEXPECTED_INPUT_MSG)),
                };
                // "New game" (rightmost, the default) advances; "Keep" or the single OK stays.
                if (self.cfg.auto_new and pressed == step_mod.QUESTION_OK) {
                    self.after_win_new = true;
                    self.phase = .generating_after_win;
                    return self.generateStep();
                }
                return self.showWonBoard();
            },
            .generating_after_win => {
                const generated = switch (input) {
                    .generated => |g| g,
                    else => return self.finish(step_mod.promptError(step_mod.UNEXPECTED_INPUT_MSG)),
                };
                switch (generated) {
                    .line => |line| return self.offerGenerated(line),
                    // Backing out of the next game keeps the solved board on screen.
                    .cancelled => return self.showWonBoard(),
                    .failed => |reason| return self.failed(step_mod.GENERATE_FAILED_MSG, reason),
                }
            },
            .offering => return self.answerOffer(input),
            .resolving_new => {
                const resolved = switch (input) {
                    .default_target => |t| t,
                    else => return self.finish(step_mod.promptError(step_mod.UNEXPECTED_INPUT_MSG)),
                };
                return self.beginNewGameWrite(resolved);
            },
            .writing_new => {
                const step = self.new_game.next(input);
                return if (step_mod.isTerminal(step)) self.finish(step) else step;
            },
            .persisting => return self.continuePersist(input),
            .autosaving => return self.continueAutosave(input),
            .clearing => return self.finish(.{ .show_status = LOAD_ENDED_STATUS }),
            .finished => return .done,
        }
    }

    /// True when the command put a game on the board that no file holds: New, Import, Paste, or an Open that
    /// reported no file. An Open that reported its file already is the game, so it writes nothing.
    fn startsUnfiledGame(self: *const CommandFlow) bool {
        return switch (self.cmd) {
            .new, .import, .paste => true,
            else => self.after_win_new or self.opened_unfiled,
        };
    }

    /// Offer the generated puzzle in the Generating dialog: Retry or Continue.
    fn offerGenerated(self: *CommandFlow, line: []const u8) Step {
        self.phase = .offering;
        return self.offer.make(line);
    }

    /// Retry generates again; Continue loads the puzzle; Cancel drops it and ends the flow as a cancelled
    /// generation does. Any other answer is an error.
    fn answerOffer(self: *CommandFlow, input: Input) Step {
        const pressed = switch (input) {
            .pressed => |i| i,
            else => return self.finish(step_mod.promptError(step_mod.UNEXPECTED_INPUT_MSG)),
        };
        if (pressed == step_mod.GENERATED_RETRY) {
            self.phase = if (self.after_win_new) .generating_after_win else .gathering;
            return self.generateStep();
        }
        if (pressed == step_mod.GENERATED_CANCEL) return self.cancelGenerated();
        if (pressed != step_mod.GENERATED_CONTINUE) {
            return self.finish(step_mod.promptError(step_mod.UNEXPECTED_INPUT_MSG));
        }
        return self.load(.new_game, self.offer.line());
    }

    /// The player gave up on New: after a win the solved board stays, otherwise the load simply ends.
    fn cancelGenerated(self: *CommandFlow) Step {
        if (self.after_win_new) return self.showWonBoard();
        return self.finish(.{ .show_status = LOAD_ENDED_STATUS });
    }

    /// The `generate_game` step for this flow: a New command's own difficulty, else the configured one.
    fn generateStep(self: *CommandFlow) Step {
        const difficulty = switch (self.cmd) {
            .new => |data| data.difficulty orelse self.cfg.difficulty,
            else => self.cfg.difficulty,
        };
        return .{ .generate_game = difficulty };
    }

    /// Ask whether to restart the game; Reset always asks, whatever the game holds, because it throws the
    /// played game away.
    fn askReset(self: *CommandFlow) Step {
        self.phase = .confirming_reset;
        return step_mod.makeQuestion(.warning, RESET_TITLE, RESET_TEXT, RESET_OK_LABEL, RESET_CANCEL_LABEL);
    }

    /// Yes restarts the game; No shows it as it was, so nothing changes and nothing is written.
    fn answeredReset(self: *CommandFlow, input: Input) Step {
        const pressed = switch (input) {
            .pressed => |i| i,
            else => return self.finish(step_mod.promptError(step_mod.UNEXPECTED_INPUT_MSG)),
        };
        if (pressed == step_mod.QUESTION_OK) return self.show(self.engine.restartFromGivens());
        return self.show(self.engine.unchanged());
    }

    /// Ask before a discarding command runs, when the game holds unsaved changes.
    fn startGuard(self: *CommandFlow) Step {
        self.guard = DiscardGuard.init(self.session, SavePolicy.fromConfig(self.cfg));
        self.phase = .guarding;
        return self.continueGuard(.start);
    }

    /// Game Info: the facts as sentences, shown by the front end, then the board again.
    fn gameInfo(self: *CommandFlow) Step {
        const facts = game_info.GameInfo.of(self.engine, self.session);
        // MAX_TEXT_LEN holds the longest text a session's file can make, so the write cannot run out.
        const text = facts.text(&self.info_text) catch unreachable;
        self.phase = .viewing;
        return .{ .show_game_info = text };
    }

    /// The text of the dialog now open, read afresh: the Time dialog's time as the clock stands; null when the
    /// open step is no live dialog (the stopwatch is not counting). A read only: it moves the flow nowhere.
    pub fn dialogText(self: *CommandFlow) ?[]const u8 {
        if (self.phase != .timing) return null;
        const view = self.engine.stopwatchView();
        if (view.phase != .running) return null;
        return time_dialog.liveText(view, &self.time_text);
    }

    /// The `time` command: a counting stopwatch is paused behind the Game Paused dialog, as the pause icon does,
    /// so the player has one choice, Play; a paused or stopped one shows its dialog as it stands.
    fn timeCommand(self: *CommandFlow) Step {
        if (self.engine.stopwatchView().phase == .running) return self.pauseBehindDialog();
        return self.timeDialog();
    }

    /// The Time dialog for the stopwatch as it stands now.
    fn timeDialog(self: *CommandFlow) Step {
        self.phase = .timing;
        const view = self.engine.stopwatchView();
        return .{ .prompt_message = time_dialog.prompt(view, &self.time_text) };
    }

    /// Pause or play the stopwatch itself, with no dialog. A request that changes nothing shows the game as it is,
    /// and a pause the Time dialog holds is not played from outside it.
    fn setStopwatch(self: *CommandFlow, action: command.StopwatchAction) Step {
        switch (action) {
            .pause => {
                if (self.engine.stopwatchView().phase != .running) return self.show(self.engine.unchanged());
                self.engine.pauseStopwatch();
                return self.saveThenShow();
            },
            .play => {
                if (self.engine.state.is_timer_dialog) return self.show(self.engine.unchanged());
                return self.playAndSave();
            },
        }
    }

    /// Resume the stopwatch and, with Auto Save on, write the game so the file no longer says paused: a game
    /// killed while counting comes back counting. The board is shown once the write is done.
    fn playAndSave(self: *CommandFlow) Step {
        self.engine.playStopwatch();
        return self.saveThenShow();
    }

    /// With Auto Save on, write the game and then show the board; otherwise show the board.
    fn saveThenShow(self: *CommandFlow) Step {
        const policy = SavePolicy.fromConfig(self.cfg);
        if (!policy.auto_save) return self.show(self.engine.unchanged());
        self.autosave = AutosaveFlow.afterCommand(self.session, policy, self.cmd, true);
        self.phase = .play_saving;
        return self.continuePlaySave(.start);
    }

    /// Carry the play's autosave; the board follows it. A failed write is told as an error first.
    fn continuePlaySave(self: *CommandFlow, input: Input) Step {
        const step = self.autosave.next(input);
        switch (step) {
            .done => return self.show(self.engine.unchanged()),
            .show_status => |text| {
                self.phase = .play_reported;
                return step_mod.promptError(text);
            },
            else => return step,
        }
    }

    /// Pause the stopwatch and leave the Time dialog up. With Auto Save on the game is written first, so a
    /// game that is killed while paused comes back paused.
    fn pauseBehindDialog(self: *CommandFlow) Step {
        self.engine.pauseStopwatch();
        self.engine.setTimerDialog(true);
        const policy = SavePolicy.fromConfig(self.cfg);
        if (!policy.auto_save) return self.timeDialog();
        self.autosave = AutosaveFlow.afterCommand(self.session, policy, self.cmd, true);
        self.phase = .pause_saving;
        return self.continuePauseSave(.start);
    }

    /// Carry the pause's autosave; the Time dialog follows it. A failed write is told as an error first, so
    /// the dialog still blocks the board.
    fn continuePauseSave(self: *CommandFlow, input: Input) Step {
        const step = self.autosave.next(input);
        switch (step) {
            .done => return self.timeDialog(),
            .show_status => |text| {
                self.phase = .pause_reported;
                return step_mod.promptError(text);
            },
            else => return step,
        }
    }

    /// A press in the Time dialog. Pause pauses the stopwatch, marks the dialog as what holds it, and shows the dialog
    /// again paused. Play drops that mark, plays, and returns to the board. OK just returns to the board.
    fn timed(self: *CommandFlow, input: Input) Step {
        const pressed = switch (input) {
            .pressed => |i| i,
            else => return self.finish(step_mod.promptError(step_mod.UNEXPECTED_INPUT_MSG)),
        };
        const phase = self.engine.stopwatchView().phase;
        switch (time_dialog.answer(phase, pressed)) {
            .pause => {
                return self.pauseBehindDialog();
            },
            .play => {
                self.engine.setTimerDialog(false);
                return self.playAndSave();
            },
            .close => return self.show(self.engine.unchanged()),
        }
    }

    /// Carry the guard's verdict: show its step, or run the command once the game is saved or discarded.
    fn continueGuard(self: *CommandFlow, input: Input) Step {
        return switch (self.guard.next(input)) {
            .ask => |step| step,
            .proceed => self.gather(),
        };
    }

    /// Ask the platform for what a load needs, unless the command already carries it.
    fn gather(self: *CommandFlow) Step {
        const step: Step = switch (self.cmd) {
            .new => self.generateStep(),
            .open => |data| .{ .open = data.path },
            .import => |data| .{ .import_puzzle = data.path },
            .paste => |data| if (data.line) |line| return self.load(.paste, line) else .paste_puzzle,
            .save => |data| return self.startWrite(.{ .save = SaveFlow.forCommand(self.session, .save, data.path, SavePolicy.fromConfig(self.cfg)) }),
            .save_as => |data| return self.startWrite(.{ .save = SaveFlow.forCommand(self.session, .save_as, data.path, SavePolicy.fromConfig(self.cfg)) }),
            .@"export" => |data| return self.startWrite(.{ .@"export" = ExportFlow.toFile(data.path) }),
            .copy => return self.startWrite(.{ .@"export" = ExportFlow.toClipboard() }),
            .set_config => |change| return self.setConfig(change),
            // Help and Game Info: the viewer opens, then the board shows again.
            .help => {
                self.phase = .viewing;
                return .{ .show_help = self.engine.help_subject };
            },
            .game_info => return self.gameInfo(),
            .time => return self.timeCommand(),
            .stopwatch => |action| return self.setStopwatch(action),
            // Quit has nothing to draw or write: the guard's verdict was its whole flow, and the shell ends the loop.
            .quit => return self.finish(.done),
            // Android Back: the guard's verdict is the whole flow, and the page goes back.
            .save_guard => return self.finish(.done),
            else => return self.show(self.engine.exec(self.cmd)),
        };
        self.phase = .gathering;
        return step;
    }

    /// Load what the platform gathered; backing out ends the command quietly.
    fn gathered(self: *CommandFlow, input: Input) Step {
        const unexpected: Step = step_mod.promptError(step_mod.UNEXPECTED_INPUT_MSG);
        switch (self.cmd) {
            .new => {
                if (input != .generated) return self.finish(unexpected);
                return switch (input.generated) {
                    .line => |line| self.offerGenerated(line),
                    .cancelled => self.finish(.{ .show_status = LOAD_ENDED_STATUS }),
                    .failed => |reason| self.failed(step_mod.GENERATE_FAILED_MSG, reason),
                };
            },
            .open, .import, .paste => {
                if (input != .read) return self.finish(unexpected);
                return switch (input.read) {
                    .file => |file| switch (self.cmd) {
                        .open => self.load(openedLoad(file), file.bytes),
                        .import => self.load(.import, file.bytes),
                        else => self.load(.paste, file.bytes),
                    },
                    .cancelled => self.finish(.{ .show_status = LOAD_ENDED_STATUS }),
                    .failed => |reason| self.failed(switch (self.cmd) {
                        .open => OPEN_FAILED_MSG,
                        .import => IMPORT_FAILED_MSG,
                        else => PASTE_FAILED_MSG,
                    }, reason),
                };
            },
            else => return self.finish(unexpected),
        }
    }

    /// Change one Config field and hand the engine its fields again; a refused change shows core's sentence.
    fn setConfig(self: *CommandFlow, change: config_table.Change) Step {
        config_table.apply(self.cfg, change) catch |err| {
            log.warn("set_config {s} refused: {s}", .{ change.field, @errorName(err) });
            return self.finish(step_mod.promptError(switch (err) {
                error.UnknownField => config_table.UNKNOWN_FIELD_MSG,
                error.BadValue => config_table.BAD_VALUE_MSG,
            }));
        };
        logger.min_level = self.cfg.log_level;
        self.engine.useConfig(self.cfg.*);
        if (change.field.len == "warn_solvability".len and std.mem.eql(u8, change.field, "warn_solvability") and change.value.on) {
            return self.show(self.engine.solvabilityWarningOn());
        }
        return self.show(self.engine.unchanged());
    }

    /// An opened file is the current file when the platform reports a target; a bare name only labels it.
    fn openedLoad(file: step_mod.ReadFile) file_session_mod.Load {
        return switch (file.source) {
            .adopted => |target| .{ .open = target },
            .named => |name| .{ .open_unbound = name },
            .unlabelled => .{ .open = null },
        };
    }

    /// Replace the game from `data` and record the load, so later writes know whose file this is.
    fn load(self: *CommandFlow, loaded: file_session_mod.Load, data: []const u8) Step {
        const ev = switch (loaded) {
            .new_game => self.engine.newFromOneLinePuzzle(data),
            .open => |target| opened: {
                const locator = if (target) |t| t.locator else null;
                break :opened self.engine.openFromSave(data, locator);
            },
            .open_unbound => |name| self.engine.openFromSave(data, name),
            .import => self.engine.fromPuzzle(data),
            .paste => self.engine.pasteFromLine(data),
        };
        if (ev == .error_msg) {
            self.phase = .clearing;
            return step_mod.promptError(ev.error_msg);
        }
        if (ev == .ok) {
            self.session.noteLoad(loaded);
            self.opened_unfiled = loaded == .open_unbound;
            if (self.cmd == .new) {
                if (self.cmd.new.difficulty) |d| self.cfg.difficulty = d;
            }
        }
        var step = self.show(ev);
        if (step == .show_game) {
            // A replaced game has a status line of its own, whatever the old one said.
            step.show_game.loaded = true;
            step.show_game.snapshot = step.show_game.snapshot.withLife(.set);
        }
        return step;
    }

    fn show(self: *CommandFlow, ev: game_engine.Event) Step {
        switch (ev) {
            .error_msg => |msg| return self.finish(step_mod.promptError(msg)),
            .ok => |ok| {
                // The board just became solved: the win dialog is the reward and the next-game
                // decision; the status line stays as the durable record. `just_won` is the single
                // transition signal, so the dialog shows once, not on every edit of a solved board.
                if (ok.just_won) {
                    self.won_msg = ok.status.text;
                    // Draw the solved board first, then show the win dialog over it: the
                    // `.won_showing` phase turns the board's ack into the dialog step.
                    self.phase = .won_showing;
                    return self.showing(ok.status);
                }
                self.phase = .showing;
                return self.showing(ok.status);
            },
        }
    }

    /// Show the solved board after the win dialog is answered (Keep, or the single OK). The
    /// board is already on the engine; this re-enters the normal showing→persist→autosave path
    /// with the win status line, so the reward and the durable record stay together.
    fn showWonBoard(self: *CommandFlow) Step {
        self.phase = .showing;
        return self.showing(Status.set(self.won_msg));
    }

    /// The `show_game` step for the game as it stands, noting the file and status it shows.
    fn showing(self: *CommandFlow, status: Status) Step {
        self.shown_rebinds = self.session.rebinds;
        self.shown_status = status;
        return step_mod.showGame(self.engine, self.cfg.*, status, self.session.saveHandle());
    }

    fn startWrite(self: *CommandFlow, write: Write) Step {
        self.write = write;
        self.phase = .writing;
        return self.continueWrite(.start);
    }

    fn continueWrite(self: *CommandFlow, input: Input) Step {
        const step = switch (self.write) {
            .save => |*f| f.next(input),
            .@"export" => |*f| f.next(input),
        };
        return if (step_mod.isTerminal(step)) self.finish(step) else step;
    }

    /// The new game's first write: its current file, else the platform's default target.
    fn startNewGameWrite(self: *CommandFlow) Step {
        if (self.session.saveHandle()) |current| return self.beginNewGameWrite(current);
        return .resolve_default_target;
    }

    fn beginNewGameWrite(self: *CommandFlow, target: SaveHandle) Step {
        self.new_game = SaveFlow.newGame(self.session, target, SavePolicy.fromConfig(self.cfg));
        self.phase = .writing_new;
        const step = self.new_game.next(.start);
        return if (step_mod.isTerminal(step)) self.finish(step) else step;
    }

    fn continuePersist(self: *CommandFlow, input: Input) Step {
        const step = self.persist.next(input);
        switch (step) {
            .done => {},
            .show_status, .prompt_message => return self.finish(step),
            else => return step,
        }
        self.autosave = AutosaveFlow.afterCommand(self.session, SavePolicy.fromConfig(self.cfg), self.cmd, self.engine.lastExecChanged());
        self.phase = .autosaving;
        return self.continueAutosave(.start);
    }

    fn continueAutosave(self: *CommandFlow, input: Input) Step {
        const step = self.autosave.next(input);
        return if (step_mod.isTerminal(step)) self.finish(step) else step;
    }

    /// A load the platform could not gather: show the error, then clear the status once it is answered.
    fn failed(self: *CommandFlow, msg: []const u8, reason: []const u8) Step {
        log.err("{s} failed: {s}", .{ @tagName(self.cmd), reason });
        self.phase = .clearing;
        return step_mod.promptError(msg);
    }

    /// End the flow with `terminal`. A write that bound the game to a file since it was shown first shows the
    /// game again, so every front end names the file; the status line stays as it was.
    fn finish(self: *CommandFlow, terminal: Step) Step {
        const quiet_end = terminal == .done or terminal == .show_status;
        if (quiet_end and self.session.rebinds != self.shown_rebinds) {
            self.pending_end = terminal;
            self.phase = .rebinding;
            return self.showing(Status.preserve(self.shown_status.text));
        }
        return self.end(terminal);
    }

    fn end(self: *CommandFlow, terminal: Step) Step {
        self.phase = .finished;
        // A status shown outside the engine covers the durable line: the next show of it is news.
        if (terminal == .show_status) self.engine.displaceStatus();
        return terminal;
    }
};

const testing = std.testing;
const puzzle_gen = @import("../puzzle_gen/mod.zig");
const save_handle = @import("../save_handle.zig");
const SaveHandle = save_handle.SaveHandle;
const save_defaults = @import("../save_defaults.zig");

/// Test helper: answer `input` with a write that bound the game to a file; core shows the game again, now named,
/// and the flow ends with the step the answer to that show reaches.
fn endsAfterReshow(flow: *CommandFlow, input: step_mod.Input) !Step {
    const reshown = flow.next(input);
    try testing.expect(reshown == .show_game);
    try testing.expect(!reshown.show_game.loaded);
    return flow.next(.ack);
}

/// Test helper: the platform reports a generated puzzle and the player presses Continue.
fn generateAndContinue(flow: *CommandFlow) Step {
    const offered = flow.next(.{ .generated = .{ .line = puzzle_gen.PuzzleGen.easy() } });
    std.debug.assert(offered == .generated_ready);
    return flow.next(.{ .pressed = step_mod.GENERATED_CONTINUE });
}

fn testEngine(cfg: config.Config) !game_engine.GameEngine {
    return game_engine.GameEngine.init(puzzle_gen.PuzzleGen.easy(), cfg);
}

test "a config change shows the new setting, then persists it, and does not autosave" {
    var cfg = config.Config.default();
    cfg.auto_save = false;
    var engine = try testEngine(cfg);
    defer engine.deinit();
    var session = FileSession{};
    var flow = CommandFlow.init(&engine, &session, &cfg, .{ .set_config = .{ .field = "auto_save", .value = .{ .on = true } } });

    const shown = flow.next(.start).show_game;
    try testing.expect(shown.snapshot.config().auto_save);
    try testing.expect(flow.next(.ack).persist_config.auto_save);
    try testing.expect(flow.next(.{ .persisted = .ok }) == .done);
}

test "the first autosave binds the game to a file, so the game is shown again under that file's name" {
    var cfg = config.Config.default();
    cfg.auto_save = true;
    var engine = try testEngine(cfg);
    defer engine.deinit();
    var session = FileSession{};
    var flow = CommandFlow.init(&engine, &session, &cfg, .{ .fill = .{ .row = 0, .col = 0, .digit = .four } });

    const first = flow.next(.start).show_game;
    try testing.expectEqualStrings(save_defaults.UNSAVED_FILE_LABEL, first.snapshot.fileLabel());
    _ = flow.next(.ack);
    _ = flow.next(.{ .default_target = SaveHandle.other("sudoku.sud") });
    const again = flow.next(.{ .wrote = .{ .ok = SaveHandle.other("sudoku.sud") } }).show_game;
    try testing.expectEqualStrings("sudoku.sud", again.snapshot.fileLabel());
    try testing.expect(again.snapshot.status().life == .preserve);
    try testing.expect(flow.next(.ack) == .done);

    // A later autosave to the same file binds nothing new, so nothing is shown again.
    var second = CommandFlow.init(&engine, &session, &cfg, .{ .fill = .{ .row = 0, .col = 1, .digit = .eight } });
    _ = second.next(.start);
    _ = second.next(.ack);
    try testing.expect(second.next(.{ .wrote = .{ .ok = SaveHandle.other("sudoku.sud") } }) == .done);
}

test "the stopwatch command pauses and plays the stopwatch with no dialog and no flag" {
    var cfg = config.Config.default();
    cfg.auto_save = false;
    var engine = try testEngine(cfg);
    defer engine.deinit();
    var session = FileSession{};

    // Before play starts nothing counts, so a pause shows the game as it is.
    var idle = CommandFlow.init(&engine, &session, &cfg, .{ .stopwatch = .pause });
    try testing.expect(idle.next(.start) == .show_game);

    engine.beginPlay();
    var pause = CommandFlow.init(&engine, &session, &cfg, .{ .stopwatch = .pause });
    try testing.expect(pause.next(.start) == .show_game);
    try testing.expectEqual(stopwatch_mod.Phase.paused, engine.stopwatchView().phase);
    try testing.expect(!engine.state.is_timer_dialog);

    var play = CommandFlow.init(&engine, &session, &cfg, .{ .stopwatch = .play });
    try testing.expect(play.next(.start) == .show_game);
    try testing.expectEqual(stopwatch_mod.Phase.running, engine.stopwatchView().phase);
}

test "a pause the Time dialog holds is not played by the stopwatch command; the dialog's Play plays it" {
    var cfg = config.Config.default();
    cfg.auto_save = false;
    var engine = try testEngine(cfg);
    defer engine.deinit();
    var session = FileSession{};
    engine.beginPlay();
    var open = CommandFlow.init(&engine, &session, &cfg, .time);
    try testing.expect(open.next(.start) == .prompt_message);
    try testing.expect(engine.state.is_timer_dialog);

    var play = CommandFlow.init(&engine, &session, &cfg, .{ .stopwatch = .play });
    try testing.expect(play.next(.start) == .show_game);
    try testing.expectEqual(stopwatch_mod.Phase.paused, engine.stopwatchView().phase);

    try testing.expect(open.next(.{ .pressed = 0 }) == .show_game);
    try testing.expectEqual(stopwatch_mod.Phase.running, engine.stopwatchView().phase);
    try testing.expect(!engine.state.is_timer_dialog);
}

test "the stopwatch pause with Auto Save on writes the game with no dialog flag" {
    var cfg = config.Config.default();
    cfg.auto_save = true;
    var engine = try testEngine(cfg);
    defer engine.deinit();
    var session = FileSession{};
    engine.beginPlay();
    var pause = CommandFlow.init(&engine, &session, &cfg, .{ .stopwatch = .pause });
    try testing.expect(pause.next(.start) == .resolve_default_target);
    const default_answer: step_mod.Input = .{ .default_target = SaveHandle.other("sudoku.sud") };
    try testing.expect(pause.next(default_answer) == .autosave);
    try testing.expect(!engine.state.is_timer_dialog);
    const done = pause.next(.{ .wrote = .{ .ok = SaveHandle.other("sudoku.sud") } });
    try testing.expect(done == .show_game);
}

test "the time command pauses a counting stopwatch behind Game Paused with Play as the one choice" {
    var cfg = config.Config.default();
    cfg.auto_save = false;
    var engine = try testEngine(cfg);
    defer engine.deinit();
    var session = FileSession{};
    engine.beginPlay();
    var open = CommandFlow.init(&engine, &session, &cfg, .time);
    try testing.expect(open.dialogText() == null);
    const dialog = open.next(.start).prompt_message;
    try testing.expectEqualStrings(time_dialog.PAUSED_TITLE, dialog.title);
    try testing.expectEqual(@as(usize, 1), dialog.buttons.len);
    try testing.expectEqualStrings(time_dialog.PLAY_LABEL, dialog.buttons[0]);
    try testing.expectEqual(stopwatch_mod.Phase.paused, engine.stopwatchView().phase);
    // A paused stopwatch's text stands still, so there is nothing to read again.
    try testing.expect(open.dialogText() == null);
    try testing.expect(open.next(.{ .pressed = 0 }) == .show_game);
    try testing.expectEqual(stopwatch_mod.Phase.running, engine.stopwatchView().phase);
}

test "the time command with Auto Save on writes the game, then the Time dialog stays up" {
    var cfg = config.Config.default();
    cfg.auto_save = true;
    var engine = try testEngine(cfg);
    defer engine.deinit();
    var session = FileSession{};
    engine.beginPlay();
    var pause = CommandFlow.init(&engine, &session, &cfg, .time);

    try testing.expect(pause.next(.start) == .resolve_default_target);
    const default_answer: step_mod.Input = .{ .default_target = SaveHandle.other("sudoku.sud") };
    try testing.expect(pause.next(default_answer) == .autosave);
    const dialog = pause.next(.{ .wrote = .{ .ok = SaveHandle.other("sudoku.sud") } });
    try testing.expect(dialog == .prompt_message);
    try testing.expectEqual(stopwatch_mod.Phase.paused, engine.stopwatchView().phase);
}

test "a move shows the board and the edited cell, then autosaves to the default target" {
    var cfg = config.Config.default();
    cfg.auto_save = true;
    var engine = try testEngine(cfg);
    defer engine.deinit();
    var session = FileSession{};
    var flow = CommandFlow.init(&engine, &session, &cfg, .{ .fill = .{ .row = 0, .col = 0, .digit = .four } });

    const shown = flow.next(.start).show_game;
    try testing.expectEqual(@as(u4, 0), shown.snapshot.selected().?.row);
    try testing.expect(shown.snapshot.legend().undo);
    try testing.expect(flow.next(.ack) == .resolve_default_target);
    const default_answer: step_mod.Input = .{ .default_target = SaveHandle.other("sudoku.sud") };
    const written = flow.next(default_answer).autosave;
    try testing.expectEqualStrings("sudoku.sud", written.target.locator);
    try testing.expect(try endsAfterReshow(&flow, .{ .wrote = .{ .ok = SaveHandle.other("sudoku.sud") } }) == .done);
}

test "a select shows its own sentence as news; a deselect shows the line it left as preserved" {
    var cfg = config.Config.default();
    var engine = try testEngine(cfg);
    defer engine.deinit();
    var session = FileSession{};
    var select = CommandFlow.init(&engine, &session, &cfg, .{ .navigate = .{ .cell = .{ .row = 2, .col = 1 } } });

    const selected = select.next(.start).show_game;
    try testing.expectEqual(StatusLife.set, selected.snapshot.status().life);
    var buf: [64]u8 = undefined;
    const expected = try std.fmt.bufPrint(&buf, game_engine.SELECTED_FMT, .{"B3"});
    try testing.expectEqualStrings(expected, selected.snapshot.status().text.?);

    var deselect = CommandFlow.init(&engine, &session, &cfg, .{ .navigate = .{ .cell = .{ .row = 2, .col = 1 } } });
    const deselected = deselect.next(.start).show_game;
    try testing.expectEqual(StatusLife.preserve, deselected.snapshot.status().life);
}

/// The first cell, in board order, that holds a digit (`placed`) or is empty (not `placed`).
fn firstCell(engine: *game_engine.GameEngine, placed: bool) command.SelectData {
    const view = engine.eventBoard();
    for (0..board.DIMENSION_SIZE) |r| {
        for (0..board.DIMENSION_SIZE) |c| {
            const row: u4 = @intCast(r);
            const col: u4 = @intCast(c);
            if ((view.get(row, col) != .zero) == placed) return .{ .row = row, .col = col };
        }
    }
    unreachable;
}

test "a tap on a digit cell shows the board with the digit's cells lit; on an empty cell none are" {
    var cfg = config.Config.default();
    cfg.auto_save = false;
    var engine = try testEngine(cfg);
    defer engine.deinit();
    var session = FileSession{};
    // The easy puzzle's cells: the first placed one lights, the first empty one does not.
    const placed = firstCell(&engine, true);
    const vacant = firstCell(&engine, false);
    var lit = CommandFlow.init(&engine, &session, &cfg, .{ .navigate = .{ .cell = placed } });
    const shown = lit.next(.start).show_game;
    try testing.expect(shown.snapshot.isHilighted(placed.row, placed.col));
    try testing.expect(lit.next(.ack) == .done);

    var empty = CommandFlow.init(&engine, &session, &cfg, .{ .navigate = .{ .cell = vacant } });
    const none = empty.next(.start).show_game;
    try testing.expect(!none.snapshot.isHilighted(vacant.row, vacant.col));
}

test "Help leaves a lit hilight lit when the board shows again" {
    var cfg = config.Config.default();
    cfg.auto_save = false;
    var engine = try testEngine(cfg);
    defer engine.deinit();
    var session = FileSession{};
    const placed = firstCell(&engine, true);
    var lit = CommandFlow.init(&engine, &session, &cfg, .{ .navigate = .{ .cell = placed } });
    try testing.expect(lit.next(.start).show_game.snapshot.isHilighted(placed.row, placed.col));
    try testing.expect(lit.next(.ack) == .done);

    var help = CommandFlow.init(&engine, &session, &cfg, .{ .help = {} });
    try testing.expect(help.next(.start) == .show_help);
    const shown = help.next(.ack).show_game;
    try testing.expect(shown.snapshot.isHilighted(placed.row, placed.col));
}

test "Game Info shows the facts, leaves the game alone and shows the board again" {
    var cfg = config.Config.default();
    cfg.auto_save = false;
    var engine = try testEngine(cfg);
    defer engine.deinit();
    var session = FileSession{};
    const placed = firstCell(&engine, true);
    var lit = CommandFlow.init(&engine, &session, &cfg, .{ .navigate = .{ .cell = placed } });
    try testing.expect(lit.next(.start).show_game.snapshot.isHilighted(placed.row, placed.col));
    try testing.expect(lit.next(.ack) == .done);

    var flow = CommandFlow.init(&engine, &session, &cfg, .{ .game_info = {} });
    const step = flow.next(.start);
    try testing.expect(step == .show_game_info);
    try testing.expect(std.mem.indexOf(u8, step.show_game_info, game_info.UNSAVED_TEXT) != null);
    const shown = flow.next(.ack).show_game;
    try testing.expect(shown.snapshot.isHilighted(placed.row, placed.col));
    try testing.expect(flow.next(.ack) == .done);
}

test "a rewind that cannot act changes nothing and does not autosave" {
    var cfg = config.Config.default();
    cfg.auto_save = true;
    var engine = try testEngine(cfg);
    defer engine.deinit();
    var session = FileSession{};
    var flow = CommandFlow.init(&engine, &session, &cfg, .{ .rewind = {} });

    const shown = flow.next(.start).show_game;
    try testing.expect(!shown.snapshot.legend().rewind);
    // No bookmark, so Rewind cannot act: no write, no default target, no binding.
    try testing.expect(flow.next(.ack) == .done);
}

test "a no-op rewind writes nothing even when a file is already bound" {
    var cfg = config.Config.default();
    cfg.auto_save = true;
    var engine = try testEngine(cfg);
    defer engine.deinit();
    var session = FileSession{};
    session.setSaveHandle(SaveHandle.other("game.sud"));
    var flow = CommandFlow.init(&engine, &session, &cfg, .{ .rewind = {} });

    _ = flow.next(.start).show_game;
    // Bound file or not, a rewind that cannot act must not write it.
    try testing.expect(flow.next(.ack) == .done);
}

test "a rewind that acts autosaves the rewound game" {
    var cfg = config.Config.default();
    cfg.auto_save = true;
    var engine = try testEngine(cfg);
    defer engine.deinit();
    _ = engine.exec(.{ .fill = .{ .row = 0, .col = 0, .digit = .four } });
    _ = engine.exec(.{ .bookmark = {} });
    _ = engine.exec(.{ .fill = .{ .row = 0, .col = 3, .digit = .nine } });
    var session = FileSession{};
    var flow = CommandFlow.init(&engine, &session, &cfg, .{ .rewind = {} });

    _ = flow.next(.start).show_game;
    try testing.expect(flow.next(.ack) == .resolve_default_target);
    const default_answer: step_mod.Input = .{ .default_target = SaveHandle.other("sudoku.sud") };
    const written = flow.next(default_answer).autosave;
    try testing.expectEqualStrings("sudoku.sud", written.target.locator);
    try testing.expect(try endsAfterReshow(&flow, .{ .wrote = .{ .ok = SaveHandle.other("sudoku.sud") } }) == .done);
}

test "reset asks first; Yes restarts from the clues, says so, and writes the fresh start to the bound file" {
    var cfg = config.Config.default();
    cfg.auto_save = true;
    var engine = try testEngine(cfg);
    defer engine.deinit();
    _ = engine.exec(.{ .fill = .{ .row = 0, .col = 0, .digit = .four } });
    _ = engine.exec(.{ .bookmark = {} });
    var session = FileSession{};
    session.setSaveHandle(SaveHandle.other("game.sud"));
    var flow = CommandFlow.init(&engine, &session, &cfg, .{ .reset = {} });

    const asked = flow.next(.start).prompt_message;
    try testing.expectEqualStrings(RESET_TEXT, asked.text);
    try testing.expectEqualStrings(RESET_OK_LABEL, asked.buttons[step_mod.QUESTION_OK]);
    try testing.expectEqualStrings(RESET_CANCEL_LABEL, asked.buttons[step_mod.QUESTION_CANCEL]);
    try testing.expectEqual(@as(?usize, step_mod.QUESTION_CANCEL), asked.cancel);
    // Nothing has changed while the question is open.
    try testing.expect(engine.eventBoard().get(0, 0) == .four);

    const shown = flow.next(.{ .pressed = step_mod.QUESTION_OK }).show_game;
    try testing.expectEqualStrings(game_engine.RESTARTED_MSG, shown.snapshot.status().text.?);
    try testing.expectEqual(StatusLife.set, shown.snapshot.status().life);
    try testing.expect(engine.eventBoard().get(0, 0) == .zero);
    try testing.expect(!shown.snapshot.legend().undo and !shown.snapshot.legend().redo);
    try testing.expect(!shown.snapshot.legend().rewind);
    const written = flow.next(.ack).autosave;
    try testing.expectEqualStrings("game.sud", written.target.locator);
    try testing.expectEqualStrings("game.sud", session.saveHandle().?.locator);
}

test "reset on a game with no moves still restarts and writes" {
    var cfg = config.Config.default();
    cfg.auto_save = true;
    var engine = try testEngine(cfg);
    defer engine.deinit();
    var session = FileSession{};
    session.setSaveHandle(SaveHandle.other("game.sud"));
    var flow = CommandFlow.init(&engine, &session, &cfg, .{ .reset = {} });

    _ = flow.next(.start);
    const shown = flow.next(.{ .pressed = step_mod.QUESTION_OK }).show_game;
    try testing.expectEqualStrings(game_engine.RESTARTED_MSG, shown.snapshot.status().text.?);
    try testing.expect(flow.next(.ack) == .autosave);
}

test "reset answered No changes nothing and writes nothing" {
    var cfg = config.Config.default();
    cfg.auto_save = true;
    var engine = try testEngine(cfg);
    defer engine.deinit();
    _ = engine.exec(.{ .fill = .{ .row = 0, .col = 0, .digit = .four } });
    var session = FileSession{};
    session.setSaveHandle(SaveHandle.other("game.sud"));
    var flow = CommandFlow.init(&engine, &session, &cfg, .{ .reset = {} });

    _ = flow.next(.start);
    const shown = flow.next(.{ .pressed = step_mod.QUESTION_CANCEL }).show_game;
    try testing.expect(shown.snapshot.status().life == .preserve);
    try testing.expect(engine.eventBoard().get(0, 0) == .four);
    try testing.expect(flow.next(.ack) == .done);
}

test "reset with Auto Save off restarts the game and writes nothing" {
    var cfg = config.Config.default();
    cfg.auto_save = false;
    var engine = try testEngine(cfg);
    defer engine.deinit();
    _ = engine.exec(.{ .fill = .{ .row = 0, .col = 0, .digit = .four } });
    var session = FileSession{};
    var flow = CommandFlow.init(&engine, &session, &cfg, .{ .reset = {} });

    _ = flow.next(.start);
    _ = flow.next(.{ .pressed = step_mod.QUESTION_OK }).show_game;
    try testing.expect(engine.eventBoard().get(0, 0) == .zero);
    try testing.expect(flow.next(.ack) == .done);
}

test "the reset question reads as a sentence" {
    const sentence = @import("../../test/sentence.zig");
    try sentence.expectSentence(RESET_TEXT);
}

test "a rejected command shows the engine's error and nothing else" {
    var cfg = config.Config.default();
    var engine = try testEngine(cfg);
    defer engine.deinit();
    var session = FileSession{};
    var flow = CommandFlow.init(&engine, &session, &cfg, .{ .fill = .{ .row = 0, .col = 2, .digit = .four } });
    try testing.expect(flow.next(.start) == .prompt_message);
    try testing.expect(flow.next(.ack) == .done);
}

test "a failed config write ends the command with the error" {
    var cfg = config.Config.default();
    var engine = try testEngine(cfg);
    defer engine.deinit();
    var session = FileSession{};
    var flow = CommandFlow.init(&engine, &session, &cfg, .{ .set_config = .{ .field = "theme", .value = .{ .choice = "light" } } });
    _ = flow.next(.start);
    _ = flow.next(.ack);
    try testing.expectEqualStrings(config_flow.PERSIST_FAILED_MSG, flow.next(.{ .persisted = .{ .failed = "disk full" } }).prompt_message.text);
}

test "set_config changes the Config held beside the engine, and the engine takes its fields" {
    var cfg = config.Config.default();
    var engine = try testEngine(cfg);
    defer engine.deinit();
    var session = FileSession{};
    const before_level = logger.min_level;
    defer logger.min_level = before_level;
    for ([_]config_table.Change{
        .{ .field = "warn_solvability", .value = .{ .on = true } },
        .{ .field = "auto_pencil", .value = .{ .on = false } },
        .{ .field = "log_level", .value = .{ .choice = "debug" } },
    }) |change| {
        var flow = CommandFlow.init(&engine, &session, &cfg, .{ .set_config = change });
        const shown = flow.next(.start).show_game.snapshot.config();
        try testing.expectEqual(cfg, shown);
    }
    try testing.expectEqual(logger.Severity.debug, logger.min_level);
    try testing.expect(engine.warn_solvability);
    try testing.expect(!engine.auto_pencil);
}

test "toggling warn_solvability on over a dead board appends the no-solution sentence" {
    var cfg = config.Config.default();
    var engine = try testEngine(cfg);
    defer engine.deinit();
    // A dead board: a cell whose row, column and box together already hold all nine digits.
    const flat: [81]u8 = .{
        0, 0, 3, 4, 2, 1, 6, 0, 0, 9, 0, 0, 3, 7, 5, 0, 0, 1, 0, 0, 1, 8, 9, 6, 4, 0, 0,
        0, 0, 8, 1, 0, 2, 9, 0, 0, 7, 0, 0, 5, 0, 4, 1, 0, 8, 0, 0, 6, 7, 0, 8, 2, 0, 0,
        0, 0, 2, 6, 0, 9, 5, 0, 0, 8, 0, 0, 2, 0, 3, 0, 0, 9, 0, 0, 5, 0, 1, 7, 3, 0, 0,
    };
    const given_bits: board.CellMask = 0x54949b0d901361b25254;
    engine.state.board = try board.fromFlat(flat, .{ .given_bits = given_bits });
    engine.state.board.validate();
    // The prior command left its message in the scratch buffer; the toggle appends to it.
    engine.appendPendingStatus("existing message");

    var session = FileSession{};
    var flow = CommandFlow.init(&engine, &session, &cfg, .{ .set_config = .{ .field = "warn_solvability", .value = .{ .on = true } } });
    const shown = flow.next(.start).show_game;
    try testing.expectEqualStrings("existing message " ++ hint_command.no_solution_msg, shown.snapshot.status().text.?);
}

test "toggling warn_solvability on again appends nothing when the sentence is already showing" {
    var cfg = config.Config.default();
    var engine = try testEngine(cfg);
    defer engine.deinit();
    const flat: [81]u8 = .{
        0, 0, 3, 4, 2, 1, 6, 0, 0, 9, 0, 0, 3, 7, 5, 0, 0, 1, 0, 0, 1, 8, 9, 6, 4, 0, 0,
        0, 0, 8, 1, 0, 2, 9, 0, 0, 7, 0, 0, 5, 0, 4, 1, 0, 8, 0, 0, 6, 7, 0, 8, 2, 0, 0,
        0, 0, 2, 6, 0, 9, 5, 0, 0, 8, 0, 0, 2, 0, 3, 0, 0, 9, 0, 0, 5, 0, 1, 7, 3, 0, 0,
    };
    const given_bits: board.CellMask = 0x54949b0d901361b25254;
    engine.state.board = try board.fromFlat(flat, .{ .given_bits = given_bits });
    engine.state.board.validate();
    engine.appendPendingStatus("existing message");

    var session = FileSession{};
    var flow = CommandFlow.init(&engine, &session, &cfg, .{ .set_config = .{ .field = "warn_solvability", .value = .{ .on = true } } });
    _ = flow.next(.start);
    // Toggle on again: the sentence is already showing, so nothing is appended.
    var flow2 = CommandFlow.init(&engine, &session, &cfg, .{ .set_config = .{ .field = "warn_solvability", .value = .{ .on = true } } });
    const shown2 = flow2.next(.start).show_game;
    try testing.expectEqualStrings("existing message " ++ hint_command.no_solution_msg, shown2.snapshot.status().text.?);
}

test "a refused set_config shows core's sentence, changes nothing and persists nothing" {
    var cfg = config.Config.default();
    const before = cfg;
    var engine = try testEngine(cfg);
    defer engine.deinit();
    var session = FileSession{};
    for ([_]struct { change: config_table.Change, msg: []const u8 }{
        .{ .change = .{ .field = "nope", .value = .{ .on = true } }, .msg = config_table.UNKNOWN_FIELD_MSG },
        .{ .change = .{ .field = "theme", .value = .{ .choice = "pink" } }, .msg = config_table.BAD_VALUE_MSG },
    }) |case| {
        var flow = CommandFlow.init(&engine, &session, &cfg, .{ .set_config = case.change });
        try testing.expectEqualStrings(case.msg, flow.next(.start).prompt_message.text);
        try testing.expect(flow.next(.ack) == .done);
    }
    try testing.expectEqual(before, cfg);
}

test "open asks for a game file, loads the pick and makes it the current file" {
    var cfg = config.Config.default();
    cfg.auto_save = false;
    var engine = try testEngine(cfg);
    defer engine.deinit();
    var session = FileSession{};
    const saved = try engine.toSaveFormat(testing.allocator);
    defer testing.allocator.free(saved);
    _ = engine.exec(.{ .fill = .{ .row = 0, .col = 0, .digit = .four } });

    var flow = CommandFlow.init(&engine, &session, &cfg, .{ .open = .{ .path = null } });
    try testing.expect(flow.next(.start).open == null);
    const opened = SaveHandle.other("game.sud");
    const picked: step_mod.Read = .{ .file = .{ .bytes = saved, .source = .{ .adopted = opened } } };
    const shown = flow.next(.{ .read = picked }).show_game;
    try testing.expect(shown.loaded);
    try testing.expectEqualStrings("game.sud", shown.file.?.locator);
    try testing.expect(!shown.snapshot.legend().undo);
    try testing.expectEqualStrings("game.sud", session.saveHandle().?.locator);
    try testing.expect(flow.next(.ack) == .done);
}

test "open of a file the platform keeps off the session names it in the status and unbinds the current file" {
    var cfg = config.Config.default();
    cfg.auto_save = false;
    var engine = try testEngine(cfg);
    defer engine.deinit();
    var session = FileSession{};
    session.setSaveHandle(SaveHandle.other("sudoku.sud"));
    const saved = try engine.toSaveFormat(testing.allocator);
    defer testing.allocator.free(saved);

    var flow = CommandFlow.init(&engine, &session, &cfg, .{ .open = .{ .path = null } });
    _ = flow.next(.start);
    const picked: step_mod.Read = .{ .file = .{ .bytes = saved, .source = .{ .named = "puzzle1.sud" } } };
    const shown = flow.next(.{ .read = picked }).show_game;
    const opened = std.fmt.comptimePrint(game_engine.OPENED_FMT, .{"puzzle1.sud"});
    try testing.expect(std.mem.indexOf(u8, shown.snapshot.status().text.?, opened) != null);
    try testing.expect(shown.file == null);
    try testing.expect(session.saveHandle() == null);
}

test "open carrying a path asks the platform for that file and loads a name-only answer unbound" {
    var cfg = config.Config.default();
    cfg.auto_save = false;
    var engine = try testEngine(cfg);
    defer engine.deinit();
    var session = FileSession{};
    const saved = try engine.toSaveFormat(testing.allocator);
    defer testing.allocator.free(saved);
    const incoming = "content://provider/received.sud";

    var flow = CommandFlow.init(&engine, &session, &cfg, .{ .open = .{ .path = incoming } });
    try testing.expectEqualStrings(incoming, flow.next(.start).open.?);
    const read: step_mod.Read = .{ .file = .{ .bytes = saved, .source = .{ .named = "received.sud" } } };
    const shown = flow.next(.{ .read = read }).show_game;
    try testing.expect(shown.loaded);
    try testing.expect(shown.file == null);
    try testing.expect(session.saveHandle() == null);
}

test "open labels the game with the whole locator the platform reported" {
    var cfg = config.Config.default();
    cfg.auto_save = false;
    var engine = try testEngine(cfg);
    defer engine.deinit();
    var session = FileSession{};
    const saved = try engine.toSaveFormat(testing.allocator);
    defer testing.allocator.free(saved);

    var flow = CommandFlow.init(&engine, &session, &cfg, .{ .open = .{ .path = null } });
    _ = flow.next(.start);
    const reported = SaveHandle.other("/docs/game.sud");
    const picked: step_mod.Read = .{ .file = .{ .bytes = saved, .source = .{ .adopted = reported } } };
    const shown = flow.next(.{ .read = picked }).show_game;
    // Native reports a full path and its status has always named it whole.
    const opened = std.fmt.comptimePrint(game_engine.OPENED_FMT, .{"/docs/game.sud"});
    try testing.expect(std.mem.indexOf(u8, shown.snapshot.status().text.?, opened) != null);
}

test "open makes the file the current file with the kinds the platform reported" {
    var cfg = config.Config.default();
    cfg.auto_save = false;
    var engine = try testEngine(cfg);
    defer engine.deinit();
    var session = FileSession{};
    const saved = try engine.toSaveFormat(testing.allocator);
    defer testing.allocator.free(saved);

    var flow = CommandFlow.init(&engine, &session, &cfg, .{ .open = .{ .path = null } });
    _ = flow.next(.start);
    const reported = SaveHandle.defaultFile("game.sud");
    const picked: step_mod.Read = .{ .file = .{ .bytes = saved, .source = .{ .adopted = reported } } };
    _ = flow.next(.{ .read = picked });
    const current = session.saveHandle().?;
    try testing.expectEqualStrings("game.sud", current.locator);
    try testing.expect(current.is_default);
}

test "a typed path rides the import step; backing out of the picker clears the status" {
    var cfg = config.Config.default();
    var engine = try testEngine(cfg);
    defer engine.deinit();
    var session = FileSession{};
    const before = engine.state.board;
    var flow = CommandFlow.init(&engine, &session, &cfg, .{ .import = .{ .path = "puzzle.txt" } });
    try testing.expectEqualStrings("puzzle.txt", flow.next(.start).import_puzzle.?);
    try testing.expectEqualStrings(LOAD_ENDED_STATUS, flow.next(.{ .read = .cancelled }).show_status);
    try testing.expect(@import("../board/board.zig").equal(engine.state.board, before));
}

test "an import that is not a puzzle shows the error and keeps the board" {
    var cfg = config.Config.default();
    var engine = try testEngine(cfg);
    defer engine.deinit();
    var session = FileSession{};
    const before = engine.state.board;
    var flow = CommandFlow.init(&engine, &session, &cfg, .{ .import = .{ .path = null } });
    _ = flow.next(.start);
    const bad = SaveHandle.other("bad.txt");
    const picked: step_mod.Read = .{ .file = .{ .bytes = "123", .source = .{ .adopted = bad } } };
    try testing.expect(flow.next(.{ .read = picked }) == .prompt_message);
    try testing.expectEqualStrings(LOAD_ENDED_STATUS, flow.next(.{ .pressed = 0 }).show_status);
    try testing.expect(@import("../board/board.zig").equal(engine.state.board, before));
}

test "an open the platform could not read shows the error, then clears the status" {
    var cfg = config.Config.default();
    var engine = try testEngine(cfg);
    defer engine.deinit();
    var session = FileSession{};
    var flow = CommandFlow.init(&engine, &session, &cfg, .{ .open = .{ .path = null } });
    _ = flow.next(.start);
    try testing.expectEqualStrings(OPEN_FAILED_MSG, flow.next(.{ .read = .{ .failed = "disk gone" } }).prompt_message.text);
    try testing.expectEqualStrings(LOAD_ENDED_STATUS, flow.next(.{ .pressed = 0 }).show_status);
    try testing.expect(flow.next(.ack) == .done);
}

test "paste with a line skips the clipboard; without one it reads the clipboard" {
    var cfg = config.Config.default();
    var engine = try testEngine(cfg);
    defer engine.deinit();
    var session = FileSession{};
    const line = puzzle_gen.PuzzleGen.medium();

    var typed = CommandFlow.init(&engine, &session, &cfg, .{ .paste = .{ .line = line } });
    const shown = typed.next(.start).show_game;
    try testing.expect(shown.loaded);
    try testing.expectEqualStrings(game_engine.PASTED_MSG, shown.snapshot.status().text.?);

    var clipboard = CommandFlow.init(&engine, &session, &cfg, .{ .paste = .{ .line = null } });
    try testing.expect(clipboard.next(.start) == .paste_puzzle);
    try testing.expectEqualStrings(PASTE_FAILED_MSG, clipboard.next(.{ .read = .{ .failed = "denied" } }).prompt_message.text);
}

test "new generates at the chosen difficulty, which the game then keeps" {
    var cfg = config.Config.default();
    cfg.difficulty = .hard;
    var engine = try testEngine(cfg);
    defer engine.deinit();
    var session = FileSession{};
    session.setSaveHandle(SaveHandle.other("game.sud"));
    session.apply(.open_success);

    var flow = CommandFlow.init(&engine, &session, &cfg, .{ .new = .{ .difficulty = .easy } });
    try testing.expectEqual(puzzle_gen.Difficulty.easy, flow.next(.start).generate_game);
    const shown = generateAndContinue(&flow).show_game;
    try testing.expect(shown.loaded);
    try testing.expectEqual(puzzle_gen.Difficulty.easy, shown.snapshot.config().difficulty);
}

test "new with autosave on writes the new game immediately and reports where" {
    var cfg = config.Config.default();
    cfg.auto_save = true;
    var engine = try testEngine(cfg);
    defer engine.deinit();
    var session = FileSession{};
    session.setSaveHandle(SaveHandle.other("game.sud"));
    session.apply(.open_success);

    var flow = CommandFlow.init(&engine, &session, &cfg, .{ .new = .{ .difficulty = .easy } });
    _ = flow.next(.start);
    _ = generateAndContinue(&flow);
    // The new game is written when it exists, not when the player first moves.
    const first_write = flow.next(.ack).autosave;
    try testing.expectEqualStrings("game.sud", first_write.target.locator);
    const wrote = flow.next(.{ .wrote = .{ .ok = SaveHandle.other("game.sud") } });
    try testing.expectEqualStrings(std.fmt.comptimePrint(@import("../file_policy.zig").SAVED_TO_FMT, .{"game.sud"}), wrote.show_status);
    try testing.expectEqual(@import("../file_policy.zig").WriteContext.continuation, session.write_context);
}

test "new with autosave on and no current file asks for the default target, then writes and reports" {
    var cfg = config.Config.default();
    cfg.auto_save = true;
    var engine = try testEngine(cfg);
    defer engine.deinit();
    var session = FileSession{};

    var flow = CommandFlow.init(&engine, &session, &cfg, .{ .new = .{ .difficulty = .easy } });
    _ = flow.next(.start);
    _ = generateAndContinue(&flow);
    // No current file: the flow asks the platform for its default target, then writes there.
    try testing.expect(flow.next(.ack) == .resolve_default_target);
    const default_answer: step_mod.Input = .{ .default_target = SaveHandle.other("sudoku.sud") };
    const written = flow.next(default_answer).autosave;
    try testing.expectEqualStrings("sudoku.sud", written.target.locator);
    // The game was shown before the write named its file, so it is shown again, then the saved-to line.
    const wrote = try endsAfterReshow(&flow, .{ .wrote = .{ .ok = SaveHandle.other("sudoku.sud") } });
    try testing.expectEqualStrings(std.fmt.comptimePrint(@import("../file_policy.zig").SAVED_TO_FMT, .{"sudoku.sud"}), wrote.show_status);
    try testing.expectEqual(@import("../file_policy.zig").WriteContext.continuation, session.write_context);
}

test "new with autosave off writes nothing and stays detached" {
    var cfg = config.Config.default();
    cfg.auto_save = false;
    var engine = try testEngine(cfg);
    defer engine.deinit();
    var session = FileSession{};
    session.setSaveHandle(SaveHandle.other("game.sud"));
    session.apply(.open_success);

    var flow = CommandFlow.init(&engine, &session, &cfg, .{ .new = .{ .difficulty = .easy } });
    _ = flow.next(.start);
    _ = generateAndContinue(&flow);
    // Auto Save off: the new game is shown but not written; the load stays detached.
    try testing.expect(flow.next(.ack) == .done);
    try testing.expectEqual(@import("../file_policy.zig").WriteContext.detached, session.write_context);
}

test "the win dialog's New game writes the next game like a New command, not a move autosave" {
    var cfg = config.Config.default();
    cfg.auto_new = true;
    cfg.auto_save = true;
    // One gap at row 4, col 4 (digit 6); the fill completes the board and fires the win dialog.
    const nearly_solved = "483921657967345821251876493548132976729504138136798245372689514814253769695417382";
    var engine = try game_engine.GameEngine.init(nearly_solved, cfg);
    defer engine.deinit();
    var session = FileSession{};
    session.setSaveHandle(SaveHandle.other("game.sud"));
    session.apply(.open_success);

    var flow = CommandFlow.init(&engine, &session, &cfg, .{ .fill = .{ .row = 4, .col = 4, .digit = .six } });
    // The fill completes the board: the win dialog offers New game / Keep.
    _ = flow.next(.start).show_game;
    try testing.expect(flow.next(.ack) == .prompt_message);
    // New game (the default) generates the next game.
    try testing.expect(flow.next(.{ .pressed = step_mod.QUESTION_OK }) == .generate_game);
    _ = generateAndContinue(&flow).show_game;
    // The next game must be written like a New command: to the current file, reporting where it landed.
    const next_write = flow.next(.ack).autosave;
    try testing.expectEqualStrings("game.sud", next_write.target.locator);
    const wrote = flow.next(.{ .wrote = .{ .ok = SaveHandle.other("game.sud") } });
    try testing.expect(wrote == .show_status);
    try testing.expectEqualStrings(std.fmt.comptimePrint(@import("../file_policy.zig").SAVED_TO_FMT, .{"game.sud"}), wrote.show_status);
}

test "save with no current file asks for the default target, writes it and reports where" {
    var cfg = config.Config.default();
    cfg.auto_save = false;
    var engine = try testEngine(cfg);
    defer engine.deinit();
    var session = FileSession{};
    var flow = CommandFlow.init(&engine, &session, &cfg, .{ .save = .{ .path = null } });
    try testing.expect(flow.next(.start) == .resolve_default_target);
    const default_answer: step_mod.Input = .{ .default_target = SaveHandle.other("sudoku.sud") };
    const written = flow.next(default_answer).save;
    try testing.expectEqualStrings("sudoku.sud", written.target.locator);
    const expected = std.fmt.comptimePrint(@import("../file_policy.zig").SAVED_TO_FMT, .{"sudoku.sud"});
    const wrote: step_mod.Wrote = .{ .ok = SaveHandle.other("sudoku.sud") };
    const reported = try endsAfterReshow(&flow, .{ .wrote = wrote });
    try testing.expectEqualStrings(expected, reported.show_status);
    try testing.expect(flow.next(.ack) == .done);
    try testing.expectEqualStrings("sudoku.sud", session.saveHandle().?.locator);
}

test "save as: a write that reports a target binds the game to it and shows the game under its name" {
    var cfg = config.Config.default();
    cfg.auto_save = false;
    var engine = try testEngine(cfg);
    defer engine.deinit();
    var session = FileSession{};
    session.setSaveHandle(SaveHandle.other("game.sud"));
    var flow = CommandFlow.init(&engine, &session, &cfg, .{ .save_as = .{ .path = null } });
    _ = flow.next(.start);
    const wrote: step_mod.Wrote = .{ .ok = SaveHandle.other("other.sud") };
    const reshown = flow.next(.{ .wrote = wrote }).show_game;
    try testing.expectEqualStrings("other.sud", reshown.snapshot.fileLabel());
    try testing.expectEqualStrings("other.sud", session.saveHandle().?.locator);
}

test "save as: a write that reports only a name leaves the bound file and shows no game again" {
    var cfg = config.Config.default();
    cfg.auto_save = false;
    var engine = try testEngine(cfg);
    defer engine.deinit();
    var session = FileSession{};
    session.setSaveHandle(SaveHandle.other("game.sud"));
    var flow = CommandFlow.init(&engine, &session, &cfg, .{ .save_as = .{ .path = null } });
    _ = flow.next(.start);
    const exported = flow.next(.{ .wrote = .{ .unbound = "other.sud" } });
    const expected = std.fmt.comptimePrint(@import("../file_policy.zig").SAVED_TO_FMT, .{"other.sud"});
    try testing.expectEqualStrings(expected, exported.show_status);
    try testing.expectEqualStrings("game.sud", session.saveHandle().?.locator);
}

test "save as suggests the current file; export and copy hand over the puzzle" {
    var cfg = config.Config.default();
    var engine = try testEngine(cfg);
    defer engine.deinit();
    var session = FileSession{};
    session.setSaveHandle(SaveHandle.other("game.sud"));
    var save_as = CommandFlow.init(&engine, &session, &cfg, .{ .save_as = .{ .path = null } });
    try testing.expectEqualStrings("game.sud", save_as.next(.start).save_as.target.locator);

    var exported = CommandFlow.init(&engine, &session, &cfg, .{ .@"export" = .{ .path = null } });
    try testing.expectEqualStrings(export_mod.DEFAULT_EXPORT_FILE, exported.next(.start).export_puzzle);
    const expected = std.fmt.comptimePrint(export_mod.EXPORTED_TO_FMT, .{"puzzle.txt"});
    const wrote: step_mod.Wrote = .{ .ok = SaveHandle.other("puzzle.txt") };
    try testing.expectEqualStrings(expected, exported.next(.{ .wrote = wrote }).show_status);

    var copied = CommandFlow.init(&engine, &session, &cfg, .{ .copy = {} });
    try testing.expect(copied.next(.start) == .copy_puzzle);
    try testing.expectEqualStrings(export_mod.COPIED_MSG, copied.next(.{ .copied = .ok }).show_status);
    try testing.expectEqualStrings("game.sud", session.saveHandle().?.locator);
}

test "New: retry generates again at the difficulty the command asked for" {
    var cfg = config.Config.default();
    var engine = try testEngine(cfg);
    defer engine.deinit();
    var session = FileSession{};
    var flow = CommandFlow.init(&engine, &session, &cfg, .{ .new = .{ .difficulty = .hard } });
    try testing.expectEqual(puzzle_gen.Difficulty.hard, flow.next(.start).generate_game);
    const offered = flow.next(.{ .generated = .{ .line = puzzle_gen.PuzzleGen.easy() } });
    try testing.expect(offered.generated_ready.dialog.retry and offered.generated_ready.dialog.cancel);
    const again = flow.next(.{ .pressed = step_mod.GENERATED_RETRY });
    try testing.expectEqual(puzzle_gen.Difficulty.hard, again.generate_game);
    const shown = generateAndContinue(&flow);
    try testing.expect(shown == .show_game);
}

test "stopping generation ends New by clearing the status; a wrong answer is an error" {
    var cfg = config.Config.default();
    var engine = try testEngine(cfg);
    defer engine.deinit();
    var session = FileSession{};
    var stopped = CommandFlow.init(&engine, &session, &cfg, .{ .new = .{} });
    _ = stopped.next(.start);
    try testing.expectEqualStrings(LOAD_ENDED_STATUS, stopped.next(.{ .generated = .cancelled }).show_status);

    var wrong = CommandFlow.init(&engine, &session, &cfg, .{ .new = .{} });
    _ = wrong.next(.start);
    try testing.expectEqualStrings(step_mod.UNEXPECTED_INPUT_MSG, wrong.next(.ack).prompt_message.text);
}

test "Cancel on the ready puzzle ends New like a cancelled generation and loads nothing" {
    var cfg = config.Config.default();
    var engine = try testEngine(cfg);
    defer engine.deinit();
    var session = FileSession{};
    var flow = CommandFlow.init(&engine, &session, &cfg, .{ .new = .{} });
    _ = flow.next(.start);
    const offered = flow.next(.{ .generated = .{ .line = puzzle_gen.PuzzleGen.easy() } });
    try testing.expect(offered.generated_ready.dialog.cancel);
    const stopped = flow.next(.{ .pressed = step_mod.GENERATED_CANCEL });
    try testing.expectEqualStrings(LOAD_ENDED_STATUS, stopped.show_status);
    try testing.expectEqual(Step.done, flow.next(.ack));
}

test "Cancel on the ready puzzle after a win keeps the solved board and writes nothing" {
    var cfg = config.Config.default();
    cfg.auto_new = true;
    cfg.auto_save = true;
    // One gap at row 4, col 4 (digit 6); the fill completes the board and fires the win dialog.
    const nearly_solved = "483921657967345821251876493548132976729504138136798245372689514814253769695417382";
    var engine = try game_engine.GameEngine.init(nearly_solved, cfg);
    defer engine.deinit();
    var session = FileSession{};
    var flow = CommandFlow.init(&engine, &session, &cfg, .{ .fill = .{ .row = 4, .col = 4, .digit = .six } });
    _ = flow.next(.start).show_game;
    _ = flow.next(.ack);
    try testing.expect(flow.next(.{ .pressed = step_mod.QUESTION_OK }) == .generate_game);
    const offered = flow.next(.{ .generated = .{ .line = puzzle_gen.PuzzleGen.easy() } });
    try testing.expect(offered == .generated_ready);
    const kept = flow.next(.{ .pressed = step_mod.GENERATED_CANCEL });
    try testing.expect(kept == .show_game);
    try testing.expect(engine.state.board.isSolved());
}

test "every message a command can show in a dialog reads as a sentence" {
    const sentence = @import("../../test/sentence.zig");
    for ([_][]const u8{
        OPEN_FAILED_MSG,
        IMPORT_FAILED_MSG,
        PASTE_FAILED_MSG,
        step_mod.GENERATE_FAILED_MSG,
        step_mod.UNEXPECTED_INPUT_MSG,
        save_mod.SAVE_FAILED_MSG,
        save_mod.NAME_TOO_LONG_MSG,
        export_mod.EXPORT_FAILED_MSG,
        export_mod.COPY_FAILED_MSG,
        config_flow.PERSIST_FAILED_MSG,
    }) |msg| try sentence.expectSentence(msg);
}

test "a load that cannot be remembered says the game is loaded and names its repair" {
    const sentence = @import("../../test/sentence.zig");
    try sentence.expectSentence(LOADED_SETTINGS_REFUSED_MSG);
    try testing.expect(std.mem.indexOf(u8, LOADED_SETTINGS_REFUSED_MSG, "The game was loaded") != null);
    try testing.expect(std.mem.indexOf(u8, LOADED_SETTINGS_REFUSED_MSG, "the next launch will not reopen it") != null);
    // The cause's own repair travels with the news that the game was loaded.
    try testing.expect(std.mem.indexOf(u8, LOADED_SETTINGS_REFUSED_MSG, "Repair or delete") != null);
    try sentence.expectSentence(LOADED_SETTINGS_WRITE_FAILED_MSG);
    try testing.expect(std.mem.indexOf(u8, LOADED_SETTINGS_WRITE_FAILED_MSG, "disk has space") != null);
    try testing.expect(std.mem.indexOf(u8, LOADED_SETTINGS_WRITE_FAILED_MSG, "Repair or delete") == null);
    try testing.expectEqualStrings(LOADED_SETTINGS_REFUSED_MSG, loadedNotRememberedMsg(.settings_unreadable));
    try testing.expectEqualStrings(LOADED_SETTINGS_WRITE_FAILED_MSG, loadedNotRememberedMsg(.settings_unwritable));
}

/// Run `flow` (a load) to the board, answering its read with `input` when it has one, and return the
/// step after the board is acknowledged: what core does next with the loaded game.
fn loadThenAck(flow: *CommandFlow, input: ?step_mod.Input) !Step {
    var step = flow.next(.start);
    if (input) |answer| step = flow.next(answer);
    try testing.expect(step == .show_game);
    return flow.next(.ack);
}

/// A session bound to `mark.sud`, as after an Open that reported it.
fn boundToMark() FileSession {
    var session = FileSession{};
    session.setSaveHandle(SaveHandle.other("mark.sud"));
    session.apply(.open_success);
    return session;
}

/// The loaded game is in no file: the session is unbound and core writes it to the default file,
/// replacing without asking (the default Config's `always_replace`), as a new game is written.
fn expectWrittenToDefault(flow: *CommandFlow, session: *const FileSession, after_ack: Step) !void {
    try testing.expect(after_ack == .resolve_default_target);
    try testing.expect(session.saveHandle() == null);
    const name = @import("../save_defaults.zig").DEFAULT_SAVE_FILE;
    const first = flow.next(.{ .default_target = SaveHandle.defaultFile(name) }).autosave;
    try testing.expectEqualStrings(name, first.target.locator);
    try testing.expect(flow.next(.{ .wrote = .exists }).autosave.replace);
}

test "a paste over a bound file unbinds it and writes the game to the default file" {
    var cfg = config.Config.default();
    cfg.auto_save = true;
    var engine = try testEngine(cfg);
    defer engine.deinit();
    var session = boundToMark();
    const line = puzzle_gen.PuzzleGen.medium();
    var flow = CommandFlow.init(&engine, &session, &cfg, .{ .paste = .{ .line = line } });
    try expectWrittenToDefault(&flow, &session, try loadThenAck(&flow, null));
}

test "an import over a bound file unbinds it and writes the game to the default file" {
    var cfg = config.Config.default();
    cfg.auto_save = true;
    var engine = try testEngine(cfg);
    defer engine.deinit();
    var session = boundToMark();
    const picked: step_mod.Read = .{ .file = .{
        .bytes = puzzle_gen.PuzzleGen.medium(),
        .source = .{ .adopted = SaveHandle.other("puzzle.txt") },
    } };
    var flow = CommandFlow.init(&engine, &session, &cfg, .{ .import = .{ .path = null } });
    try expectWrittenToDefault(&flow, &session, try loadThenAck(&flow, .{ .read = picked }));
}

test "a name-only open unbinds the old file and writes the game to the default file" {
    var cfg = config.Config.default();
    cfg.auto_save = true;
    var engine = try testEngine(cfg);
    defer engine.deinit();
    var session = boundToMark();
    const saved = try engine.toSaveFormat(testing.allocator);
    defer testing.allocator.free(saved);
    const picked: step_mod.Read = .{ .file = .{ .bytes = saved, .source = .{ .named = "sudoku5.sud" } } };
    var flow = CommandFlow.init(&engine, &session, &cfg, .{ .open = .{ .path = null } });
    try expectWrittenToDefault(&flow, &session, try loadThenAck(&flow, .{ .read = picked }));
}

test "an open that reports its file binds it and writes nothing" {
    var cfg = config.Config.default();
    cfg.auto_save = true;
    var engine = try testEngine(cfg);
    defer engine.deinit();
    var session = boundToMark();
    const saved = try engine.toSaveFormat(testing.allocator);
    defer testing.allocator.free(saved);
    const target = SaveHandle.other("sudoku5.sud");
    const picked: step_mod.Read = .{ .file = .{ .bytes = saved, .source = .{ .adopted = target } } };
    var flow = CommandFlow.init(&engine, &session, &cfg, .{ .open = .{ .path = null } });
    try testing.expect(try loadThenAck(&flow, .{ .read = picked }) == .done);
    try testing.expectEqualStrings("sudoku5.sud", session.saveHandle().?.locator);
}

test "with Auto Save off a load writes nothing" {
    var cfg = config.Config.default();
    cfg.auto_save = false;
    var engine = try testEngine(cfg);
    defer engine.deinit();
    var session = boundToMark();
    const line = puzzle_gen.PuzzleGen.medium();
    var flow = CommandFlow.init(&engine, &session, &cfg, .{ .paste = .{ .line = line } });
    try testing.expect(try loadThenAck(&flow, null) == .done);
}

// --- guard tests ---

const NEW_EASY: command.Command = .{ .new = .{ .difficulty = .easy } };

/// The default save file the tests name.
fn defaultFile() SaveHandle {
    return SaveHandle.other("sudoku.sud");
}

fn dirtySession() FileSession {
    var session = FileSession{};
    session.markDirty();
    return session;
}

test "a discarding command on a dirty game asks first and runs nothing until answered" {
    var cfg = config.Config.default();
    var engine = try testEngine(cfg);
    defer engine.deinit();
    var session = dirtySession();

    var flow = CommandFlow.init(&engine, &session, &cfg, NEW_EASY);
    const asked = flow.next(.start).prompt_message;
    try testing.expectEqualStrings(discard_guard.NOT_SAVED_TEXT, asked.text);
    try testing.expectEqual(@as(usize, 2), asked.buttons.len);
    try testing.expect(session.isDirty());
}

test "Don't save runs the discarding command" {
    var cfg = config.Config.default();
    var engine = try testEngine(cfg);
    defer engine.deinit();
    var session = dirtySession();

    var flow = CommandFlow.init(&engine, &session, &cfg, NEW_EASY);
    _ = flow.next(.start);
    const step = flow.next(.{ .pressed = discard_guard.Answer.dont_save.index() });
    try testing.expectEqual(puzzle_gen.Difficulty.easy, step.generate_game);
}

test "Save that lands runs the discarding command; a failed Save shows the error and asks again" {
    var cfg = config.Config.default();
    cfg.auto_save = false;
    var engine = try testEngine(cfg);
    defer engine.deinit();
    var landed_session = dirtySession();
    var landed = CommandFlow.init(&engine, &landed_session, &cfg, NEW_EASY);
    _ = landed.next(.start);
    _ = landed.next(.{ .pressed = discard_guard.Answer.save.index() });
    _ = landed.next(.{ .default_target = defaultFile() });
    const after = landed.next(.{ .wrote = .{ .ok = defaultFile() } });
    try testing.expectEqual(puzzle_gen.Difficulty.easy, after.generate_game);

    var failed_session = dirtySession();
    var failed = CommandFlow.init(&engine, &failed_session, &cfg, NEW_EASY);
    _ = failed.next(.start);
    _ = failed.next(.{ .pressed = discard_guard.Answer.save.index() });
    _ = failed.next(.{ .default_target = defaultFile() });
    const error_step = failed.next(.{ .wrote = .{ .failed = "AccessDenied" } });
    try testing.expectEqualStrings(save_mod.SAVE_FAILED_MSG, error_step.prompt_message.text);
    // Acknowledging the error asks the question again; the command has not run.
    const again = failed.next(.ack).prompt_message;
    try testing.expectEqualStrings(discard_guard.NOT_SAVED_TEXT, again.text);
}

test "a clean game and a command that discards nothing are not asked about" {
    var cfg = config.Config.default();
    cfg.auto_save = false;
    var engine = try testEngine(cfg);
    defer engine.deinit();
    var clean = FileSession{};
    var new_flow = CommandFlow.init(&engine, &clean, &cfg, NEW_EASY);
    try testing.expect(new_flow.next(.start) == .generate_game);

    var dirty = FileSession{};
    dirty.markDirty();
    var move = CommandFlow.init(&engine, &dirty, &cfg, .{ .undo = {} });
    const step = move.next(.start);
    if (step == .prompt_message) try testing.expect(!std.mem.eql(u8, discard_guard.NOT_SAVED_TEXT, step.prompt_message.text));
}

test "Quit on a dirty game asks first, and Don't save ends the flow in done" {
    var cfg = config.Config.default();
    var engine = try testEngine(cfg);
    defer engine.deinit();
    var session = dirtySession();

    var flow = CommandFlow.init(&engine, &session, &cfg, .{ .quit = {} });
    const asked = flow.next(.start).prompt_message;
    try testing.expectEqualStrings(discard_guard.NOT_SAVED_TEXT, asked.text);
    const step = flow.next(.{ .pressed = discard_guard.Answer.dont_save.index() });
    try testing.expect(step == .done);
}

test "Quit on a clean game ends in done at once, drawing nothing" {
    var cfg = config.Config.default();
    var engine = try testEngine(cfg);
    defer engine.deinit();
    var session = FileSession{};

    var flow = CommandFlow.init(&engine, &session, &cfg, .{ .quit = {} });
    try testing.expect(flow.next(.start) == .done);
}

test "save_guard on a dirty game asks first, and Don't save ends the flow in done" {
    var cfg = config.Config.default();
    var engine = try testEngine(cfg);
    defer engine.deinit();
    var session = dirtySession();

    var flow = CommandFlow.init(&engine, &session, &cfg, .{ .save_guard = {} });
    const asked = flow.next(.start).prompt_message;
    try testing.expectEqualStrings(discard_guard.NOT_SAVED_TEXT, asked.text);
    try testing.expect(flow.next(.{ .pressed = discard_guard.Answer.dont_save.index() }) == .done);
}

test "save_guard on a clean game ends in done at once, drawing nothing" {
    var cfg = config.Config.default();
    var engine = try testEngine(cfg);
    defer engine.deinit();
    var session = FileSession{};

    var flow = CommandFlow.init(&engine, &session, &cfg, .{ .save_guard = {} });
    try testing.expect(flow.next(.start) == .done);
}

test "a change made with Auto Save off is still asked about after Auto Save is switched on" {
    var cfg = config.Config.default();
    cfg.auto_save = false;
    var engine = try testEngine(cfg);
    defer engine.deinit();
    var session = FileSession{};

    var move = CommandFlow.init(&engine, &session, &cfg, .{ .fill = .{ .row = 0, .col = 0, .digit = .four } });
    _ = move.next(.start).show_game;
    try testing.expect(move.next(.ack) == .done);
    try testing.expect(session.isDirty());

    const turn_on: config_table.Change = .{ .field = "auto_save", .value = .{ .on = true } };
    var switch_on = CommandFlow.init(&engine, &session, &cfg, .{ .set_config = turn_on });
    _ = switch_on.next(.start).show_game;
    _ = switch_on.next(.ack);
    try testing.expect(switch_on.next(.{ .persisted = .ok }) == .done);
    try testing.expect(cfg.auto_save);
    try testing.expect(session.isDirty());

    var discard = CommandFlow.init(&engine, &session, &cfg, NEW_EASY);
    const asked = discard.next(.start).prompt_message;
    try testing.expectEqualStrings(discard_guard.NOT_SAVED_TEXT, asked.text);
}
